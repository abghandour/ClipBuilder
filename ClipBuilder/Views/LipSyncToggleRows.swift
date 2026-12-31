import SwiftUI

/// Under Dub in the Audio panel (Express, the full wizard and the recipe
/// editor): the recording's own room under the dub.
struct DubRoomSoundRow: View {
    @Binding var isOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsRow("Keep room sound") {
                Toggle("Keep room sound", isOn: $isOn).labelsHidden()
            }
            Text("Takes the voices out of the recording and plays the rest under the dub, so it is not silent behind the words. Free, on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Under Dub in the Audio panel: how Eleven v4 says the lines (`DubDelivery`).
struct DubDeliveryRows: View {
    @Environment(AppStore.self) private var store
    @Binding var context: Bool
    @Binding var expressive: Bool

    var body: some View {
        let available = store.dubTakesDelivery
        VStack(alignment: .leading, spacing: 6) {
            row("Match the conversation", $context, available: available)
            note("ElevenLabs hears the lines before and after each one, so it answers them instead of reading them alone.")
            row("Expressive voices", $expressive, available: available).padding(.top, 8)
            note("The AI adds a laugh, a sigh or a tone where the words call for it. Never shown in captions.")
            note(available ? "Changing either makes the lines it touches again, for ElevenLabs credits. The voices you already have are kept, so going back is free."
                 : "Both need ElevenLabs voices with the Eleven v4 model, chosen in Settings > AI. Until then dubs are said plainly.")
        }
    }

    private func row(_ title: String, _ isOn: Binding<Bool>, available: Bool) -> some View {
        SettingsRow(title) {
            // One left on by a recipe can still be switched off.
            Toggle(title, isOn: isOn).labelsHidden().disabled(!available && !isOn.wrappedValue)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Under Dub in the Audio panel (Express and the full wizard): re-time the
/// speakers' mouths to the dub after the render. Paid and remote, so the
/// row says what it costs and is disabled until a Sync Labs key is saved.
struct LipSyncToggleRows: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.settingsKeptAsGiven) private var keptAsGiven
    @AppStorage("settings.selectedTab") private var settingsTab = "profile"
    @AppStorage(AISettingsPane.storageKey) private var aiPane = AISettingsPane.routing.rawValue
    @Binding var isOn: Bool
    @State private var hasKey: Bool?
    @State private var probe = 0

    private var model: LipSync.Model { LipSync.model(store.settings.ai.lipSync?.model) }

    private var modelBinding: Binding<LipSync.Model> {
        Binding(get: { model }, set: {
            guard $0 != model else { return }
            var settings = store.settings.ai.lipSync ?? LipSyncSettings()
            settings.model = $0.rawValue
            store.settings.ai.lipSync = settings
            // The render reads the model from disk, off the main actor.
            store.saveSettings()
        })
    }

    private var caption: String {
        if hasKey == false { return "Needs a Sync Labs key. Lip sync is a paid service from sync.so." }
        return isOn
            ? "Before the render each dubbed clip of the recording goes to Sync Labs, which redraws the mouths to the dub: \(LipSync.rateLabel(model)) with \(model.label). A clip is paid for once: later reels reuse it while the clip and its lines stay the same. If it fails, you keep the reel without it."
            : "Redraws the speakers' mouths to match the dub. Paid: \(LipSync.rateLabel(model)) of reel with \(model.label)."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsRow("Lip sync") {
                HStack(spacing: 8) {
                    // The same app-wide choice as Settings > AI > Lip Sync.
                    if hasKey != false {
                        Picker("Model", selection: modelBinding) {
                            ForEach(LipSync.Model.allCases) { model in
                                Text(model.label).tag(model)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu)
                        .lineLimit(1).fixedSize()
                        .help(model.detail)
                    }
                    Toggle("Lip sync", isOn: Binding(get: { isOn && hasKey != false }, set: { isOn = $0 }))
                        .labelsHidden()
                        .disabled(hasKey == false)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(caption)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if hasKey == false {
                    Button("Open Settings…") {
                        settingsTab = "ai"
                        aiPane = AISettingsPane.lipSync.rawValue
                        openSettings()
                    }
                    .controlSize(.small).lineLimit(1).fixedSize()
                }
            }
        }
        // Shown off without a key, so stored off: a key added later must not
        // switch a paid step back on by itself. Also when a preset turns it
        // on while there is no key.
        .onChange(of: hasKey) { storeOffWithoutKey() }
        .onChange(of: isOn) { storeOffWithoutKey() }
        // Checked again when the app comes forward: the key is added in Settings.
        .task(id: scenePhase) { await readKey() }
        .onReceive(NotificationCenter.default.publisher(for: LipSyncService.keyChanged)) { _ in
            Task { await readKey() }
        }
    }

    private func storeOffWithoutKey() {
        if !keptAsGiven, hasKey == false, isOn { isOn = false }
    }

    /// Only the newest read counts, and a keychain that could not be read
    /// (nil) is not "no key": the choice is kept.
    private func readKey() async {
        probe += 1
        let mine = probe
        let state = await Task.detached { LipSyncService.keyState }.value
        guard mine == probe else { return }
        hasKey = state
    }
}
