import SwiftUI

/// Opens Settings › AI › Lip Sync, where the Sync Labs key and model are.
struct LipSyncSettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settings.selectedTab") private var settingsTab = "profile"
    @AppStorage(AISettingsPane.storageKey) private var aiPane = AISettingsPane.routing.rawValue
    let title: String

    var body: some View {
        Button(title) {
            settingsTab = "ai"
            aiPane = AISettingsPane.lipSync.rawValue
            openSettings()
        }
    }
}

/// Nano step 4: whether the dubs are lip-synced, with which model and about
/// what it costs, or that this Mac has no key for it.
struct NanoLipSyncSection: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    /// The recipe asks for lip sync.
    let isOn: Bool
    let dubs: Int
    let reelSeconds: Double
    /// Seconds still to pay for in all the dubs; nil until known.
    var owed: Double?
    /// Nil until read, and when the keychain could not be read.
    @State private var hasKey: Bool?
    @State private var probe = 0

    var body: some View {
        let model = LipSync.model(store.settings.ai.lipSync?.model)
        let missing = isOn && hasKey == false && (owed ?? 1) >= 0.05
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            SectionLabel("Lip sync")
            HStack(spacing: Theme.spaceS) {
                Label(!isOn ? "Off" : missing ? "No Sync Labs key on this Mac"
                      : owed.map { NanoLipSync.value(owed: $0, model: model) }
                          ?? NanoLipSync.value(reelSeconds: reelSeconds, dubs: dubs, model: model),
                      systemImage: missing ? "exclamationmark.triangle.fill" : "mouth")
                    .font(.callout).foregroundStyle(missing ? Color.orange : Color.primary)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if isOn {
                    LipSyncSettingsButton(title: missing ? "Add Key…" : "Settings…")
                        .controlSize(.small).lineLimit(1).fixedSize()
                        .help("The Sync Labs key and model, in Settings › AI › Lip Sync")
                }
            }
            Text(!isOn ? "The recipe leaves it off, so mouths follow the original speech. Edit the recipe to turn it on."
                 : missing ? "The dub will be made without lip sync, except for clips your team already synced."
                 : owed.map { NanoLipSync.caption(owed: $0, total: reelSeconds * Double(dubs)) }
                     ?? NanoLipSync.caption(reelSeconds: reelSeconds, dubs: dubs))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        // Checked again when the app comes forward: the key is added in Settings.
        // Off reads nothing: a keychain read can raise a password prompt.
        .task(id: "\(isOn)|\(scenePhase)") { if isOn { await readKey() } }
        .onReceive(NotificationCenter.default.publisher(for: LipSyncService.keyChanged)) { _ in
            if isOn { Task { await readKey() } }
        }
    }

    /// Only the newest read counts.
    private func readKey() async {
        probe += 1
        let mine = probe
        let state = await Task.detached { LipSyncService.keyState }.value
        guard mine == probe else { return }
        hasKey = state
    }
}

/// On a finished reel: it was asked for lip sync and did not get all of it.
struct LipSyncReportNotice: View {
    let report: LipSyncReport
    /// Names the version when the reel has several.
    var language: String?
    /// The reel is being made again.
    var retrying = false
    /// Another job of the project is running, so it cannot start now.
    var blocked = false
    /// Makes the reel again; nil when this page cannot.
    var retry: (() -> Void)?

    var body: some View {
        if let warning = report.warning {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                HStack(spacing: Theme.spaceS) {
                    Label(language.map { "\($0): \(warning.prefix(1).lowercased() + warning.dropFirst())" } ?? warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(.orange).lineLimit(1)
                    Spacer(minLength: 0)
                    if retrying {
                        HStack(spacing: Theme.spaceXS) {
                            ProgressView().controlSize(.small)
                            Text("Making it again…").font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).fixedSize()
                    } else {
                        switch report.remedy ?? .settings {
                        case .settings:
                            LipSyncSettingsButton(title: "Settings…")
                                .controlSize(.small).lineLimit(1).fixedSize()
                                .help("The Sync Labs key and model, in Settings › AI › Lip Sync")
                        case .retry:
                            if let retry {
                                Button("Try Again", action: retry)
                                    .controlSize(.small).lineLimit(1).fixedSize()
                                    .disabled(blocked)
                                    .help(blocked ? "Another job in this project is running. Try again when it is done."
                                          : "Make this version again as a new reel. Clips already lip-synced are reused; the others are paid to Sync Labs.")
                            }
                        case .nothing:
                            EmptyView()
                        }
                    }
                }
                if let reason = report.reason {
                    Text(reason).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// The "no Sync Labs key" alert for a Generate asked from one of `panels`
/// (part of `unreviewedTranscriptAlert`, so every generate page has it).
struct LipSyncKeyAlert: ViewModifier {
    @Environment(AppStore.self) private var store
    @Environment(\.workspacePageVisible) private var pageVisible
    let panels: Set<GeneratePanel>

    private var prompt: LipSyncKeyPrompt? {
        guard pageVisible, let prompt = store.lipSyncKeyPrompt, panels.contains(prompt.panel),
              prompt.isCurrent(in: store) else { return nil }
        return prompt
    }

    func body(content: Content) -> some View {
        // On a view of its own, as the review alert is.
        content.background {
            Color.clear
                .alert("Lip sync needs a Sync Labs key",
                       isPresented: Binding(get: { prompt != nil }, set: { if !$0, prompt != nil { store.lipSyncKeyPrompt = nil } }),
                       presenting: prompt) { prompt in
                    LipSyncSettingsButton(title: "Add Key…")
                    Button("Generate Anyway") { store.proceedWithoutLipSyncKey(prompt) }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("This Mac has no key, so the dub would be made without lip sync, except for clips your team already synced. Add the key in Settings, then press Generate again.")
                }
        }
    }
}
