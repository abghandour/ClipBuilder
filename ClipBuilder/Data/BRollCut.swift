import Foundation

/// Editable scene cutaway, always on the source recording's transcript clock.
nonisolated struct BRollCut: Codable, Sendable, Hashable, Identifiable {
    enum Origin: String, Codable, Sendable, Hashable { case auto, ai, user }

    var id = UUID()
    var start: Double
    var end: Double
    var sceneID: Int64
    /// Seconds into the B-roll scene, not into its recording.
    var sceneOffset: Double
    var reason: String
    var origin: Origin
    /// A whole project video picked as B-roll (Nano's Sources tab), not a
    /// scene: `sceneID` is 0 and `sceneOffset` counts from the video's start.
    var videoID: Int64? = nil
    /// Nano: the pieces of one B-roll that runs across passage cuts share
    /// this id (the B-roll's own); a B-roll inside one passage has none.
    var spanID: UUID? = nil
}
