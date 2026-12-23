import Foundation

/// What a new install still needs (docs/First-Run-Setup-Plan.md).
nonisolated struct FirstRunSetup: Equatable, Sendable {
    enum Step: String, CaseIterable, Identifiable, Sendable {
        case aiTools, brandKit, footage
        var id: String { rawValue }
    }

    static let seenKey = "setup.seen"

    var done: Set<Step>
    var isComplete: Bool { done.count == Step.allCases.count }

    /// A new profile starts with its own name as the brand name, so that
    /// alone says nothing about the brand kit.
    static func make(signedInTools: Int, profileName: String, brandName: String, logoPath: String, accentColor: String,
                     videos: Int) -> FirstRunSetup {
        func filled(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var done: Set<Step> = []
        if signedInTools > 0 { done.insert(.aiTools) }
        if filled(logoPath) || filled(accentColor) || (filled(brandName) && brandName != profileName) { done.insert(.brandKit) }
        if videos > 0 { done.insert(.footage) }
        return FirstRunSetup(done: done)
    }

    /// Opening unasked is for a new install only.
    static func opensByItself(seen: Bool, videos: Int, projects: Int, inTeam: Bool) -> Bool {
        !seen && videos == 0 && projects <= 1 && !inTeam
    }
}
