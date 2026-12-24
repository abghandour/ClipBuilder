import AppKit
import Foundation

/// Automatic sending and the "new from team" check
/// (docs/Team-Sync-Cadence-Plan.md). Neither applies teammates' rows, so
/// neither can clear Undo: that stays with the full cycle the user starts.
extension TeamSyncState {
    func startCadence() {
        stopCadence()
        guard attached else { return }
        let captured = generation
        cadencePending = -1
        cadenceLastChange = .now
        cadenceLastCheck = nil
        cadenceWasActive = false
        cadenceSendHeldAt = nil
        cadenceHeldForTeam = false
        cadenceNeedsUpdate = false
        cadenceLastError = nil
        teamChangesWaiting = 0
        cadenceTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let state = self, state.generation == captured else { return }
                await state.cadenceTick()
                try? await Task.sleep(for: .seconds(TeamSyncCadence.tick))
            }
        }
    }

    func stopCadence() {
        cadenceTask?.cancel()
        cadenceTask = nil
        cadenceWork?.cancel()
    }

    private var cadenceIdle: Bool {
        cadenceLive && online && !replacingProfile && !cycleInFlight && cadenceWork == nil && !cadenceNeedsUpdate
    }

    /// Still worth writing results for, after an await.
    private var cadenceLive: Bool {
        attached && signedIn && !paused && !leaving && !Task.isCancelled
    }

    private func cadenceTick() async {
        guard cadenceIdle, let db = store?.database else { return }
        let captured = generation
        let pending = (try? await db.syncPendingCount()) ?? 0
        guard captured == generation, cadenceIdle else { return }
        let now = Date.now
        if pending != cadencePending {
            cadencePending = pending
            cadenceLastChange = now
            if cadenceSendHeldAt != pending { cadenceSendHeldAt = nil }
            await showIdle()
            guard captured == generation, cadenceIdle else { return }
        }
        // Coming back to the app asks right away instead of at the next interval.
        let active = NSApp?.isActive ?? false
        if active && !cadenceWasActive { cadenceLastCheck = nil }
        cadenceWasActive = active
        if TeamSyncCadence.enabled(TeamSyncCadence.autoSendKey), !cadenceHeldForTeam, cadenceSendHeldAt == nil,
           TeamSyncCadence.shouldSend(pending: pending, lastChange: cadenceLastChange, now: now) {
            await runCadence { await $0.sendAutomatically(generation: captured) }
        } else if TeamSyncCadence.enabled(TeamSyncCadence.checkTeamKey),
                  TeamSyncCadence.shouldCheck(lastCheck: cadenceLastCheck, now: now, active: active) {
            await runCadence { await $0.checkTeam(generation: captured) }
        }
    }

    private func runCadence(_ work: @escaping (TeamSyncState) async -> Void) async {
        let task = Task { [weak self] in
            guard let self else { return }
            await work(self)
        }
        cadenceWork = task
        await task.value
        cadenceWork = nil
    }

    private func cadenceEngine() async throws -> SyncEngine? {
        guard let store, let db = store.database, let team = store.activeProfile.teamID,
              let profile = store.activeProfile.profileID else { return nil }
        let client = try await session().client()
        return SyncEngine(database: db, client: client, scope: SyncScope(teamID: team, profileID: profile))
    }

    private func sendAutomatically(generation captured: Int) async {
        guard let store, let db = store.database else { return }
        do {
            guard let engine = try await cadenceEngine() else { return }
            guard try await coordinator.run({ try await engine.pushOnly() }) else { return }
            guard captured == generation, cadenceLive else { return }
            let result = await engine.lastPushOnly
            let pending = (try? await db.syncPendingCount()) ?? 0
            // No await between this check and the writes below.
            guard captured == generation, cadenceLive else { return }
            cadenceLastError = nil
            switch result {
            case .sent(let count):
                noteSent(count)
                // Nothing it may send (only the shared profile, which a full
                // sync merges) waits for the count to change. A send that
                // went out leaves the rest to the next pass: an edit made
                // meanwhile is sent then.
                // Held only when the count is the one this send started from:
                // an edit that landed during it changes the count and is sent.
                if count == 0, pending > 0, pending == cadencePending { cadenceSendHeldAt = pending }
            case .teamChanged(let count):
                noteSent(count)
                let waiting = (try? await engine.teamChangesWaiting()) ?? nil
                guard captured == generation, cadenceLive else { return }
                // Set together: a hold always shows the full sync it waits for.
                cadenceHeldForTeam = true
                teamChangesWaiting = max(1, waiting ?? 1)
                cadenceLastCheck = .now
            case .needsFullSync, nil:
                cadenceHeldForTeam = true
            }
            cadencePending = pending
            cadenceLastChange = .now
            await showIdle()
        } catch {
            guard captured == generation else { return }
            cadenceLastChange = .now  // try again after another quiet stretch
            await cadenceFailed(error, sending: true)
        }
    }

    private func checkTeam(generation captured: Int) async {
        cadenceLastCheck = .now
        do {
            guard let engine = try await cadenceEngine() else { return }
            // A shared key added, replaced or gone, and whether this account
            // is still on the team (which pauses sync).
            try? await refreshSharedKeys()
            guard captured == generation, cadenceLive else { return }
            let waiting = try await engine.teamChangesWaiting()
            guard captured == generation, cadenceLive, let waiting else { return }
            cadenceLastError = nil
            // A send held for a teammate's write keeps offering the full sync,
            // even when the count misses that write (this account on another
            // Mac, or a send cut off before its stamps were recorded).
            let shown = cadenceHeldForTeam ? max(1, waiting) : waiting
            if shown != teamChangesWaiting {
                teamChangesWaiting = shown
                await showIdle()
            }
        } catch {
            guard captured == generation else { return }
            await cadenceFailed(error, sending: false)
        }
    }

    private func noteSent(_ count: Int) {
        guard count > 0, let store else { return }
        let line = count == 1 ? "Sent 1 change" : "Sent \(count) changes"
        lastSyncedAt = .now
        lastSyncSummary = line
        store.logEvent("job", "Team sync: \(line) (automatic)")
    }

    /// Quiet failures: offline and signed-out show on the chip as they do
    /// for a full cycle; anything else is written to the Errors log once,
    /// not once per retry.
    private func cadenceFailed(_ error: Error, sending: Bool) async {
        if error is CancellationError || Task.isCancelled { return }
        // Offline or a dropped request: the next tick tries again. The
        // network monitor, not this, decides the Offline label.
        if error is URLError { return }
        guard cadenceLive else { return }
        if case SyncError.signedOut = error { forgetAccount(); status = "Team: signed out"; return }
        if case SyncError.needsUpdate = error {
            cadenceNeedsUpdate = true; teamChangesWaiting = 0; status = "Sync needs update"; return
        }
        if case SyncError.alreadySyncing = error { return }
        let text = error.localizedDescription
        if cadenceLastError != text {
            cadenceLastError = text
            ErrorLog.record(sending ? "Team sync (automatic send)" : "Team sync (check)", text)
        }
        // A full cycle waiting on this send sets its own status.
        if sending, !syncing { status = "Couldn't send · will retry" }
    }
}
