import Foundation

/// Navigation preference only; Full and Express keep independent settings.
nonisolated enum WizardMode: String, CaseIterable, Sendable {
    // The tabs' order. Nano is the default (see `remembered`): its first step
    // leads to the other two for what it does not make.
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

    /// When to pick this one, in a line.
    var summary: String {
        switch self {
        case .nano: "One video, step by step: pick the lines you want and get that reel."
        case .express: "A fight or training video: a few choices, and AI finds the action."
        case .full: "Several videos or an idea, with every setting."
        }
    }

    var systemImage: String {
        switch self {
        case .nano: "sparkles"
        case .full: "wand.and.stars"
        case .express: "wand.and.stars.inverse"
        }
    }

    /// The tab "Generate with AI Wizard" opens for these videos: Nano for one
    /// it can make reels of, Express for one of another type, Full for several.
    static func opening(_ types: [VideoType?]) -> WizardMode {
        guard types.count == 1, let type = types.first else { return .full }
        return type == nil || NanoVideoFilter.isNanoType(type) ? .nano : .express
    }

    static func remembered(profileName: String, defaults: UserDefaults = .standard) -> WizardMode {
        defaults.string(forKey: "wizard.mode.\(profileName)").flatMap(WizardMode.init(rawValue:)) ?? .nano
    }

    func remember(profileName: String, defaults: UserDefaults = .standard) {
        let key = "wizard.mode.\(profileName)"
        guard defaults.string(forKey: key) != rawValue else { return }
        defaults.set(rawValue, forKey: key)
    }
}
