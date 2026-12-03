import Foundation

/// Keeps reels away from moments where the person on camera looks away.
/// Works from a recording's stored gaze measurement: the planner is told
/// which candidate scenes have such stretches, and a plan that still uses
/// one is sent back once for a correction. A recording that was never
/// measured is left alone.
nonisolated enum GazeAvoidance {
    /// One measured recording.
    struct Source: Sendable {
        var spans: [GazeSpanRecord]
        var separateFeeds: Bool
    }

    /// A scene is annotated for the planner from this share of its length.
    static let noteShare = 0.15
    /// A planned clip is rejected from this share; the same line the
    /// render log has always used for its warning.
    static let rejectShare = 1.0 / 3

    /// Said once in the plan prompt when any candidate carries a note.
    static let rule = """
    GAZE: a scene marked LOOKS-AWAY has measured stretches (source seconds) where the person on camera looks down, aside or turns away. \
    Prefer scenes without the mark. When you use a marked scene, set the clip's start and end so those stretches are left out. \
    Never pick a clip where the person looks away for a third or more of it.
    """

    /// The stretches of `range` where the most-distracted person looks
    /// away, merged, longest first kept, in time order.
    static func stretches(in range: ClosedRange<Double>, source: Source, limit: Int = 4) -> [ClosedRange<Double>] {
        let tile = GazeReport.summary(source.spans, range: range, separateFeeds: source.separateFeeds).tile
        let clipped = source.spans
            .filter { $0.meterVersion == GazeMeter.meterVersion && $0.tile == tile }
            .compactMap { span -> ClosedRange<Double>? in
                let start = max(range.lowerBound, span.start), end = min(range.upperBound, span.end)
                return end > start ? start...end : nil
            }
            .sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Double>] = []
        for stretch in clipped {
            // Glances under half a second apart read as one look away.
            if let last = merged.last, stretch.lowerBound <= last.upperBound + 0.5 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, stretch.upperBound)
            } else {
                merged.append(stretch)
            }
        }
        let kept = merged.sorted { ($0.upperBound - $0.lowerBound) > ($1.upperBound - $1.lowerBound) }.prefix(limit)
        return kept.sorted { $0.lowerBound < $1.lowerBound }
    }

    private static func text(_ stretches: [ClosedRange<Double>]) -> String {
        stretches.map { String(format: "%.1f-%.1f", locale: Locale(identifier: "en_US_POSIX"), $0.lowerBound, $0.upperBound) }
            .joined(separator: ", ")
    }

    /// The mark on a candidate scene's line, or nil when the person holds
    /// their gaze through it.
    static func sceneNote(range: ClosedRange<Double>, source: Source) -> String? {
        let share = GazeReport.summary(source.spans, range: range, separateFeeds: source.separateFeeds).share
        guard share >= noteShare else { return nil }
        let away = stretches(in: range, source: source)
        return "LOOKS-AWAY \(Int((share * 100).rounded()))%" + (away.isEmpty ? "" : " (away at \(text(away)))")
    }

    /// One finding per planned clip the person looks away through, worded
    /// for the planner's correction request.
    static func findings(clips: [(sceneID: Int64, start: Double, end: Double)], sceneVideo: [Int64: Int64],
                         sources: [Int64: Source]) -> [String] {
        clips.enumerated().compactMap { index, clip in
            guard clip.end > clip.start, let videoID = sceneVideo[clip.sceneID], let source = sources[videoID] else { return nil }
            let range = clip.start...clip.end
            let share = GazeReport.summary(source.spans, range: range, separateFeeds: source.separateFeeds).share
            guard share >= rejectShare else { return nil }
            let away = stretches(in: range, source: source)
            return "Clip \(index + 1) (scene #\(clip.sceneID)): the person on camera looks away for \(Int((share * 100).rounded()))% of it"
                + (away.isEmpty ? "" : " (at \(text(away)))")
                + ". Use a different moment, or move its start and end to leave those seconds out."
        }
    }
}
