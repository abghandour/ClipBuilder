import Foundation

/// Which language a reel is in when it is published, and the account that
/// language usually goes to. Pure.
nonisolated enum PublishLanguage {
    /// "pt"; nil when neither the reel nor its project says.
    static func code(reel: String?, spoken: [String]) -> String? {
        let own = (reel ?? "").trimmingCharacters(in: .whitespaces)
        if !own.isEmpty { return ProjectLanguageResolver.languageCode(own).lowercased() }
        let project = Set(spoken.map { ProjectLanguageResolver.languageCode($0).lowercased() }.filter { !$0.isEmpty })
        return project.count == 1 ? project.first : nil
    }

    /// "English · Dubbed"
    static func label(code: String?, dubbed: Bool) -> String? {
        code.map { DubLanguageChoices.languageName($0) + (dubbed ? " · Dubbed" : "") }
    }

    static func account(for code: String?, remembered: [String: String]?, accounts: [String]) -> String? {
        guard let code, let name = remembered?[code] else { return nil }
        return accounts.first { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Said when the chosen account is not the one this language goes to, or
    /// is the one another language goes to.
    static func warning(code: String?, chosen: String?, remembered: [String: String]?, accounts: [String]) -> String? {
        guard let code, let chosen else { return nil }
        let name = DubLanguageChoices.languageName(code)
        if let usual = account(for: code, remembered: remembered, accounts: accounts) {
            return usual.caseInsensitiveCompare(chosen) == .orderedSame ? nil
                : "Your \(name) reels usually go to @\(usual). This one goes to @\(chosen)."
        }
        let others = (remembered ?? [:]).filter { $0.key != code && $0.value.caseInsensitiveCompare(chosen) == .orderedSame }
            .map { DubLanguageChoices.languageName($0.key) }.sorted()
        guard accounts.count > 1, let other = others.first else { return nil }
        return "This reel is in \(name), and @\(chosen) is where your \(other) reels go."
    }
}
