import Foundation

/// Names a transcript's topics in the background (TopicNaming).
extension AppStore {
    func topicNamingJob(videoID: Int64) -> AppJob? {
        jobs.latest(.topicNaming, subjectID: String(videoID))
    }

    /// Asks the AI for the names still missing on the transcript in use.
    /// Quiet when it fails: the menu then shows each topic's first words.
    /// False when nothing was asked: another naming of this file is running.
    @discardableResult
    func nameTopics(video: VideoRecord, topics: [TopicRange]) -> Bool {
        let open = topics.filter(TopicNaming.isUnnamed)
        guard let database, !open.isEmpty, topicNamingJob(videoID: video.id)?.status != .running else { return false }
        let ai = AIService(config: effectiveAIConfig)
        jobs.start(.topicNaming, title: "Name Topics — \(video.filename)", project: activeProject,
                   profileGeneration: profileGeneration, subjectID: String(video.id), reportsFailure: false) { log in
            log("Naming \(open.count) topic\(open.count == 1 ? "" : "s")…")
            var named = 0
            for start in stride(from: 0, to: open.count, by: TopicNaming.batchSize) {
                try Task.checkCancellation()
                let batch = Array(open[start..<min(start + TopicNaming.batchSize, open.count)])
                let reply = try await ai.call(prompt: TopicNaming.prompt(batch), task: .topicNames, timeout: 120,
                                              maximumAttempts: 2, thinkingBudget: 0, log: log)
                let titles = try TopicNaming.parse(reply.text, count: batch.count)
                try Task.checkCancellation()
                // Each batch is saved at once; Stop keeps what is named.
                named += try await database.nameTopics(titles.map { (batch[$0.key], $0.value) })
            }
            log("Named \(named) topic\(named == 1 ? "" : "s").")
            return nil
        }
        return true
    }
}
