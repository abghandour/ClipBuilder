import Foundation

/// A recipe's own AI model for some tasks (Express's model buttons, saved
/// with the settings and the recipe): task key → "provider|model". A run
/// made with them answers those tasks with that model; every other task,
/// and every run without them, follows Settings → AI.
nonisolated enum AITaskRouting {
    /// The settings and recipe key.
    static let key = "aiModels"

    /// The run's choices, set around a wizard batch (`generateWizardBatch`)
    /// and inherited by the tasks it starts.
    @TaskLocal static var overrides: [String: String] = [:]

    /// The (provider, model) a stored choice names; nil when it names none.
    static func route(_ tag: String?) -> (provider: String, model: String)? {
        guard let tag else { return nil }
        let parts = tag.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    /// Only well-formed choices; nil when none is left.
    static func cleaned(_ models: [String: String]?) -> [String: String]? {
        let kept = (models ?? [:]).filter { !$0.key.isEmpty && route($0.value) != nil }
        return kept.isEmpty ? nil : kept
    }
}
