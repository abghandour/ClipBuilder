import Foundation

/// Picks the stills a recipe's snapshots are rendered on: the hook (the best
/// moment), the words (someone speaking, so captions show) and the
/// signature (what this recipe is about: a strike for highlights, two
/// speakers for a split screen or name tags).
nonisolated enum RecipeMoments {
    struct Candidate: Sendable, Equatable {
        var videoID: Int64
        var videoSyncID: String?
        var start: Double
        var end: Double
        var favorite = false
        var score: Double = 0
        /// Transcript words fall inside the range.
        var hasWords = false
        /// Speakers seen in the range.
        var speakers = 1
        /// A scored strike inside the range.
        var strikeTime: Double?

        var middle: Double { (start + end) / 2 }
    }

    static let roles = ["hook", "words", "signature"]

    /// The roles a recipe shows, in order; at most `limit`.
    static func moments(for settings: [String: JSONSetting], from candidates: [Candidate], limit: Int = 3,
                        seed: Int = 0) -> [RecipeMoment] {
        let usable = candidates.filter { $0.end > $0.start }
        guard !usable.isEmpty else { return [] }
        let ranked = usable.sorted {
            if $0.favorite != $1.favorite { return $0.favorite }
            if $0.score != $1.score { return $0.score > $1.score }
            return ($0.videoID, $0.start) < ($1.videoID, $1.start)
        }
        // "Another Moment" re-rolls by rotating the ranking.
        let rotated = rotate(ranked, by: seed)
        var used: [Candidate] = []
        func pick(_ test: (Candidate) -> Bool) -> Candidate? {
            rotated.first { candidate in test(candidate) && !used.contains(candidate) }
                ?? rotated.first { !used.contains($0) }
                ?? rotated.first
        }
        var result: [RecipeMoment] = []
        func add(_ candidate: Candidate?, role: String, time: ((Candidate) -> Double)? = nil) {
            guard let candidate, result.count < limit else { return }
            used.append(candidate)
            result.append(RecipeMoment(videoSyncID: candidate.videoSyncID, videoID: candidate.videoID,
                                       time: time?(candidate) ?? candidate.middle, role: role))
        }
        add(pick { _ in true }, role: "hook", time: { $0.start + min(1, ($0.end - $0.start) / 4) })
        add(pick(\.hasWords), role: "words")
        if settings["strikeHighlights"]?.bool == true {
            add(pick { $0.strikeTime != nil }, role: "signature", time: { $0.strikeTime ?? $0.middle })
        } else if settings["nameTags"]?.bool == true || RecipeDescription.framingWord(settings) == "split-screen" {
            add(pick { $0.speakers >= 2 }, role: "signature")
        } else {
            add(pick { _ in true }, role: "signature", time: { $0.end - min(1, ($0.end - $0.start) / 4) })
        }
        return result
    }

    static func rotate<T>(_ items: [T], by seed: Int) -> [T] {
        guard !items.isEmpty else { return items }
        let offset = ((seed % items.count) + items.count) % items.count
        return Array(items[offset...] + items[..<offset])
    }

    static func label(_ role: String) -> String {
        switch role {
        case "hook": "Hook"
        case "words": "Words"
        case "signature": "Signature"
        case "end": "End"
        default: role.capitalized
        }
    }
}
