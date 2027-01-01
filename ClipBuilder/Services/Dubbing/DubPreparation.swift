import Foundation
import Synchronization

/// The same strict translation, voice and measured-fit pipeline for every entry point.
nonisolated enum DubPreparation {
    struct Speech: Sendable {
        var voices: @Sendable (String) async -> [DubSynthesizer.Voice]
        var synthesize: @Sendable (String, String, Double) async throws -> URL
        var duration: @Sendable (URL) async throws -> Double
        var synthesizeDraft: @Sendable (String, String, Double) async throws -> URL = {
            try await ElevenLabsDubSynthesizer.shared.synthesize(text: $0, voice: $1, rate: $2,
                directory: DubSynthesizer.cacheDirectory, model: "eleven_flash_v2_5")
        }
        /// Whether the final model's audio for this text and voice is already
        /// paid for and on disk, so a review need not buy a draft of it.
        var hasFinalAudio: @Sendable (String, String) async -> Bool = { _, _ in false }

        static let mac = Speech(voices: { DubSynthesizer.installedVoices(language: $0) },
            synthesize: { try await DubSynthesizer.shared.synthesize(text: $0, voice: $1, rate: $2) },
            duration: { try await DubSynthesizer.shared.duration(of: $0) })

        /// Siri voices that are downloaded and have their shortcut. Synthesis
        /// goes through the shared synthesizer, which routes Siri identifiers
        /// to the shortcut and keeps one cache folder for the mixer.
        static let siri = Speech(voices: { await SiriDubVoices.readyVoices(language: $0) },
            synthesize: mac.synthesize, duration: mac.duration)

        static let elevenLabs = Speech(voices: {
            await DubLanguageChoices.voices(engine: .elevenLabs, language: $0)
        }, synthesize: mac.synthesize, duration: mac.duration, hasFinalAudio: {
            await ElevenLabsDubSynthesizer.shared.hasFinalAudio(text: $0, voice: $1, directory: DubSynthesizer.cacheDirectory)
        })

        static func forEngine(_ engine: DubVoiceEngine?) -> Speech {
            switch engine ?? .mac {
            case .mac: mac
            case .siri: siri
            case .elevenLabs: elevenLabs
            }
        }
    }

    struct Prepared: Equatable, Sendable {
        var document: TimelineDocument
        var settings: DubSettings
        var lines: [DubLine]
        /// Keep the planned slots: measured speech duration must never become the next slot.
        var slots: [UUID: Double]
        var overlaps: Set<UUID>
        var speakerNames: [String: String] = [:]
        /// People seen in the dubbed videos, for correcting who says a line.
        var speakerChoices: [String] = []
        /// Speaker key → gender from the person's descriptor; voices must match it.
        var speakerGenders: [String: DubVoiceGender] = [:]
        /// How much longer this language's version is than the original, to
        /// keep whole sentences; nil when its clips are the original's.
        var addedSeconds: Double? = nil
    }

    static func resolvedDocument(_ document: TimelineDocument, scenes: [SceneRecord]) -> TimelineDocument {
        var result = document
        let scenesByID = Dictionary(uniqueKeysWithValues: scenes.map { ($0.id, $0) })
        for index in result.videoTrack.indices {
            let clip = result.videoTrack[index]
            let start: Double
            let duration: Double
            let path: String
            if let sceneID = clip.sceneID, let scene = scenesByID[sceneID] {
                start = clip.sourceStart ?? scene.startTime
                duration = clip.duration > 0 ? clip.duration : (scene.duration * 10).rounded() / 10
                path = scene.videoPath
            } else if let file = clip.videoFile, let sourceStart = clip.sourceStart {
                start = sourceStart
                duration = clip.duration > 0 ? clip.duration : max(0, (clip.sourceEnd ?? start) - start)
                path = file
            } else { continue }
            // Match the renderer's source pass, before it splits clips at crop blocks.
            // A crop-boundary piece must never replace the original speech range.
            result.videoTrack[index].sourceStart = start
            result.videoTrack[index].sourceEnd = start + (clip.hold == true ? 0 : duration * clip.effectiveSpeed)
            result.videoTrack[index].duration = duration
            result.videoTrack[index].videoFile = path
            result.videoTrack[index].speed = clip.hold == true ? nil : clip.effectiveSpeed
            result.videoTrack[index].track = min(max(0, clip.track), TimelineDocument.maxTracks - 1)
        }
        return result
    }

    @concurrent
    static func prepare(document: TimelineDocument, scenes: [SceneRecord], settings: DubSettings,
                        database: Database, ai: AIService, words: [DubWord] = [], speech: Speech = .mac,
                        onDevice: TranscriptTranslator.InstalledTranslation = TranscriptTranslator.translateInstalled,
                        log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Prepared {
        let document = resolvedDocument(document, scenes: scenes)
        let videos = try await database.fetchVideos()
        var clipsByVideo: [Int64: [TimelineClip]] = [:]
        for clip in document.videoTrack where clip.hold != true && !clip.muted && !clip.bumper && !clip.isCutaway {
            guard !(document.trackSettings[safe: clip.track]?.muted ?? false), clip.duration > 0 else { continue }
            let scene = scenes.first { $0.id == clip.sceneID }
            guard let videoID = scene?.videoID ?? videos.first(where: { $0.path == clip.videoFile })?.id,
                  clip.sourceStart != nil else {
                throw DubTranslationGate.failure(language: settings.language,
                    file: clip.videoFile.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "clip")
            }
            clipsByVideo[videoID, default: []].append(clip)
        }
        var rows: [UUID: [TranscriptRow]] = [:]
        var turns: [UUID: [SpeakerTurn]] = [:]
        var originals: [UUID: [TranscriptRow]] = [:]
        var choices: [String] = []
        var alreadySpoken: [String] = []
        var ownSpeechClips: [String] = []
        for videoID in clipsByVideo.keys.sorted() {
            try Task.checkCancellation()
            let clips = clipsByVideo[videoID] ?? []
            let file = videos.first { $0.id == videoID }?.filename
                ?? scenes.first { $0.videoID == videoID }?.videoFilename ?? "clip"
            log("Translating \(file)…")
            let translated = try await DubTranslationGate.ensure(videoID: videoID, file: file,
                ranges: clips.compactMap { clip in
                    guard let start = clip.sourceStart, let end = clip.sourceEnd, end > start else { return nil }
                    return start..<end
                }, language: settings.language, ai: ai, database: database, onDevice: onDevice, log: { log($0) })
            // Every line of this video is already spoken in the dub
            // language: its own speech plays, nothing is translated.
            if translated.isEmpty {
                log("\(file) is already spoken in \(settings.language): not dubbed")
                alreadySpoken.append(file)
                for clip in clips where !ownSpeechClips.contains(clip.originKey) { ownSpeechClips.append(clip.originKey) }
                continue
            }
            let roster = try await database.fetchVideoPeople(videoID: videoID)
            for person in roster where !person.key.isEmpty && !choices.contains(person.key) { choices.append(person.key) }
            let speakers = DubPlanning.namingTurns(try await database.fetchSpeakerTurns(videoID: videoID), roster: roster)
            let spoken = try await database.fetchTranscripts(videoID: videoID).filter { !$0.isTranslation }
            for clip in clips { rows[clip.uid] = translated; turns[clip.uid] = speakers; originals[clip.uid] = spoken }
        }
        if rows.isEmpty, !alreadySpoken.isEmpty {
            throw ScriptError.invalid("Nothing to dub: \(alreadySpoken.joined(separator: ", ")) "
                + (alreadySpoken.count == 1 ? "is" : "are") + " already spoken in \(settings.language).")
        }
        let people = try await database.fetchPeople()
        let names = Dictionary(uniqueKeysWithValues: people.map { ($0.key, $0.displayName) })
        await DubSharedWords.bringIn(videoIDs: Set(clipsByVideo.keys), database: database)
        // The whole passage at once, by the AI. Without it the transcript's translation is said.
        var edits = DubLineEdits.load(DubLineEdits.file(database: database.path))
        do {
            edits = try await DubPassages.ensure(document: document, rows: rows, originals: originals, turns: turns, language: settings.language,
                                                 names: names, words: words, ai: ai, database: database, log: log)
        } catch {
            if error is CancellationError { throw error }
            try Task.checkCancellation()
            log("Dub: could not translate the passages (\(error.userMessage)); using the transcript's translation")
        }
        // Before any voice is bought: a sentence its clip cuts is said as the words heard.
        // Words the user wrote in Nano are said as written, and never translated.
        let phrases = try await DubClipPhrases.translated(
            DubLineEdits.applied(to: DubClipPhrases.find(document: document, rows: rows, originals: originals, language: settings.language),
                                 document: document, rows: rows, language: settings.language,
                                 edits: edits),
            language: settings.language, file: DubClipPhrases.file(database: database.path), ai: ai,
            onDevice: onDevice, log: log)
        let genders = Dictionary(uniqueKeysWithValues: people.map { ($0.key, DubVoiceGender.inferred(from: $0.descriptor)) })
        var prepared = try await synthesize(document: document, rows: rows, turns: turns,
                                             settings: settings, speech: speech, genders: genders, database: database,
                                             phrases: phrases, originals: originals,
                                             expressions: { try await DubDelivery.ensure($0, names: names, ai: ai,
                                                                                         file: DubDelivery.file(database: database.path), log: log) },
                                             log: log)
        prepared.speakerNames = names
        prepared.speakerChoices = choices
        prepared.settings.ownSpeechClips = ownSpeechClips.isEmpty ? nil : ownSpeechClips
        prepared.speakerGenders = genders
        return prepared
    }

    /// An empty ElevenLabs list means no key, a failed voice fetch, or no
    /// voice for the language. The Mac "install voices" advice fits none of them.
    static func elevenLabsSetupMessage(language: String) -> String {
        let name = DubLanguageChoices.name(language)
        return "No ElevenLabs voices for \(name). Add your ElevenLabs key in Settings > AI, "
            + "or set Voices to Mac voices in the Audio settings."
    }

    /// Best installed voices go out first (they arrive ranked), one per
    /// speaker, round-robin within the speaker's gender: a male speaker never
    /// gets a female voice or the reverse, even a remembered one, as long as a
    /// voice of his or her gender is installed. A remembered clone always stays. Unknown genders use any voice.
    static func assigningVoices(lines: [DubLine], settings: DubSettings,
                               installed: [DubSynthesizer.Voice],
                               genders: [String: DubVoiceGender] = [:]) throws -> DubSettings {
        guard !installed.isEmpty else {
            throw ScriptError.invalid("Install voices in System Settings › Accessibility › Spoken Content")
        }
        var result = settings
        var next: [DubVoiceGender: Int] = [:]
        var assigned: Set<String> = []
        for key in lines.map(\.speakerKey) where assigned.insert(key).inserted {
            let gender = genders[key] ?? .unknown
            var pool = installed.filter { gender == .unknown || $0.gender == gender }
            if pool.isEmpty { pool = installed }
            // A clone was chosen by hand, and often has no gender on ElevenLabs.
            let keeps = installed.contains { $0.identifier == result.voices[key] && $0.isCloned }
            if !keeps, !pool.contains(where: { $0.identifier == result.voices[key] }) {
                let index = next[gender, default: 0]
                result.voices[key] = pool[index % pool.count].identifier
                next[gender] = index + 1
            }
        }
        return result
    }

    /// The lines told how to be said, with the voice and model chosen now.
    @concurrent
    static func directed(_ lines: [DubLine], settings: DubSettings, elevenLabs: ElevenLabsSettings? = nil,
                         expressions: (@Sendable ([DubLine]) async throws -> DubDelivery.Stored)?,
                         log: @escaping @Sendable (String) -> Void) async throws -> [DubLine] {
        var asked = DubDelivery.Asked()
        if settings.engine == .elevenLabs, settings.context == true || settings.expressive == true {
            asked = .init(context: settings.context, expressive: settings.expressive, engine: settings.engine,
                          model: (elevenLabs ?? SettingsStore.loadSettings().ai.elevenLabs ?? ElevenLabsSettings()).model)
            if asked.isPlain { log("Dub: matching the conversation and expressive voices need Eleven v4; the lines are said plainly") }
        }
        return DubDelivery.planned(lines, asked: asked, spoken: asked.expressive ? try await expressions?(lines) ?? [:] : [:])
    }

    /// A teammate's clone may be absent from this account's voice list, but its
    /// paid take is still playable. Keep that remembered voice when all of its
    /// lines can be reused; missing speech still needs an available voice.
    @concurrent
    static func includingReusableVoices(_ installed: [DubSynthesizer.Voice], lines: [DubLine], settings: DubSettings,
                                        genders: [String: DubVoiceGender] = [:], database: Database?,
                                        elevenLabs: ElevenLabsSettings? = nil) async throws -> [DubSynthesizer.Voice] {
        guard settings.engine == .elevenLabs, let database else { return installed }
        var result = installed
        for (speaker, voice) in settings.voices where ElevenLabsVoices.isElevenLabs(voice)
            && !result.contains(where: { $0.identifier == voice }) {
            let lines = lines.filter { $0.speakerKey == speaker }
            guard !lines.isEmpty else { continue }
            let estimate = try await ElevenLabsDubUsage.estimate(lines: lines, voices: [speaker: voice],
                database: database, settings: elevenLabs)
            guard estimate.characters == 0 else { continue }
            result.append(.init(identifier: voice, language: settings.language, name: "Shared voice",
                                gender: genders[speaker] ?? .unknown))
        }
        return result
    }

    @concurrent
    static func synthesize(document: TimelineDocument, rows: [UUID: [TranscriptRow]],
                           turns: [UUID: [SpeakerTurn]], settings: DubSettings, speech: Speech = .mac,
                           genders: [String: DubVoiceGender] = [:], database: Database? = nil,
                           preview: Bool = false, phrases: DubClipPhrases.Found = [:],
                           originals: [UUID: [TranscriptRow]] = [:],
                           expressions: (@Sendable ([DubLine]) async throws -> DubDelivery.Stored)? = nil,
                           log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Prepared {
        var lines = DubPlanning.lines(document: document, rows: rows, turns: turns, settings: settings, phrases: phrases)
        lines = DubPacing.planned(lines, document: document, originals: originals)
        if let database {
            lines = try await DubTakeStore.applyingReviews(lines, database: database)
        }
        guard !lines.isEmpty else { throw ScriptError.invalid("No translated speech in this timeline's audible clips.") }
        lines = try await directed(lines, settings: settings, expressions: expressions, log: log)
        let installed = try await includingReusableVoices(await speech.voices(settings.language), lines: lines,
            settings: settings, genders: genders, database: database)
        if settings.engine == .siri, installed.isEmpty {
            throw ScriptError.invalid(SiriDubVoices.setupMessage(language: settings.language))
        }
        if settings.engine == .elevenLabs, installed.isEmpty {
            throw ScriptError.invalid(elevenLabsSetupMessage(language: settings.language))
        }
        let settings = try assigningVoices(lines: lines, settings: settings, installed: installed, genders: genders)
        let freezes = DubFreezes.intervals(in: document)
        let slots = Dictionary(uniqueKeysWithValues: lines.indices.map { index in
            (lines[index].id, DubPlanning.slot(for: lines[index], next: lines[safe: index + 1], freezes: freezes))
        })
        let overlaps = Set(lines.filter(\.tight).map(\.id))
        if settings.engine == .elevenLabs {
            let estimate = try await ElevenLabsDubUsage.estimate(lines: lines, voices: settings.voices, database: database)
            log(estimate.caption)
        }
        let planned = lines
        lines = try await ElevenLabsDubUsage.withLogging(enabled: settings.engine == .elevenLabs, log: log) {
            let limit = settings.engine == .elevenLabs
                ? (SettingsStore.loadSettings().ai.elevenLabs ?? ElevenLabsSettings()).concurrency : 1
            return try await fitLines(planned, settings: settings, slots: slots, overlaps: overlaps,
                                      speech: speech, limit: limit, database: database, preview: preview, log: log)
        }
        return Prepared(document: document, settings: settings, lines: lines, slots: slots, overlaps: overlaps)
    }

    /// BoundedConcurrency preserves input order; progress counts completions,
    /// since remote requests can finish in a different order from the lines.
    @concurrent
    static func fitLines(_ lines: [DubLine], settings: DubSettings, slots: [UUID: Double], overlaps: Set<UUID>,
                         speech: Speech, limit: Int, database: Database? = nil,
                         preview: Bool = false,
                         log: @escaping @Sendable (String) -> Void) async throws -> [DubLine] {
        let completed = Mutex(0)
        return try await BoundedConcurrency.map(lines, limit: limit) { index, line in
            try Task.checkCancellation()
            log("Dub line \(index + 1) of \(lines.count)")
            var line = line
            line.voice = settings.voices[line.speakerKey] ?? ""
            let fitted = try await fit(line, slot: slots[line.id] ?? 0,
                                       overlapping: overlaps.contains(line.id), speech: speech, database: database, preview: preview)
            completed.withLock { count in
                count += 1
                log("PROGRESS: \(Double(count) / Double(lines.count))")
            }
            return fitted
        }
    }

    @concurrent
    static func fit(_ line: DubLine, slot: Double, overlapping: Bool, speech: Speech = .mac,
                    database: Database? = nil, preview: Bool = false,
                    takeStore: DubTakeStore = .shared,
                    directory: URL = DubSynthesizer.cacheDirectory) async throws -> DubLine {
        var result = line
        result.rate = 1
        result.takeID = nil
        result.takeReading = nil
        result.draft = nil
        result.pacing?.made = nil
        let take: (line: DubLine, url: URL)?
        // Only looked for: with no tags chosen yet, no voice there is can be its own.
        let isPending = preview && DubDelivery.isPending(line)
        if !isPending, let database, ElevenLabsVoices.isElevenLabs(line.voice) {
            take = try await takeStore.audio(for: line, database: database, directory: directory, reuseOnly: preview)
        } else { take = nil }
        if let take { result = take.line; result.rate = 1; result.draft = nil; result.pacing?.made = nil }
        // A line with no take can still have its final audio cached (a
        // fragment spoken before takes could cut it): that is free, a draft is not.
        var isDraft = preview && ElevenLabsVoices.isElevenLabs(line.voice) && take == nil
        // The plain voice there is of a line said another way is not its voice.
        var isPlain = !isPending && line.delivery?.style(for: DubDelivery.said(line)) == nil
        if isDraft, !isPlain, !isPending, let database { isPlain = try await takeStore.isUncut(line, database: database) }
        if isDraft, isPlain, await speech.hasFinalAudio(line.text, line.voice) { isDraft = false }
        let synthesize = isDraft ? speech.synthesizeDraft : speech.synthesize
        result.draft = isDraft ? true : nil
        var url: URL
        if let take { url = take.url }
        else { url = try await synthesize(line.text, line.voice, 1) }
        var duration = try await speech.duration(url)
        guard duration.isFinite, duration > 0 else { throw ScriptError.invalid("The Mac voice returned an empty dub line.") }
        let fit = DubPlanning.fit(duration: duration, slot: slot)
        if fit.rate > 1 {
            try Task.checkCancellation()
            result.rate = fit.rate
            if let take { url = try await DubTakeStore.fitted(take.url, rate: fit.rate, directory: directory) }
            else { url = try await synthesize(line.text, line.voice, fit.rate) }
            duration = try await speech.duration(url)
        }
        try Task.checkCancellation()
        // Shorter than the original speaks: slowed a little, its phrases where
        // the original's are. A voice that cannot be paced plays as it is.
        var isPaced = false
        if result.rate == 1, duration <= slot, let pacing = result.pacing, pacing.span <= slot + 0.05 {
            do {
                if let paced = try await DubPacing.render(url, pacing, in: directory) {
                    duration = try DubSynthesizer.fileDuration(of: paced.url)
                    isPaced = true
                    url = paced.url
                    result.pacing = paced.pacing
                }
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                ErrorLog.record("Dub", "Could not pace a short line: \(error.localizedDescription)")
            }
        }
        guard duration.isFinite, duration > 0 else { throw ScriptError.invalid("The Mac voice returned an empty dub line.") }
        // A paced voice ends with the original, give or take FFmpeg's rounding:
        // never a reason to speed it up again.
        result.stretch = isPaced ? 1 : min(1.15, max(1, duration / max(0.001, slot)))
        result.duration = duration / result.stretch
        result.tight = overlapping || (!isPaced && result.duration > slot + 1e-9)
        result.audio = url.lastPathComponent
        return result
    }

    private struct NotMade: Error {}

    /// The line with the voice it already has, fitted as it will be heard;
    /// nil when that voice would have to be made. Never buys anything and
    /// never starts a voice engine.
    @concurrent
    static func made(_ line: DubLine, slot: Double, overlapping: Bool, speech: Speech = .mac, database: Database?,
                     takeStore: DubTakeStore = .shared, directory: URL = DubSynthesizer.cacheDirectory) async throws -> DubLine? {
        var only = speech
        only.synthesize = { text, voice, rate in
            let isMade = ElevenLabsVoices.isElevenLabs(voice) ? await speech.hasFinalAudio(text, voice)
                : DubSynthesizer.hasFreeAudio(text: text, voice: voice, directory: directory)
            guard isMade else { throw NotMade() }
            return try await speech.synthesize(text, voice, rate)
        }
        only.synthesizeDraft = { _, _, _ in throw NotMade() }
        do {
            let found = try await fit(line, slot: slot, overlapping: overlapping, speech: only, database: database, preview: true,
                                      takeStore: takeStore, directory: directory)
            return found.draft == true ? nil : found
        } catch is NotMade {
            return nil
        }
    }

    /// Final takes remain untouched. Drafts resolve takes again in case another
    /// job or teammate completed the same row while this review was open.
    @concurrent
    static func finalize(_ prepared: Prepared, database: Database?, speech: Speech? = nil,
                         takeStore: DubTakeStore = .shared,
                         log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Prepared {
        var result = prepared
        let speech = speech ?? .forEngine(prepared.settings.engine)
        let drafts = prepared.lines.filter { $0.draft == true }
        for (index, line) in drafts.enumerated() {
            try Task.checkCancellation()
            log("Final dub line \(index + 1) of \(drafts.count)")
            let final = try await fit(line, slot: prepared.slots[line.id] ?? 0,
                overlapping: prepared.overlaps.contains(line.id), speech: speech, database: database, takeStore: takeStore)
            if let position = result.lines.firstIndex(where: { $0.id == line.id }) { result.lines[position] = final }
            log("PROGRESS: \(Double(index + 1) / Double(drafts.count))")
        }
        return result
    }

    @concurrent
    static func reopening(document: TimelineDocument, scenes: [SceneRecord], settings: DubSettings,
                          lines: [DubLine], speakerNames: [String: String],
                          speakerChoices: [String] = [], database: Database? = nil) async -> Prepared {
        let document = resolvedDocument(document, scenes: scenes)
        // Legacy timelines predate row metadata. Resolve it before accepting
        // review corrections, without changing the saved wording or timing.
        var lines = lines
        if let database {
            do { lines = try await attachingSources(lines, document: document, settings: settings, database: database) }
            catch { ErrorLog.record("Dub", "Could not resolve earlier dub rows: \(error.localizedDescription)") }
        }
        // A clip sped up or slowed since: its original speaks at other times.
        lines = lines.map { line in
            var line = line
            line.pacing = line.pacing?.at(speed: playbackClip(for: line, document: document)?.effectiveSpeed ?? 1)
            return line
        }
        // Reconstruct planned spans from source times, never from synthesized durations.
        let freezes = DubFreezes.intervals(in: document)
        let planned = lines.sorted { $0.start < $1.start }.map { line in
            var planned = line
            planned.start = DubFreezes.motionTime(line.start, freezes: freezes)
            let speed = playbackClip(for: line, document: document)?.effectiveSpeed ?? 1
            planned.duration = (line.sourceEnd - line.sourceStart) / speed
            return planned
        }
        let slots = Dictionary(uniqueKeysWithValues: planned.indices.map {
            (planned[$0].id, DubPlanning.slot(for: planned[$0], next: planned[safe: $0 + 1]))
        })
        let overlaps = Set(planned.filter { line in
            planned.contains { $0.id != line.id && $0.start < line.start + line.duration && line.start < $0.start + $0.duration }
        }.map(\.id))
        return Prepared(document: document, settings: settings, lines: lines, slots: slots,
                        overlaps: overlaps, speakerNames: speakerNames, speakerChoices: speakerChoices)
    }

    @concurrent
    static func attachingSources(_ lines: [DubLine], document: TimelineDocument, settings: DubSettings,
                                 database: Database) async throws -> [DubLine] {
        guard lines.contains(where: { $0.takeSource == nil }) else { return lines }
        let videos = try await database.fetchVideos()
        var rows: [Int64: [TranscriptRow]] = [:]
        var result = lines
        for index in result.indices where result[index].takeSource == nil {
            let line = result[index]
            guard let clip = playbackClip(for: line, document: document),
                  let videoID = videos.first(where: { $0.path == clip.videoFile })?.id else { continue }
            if rows[videoID] == nil { rows[videoID] = try await database.fetchTranscripts(videoID: videoID) }
            guard let row = rows[videoID]?.translations(into: settings.language).first(where: {
                $0.startTime <= line.sourceStart && $0.endTime >= line.sourceEnd
            }) else { continue }
            result[index].takeSource = DubTakeSource(videoID: videoID, transcriptionKey: row.transcriptionKey ?? "",
                rowStart: row.startTime, rowEnd: row.endTime, language: row.language, text: row.text, wordsJSON: row.wordsJSON)
            result[index].plannedText = line.text
            result[index].plannedSpeaker = line.speakerKey
        }
        return result
    }

    /// UIDs are session-local. A reopened document finds the audible source at the line's absolute time.
    static func playbackClip(for line: DubLine, document: TimelineDocument) -> TimelineClip? {
        let clips = document.videoTrack.filter {
            $0.hold != true && !$0.muted && !$0.bumper && !$0.isCutaway && $0.startTime <= line.start
                && line.start < $0.startTime + $0.duration
                && !(document.trackSettings[safe: $0.track]?.muted ?? false)
        }
        return clips.first { clip in
            guard let start = clip.sourceStart else { return false }
            return abs(start + (line.start - clip.startTime) * clip.effectiveSpeed - line.sourceStart) < 0.05
        } ?? clips.min { $0.track < $1.track }
    }
}
