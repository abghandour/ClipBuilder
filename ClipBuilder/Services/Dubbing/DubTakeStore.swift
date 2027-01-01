import CryptoKit
import Foundation

/// Serializes each paid row across concurrent jobs. Waiting remains cancellable;
/// the owning request belongs to its job, so Stop never leaves a request running.
actor DubTakeStore {
    static let shared = DubTakeStore()
    private var waiters: [String: [(UUID, CheckedContinuation<Void, Error>)]] = [:]
    private let settings: @Sendable () -> ElevenLabsSettings
    private let client: @Sendable () throws -> ElevenLabsClient
    private let download: @Sendable (String, URL, Database) async throws -> Void
    private let askAgain: PaidAgain.Ask
    /// Whether a teammate can have made a voice that is not here.
    private let isShared: @Sendable (Database) async throws -> Bool
    /// Word times for a voice that came without them; nil when this Mac cannot tell.
    private let timing: @Sendable (URL, DubTakeSource) async -> DubTakeAlignment?

    init(settings: @escaping @Sendable () -> ElevenLabsSettings = {
        SettingsStore.loadSettings().ai.elevenLabs ?? ElevenLabsSettings()
    }, client: @escaping @Sendable () throws -> ElevenLabsClient = {
        guard let key = try ServiceKeys.elevenLabs(), !key.isEmpty else { throw ElevenLabsError.invalidKey }
        return ElevenLabsClient(apiKey: key)
    }, download: @escaping @Sendable (String, URL, Database) async throws -> Void = {
        try await DubTakeDrive.shared.download(id: $0, to: $1, database: $2)
    }, askAgain: @escaping PaidAgain.Ask = { await PaidAgainPrompt.shared.ask($0, reason: $1) },
       isShared: @escaping @Sendable (Database) async throws -> Bool = { try await DubTakeDrive.shared.isShared(database: $0) },
       timing: @escaping @Sendable (URL, DubTakeSource) async -> DubTakeAlignment? = { await DubTakeTiming.words(in: $0, source: $1) }) {
        self.settings = settings
        self.client = client
        self.download = download
        self.askAgain = askAgain
        self.isShared = isShared
        self.timing = timing
    }

    /// A changed fragment is an exact-span override, never a replacement of
    /// the whole row. This same identity is used by synthesis and estimates.
    nonisolated static func requestSource(_ line: DubLine) -> DubTakeSource? {
        guard var source = line.takeSource,
              [source.rowStart, source.rowEnd, line.sourceStart, line.sourceEnd].allSatisfy(\.isFinite),
              source.rowEnd > source.rowStart, line.sourceEnd > line.sourceStart,
              !DubTakeCutter.normalized(line.text).isEmpty else { return nil }
        let expected = DubTakeCutter.text(source.text, rowStart: source.rowStart, rowEnd: source.rowEnd,
                                         start: line.sourceStart, end: line.sourceEnd, words: source.words)
        if line.takeIsOverride == true || DubTakeCutter.normalized(expected) != DubTakeCutter.normalized(line.text) {
            source.rowStart = line.sourceStart
            source.rowEnd = line.sourceEnd
            source.text = line.text
            source.wordsJSON = nil
        }
        source.text = DubTakeCutter.normalized(source.text)
        return source
    }

    nonisolated static func matches(_ take: DubTake, source: DubTakeSource, voice: String,
                                    settings: ElevenLabsSettings) -> Bool {
        take.source.videoID == source.videoID && take.source.transcriptionKey == source.transcriptionKey
            && take.source.rowStart == source.rowStart && take.source.rowEnd == source.rowEnd
            && take.source.language == source.language && take.voice == voice && take.model == settings.model
            && take.settingsHash == DubTake.settingsHash(settings)
            && DubTakeCutter.normalized(take.text) == DubTakeCutter.normalized(source.text)
    }

    nonisolated static func fullSpan(_ line: DubLine, source: DubTakeSource) -> Bool {
        line.sourceStart <= source.rowStart && line.sourceEnd >= source.rowEnd
    }

    /// Returns nil only for legacy lines or a partial row with no usable alignment.
    /// `again` buys the same words once more, and keeps the voice there was.
    /// `reading` asks for one of the voices the words have (a document that
    /// was made with it), when it is on this Mac; the line keeps its own.
    func audio(for line: DubLine, database: Database, directory: URL = DubSynthesizer.cacheDirectory,
               reuseOnly: Bool = false, again: Bool = false, reading: String?? = nil)
        async throws -> (line: DubLine, url: URL)? {
        guard ElevenLabsVoices.isElevenLabs(line.voice), let source = Self.requestSource(line),
              let voiceID = ElevenLabsVoices.voiceID(line.voice) else { return nil }
        let settings = settings().saying(line)
        let tagged = settings.delivery == nil ? nil : line.delivery?.tagged(source.text)
        let hash = try await database.dubVideoHash(source.videoID)
        let id = DubTake.key(videoHash: hash, source: source, voice: line.voice, settings: settings)
        let folder = await database.dubTakesDirectory
        let lock = folder.path + "/" + id
        try await acquire(lock)
        defer { release(lock) }
        try Task.checkCancellation()
        try database.checkKept()
        let isWanted: (DubTake) -> Bool = { Self.matches($0, source: source, voice: line.voice, settings: settings) }
        var existing = try await database.fetchDubTakes(videoID: source.videoID).first(where: isWanted)
        var unreachable: String?
        if let found = existing, !Self.hasAudio(folder.appendingPathComponent(found.audioFile)) {
            switch try await fetchShared(videoID: source.videoID, database: database, matching: isWanted) {
            case .here(let take): existing = take
            case .nowhere: break
            case .outOfReach(let reason): unreachable = reason
            }
        }
        let plainName = try DubSynthesizer.cacheName(language: "elevenlabs",
            voice: DubTake.cacheVoice(line.voice, settings: settings), rate: 1, text: line.text)
        let plain = directory.appendingPathComponent(plainName)
        // A voice paid for earlier and replaced by other words since.
        let versions = try await database.fetchDubTakeVersions(videoID: source.videoID)
        let earlier = versions.first {
            Self.matches($0, source: source, voice: line.voice, settings: settings)
                && Self.hasAudio(folder.appendingPathComponent($0.audioFile))
        }
        let hasExisting = existing.map { Self.hasAudio(folder.appendingPathComponent($0.audioFile)) } ?? false
        let isPinned: Bool = if case .some = reading { true } else { false }
        let wanted: DubTake? = if case .some(let reading) = reading, !(hasExisting && existing?.alignment?.reading == reading) {
            versions.first {
                Self.matches($0, source: source, voice: line.voice, settings: settings) && $0.alignment?.reading == reading
                    && Self.hasAudio(folder.appendingPathComponent($0.audioFile))
            }
        } else { nil }
        let current = try await database.fetchDubTakes(videoID: source.videoID).first { $0.id == id }
        // An older document's words: whatever has to be made for them is kept
        // beside the line's voice, which says other words now, or the same
        // ones in a teammate's voice that is not on this Mac yet.
        let isAside = isPinned && current != nil && !hasExisting
        // Whatever replaces this line's voice below, the one it has is kept.
        if !reuseOnly, !isAside, let current {
            try database.beginSaving()
            defer { database.endSaving() }
            // Two Macs can have made the same words: told apart by their sound.
            let isKept = versions.contains { $0.id == id && $0.text == current.text && $0.alignment?.reading == current.alignment?.reading }
            if again || wanted == nil && !hasExisting || !isKept, Self.hasAudio(folder.appendingPathComponent(current.audioFile)) {
                try await database.keepDubTakeVersion(current)
            }
        }
        try database.checkKept()
        var take: DubTake
        let hit: Bool
        if !again, let wanted {
            take = wanted
            hit = true
        } else if !again, let existing, hasExisting {
            take = existing
            hit = true
        } else if !again, let earlier {
            take = earlier
            // Only looking (Live, a draft), or an older document played again,
            // leaves the line's take as it is.
            if !reuseOnly, !isPinned {
                try database.beginSaving()
                defer { database.endSaving() }
                let voice = try Data(contentsOf: folder.appendingPathComponent(earlier.audioFile))
                take.id = id
                take.speakerKey = line.speakerKey
                take.audioFile = id + ".caf"
                try await database.publishDubTake(take, sound: voice, keepsReview: line.wordsEdit == nil)
            }
            hit = true
        } else if !again, line.draft != true, Self.hasAudio(plain) {
            guard !reuseOnly else { return nil }
            // Existing exact fragments remain free; full spans can be promoted
            // into durable takes even though the legacy response had no alignment.
            guard Self.fullSpan(line, source: source) else { return nil }
            try database.beginSaving()
            defer { database.endSaving() }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            take = DubTake(id: id, source: source, speakerKey: line.speakerKey, text: source.text,
                voice: line.voice, model: settings.model, settingsHash: DubTake.settingsHash(settings),
                audioFile: (isAside ? UUID().uuidString : id) + ".caf", alignment: nil, edited: false)
            if isAside {
                let destination = folder.appendingPathComponent(take.audioFile)
                try Data(contentsOf: plain).write(to: destination, options: .atomic)
                defer { try? FileManager.default.removeItem(at: destination) }
                take.audioFile = try await database.keepDubTakeVersion(take)
            } else {
                // Words from Nano are not a review: taken back there, they must not return.
                try await database.publishDubTake(take, sound: Data(contentsOf: plain), keepsReview: line.wordsEdit == nil)
            }
            hit = true
        } else {
            guard !reuseOnly else { return nil }
            // A teammate paid for these very words: ask, never buy them quietly.
            if !again, var reason = unreachable {
                asking: while true {
                    let answer = await askAgain(.voice, reason)
                    try database.checkKept()
                    switch answer {
                    case .buy: break asking
                    case .stop: throw PaidAgain.Declined(kind: .voice)
                    case .tryAgain:
                        try Task.checkCancellation()
                        switch try await fetchShared(videoID: source.videoID, database: database, matching: isWanted) {
                        case .here(let arrived):
                            return try await finished(arrived, hit: true, line: line, source: source, folder: folder, directory: directory)
                        case .nowhere: break asking
                        case .outOfReach(let still): reason = still
                        }
                    }
                }
                try Task.checkCancellation()
            }
            // Nobody is asked about a library that is going.
            try database.checkKept()
            // Asked before the request is out of Stop's reach.
            try await PaidLimits.check(.elevenLabs, adding: Double((tagged ?? source.text).count)
                                       * ElevenLabsDubUsage.likelyCreditsPerCharacter(settings.model))
            // Stop never throws away a voice that was paid for: it is saved first.
            take = try await PaidCall.finish {
                try await self.buy(line, id: id, source: source, voiceID: voiceID, tagged: tagged, settings: settings,
                                   folder: folder, again: again, isAside: isAside, database: database)
            }
            hit = false
        }
        // Scheduling never waits for Drive; uploads keep their captured profile
        // context even if the user switches profiles while they run.
        if !isAside, take.audioFile != earlier?.audioFile, take.audioFile != wanted?.audioFile { await DubTakeDrive.shared.enqueue(take, database: database) }
        try Task.checkCancellation()
        try database.checkKept()
        return try await finished(take, hit: hit, line: line, source: source, folder: folder, directory: directory)
    }

    /// The line's part of a saved voice, cut out; nil when its words cannot be timed.
    private func finished(_ take: DubTake, hit: Bool, line: DubLine, source: DubTakeSource, folder: URL,
                          directory: URL) async throws -> (line: DubLine, url: URL)? {
        var take = take
        let full = Self.fullSpan(line, source: source)
        if !full, take.alignment?.isValid != true, let timed = await timing(folder.appendingPathComponent(take.audioFile), source) {
            take.alignment = timed
        }
        let range = DubTakeCutter.timeRange(text: take.text, alignment: take.alignment,
            rowStart: source.rowStart, rowEnd: source.rowEnd, start: line.sourceStart, end: line.sourceEnd, words: source.words)
        guard full || range != nil else { return nil }
        if hit { ElevenLabsDubUsage.current?.reuse(characters: line.text.count, model: take.model) }
        // Named after the sound itself: what older documents, sped-up and paced
        // copies were cut from is never another voice under the same name.
        let sound = SHA256.hash(data: try Data(contentsOf: folder.appendingPathComponent(take.audioFile), options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        let name = DubTake.digest([take.id, take.text, sound, String(line.sourceStart), String(line.sourceEnd),
            full ? "full" : range.map { "\($0.lowerBound):\($0.upperBound)" } ?? ""] ) + ".caf"
        let output = directory.appendingPathComponent(name)
        if !Self.hasAudio(output) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let temporary = directory.appendingPathComponent(UUID().uuidString + ".caf")
            defer { try? FileManager.default.removeItem(at: temporary) }
            var args = ["-y", "-nostdin", "-i", folder.appendingPathComponent(take.audioFile).path]
            if !full, let range {
                args += ["-af", "atrim=start=\(DubPlanning.number(range.lowerBound)):end=\(DubPlanning.number(range.upperBound)),asetpts=PTS-STARTPTS"]
            }
            args += ["-ar", "48000", "-ac", "1", "-c:a", "pcm_f32le", temporary.path]
            try await FFmpeg.run(args, timeout: SiriDubSynthesizer.timeout, purpose: "Cut dub take")
            try Task.checkCancellation()
            guard Self.hasAudio(temporary) else { throw ScriptError.invalid("The take cut contains no audio.") }
            try Data(contentsOf: temporary).write(to: output, options: .atomic)
        }
        var result = line
        result.takeID = take.id
        result.takeReading = take.alignment?.reading
        result.takeIsOverride = source.rowStart != line.takeSource?.rowStart || source.rowEnd != line.takeSource?.rowEnd
        return (result, output)
    }

    private enum Shared {
        case here(DubTake)
        /// Nobody has it: these words are free to buy.
        case nowhere
        /// Why not, in words for the question about buying it again.
        case outOfReach(String)
    }

    /// Brings a teammate's voice to this Mac. Reads its row anew each time:
    /// its upload may have ended, or a sync brought other words, since.
    private func fetchShared(videoID: Int64, database: Database, matching: (DubTake) -> Bool) async throws -> Shared {
        let folder = await database.dubTakesDirectory
        for _ in 0..<3 {
            // A source removed meanwhile ends the work; it is no fault of Drive's.
            _ = try await database.dubVideoHash(videoID)
            guard let take = try await database.fetchDubTakes(videoID: videoID).first(where: matching) else { return .nowhere }
            if Self.hasAudio(folder.appendingPathComponent(take.audioFile)) { return .here(take) }
            guard let driveID = take.driveFileID, !driveID.isEmpty else {
                // Without a team nobody else has it: it was removed from this Mac.
                let isShared = try await isShared(database)
                try Task.checkCancellation()
                return isShared ? .outOfReach("it has not been uploaded yet. The Mac that made it may be offline.") : .nowhere
            }
            try database.checkKept()
            // Download to a staging file: a failed transfer cannot replace good
            // local audio, and removal during the request must not resurrect it.
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
            defer { try? FileManager.default.removeItem(at: temporary) }
            var isStored = false
            do {
                try await download(driveID, temporary, database)
                try Task.checkCancellation()
                guard Self.hasAudio(temporary) else { throw ScriptError.invalid("The shared dub take contains no audio.") }
                try database.beginSaving()
                defer { database.endSaving() }
                isStored = try await database.storeSharedDubTake(take, sound: Data(contentsOf: temporary))
            } catch {
                try Task.checkCancellation()
                try database.checkKept()
                if error is CancellationError { throw error }
                ErrorLog.record("Dub", "Could not download a shared voice: \(error.localizedDescription)")
                return .outOfReach(GoogleDriveError.message(for: error))
            }
            try Task.checkCancellation()
            try database.checkKept()
            if isStored { return .here(take) }
        }
        return .outOfReach("your team keeps changing this line. Sync, then try again.")
    }

    /// One paid request, saved before anything can go wrong with it.
    private func buy(_ line: DubLine, id: String, source: DubTakeSource, voiceID: String, tagged: String?,
                     settings: ElevenLabsSettings, folder: URL, again: Bool, isAside: Bool,
                     database: Database) async throws -> DubTake {
        // Nowhere to keep it any more: not bought.
        try database.beginSaving()
        defer { database.endSaving() }
        // Nothing is paid for a video that was removed meanwhile.
        _ = try await database.dubVideoHash(source.videoID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let client = try client(), hearsContext = settings.delivery != nil && line.delivery?.context == true
        ElevenLabsDubUsage.current?.request(characters: (tagged ?? source.text).count)
        let response = try await client.speakWithTimestamps(text: tagged ?? source.text, voiceID: voiceID, model: settings.model,
                                                           before: hearsContext ? line.delivery?.before : nil,
                                                           after: hearsContext ? line.delivery?.after : nil, settings: settings)
        guard let audio = response.audio, !audio.isEmpty else {
            throw ScriptError.invalid("ElevenLabs returned no take audio.")
        }
        let temporary = folder.appendingPathComponent(UUID().uuidString + ".mp3")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try audio.write(to: temporary)
        guard Self.hasAudio(temporary) else { throw ScriptError.invalid("ElevenLabs returned an empty take.") }
        // Keep the original alignment when it describes the submitted text.
        // Normalized alignment can change words (e.g. numbers), so one that
        // differs only in letters or signs lends its word times.
        let clocks = [response.alignment, response.normalized_alignment].compactMap { $0 }
            .map { tagged == nil ? $0 : DubDelivery.untagged($0) }.filter(\.isValid)
        var alignment = clocks.first { DubTakeCutter.normalized($0.characters.joined()) == source.text }
            ?? clocks.lazy.compactMap { $0.fitted(to: source.text) }.first
        // Whoever pays for a whole sentence to hear part of it needs to know
        // where that part is: this Mac listens when ElevenLabs didn't say.
        if alignment == nil { alignment = await timing(temporary, source) }
        if again {
            // With no usable clock, one that says only which voice it is.
            if alignment == nil { alignment = DubTakeAlignment(characters: [], starts: [], ends: []) }
            alignment?.reading = String(UUID().uuidString.prefix(8))
        }
        if let shared = DubSharedWords.of(line, database: await database.path) {
            // Without a clock the team still needs the words, or it pays for its own.
            if alignment == nil { alignment = DubTakeAlignment(characters: [], starts: [], ends: []) }
            alignment?.words = shared
        }
        // A part of a line needs the clock: without it the voice there is stays.
        let isUncut = again && !Self.fullSpan(line, source: source) && DubTakeCutter.timeRange(text: source.text, alignment: alignment,
            rowStart: source.rowStart, rowEnd: source.rowEnd, start: line.sourceStart, end: line.sourceEnd, words: source.words) == nil
        var take = DubTake(id: id, source: source, speakerKey: line.speakerKey, text: source.text,
            voice: line.voice, model: settings.model, settingsHash: DubTake.settingsHash(settings),
            audioFile: id + ".caf", alignment: alignment, edited: false)
        let converted = folder.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: converted) }
        try await FFmpeg.run(SiriDubSynthesizer.conversionArguments(input: temporary, output: converted, rate: 1),
                             timeout: SiriDubSynthesizer.timeout, purpose: "Save dub take")
        guard Self.hasAudio(converted) else { throw ScriptError.invalid("ElevenLabs returned an empty take.") }
        // Re-check removal after the network/ffmpeg awaits, before publishing anything.
        _ = try await database.dubVideoHash(source.videoID)
        if isAside || isUncut {
            take.audioFile = converted.lastPathComponent
            take.audioFile = try await database.keepDubTakeVersion(take)
            if isUncut {
                throw ScriptError.invalid("ElevenLabs did not say when each word is spoken, so this part of the line could not be cut out. The voice it had is kept.")
            }
        } else {
            // Words from Nano are not a review: taken back there, they must not return.
            try await database.publishDubTake(take, sound: Data(contentsOf: converted), keepsReview: line.wordsEdit == nil)
            do { try await database.keepDubTakeVersion(take) }
            catch { ErrorLog.record("Dub", "Could not keep a copy of a paid voice: \(error.localizedDescription)") }
        }
        return take
    }

    /// The voices these words have on this Mac, the first one made first,
    /// and which of them the line says now.
    @concurrent
    nonisolated static func readings(of line: DubLine, versions: [DubTake], folder: URL,
                                     settings: ElevenLabsSettings) async -> [DubTake] {
        guard ElevenLabsVoices.isElevenLabs(line.voice), let source = requestSource(line) else { return [] }
        let settings = settings.saying(line)
        var known: Set<String?> = []
        return versions.filter {
            matches($0, source: source, voice: line.voice, settings: settings) && hasAudio(folder.appendingPathComponent($0.audioFile))
                && known.insert($0.alignment?.reading).inserted
        }.reversed()
    }

    /// The line's voice is there but could not be cut to its part of the
    /// words, so that part is said on its own, plainly.
    func isUncut(_ line: DubLine, database: Database) async throws -> Bool {
        guard let source = Self.requestSource(line), !Self.fullSpan(line, source: source) else { return false }
        let settings = settings().saying(line), folder = await database.dubTakesDirectory
        return try await (database.fetchDubTakes(videoID: source.videoID) + database.fetchDubTakeVersions(videoID: source.videoID)).contains {
            Self.matches($0, source: source, voice: line.voice, settings: settings) && Self.hasAudio(folder.appendingPathComponent($0.audioFile))
        }
    }

    /// Puts one of a line's own voices back in its place. Free.
    func use(_ version: DubTake, database: Database) async throws {
        let folder = await database.dubTakesDirectory
        let lock = folder.path + "/" + version.id
        try await acquire(lock)
        defer { release(lock) }
        try Task.checkCancellation()
        try database.beginSaving()
        defer { database.endSaving() }
        guard let current = try await database.fetchDubTakes(videoID: version.source.videoID).first(where: { $0.id == version.id }) else {
            throw ScriptError.invalid("The line's voice was removed.")
        }
        if Self.hasAudio(folder.appendingPathComponent(current.audioFile)) { try await database.keepDubTakeVersion(current) }
        let voice = try Data(contentsOf: folder.appendingPathComponent(version.audioFile))
        var take = version
        take.audioFile = version.id + ".caf"
        take.edited = current.edited
        take.speakerKey = current.speakerKey
        take.driveFileID = nil
        try await database.publishDubTake(take, sound: voice)
        await DubTakeDrive.shared.enqueue(take, database: database)
    }

    nonisolated static func hasAudio(_ url: URL) -> Bool {
        (try? DubSynthesizer.fileDuration(of: url)) ?? 0 > 0
    }

    @concurrent
    nonisolated static func fitted(_ input: URL, rate: Double, directory: URL = DubSynthesizer.cacheDirectory) async throws -> URL {
        let output = directory.appendingPathComponent(DubTake.digest([input.lastPathComponent, String(rate)]) + ".caf")
        if hasAudio(output) { return output }
        let temporary = directory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await FFmpeg.run(SiriDubSynthesizer.conversionArguments(input: input, output: temporary, rate: rate),
                             timeout: SiriDubSynthesizer.timeout, purpose: "Fit dub take")
        try Task.checkCancellation()
        guard hasAudio(temporary) else { throw ScriptError.invalid("The fitted take contains no audio.") }
        if !hasAudio(output) {
            try Data(contentsOf: temporary).write(to: output, options: .atomic)
        }
        return output
    }

    @concurrent
    nonisolated static func applyingReviews(_ lines: [DubLine], database: Database) async throws -> [DubLine] {
        var result = lines
        var byVideo: [Int64: [DubTake]] = [:]
        for index in result.indices {
            guard var source = result[index].takeSource else { continue }
            if byVideo[source.videoID] == nil { byVideo[source.videoID] = try await database.fetchDubTakes(videoID: source.videoID) }
            let line = result[index]
            let edited = (byVideo[source.videoID] ?? []).filter {
                $0.edited && $0.source.transcriptionKey == source.transcriptionKey && $0.source.language == source.language
            }
            // Exact-span corrections win over the whole row's wording.
            let take = edited.first { $0.source.rowStart == line.sourceStart && $0.source.rowEnd == line.sourceEnd }
                ?? edited.first { $0.source.rowStart == source.rowStart && $0.source.rowEnd == source.rowEnd }
            // Words given in Nano are newer (a later review changes them there too).
            if let take, line.wordsEdit == nil {
                if take.source.rowStart == source.rowStart && take.source.rowEnd == source.rowEnd {
                    if DubTakeCutter.normalized(source.text) != DubTakeCutter.normalized(take.text) { source.wordsJSON = nil }
                    source.text = take.text
                    result[index].takeSource = source
                    // A cut sentence keeps the words heard in its clip; an
                    // uncut one is said whole, however tight the clip.
                    result[index].text = line.cut.map { $0.isCut ? line.text : take.text } ?? DubTakeCutter.text(take.text, rowStart: source.rowStart, rowEnd: source.rowEnd,
                                                           start: line.sourceStart, end: line.sourceEnd, words: source.words)
                } else {
                    result[index].text = take.text
                    result[index].takeIsOverride = true
                }
                result[index].speakerKey = take.speakerKey
                result[index].reviewedEarlier = true
            }
            if let speaker = try await database.dubSpeakerOverride(source) {
                result[index].speakerKey = speaker
                result[index].reviewedEarlier = true
            }
            result[index].plannedText = result[index].text
            result[index].plannedSpeaker = result[index].speakerKey
        }
        return result.filter { !DubTakeCutter.normalized($0.text).isEmpty }
    }

    private func acquire(_ key: String) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if waiters[key] == nil { waiters[key] = []; return }
            try await withCheckedThrowingContinuation { continuation in
                waiters[key, default: []].append((id, continuation))
            }
        } onCancel: { Task { await self.cancelWaiter(id, key: key) } }
    }

    private func release(_ key: String) {
        guard var queued = waiters[key], !queued.isEmpty else { waiters[key] = nil; return }
        let next = queued.removeFirst()
        waiters[key] = queued
        next.1.resume()
    }

    private func cancelWaiter(_ id: UUID, key: String) {
        guard let index = waiters[key]?.firstIndex(where: { $0.0 == id }),
              let waiter = waiters[key]?.remove(at: index) else { return }
        waiter.1.resume(throwing: CancellationError())
    }
}
