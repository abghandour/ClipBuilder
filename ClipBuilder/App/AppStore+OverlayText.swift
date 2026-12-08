import Foundation

extension AppStore {
    /// The words for a loaded recipe's overlay, written from what the run's
    /// footage says about itself: its fight research, the people tagged or
    /// speaking in it, and the start of its transcript. Nil when there is
    /// no footage, nothing usable comes back, or the call fails; the
    /// overlay then keeps the words it shows.
    func inferOverlayTexts(template: String, design: [String], hints: [String],
                           videoIDs: Set<Int64>) async -> [String]? {
        guard let database, !videoIDs.isEmpty else { return nil }
        let videos = videos.filter { videoIDs.contains($0.id) }
        guard !videos.isEmpty else { return nil }
        let ai = ai
        let footage: [OverlayTextFill.Footage]
        do {
            let people = try await database.fetchPeople().filter { !$0.hidden }
            let research = try await database.fetchFightResearch()
            var items: [OverlayTextFill.Footage] = []
            for video in videos {
                var item = OverlayTextFill.Footage(title: (video.filename as NSString).deletingPathExtension)
                item.fights = research.filter { $0.videoID == video.id }.map {
                    [$0.fightLabel, $0.event, $0.fightDate].filter { !$0.isEmpty }.joined(separator: ", ")
                }.filter { !$0.isEmpty }
                let tags = Set(try await database.fetchScenes(videoID: video.id).flatMap(\.tags))
                let speakers = Set(try await database.fetchSpeakerTurns(videoID: video.id).compactMap(\.personKey))
                item.people = people.filter { tags.contains($0.tag) || speakers.contains($0.key) }.map { person in
                    [person.displayName, person.category?.label].compactMap { $0 }.filter { !$0.isEmpty }
                        .joined(separator: ", ")
                }.filter { !$0.isEmpty }
                let rows = try await database.fetchTranscripts(videoID: video.id).filter { !$0.isTranslation }
                item.transcript = String(rows.map(\.text).joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines).prefix(1200))
                items.append(item)
            }
            footage = items
        } catch {
            return nil
        }
        guard footage.contains(where: { !$0.fights.isEmpty || !$0.people.isEmpty || !$0.transcript.isEmpty }) else { return nil }
        guard !Task.isCancelled else { return nil }
        let prompt = OverlayTextFill.prompt(template: template, design: design, hints: hints, footage: footage)
        guard let reply = try? await ai.call(prompt: prompt, task: .overlayText, timeout: 30, maximumAttempts: 2) else { return nil }
        return OverlayTextFill.parse(reply.text, design: design)
    }
}
