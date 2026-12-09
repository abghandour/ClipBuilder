import Foundation
import Synchronization

/// Fight Moments: the highlight moments of a fight, from the scored
/// actions, the crowd's loudness and the commentary, judged by a model
/// that sees stills of each. Runs as a background job; the moments land in
/// Express › Footage › Fight metrics. See docs/Fight-Moments-Plan.md.
extension AppStore {
    func isFindingFightMoments(videoID: Int64) -> Bool {
        jobs.running.contains { $0.kind == .fightMoments && $0.subjectID == String(videoID) }
    }

    /// Reads the video's saved moments into `fightMoments`.
    func loadFightMoments(videoID: Int64) {
        guard let database else { return }
        let generation = profileGeneration
        Task {
            let moments = (try? await database.fetchFightMoments(videoID: videoID)) ?? []
            guard generation == profileGeneration else { return }
            fightMoments[videoID] = moments
        }
    }

    /// The moments were found from scored actions that a later scoring pass replaced.
    func fightMomentsAreStale(videoID: Int64) -> Bool {
        guard let moments = fightMoments[videoID], !moments.isEmpty else { return false }
        let current = FightMoments.actionsKey(fightEvents[videoID] ?? [])
        return moments.contains { $0.actionsKey != current }
    }

    func startFightMoments(video: VideoRecord) {
        guard let database else { return }
        guard video.isLocal else {
            presentNotice("Find Moments", "\(video.filename) is not on this Mac. Download or import it first.")
            return
        }
        let actions = MiniWizardFightRules.actions(events: fightEvents[video.id] ?? [], duration: video.duration)
        guard !actions.isEmpty else {
            presentNotice("Find Moments", "This video has no scored actions. Score the fight on the Analyze page first.")
            return
        }
        let names = Dictionary(people.map { ($0.key, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        let events = actions.map {
            FightMomentSignals.Event(id: $0.id, time: $0.time, end: $0.endTime ?? $0.time, action: $0.action,
                                     fighterKey: $0.fighterKey, headShot: StrikeDetail($0.detail)?.target == .head)
        }
        let actionsKey = FightMoments.actionsKey(fightEvents[video.id] ?? [])
        let generation = profileGeneration
        let ai = ai
        let url = video.url
        let duration = video.duration
        jobs.start(.fightMoments, title: "Moments: \(video.filename)", project: activeProject,
                   profileGeneration: generation, subjectID: String(video.id)) { [weak self] log in
            log("Reading the crowd and the commentary…")
            log("PROGRESS:0.05")
            let rows = (try? await database.fetchTranscripts(videoID: video.id)) ?? []
            let candidates = await Self.fightMomentCandidates(events: events, url: url, rows: rows, duration: duration)
            guard !candidates.isEmpty else {
                throw AppJobEmptyResult(message: "No exchange in this fight stood out.")
            }
            log("\(candidates.count) candidate exchanges; asking the model to judge them.")
            log("PROGRESS:0.2")
            let indexed = Array(candidates.enumerated()).map { (index: $0.offset, candidate: $0.element) }
            let chunks = stride(from: 0, to: indexed.count, by: FightMoments.candidatesPerCall).map {
                Array(indexed[$0..<min($0 + FightMoments.candidatesPerCall, indexed.count)])
            }
            let finished = Mutex(0)
            let results = try await BoundedConcurrency.map(chunks, limit: FightSampling.concurrency) { _, chunk -> ChunkOutcome in
                try Task.checkCancellation()
                var frames: [AIFrame] = []
                for item in chunk {
                    let times = FightMoments.stillTimes(item.candidate)
                    let stills = await ThumbnailService.jpegFrames(url: url, at: times, maxDimension: 640, tolerance: 0.1)
                    for (time, jpeg) in zip(times, stills) {
                        if let jpeg { frames.append(AIFrame(jpeg: jpeg, label: FightMoments.stillLabel(candidate: item.index, time: time))) }
                    }
                }
                var outcome = ChunkOutcome()
                do {
                    let prompt = FightMoments.prompt(candidates: chunk, actions: actions, names: names)
                    let response = try await ai.call(prompt: prompt, task: .fightMoments, frames: frames, log: log)
                    outcome.verdicts = FightMoments.parse(response.text, candidates: chunk)
                    outcome.provenance = response.provenance
                    outcome.indexes = chunk.map(\.index)
                    if outcome.verdicts.isEmpty {
                        outcome.failure = "The model's answer could not be read."
                        log("Part of the fight could not be judged: the model's answer could not be read.")
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    outcome.failure = error.userMessage
                    log("Part of the fight could not be judged: \(error.userMessage)")
                }
                let done = finished.withLock { count -> Int in
                    count += 1
                    return count
                }
                log("PROGRESS:\(0.2 + 0.75 * Double(done) / Double(chunks.count))")
                return outcome
            }
            let judged = results.filter { $0.failure == nil }
            let verdicts = judged.isEmpty ? nil : judged.flatMap(\.verdicts)
            if verdicts == nil { log("No model could judge the stills: ranked from crowd and commentary only.") }
            let answered = Set(judged.flatMap(\.indexes))
            let drafts = FightMoments.drafts(candidates: candidates, verdicts: verdicts, answered: answered,
                                             actions: actions, names: names)
            guard !drafts.isEmpty else {
                throw AppJobEmptyResult(message: "The model found no moment in this fight worth a highlight.")
            }
            let provenance = judged.compactMap(\.provenance).first
            let saved = try await database.replaceFightMoments(videoID: video.id, drafts: drafts,
                                                               provider: provenance?.provider, model: provenance?.model,
                                                               actionsKey: actionsKey)
            log("\(saved.count) moment\(saved.count == 1 ? "" : "s") found.")
            guard let self, self.profileGeneration == generation else { return nil }
            self.fightMoments[video.id] = saved
            return nil
        }
    }

    /// The local candidates, off the main actor: loudness comes from ffmpeg
    /// (cached per file) and the scoring walks every word of the commentary.
    @concurrent
    nonisolated private static func fightMomentCandidates(events: [FightMomentSignals.Event], url: URL,
                                                          rows: [TranscriptRow], duration: Double) async -> [FightMomentSignals.Candidate] {
        let loudness = await Analyzer.cachedLoudnessCurve(url: url)
        let words = rows.filter { !$0.isTranslation }.flatMap { row -> [FightMomentSignals.Word] in
            if let json = row.wordsJSON, let data = json.data(using: .utf8),
               let words = try? JSONDecoder().decode([TranscriptWord].self, from: data), !words.isEmpty {
                return words.map { FightMomentSignals.Word(text: $0.word, start: $0.start, end: $0.end) }
            }
            // No word timings: spread the row's words over its time.
            let tokens = row.text.split(separator: " ").map(String.init)
            guard !tokens.isEmpty else { return [] }
            let step = max(0.01, (row.endTime - row.startTime) / Double(tokens.count))
            return tokens.enumerated().map { index, token in
                let start = row.startTime + step * Double(index)
                return FightMomentSignals.Word(text: token, start: start, end: start + step)
            }
        }
        return FightMomentSignals.candidates(events: events, loudness: loudness, words: words, duration: duration)
    }

    nonisolated private struct ChunkOutcome: Sendable {
        var verdicts: [FightMoments.Verdict] = []
        var provenance: AIProvenance?
        /// The candidates this call was asked about.
        var indexes: [Int] = []
        var failure: String?
    }
}
