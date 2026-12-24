import Foundation

/// The team's shared service keys on this Mac, and removing members
/// (docs/Team-Keys-Plan.md).
extension TeamSyncState {
    nonisolated static let removedMessage = "This account is no longer on the team, so sync stopped and the team's shared keys were removed from this Mac. Your videos and projects stay here. If your team uses another email address for you, sign in with that one."

    var pausedStatus: String { removedFromTeam ? "Not on this team" : "Sync paused" }

    var isTeamOwner: Bool { teamRole == "owner" }

    /// The signed-in account owns the team shown under Members.
    var ownsSelectedTeam: Bool {
        let mine = TeamSignIn.email(email)
        return !mine.isEmpty && members.contains { TeamSignIn.email($0.email) == mine && $0.role == "owner" }
    }

    private var activeKeyScope: ServiceKeyScope? { (store?.activeProfile).flatMap(ServiceKeyScope.init) }

    /// Called whenever the open profile or its team changes: keys are read
    /// for it from here on.
    func configureKeys() {
        keyRefresh?.cancel()
        let scope = activeKeyScope
        if ServiceKeys.activate(scope) {
            outdateKeyWork()
            teamRole = nil
            sharedKeys = [:]
            removedFromTeam = false
            // Not at launch, before anything read a key.
            if keysConfigured { postKeyChange([.elevenLabs, .syncLabs]) }
        }
        keysConfigured = true
        guard scope != nil, !BugReporting.isTestHost else { return }
        startKeyRefresh()
    }

    /// The open profile just joined this team. Copies may already be on this
    /// Mac (another profile or channel), which no check would report as new.
    func adoptKeys(scope: ServiceKeyScope) {
        guard ServiceKeys.activate(scope) else { return }
        outdateKeyWork()
        teamRole = nil
        sharedKeys = [:]
        removedFromTeam = false
        keysChanged(SharedKeyService.allCases)
    }

    /// Checks and changes under way must not write here any more.
    private func outdateKeyWork() {
        keyEpoch += 1
        keyRefresh?.cancel()
        changingSharedKey = false
    }

    /// A check that reports nothing: offline, the copies on this Mac are used.
    func startKeyRefresh() {
        guard attached, !leaving else { return }
        Task { try? await refreshSharedKeys() }
    }

    /// Brings this Mac's copies in line with the server's. One at a time: a
    /// second caller waits for the first and shares its answer. Throws
    /// `removedFromTeam` once the account is no longer a member. A caller
    /// that is stopped stops the check, so it never waits out a slow server.
    func refreshSharedKeys() async throws {
        let task: Task<Void, Error>
        if let running = keyRefresh, !running.isCancelled { task = running } else {
            let earlier = keyRefresh
            task = Task { [weak self] in
                _ = await earlier?.result
                try Task.checkCancellation()
                try await self?.performKeyRefresh()
            }
            keyRefresh = task
        }
        defer { if keyRefresh == task { keyRefresh = nil } }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Stops a check and waits for it, so it cannot write a key back.
    func stopKeyRefresh() async {
        let running = keyRefresh
        running?.cancel()
        _ = await running?.result
    }

    private func performKeyRefresh() async throws {
        guard attached, !leaving, signedIn, let scope = activeKeyScope else { return }
        let captured = generation, epoch = keyEpoch
        // Off the main actor: a keychain prompt must not freeze the window.
        let held = try await Task.detached { try SharedKeyRefresh.held(scope: scope) }.value
        try checkKeyRefresh(captured, epoch)
        sharedKeys = held
        let client = try await authenticatedClient()
        let outcome = try await SharedKeyRefresh.run(client: client, scope: scope, held: held)
        // No await from here on: nothing can change between this and the writes.
        try checkKeyRefresh(captured, epoch)
        switch outcome {
        case .unsupported: return
        case .notMember:
            noteRemovedFromTeam(scope: scope)
            throw SyncError.removedFromTeam
        case .member(let role, let writes):
            teamRole = role
            if removedFromTeam {
                removedFromTeam = false
                message = nil
                if paused { status = pausedStatus }
            }
            // On the main actor so a sign-out can't slip between the check above
            // and the write; rare, and only an ad-hoc build could prompt here.
            for write in writes {
                try SharedKeyStore().write(write.stored, service: write.service, scope: scope)
                sharedKeys[write.service] = write.stored?.revision
                store?.logEvent("job", write.stored == nil ? "The team stopped sharing its \(write.service.label) key."
                                : "Got the team's \(write.service.label) key.")
                keysChanged([write.service])
            }
        }
    }

    private func checkKeyRefresh(_ captured: Int, _ epoch: Int) throws {
        try Task.checkCancellation()
        // During the owner's change the server may have answered from before it.
        guard captured == generation, epoch == keyEpoch, !changingSharedKey, signedIn, !leaving else { throw CancellationError() }
    }

    private func noteRemovedFromTeam(scope: ServiceKeyScope) {
        let wasPaused = paused
        forgetSharedKeys(scope: scope)
        removedFromTeam = true
        teamRole = nil
        if !paused { setPaused(true) }
        status = pausedStatus
        message = Self.removedMessage
        // Once: the pause is saved, so later launches only say it in Settings.
        if !wasPaused { store?.presentNotice("You're no longer on this team", Self.removedMessage) }
    }

    /// Deletes this Mac's copies of one profile's shared keys.
    func forgetSharedKeys(scope: ServiceKeyScope) {
        let open = scope == activeKeyScope || scope == ServiceKeys.scope
        if open { outdateKeyWork() }
        do { try SharedKeyStore().removeAll(scope: scope) }
        catch { ErrorLog.record("Team keys", "A shared key could not be removed from this Mac's keychain.") }
        guard open else { return }
        sharedKeys = [:]
        postKeyChange(SharedKeyService.allCases)
    }

    /// The account ended here (signed out, expired, or another one signed
    /// in): the copies for every team profile go, and come back with the
    /// next sign-in.
    func forgetAllSharedKeys() {
        outdateKeyWork()
        teamRole = nil
        removedFromTeam = false
        guard let store else { return }
        for scope in Set((store.profiles + [store.activeProfile]).compactMap(ServiceKeyScope.init)) {
            forgetSharedKeys(scope: scope)
        }
    }

    /// The owner shares a key with everyone on the open profile, or replaces it.
    func shareKey(_ key: String, service: SharedKeyService) async throws {
        try await changeSharedKey(service) { client, scope in
            try await client.setServiceKey(key, service: service, scope: scope)
        }
    }

    func stopSharingKey(_ service: SharedKeyService) async throws {
        try await changeSharedKey(service) { client, scope in
            try await client.deleteServiceKey(service, scope: scope)
            return nil
        }
    }

    /// One change at a time. A check that overlaps it may have read the
    /// server before the change, so its answer is dropped (`keyEpoch`).
    private func changeSharedKey(_ service: SharedKeyService,
                                 _ change: (SupabaseClient, ServiceKeyScope) async throws -> SharedKeyStore.Stored?) async throws {
        guard attached, signedIn, !leaving, !changingSharedKey, let scope = activeKeyScope else { return }
        outdateKeyWork()
        changingSharedKey = true
        let epoch = keyEpoch
        // Signed out, removed, or another team profile opened meanwhile: what
        // this was for is gone. Not `generation`: the same team profile set up
        // again must still take the change the server has made.
        var current: Bool {
            epoch == keyEpoch && scope == activeKeyScope && attached && signedIn && !leaving
        }
        defer { if epoch == keyEpoch { outdateKeyWork() } }
        let client = try await authenticatedClient()
        guard current else { return }
        let stored = try await change(client, scope)
        guard current else { return }
        try SharedKeyStore().write(stored, service: service, scope: scope)
        sharedKeys[service] = stored?.revision
        keysChanged([service])
    }

    func removeMember(_ member: TeamSyncMember) async {
        await action {
            guard let team = self.selectedTeamID, self.detailsTeamID == team else { return }
            try await self.authenticatedClient().removeMember(teamID: team, userID: member.user_id)
            self.members.removeAll { $0.id == member.id }
            try? await self.loadTeamDetails()
            self.message = "\(member.email) was removed from the team. " + Self.replaceKeysAdvice
        }
    }

    nonisolated static let replaceKeysAdvice = "If your team shares ElevenLabs or Sync Labs keys, create new ones and share those: a key they already had could have been copied."

    /// Tells everything that shows or remembers a key, and gives the
    /// one-time dub defaults their chance now that a key may be here.
    private func keysChanged(_ services: [SharedKeyService]) {
        // Outside any job's pin: what this starts reads the open profile's keys.
        ServiceKeys.$pin.withValue(nil) {
            postKeyChange(services)
            if services.contains(.elevenLabs), !BugReporting.isTestHost { store?.applyDubDefaults() }
        }
    }

    /// Outside any job's pin: what listeners start reads the open profile's keys.
    private func postKeyChange(_ services: [SharedKeyService]) {
        ServiceKeys.$pin.withValue(nil) { postKeyChangeNow(services) }
    }

    private func postKeyChangeNow(_ services: [SharedKeyService]) {
        if services.contains(.elevenLabs) { NotificationCenter.default.post(name: ElevenLabsVoices.settingsChanged, object: nil) }
        if services.contains(.syncLabs) { NotificationCenter.default.post(name: LipSyncService.keyChanged, object: nil) }
    }
}
