import Foundation

/// Several reels from one video: the passages already found, each used in one
/// reel only (docs/Improvement-List-Plan.md, item 20). Pure.
nonisolated enum NanoSeveral {
    struct Candidate: Identifiable, Equatable, Sendable {
        /// Its first passage names it: the list keeps its ticks when more are found.
        var id: String { ranges.first.map { String(format: "%.2f", $0.lowerBound) } ?? "" }
        var mood: NanoMood
        var ranges: [ClosedRange<Double>]
        var title: String
        /// The first words said.
        var quote: String
        var seconds: Double { ranges.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
        var clips: [NanoClip] { ranges.map { NanoClip(start: $0.lowerBound, end: $0.upperBound) } }
    }

    static let most = 12
    /// Less than this is not a reel.
    static let shortest = 8.0

    /// Round the moods, the best passages of each first. What is in one reel
    /// (or in `inReel`, the one open in step 3) is in no other.
    static func candidates(_ picks: [NanoSavedPicks], target: Double, inReel: [ClosedRange<Double>] = [],
                           limits: ClosedRange<Double>? = nil) -> [(mood: NanoMood, ranges: [ClosedRange<Double>])] {
        var used = inReel, found: [(mood: NanoMood, ranges: [ClosedRange<Double>])] = []
        var open = picks
        while !open.isEmpty, found.count < most {
            var next: [NanoSavedPicks] = []
            for mood in open where found.count < most {
                let free = mood.ranges
                    .map { range in limits.map { TranscriptQATrim.clamped(range, limits: $0) } ?? range }
                    .filter { range in range.upperBound > range.lowerBound && !used.contains { NanoPassagePick.overlap($0, range) } }
                let ranges = NanoPassagePick.fit(free.filter { $0.upperBound - $0.lowerBound <= target * NanoPickRules.tooLong }, target: target)
                guard !ranges.isEmpty else { continue }
                used += ranges
                if ranges.reduce(0, { $0 + $1.upperBound - $1.lowerBound }) >= min(shortest, target) { found.append((mood.mood, ranges)) }
                next.append(mood)
            }
            open = next
        }
        return found
    }

    /// The topic most of the reel's first passage is in, when it has a name; else its first words.
    static func title(_ ranges: [ClosedRange<Double>], topics: [TopicRange], words: [TranscriptQATrim.Word]) -> String {
        guard let first = ranges.first else { return "Nano reel" }
        func shared(_ topic: TopicRange) -> Double { min(topic.endTime, first.upperBound) - max(topic.startTime, first.lowerBound) }
        if let topic = topics.filter({ !TopicNaming.isUnnamed($0) && shared($0) > 0 }).max(by: { shared($0) < shared($1) }) { return topic.title }
        return NanoPlan.label(NanoClip(start: first.lowerBound, end: first.upperBound), words: words, number: 1, limit: 48)
    }

    /// Two reels of one topic are told apart by a number.
    static func numbered(_ titles: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return titles.map { title in
            seen[title, default: 0] += 1
            return seen[title]! == 1 ? title : "\(title) \(seen[title]!)"
        }
    }

    /// What one dub language of the recipe costs.
    struct Dub: Equatable, Sendable {
        /// Credits for one character; 0 with free voices.
        var creditsPerCharacter = 0.0
        /// Dollars for one second of lip sync; 0 when it is off.
        var dollarsPerSecond = 0.0
    }

    struct Total: Equatable, Sendable {
        var reels = 0
        var credits = 0
        var dollars = 0.0

        var button: String { reels == 0 ? "Generate" : "Generate \(reels) Reel\(reels == 1 ? "" : "s")" }
        /// "6 reels · about 180 credits · about $3.20 of lip sync"
        var line: String {
            guard reels > 0 else { return "Tick the reels to make" }
            var parts = ["\(reels) reel\(reels == 1 ? "" : "s")"]
            if credits > 0 { parts.append("about \(credits.formatted()) credits") }
            if dollars >= 0.005 { parts.append("about \(PaidLimits.money((dollars * 100).rounded() / 100)) of lip sync") }
            if parts.count == 1 { parts.append("nothing to pay") }
            return parts.joined(separator: " · ")
        }
    }

    /// `versions`: how many languages each reel is made in, the original included.
    static func total(_ reels: [(seconds: Double, characters: Int)], versions: Int, dubs: [Dub]) -> Total {
        var total = Total(reels: reels.count * versions)
        for dub in dubs {
            let credits = reels.reduce(0.0) { $0 + Double($1.characters) * dub.creditsPerCharacter }
            total.credits += Int(credits.rounded(.up))
            total.dollars += reels.reduce(0.0) { $0 + $1.seconds * dub.dollarsPerSecond }
        }
        return total
    }
}
