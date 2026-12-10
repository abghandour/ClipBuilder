import Foundation

/// What the Scenes grid's "Showing" menu can scope to, encoded in one
/// `Set<Int64>` so it persists in the project's scene run selection:
/// - empty: the project's active batches (the default);
/// - `recent.id` (-2): every batch analyzed in the last three days;
/// - `videoScopeID(videoID)` (-1000 − id): that video's active batch;
/// - positive ids: those batches, picked by hand (older ones included).
/// Ids from the retired batch column (-1 "All batches", -3…-9 type rows)
/// match nothing and fall back to the active batches when restored.
nonisolated enum SceneBatchFilter: Int64, CaseIterable, Sendable {
    case recent = -2

    /// Recent covers batches analyzed in the last three days.
    static let recentWindow: TimeInterval = 3 * 24 * 60 * 60

    var id: Int64 { rawValue }

    var title: String {
        switch self {
        case .recent: "Recent"
        }
    }

    var help: String {
        switch self {
        case .recent: "Scenes from batches analyzed in the last 3 days"
        }
    }

    /// What a batch needs to be matched by a scope.
    struct Run: Sendable {
        var id: Int64
        var analyzedAt: Date?
        var videoID: Int64 = 0
        /// The batch is its video's active one.
        var isActive = false
    }

    func matches(_ run: Run, now: Date) -> Bool {
        switch self {
        case .recent:
            guard let analyzedAt = run.analyzedAt else { return false }
            return now.timeIntervalSince(analyzedAt) <= Self.recentWindow
        }
    }

    /// Per-video scopes sit below this, one id per video.
    static let videoScopeBase: Int64 = -1000

    static func videoScopeID(_ videoID: Int64) -> Int64 { videoScopeBase - videoID }

    static func videoID(fromScope id: Int64) -> Int64? {
        id < videoScopeBase ? videoScopeBase - id : nil
    }

    /// A scope id this version understands (real batch ids are checked
    /// against the library separately).
    static func isScope(_ id: Int64) -> Bool {
        id == recent.id || videoID(fromScope: id) != nil
    }

    /// What a scene is matched by: its batch, or for a scene without one
    /// (picks from a video never analyzed) its video's scope id.
    static func key(runID: Int64?, videoID: Int64) -> Int64 { runID ?? videoScopeID(videoID) }

    /// The keys of `videoIDs`, videos with scenes but no batch at all, that a
    /// selection shows: all of them by default, else the ones chosen.
    static func batchlessKeys(for selection: Set<Int64>, videoIDs: Set<Int64>) -> Set<Int64> {
        let keys = Set(videoIDs.map(videoScopeID))
        return selection.isEmpty ? keys : keys.intersection(selection)
    }

    /// A selection without the ids that no longer stand for anything: deleted
    /// batches, removed videos, rows of the retired batch column.
    static func pruned(_ selection: Set<Int64>, runIDs: Set<Int64>, videoIDs: Set<Int64>) -> Set<Int64> {
        selection.filter { id in
            id == recent.id || runIDs.contains(id) || videoID(fromScope: id).map(videoIDs.contains) ?? false
        }
    }

    /// The batch ids a selection stands for: the picked batches, plus every
    /// batch a scope matches.
    static func runIDs(for selection: Set<Int64>, runs: [Run], now: Date) -> Set<Int64> {
        var ids = selection.filter { $0 > 0 }
        let recent = selection.contains(Self.recent.id)
        let videos = Set(selection.compactMap(videoID(fromScope:)))
        for run in runs {
            if recent && Self.recent.matches(run, now: now) { ids.insert(run.id) }
            if run.isActive && videos.contains(run.videoID) { ids.insert(run.id) }
        }
        return ids
    }
}
