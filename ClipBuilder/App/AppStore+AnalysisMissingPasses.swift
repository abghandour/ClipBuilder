import Foundation

extension AppStore {
    /// `transcription` is the batch's own service, so its engine is the one
    /// the batch's recognizer check was made for.
    func runMissingAnalysisPasses(video: VideoRecord, request: AnalysisRequest, run: AnalysisRun, missing: [String],
                                  transcription: TranscriptionService) async throws {
        guard let database else { return }
        var video = video
        video.videoType = request.videoType
        let profile = try await analysisProfile(for: request, current: activeProfile)
        let podcast = AISettingsJSON.decode(PodcastSettings.self, request.podcastJSON) ?? podcastEditingSettings
        // Stage and log lines belong to the profile this run started in.
        let generation = profileGeneration
        try await AnalysisRequestContext.$current.withValue(request) {
            // A transcript made here is the one the exchanges are grouped from.
            var transcriptKey = request.transcriptKey
            // Talking footage needs the speaker map the full pass makes:
            // exchanges and their camera paths are built from its turns. It
            // runs once, after the transcript and people passes. Other footage
            // gets one for a transcript made here, when it has people to name.
            let talking = video.type?.usesPodcastPass == true || video.type == .interview
            var newTranscript = false
            var rosterBefore: Set<String>?
            var mapped = false
            // The set this run builds on is the active one, else the speaker
            // map check, the stored layout and the topics read another set.
            @MainActor func activateTranscriptSet() async throws {
                if let transcriptKey { try await database.activateUsedTranscription(videoID: video.id, key: transcriptKey) }
            }
            @MainActor func mapSpeakersIfNeeded() async throws {
                guard talking || newTranscript, !mapped else { return }
                mapped = true
                try await activateTranscriptSet()
                let rosterAfter = Set(try await database.fetchVideoPeople(videoID: video.id).map(\.key))
                guard talking || !rosterAfter.isEmpty else { return }
                let summary = try await database.speakerNamingSummaries()[video.id]
                guard SpeakerClusterNaming.missingPassesNeedMap(newTranscript: newTranscript, rosterBefore: rosterBefore,
                                                                rosterAfter: rosterAfter, summary: summary) else { return }
                guard generation == profileGeneration else { throw CancellationError() }
                analysisStage = "mapping speakers"
                do {
                    try await PodcastAnalysisService.mapSpeakers(video: video, database: database,
                        holdSeconds: podcast.speakerHoldSeconds, transcriptionKey: transcriptKey,
                        log: logSink(\.analysisLog))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard generation == profileGeneration else { throw CancellationError() }
                    appendLog(\.analysisLog, ["\(video.filename): speaker map failed — \(error.userMessage)"])
                }
            }
            // Dependencies first. No scenes pass is started here.
            for name in ["transcript", "people", "exchanges", "fightScore"] where missing.contains(name) {
                try Task.checkCancellation()
                guard generation == profileGeneration else { throw CancellationError() }
                analysisStage = "running missing \(name)"
                guard let kind = AnalysisPassRecord.Pass(rawValue: name) else { continue }
                if kind == .fightScore {
                    _ = try await analyzer.scoreFightAction(video: video, profile: profile,
                        database: database, runKey: run.runKey, log: logSink(\.analysisLog))
                    let receipts = try await database.fetchAnalysisPasses()
                    guard receipts.last(where: { $0.videoID == video.id && $0.pass == .fightScore && $0.runKey == run.runKey })?.status == .completed else {
                        throw ScriptError.invalid("Fight scoring did not complete; it remains a missing pass.")
                    }
                    continue
                }
                let pass = try await database.startAnalysisPass(videoID: video.id, pass: kind,
                    version: request.passVersions[name] ?? 1, runKey: run.runKey)
                do {
                    switch kind {
                    case .transcript:
                        let made = try await transcription.transcribeForVideo(video: video, database: database,
                            languageCode: request.language, log: logSink(\.analysisLog))
                        // Recorded on the batch, so Express finds it when this set is switched back to.
                        try await database.markAnalysisRunTranscribed(id: run.id, transcriptionKey: made.transcriptionKey)
                        // The set the exchanges are grouped from is the one shown.
                        try await database.activateUsedTranscription(videoID: video.id, key: made.transcriptionKey)
                        transcriptKey = made.transcriptionKey
                        newTranscript = true
                    case .people:
                        rosterBefore = Set(try await database.fetchVideoPeople(videoID: video.id).map(\.key))
                        // Talking footage maps speakers once below, with this run's
                        // hold and transcript set, not inside the people pass.
                        _ = try await analyzer.detectPeopleOnly(video: video, profile: profile, database: database,
                            provider: nil, model: nil, speakerHoldSeconds: podcast.speakerHoldSeconds,
                            remapIfNeeded: !talking, log: logSink(\.analysisLog))
                    case .exchanges:
                        try await activateTranscriptSet()
                        try await mapSpeakersIfNeeded()
                        let rows = try await database.fetchTranscripts(videoID: video.id, transcriptionKey: transcriptKey).filter { !$0.isTranslation }
                        guard !rows.isEmpty else { throw ScriptError.invalid("The transcript required by this analysis is missing.") }
                        let turns = try await database.fetchSpeakerTurns(videoID: video.id, transcriptionKey: transcriptKey)
                        let outcome = try await PodcastExchangeSegmenter(ai: ai).segment(
                            segments: rows.map { TranscriptSegment(start: $0.startTime, end: $0.endTime, text: $0.text, words: $0.words) },
                            turns: turns, provider: nil, model: nil, log: logSink(\.analysisLog),
                            useLocal: request.onDevice["podcast-exchanges"] ?? false)
                        // The layout a speaker map just stored, not the row this run started with.
                        let current = (try await database.video(id: video.id)) ?? video
                        let layout = current.podcastLayout.flatMap(PodcastLayout.init(rawValue:)) ?? .singleCamera
                        var ranges = PodcastAnalysisService.exchangeTagRanges(
                            outcome.exchanges, layout: layout, highlightThreshold: podcast.highlightThreshold)
                        let chapters = PodcastAnalysisService.chapters(
                            topics: (try? await database.fetchTopicRanges(videoID: video.id)) ?? [], exchanges: outcome.exchanges)
                        for (tag, spans) in PodcastAnalysisService.chapterTagRanges(chapters) { ranges[tag, default: []].append(contentsOf: spans) }
                        try Task.checkCancellation()
                        guard generation == profileGeneration else { throw CancellationError() }
                        analysisStage = "finding inserted footage"
                        let inserts = try await PodcastInserts.find(url: video.url, duration: video.duration,
                                                                    log: logSink(\.analysisLog))
                        try Task.checkCancellation()
                        guard generation == profileGeneration else { throw CancellationError() }
                        // The batch may already hold scenes (an earlier exchanges
                        // attempt): inserts are matched against them in the write.
                        try await database.addAnalysisExchanges(run: run, ranges: ranges, inserts: inserts)
                        try await PodcastAnalysisService.saveExchangeScenes(
                            runID: run.id, video: current, database: database,
                            exchanges: outcome.exchanges, chapters: chapters, turns: turns,
                            layout: layout, tiles: current.podcastTiles,
                            roster: (try? await database.fetchVideoPeople(videoID: video.id)) ?? [],
                            holdSeconds: podcast.speakerHoldSeconds, highlightThreshold: podcast.highlightThreshold)
                        try await database.updateAnalysisModels(id: run.id)
                    default: break
                    }
                    try await database.finishAnalysisPass(pass, status: .completed)
                } catch {
                    try? await database.finishAnalysisPass(pass, status: error is CancellationError ? .cancelled : .failed)
                    throw error
                }
            }
            // A transcript or people pass with no exchanges after it.
            if newTranscript || rosterBefore != nil { try await mapSpeakersIfNeeded() }
        }
    }
}
