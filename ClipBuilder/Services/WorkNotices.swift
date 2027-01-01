import Foundation

/// When finished work is worth a Mac notification, and its words. Pure;
/// `WorkNotifier` sends them.
nonisolated enum WorkNotices {
    /// Shorter work ends before anybody has gone elsewhere.
    static let longEnough: TimeInterval = 30
    /// Jobs that answer on the page that asked, or run by themselves.
    static let quiet: Set<AppJobKind> = [.teamSync, .voiceOver, .passageCheck, .topicNaming, .saveAvatars, .languageAssets,
                                         .detectLanguage, .sceneSearch, .imageSearch, .instagramPublish]

    enum Outcome: Equatable, Sendable { case done, failed(String), stopped }

    struct Notice: Equatable, Sendable {
        var title: String
        var body: String
    }

    static func notice(_ name: String, outcome: Outcome, seconds: TimeInterval, appIsActive: Bool, isOn: Bool = true) -> Notice? {
        guard isOn, !appIsActive, seconds >= longEnough else { return nil }
        switch outcome {
        case .stopped: return nil
        case .done: return Notice(title: "\(name): done", body: "It took \(clock(seconds)).")
        case .failed(let reason):
            let text = reason.split(separator: "\n").first.map(String.init) ?? ""
            return Notice(title: "\(name) stopped with a problem", body: text.isEmpty ? "Open Clip Builder to see what happened." : text)
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes < 1 ? "under a minute" : minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}
