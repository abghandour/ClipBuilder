import Foundation

/// The part of a talking-head clip worth keeping (the recipe's `trimEdges`):
/// the silence before the first word and after the last is cut, keeping a
/// short breath either side and never cutting more than `maximumCut` from
/// an end, from the word timings.
nonisolated enum TalkingHeadRange {
    /// Kept before the first word and after the last, seconds.
    static let pad = 0.15
    /// The most cut from either end, seconds.
    static let maximumCut = 0.6

    /// The kept range in the clip's own seconds; the whole clip when no
    /// word has a usable time.
    static func trimmed(duration: Double, words: [TranscriptWord]) -> ClosedRange<Double> {
        guard duration.isFinite, duration > 0 else { return 0...max(0, duration.isFinite ? duration : 0) }
        let timed = words.filter { $0.start.isFinite && $0.end.isFinite && $0.end >= $0.start
            && $0.end > 0 && $0.start < duration }
        guard let first = timed.map(\.start).min(), let last = timed.map(\.end).max() else { return 0...duration }
        let start = min(maximumCut, max(0, first - pad))
        let end = max(duration - maximumCut, min(duration, last + pad))
        guard end > start else { return 0...duration }
        return start...end
    }

    /// The spoken words of a transcript: each original row's timed words,
    /// or the row itself as one word when it has none. Translations are
    /// timed from the original and do not count.
    static func words(rows: [TranscriptRow]) -> [TranscriptWord] {
        rows.filter { !$0.isTranslation }.flatMap { row -> [TranscriptWord] in
            if let words = row.words, !words.isEmpty { return words }
            return [TranscriptWord(word: row.text, start: row.startTime, end: row.endTime)]
        }
    }

    /// The one clip a Talking Head reel starts from: the whole recording,
    /// trimmed at its silent edges when the recipe's `trimEdges` is on.
    static func seed(duration: Double, rows: [TranscriptRow], trimEdges: Bool) -> ClosedRange<Double> {
        let whole = 0...max(0, duration.isFinite ? duration : 0)
        guard trimEdges else { return whole }
        return trimmed(duration: duration, words: words(rows: rows))
    }
}
