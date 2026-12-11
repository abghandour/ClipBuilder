import Foundation

/// Navigation preference only; Full and Express keep independent settings.
nonisolated enum WizardMode: String, CaseIterable, Sendable {
    // The tabs' order. Express is the default (see `remembered`).
    case neo, express, full

    var label: String {
        switch self {
        case .neo: "Neo"
        case .full: "Full"
        case .express: "Express"
        }
    }

    var systemImage: String {
        switch self {
        case .neo: "sparkles"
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
