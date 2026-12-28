import ServiceManagement
import SwiftUI

/// Settings → Social: where posts go, and what scheduled ones need.
struct PublishingSettingsTab: View {
    @Environment(AppStore.self) private var store
    @AppStorage("settings.selectedTab") private var selectedTab = "profile"
    @AppStorage("publish.youtube.madeForKids") private var madeForKids = false
    @State private var confirmingDisconnect = false
    @State private var newHandle = ""

    private var youTube: YouTubeAccount { store.youTube }
    private var profile: String { store.activeProfile.profileName }

    var body: some View {
        Form {
            Section("Instagram") {
                let connections = store.settings.instagram.connections
                LabeledContent(connections.isEmpty ? "Not connected" : "Connected accounts") {
                    Button(connections.isEmpty ? "Connect…" : connections.contains { $0.needsReconnect() } ? "Reconnect…" : "Manage…") { selectedTab = "instagram" }.lineLimit(1).fixedSize()
                }
                ForEach(connections) { connection in
                    Toggle(isOn: Binding(
                        get: { store.usesInstagramAccount(connection.username) },
                        set: { store.setUsesInstagramAccount(connection.username, $0) })) {
                            Text("Use @\(connection.username) in \(profile)")
                            if connection.needsReconnect() {
                                Text("Instagram asks you to connect it again.").foregroundStyle(.orange)
                            }
                        }
                        .help("Off hides the account in this profile, for posting and reports too. Nothing stored is deleted.")
                }
                HStack {
                    TextField("Follow a public account", text: $newHandle, prompt: Text("@handle")).onSubmit(follow)
                    Button("Follow", action: follow).lineLimit(1).fixedSize()
                        .disabled(newHandle.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section("YouTube") {
                switch youTube.statuses[profile] ?? .disconnected {
                case .notConfigured:
                    Text("YouTube isn't available in this copy of Clip Builder. You can enter a Google app of your own in Google Drive → Advanced; YouTube uses the same one.")
                case .disconnected:
                    Text("Connect the YouTube channel \(profile) posts to.")
                    connectButton("Connect")
                case .connected(let channel, let email):
                    LabeledContent("Channel", value: channel.title)
                    LabeledContent("Google account", value: email)
                    disconnectButton
                case .reconnect(let email):
                    LabeledContent("Google account", value: email)
                    Label("Google asks you to sign in again.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    connectButton("Reconnect")
                    disconnectButton
                }
                if let problem = youTube.problem {
                    Text(problem).foregroundStyle(.red).textSelection(.enabled)
                }
                Toggle("New videos are made for kids", isOn: $madeForKids)
                Text("Videos upload privately right away, and YouTube makes them public at the set time, even while this Mac sleeps.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Numbers read from YouTube stay on this Mac for up to 30 days and are erased when you disconnect.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: Theme.spaceM) {
                    Link("YouTube Terms", destination: Self.youTubeTerms)
                    Link("Google Privacy Policy", destination: Self.googlePrivacy)
                    Link("Clip Builder Privacy", destination: Self.appPrivacy)
                }
                .font(.caption).lineLimit(1)
            }
            Section("TikTok") {
                Text("Not available yet. Clip Builder can't connect to TikTok.").foregroundStyle(.secondary)
            }
            PublishingSettingsSection()
        }
        .formStyle(.grouped)
        .task(id: profile) { await youTube.refresh(profile: profile) }
    }

    private static let youTubeTerms = URL(string: "https://www.youtube.com/t/terms")!
    private static let googlePrivacy = URL(string: "https://policies.google.com/privacy")!
    private static let appPrivacy = URL(string: "https://abghandour.github.io/ClipBuilder/privacy/")!

    private func follow() {
        guard !newHandle.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        store.addInstagramAccount(handle: newHandle)
        newHandle = ""
    }

    @ViewBuilder
    private func connectButton(_ title: String) -> some View {
        if youTube.connecting.contains(profile) {
            HStack {
                ProgressView().controlSize(.small)
                Text("Finish signing in to Google in your browser, and tick the YouTube box.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Cancel") { youTube.cancelConnect(profile: profile) }.lineLimit(1).fixedSize()
            }
        } else {
            Button(title) { youTube.connect(profile: profile) }
        }
    }

    private var disconnectButton: some View {
        Button("Disconnect…") { confirmingDisconnect = true }
            .confirmationDialog("Disconnect YouTube?", isPresented: $confirmingDisconnect) {
                Button("Disconnect", role: .destructive) { youTube.disconnect(profile: profile) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Videos already on YouTube still go public at their set time. Cancel them in Schedule first if you do not want that.")
            }
    }
}

struct PublishingSettingsSection: View {
    @AppStorage(PublishScheduler.keepAwakeKey) private var keepAwake = true
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var problem: String?

    var body: some View {
        Section("Scheduled posts") {
            Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin))
            Text("Instagram posts go out only while Clip Builder is open and the Mac is awake.")
                .font(.caption).foregroundStyle(.secondary)
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
            Toggle("Keep the Mac awake while a post uploads", isOn: $keepAwake)
        }
        .onAppear { opensAtLogin = SMAppService.mainApp.status == .enabled }
    }

    private func setOpensAtLogin(_ on: Bool) {
        problem = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            problem = "macOS did not change this: \(error.userMessage)"
        }
        let status = SMAppService.mainApp.status
        opensAtLogin = status == .enabled
        if on, status == .requiresApproval {
            problem = "Allow Clip Builder in System Settings → General → Login Items."
        }
    }
}
