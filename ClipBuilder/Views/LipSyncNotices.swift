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
