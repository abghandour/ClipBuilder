import Foundation

/// How the timeline keeps up with playback: it turns a page when the
/// playhead runs off the right edge, and leaves the view alone when the user
/// has scrolled somewhere else.
nonisolated enum PlayheadFollow {
    /// Where the playhead lands after a page turn, as a share of the width.
    static let lead = 0.08

    /// The scroll offset to move to, in points; nil to stay. `from` and `to`
    /// are the playhead before and after one tick of playback.
    static func offset(from: Double, to: Double, scale: Double, visible offset: Double, width: Double) -> Double? {
        guard width > 0, scale > 0 else { return nil }
        // Playback moves a little at a time; a scrub or a jump is the user's.
        guard to > from, to - from < 1 else { return nil }
        let before = from * scale, now = to * scale
        guard before >= offset, before <= offset + width, now > offset + width else { return nil }
        return max(0, now - width * lead)
    }

    /// Playback starts: bring the playhead into view when it is not.
    static func start(at time: Double, scale: Double, visible offset: Double, width: Double) -> Double? {
        guard width > 0, scale > 0 else { return nil }
        let now = time * scale
        return now >= offset && now < offset + width ? nil : max(0, now - width * lead)
    }
}
