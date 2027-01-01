import AppKit
import Foundation

/// An invite made from Settings › Team › Members, as the row after it shows it.
struct TeamSentInviteResult: Equatable {
    var invite: TeamInvite
    var teamName: String
    /// The server emailed the link; otherwise the inviter sends it.
    var emailed: Bool
    /// "created", "renewed" or "already_member".
    var status: String
    var emailError: String?
}

/// Join a Team (docs/Team-Join-Plan.md): invite links, sign-in for an
/// invite, joining, and where the team's profile goes on this Mac.
extension TeamSyncState {
    /// How long Send Code waits before sending another code to the same address.
    nonisolated static let resendDelay: TimeInterval = 60

    // MARK: Opening

    /// Opens the Join a Team sheet, with an invite from a link or a paste.
    /// - Parameter inSettings: shown over the Settings window (its Team
    ///   tab) rather than the main window.
    func openJoin(_ invite: TeamInvite? = nil, inSettings: Bool = false) {
        if let invite { usePendingInvite(invite, preview: true) }
        else { dismissInvite() }
        message = nil
        // An open sheet moves to the main window when the main window asks
        // (a link brings that window forward, which would hide Settings);
        // each presenter ignores the other's dismissal, so the move keeps it open.
        joinSheetInSettings = joinSheetShown ? joinSheetInSettings && inSettings : inSettings
        joinSheetShown = true
        // Local counts for the merge and share choices; no network needed.
        Task { await refreshLocalContent() }
        openJoinTask?.cancel()
        openJoinTask = Task {
            // Another call (Settings' own restore, an invite) finishes first,
            // so this one is not skipped.
            for _ in 0..<300 where busy { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled, joinSheetShown else { return }
            await restore()
            // A sign-in check that failed (keychain, offline) redeems nothing.
            guard !Task.isCancelled, !teamsLoadFailed else { return }
            // Signed in already: the link's invite is redeemed now, and says
            // why when it can't be (another address, expired, used).
            if signedIn, pendingInvite != nil, joinSheetShown {
                await redeemPendingInvite()
            } else if !signedIn, let invite = pendingInvite, invitePreview == nil, joinSheetShown {
                // Signed out after all (the session had ended): look the invite up.
                usePendingInvite(invite, preview: true)
            }
            await refreshLocalContent()
        }
    }

    /// A clipbuilder:// link opened the app.
    func openJoinLink(_ url: URL) -> Bool {
        guard let invite = TeamOnboarding.invite(from: url) else { return false }
        openJoin(invite)
        return true
    }

    /// - Parameter preview: look the invite up before sign-in; a signed-in
    ///   account redeems it instead, which reports the same problems.
    func usePendingInvite(_ invite: TeamInvite, preview: Bool) {
        pendingInvite = invite
        invitePreview = nil
        // The invite works only for its address: the sign-in uses it.
        if let address = invite.email, !signedIn {
            if codeSentTo != address { codeSentTo = nil; codeSentAt = nil }
            email = address
        }
        if preview, !signedIn { Task { await previewPendingInvite() } }
    }

    /// Forget the invite from a link or paste: the sheet goes back to an
    /// editable email and the paste field.
    func dismissInvite() {
        openJoinTask?.cancel()
        openJoinTask = nil
        message = nil
        pendingInvite = nil
        invitePreview = nil
    }

    /// The sheet's "Have an invite link or code?" field.
    /// - Returns: whether the text held an invite, and a signed-in account joined with it.
    @discardableResult
    func pasteInvite(_ text: String) async -> Bool {
        guard let invite = TeamOnboarding.invite(from: text) else {
            message = SyncError.invalidInviteCode.localizedDescription
            return false
        }
        message = nil
        usePendingInvite(invite, preview: !signedIn)
        guard signedIn else { return true }
        await redeemPendingInvite()
        return pendingInvite == nil
    }

    func previewPendingInvite() async {
        guard let invite = pendingInvite, let client = try? anonymousClient() else { return }
        let preview = try? await client.previewInvite(code: invite.code)
        // A redemption's answer, when one came first, is the newer word.
        guard pendingInvite == invite, invitePreview == nil else { return }
        invitePreview = preview
    }

    /// A client without a session, for calls made before sign-in.
    private func anonymousClient() throws -> SupabaseClient {
        guard let store, let url = URL(string: store.settings.teamSyncURL), url.scheme == "https",
              !store.settings.teamSyncKey.isEmpty else { throw SyncError.signedOut }
        return SupabaseClient(baseURL: url, apiKey: store.settings.teamSyncKey)
    }

    // MARK: Sign-in

    /// The address the code goes to: the invite's when a link carries one.
    /// A refused invite (expired, used…) no longer holds the address.
    var joinEmail: String {
        TeamSignIn.email((invitePreview?.problem == nil ? pendingInvite?.email : nil) ?? email)
    }

    /// Seconds before Send Code may send again to the same address; 0 when it may.
    func resendWait(now: Date = Date()) -> Int {
        guard let sent = codeSentAt, codeSentTo == joinEmail else { return 0 }
        return max(0, Int((Self.resendDelay - now.timeIntervalSince(sent)).rounded(.up)))
    }

    func sendJoinCode() async {
        let address = joinEmail
        guard address.contains("@"), !address.hasPrefix("@") else {
            message = "Enter your email address."
            return
        }
        guard resendWait() == 0 else { return }
        await action {
            try await self.session().sendCode(email: address)
            self.email = address
            self.codeSentTo = address
            self.codeSentAt = Date()
        }
    }

    /// Verify, then join: the invite from the link is redeemed at once.
    func verifyJoinCode(_ code: String) async {
        guard let address = codeSentTo else { return }
        await action {
            try await self.session().verify(email: address, code: code)
            // A new account: nothing of the last one's teams carries over.
            self.forgetAccount()
            self.signedIn = true
            self.email = address
            self.codeSentTo = nil
            self.codeSentAt = nil
        }
        guard signedIn else { return }
        await afterSignIn()
        await showSignedInStatus()
    }

    /// Use a different email: signs out, keeping the invite from the link.
    func switchAccount() async {
        let invite = pendingInvite
        if signedIn { await signOut() }
        // Sign-out failed or was skipped: the invite and its warning stay.
        guard !signedIn else { return }
        codeSentTo = nil
        codeSentAt = nil
        // Another link or a Cancel while signing out wins over this invite.
        if let invite, joinSheetShown, pendingInvite == invite { usePendingInvite(invite, preview: true) }
    }

    func afterSignIn() async {
        // A sheet closed while signing in joins nothing.
        if pendingInvite != nil, joinSheetShown { await redeemPendingInvite() }
        // Unless the invite joined (which loads them): also after a refused
        // invite, as the account may be on other teams.
        if pendingInvite != nil || teams.isEmpty || myInvites.isEmpty {
            let problem = message
            await action {
                try await self.loadTeams()
                try await self.fetchMyInvites()
            }
            if message == nil { message = problem }
        }
        await refreshLocalContent()
    }

    func loadMyInvites() async {
        await action { try await self.fetchMyInvites() }
    }

    /// Invites waiting for the signed-in address; inside `action`, so the
    /// sheet shows progress rather than "no invites" while they load.
    func fetchMyInvites() async throws {
        guard signedIn else { return }
        let client = try await authenticatedClient()
        let invites = (try? await client.myPendingInvites()) ?? []
        guard signedIn else { return }
        myInvites = invites
    }

    // MARK: Joining

    func redeemPendingInvite() async {
        guard let invite = pendingInvite else { return }
        await redeem(code: invite.code)
    }

    func joinWaitingInvite(_ invite: TeamPendingInvite) async {
        await redeem(code: invite.code)
    }

    private func redeem(code: UUID) async {
        await action {
            let client = try await self.authenticatedClient()
            let result = try await client.redeemInviteV2(code: code)
            if let problem = result.problem {
                if self.pendingInvite?.code == code { self.invitePreview = result }
                throw SyncError.invite(problem)
            }
            if self.pendingInvite?.code == code {
                self.pendingInvite = nil
                self.invitePreview = nil
            }
            if let team = result.team_id { self.selectedTeamID = team }
            try await self.loadTeams()
            try await self.fetchMyInvites()
        }
    }

    func chooseTeam(_ id: UUID) async {
        selectedTeamID = id
        await selectTeam()
    }

    /// The open profile's library, for the merge choice and what it shares.
    func refreshLocalContent() async {
        guard let store, let db = store.database else { return }
        let profileName = store.activeProfile.profileName
        guard let rows = try? await db.syncRowCounts(), store.activeProfile.profileName == profileName else { return }
        counts = rows
        counts["profile_documents"] = 1
        localContent = TeamLocalContent(recipes: store.activeProfile.videoRecipes?.count ?? 0,
                                        videos: rows["videos"] ?? 0,
                                        // Home is made for every profile.
                                        projects: max(0, (rows["projects"] ?? 0) - 1),
                                        people: rows["people"] ?? 0)
    }

    /// The shared profile the sheet offers: the one picked, else the first.
    var chosenRemoteProfile: TeamSyncProfile? {
        remoteProfiles.first { $0.id == selectedProfileID } ?? remoteProfiles.first
    }

    var joinDestinations: [TeamJoinDestination] {
        // Nothing until the chosen team's profiles have loaded: an empty list
        // would read as "no shared profile" and offer sharing this one.
        guard let store, let team = selectedTeamID, detailsTeamID == team else { return [] }
        let remote = chosenRemoteProfile
        let teamName = teams.first { $0.id == team }?.name ?? "Team profile"
        func local(_ profile: BrandProfile) -> TeamOnboarding.LocalProfile {
            .init(name: profile.profileName, teamID: profile.teamID, profileID: profile.profileID)
        }
        return TeamOnboarding.destinations(teamID: team, remote: remote?.id, remoteName: remote?.name ?? teamName,
                                           active: local(store.activeProfile), profiles: store.profiles.map(local))
    }

    /// Join and Sync: the sheet closes and the first sync runs as a job with Stop.
    func finishJoin(_ destination: TeamJoinDestination) async {
        guard let store, let team = selectedTeamID, !attaching, !replacingProfile, joiningProfileName == nil else { return }
        let remote = chosenRemoteProfile?.id
        // Joining a shared profile needs that team's list loaded and one chosen.
        switch destination {
        case .newProfile, .mergeInto:
            guard detailsTeamID == team, remote != nil else { return }
        case .shareAsNew:
            guard detailsTeamID == team else { return }
        case .switchTo: break
        }
        message = nil
        switch destination {
        case .switchTo(let name):
            joinSheetShown = false
            if store.activeProfile.profileName != name { store.switchProfile(named: name) }
            // Refused while that profile is being replaced or deleted.
            guard store.activeProfile.profileName == name else { return }
            // Signing out paused it; Join and Sync is the word to go again.
            if paused { setPaused(false) }
            requestSync()
        case .newProfile(let name):
            guard ProfileStore.load(name: name) == nil else {
                message = "A profile file named \(name) is already in the ClipBuilder folder. Open it from the profile menu, or move that file away, then try again."
                return
            }
            joiningProfileName = name
            defer { joiningProfileName = nil }
            store.createProfile(named: name)
            // createProfile switches to it, or shows why it could not.
            guard store.activeProfile.profileName == name else { return }
            joinSheetShown = false
            await store.workspaceInitTask?.value
            guard store.activeProfile.profileName == name else { return }
            selectedTeamID = team
            selectedProfileID = remote
            attach()
        case .mergeInto:
            joinSheetShown = false
            selectedTeamID = team
            selectedProfileID = remote
            attach()
        case .shareAsNew:
            joinSheetShown = false
            selectedTeamID = team
            selectedProfileID = UUID()
            attach()
        }
    }

    // MARK: Inviting (any member)

    /// Send Invite: the server emails the link when its function is
    /// deployed; otherwise the invite is made and the inviter sends it.
    /// - Returns: whether the address got an invite or is already on the team.
    @discardableResult
    func sendInvite(email raw: String) async -> Bool {
        let address = TeamSignIn.email(raw)
        guard address.contains("@"), !address.hasPrefix("@"),
              !address.contains(where: { $0.isWhitespace || ",;<>".contains($0) }) else {
            message = "Enter one email address to invite."
            return false
        }
        guard let team = selectedTeamID, !busy else { return false }
        let teamName = teams.first { $0.id == team }?.name ?? "the team"
        lastInvite = nil
        var done = false
        await action {
            let client = try await self.authenticatedClient()
            var created: TeamInviteCreation
            var emailed = false
            var emailError: String?
            // nil: the email function is not deployed, so the inviter sends the link.
            if let sent = try await client.sendInviteEmail(teamID: team, email: address) {
                if sent.error == "invalid" {
                    // Used or revoked between making and emailing it.
                    try? await self.loadTeamDetails()
                    throw SyncError.invite("That invite was just used or cancelled. Send a new one if \(address) still needs it.")
                }
                created = sent
                emailed = sent.email_sent == true
                emailError = sent.error
            } else {
                created = try await client.createInviteV2(teamID: team, email: address)
            }
            guard team == self.selectedTeamID else { return }
            if created.status == "already_member" {
                self.lastInvite = nil
                done = true
                self.message = "\(address) is already on \(teamName)."
                return
            }
            guard let code = created.code else { throw SyncError.invalidRow("invite code") }
            self.lastInvite = TeamSentInviteResult(invite: TeamInvite(code: code, email: created.email ?? address),
                                                   teamName: teamName, emailed: emailed,
                                                   status: created.status, emailError: emailError)
            self.inviteCode = code.uuidString.lowercased()
            done = true
            if let invites = try? await client.teamPendingInvites(teamID: team),
               team == self.selectedTeamID, self.signedIn {
                self.sentInvites = invites
            }
        }
        return done
    }

    func revokeInvite(_ invite: TeamSentInvite) async {
        guard let team = selectedTeamID else { return }
        await action {
            let client = try await self.authenticatedClient()
            do {
                try await client.revokeInvite(id: invite.id)
            } catch {
                // Already used: they joined, so Members shows them now.
                if team == self.selectedTeamID { try? await self.loadTeamDetails() }
                throw error
            }
            if self.lastInvite?.invite.code == invite.code { self.lastInvite = nil }
            let invites = try await client.teamPendingInvites(teamID: team)
            guard team == self.selectedTeamID, self.signedIn else { return }
            self.sentInvites = invites
        }
    }

    /// Opens a new Mail message with the invite, for when the server did not email it.
    func composeInviteEmail(_ invite: TeamInvite, teamName: String) {
        let body = TeamOnboarding.message(teamName: teamName, invite: invite)
        if let service = NSSharingService(named: .composeEmail) {
            service.recipients = invite.email.map { [$0] } ?? []
            service.subject = "Join \(teamName) in Clip Builder"
            if service.canPerform(withItems: [body]) {
                service.perform(withItems: [body])
                return
            }
        }
        copyToPasteboard(body)
        message = "No mail app is set up, so the invite message was copied. Paste it into an email or chat."
    }

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
