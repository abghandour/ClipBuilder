import Combine
import SwiftUI

/// The tabs of Settings, in order. What other screens store to open a place
/// ("instagram", "googleDrive") may name a page inside a tab.
nonisolated enum SettingsTab: String, CaseIterable, Sendable {
    case profile, taste, general, ai, accounts, paid, team, help

    enum Page: String, Sendable { case instagram, googleDrive, publishing, lessons }

    static func resolve(_ id: String) -> (tab: SettingsTab, page: Page?) {
        if let page = Page(rawValue: id) { return (page == .lessons ? .taste : .accounts, page) }
        return (SettingsTab(rawValue: id) ?? .profile, nil)
    }

    var title: String {
        switch self {
        case .profile: "Brand"
        case .taste: "Taste"
        case .general: "General"
        case .ai: "AI"
        case .accounts: "Accounts"
        case .paid: "Paid Services"
        case .team: "Team"
        case .help: "Help"
        }
    }

    var symbol: String {
        switch self {
        case .profile: "person.crop.square"
        case .taste: "graduationcap"
        case .general: "gearshape"
        case .ai: "sparkles"
        case .accounts: "link"
        case .paid: "dollarsign.circle"
        case .team: "person.2"
        case .help: "questionmark.circle"
        }
    }
}

// MARK: - Accounts

/// Everything the app signs in to, in one list. Instagram's token, YouTube
/// and Google Drive have a page of their own behind their row.
struct AccountsSettingsTab<Instagram: View>: View {
    @Environment(AppStore.self) private var store
    @AppStorage("settings.selectedTab") private var selectedTab = "profile"
    @AppStorage(AISettingsPane.storageKey) private var aiPane = AISettingsPane.routing.rawValue
    @State private var hasLipSyncKey: Bool?
    let page: SettingsTab.Page?
    @ViewBuilder let instagram: Instagram

    private var profile: String { store.activeProfile.profileName }

    var body: some View {
        VStack(spacing: 0) {
            if page != nil {
                Button("Accounts", systemImage: "chevron.left") { selectedTab = SettingsTab.accounts.rawValue }
                    .buttonStyle(.borderlessHover).lineLimit(1).fixedSize()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.spaceL).padding(.top, Theme.spaceM)
                    .help("Back to all accounts")
            }
            switch page {
            case .instagram: instagram
            case .googleDrive: GoogleDriveSettingsView()
            case .publishing: PublishingSettingsTab()
            default: list
            }
        }
        .task(id: profile) { await store.youTube.refresh(profile: profile) }
        .task(id: store.profileGeneration) { hasLipSyncKey = await Task.detached { LipSyncService.keyState }.value }
        .onReceive(NotificationCenter.default.publisher(for: LipSyncService.keyChanged).receive(on: RunLoop.main)) { _ in
            Task { hasLipSyncKey = await Task.detached { LipSyncService.keyState }.value }
        }
    }

    private var list: some View {
        Form {
            Section {
                let connections = store.settings.instagram.connections
                if connections.isEmpty {
                    row("Instagram", "Not connected", tone: .off, button: "Connect…") { selectedTab = "instagram" }
                }
                ForEach(connections) { connection in
                    let isOut = connection.needsReconnect()
                    row(connection.id == connections.first?.id ? "Instagram" : "", "@\(connection.username)",
                        detail: isOut ? "Signed out. Posts and numbers are paused." : "Connected: posts and numbers",
                        tone: isOut ? .problem : .on, button: isOut ? "Sign In Again…" : "Open…") { selectedTab = "instagram" }
                }
                youTube
                drive
                let teamVoices = store.teamSync.sharedKeys[.elevenLabs] != nil, teamLips = store.teamSync.sharedKeys[.syncLabs] != nil
                row("ElevenLabs", teamVoices ? "Key from your team" : store.hasElevenLabsKey ? "Key saved on this Mac" : "No key",
                    detail: "Voices and transcripts", tone: teamVoices || store.hasElevenLabsKey ? .on : .off,
                    button: teamVoices || store.hasElevenLabsKey ? "Open…" : "Add Key…") { openAI(.elevenLabs) }
                let hasLips = teamLips || hasLipSyncKey == true
                row("Sync Labs", teamLips ? "Key from your team" : hasLips ? "Key saved on this Mac" : "No key",
                    detail: "Lip sync, " + LipSync.rateLabel(LipSync.model(store.settings.ai.lipSync?.model)), tone: hasLips ? .on : .off,
                    button: hasLips ? "Open…" : "Add Key…") { openAI(.lipSync) }
            } footer: {
                Text("Instagram, YouTube and Google Drive belong to the profile “\(profile)”. Sign-ins are saved securely on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            PublishingSettingsSection()
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var youTube: some View {
        switch store.youTube.statuses[profile] ?? .disconnected {
        case .notConfigured: row("YouTube", "Not available in this copy of Clip Builder", tone: .off, button: "Open…") { selectedTab = "publishing" }
        case .disconnected:
            row("YouTube", store.youTube.connecting.contains(profile) ? "Finish signing in to Google in your browser" : "Not connected",
                tone: .off, button: "Connect…") {
                selectedTab = "publishing"
                store.youTube.connect(profile: profile)
            }
        case .connected(let channel, _):
            row("YouTube", channel.title, detail: "Connected: posts and numbers", tone: .on, button: "Open…") { selectedTab = "publishing" }
        case .reconnect(let email):
            row("YouTube", email, detail: "Google asks you to sign in again.", tone: .problem, button: "Sign In Again…") { selectedTab = "publishing" }
        }
    }

    @ViewBuilder private var drive: some View {
        switch store.googleDrive.states[profile] ?? .notConfigured {
        case .notConfigured: row("Google Drive", "Not available in this copy of Clip Builder", tone: .off, button: "Open…") { selectedTab = "googleDrive" }
        case .disconnected: row("Google Drive", "Not connected", tone: .off, button: "Connect…") { selectedTab = "googleDrive" }
        case .connected(let email): row("Google Drive", email, detail: "Connected", tone: .on, button: "Open…") { selectedTab = "googleDrive" }
        case .reconnect(let email):
            row("Google Drive", email, detail: "Google asks you to sign in again.", tone: .problem, button: "Sign In Again…") { selectedTab = "googleDrive" }
        }
    }

    private enum Tone { case on, off, problem }

    private func row(_ service: String, _ title: String, detail: String? = nil, tone: Tone, button: String,
                     action: @escaping () -> Void) -> some View {
        HStack(spacing: Theme.spaceM) {
            Text(service).fontWeight(.semibold).lineLimit(1).frame(width: 110, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(tone == .off ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                if let detail {
                    Text(detail).font(.caption).lineLimit(1)
                        .foregroundStyle(tone == .problem ? AnyShapeStyle(.orange) : tone == .on ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                }
            }
            Spacer(minLength: Theme.spaceS)
            Button(button, action: action).lineLimit(1).fixedSize()
        }
    }

    private func openAI(_ pane: AISettingsPane) {
        aiPane = pane.rawValue
        selectedTab = SettingsTab.ai.rawValue
    }
}

// MARK: - Paid services

/// What ElevenLabs and Sync Labs were used for this month, and the limits.
struct PaidSettingsTab: View {
    @Environment(AppStore.self) private var store
    @State private var month = PaidLedger.Month()
    @State private var subscription: ElevenLabsSubscription?

    private var limits: Binding<PaidLimits> {
        Binding(get: { store.settings.ai.paidLimits ?? PaidLimits() }, set: {
            store.settings.ai.paidLimits = $0 == PaidLimits() ? nil : $0
            // Jobs read the limits from disk, off the main actor.
            store.saveSettings()
        })
    }

    var body: some View {
        Form {
            Section(Date().formatted(.dateTime.month(.wide).year())) {
                total("ElevenLabs voices", used: month.credits, limit: limits.wrappedValue.credits.map(Double.init),
                      text: "\(Int(month.credits.rounded()).formatted()) credits")
                if let subscription {
                    LabeledContent("Your ElevenLabs plan", value: "\(subscription.characterCount.formatted()) of \(subscription.characterLimit.formatted()) credits used")
                        .foregroundStyle(.secondary)
                }
                total("Lip sync", used: month.dollars, limit: limits.wrappedValue.dollars,
                      text: (month.seconds > 0 ? "\(month.seconds.timecode) · " : "") + "about " + PaidLimits.money(month.dollars))
                if month.reusedCredits > 0 || month.reusedDollars > 0 {
                    LabeledContent("Reused instead of bought again", value: [
                        month.reusedCredits > 0 ? "\(Int(month.reusedCredits).formatted()) credits" : nil,
                        month.reusedDollars > 0 ? "about " + PaidLimits.money(month.reusedDollars) : nil,
                    ].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.green)
                }
            }
            if !month.rows.isEmpty {
                Section("What it was for") {
                    ForEach(month.rows.prefix(20)) { row in
                        LabeledContent(row.label, value: [row.credits > 0 ? "\(Int(row.credits.rounded()).formatted()) credits" : nil,
                                                          row.dollars > 0 ? "about " + PaidLimits.money(row.dollars) : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                            .lineLimit(1)
                    }
                }
            }
            Section {
                LabeledContent("ElevenLabs, credits a month") {
                    TextField("Credits", value: limits.credits, format: .number, prompt: Text("No limit")).labelsHidden().frame(width: 110)
                }
                LabeledContent("Lip sync, dollars a month") {
                    TextField("Dollars", value: limits.dollars, format: .number, prompt: Text("No limit")).labelsHidden().frame(width: 110)
                }
            } header: {
                Text("Ask me before going over")
            } footer: {
                Text("Past a limit, Clip Builder stops and asks before it buys anything else. Counted on this Mac since this version; a teammate's use is on their Mac. ElevenLabs credits are what ElevenLabs says it charged. Lip sync uses Sync Labs' list price.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            month = await Task.detached { PaidLedger.month(PaidLedger.shared.all(), of: Date()) }.value
            subscription = await ElevenLabsSubscriptionCache.shared.lastSuccessful()
        }
    }

    private func total(_ title: String, used: Double, limit: Double?, text: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: Theme.spaceM) {
                if let limit, limit > 0 {
                    ProgressView(value: min(1, used / limit)).frame(width: 160)
                        .tint(used > limit ? .red : used > limit * 0.8 ? .orange : .accentColor)
                        .accessibilityLabel("\(Int(min(999, used / limit * 100))) percent of your limit")
                }
                Text(text).monospacedDigit().lineLimit(1).fixedSize()
            }
        }
    }
}

// MARK: - Help

struct HelpSettingsTab: View {
    var body: some View {
        Form { FeedbackSettingsSection() }.formStyle(.grouped)
    }
}

// MARK: - Taste and AI Lessons

/// What the AI learns from the user, in one place: the taste written by hand
/// and the lessons it took from reviews and posts.
struct TastePages<Taste: View>: View {
    @AppStorage("settings.selectedTab") private var selectedTab = "profile"
    let page: SettingsTab.Page?
    @ViewBuilder let taste: Taste

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: Binding(get: { page == .lessons }, set: { selectedTab = $0 ? "lessons" : "taste" })) {
                Text("Taste").tag(false)
                Text("AI Lessons").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .padding(.top, Theme.spaceM)
            if page == .lessons {
                // No toolbar of its own here: its buttons are in its header.
                LearnedPreferencesView().environment(\.workspacePageVisible, false)
            } else {
                taste
            }
        }
    }
}
