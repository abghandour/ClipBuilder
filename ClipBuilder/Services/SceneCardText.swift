import Foundation

/// A scene card's two lines. Pure.
nonisolated enum SceneCardText {
    /// What happens in it; the recording's name until the AI has said.
    static func title(_ scene: SceneRecord) -> String {
        let story = scene.narrative?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return story.isEmpty ? (scene.videoFilename as NSString).deletingPathExtension : story
    }

    /// "2:04–2:48 · interview.mp4", and that it is a part when it is.
    static func place(_ scene: SceneRecord) -> String {
        "\(scene.startTime.timecode)–\(scene.endTime.timecode)" + (scene.parentSceneID == nil ? "" : " · part of a sequence") + " · " + scene.videoFilename
    }
}
