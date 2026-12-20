import Foundation
import Testing
@testable import Clip_Builder

struct TeamSyncScheduleTests {
    @Test("Full cycles, the only ones that apply teammates' rows, never run on their own")
    func fullCyclesManualOnly() {
        #expect(TeamSyncSchedule.fullCyclesManualOnly)
    }

    @Test("The idle status tells the user whether Sync Now has work")
    func idleStatus() {
        #expect(TeamSyncSchedule.idleStatus(pendingChanges: 0) == "Ready to sync")
        #expect(TeamSyncSchedule.idleStatus(pendingChanges: 1) == "1 change waiting")
        #expect(TeamSyncSchedule.idleStatus(pendingChanges: 12) == "12 changes waiting")
    }

    @Test("Teammates' changes come first in the status")
    func teamChangesFirst() {
        #expect(TeamSyncSchedule.idleStatus(pendingChanges: 3, teamChanges: 1) == "1 new from team")
        #expect(TeamSyncSchedule.idleStatus(pendingChanges: 0, teamChanges: 4) == "4 new from team")
    }
}

struct TeamSyncCadenceTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    @Test("Changes go out only after a quiet stretch")
    func sendDelay() {
        #expect(!TeamSyncCadence.shouldSend(pending: 0, lastChange: start, now: start.addingTimeInterval(600)))
        #expect(!TeamSyncCadence.shouldSend(pending: 2, lastChange: start, now: start.addingTimeInterval(30)))
        #expect(TeamSyncCadence.shouldSend(pending: 2, lastChange: start, now: start.addingTimeInterval(45)))
    }

    @Test("Checks run only in an active window, at once and then every interval")
    func checkInterval() {
        #expect(!TeamSyncCadence.shouldCheck(lastCheck: nil, now: start, active: false))
        #expect(TeamSyncCadence.shouldCheck(lastCheck: nil, now: start, active: true))
        #expect(!TeamSyncCadence.shouldCheck(lastCheck: start, now: start.addingTimeInterval(120), active: true))
        #expect(TeamSyncCadence.shouldCheck(lastCheck: start, now: start.addingTimeInterval(180), active: true))
    }

    @Test("A row stamped after the last pull is a teammate's unless this Mac's own send stamped it")
    func teammateWrote() {
        let mine = ["a": "2026-12-20T10:00:00.1+00:00"]
        #expect(!TeamSyncCadence.teammateWrote(serverStamps: [:], sentStamps: [:]))
        #expect(!TeamSyncCadence.teammateWrote(serverStamps: mine, sentStamps: mine))
        #expect(TeamSyncCadence.teammateWrote(serverStamps: ["a": "2026-12-20T10:05:00+00:00"], sentStamps: mine))
        #expect(TeamSyncCadence.teammateWrote(serverStamps: ["b": "2026-12-20T10:05:00+00:00"], sentStamps: mine))
    }

    @Test("Both automatic settings default to on")
    func defaultsOn() throws {
        let defaults = try #require(UserDefaults(suiteName: "TeamSyncCadenceTests.\(UUID())"))
        #expect(TeamSyncCadence.enabled(TeamSyncCadence.autoSendKey, in: defaults))
        defaults.set(false, forKey: TeamSyncCadence.autoSendKey)
        #expect(!TeamSyncCadence.enabled(TeamSyncCadence.autoSendKey, in: defaults))
    }
}
