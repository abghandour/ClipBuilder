import Foundation

/// The example in the scene search field, matched to the footage in view so a
/// podcast profile is not shown a fight example (and the reverse).
nonisolated enum SceneSearchExamples {
    /// The most common video type among the candidates decides; ties and
    /// untyped footage get the general example.
    static func placeholder(types: [VideoType?]) -> String {
        var counts: [VideoType: Int] = [:]
        for case let type? in types { counts[type, default: 0] += 1 }
        let top = counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key.rawValue > $1.key.rawValue) }
        let tied = top.map { best in counts.values.filter { $0 == best.value }.count > 1 } ?? true
        return example(for: tied ? nil : top?.key)
    }

    static func example(for type: VideoType?) -> String {
        switch type {
        case .fight, .recap: "e.g. the knockdown, or the exchange against the fence"
        case .training: "e.g. the coach correcting a fighter's guard on the pads"
        case .interview, .podcast, .talkingHead: "e.g. the guest laughing at the host's story"
        case .screen: "e.g. the moment the settings panel opens"
        case .other, nil: "e.g. the moment everyone starts laughing"
        }
    }
}
