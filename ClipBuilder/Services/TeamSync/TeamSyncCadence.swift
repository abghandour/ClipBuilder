import Foundation

/// When Team Sync sends and checks by itself (docs/Team-Sync-Cadence-Plan.md,
/// accepted December 20, 2026). Only sending and checking are automatic: a
/// full cycle, the only thing that applies teammates' rows and can clear
/// Undo, never starts from a timer, launch, resume or network return.
nonisolated enum TeamSyncCadence {
    /// Local changes go out this long after the waiting count last changed.
    static let sendDelay: TimeInterval = 45
    /// How often an active window asks whether teammates changed anything.
    static let checkInterval: TimeInterval = 180
    /// How often the scheduler looks at the waiting count.
    static let tick: TimeInterval = 15

    static let autoSendKey = "teamSync.autoSend"
    static let checkTeamKey = "teamSync.checkTeam"

    /// Both default to on (user decision, December 20, 2026).
    static func enabled(_ key: String, in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key)
    }

    /// Whether a quiet stretch has passed since the waiting count last changed.
    static func shouldSend(pending: Int, lastChange: Date, now: Date) -> Bool {
        pending > 0 && now.timeIntervalSince(lastChange) >= sendDelay
    }

    static func shouldCheck(lastCheck: Date?, now: Date, active: Bool) -> Bool {
        guard active else { return false }
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= checkInterval
    }

    /// A server row written after the last pull is a teammate's unless its
    /// stamp is one this Mac's own automatic send recorded.
    static func teammateWrote(serverStamps: [String: String], sentStamps: [String: String]) -> Bool {
        serverStamps.contains { sentStamps[$0.key] != $0.value }
    }
}
