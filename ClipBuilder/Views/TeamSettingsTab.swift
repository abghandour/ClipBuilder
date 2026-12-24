import SwiftUI

struct TeamSettingsTab: View {
    @Environment(AppStore.self) private var store
    // Default on (TeamSyncCadence.enabled reads an unset key as true).
    @AppStorage(TeamSyncCadence.autoSendKey) private var autoSend = true
    @AppStorage(TeamSyncCadence.checkTeamKey) private var checkTeam = true
    @State private var inviteEmail = ""
    @State private var choosingTeamFolder = false
    @State private var confirmingLeave = false
    @State private var removing: TeamSyncMember?
    /// The team whose Members this tab last loaded by itself: a failed load
    /// waits for Refresh Members instead of repeating.
    @State private var autoLoadedTeamID: UUID?

    var body: some View {
        @Bindable var team = store.teamSync
        Form {
            Section("Account") {
                if team.signedIn {
                    LabeledContent("Signed in", value: team.email.isEmpty ? "Team member" : team.email)
                    HStack(spacing: 8) {
                        Button("Sign Out") { Task { await team.signOut() } }
                            .disabled(team.busy)
                        if team.attached {
                            // Invites to another team, or a second brand of this one.
                            Button("Join or Create a Team…") { team.openJoin(inSettings: true) }
                                .disabled(team.busy || team.attaching || team.leaving || team.replacingProfile)
                        }
                    }
                    .lineLimit(1).fixedSize()
                } else {
                    Text(team.attached
                         ? "Sign in again to keep \(store.activeProfile.profileName) syncing with the team."
                         : "Join your team to get its recipes, people and footage analysis on this Mac. You need an invite sent to your email, or the address your team already uses.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(team.attached ? "Sign In…" : "Join a Team…") { team.openJoin(inSettings: true) }
                        .buttonStyle(.borderedProminent)
                }
                if team.busy { ProgressView().controlSize(.small).accessibilityLabel("Updating team account") }
                if let message = team.message, !team.joinSheetShown {
                    Text(message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Section("This profile") {
                if team.attached {
                    LabeledContent("Profile", value: store.activeProfile.profileName)
                    if let teamName = team.teams.first(where: { $0.id == store.activeProfile.teamID })?.name {
                        LabeledContent("Team", value: teamName)
                    }
                    Text(team.status).foregroundStyle(.secondary)
                    if team.removedFromTeam {
                        Label(TeamSyncState.removedMessage, systemImage: "person.crop.circle.badge.xmark")
                            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    AutoDriveUploadToggle()
                    LabeledContent("Team upload folder") {
                        HStack(spacing: 8) {
                            Text(store.activeProfile.teamDriveFolder?.name ?? "Not set")
                                .foregroundStyle(store.activeProfile.teamDriveFolder == nil ? .secondary : .primary)
                                .lineLimit(1)
                            Button("Choose…") { choosingTeamFolder = true }
                                .fixedSize()
                            if store.activeProfile.teamDriveFolder != nil {
                                Button("Clear") {
                                    store.activeProfile.teamDriveFolderID = ""
                                    store.activeProfile.teamDriveFolderName = ""
                                    store.saveActiveProfile()
                                }
                                .fixedSize()
                            }
                        }
                    }
                    Text("A Drive folder shared with every member. New sources upload there and teammates can download them. Each member signs in to Google with their own account and needs edit access to the folder.")
                        .font(.caption).foregroundStyle(.secondary)
                    // Only a click pauses: leaving the team sets `paused` itself without saving.
                    Toggle("Pause sync", isOn: Binding(get: { team.paused }, set: { team.setPaused($0) }))
                        .disabled(team.replacingProfile || team.leaving)
                    Button("Sync Now") { team.syncNow() }
                        .disabled(!team.signedIn || team.paused || team.syncing || team.replacingProfile || team.leaving)
                    Toggle("Send my changes automatically", isOn: $autoSend)
                        .disabled(team.paused)
                    Toggle("Check for teammates' changes", isOn: $checkTeam)
                        .disabled(team.paused)
                    Text("Your changes go out about a minute after you stop editing; profile settings go out with Sync Now. Teammates' changes never arrive by themselves: the status shows \u{201C}N new from team\u{201D} and a click brings them in, so nothing you are editing (or its Undo) changes under you. New source videos upload separately to Google Drive when automatic upload is on.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Leave Team on This Mac…", role: .destructive) { confirmingLeave = true }
                        .disabled(team.busy || team.attaching || team.syncing || team.replacingProfile)
                } else if team.signedIn {
                    Text("\(store.activeProfile.profileName) is not on a team.").foregroundStyle(.secondary)
                    Button("Join Team…") { team.openJoin(inSettings: true) }
                        .disabled(team.attaching || team.replacingProfile)
                } else {
                    Text("\(store.activeProfile.profileName) is not on a team.").foregroundStyle(.secondary)
                }
            }
            if team.signedIn, let selected = team.selectedTeamID, team.teams.contains(where: { $0.id == selected }) {
                Section("Members") {
                    if team.teams.count > 1 {
                        Picker("Team", selection: Binding(get: { team.selectedTeamID }, set: { id in
                            team.selectedTeamID = id
                            Task { await team.selectTeam() }
                        })) {
                            ForEach(team.teams) { item in Text(item.name).tag(Optional(item.id)) }
                        }
                        .disabled(team.busy)
                    } else {
                        LabeledContent("Team", value: team.teams.first { $0.id == selected }?.name ?? "")
                    }
                    ForEach(team.members) { member in
                        LabeledContent(member.email) {
                            HStack(spacing: 8) {
                                Text(member.role.capitalized).foregroundStyle(.secondary)
                                if team.ownsSelectedTeam, member.role != "owner" {
                                    Button("Remove…") { removing = member }
                                        .disabled(team.busy)
                                        .accessibilityLabel("Remove \(member.email)")
                                }
                            }
                            .lineLimit(1).fixedSize()
                        }
                    }
                    Button("Refresh Members") { Task { await team.selectTeam() } }
                        .disabled(team.busy)
                    HStack(spacing: 8) {
                        TextField("Invite by email", text: $inviteEmail, prompt: Text("teammate@example.com"))
                            .textContentType(.emailAddress)
                            .onSubmit { sendInvite() }
                        Button("Send Invite", action: sendInvite)
                            .disabled(team.busy || !TeamSignIn.email(inviteEmail).contains("@"))
                            .fixedSize()
                    }
                    Text("Any member can invite. The invite works only for that address and expires in 7 days.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let last = team.lastInvite { lastInviteRow(last) }
                    ForEach(team.sentInvites) { invite in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(invite.email)
                                Text(invite.email_sent_at == nil ? "Invite waiting" : "Invite emailed")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Copy Link") {
                                team.copyToPasteboard(TeamOnboarding.pageLink(TeamInvite(code: invite.code, email: invite.email)).absoluteString)
                            }
                            .fixedSize()
                            Button("Revoke") { Task { await team.revokeInvite(invite) } }
                                .disabled(team.busy)
                                .fixedSize()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            if team.store == nil { team.store = store }
            await team.restore()
        }
        .sheet(isPresented: $choosingTeamFolder) {
            GoogleDriveBrowserSheet(pickFolder: { folder, breadcrumb in
                guard folder.id != "root", !folder.id.isEmpty else { throw GoogleDriveError.notShareable }
                store.activeProfile.teamDriveFolderID = folder.id
                store.activeProfile.teamDriveFolderName = breadcrumb
                store.saveActiveProfile()
                try? await store.googleDrive.rememberFolder(folder, profile: store.activeProfile.profileName)
            })
        }
        .sheet(isPresented: Binding(get: { team.joinSheetShown && team.joinSheetInSettings },
                                    set: { if !$0, team.joinSheetInSettings { team.joinSheetShown = false; team.dismissInvite() } })) {
            TeamJoinSheet().environment(store)
        }
        .onChange(of: store.teamSync.detailsTeamID) { old, new in
            // Cleared (profile switch, a sync finishing), not a failed load: load again.
            if new == nil, old == autoLoadedTeamID { autoLoadedTeamID = nil }
            loadMembersIfNeeded()
        }
        .onChange(of: store.profileGeneration) { autoLoadedTeamID = nil; loadMembersIfNeeded() }
        .onChange(of: store.teamSync.selectedTeamID) { autoLoadedTeamID = nil; loadMembersIfNeeded() }
        .onChange(of: store.teamSync.busy) { loadMembersIfNeeded() }
        .onChange(of: store.teamSync.joinSheetShown) { loadMembersIfNeeded() }
        .confirmationDialog("Leave the team on this Mac?", isPresented: $confirmingLeave) {
            Button("Leave Team", role: .destructive) { Task { await team.leaveTeam() } }
                .disabled(team.busy || team.syncing || team.attaching || team.leaving)
        } message: {
            Text("\(store.activeProfile.profileName) stops syncing. Its videos, projects and recipes stay on this Mac, and the team keeps its own copies. The team's shared keys are removed from this Mac. To sync again, join the team from a new profile.")
        }
        .confirmationDialog("Remove \(removing?.email ?? "this member") from the team?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { member in
            Button("Remove Member", role: .destructive) { Task { await team.removeMember(member) } }
        } message: { _ in
            Text("They stop syncing and can't get the team's shared keys any more. What they already have stays on their Mac, and invites to them or from them are cancelled. " + TeamSyncState.replaceKeysAdvice)
        }
    }

    /// Members for the selected team, when a profile switch, a join or a
    /// leave cleared them; once per team, so a failure doesn't repeat.
    private func loadMembersIfNeeded() {
        let team = store.teamSync
        guard team.signedIn, !team.busy, !team.joinSheetShown, let selected = team.selectedTeamID,
              team.detailsTeamID != selected, autoLoadedTeamID != selected,
              team.teams.contains(where: { $0.id == selected }) else { return }
        autoLoadedTeamID = selected
        Task { if !(await team.selectTeam()) { autoLoadedTeamID = nil } }
    }

    private func sendInvite() {
        let address = inviteEmail
        Task {
            // The field keeps a refused address so it can be corrected.
            if await store.teamSync.sendInvite(email: address), inviteEmail == address { inviteEmail = "" }
        }
    }

    private func notEmailed(_ last: TeamSentInviteResult) -> String {
        let address = last.invite.email ?? ""
        switch last.emailError {
        case "recently_sent": return "An invite email went to \(address) a few minutes ago, so it wasn't sent again. Copy the link to send it yourself."
        case "daily_limit": return "You've sent a lot of invite emails today, so this one wasn't emailed. Copy the link to send it yourself."
        case "email_failed": return "The invite email to \(address) couldn't be sent. Send the link from your own email or chat."
        default: return "Invite ready for \(address). Send it from your own email or chat."
        }
    }

    @ViewBuilder
    private func lastInviteRow(_ last: TeamSentInviteResult) -> some View {
        let team = store.teamSync
        VStack(alignment: .leading, spacing: 6) {
            if last.emailed {
                Label("Invite emailed to \(last.invite.email ?? "")", systemImage: "checkmark.circle")
            } else {
                Label(notEmailed(last), systemImage: "envelope")
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Email It…") { team.composeInviteEmail(last.invite, teamName: last.teamName) }
                    .fixedSize()
                Button("Copy Link") { team.copyToPasteboard(TeamOnboarding.pageLink(last.invite).absoluteString) }
                    .fixedSize()
                Button("Copy Message") { team.copyToPasteboard(TeamOnboarding.message(teamName: last.teamName, invite: last.invite)) }
                    .fixedSize()
            }
        }
    }
}

extension SyncTable {
    var displayName: String {
        switch name {
        case "profile_documents": "Brand profile"
        case "wizard_lessons": "AI lessons"
        case "taste_studies": "Taste studies"
        case "people": "People"
        case "text_overlay_presets": "Text overlay presets"
        case "library_asset_metadata": "Asset descriptions"
        case "ig_accounts": "Instagram accounts"
        case "ig_media": "Instagram media"
        case "ig_report_media": "Report media"
        case "ig_templates": "Reel templates"
        case "ig_account_snapshots": "Account snapshots"
        case "ig_media_insight_snapshots": "Media insights"
        case "ig_account_insights": "Account insights"
        case "ig_audience_demographics": "Audience demographics"
        case "ig_comments": "Comments"
        case "ig_commenter_rankings_import": "Commenter rankings"
        case "ig_commenter_activity_import": "Commenter activity"
        case "ig_comment_heatmap_import": "Comment heatmaps"
        case "ig_reel_analysis_import": "Reel analyses"
        case "ig_ignored_accounts": "Ignored accounts"
        case "ig_report_sync_state": "Report history"
        case "reel_traits": "Reel traits"
        case "reel_outcomes": "Reel outcomes"
        case "videos": "Source videos"
        case "analysis_runs": "Analysis runs"
        case "scenes": "Scenes"
        case "scene_tags": "Scene tags"
        case "moments": "Moments"
        case "transcripts": "Transcripts"
        case "speaker_turns": "Speaker turns"
        case "transcript_features": "Speech features"
        case "topic_ranges": "Topics"
        case "video_people": "Video people"
        case "person_markers": "Person markers"
        case "video_subjects": "Video subjects"
        case "video_notes": "Video notes"
        case "grades": "Grades"
        case "fight_events": "Fight events"
        case "fight_outcomes": "Fight outcomes"
        case "fight_research": "Fight research"
        case "wizard_research": "Wizard research"
        case "projects": "Projects"
        case "project_videos": "Project sources"
        case "wizard_highlights": "Highlight history"
        case "transcript_picks": "Transcript picks"
        case "fight_picks": "Fight picks"
        case "qa_picks": "Q&A picks"
        case "dub_takes": "Dub takes"
        case "dub_speaker_overrides": "Dub speaker choices"
        case "transcript_reviews": "Transcript reviews"
        case "gaze_spans": "Gaze analysis"
        case "technique_analyses": "Technique analyses"
        case "fighter_bindings": "Fighter names"
        case "telestrations": "Drawings"
        case "voice_profiles": "Voice profiles"
        case "voice_takes": "Voice-over takes"
        default: name
        }
    }
}
