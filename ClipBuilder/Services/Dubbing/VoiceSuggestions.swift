import Foundation

/// A voice one speaker was dubbed with in one video, and where in the video
/// they say those lines.
nonisolated struct DubVoiceUse: Sendable, Equatable {
    var speakerKey: String
    var voice: String
    var videoID: Int64
    var spans: [Range<Double>]
}

/// Someone in other footage whose voice sounds like a speaker's.
nonisolated struct VoiceLookalike: Sendable, Equatable {
    var speakerKey: String
    /// Set for a speaker nobody has named: their key ("speaker-1") means
    /// someone else in every other video.
    var videoID: Int64?
    var score: Double
}

/// The voice picker's Suggested section: voices that belong to this speaker.
/// Pure rules; `VoiceLookalikes` listens to the audio.
nonisolated enum VoiceSuggestions {
    struct Suggestion: Equatable, Sendable {
        var voice: String
        /// "Dub voice for Alice Pereira", "Sounds like Johnny Walker".
        var reason: String
    }

    struct Context: Sendable {
        var people: [(key: String, name: String)] = []
        /// Person key to ElevenLabs voice id, from the profile.
        var clones: [String: String] = [:]
        /// Speaker key to the voice of the last accepted dub.
        var accepted: [String: String] = [:]
        /// Most recent first.
        var history: [DubVoiceUse] = []
        var filenames: [Int64: String] = [:]
        /// The videos being dubbed now: their takes prove nothing, since a
        /// voice handed out automatically leaves takes too.
        var currentVideoIDs: Set<Int64> = []
    }

    static let limit = 4

    /// Best first. `choices` are the voices on offer; nothing else is suggested.
    static func suggest(for speaker: String, choices: [VoiceChoice], context: Context,
                        lookalikes: [VoiceLookalike] = []) -> [Suggestion] {
        let offered = Dictionary(choices.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [Suggestion] = []
        func add(_ voice: String?, _ reason: String) {
            guard let voice, offered[voice] != nil, result.count < limit,
                  !result.contains(where: { $0.voice == voice }) else { return }
            result.append(Suggestion(voice: voice, reason: reason))
        }
        /// A clone made from someone else, so using it says nothing about who speaks.
        func belongsElsewhere(_ voice: String, _ keys: Set<String>) -> Bool {
            offered[voice].map { !$0.personIsGuess && $0.personKey.map { !keys.contains($0) } ?? false } ?? false
        }
        func addVoices(of keys: [String], lastUsed: String, cloned: String, usedIn: (String) -> String) {
            let same = Set(keys)
            for key in keys { add(context.accepted[key], lastUsed) }
            for key in keys { add(context.clones[key].map { ElevenLabsVoices.identifierPrefix + $0 }, cloned) }
            for use in context.history where same.contains(use.speakerKey) && !context.currentVideoIDs.contains(use.videoID) {
                // Stock voices are handed out automatically; only a clone says who it is for.
                guard offered[use.voice]?.isCloned == true, !belongsElsewhere(use.voice, same) else { continue }
                add(use.voice, usedIn(context.filenames[use.videoID] ?? "another video"))
            }
            for choice in choices where choice.isCloned && !choice.personIsGuess && choice.personKey.map(same.contains) == true {
                add(choice.id, cloned)
            }
        }

        if let name = context.name(speaker) {
            addVoices(of: context.sameNamed(speaker), lastUsed: "Dub voice for \(name)", cloned: "Cloned from \(name)",
                      usedIn: { "Used in \($0)" })
            let same = Set(context.sameNamed(speaker))
            for choice in choices where choice.personIsGuess && choice.personKey.map(same.contains) == true {
                add(choice.id, "Might be \(name)")
            }
        }
        for match in lookalikes.sorted(by: { $0.score > $1.score }) {
            if let videoID = match.videoID {
                let file = context.filenames[videoID] ?? "another video"
                for use in context.history where use.videoID == videoID && use.speakerKey == match.speakerKey
                    && !belongsElsewhere(use.voice, []) {
                    add(use.voice, "Sounds like a speaker in \(file)")
                }
            } else if let name = context.name(match.speakerKey) {
                let reason = "Sounds like \(name)"
                addVoices(of: context.sameNamed(match.speakerKey), lastUsed: reason, cloned: reason, usedIn: { _ in reason })
            }
        }
        return result
    }
}

extension VoiceSuggestions.Context {
    /// Nil for a speaker who is not one of the profile's people.
    nonisolated func name(_ key: String) -> String? { people.first { $0.key == key }?.name }

    /// `key` first, then anyone else filed under the same name: one person
    /// the analyzer split in two.
    nonisolated func sameNamed(_ key: String) -> [String] {
        guard let name = name(key), name != "Unnamed person" else { return [key] }
        return [key] + people.filter {
            $0.key != key && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }.map(\.key)
    }
}

/// Recognizes a speaker by sound: the on-device voice model turns a few
/// seconds of speech into a voiceprint, compared with the people and
/// speakers who already have a voice.
nonisolated enum VoiceLookalikes {
    struct Span: Sendable, Hashable {
        var videoID: Int64
        var start: Double
        var end: Double
    }

    /// One person's speech from two videos scores around 0.8, two people's under 0.45.
    static let minimumScore = 0.5
    private static let secondsPerPrint = 30.0
    private static let cache = VoicePrintCache()

    /// For each speaker, who they sound like. A source that cannot be read is skipped.
    @concurrent
    static func find(speakers: [String: [Span]], context: VoiceSuggestions.Context,
                     database: Database) async throws -> [String: [VoiceLookalike]] {
        guard !speakers.isEmpty, SpeakerEmbedder.isAvailable else { return [:] }
        let sources = Dictionary(try await database.fetchVideos().compactMap { video in video.path.map { (video.id, $0) } },
                                 uniquingKeysWith: { first, _ in first })
        var known: [(match: VoiceLookalike, vector: [Double])] = []
        let stored = VoiceProfiles.combined(try await database.fetchVoiceProfiles())
        let people = Set(context.people.map(\.key))
        let voiced = people.intersection(Set(context.clones.keys).union(context.accepted.keys)
            .union(context.history.map(\.speakerKey))).subtracting(speakers.keys)
        for key in voiced.sorted() {
            try Task.checkCancellation()
            var vector = stored[key]?.vector
            if vector == nil {
                let speech = try await VoiceCloneWork.cleanSpeech(personKey: key, name: key, preferredVideoID: nil, database: database)
                vector = try await voiceprint(speech.selection.ranges.map { Span(videoID: $0.videoID, start: $0.start, end: $0.end) },
                                              sources: sources)
            }
            if let vector { known.append((VoiceLookalike(speakerKey: key, videoID: nil, score: 0), vector)) }
        }
        // Speakers nobody named, dubbed in other videos; "unknown" is whoever was left over.
        var unnamed: [String: [Span]] = [:]
        for use in context.history where !people.contains(use.speakerKey) && use.speakerKey != "unknown"
            && !context.currentVideoIDs.contains(use.videoID) {
            unnamed["\(use.videoID)|\(use.speakerKey)", default: []]
                += use.spans.map { Span(videoID: use.videoID, start: $0.lowerBound, end: $0.upperBound) }
        }
        for (id, spans) in unnamed {
            try Task.checkCancellation()
            guard let videoID = spans.first?.videoID, let key = id.split(separator: "|", maxSplits: 1).last,
                  let vector = try await voiceprint(spans, sources: sources) else { continue }
            known.append((VoiceLookalike(speakerKey: String(key), videoID: videoID, score: 0), vector))
        }
        guard !known.isEmpty else { return [:] }
        var result: [String: [VoiceLookalike]] = [:]
        for (speaker, spans) in speakers {
            guard let vector = try await voiceprint(spans, sources: sources) else { continue }
            result[speaker] = matches(vector, known: known)
        }
        return result
    }

    static func matches(_ vector: [Double], known: [(match: VoiceLookalike, vector: [Double])]) -> [VoiceLookalike] {
        known.compactMap { candidate in
            guard candidate.vector.count == vector.count else { return nil }
            var match = candidate.match
            match.score = SpeakerClustering.cosine(vector, candidate.vector)
            return match.score >= minimumScore ? match : nil
        }.sorted { $0.score > $1.score }
    }

    /// Whose voice each clone on the account sounds like, by voice identifier,
    /// from the sample ElevenLabs keeps of it. Costs no credits.
    @concurrent
    static func cloneOwners(voices: [ElevenLabsVoice], skipping known: Set<String>, database: Database) async throws -> [String: String] {
        let wanted = voices.filter {
            ["cloned", "professional"].contains($0.category ?? "") && !known.contains(ElevenLabsVoices.identifierPrefix + $0.voiceID)
        }
        guard !wanted.isEmpty, SpeakerEmbedder.isAvailable else { return [:] }
        let names = Dictionary(try await database.fetchPeople().map { ($0.key, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        var prints = VoiceProfiles.combined(try await database.fetchVoiceProfiles()).mapValues(\.vector).filter { names[$0.key] != nil }
        let speech = try await VoiceCloneWork.localSpeech(of: nil, database: database)
        for key in Set(speech.turns.compactMap(\.personKey)).sorted() where names[key] != nil && prints[key] == nil {
            let selection = VoiceCloneSampler.select(personKey: key, name: key, turns: speech.turns, transcripts: speech.rows)
            prints[key] = try await voiceprint(selection.ranges.map { Span(videoID: $0.videoID, start: $0.start, end: $0.end) },
                                               sources: speech.sources.mapValues(\.path))
        }
        let people = prints.map { (match: VoiceLookalike(speakerKey: $0.key, score: 0), vector: $0.value) }
        guard !people.isEmpty else { return [:] }
        var result: [String: String] = [:]
        for voice in wanted {
            try Task.checkCancellation()
            guard let url = voice.previewURL.flatMap(URL.init(string:)), url.scheme == "https",
                  let vector = try await voiceprint(downloading: url) else { continue }
            if let owner = clearMatch(matches(vector, known: people), names: names) {
                result[ElevenLabsVoices.identifierPrefix + voice.voiceID] = owner
            }
        }
        return result
    }

    /// The best match, unless someone else is nearly as close.
    static func clearMatch(_ matches: [VoiceLookalike], names: [String: String]) -> String? {
        guard let best = matches.first else { return nil }
        let rival = matches.first { $0.speakerKey != best.speakerKey && names[$0.speakerKey] != names[best.speakerKey] }
        guard best.score - (rival?.score ?? 0) >= VoiceProfiles.nameMargin else { return nil }
        return best.speakerKey
    }

    private static func voiceprint(downloading url: URL) async throws -> [Double]? {
        let key = [url.absoluteString]
        if let cached = await cache.vector(key) { return cached }
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipBuilder-voiceprint-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let sample = scratch.appendingPathComponent("sample"), audio = scratch.appendingPathComponent("sample.wav")
            try data.write(to: sample)
            try await FFmpeg.run(["-y", "-i", sample.path, "-t", String(secondsPerPrint), "-map", "0:a:0", "-vn", "-ac", "1",
                "-ar", "16000", "-c:a", "pcm_s16le", audio.path], purpose: "Voiceprint")
            let windows = try SpeakerEmbedder.windows(audioURL: audio, speech: [0...secondsPerPrint])
            guard var sum = windows.first?.vector else { return nil }
            for window in windows.dropFirst() { sum = zip(sum, window.vector).map(+) }
            let vector = SpeakerClustering.normalized(sum)
            await cache.store(vector, key)
            return vector
        } catch {
            if Task.isCancelled { throw CancellationError() }
            await ErrorLog.record("Voice suggestions", "Could not listen to a cloned voice: \(error.localizedDescription)")
            return nil
        }
    }

    /// Longest stretches first, up to `secondsPerPrint`; overlaps and repeats
    /// (one line dubbed in two voices) count once.
    static func picked(_ spans: [Span]) -> [Span] {
        var result: [Span] = []
        var seconds = 0.0
        for span in spans.sorted(by: { ($0.end - $0.start, $1.videoID, $1.start) > ($1.end - $1.start, $0.videoID, $0.start) }) {
            let length = min(span.end - span.start, secondsPerPrint - seconds)
            guard length >= SpeakerEmbedder.minimumSeconds else { continue }
            guard !result.contains(where: { $0.videoID == span.videoID && $0.start < span.end && span.start < $0.end }) else { continue }
            result.append(Span(videoID: span.videoID, start: span.start, end: span.start + length))
            seconds += length
        }
        return result
    }

    private static func voiceprint(_ spans: [Span], sources: [Int64: String]) async throws -> [Double]? {
        let spans = picked(spans.filter { sources[$0.videoID].map(FileManager.default.fileExists(atPath:)) == true })
        guard !spans.isEmpty else { return nil }
        let key = spans.map { "\(sources[$0.videoID] ?? "")|\($0.start)|\($0.end)" }
        if let cached = await cache.vector(key) { return cached }
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipBuilder-voiceprint-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var sum: [Double] = []
        for (index, span) in spans.enumerated() {
            try Task.checkCancellation()
            let audio = scratch.appendingPathComponent("\(index).wav")
            do {
                try await FFmpeg.run(["-y", "-ss", String(span.start), "-i", sources[span.videoID] ?? "",
                    "-t", String(span.end - span.start), "-map", "0:a:0", "-vn", "-ac", "1", "-ar", "16000",
                    "-c:a", "pcm_s16le", audio.path], purpose: "Voiceprint")
                for window in try SpeakerEmbedder.windows(audioURL: audio, speech: [0...(span.end - span.start)]) {
                    sum = sum.isEmpty ? window.vector : zip(sum, window.vector).map(+)
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                await ErrorLog.record("Voice suggestions", "Could not listen to a speaker: \(error.localizedDescription)")
            }
        }
        guard !sum.isEmpty else { return nil }
        let vector = SpeakerClustering.normalized(sum)
        await cache.store(vector, key)
        return vector
    }
}

/// Voiceprints made this launch, so reopening a review does not listen again.
private actor VoicePrintCache {
    private var vectors: [[String]: [Double]] = [:]
    func vector(_ key: [String]) -> [Double]? { vectors[key] }
    func store(_ vector: [Double], _ key: [String]) { vectors[key] = vector }
}
