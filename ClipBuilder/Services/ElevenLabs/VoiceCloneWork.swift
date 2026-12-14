import Foundation

nonisolated enum VoiceCloneWork {
    @concurrent
    static func client() async throws -> ElevenLabsClient {
        guard let key = try ElevenLabsKeychain().read(), !key.isEmpty else { throw ElevenLabsError.invalidKey }
        return ElevenLabsClient(apiKey: key)
    }

    /// Up to two minutes of this person alone, and the files it is in.
    @concurrent
    static func cleanSpeech(personKey: String, name: String, preferredVideoID: Int64?, database: Database) async throws
        -> (selection: VoiceCloneSampler.Selection, sources: [Int64: URL]) {
        let speech = try await localSpeech(of: personKey, database: database)
        let selection = VoiceCloneSampler.select(personKey: personKey, name: name, turns: speech.turns, transcripts: speech.rows,
                                                 preferredVideoID: preferredVideoID, quality: quality(speech.sources))
        return (selection, speech.sources)
    }

    /// Who speaks when in the videos on this Mac: those with `personKey`, or all of them.
    @concurrent
    static func localSpeech(of personKey: String?, database: Database) async throws
        -> (turns: [SpeakerTurn], rows: [TranscriptRow], sources: [Int64: URL]) {
        let videos = try await database.fetchVideos()
        var turns: [SpeakerTurn] = []
        var rows: [TranscriptRow] = []
        var sources: [Int64: URL] = [:]
        for video in videos {
            try Task.checkCancellation()
            guard let path = video.path, FileManager.default.fileExists(atPath: path) else { continue }
            // Name voice clusters the way the dub does, so footage analyzed
            // before the people pass still yields this person's turns.
            let roster = try await database.fetchVideoPeople(videoID: video.id)
            let videoTurns = DubPlanning.namingTurns(try await database.fetchSpeakerTurns(videoID: video.id),
                                                     roster: roster)
            let videoRows = try await database.fetchTranscripts(videoID: video.id)
            // Lines the user gave the person count, even where no speaker turn names them.
            guard personKey == nil || videoTurns.contains(where: { $0.personKey == personKey })
                    || videoRows.contains(where: { $0.speakerKey == personKey }) else { continue }
            sources[video.id] = URL(fileURLWithPath: path)
            turns += videoTurns
            rows += videoRows
        }
        return (turns, rows, sources)
    }

    /// What the clone sheet lists: every clean stretch of the person per
    /// video on this Mac, the videos themselves, and the names of videos
    /// with the person that are on Google Drive only. Reads the database;
    /// no ffmpeg, no network.
    struct Listing: Sendable {
        let candidates: VoiceCloneSampler.Candidates
        let videos: [Int64: VideoRecord]
        let driveOnly: [String]
        /// Videos on this Mac whose audio quality has not been measured yet.
        let unmeasured: [Int64]
    }

    /// The measured audio quality of these videos, from the cache only.
    static func quality(_ sources: [Int64: URL]) -> [Int64: VoiceAudioQuality.Profile] {
        sources.compactMapValues { VoiceAudioQuality.cached(source: $0) }
    }

    @concurrent
    static func loadCandidates(personKey: String, name: String, preferredVideoID: Int64?,
                               database: Database) async throws -> Listing {
        let speech = try await localSpeech(of: personKey, database: database)
        let measured = quality(speech.sources)
        let candidates = VoiceCloneSampler.candidates(personKey: personKey, name: name, turns: speech.turns,
                                                      transcripts: speech.rows, preferredVideoID: preferredVideoID,
                                                      quality: measured)
        var videos: [Int64: VideoRecord] = [:]
        var driveOnly: [String] = []
        for video in try await database.fetchVideos() {
            if speech.sources[video.id] != nil { videos[video.id] = video; continue }
            guard video.isDriveOnly else { continue }
            if try await database.fetchVideoPeople(videoID: video.id).contains(where: { $0.key == personKey }) {
                driveOnly.append(video.filename)
            }
        }
        return Listing(candidates: candidates, videos: videos, driveOnly: driveOnly,
                       unmeasured: candidates.videos.map(\.videoID).filter { measured[$0] == nil })
    }

    /// `picked`: the stretches the user ticked in the clone sheet; nil picks
    /// as the sampler does.
    @concurrent
    static func extract(personKey: String, name: String, preferredVideoID: Int64?, picked: [VoiceCloneSampler.Sample]? = nil,
                        database: Database, scratch: URL,
                        log: @escaping @Sendable (String) -> Void) async throws
        -> (files: [URL], source: (videos: [String], seconds: Double)) {
        var (selection, sources) = try await cleanSpeech(personKey: personKey, name: name,
                                                         preferredVideoID: preferredVideoID, database: database)
        if let picked {
            let seconds = picked.reduce(0) { $0 + $1.duration }
            selection = VoiceCloneSampler.Selection(ranges: picked, reason: seconds < VoiceCloneSampler.minimum
                ? "Only \(Int(seconds.rounded(.down))) s of \(name) picked; pick at least \(Int(VoiceCloneSampler.minimum)) s."
                : nil)
        }
        if let reason = selection.reason {
            throw NSError(domain: "VoiceClone", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
        }
        try Task.checkCancellation()
        if selection.seconds < 60 {
            log("Only \(Int(selection.seconds)) s of \(name) alone was found; a minute or two clones better.")
        }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        var filenames: [String] = []
        for (index, range) in selection.ranges.enumerated() {
            try Task.checkCancellation()
            guard let source = sources[range.videoID] else { throw URLError(.fileDoesNotExist) }
            log("Extracting clean speech \(index + 1) of \(selection.ranges.count)…")
            let filename = "sample-\(index).wav"
            // Float, so a loud recording's peaks over full scale are not
            // flattened into clipping before the MP3 encode.
            let output = scratch.appendingPathComponent(filename)
            // Seek before the input: a turn 35 minutes in must not decode the first 35.
            try await FFmpeg.run(["-y", "-ss", String(range.start), "-i", source.path,
                "-t", String(range.duration), "-map", "0:a:0", "-vn", "-ac", "1", "-ar", "44100",
                // Short fades, so the joins do not click.
                "-af", "afade=t=in:d=0.02,afade=t=out:st=\(max(0, range.duration - 0.02)):d=0.02",
                "-c:a", "pcm_f32le", output.path], purpose: "Voice clone sample")
            filenames.append(filename)
        }
        try Task.checkCancellation()
        log("Joining \(Int(selection.seconds)) s of clean speech…")
        let manifest = scratch.appendingPathComponent("samples.txt")
        // Only our generated leaf names go into the concat manifest.
        try filenames.map { "file '\($0)'" }.joined(separator: "\n").write(to: manifest, atomically: true, encoding: .utf8)
        // MP3 keeps two minutes near 3 MB; the same speech as WAV is about 10.6 MB.
        let output = scratch.appendingPathComponent("voice.mp3")
        try await FFmpeg.run(["-y", "-f", "concat", "-safe", "1", "-i", manifest.path,
            "-vn", "-ac", "1", "-ar", "44100", "-c:a", "libmp3lame", "-b:a", "192k", output.path],
            purpose: "Voice clone audio")
        try Task.checkCancellation()
        // The source files, the one most speech came from first.
        let byVideo = Dictionary(grouping: selection.ranges, by: \.videoID).mapValues { $0.reduce(0) { $0 + $1.duration } }
        let names = byVideo.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .compactMap { sources[$0.key]?.lastPathComponent }
        return ([output], (names, selection.seconds))
    }

    @concurrent
    static func removeScratch(_ scratch: URL) async throws {
        if FileManager.default.fileExists(atPath: scratch.path) {
            try FileManager.default.removeItem(at: scratch)
        }
    }
}
