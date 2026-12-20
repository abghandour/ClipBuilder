import SwiftUI

/// Join a Team (docs/Team-Join-Plan.md): sign in with the invited address,
/// join, and choose where the team's profile goes on this Mac. Opened from
/// an invite link, the title bar, the status bar, Settings › Team, and the
/// recipe pickers. The first sync runs as a job after the sheet closes.
struct TeamJoinSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var paste = ""
    @State private var newTeamName = ""
    @State private var destination: TeamJoinDestination?
    /// The team whose details were last loaded automatically: a failed load
    /// is retried with the Retry button, not in a loop.
    @State private var autoLoadedTeamID: UUID?
    @FocusState private var focus: Field?

    private enum Field { case email, code, paste }
    private enum Stage { case signIn, team, destination }

    private var team: TeamSyncState { store.teamSync }

    private var stage: Stage {
        if !team.signedIn { return .signIn }
        // An invite from a link or paste is joined (or explained) first.
        guard team.pendingInvite == nil, let selected = team.selectedTeamID,
              team.teams.contains(where: { $0.id == selected }) else { return .team }
        return .destination
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, Theme.spaceL)
                .padding(.top, Theme.spaceL)
                .padding(.bottom, Theme.spaceM)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spaceL) {
                    inviteBanner
                    switch stage {
                    case .signIn: signIn
                    case .team: teamChoice
                    case .destination: destinationChoice
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.spaceL)
            }
            Divider()
            footer
                .padding(.horizontal, Theme.spaceL)
                .padding(.vertical, Theme.spaceM)
        }
        .frame(width: 540, height: 560)
        .onChange(of: team.codeSentTo) { _, sent in if sent != nil { focus = .code } }
        .onChange(of: team.joinDestinations) { _, options in keepDestination(options) }
        // The chosen team's profiles, loaded again when a load was skipped
        // because another call was running.
        .onChange(of: team.selectedTeamID) { autoLoadedTeamID = nil; loadDetailsIfNeeded() }
        .onChange(of: team.busy) { loadDetailsIfNeeded() }
        .onChange(of: store.profileGeneration) {
            // Another profile: its details were cleared, so load them again.
            autoLoadedTeamID = nil
            loadDetailsIfNeeded()
            Task { await team.refreshLocalContent() }
        }
        .onAppear {
            keepDestination(team.joinDestinations)
            loadDetailsIfNeeded()
            if !team.signedIn { focus = team.pendingInvite?.email == nil ? .email : nil }
        }
    }

    private func loadDetailsIfNeeded() {
        guard team.signedIn, !team.busy, let selected = team.selectedTeamID, team.detailsTeamID != selected,
              autoLoadedTeamID != selected, team.teams.contains(where: { $0.id == selected }) else { return }
        autoLoadedTeamID = selected
        Task {
            // Skipped because another call started first: the busy change retries it.
            if !(await team.selectTeam()) { autoLoadedTeamID = nil }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.weight(.semibold))
            Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var title: String {
        switch stage {
        case .signIn:
            if let name = team.invitePreview?.team_name { return "Join \(name)" }
            return "Join a Team"
        case .team:
            if team.pendingInvite != nil, let name = team.invitePreview?.team_name { return "Join \(name)" }
            return team.pendingInvite != nil ? "Join a Team" : "Choose a team"
        case .destination:
            return "Where should \(team.chosenRemoteProfile?.name ?? teamName) go on this Mac?"
        }
    }

    private var subtitle: String {
        switch stage {
        case .signIn:
            if team.pendingInvite?.email != nil { return "Sign in with the address this invite was sent to. We email you an 8-digit code." }
            return "Sign in with the email your teammate invited, or the one your team already knows you by."
        case .team: return team.email.isEmpty ? "Signed in." : "Signed in as \(team.email)."
        case .destination: return "Your team's recipes, people and footage analysis download here, and the first sync runs in the status bar."
        }
    }

    private var teamName: String {
        team.teams.first { $0.id == team.selectedTeamID }?.name ?? "the team"
    }

    // MARK: Invite

    @ViewBuilder
    private var inviteBanner: some View {
        if team.pendingInvite != nil {
            if let preview = team.invitePreview, let problem = preview.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let preview = team.invitePreview, let name = preview.team_name {
                Label {
                    Text("You're invited to **\(name)**") + Text(preview.email_hint.map { " · for \($0)" } ?? "")
                } icon: {
                    Image(systemName: "person.2.badge.plus").foregroundStyle(Color.accentColor)
                }
            } else {
                Label("Invite link opened", systemImage: "link")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Sign in

    @ViewBuilder
    private var signIn: some View {
        @Bindable var team = team
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            if let invited = team.pendingInvite?.email, team.invitePreview?.problem == nil {
                LabeledContent("Email") {
                    Text(invited).textSelection(.enabled)
                }
                HStack(spacing: Theme.spaceS) {
                    Text("This invite works only for this address.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Use a Different Email") { team.dismissInvite() }
                        .buttonStyle(.link).font(.caption).lineLimit(1).fixedSize()
                }
            } else {
                TextField("Email", text: $team.email, prompt: Text("you@example.com"))
                    .textContentType(.emailAddress)
                    .focused($focus, equals: .email)
                    .onSubmit { Task { await team.sendJoinCode() } }
            }
            SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                let wait = team.resendWait(now: context.date)
                Button(team.codeSentTo == nil ? "Send Code" : wait > 0 ? "Send Again (\(wait) s)" : "Send Again") {
                    Task { await team.sendJoinCode() }
                }
                .disabled(team.busy || wait > 0 || !team.joinEmail.contains("@"))
                .fixedSize()
            }
        }
        if let sentTo = team.codeSentTo {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                Text("We emailed an 8-digit code to \(sentTo). Only the newest code works.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.spaceS) {
                    TextField("Code", text: $code, prompt: Text("\(TeamSignIn.codeLength)-digit code"))
                        .textContentType(.oneTimeCode)
                        .focused($focus, equals: .code)
                        .frame(maxWidth: 200)
                        .onSubmit { verify() }
                    Button("Verify", action: verify)
                        .buttonStyle(.borderedProminent)
                        .disabled(team.busy || !TeamSignIn.canVerify(code))
                        .fixedSize()
                }
            }
        }
        if team.pendingInvite != nil, team.invitePreview?.problem != nil {
            Button("Dismiss Invite") { team.dismissInvite() }.fixedSize()
        }
        if team.pendingInvite == nil || team.invitePreview?.problem != nil { pasteField }
    }

    private func verify() {
        guard TeamSignIn.canVerify(code) else { return }
        Task {
            await team.verifyJoinCode(code)
            if team.signedIn { code = "" }
        }
    }

    private var pasteField: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            Text("Have an invite link or code?").font(.headline)
            HStack(spacing: Theme.spaceS) {
                TextField("Invite", text: $paste, prompt: Text("Paste the link or code from the invite"))
                    .focused($focus, equals: .paste)
                    .onSubmit(usePaste)
                Button("Use", action: usePaste)
                    .disabled(paste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || team.busy)
                    .fixedSize()
            }
        }
    }

    private func usePaste() {
        guard !team.busy else { return }
        let text = paste
        Task {
            if await team.pasteInvite(text) { paste = "" }
        }
    }

    // MARK: Team

    @ViewBuilder
    private var waitingInvites: some View {
        if !team.myInvites.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                Text("Invites for \(team.email)").font(.headline)
                ForEach(team.myInvites) { invite in
                    HStack(spacing: Theme.spaceM) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(invite.team_name).font(.body.weight(.medium))
                            if let inviter = invite.invited_by {
                                Text("Invited by \(inviter)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Join \(invite.team_name)") { Task { await team.joinWaitingInvite(invite) } }
                            .buttonStyle(.borderedProminent)
                            .disabled(team.busy)
                            .lineLimit(1).fixedSize()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var teamChoice: some View {
        if team.pendingInvite != nil {
            inviteChoice
        } else {
            accountTeams
        }
    }

    /// Signed in with an invite: joining it, or why it can't be joined.
    @ViewBuilder
    private var inviteChoice: some View {
        if team.busy {
            ProgressView("Joining…").frame(maxWidth: .infinity)
        } else {
            if team.invitePreview?.problem == nil {
                Button("Join Now") { Task { await team.redeemPendingInvite() } }
                    .buttonStyle(.borderedProminent).fixedSize()
            }
            HStack(spacing: Theme.spaceS) {
                Button("Use a Different Email") { Task { await team.switchAccount() } }
                    .fixedSize()
                Button("Dismiss Invite") { team.dismissInvite() }
                    .fixedSize()
            }
            pasteField
        }
    }

    @ViewBuilder
    private var accountTeams: some View {
        waitingInvites
        if !team.teams.isEmpty {
            // Teams but no selection (a profile switch cleared it): pick one.
            ForEach(team.teams) { item in
                Button("Use \(item.name)") { Task { await team.chooseTeam(item.id) } }
                    .disabled(team.busy).fixedSize()
            }
        } else if team.teamsLoadFailed, !team.busy {
            HStack(spacing: Theme.spaceS) {
                Text("Couldn't load your teams.").foregroundStyle(.secondary)
                Button("Retry") { Task { await team.restore() } }.fixedSize()
            }
        } else if team.myInvites.isEmpty {
            if team.busy {
                ProgressView("Looking for your teams…").frame(maxWidth: .infinity)
            } else {
                Text("\(team.email) isn't on a team and has no invites waiting. Ask a teammate to invite this address, or sign in with the email your team already uses.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Use a Different Email") { Task { await team.switchAccount() } }
                    .fixedSize()
            }
        }
        pasteField
        newTeam
    }

    private var newTeam: some View {
        DisclosureGroup("Start a new team instead") {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                Text("Make a team only if nobody has one yet: an invite can't move you into a team you made by mistake.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.spaceS) {
                    TextField("Team name", text: $newTeamName)
                        // Return creates the team; it never reaches Join and Sync.
                        .onSubmit {
                            guard !team.busy, !newTeamName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                            Task { await team.createTeam(name: newTeamName) }
                        }
                    Button("Create Team") { Task { await team.createTeam(name: newTeamName) } }
                        .disabled(team.busy || newTeamName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .fixedSize()
                }
            }
            .padding(.top, Theme.spaceS)
        }
    }

    // MARK: Destination

    @ViewBuilder
    private var destinationChoice: some View {
        @Bindable var team = team
        waitingInvites
        if team.teams.count > 1 {
            Picker("Team", selection: $team.selectedTeamID) {
                ForEach(team.teams) { item in Text(item.name).tag(Optional(item.id)) }
            }
        }
        if team.remoteProfiles.count > 1 {
            Picker("Shared profile", selection: $team.selectedProfileID) {
                ForEach(team.remoteProfiles) { item in
                    Text("\(item.name) · \(recipes(item.recipeCount))").tag(Optional(item.id))
                }
            }
        }
        let options = team.joinDestinations
        if team.detailsTeamID != team.selectedTeamID {
            if team.busy || autoLoadedTeamID != team.selectedTeamID {
                ProgressView("Loading \(teamName)…").frame(maxWidth: .infinity)
            } else {
                HStack(spacing: Theme.spaceS) {
                    Text("\(teamName)'s profiles didn't load.").foregroundStyle(.secondary)
                    Button("Retry") { Task { await team.selectTeam() } }.fixedSize()
                }
            }
        } else if options.isEmpty {
            Text("\(store.activeProfile.profileName) is already on another team. Open a profile that isn't, or leave that team in Settings › Team first.")
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: Theme.spaceM) {
                ForEach(options, id: \.self) { option in destinationRow(option) }
            }
            if let destination, sharesLocalLibrary(destination) { sharedList }
        }
        DisclosureGroup("Other options") {
            VStack(alignment: .leading, spacing: Theme.spaceM) {
                pasteField
                Button("Use a Different Email") { Task { await team.switchAccount() } }
                    .disabled(team.busy)
                    .fixedSize()
                newTeam
            }
            .padding(.top, Theme.spaceS)
        }
    }

    private func destinationRow(_ option: TeamJoinDestination) -> some View {
        let selected = destination == option
        return Button { destination = option } label: {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(optionTitle(option)).font(.body.weight(.medium))
                    Text(optionDetail(option)).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func recipes(_ count: Int) -> String { count == 1 ? "1 recipe" : "\(count) recipes" }

    private func optionTitle(_ option: TeamJoinDestination) -> String {
        switch option {
        case .switchTo(let name): "Open “\(name)”"
        case .newProfile(let name): "New profile “\(name)”" + (option == team.joinDestinations.first ? " (recommended)" : "")
        case .mergeInto(let name): "Merge into “\(name)”"
        case .shareAsNew(let name): "Share “\(name)” as a new team profile"
        }
    }

    private func optionDetail(_ option: TeamJoinDestination) -> String {
        let remote = team.chosenRemoteProfile
        let remoteName = remote?.name ?? teamName
        let remoteRecipes = recipes(remote?.recipeCount ?? 0)
        let local = team.localContent
        switch option {
        case .switchTo(let name):
            return "This Mac already has \(remoteName) as \(name). It opens and syncs."
        case .newProfile:
            let active = store.activeProfile.profileName
            let keeps = local.summary.map { "\(active) and its \($0) stay as they are. " } ?? "\(active) stays as it is. "
            return keeps + "\(remoteName)'s \(remoteRecipes) and shared library download into the new profile."
        case .mergeInto(let name):
            let own = local.recipes > 0 ? "\(name)'s \(recipes(local.recipes)) and settings" : "\(name)'s settings"
            let shared = local.summary.map { " \(name)'s library (\($0)) is shared with the team." } ?? ""
            return "\(remoteName)'s settings and \(remoteRecipes) replace \(own).\(shared)"
        case .shareAsNew(let name):
            return "Teammates get \(name)'s settings, recipes and library as another shared profile of \(teamName)."
        }
    }

    private func sharesLocalLibrary(_ option: TeamJoinDestination) -> Bool {
        switch option {
        case .mergeInto, .shareAsNew: true
        case .newProfile, .switchTo: false
        }
    }

    private var sharedList: some View {
        let tables = SyncTable.all.filter { (team.counts[$0.name] ?? 0) > 0 }
        return VStack(alignment: .leading, spacing: Theme.spaceS) {
            Text("Transcripts, people names and Instagram audience data leave this Mac when shared. Video files stay on your Mac and Google Drive.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Show what's shared (\(tables.count))") {
                VStack(spacing: 4) {
                    ForEach(tables, id: \.name) { table in
                        LabeledContent(table.displayName, value: (team.counts[table.name] ?? 0).formatted())
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private func keepDestination(_ options: [TeamJoinDestination]) {
        if destination == nil || !options.contains(destination!) { destination = options.first }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Theme.spaceS) {
            if let message = team.message {
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .lineLimit(3)
                    .textSelection(.enabled)
            } else if team.busy {
                ProgressView().controlSize(.small)
            } else if stage == .signIn, !team.attached, team.pendingInvite == nil, !team.joinPromptsHidden {
                Button("Don't Show Join Prompts") {
                    team.joinPromptsHidden = true
                    close()
                }
                .buttonStyle(.link)
                .help("Hide Join Team in the title bar and recipe pickers. Settings › Team still has it.")
                .lineLimit(1).fixedSize()
            }
            Spacer(minLength: Theme.spaceS)
            Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            if stage == .destination {
                Button("Join and Sync") {
                    guard let destination else { return }
                    Task { await team.finishJoin(destination) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(destination == nil || team.busy || team.attaching || team.replacingProfile
                          || team.joiningProfileName != nil
                          || team.detailsTeamID != team.selectedTeamID)
            }
        }
        .lineLimit(1)
    }

    private func close() {
        team.joinSheetShown = false
        team.message = nil
        // A closed sheet joins nothing later.
        team.dismissInvite()
        // Settings › Team shows the open profile's own team again, when this account is on it.
        if let own = store.activeProfile.teamID, team.selectedTeamID != own, team.teams.contains(where: { $0.id == own }) {
            team.selectedTeamID = own
            Task { await team.selectTeam() }
        }
        dismiss()
    }
}

/// "Looking for your team's recipes?" in Recipes and Nano's recipe step,
/// while this profile is not on a team (docs/Team-Join-Plan.md).
struct TeamRecipesHint: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let team = store.teamSync
        if !team.attached, !team.joinPromptsHidden, !store.settings.teamSyncKey.isEmpty {
            HStack(spacing: Theme.spaceS) {
                Image(systemName: "person.2").foregroundStyle(.secondary)
                Text("Looking for your team's recipes? They arrive when this Mac joins the team.")
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Button("Join Team…") { team.openJoin() }
                    .buttonStyle(.link).lineLimit(1).fixedSize()
                Button { team.joinPromptsHidden = true } label: {
                    Image(systemName: "xmark").font(.caption)
                }
                .buttonStyle(.borderlessHover)
                .help("Don't show Join Team prompts again. Settings › Team still has it.")
                .accessibilityLabel("Hide Join Team prompts")
            }
            .font(.callout)
        }
    }
}

/// Stands in for an endless "Loading recipes…" when a team profile's
/// recipes have not arrived: a spinner only while a sync runs, otherwise
/// what is missing and the button that fixes it.
struct TeamRecipesPending: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let team = store.teamSync
        VStack(spacing: Theme.spaceM) {
            if team.syncing || team.attaching {
                ProgressView("Loading the team's recipes…")
            } else if !team.signedIn {
                Text("Sign in to get this team profile's recipes.").foregroundStyle(.secondary)
                Button("Sign In…") { team.openJoin() }
            } else if team.paused {
                Text("Team sync is paused, so this profile's recipes haven't arrived.").foregroundStyle(.secondary)
                Button("Resume and Sync") {
                    team.setPaused(false)
                    team.requestSync()
                }
                .disabled(team.leaving || team.replacingProfile)
            } else {
                Text("This team profile's recipes arrive with its next sync.").foregroundStyle(.secondary)
                Button("Sync Now") { team.requestSync() }
                    .disabled(team.replacingProfile || team.leaving)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }
}
