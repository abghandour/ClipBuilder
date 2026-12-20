import Foundation

/// What the title bar shows for Team Sync: nothing until Team settings hold a
/// server key; Join Team while this profile is not on a team (unless the
/// user chose "Don't show again"); Sign In when it is attached but signed
/// out; the Sync control once it is connected.
nonisolated enum TeamSyncTitlebarMode: Equatable, Sendable {
    case hidden, join, signIn, sync

    static func current(configured: Bool, attached: Bool, signedIn: Bool,
                        joinPromptsHidden: Bool = false) -> TeamSyncTitlebarMode {
        guard configured || attached else { return .hidden }
        if attached { return signedIn ? .sync : .signIn }
        return joinPromptsHidden ? .hidden : .join
    }
}
