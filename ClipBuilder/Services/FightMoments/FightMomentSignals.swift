import Foundation

/// Fight Moments, phase 1: candidate moments of a fight from evidence that
/// costs nothing to read. Scored actions are grouped into exchanges, and
/// each exchange is weighed on what happens (the actions), how the crowd
/// reacts (loudness over the fight's own baseline) and how the
/// commentators react (hype words, speaking faster, repeated words). A
/// reaction only counts when it follows the action, so a walkout cheer or
/// a replay call before the exchange does not lift it.
/// See docs/Fight-Moments-Plan.md.
nonisolated enum FightMomentSignals {
    /// Actions closer than this join one exchange.
    static let exchangeGap = 2.5
    /// Run-up before the first action of a moment.
    static let leadIn = 1.0
    /// Time after the last action for the reaction to land.
    static let reactionWindow = 3.0
    /// Loudness rise, in dB over the fight's median, that counts as a full
    /// roar in raw arena audio. Broadcast audio is compressed into a few dB,
    /// so `roarScale` shrinks this to the fight's own range.
    static let fullRoar = 12.0
    /// The smallest full roar, so a flat recording's noise does not read as a crowd.
    static let minimumRoar = 3.0
    /// Candidates kept for the judge.
    static let candidateLimit = 12

    /// Hype in a commentator's words. Matched as whole lowercased tokens;
    /// phrases are matched on runs of adjacent tokens.
    static let hypeWords: Set<String> = [
        "oh", "ohh", "ohhh", "wow", "whoa", "woah", "hurt", "down", "dropped", "drops", "huge", "rocked",
        "wobbled", "stunned", "buckled", "massive", "brutal", "monster", "bomb", "bombs", "flurry",
        "finish", "finished", "stoppage", "knockdown", "knocked", "slam", "unbelievable", "incredible",
        "beautiful", "wild", "crazy", "insane", "yes", "boom", "bang",
    ]
    static let hypePhrases: Set<String> = ["big shot", "he's hurt", "hes hurt", "lands clean", "right on the chin",
                                           "big right", "big left", "off his feet", "in trouble"]

    /// The word counts of the phrases, for matching runs of tokens.
    static let phraseLengths = Set(hypePhrases.map { $0.split(separator: " ").count }).sorted()

    /// One scored action, as the grid counts it (deduplicated).
    struct Event: Sendable, Equatable {
        var id: Int64
        var time: Double
        var end: Double
        var action: String
        var fighterKey: String
        var headShot: Bool
    }

    /// One spoken word with its time.
    struct Word: Sendable, Equatable {
        var text: String
        var start: Double
        var end: Double
    }

    /// An exchange worth judging, with its evidence scaled 0...1.
    struct Candidate: Sendable, Equatable {
        var start: Double
        var end: Double
        /// First and last scored action.
        var firstAction: Double
        var lastAction: Double
        var eventIDs: [Int64]
        var action: Double
        var crowd: Double
        var commentary: Double
        /// The weighted blend of the three, 0...1.
        var combined: Double
        /// Hype words heard in the reaction window, in order.
        var hype: [String]
        /// What the commentators said over the moment, for the judge.
        var words: String

        var range: ClosedRange<Double> { start...max(start, end) }
    }

    /// How much one action says about a highlight.
    static func weight(_ event: Event) -> Double {
        let base: Double = switch event.action {
        case "knockdown": 5
        case "hurt": 4
        case "submission_attempt": 3
        case "takedown": 2.5
        case "significant_strike": 2
        case "reversal": 2
        case "dominant_position": 1
        case "takedown_attempt": 1
        case "strike", "ground_strike": 1
        default: 0.5
        }
        return base + (event.headShot ? 0.5 : 0)
    }

    /// Actions in time order, grouped where the gap between one action's
    /// end and the next one's start is under `exchangeGap`.
    static func exchanges(_ events: [Event]) -> [[Event]] {
        var groups: [[Event]] = []
        var current: [Event] = []
        var reach = -Double.infinity
        for event in events.sorted(by: { $0.time == $1.time ? $0.id < $1.id : $0.time < $1.time }) {
            if !current.isEmpty, event.time - reach >= exchangeGap {
                groups.append(current)
                current = []
            }
            reach = current.isEmpty ? max(event.time, event.end) : max(reach, event.time, event.end)
            current.append(event)
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    /// The rise that counts as a full roar for this fight: two and a half
    /// times the spread between its median and its 90th percentile second,
    /// between `minimumRoar` and `fullRoar`. A broadcast mix that only
    /// moves 2 dB still shows its loudest moments.
    static func roarScale(loudness: [Double], median: Double) -> Double {
        guard !loudness.isEmpty else { return fullRoar }
        let sorted = loudness.sorted()
        let p90 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))]
        return min(fullRoar, max(minimumRoar, 2.5 * (p90 - median)))
    }

    /// Crowd reaction from a per-second loudness curve (dB): the peak in
    /// the reaction window over the fight's median, with credit for staying
    /// loud. A peak that was already there before the exchange is not a
    /// reaction to it and counts for half; "already there" is within a
    /// twelfth of a full roar, so 1 dB on the raw arena scale.
    static func crowd(loudness: [Double], median: Double, firstAction: Double, lastAction: Double,
                      roar: Double = fullRoar) -> Double {
        guard loudness.count > 4 else { return 0 }
        func peak(_ from: Double, _ to: Double) -> Double? {
            let lower = max(0, Int(from.rounded(.down)))
            let upper = min(loudness.count - 1, Int(to.rounded(.up)))
            guard upper >= lower else { return nil }
            return loudness[lower...upper].max()
        }
        guard let after = peak(firstAction, lastAction + reactionWindow) else { return 0 }
        let rise = min(1, max(0, (after - median) / roar))
        let lower = max(0, Int(firstAction.rounded(.down)))
        let upper = min(loudness.count - 1, Int((lastAction + reactionWindow).rounded(.up)))
        let loudSeconds = upper >= lower ? loudness[lower...upper].filter { $0 - median >= roar / 2 }.count : 0
        let sustain = min(1, Double(loudSeconds) / 4)
        var score = 0.75 * rise + 0.25 * sustain
        if let before = peak(firstAction - 4, firstAction - 1), before >= after - roar / 12 { score *= 0.5 }
        return score
    }

    static func token(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            .replacingOccurrences(of: "’", with: "'")
    }

    /// Commentary reaction over a window: hype words and phrases, speaking
    /// faster than the commentators' own pace, and stammered repeats
    /// ("oh oh oh"). Returns the score and the hype heard.
    static func commentary(words: [Word], from: Double, to: Double, baseRate: Double?) -> (score: Double, hype: [String]) {
        let inside = words.filter { $0.start >= from && $0.start <= to }
        guard !inside.isEmpty else { return (0, []) }
        let tokens = inside.map { token($0.text) }
        var hype: [String] = []
        for (index, word) in tokens.enumerated() {
            if hypeWords.contains(word) { hype.append(word) }
            for length in phraseLengths where index + length <= tokens.count {
                let phrase = tokens[index..<(index + length)].joined(separator: " ")
                if hypePhrases.contains(phrase) { hype.append(phrase) }
            }
        }
        var repeats = 0
        for index in tokens.indices.dropFirst() where !tokens[index].isEmpty && tokens[index] == tokens[index - 1] {
            repeats += 1
        }
        let span = max(1, to - from)
        let rate = Double(inside.count) / span
        let faster = baseRate.map { $0 > 0 ? max(0, rate / $0 - 1) : 0 } ?? 0
        let score = min(1, Double(hype.count) * 0.25 + min(1, faster) * 0.4 + Double(min(repeats, 3)) * 0.15)
        return (score, hype)
    }

    /// Words per second over the stretches where the commentators talk.
    static func speakingRate(_ words: [Word]) -> Double? {
        guard words.count > 20 else { return nil }
        // Ten-second buckets with speech; silence between calls is not pace.
        var buckets: [Int: Int] = [:]
        for word in words { buckets[Int(word.start / 10), default: 0] += 1 }
        return median(buckets.values.map { Double($0) / 10 })
    }

    /// Every exchange scored, best first, keeping `limit` that do not overlap.
    static func candidates(events: [Event], loudness: [Double], words: [Word], duration: Double,
                           limit: Int = candidateLimit) -> [Candidate] {
        let loudMedian = loudness.count > 4 ? median(loudness) ?? 0 : nil
        let roar = loudMedian.map { roarScale(loudness: loudness, median: $0) } ?? fullRoar
        let baseRate = speakingRate(words)
        let hasWords = !words.isEmpty
        let scored = exchanges(events).map { group -> Candidate in
            let first = group.map(\.time).min() ?? 0
            let last = group.map { max($0.time, $0.end) }.max() ?? first
            let action = min(1, group.map(weight).reduce(0, +) / 8)
            let crowd = loudMedian.map { crowd(loudness: loudness, median: $0, firstAction: first, lastAction: last, roar: roar) } ?? 0
            let reaction = commentary(words: words, from: first, to: last + reactionWindow, baseRate: baseRate)
            let combined: Double = switch (loudMedian != nil, hasWords) {
            case (true, true): 0.45 * action + 0.35 * crowd + 0.2 * reaction.score
            case (true, false): 0.55 * action + 0.45 * crowd
            case (false, true): 0.7 * action + 0.3 * reaction.score
            case (false, false): action
            }
            let start = max(0, first - leadIn)
            let end = min(max(duration, last), last + reactionWindow)
            let said = words.filter { $0.start >= start && $0.start <= end }.prefix(80).map(\.text).joined(separator: " ")
            return Candidate(start: start, end: end, firstAction: first, lastAction: last,
                             eventIDs: group.map(\.id), action: action, crowd: crowd, commentary: reaction.score,
                             combined: combined, hype: reaction.hype, words: said)
        }
        var kept: [Candidate] = []
        for candidate in scored.sorted(by: { $0.combined == $1.combined ? $0.start < $1.start : $0.combined > $1.combined }) {
            guard kept.count < limit else { break }
            // Neighbouring exchanges' padded windows can overlap; the better one keeps the time.
            if kept.allSatisfy({ candidate.start >= $0.end || candidate.end <= $0.start }) { kept.append(candidate) }
        }
        return kept
    }
}
