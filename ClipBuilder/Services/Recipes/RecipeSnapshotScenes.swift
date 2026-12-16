import Foundation

/// The scenes a recipe's snapshots are drawn from (`RecipeSnapshotPlanner`).
nonisolated enum RecipeSnapshotScenes {
    /// The scenes snapshots can show: analyzed, kept, not B-roll, with length.
    static func usable(_ scenes: [SceneRecord]) -> [SceneRecord] {
        scenes.filter { !$0.excluded && !$0.ignored && !$0.isBRoll && $0.endTime > $0.startTime && $0.isPresent }
    }

    /// The run's scenes when `runVideoIDs` are asked for and have some to
    /// show; a run video with no scenes at all (a Talking Head video is
    /// only transcribed) stands in as one scene of the whole video, so its
    /// poster shows that video, not another one's frames. Otherwise every
    /// usable scene.
    static func plan(scenes: [SceneRecord], videos: [VideoRecord], runOnly: Bool,
                     runVideoIDs: Set<Int64>) -> [SceneRecord] {
        let usable = usable(scenes)
        guard runOnly, !runVideoIDs.isEmpty else { return usable }
        let withScenes = Set(scenes.map(\.videoID))
        let standIns = videos.filter { runVideoIDs.contains($0.id) && !withScenes.contains($0.id) }
            .sorted { $0.id < $1.id }
            .compactMap(standIn(for:))
        let run = usable.filter { runVideoIDs.contains($0.videoID) } + standIns
        return run.isEmpty ? usable : run
    }

    /// The whole video as a scene of its own; nil when it is not here or has no length.
    static func standIn(for video: VideoRecord) -> SceneRecord? {
        guard let path = video.path, video.isPresent, video.duration > 0 else { return nil }
        var scene = SceneRecord(id: -video.id, videoID: video.id, runID: nil, startTime: 0, endTime: video.duration,
                                originalStart: 0, originalEnd: video.duration, narrative: nil, score: nil, excitement: nil,
                                parentSceneID: nil, excluded: false, ignored: false, favorite: false,
                                cropXFrac: nil, freeCropsJSON: nil, centerStagePathJSON: nil, tags: [],
                                gradeAverage: nil, gradeCount: 0, lastGrade: nil, videoPath: path,
                                videoFilename: video.filename, videoDuration: video.duration,
                                videoWidth: video.width, videoHeight: video.height, wide: video.wide)
        scene.sourceAvailable = video.sourceAvailable
        return scene
    }
}
