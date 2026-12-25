import Foundation

/// Passages the AI already found for one mood of a video, best first
/// (docs/Nano-Saved-Moods-Plan.md). Kept with the video, so going back to a
/// mood asks nothing. An empty list is an answer too: nothing of that mood.
nonisolated struct NanoSavedPicks: Equatable, Sendable {
    struct Passage: Codable, Equatable, Sendable {
        var start: Double
        var end: Double
        var range: ClosedRange<Double> { start...max(start, end) }
    }

    var mood: NanoMood
    /// The reel length the passages were chosen for, in seconds.
    var target: Double
    /// Which transcript they were read from (`NanoPickRules.transcriptID`).
    var transcript: String
    var passages: [Passage]

    var ranges: [ClosedRange<Double>] { passages.map(\.range) }
}

/// When saved picks answer in place of the AI.
nonisolated enum NanoPickRules {
    /// Picks made for another length still serve while the longer of the two
    /// is at most this many times the shorter (45 s picks: 34–60 s reels).
    static let lengthSpread = 1.35
    /// A passage this many times the reel's length waits behind shorter ones,
    /// though the AI ranked it higher: it was picked for a longer reel.
    static let tooLong = 1.5

    /// Names a transcription, not its words: correcting a word keeps the
    /// picks (they are times in the video), transcribing again drops them.
    static func transcriptID(_ rows: [TranscriptRow]) -> String? {
        let spoken = rows.filter { !$0.isTranslation }
        guard !spoken.isEmpty else { return nil }
        let created = spoken.compactMap(\.transcriptionCreatedAt).max() ?? ""
        return "\(spoken.compactMap(\.transcriptionKey).first ?? "")|\(created)"
    }

    static func target(_ seconds: Double?) -> Double {
        guard let seconds, seconds > 0 else { return NanoPassagePick.defaultTarget }
        return seconds
    }

    /// The mood's picks made for the length closest to `target`; nil when
    /// none is close enough.
    static func saved(_ all: [NanoSavedPicks], mood: NanoMood, transcript: String, target: Double) -> NanoSavedPicks? {
        func ratio(_ picks: NanoSavedPicks) -> Double { max(picks.target, target) / max(0.1, min(picks.target, target)) }
        return all.filter { $0.mood == mood && $0.transcript == transcript && ratio($0) <= lengthSpread }
            .min { ratio($0) < ratio($1) }
    }

    /// The saved passages no part of which is in the reel, best first.
    static func others(_ picks: NanoSavedPicks, inReel: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        picks.ranges.filter { range in !inReel.contains { NanoPassagePick.overlap($0, range) } }
    }

    /// The mood's best passages for a reel of `target`; nil with none saved.
    static func best(_ picks: NanoSavedPicks, target: Double) -> [ClosedRange<Double>]? {
        fitted(ordered(picks.ranges, target: target), target: target)
    }

    /// Suggest Again: what is not in the reel, those not `shown` yet first,
    /// then from the best again, so presses go round and round. `shown` in
    /// the answer is what counts as shown from now on. Nil: every passage is
    /// in the reel already.
    static func again(_ picks: NanoSavedPicks, target: Double, inReel: [ClosedRange<Double>],
                      shown: [ClosedRange<Double>]) -> (ranges: [ClosedRange<Double>], shown: [ClosedRange<Double>])? {
        let free = others(picks, inReel: inReel)
        func wasShown(_ range: ClosedRange<Double>) -> Bool { shown.contains { NanoPassagePick.overlap($0, range) } }
        let left = free.filter { !wasShown($0) }
        // Room beside the last ones is filled from the best, which does not
        // start a new round: one too long for that room still gets its turn.
        guard let ranges = fitted(ordered(left, target: target) + ordered(free.filter(wasShown), target: target), target: target)
        else { return nil }
        return (ranges, left.isEmpty ? ranges : shown + ranges.filter { !wasShown($0) })
    }

    /// Passages far over the length wait behind the ones that fit.
    private static func ordered(_ ranges: [ClosedRange<Double>], target: Double) -> [ClosedRange<Double>] {
        func fits(_ range: ClosedRange<Double>) -> Bool { range.upperBound - range.lowerBound <= target * tooLong }
        return ranges.filter(fits) + ranges.filter { !fits($0) }
    }

    private static func fitted(_ ranges: [ClosedRange<Double>], target: Double) -> [ClosedRange<Double>]? {
        let chosen = NanoPassagePick.fit(ranges, target: target)
        return chosen.isEmpty ? nil : chosen
    }

    /// New passages go after the ones already there; repeats are dropped.
    static func merged(_ old: NanoSavedPicks, with new: [NanoSavedPicks.Passage]) -> NanoSavedPicks {
        var result = old
        for passage in new where !result.ranges.contains(where: { NanoPassagePick.overlap($0, passage.range) }) { result.passages.append(passage) }
        return result
    }
}
