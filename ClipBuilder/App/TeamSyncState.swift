import AppKit
import Foundation
import Network
import Observation

/// Team sync is manual: a cycle runs only from the Sync Now button, the
/// titlebar sync control, or attaching a profile. Nothing syncs at launch,
/// on a timer, when the network returns, after sign-in or when resuming
/// from pause. The network monitor stays only to label the offline state.
nonisolated enum TeamSyncSchedule {
    static let manualOnly = true

    /// What the Team tab and titlebar show while no cycle is running.
    static func idleStatus(pendingChanges: Int) -> String {
        switch pendingChanges {
        case 0: "Ready to sync"
        case 1: "1 change waiting"
        default: "\(pendingChanges) changes waiting"
        }
    }
}

@Observable
final class TeamSyncState {
    var email = ""
    var signedIn = false
    var busy = false
    var message: String?
    var teams: [TeamSyncTeam] = []
    var selectedTeamID: UUID?
    var remoteProfiles: [TeamSyncProfile] = []
    var selectedProfileID: UUID?
    var members: [TeamSyncMember] = []
    var inviteCode: String?
    var counts: [String: Int] = [:]
    var status = "Team sync"
    var paused = false
    var attached = false
    var syncing = false
    /// The profile (by id) whose team document this Mac pulled in a
    /// completed sync this session: one-time passes over shared data wait
    /// for it (`AppStore.ensureRecipeDubs`), so they start from the team's
    /// current copy, never this Mac's stale one.
    private(set) var pulledProfileID: UUID?
    /// The last cycle this session ran to the end. A failed or stopped one
    /// may have left the library half pulled, so passes that delete local
    /// rows wait for the next cycle that completes (review14 #3).
    private(set) var lastCycleCompleted = false
    var attaching = false
    /// A sync is running, starting, attaching or held for a profile
    /// replacement: one-time passes over the library wait
    /// (`AppStore.removeSameLanguageTranslations`).
    var cycleInFlight: Bool { syncing || attaching || automaticCycle != nil || replacingProfile }
    private var profileReplacements = 0
    var replacingProfile: Bool { profileReplacements > 0 }
    var titlebarMode: TeamSyncTitlebarMode {
        TeamSyncTitlebarMode.current(configured: !(store?.settings.teamSyncKey.isEmpty ?? true),
                                     attached: attached, signedIn: signedIn)
    }
    var assetMetadataRevision = 0
    @ObservationIgnored weak var store: AppStore?
    @ObservationIgnored private var auth: TeamSyncSession?
    @ObservationIgnored private var monitor: NWPathMonitor?
    /// Observed: `cycleInFlight` reads it, and `.task(id:)` keyed on that
    /// must see a cycle start and end (review14 #5).
    private var automaticCycle: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var cycleToken = UUID()
    @ObservationIgnored private var online = true
    @ObservationIgnored private var configuredURL: String?
    @ObservationIgnored private var configuredKey: String?
    let coordinator = TeamSyncCoordinator()

    private func session() throws -> TeamSyncSession {
        guard let store, let url = URL(string: store.settings.teamSyncURL), url.scheme == "https",
              !store.settings.teamSyncKey.isEmpty else {
            throw SyncError.invalidRow("Supabase publishable key is missing in Team settings")
        }
        if auth == nil || configuredURL != store.settings.teamSyncURL || configuredKey != store.settings.teamSyncKey {
            auth = TeamSyncSession(url: url, publishableKey: store.settings.teamSyncKey)
            configuredURL = store.settings.teamSyncURL
            configuredKey = store.settings.teamSyncKey
        }
        return auth!
    }

    func configure(store: AppStore) {
        self.store = store
        generation += 1
        let configuredGeneration = generation
        automaticCycle?.cancel()
        automaticCycle = nil
        cycleToken = UUID()
        monitor?.cancel()
        monitor = nil
        attached = store.activeProfile.teamID != nil && store.activeProfile.profileID != nil
        // The stored-session marker decides whether the title bar offers Sync
        // or Connect; the keychain itself is read when the settings tab opens.
        signedIn = TeamSyncSession.hasStoredSession(url: store.settings.teamSyncURL)
        paused = store.activeProfile.teamSyncPaused ?? false
        selectedTeamID = store.activeProfile.teamID
        selectedProfileID = store.activeProfile.profileID
        remoteProfiles = []
        inviteCode = nil
        counts = [:]
        members = []
        message = nil
        syncing = false
        if pulledProfileID != store.activeProfile.profileID { pulledProfileID = nil; lastCycleCompleted = false }
        status = paused ? "Sync paused" : attached ? "Ready to sync" : "Team sync"
        guard attached else { return }
        // Manual only: the monitor labels the offline state and never starts a cycle.
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.generation == configuredGeneration else { return }
                let returned = !self.online && available
                self.online = available
                if !available { await self.showOffline() }
                else if returned, !self.syncing { await self.showIdle() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "ClipBuilder.TeamSync.Network"))
        self.monitor = monitor
        if !paused { Task { await showIdle() } }
    }

    /// The waiting-changes count, so the user knows whether Sync Now has work.
    private func showIdle() async {
        guard attached, !paused, !syncing, online, let db = store?.database else { return }
        let captured = generation
        let pending = (try? await db.syncPendingCount()) ?? 0
        guard captured == generation, !paused, !syncing, online else { return }
        status = TeamSyncSchedule.idleStatus(pendingChanges: pending)
    }

    private func showOffline() async {
        guard attached, !paused, let db = store?.database else { return }
        let captured = generation
        let pending = (try? await db.syncPendingCount()) ?? 0
        guard captured == generation, !paused, !online else { return }
        status = "Offline · \(pending) changes waiting"
    }

    func restore() async {
        await action {
            if let value = try await self.session().restore() {
                self.signedIn = true
                self.email = value.email ?? ""
                try await self.loadTeams()
            }
        }
    }

    func sendCode() async {
        await action {
            let email = TeamSignIn.email(self.email)
            try await self.session().sendCode(email: email)
            self.email = email
            self.message = "Code sent to \(email). Only the newest code works."
        }
    }

    func verify(code: String) async {
        await action {
            let email = TeamSignIn.email(self.email)
            try await self.session().verify(email: email, code: code)
            self.email = email
            self.signedIn = true
            self.message = "Signed in."
            try await self.loadTeams()
            if self.teams.isEmpty {
                self.message = "Signed in as \(email), which is not on a team yet. Create a team, join with an invite code from your team's owner, or sign out and use the email your team already uses."
            }
        }
    }

    private func loadTeams() async throws {
        let client = try await session().client()
        teams = try await client.teams()
        if selectedTeamID == nil { selectedTeamID = teams.first?.id }
        try await loadTeamDetails()
    }

    func selectTeam() async {
        await action { try await self.loadTeamDetails() }
    }

    private func loadTeamDetails() async throws {
        guard let team = selectedTeamID else { return }
        let client = try await session().client()
        let profiles = try await client.profiles(teamID: team)
        guard team == selectedTeamID else { return }
        remoteProfiles = profiles.compactMap { row in
            guard let id = row["profile_id"]?.string.flatMap(UUID.init(uuidString:)) else { return nil }
            let document = row["document_json"]?.string.flatMap { try? JSONDecoder().decode(SyncMapping.WireRow.self, from: Data($0.utf8)) }
            return TeamSyncProfile(id: id, name: document?["brand_name"]?.string ?? "Shared profile")
        }
        selectedProfileID = store?.activeProfile.profileID ?? remoteProfiles.first?.id
        let loadedMembers = try await client.members(teamID: team)
        guard team == selectedTeamID else { return }
        members = loadedMembers
    }

    func createTeam(name: String) async {
        await action {
            let client = try await self.session().client()
            self.selectedTeamID = try await client.createTeam(name: name)
            try await self.loadTeams()
        }
    }

    func joinTeam(code: String) async {
        await action {
            guard let code = UUID(uuidString: code.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw SyncError.invalidRow("invite code") }
            let client = try await self.session().client()
            self.selectedTeamID = try await client.redeemInvite(code: code)
            try await self.loadTeams()
        }
    }

    func createInvite(email: String) async {
        await action {
            guard let team = self.selectedTeamID else { return }
            let client = try await self.session().client()
            self.inviteCode = try await client.createInvite(teamID: team, email: email).uuidString
        }
    }

    func prepareAttachment() async -> Bool {
        guard let db = store?.database else { return false }
        do {
            counts = try await db.syncRowCounts()
            counts["profile_documents"] = 1
            return true
        } catch { message = error.logged(); return false }
    }

    /// Called only after the row-count/privacy confirmation has dismissed.
    func attach() {
        guard let store, !attached, !attaching, !replacingProfile, let team = selectedTeamID, let db = store.database else { return }
        let profileID = selectedProfileID ?? store.activeProfile.profileID ?? UUID()
        let scope = SyncScope(teamID: team, profileID: profileID)
        let capturedGeneration = store.profileGeneration
        attaching = true
        store.jobs.start(.teamSync, title: "Attach profile to team", project: nil, profileGeneration: capturedGeneration,
                         subjectID: store.activeProfile.profileName, cleanup: { [weak self] in
                             self?.attaching = false
                             if self?.syncRequested == true { self?.syncRequested = false; self?.syncNow() }
                         }) { [weak self] log in
            guard let self else { throw CancellationError() }
            log("Preparing brand knowledge…")
            let client = try await self.session().client()
            try await client.admitSync(client: SyncEngine.understoodSchemaVersion,
                                       requiredServer: SyncEngine.requiredServerSchemaVersion)
            try Task.checkCancellation()
            guard store.profileGeneration == capturedGeneration else { throw CancellationError() }
            try await db.bindSync(to: scope)
            guard store.profileGeneration == capturedGeneration else { throw CancellationError() }
            // Merge only attachment fields into the current profile, after awaits.
            store.activeProfile.profileID = profileID
            store.activeProfile.teamID = team
            store.activeProfile.teamSyncPaused = false
            store.saveActiveProfile()
            self.attached = true
            self.paused = false
            log("Uploading and merging brand knowledge…")
            do {
                try await self.performCycle(log: log)
                try Task.checkCancellation()
            } catch {
                if store.profileGeneration == capturedGeneration {
                    if error is CancellationError || Task.isCancelled { self.setPaused(true) }
                    let finalStatus = self.status
                    self.configure(store: store)
                    self.status = finalStatus
                }
                throw error
            }
            guard store.profileGeneration == capturedGeneration else { throw CancellationError() }
            let finalStatus = self.status
            self.configure(store: store)
            self.status = finalStatus
            log("Team sync ready")
            return nil
        }
    }

    func setPaused(_ value: Bool) {
        guard value || !replacingProfile else {
            paused = true
            return
        }
        paused = value
        store?.activeProfile.teamSyncPaused = value
        store?.saveActiveProfile()
        if value {
            automaticCycle?.cancel()
            Task {
                await store?.jobs.cancelAndWait(kind: .teamSync)
                await coordinator.cancelAndWait()
            }
            status = "Sync paused"
        } else {
            // Resuming only re-enables Sync Now; it does not sync by itself.
            Task { await showIdle() }
        }
    }

    /// The import must pair this with finishProfileReplacement, including on error or Stop.
    func suspendForProfileReplacement() async {
        profileReplacements += 1
        setPaused(true)
        await store?.jobs.cancelAndWait(kind: .teamSync)
        await automaticCycle?.value
        await coordinator.cancelAndWait()
    }

    func finishProfileReplacement() {
        profileReplacements -= 1
    }

    /// Sync Now that waits its turn: a cycle already running finishes first,
    /// then one more runs so results saved meanwhile are pushed too.
    func requestSync() {
        guard attached, !paused, !replacingProfile else { return }
        if attaching || automaticCycle != nil { syncRequested = true; return }
        syncNow()
    }
    private var syncRequested = false

    func syncNow() {
        guard attached, !paused, !attaching, !replacingProfile, automaticCycle == nil else { return }
        let token = UUID()
        let captured = generation
        cycleToken = token
        automaticCycle = Task { [weak self] in
            guard let self else { return }
            defer { if self.cycleToken == token { self.automaticCycle = nil } }
            guard self.generation == captured, let store = self.store, let db = store.database else { return }
            let backlog = (try? await db.initialSyncPending()) ?? false
            guard self.generation == captured, !self.paused, !self.attaching else { return }
            self.attaching = true
            store.jobs.start(.teamSync, title: backlog ? "Upload and merge team footage" : "Team sync",
                             project: nil, profileGeneration: store.profileGeneration,
                             subjectID: store.activeProfile.profileName,
                             cleanup: { [weak self] in
                                 self?.attaching = false
                                 if self?.syncRequested == true { self?.syncRequested = false; self?.syncNow() }
                             }) { [weak self] log in
                guard let self, self.generation == captured else { throw CancellationError() }
                do { try await self.performCycle(log: log) }
                catch {
                    if self.generation == captured {
                        // The job reports this failure to the Errors log; logging
                        // it here too wrote every sync failure twice.
                        self.message = error.localizedDescription
                        if error is CancellationError || Task.isCancelled { self.setPaused(true) }
                    }
                    throw error
                }
                return nil
            }
        }
    }

    private func performCycle(log: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        guard let store, let db = store.database, let team = store.activeProfile.teamID,
              let profile = store.activeProfile.profileID, !paused, !replacingProfile else { throw CancellationError() }
        let captured = generation
        let snapshot = store.activeProfile
        let auth = try session()
        let scope = SyncScope(teamID: team, profileID: profile)
        syncing = true
        lastCycleCompleted = false
        status = "Syncing…"
        // Undo and Redo wait from here until the pulled rows are on screen
        // (AppStore.stepMiniUndo); one already under way finishes first.
        await store.miniUndoStepTask?.value
        defer {
            if captured == generation {
                syncing = false
                // Queue the latest UI edits after adoption, including edits made
                // while the asset/report work was awaiting another actor.
                store.saveActiveProfile()
            }
        }
        do {
            let client = try await auth.client()
            let engine = SyncEngine(database: db, client: client, scope: scope)
            let admitted = try await coordinator.run {
                try await db.saveSyncProfile(snapshot)
                try await engine.sync(log: log)
                try Task.checkCancellation()
                try await self.adoptSyncedProfile(database: db, generation: captured)
                try await engine.resolveAssets()
            }
            guard admitted else { throw SyncError.alreadySyncing }
            try Task.checkCancellation()
            if captured == generation { pulledProfileID = profile; lastCycleCompleted = true }
            let count = try await db.syncPendingCount()
            guard captured == generation else { throw CancellationError() }
            status = count == 0 ? "Synced" : "\(count) changes waiting"
            await reportReplacedProfileChange(database: db, generation: captured, profileName: snapshot.profileName)
            guard captured == generation else { throw CancellationError() }
            signedIn = true
            let changed = await engine.changedTables
            guard captured == generation else { throw CancellationError() }
            // A teammate's picks or trims arrived: stepping back would undo them.
            if !Set(changed).isDisjoint(with: ["transcript_picks", "qa_picks", "scenes"]) { store.forgetAllMiniUndo() }
            if changed.contains("wizard_lessons") {
                await store.refreshLessons(from: db, generation: store.profileGeneration)
            }
            if changed.contains("people") {
                let people = try await db.fetchPeople()
                guard captured == generation else { throw CancellationError() }
                store.people = people
            }
            if changed.contains("library_asset_metadata") { assetMetadataRevision += 1 }
            // A teammate's drawings: lists and reel plans read them again.
            if changed.contains("telestrations") { store.telestrationRevision += 1 }
            if changed.contains("fighter_bindings") { store.fighterBindingRevision += 1 }
            if !Set(changed).isDisjoint(with: ["transcript_reviews", "transcripts"]) { store.transcriptReviewsVersion &+= 1 }
            if changed.contains("voice_takes") { await store.voiceOver.refreshAfterSync(database: db) }
            if changed.contains("voice_profiles") {
                store.noteVoiceFingerprintsChanged()
                await store.refreshVoiceFingerprints()
            }
            if changed.contains(where: { name in SyncTable.footage.contains { $0.name == name } }) {
                await store.refreshAllNow()
                // Marks the arrivals as seen. Scenes shows a new batch by
                // itself (it follows the active ones), so its scope is left
                // as the user set it.
                _ = try await db.consumeSyncedRunDefaults()
                guard captured == generation else { throw CancellationError() }
            }
            if changed.contains(where: { name in SyncTable.history.contains { $0.name == name } }) {
                await store.refreshProjectCatalog()?.value
                for scope in Array(store.highlightHistories.keys) {
                    await store.loadHighlightHistory(scope)
                }
                let picks: Set<String> = ["transcript_picks", "fight_picks", "qa_picks"]
                if !picks.isDisjoint(with: changed) {
                    await store.refreshMiniPicksAfterSync(changedTables: Set(changed))
                }
            }
            guard captured == generation else { throw CancellationError() }
            await store.refreshLanguageReadiness()
            if changed.contains(where: { $0.hasPrefix("ig_") || $0 == "reel_traits" || $0 == "reel_outcomes" }) {
                await store.refreshSyncedInstagram(database: db)
            }
        } catch {
            guard captured == generation else { throw error }
            // Rows may have been applied before it stopped, and nothing
            // above got to reload them: no Undo history can be trusted.
            store.forgetAllMiniUndo()
            if case SyncError.needsUpdate = error { status = "Sync needs update" }
            else if error is CancellationError || Task.isCancelled { status = paused ? "Sync paused" : "Sync stopped" }
            else if error is URLError { online = false; await showOffline() }
            else { status = "Sync needs attention" }
            // A profile change replaced before the failure is told now; the
            // flag stays on disk until it is.
            await reportReplacedProfileChange(database: db, generation: captured, profileName: snapshot.profileName)
            guard captured == generation else { throw error }
            // Voices pulled before it stopped are not reported again by the next sync.
            store.noteVoiceFingerprintsChanged()
            await store.refreshVoiceFingerprints()
            // Likewise scenes (a teammate's Q&A trim) and picks: an Express
            // section left showing the old state would let an edit, and
            // then its Undo, write that old state back.
            _ = try? await store.sceneEditSaveTask?.value
            await store.refreshAllNow()
            store.refreshMiniQASections()
            await store.refreshMiniPicksAfterSync(changedTables: ["transcript_picks", "fight_picks", "qa_picks"])
            throw error
        }
    }

    private func adoptSyncedProfile(database: Database, generation captured: Int) async throws {
        guard let adoption = try await database.syncProfileAdoption() else { return }
        try Task.checkCancellation()
        guard captured == generation, let store else { throw CancellationError() }
        let adopted = try TeamProfileDocument.adopting(adoption.document, into: store.activeProfile,
                                                       baseline: adoption.baseline, joining: adoption.joining)
        let merged = adopted.profile
        // No suspension between merging the current UI, saving, and adopting it.
        // A failed save leaves the durable upload gate closed.
        try ProfileStore.save(merged)
        store.activeProfile = merged
        if let index = store.profiles.firstIndex(where: { $0.profileName == merged.profileName }) {
            store.profiles[index] = merged
        }
        // The notice is written with the adoption, so a later Stop or
        // failure in this cycle cannot lose it.
        try await database.completeSyncProfileAdoption(merged, replacedLocalEdits: adopted.replacedLocalEdits)
    }

    /// Tells the user that a teammate's newer profile replaced this Mac's
    /// unsent change (docs/Dub-All-Recipes-Plan.md, Profile sync rule), so
    /// they can redo it: in the status line and a notice. The durable flag
    /// (set by the pull or the adoption) is cleared only once the notice
    /// is shown for the profile it belongs to.
    private func reportReplacedProfileChange(database: Database, generation captured: Int, profileName: String) async {
        guard (try? await database.profileReplacedNoticePending()) == true else { return }
        guard captured == generation, let store, store.activeProfile.profileName == profileName else { return }
        status += " · profile change replaced"
        store.presentNotice("Profile change replaced",
                            "A teammate changed the shared profile \(profileName) after this Mac last synced, "
                            + "so this Mac's unsent profile change was replaced by their newer one. Redo it if it is still needed.")
        try? await database.clearProfileReplacedNotice()
    }

    func signOut() async {
        await action {
            self.setPaused(true)
            for job in self.store?.jobs.running ?? [] where job.kind == .teamSync {
                self.store?.jobs.cancel(job.id)
            }
            await self.coordinator.cancelAndWait()
            try await self.session().signOut()
            self.signedIn = false
            self.teams = []
            self.members = []
            self.setPaused(true)
            self.status = "Team signed out"
        }
    }

    private func action(_ body: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do { try await body() }
        catch { message = error.logged() }
    }
}
