import AppKit
import Foundation
import Network
import Observation

/// Team sync is manual: a cycle runs only from the Sync Now button, the
/// titlebar sync control, or attaching a profile. Nothing syncs at launch,
/// on a timer, when the network returns, after sign-in or when resuming
/// from pause. The network monitor stays only to label the offline state.
nonisolated enum TeamSyncSchedule {
    /// Full cycles (the only ones that apply teammates' rows) start only by
    /// hand or from an app action; sending and checking run by themselves
    /// (`TeamSyncCadence`, docs/Team-Sync-Cadence-Plan.md, December 20, 2026).
    static let fullCyclesManualOnly = true

    /// What the Team tab and titlebar show while no cycle is running.
    /// What the status bar says while this profile is not on a team.
    static let notOnTeam = "Not on a team"

    static func idleStatus(pendingChanges: Int, teamChanges: Int = 0) -> String {
        // Teammates' changes come first: they need a click, the waiting
        // local changes go out by themselves.
        if teamChanges > 0 { return teamChanges == 1 ? "1 new from team" : "\(teamChanges) new from team" }
        return switch pendingChanges {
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
    /// The team `remoteProfiles`, `members` and `sentInvites` were loaded
    /// for; Join and Sync waits until it is the selected team.
    var detailsTeamID: UUID?
    /// Leave Team is detaching this profile: shared-profile saves stand down.
    var leaving = false
    /// The last load of the account's teams failed (offline, server), so
    /// "not on a team" would be a guess: the Join sheet offers Retry.
    var teamsLoadFailed = false
    /// The Join sheet's sign-in check and invite redemption.
    @ObservationIgnored var openJoinTask: Task<Void, Never>?
    /// A new profile being made for a join: its starter recipes wait for
    /// the team's (docs/Team-Join-Plan.md).
    var joiningProfileName: String?
    var selectedProfileID: UUID?
    var members: [TeamSyncMember] = []
    var inviteCode: String?
    // Join a Team (docs/Team-Join-Plan.md), in TeamSyncState+Join.swift.
    /// Shows the Join a Team sheet from the main window.
    var joinSheetShown = false
    var joinSheetInSettings = false
    /// The invite the sheet is working on: from a link, a paste, or a pick.
    var pendingInvite: TeamInvite?
    var invitePreview: TeamInviteStatus?
    /// The address the last code went to; Verify uses it, so editing the
    /// field after sending cannot pair a new address with an old code.
    var codeSentTo: String?
    var codeSentAt: Date?
    /// Invites waiting for the signed-in address.
    var myInvites: [TeamPendingInvite] = []
    /// Open invites of the selected team, for Members.
    var sentInvites: [TeamSentInvite] = []
    /// The invite just made in Members, with whether the server emailed it.
    var lastInvite: TeamSentInviteResult?
    /// The open profile's content, for the Join sheet's merge choice.
    var localContent = TeamLocalContent()
    /// "Don't show again" on the Join Team prompts (title bar, recipes).
    var joinPromptsHidden = UserDefaults.standard.bool(forKey: TeamSyncState.joinPromptsHiddenKey) {
        didSet { UserDefaults.standard.set(joinPromptsHidden, forKey: TeamSyncState.joinPromptsHiddenKey) }
    }
    nonisolated static let joinPromptsHiddenKey = "teamSync.joinPromptsHidden"
    var counts: [String: Int] = [:]
    var status = TeamSyncSchedule.notOnTeam
    /// When the last cycle finished, and what it said: the status chip's
    /// tooltip. Quiet cycles write nothing to the App Log.
    var lastSyncedAt: Date?
    var lastSyncSummary: String?
    /// Rows teammates changed since the last pull, from the automatic check;
    /// the chip offers to pull them. Zero after every full cycle.
    var teamChangesWaiting = 0
    // Automatic sending and checking (TeamSyncState+Cadence.swift).
    @ObservationIgnored var cadenceTask: Task<Void, Never>?
    @ObservationIgnored var cadenceWork: Task<Void, Never>?
    @ObservationIgnored var cadencePending = -1
    @ObservationIgnored var cadenceLastChange = Date()
    @ObservationIgnored var cadenceLastCheck: Date?
    @ObservationIgnored var cadenceWasActive = false
    /// Sending stands down until the waiting count changes (nothing it can
    /// send) or a full cycle runs (a teammate changed those rows).
    @ObservationIgnored var cadenceSendHeldAt: Int?
    @ObservationIgnored var cadenceHeldForTeam = false
    /// The server needs a newer app: the cadence stands down so its idle
    /// status never covers "Sync needs update".
    @ObservationIgnored var cadenceNeedsUpdate = false
    @ObservationIgnored var cadenceLastError: String?
    // Shared service keys and members (TeamSyncState+Keys.swift).
    /// The account's role on the open profile's team, once the server said.
    var teamRole: String?
    /// The shared keys this Mac holds for the open profile, by revision.
    var sharedKeys: [SharedKeyService: UUID] = [:]
    /// The server said the signed-in account is not on this profile's team.
    var removedFromTeam = false
    @ObservationIgnored var keyRefresh: Task<Void, Error>?
    @ObservationIgnored var keysConfigured = false
    /// Moves when a key is shared, stopped or forgotten here, or another
    /// profile opens: whatever started before is out of date.
    @ObservationIgnored var keyEpoch = 0
    /// The owner's change under way.
    var changingSharedKey = false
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
    /// An import replaces the profile, or its library is being replaced or deleted.
    var replacingProfile: Bool { profileReplacements > 0 || (store?.closingLibrary).map { $0 == store?.activeProfile.profileName } == true }
    /// A sync, join, leave or import that a library must not be replaced under.
    var usesLibrary: Bool { syncing || attaching || automaticCycle != nil || leaving || profileReplacements > 0 }
    var titlebarMode: TeamSyncTitlebarMode {
        TeamSyncTitlebarMode.current(configured: !(store?.settings.teamSyncKey.isEmpty ?? true),
                                     attached: attached, signedIn: signedIn, joinPromptsHidden: joinPromptsHidden)
    }
    var assetMetadataRevision = 0
    @ObservationIgnored weak var store: AppStore?
    @ObservationIgnored private var auth: TeamSyncSession?
    @ObservationIgnored private var monitor: NWPathMonitor?
    /// Observed: `cycleInFlight` reads it, and `.task(id:)` keyed on that
    /// must see a cycle start and end (review14 #5).
    private(set) var automaticCycle: Task<Void, Never>?
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private var cycleToken = UUID()
    @ObservationIgnored private(set) var online = true
    @ObservationIgnored private var configuredURL: String?
    @ObservationIgnored private var configuredKey: String?
    let coordinator = TeamSyncCoordinator()

    func session() throws -> TeamSyncSession {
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
        stopCadence()
        attached = store.activeProfile.teamID != nil && store.activeProfile.profileID != nil
        // The stored-session marker decides whether the title bar offers Sync
        // or Connect; the keychain itself is read when the settings tab opens.
        signedIn = TeamSyncSession.hasStoredSession(url: store.settings.teamSyncURL)
        // Only a profile on a team can be paused.
        paused = attached && (store.activeProfile.teamSyncPaused ?? false)
        // An unattached profile offers the signed-in account's first team.
        selectedTeamID = store.activeProfile.teamID ?? (attached ? nil : teams.first?.id)
        selectedProfileID = store.activeProfile.profileID
        remoteProfiles = []
        detailsTeamID = nil
        localContent = TeamLocalContent()
        inviteCode = nil
        sentInvites = []
        lastInvite = nil
        counts = [:]
        members = []
        message = nil
        syncing = false
        if pulledProfileID != store.activeProfile.profileID { pulledProfileID = nil; lastCycleCompleted = false }
        // First: it clears what the last profile's team said.
        configureKeys()
        status = !attached ? TeamSyncSchedule.notOnTeam : !signedIn ? "Team: signed out"
            : paused ? pausedStatus : "Ready to sync"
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
        if !paused, signedIn { Task { await showIdle() } }
        startCadence()
    }

    /// The waiting-changes count, so the user knows whether Sync Now has work.
    /// The status once signed in, replacing "Team: signed out".
    func showSignedInStatus() async {
        guard attached, signedIn else { return }
        if paused { status = pausedStatus } else if !syncing { await showIdle() }
    }

    func showIdle() async {
        guard attached, !paused, !syncing, online, signedIn, let db = store?.database else { return }
        let captured = generation
        let pending = (try? await db.syncPendingCount()) ?? 0
        guard captured == generation, !paused, !syncing, online, signedIn else { return }
        // Nothing syncs until the app is updated: say so, not "Ready".
        if cadenceNeedsUpdate { status = "Sync needs update"; return }
        status = TeamSyncSchedule.idleStatus(pendingChanges: pending, teamChanges: teamChangesWaiting)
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
            // Until it answers: a keychain or network failure is not "no teams".
            self.teamsLoadFailed = true
            if let value = try await self.session().restore() {
                self.signedIn = true
                self.email = value.email ?? ""
                try await self.loadTeams()
                try await self.fetchMyInvites()
                await self.showSignedInStatus()
            } else {
                if self.signedIn { self.forgetAccount() }
                self.signedIn = false
                self.teamsLoadFailed = false
                if self.attached { self.status = "Team: signed out" }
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
            // Nothing of another account's teams or keys carries over.
            self.forgetAccount()
            self.email = email
            self.signedIn = true
            self.message = "Signed in."
            try await self.loadTeams()
            if self.teams.isEmpty {
                self.message = "Signed in as \(email), which is not on a team yet. Create a team, join with an invite code from a teammate, or sign out and use the email your team already uses."
            }
        }
    }

    func loadTeams() async throws {
        teamsLoadFailed = true
        let client = try await authenticatedClient()
        teams = try await client.teams()
        teamsLoadFailed = false
        // A selection left by another account, or a team this one left.
        if let selected = selectedTeamID, !teams.contains(where: { $0.id == selected }) { selectedTeamID = nil }
        if selectedTeamID == nil { selectedTeamID = teams.first?.id }
        if selectedTeamID == nil { clearTeamDetails() }
        // Signed in now: the team's keys may be readable again.
        startKeyRefresh()
        try await loadTeamDetails()
    }

    /// - Returns: false when another call was running, so nothing loaded.
    @discardableResult
    func selectTeam() async -> Bool {
        guard !busy else { return false }
        await action { try await self.loadTeamDetails() }
        return true
    }

    private func clearTeamDetails() {
        detailsTeamID = nil
        lastInvite = nil
        inviteCode = nil
        remoteProfiles = []
        members = []
        sentInvites = []
    }

    func loadTeamDetails() async throws {
        guard let team = selectedTeamID else { clearTeamDetails(); return }
        // Another team's profiles must never be offered for this one.
        if detailsTeamID != team { clearTeamDetails() }
        let client = try await authenticatedClient()
        let profiles = try await client.profiles(teamID: team)
        guard team == selectedTeamID else { return }
        remoteProfiles = profiles.compactMap { row in
            guard let id = row["profile_id"]?.string.flatMap(UUID.init(uuidString:)) else { return nil }
            let document = row["document_json"]?.string.flatMap { try? JSONDecoder().decode(SyncMapping.WireRow.self, from: Data($0.utf8)) }
            let brand = document?["brand_name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let teamName = teams.first { $0.id == team }?.name ?? ""
            return TeamSyncProfile(id: id, name: !brand.isEmpty ? brand : !teamName.isEmpty ? teamName : "Shared profile",
                                   recipeCount: TeamSyncState.recipeCount(document?["video_recipes"]))
        }
        // The open profile's own shared profile when it is on this team, else the first.
        if let own = store?.activeProfile.profileID, store?.activeProfile.teamID == team,
           remoteProfiles.contains(where: { $0.id == own }) || remoteProfiles.isEmpty {
            selectedProfileID = own
        } else if !remoteProfiles.contains(where: { $0.id == selectedProfileID }) {
            selectedProfileID = remoteProfiles.first?.id
        }
        detailsTeamID = team
        let loadedMembers = try await client.members(teamID: team)
        guard team == selectedTeamID else { return }
        members = loadedMembers
        let invites = (try? await client.teamPendingInvites(teamID: team)) ?? []
        guard team == selectedTeamID else { return }
        sentInvites = invites
    }

    func createTeam(name: String) async {
        await action {
            let client = try await self.authenticatedClient()
            self.selectedTeamID = try await client.createTeam(name: name)
            try await self.loadTeams()
        }
    }

    func joinTeam(code: String) async {
        await action {
            guard let code = UUID(uuidString: code.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw SyncError.invalidRow("invite code") }
            let client = try await self.authenticatedClient()
            self.selectedTeamID = try await client.redeemInvite(code: code)
            try await self.loadTeams()
        }
    }

    func createInvite(email: String) async {
        await action {
            guard let team = self.selectedTeamID else { return }
            let client = try await self.authenticatedClient()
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
        guard let store, !attached, !attaching, !replacingProfile, !leaving, let team = selectedTeamID, let db = store.database else { return }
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
            let client = try await self.authenticatedClient()
            try await client.admitSync(client: SyncEngine.understoodSchemaVersion,
                                       requiredServer: SyncEngine.requiredServerSchemaVersion)
            try Task.checkCancellation()
            guard store.profileGeneration == capturedGeneration else { throw CancellationError() }
            // Opening the profile clears a stale binding; that runs first.
            await store.workspaceInitTask?.value
            try Task.checkCancellation()
            guard store.profileGeneration == capturedGeneration else { throw CancellationError() }
            // Left on the other channel (stable or beta share the profile file,
            // not the library): this library still holds that old binding.
            // Any binding here is stale: this profile is not attached, so the
            // join starts clean (no queued deletes, a fresh adoption).
            if try await db.syncScope() != nil { try await db.leaveSync() }
            try Task.checkCancellation()
            guard store.profileGeneration == capturedGeneration else { throw CancellationError() }
            do {
                try await db.bindSync(to: scope)
                try Task.checkCancellation()
                guard store.profileGeneration == capturedGeneration else { throw CancellationError() }
            } catch {
                // Stopped mid-bind, or another profile opened meanwhile: this
                // library is not left bound to a join its profile never recorded.
                if store.profileGeneration != capturedGeneration || !self.attached { try? await db.leaveSync() }
                throw error
            }
            // Merge only attachment fields into the current profile, after awaits.
            store.activeProfile.profileID = profileID
            store.activeProfile.teamID = team
            store.activeProfile.teamSyncPaused = false
            store.saveActiveProfile()
            self.attached = true
            self.paused = false
            // The profile is on the team from here: its keys apply at once.
            let keyScope = ServiceKeyScope(teamID: team, profileID: profileID)
            self.adoptKeys(scope: keyScope)
            log("Uploading and merging brand knowledge…")
            do {
                try await ServiceKeys.$pin.withValue(.init(scope: keyScope)) { try await self.performCycle(log: log) }
                try Task.checkCancellation()
            } catch {
                if store.profileGeneration == capturedGeneration {
                    if error is CancellationError || Task.isCancelled { self.setPaused(true) }
                    let finalStatus = self.status
                    self.configure(store: store)
                    self.status = finalStatus
                }
                // Already told, by its own notice.
                if case SyncError.removedFromTeam = error { throw CancellationError() }
                throw error
            }
            guard store.profileGeneration == capturedGeneration else { throw CancellationError() }
            let finalStatus = self.status
            self.configure(store: store)
            self.status = finalStatus
            log("Team sync ready")
            let recipes = store.activeProfile.videoRecipes?.count ?? 0
            store.presentNotice("\(store.activeProfile.profileName) is on the team",
                                "The first sync finished. "
                                + (recipes == 0 ? "" : recipes == 1 ? "1 recipe is ready on this Mac. " : "\(recipes) recipes are ready on this Mac. ")
                                + "Sync Now in the title bar shares later changes.")
            return nil
        }
    }

    /// Leave Team on This Mac: this profile stops syncing. Its data stays on
    /// this Mac, and the team's copies on the server are untouched.
    func leaveTeam() async {
        guard let store, attached, !replacingProfile, !busy, let db = store.database else { return }
        let profileName = store.activeProfile.profileName
        let leavingTeam = store.activeProfile.teamID
        let leavingProfile = store.activeProfile.profileID
        let profileGeneration = store.profileGeneration
        let wasPaused = paused
        leaving = true
        syncRequested = false
        store.flushPendingProfileSave()
        defer {
            leaving = false
            // Still on the team (it failed or stopped): back as it was.
            if attached, store.profileGeneration == profileGeneration { paused = wasPaused }
        }
        await action {
            // Paused without saving the profile: a save queues a shared-profile
            // push for the binding this removes.
            self.paused = true
            self.automaticCycle?.cancel()
            self.cadenceWork?.cancel()
            await self.cadenceWork?.value
            await store.jobs.cancelAndWait(kind: .teamSync)
            await self.automaticCycle?.value
            await self.coordinator.cancelAndWait()
            await self.stopKeyRefresh()
            guard store.profileGeneration == profileGeneration else { throw CancellationError() }
            try await db.leaveSync()
            if let leavingTeam, let leavingProfile {
                self.forgetSharedKeys(scope: .init(teamID: leavingTeam, profileID: leavingProfile))
            }
            // The same profile, open again after a switch away and back, is still this one.
            let sameProfile = store.profileGeneration == profileGeneration
                || (store.activeProfile.profileName == profileName && store.activeProfile.teamID == leavingTeam
                    && store.activeProfile.profileID == leavingProfile)
            if sameProfile {
                store.activeProfile.teamID = nil
                store.activeProfile.profileID = nil
                store.activeProfile.teamSyncPaused = nil
                // The team's Drive folder is the team's: takes stop uploading there.
                store.activeProfile.teamDriveFolderID = nil
                store.activeProfile.teamDriveFolderName = nil
                store.saveActiveProfile()
                if let database = store.database {
                    await store.googleDrive.attach(profile: store.activeProfile, database: database)
                }
            } else {
                // Another profile opened meanwhile: the database left, so its JSON leaves too.
                if var saved = store.profiles.first(where: { $0.profileName == profileName })
                    ?? ProfileStore.load(name: profileName),
                   saved.teamID == leavingTeam, saved.profileID == leavingProfile {
                    saved.teamID = nil
                    saved.profileID = nil
                    saved.teamSyncPaused = nil
                    saved.teamDriveFolderID = nil
                    saved.teamDriveFolderName = nil
                    try ProfileStore.save(saved)
                    if let index = store.profiles.firstIndex(where: { $0.profileName == profileName }) {
                        store.profiles[index] = saved
                    }
                }
                return
            }
            self.configure(store: store)
            // Still signed in and on the team: Members stays filled.
            if self.signedIn { try? await self.loadTeamDetails() }
            self.message = "\(profileName) left the team on this Mac. Its videos, projects and recipes stay here."
        }
    }

    func setPaused(_ value: Bool) {
        guard value || (!replacingProfile && !leaving) else {
            paused = true
            return
        }
        paused = value
        store?.activeProfile.teamSyncPaused = value
        store?.saveActiveProfile()
        if value {
            automaticCycle?.cancel()
            cadenceWork?.cancel()
            Task {
                await store?.jobs.cancelAndWait(kind: .teamSync)
                await coordinator.cancelAndWait()
            }
            status = pausedStatus
        } else {
            // Resuming only re-enables Sync Now; it does not sync by itself.
            Task { await showIdle() }
            startKeyRefresh()
        }
    }

    /// The import must pair this with finishProfileReplacement, including on error or Stop.
    func suspendForProfileReplacement() async {
        profileReplacements += 1
        setPaused(true)
        await store?.jobs.cancelAndWait(kind: .teamSync)
        await automaticCycle?.value
        cadenceWork?.cancel()
        await cadenceWork?.value
        await coordinator.cancelAndWait()
    }

    /// Before the library's files are replaced: nothing syncs by itself any
    /// more. Opening the library again starts it anew.
    func endAutomaticSync() async {
        generation += 1
        let mine = generation
        syncRequested = false
        automaticCycle?.cancel()
        stopCadence()
        await cadenceWork?.value
        // Another profile opened meanwhile: what runs now is its own.
        guard generation == mine else { return }
        await automaticCycle?.value
        guard generation == mine else { return }
        await store?.jobs.cancelAndWait(kind: .teamSync)
        guard generation == mine else { return }
        await coordinator.cancelAndWait()
    }

    func finishProfileReplacement() {
        profileReplacements -= 1
    }

    /// Sync Now that waits its turn: a cycle already running finishes first,
    /// then one more runs so results saved meanwhile are pushed too.
    func requestSync() {
        guard attached, signedIn, !paused, !replacingProfile, !leaving else { return }
        if attaching || automaticCycle != nil { syncRequested = true; return }
        syncNow()
    }
    private var syncRequested = false

    func syncNow() {
        guard attached, signedIn, !paused, !attaching, !replacingProfile, !leaving, automaticCycle == nil else { return }
        let token = UUID()
        let captured = generation
        cycleToken = token
        automaticCycle = Task { [weak self] in
            guard let self else { return }
            defer { if self.cycleToken == token { self.automaticCycle = nil } }
            guard self.generation == captured, let store = self.store, let db = store.database else { return }
            let backlog = (try? await db.initialSyncPending()) ?? false
            guard self.generation == captured, !self.paused, !self.attaching, !self.replacingProfile else { return }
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
                catch SyncError.removedFromTeam {
                    // Already told, by its own notice.
                    throw CancellationError()
                } catch {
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
        // An automatic send or check under way finishes first; the cycle
        // would otherwise be refused by the coordinator.
        await cadenceWork?.value
        defer {
            if captured == generation {
                syncing = false
                // Queue the latest UI edits after adoption, including edits made
                // while the asset/report work was awaiting another actor.
                store.saveActiveProfile()
            }
        }
        do {
            // The team's shared keys first: this also says whether the account
            // is still on the team. Any other failure is the cycle's to report.
            do { try await refreshSharedKeys() } catch SyncError.removedFromTeam { throw SyncError.removedFromTeam } catch {}
            try Task.checkCancellation()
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
            if captured == generation {
                pulledProfileID = profile; lastCycleCompleted = true
                // Everything teammates changed is here now; sending may resume.
                teamChangesWaiting = 0; cadenceHeldForTeam = false; cadenceSendHeldAt = nil; cadenceNeedsUpdate = false
            }
            let count = try await db.syncPendingCount()
            guard captured == generation else { throw CancellationError() }
            status = count == 0 ? "Synced" : "\(count) changes waiting"
            let changed = await engine.changedTables
            let sent = await engine.sentChanges
            guard captured == generation else { throw CancellationError() }
            let summary = TeamSyncSummary.line(sent: sent, changedTables: changed, pending: count)
            lastSyncedAt = .now
            lastSyncSummary = summary ?? TeamSyncSummary.upToDate
            // The job row's last words; the App Log gets a line only when
            // something moved (or with Verbose on), never "Syncing …".
            log("\(TeamSyncSummary.statusPrefix) \(summary ?? TeamSyncSummary.upToDate)")
            if let summary { store.logEvent("job", "Team sync: \(summary)") }
            else if UserDefaults.standard.bool(forKey: "log.verbose") {
                store.logEvent("job", "Team sync: \(TeamSyncSummary.upToDate)")
            }
            await reportReplacedProfileChange(database: db, generation: captured, profileName: snapshot.profileName)
            guard captured == generation else { throw CancellationError() }
            signedIn = true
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
            if case SyncError.needsUpdate = error {
                // The chip then opens Settings › Team, not another failing sync.
                cadenceNeedsUpdate = true; teamChangesWaiting = 0; status = "Sync needs update"
            }
            else if case SyncError.signedOut = error { forgetAccount(); status = "Team: signed out" }
            else if removedFromTeam { status = pausedStatus }
            else if error is CancellationError || Task.isCancelled { status = paused ? pausedStatus : "Sync stopped" }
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
            // An unattached profile has nothing to pause; a join in flight still stops.
            if self.attached { self.setPaused(true) }
            // A running sync or join finishes stopping before the sign-out,
            // so its own teardown can't overwrite the signed-out state.
            self.syncRequested = false
            self.automaticCycle?.cancel()
            await self.store?.jobs.cancelAndWait(kind: .teamSync)
            await self.automaticCycle?.value
            await self.coordinator.cancelAndWait()
            // An automatic send or check finishes before the account goes.
            self.cadenceWork?.cancel()
            await self.cadenceWork?.value
            await self.stopKeyRefresh()
            try await self.session().signOut()
            self.forgetAccount()
            self.codeSentTo = nil
            if self.attached {
                self.setPaused(true)
                self.status = "Team: signed out"
            } else {
                self.status = TeamSyncSchedule.notOnTeam
            }
        }
    }

    /// The signed-in client. A session that ended (or another account's on
    /// the other channel) resets this account here, even for callers that
    /// ignore the error, so nothing runs under an identity the UI doesn't show.
    func authenticatedClient() async throws -> SupabaseClient {
        do { return try await session().client() }
        catch SyncError.signedOut {
            forgetAccount()
            if attached { status = "Team: signed out" }
            throw SyncError.signedOut
        }
    }

    /// Signed out, by choice or because the session ended: nothing of the
    /// last account's teams, invites or selection is left for the next one.
    func forgetAccount() {
        signedIn = false
        forgetAllSharedKeys()
        teamsLoadFailed = false
        teams = []
        members = []
        remoteProfiles = []
        detailsTeamID = nil
        inviteCode = nil
        sentInvites = []
        myInvites = []
        lastInvite = nil
        // An attached profile keeps its own team.
        selectedTeamID = store?.activeProfile.teamID
        selectedProfileID = store?.activeProfile.profileID
    }

    func action(_ body: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do { try await body() }
        catch {
            // Cancel, a closed sheet or a profile switch: nothing went wrong.
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            if case SyncError.signedOut = error {
                forgetAccount()
                if attached { status = "Team: signed out" }
            }
            message = error.logged()
        }
    }

    /// Recipes in a shared profile document's `video_recipes` (an array, or
    /// the array as JSON text).
    nonisolated static func recipeCount(_ value: SyncJSON?) -> Int {
        switch value {
        case .array(let items)?: return items.count
        case .string(let text)?:
            guard let data = text.data(using: .utf8),
                  let items = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return 0 }
            return items.count
        default: return 0
        }
    }
}
