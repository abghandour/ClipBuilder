import Foundation

/// Navigation preference only; Full and Express keep independent settings.
nonisolated enum WizardMode: String, CaseIterable, Sendable {
    // The tabs' order. Express is the default (see `remembered`).
    // Nano keeps the raw value "neo" (its name before 2026-12-15) so a
    // remembered tab still opens it.
    case nano = "neo", express, full

    var label: String {
        switch self {
        case .nano: "Nano"
        case .full: "Full"
        case .express: "Express"
        }
    }

    var systemImage: String {
        switch self {
        case .nano: "sparkles"
        case .full: "wand.and.stars"
        case .express: "wand.and.stars.inverse"
        }
    }

    static func remembered(profileName: String, defaults: UserDefaults = .standard) -> WizardMode {
        defaults.string(forKey: "wizard.mode.\(profileName)").flatMap(WizardMode.init(rawValue:)) ?? .express
    }

    func remember(profileName: String, defaults: UserDefaults = .standard) {
        let key = "wizard.mode.\(profileName)"
        guard defaults.string(forKey: key) != rawValue else { return }
        defaults.set(rawValue, forKey: key)
    }
}
