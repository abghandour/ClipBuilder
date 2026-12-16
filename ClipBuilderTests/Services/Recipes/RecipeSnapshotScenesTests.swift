import Foundation
import Testing
@testable import Clip_Builder

struct RecipeSnapshotScenesTests {
    private func video(_ id: Int64) -> VideoRecord {
        var video = Fixtures.video(id: id)
        video.filename = "video\(id).mp4"
        video.path = "/tmp/video\(id).mp4"
        video.sourceAvailable = true
        return video
    }

    private func scene(_ id: Int64, video: Int64) -> SceneRecord {
        var scene = Fixtures.scene(id: id)
        scene.videoID = video
        scene.sourceAvailable = true
        return scene
    }

    /// A Talking Head video, only transcribed, has no scenes: its poster
    /// draws on the whole video, not on another video's scenes.
    @Test func aRunVideoWithoutScenesStandsInForItself() throws {
        let scenes = [scene(1, video: 1), scene(2, video: 1)]
        let videos = [video(1), video(2)]
        let planned = RecipeSnapshotScenes.plan(scenes: scenes, videos: videos, runOnly: true, runVideoIDs: [2])
        let only = try #require(planned.first)
        #expect(planned.count == 1)
        #expect(only.videoID == 2)
        #expect(only.startTime == 0)
        #expect(only.endTime == 10)
        #expect(only.videoPath == "/tmp/video2.mp4")
        #expect(only.isPresent)
    }

    @Test func runScenesAndStandInsTogetherElseEveryScene() {
        let scenes = [scene(1, video: 1), scene(2, video: 3)]
        let videos = [video(1), video(2), video(3)]
        let both = RecipeSnapshotScenes.plan(scenes: scenes, videos: videos, runOnly: true, runVideoIDs: [1, 2])
        #expect(both.map(\.videoID) == [1, 2])
        // The profile's posters keep to analyzed scenes.
        let profile = RecipeSnapshotScenes.plan(scenes: scenes, videos: videos, runOnly: false, runVideoIDs: [2])
        #expect(profile.map(\.id) == [1, 2])
        // A run video that is not here, or has only excluded scenes, gets no stand-in.
        var missing = video(4)
        missing.sourceAvailable = false
        var excluded = scene(5, video: 5)
        excluded.excluded = true
        let fallback = RecipeSnapshotScenes.plan(scenes: scenes + [excluded], videos: videos + [missing, video(5)],
                                                 runOnly: true, runVideoIDs: [4, 5])
        #expect(fallback.map(\.id) == [1, 2])
    }
}
