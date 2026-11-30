import SwiftUI

struct DubLanguagePicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.settingsLabelWidth) private var labelWidth
    @AppStorage("settings.selectedTab") private var settingsTab = "profile"
    @Binding var language: String?
    @State private var voices: [DubSynthesizer.Voice]?
    @State private var showSetup = false
    @State private var connectionError: String?
    @State private var missingKey = false
    @State private var reloadID = 0
    @State private var refreshVoices = false
    /// The last load was an explicit refresh, so the caption confirms it.
    @State private var refreshed = false
    /// An explicit refresh is running; the list stays up and the button says so.
    @State private var refreshing = false

    private var selectedLanguage: String { language ?? DubLanguageChoices.defaultLanguage }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsRow("Voices") {
                Picker("Voices", selection: Binding(get: { store.dubEngine }, set: { choose($0) })) {
                    ForEach(DubVoiceEngine.allCases, id: \.self) { engine in
                        Text(engine.title).lineLimit(1).fixedSize().tag(engine)
                    }
                }
            }
            SettingsRow("Language") {
                Picker("Language", selection: Binding(get: { selectedLanguage }, set: { language = $0 })) {
                    ForEach(DubLanguageChoices.languages(voices: voices ?? [], selected: language,
                                                        engine: store.dubEngine), id: \.self) { code in
                        Text(DubLanguageChoices.name(code)).lineLimit(1).fixedSize().tag(code)
                    }
                }
            }
            if let voices {
                let count = voices.filter { DubLanguageChoices.matches($0.language, requested: selectedLanguage) }.count
                statusRow(count: count)
            } else {
                Text("Loading \(store.dubEngine.title.lowercased())…").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.leading, controlColumn)
            }
        }
        .task(id: ReloadKey(engine: store.dubEngine, language: selectedLanguage, revision: reloadID)) { await reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reloadID += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: ElevenLabsVoices.settingsChanged)) { _ in
            if store.dubEngine == .elevenLabs { reloadID += 1 }
        }
        .sheet(isPresented: $showSetup, onDismiss: { reloadID += 1 }) {
            SiriDubSetupSheet(language: selectedLanguage)
        }
    }

    /// Where the rows above start their controls, so the status sits under
    /// the pickers and not under their labels.
    private var controlColumn: CGFloat { labelWidth + Theme.spaceM }

    /// What the chosen engine has for the language, and what can be done about
    /// it: on one line, or the actions under the text in a narrow pane.
    private func statusRow(count: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spaceM) {
                statusText(count: count).lineLimit(1).fixedSize()
                statusActions(count: count)
            }
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                statusText(count: count).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: Theme.spaceM) { statusActions(count: count) }
            }
        }
        .padding(.leading, controlColumn)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusText(count: Int) -> some View {
        let failed = store.dubEngine == .elevenLabs && connectionError != nil
        return Text(caption(count: count))
            .font(.caption.monospacedDigit())
            .foregroundStyle(failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .help(caption(count: count))
    }

    @ViewBuilder private func statusActions(count: Int) -> some View {
        switch store.dubEngine {
        case .mac:
            EmptyView()
        case .siri:
            Button(count == 0 ? "Set up…" : "Manage…") { showSetup = true }
                .controlSize(.small).lineLimit(1).fixedSize()
        case .elevenLabs:
            if missingKey {
                Button("Open Settings…") {
                    settingsTab = "ai"
                    openSettings()
                }
                .controlSize(.small).lineLimit(1).fixedSize()
            } else {
                Button {
                    refreshVoices = true
                    reloadID += 1
                } label: {
                    Label(refreshing ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
                        .lineLimit(1).fixedSize()
                }
                .controlSize(.small)
                .disabled(refreshing)
                .accessibilityLabel("Refresh voices")
                .help("Read the voice list from ElevenLabs again, after adding or cloning a voice there")
                Button("View voices") { openURL(ElevenLabsVoices.manageURL) }
                    .buttonStyle(.link).font(.caption).lineLimit(1).fixedSize()
                    .help("Open your voices at elevenlabs.io, where voices are added and cloned")
            }
        }
    }

    private func caption(count: Int) -> String {
        switch (store.dubEngine, count) {
        case (.mac, 0): "Install voices in System Settings → Accessibility → Spoken Content"
        case (.mac, _): "\(count) voices installed"
        case (.siri, 0): "Siri voices need a one-time setup for \(DubLanguageChoices.name(selectedLanguage))"
        case (.siri, _): "\(count) Siri voices ready"
        case (.elevenLabs, _):
            connectionError ?? "\(count) ElevenLabs \(count == 1 ? "voice" : "voices")" + (refreshed ? ", just updated" : "")
        }
    }

    /// Switching to Siri opens the setup sheet when no voice is ready yet.
    private func choose(_ engine: DubVoiceEngine) {
        store.dubEngine = engine
        voices = nil
        guard engine == .siri else { return }
        let code = selectedLanguage
        Task {
            if await SiriDubVoices.readyVoices(language: code).isEmpty { showSetup = true }
        }
    }

    private func reload() async {
        let engine = store.dubEngine
        let language = selectedLanguage
        let refresh = refreshVoices
        refreshVoices = false
        refreshed = false
        // A refresh keeps the list it is replacing on screen.
        refreshing = refresh && voices != nil
        if !refreshing { voices = nil }
        defer { if !Task.isCancelled { refreshing = false } }
        connectionError = nil
        missingKey = false
        if engine == .elevenLabs {
            do {
                let cached = try await (refresh ? ElevenLabsVoiceCache.shared.refresh() : ElevenLabsVoiceCache.shared.voices())
                try Task.checkCancellation()
                voices = ElevenLabsVoices.voices(from: cached, language: language)
                refreshed = refresh
            } catch {
                guard !Task.isCancelled else { return }
                connectionError = error.logged()
                switch error as? ElevenLabsError {
                case .invalidKey?, .keyRejected?: missingKey = true
                default: missingKey = false
                }
                voices = []
            }
        } else {
            let loaded = await DubLanguageChoices.voices(engine: engine)
            guard !Task.isCancelled else { return }
            voices = loaded
        }
    }

    private struct ReloadKey: Equatable {
        var engine: DubVoiceEngine
        var language: String
        var revision: Int
    }
}
