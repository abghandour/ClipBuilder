import SwiftUI

/// Dub on: the voice engine, every language Generate makes (a multi-select
/// menu), and each language's voice readiness. The Builder's single dub keeps
/// `DubLanguagePicker`. docs/Talking-Head-Plan.md, phase 2a.
struct DubLanguagesPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openURL) private var openURL
    @Environment(\.settingsKeptAsGiven) private var keptAsGiven
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.settingsLabelWidth) private var labelWidth
    @AppStorage("settings.selectedTab") private var settingsTab = "profile"
    @Binding var languages: [String]
    /// "project" follows the project's dub languages
    /// (docs/Dub-Project-Languages-Plan.md); nil is the fixed `languages`.
    /// No binding hides the Project's languages item.
    var from: Binding<String?>? = nil
    /// The run's spoken language, left out of the project's languages.
    var spoken: [String] = []
    /// Mac and Siri: every installed voice. ElevenLabs: the account's voices,
    /// matched to a language per row.
    @State private var installed: [DubSynthesizer.Voice]?
    @State private var elevenLabs: [ElevenLabsVoice]?
    @State private var siriSetupLanguage: SetupLanguage?
    @State private var connectionError: String?
    @State private var missingKey = false
    @State private var reloadID = 0
    @State private var refreshVoices = false
    @State private var refreshing = false
    /// Choosing Siri checks whether its voices are set up; cancelled when the
    /// engine changes again so the setup sheet never opens over another one.
    @State private var siriCheck: Task<Void, Never>?

    private struct SetupLanguage: Identifiable { var code: String; var id: String { code } }

    private var followsProject: Bool { LanguageTarget.followsProject(from?.wrappedValue) }

    /// The project's dub languages as a run would make them.
    private var projectList: [String] {
        LanguageTarget.runDubLanguages(from: LanguageTarget.fromProject, fixed: [], project: store.projectLanguages,
                                       spoken: spoken)
    }

    private var fixedSelection: [String] {
        let list = LanguageTarget.cleaned(languages)
        return list.isEmpty ? [DubLanguageChoices.defaultLanguage] : list
    }

    /// The languages Generate makes: the project's (possibly none) or the fixed list.
    private var selected: [String] { followsProject ? projectList : fixedSelection }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The voice engine is the app's, not a recipe's: not in the recipe editor.
            if !keptAsGiven {
                SettingsRow("Voices") {
                    Picker("Voices", selection: Binding(get: { store.dubEngine }, set: { choose($0) })) {
                        ForEach(DubVoiceEngine.allCases, id: \.self) { engine in
                            Text(engine.title).lineLimit(1).fixedSize().tag(engine)
                        }
                    }
                }
            }
            SettingsRow("Languages") {
                languageMenu
            }
            if followsProject, selected.isEmpty {
                NoProjectDubLanguagesNotice()
                    .padding(.leading, controlColumn)
            } else if keptAsGiven {
                // Which voices this Mac has is not the recipe's business.
                EmptyView()
            } else if installed == nil, elevenLabs == nil, connectionError == nil {
                Text("Loading \(store.dubEngine.title.lowercased())…").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.leading, controlColumn)
            } else {
                ForEach(selected, id: \.self) { code in
                    statusRow(code: code, count: voiceCount(code))
                }
                if store.dubEngine == .elevenLabs { elevenLabsActions.padding(.leading, controlColumn) }
            }
        }
        .task(id: ReloadKey(engine: store.dubEngine, revision: reloadID)) { await reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reloadID += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: ElevenLabsVoices.settingsChanged)) { _ in
            if store.dubEngine == .elevenLabs { reloadID += 1 }
        }
        .onDisappear { siriCheck?.cancel() }
        .sheet(item: $siriSetupLanguage, onDismiss: { reloadID += 1 }) { item in
            SiriDubSetupSheet(language: item.code)
        }
    }

    // MARK: Languages

    private var choices: [String] {
        let voices = installed ?? elevenLabs.map { ElevenLabsVoices.voices(from: $0, language: selected.first ?? DubLanguageChoices.defaultLanguage) } ?? []
        return LanguageTarget.menuChoices(project: store.projectLanguages.dub,
                                          offered: DubLanguageChoices.languages(voices: voices, engine: store.dubEngine),
                                          selected: selected)
    }

    private var menuTitle: String {
        if followsProject { return "Project's languages" }
        let names = selected.map(DubLanguageChoices.languageName)
        return names.count > 2 ? "\(names[0]) + \(names.count - 1) more" : names.joined(separator: ", ")
    }

    private var languageMenu: some View {
        Menu {
            if from != nil {
                Toggle(isOn: Binding(get: { followsProject }, set: { on in
                    if on { useProjectLanguages() } else { useFixed(projectList) }
                })) {
                    Text("Project's languages")
                    Text(projectList.isEmpty ? "None set" : projectList.map(DubLanguageChoices.languageName).joined(separator: ", "))
                }
                Divider()
            }
            ForEach(choices, id: \.self) { code in
                Toggle(DubLanguageChoices.name(code), isOn: Binding(get: {
                    !followsProject && selected.contains { LanguageTarget.sameCode($0, code) }
                }, set: { on in
                    toggle(code, on: on)
                }))
                // The last language stays: Dub off is the switch's job.
                .disabled(!followsProject && selected.count == 1 && LanguageTarget.sameCode(selected[0], code))
            }
            // Not from the recipe editor: a second sheet cannot open over it.
            if !keptAsGiven {
                Divider()
                if store.activeProject != nil, !store.isHomeProject {
                    Button("Edit project languages…") { store.languageEditorProject = store.activeProject }
                } else {
                    Button("Edit profile dub languages…") {
                        settingsTab = "profile"
                        openSettings()
                    }
                }
            }
        } label: {
            Text(menuTitle).lineLimit(1).fixedSize()
        }
        .fixedSize()
        .help("Generate makes the original and one dubbed video per language")
    }

    /// Picking one language while following the project starts a fixed
    /// list from the project's, with that language ticked or unticked; a
    /// project with none gives the ticked language alone.
    private func toggle(_ code: String, on: Bool) {
        let start = LanguageTarget.pickerToggleStart(followsProject: followsProject, projectList: projectList, fixed: selected)
        guard let list = LanguageTarget.toggling(code, on: on, in: start) else { return }
        useFixed(list)
    }

    private func useFixed(_ list: [String]) {
        from?.wrappedValue = nil
        let list = LanguageTarget.cleaned(list)
        languages = list.isEmpty ? fixedSelection : list
    }

    /// The stored list becomes a snapshot of the project's, for older builds.
    private func useProjectLanguages() {
        from?.wrappedValue = LanguageTarget.fromProject
        if !projectList.isEmpty { languages = projectList }
    }

    // MARK: Readiness

    private var controlColumn: CGFloat { labelWidth + Theme.spaceM }

    private func voiceCount(_ code: String) -> Int {
        if let elevenLabs { return ElevenLabsVoices.voices(from: elevenLabs, language: code).count }
        return (installed ?? []).filter { DubLanguageChoices.matches($0.language, requested: code) }.count
    }

    private func statusRow(code: String, count: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spaceM) {
                statusText(code: code, count: count).lineLimit(1).fixedSize()
                siriAction(code: code, count: count)
            }
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                statusText(code: code, count: count).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                siriAction(code: code, count: count)
            }
        }
        .padding(.leading, controlColumn)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusText(code: String, count: Int) -> some View {
        let failed = store.dubEngine == .elevenLabs && connectionError != nil
        let text = "\(DubLanguageChoices.languageName(code)): " + caption(code: code, count: count)
        return Text(text)
            .font(.caption.monospacedDigit())
            .foregroundStyle(failed || count == 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .help(text)
    }

    @ViewBuilder private func siriAction(code: String, count: Int) -> some View {
        if store.dubEngine == .siri {
            Button(count == 0 ? "Set up…" : "Manage…") { siriSetupLanguage = SetupLanguage(code: code) }
                .controlSize(.small).lineLimit(1).fixedSize()
        }
    }

    @ViewBuilder private var elevenLabsActions: some View {
        HStack(spacing: Theme.spaceM) {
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
            }
        }
    }

    private func caption(code: String, count: Int) -> String {
        switch (store.dubEngine, count) {
        case (.mac, 0): "no voices installed (System Settings → Accessibility → Spoken Content)"
        case (.mac, _): "\(count) voices installed"
        case (.siri, 0): "Siri voices need a one-time setup"
        case (.siri, _): "\(count) Siri voices ready"
        case (.elevenLabs, _): connectionError ?? "\(count) ElevenLabs \(count == 1 ? "voice" : "voices")"
        }
    }

    // MARK: Loading

    private func choose(_ engine: DubVoiceEngine) {
        siriCheck?.cancel()
        siriCheck = nil
        store.dubEngine = engine
        installed = nil
        elevenLabs = nil
        guard engine == .siri else { return }
        let codes = selected
        guard !codes.isEmpty else { return }
        siriCheck = Task {
            for code in codes {
                let ready = await SiriDubVoices.readyVoices(language: code)
                guard !Task.isCancelled, store.dubEngine == .siri else { return }
                if ready.isEmpty {
                    siriSetupLanguage = SetupLanguage(code: code)
                    return
                }
            }
        }
    }

    private func reload() async {
        let engine = store.dubEngine
        let refresh = refreshVoices
        refreshVoices = false
        refreshing = refresh && (installed != nil || elevenLabs != nil)
        if !refreshing { installed = nil; elevenLabs = nil }
        defer { if !Task.isCancelled { refreshing = false } }
        connectionError = nil
        missingKey = false
        if engine == .elevenLabs {
            do {
                let cached = try await (refresh ? ElevenLabsVoiceCache.shared.refresh() : ElevenLabsVoiceCache.shared.voices())
                try Task.checkCancellation()
                installed = nil
                elevenLabs = cached
            } catch {
                guard !Task.isCancelled else { return }
                connectionError = error.logged()
                switch error as? ElevenLabsError {
                case .invalidKey?, .keyRejected?: missingKey = true
                default: missingKey = false
                }
                elevenLabs = []
            }
        } else {
            let loaded = await DubLanguageChoices.voices(engine: engine)
            guard !Task.isCancelled else { return }
            elevenLabs = nil
            installed = loaded
        }
    }

    private struct ReloadKey: Equatable {
        var engine: DubVoiceEngine
        var revision: Int
    }
}

/// Dub on, following the project, and the project (and profile) dub into
/// nothing: Generate makes the original only. A button opens the project's
/// languages, or the profile's for the home project.
struct NoProjectDubLanguagesNotice: View {
    @Environment(AppStore.self) private var store
    @Environment(\.settingsKeptAsGiven) private var keptAsGiven
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settings.selectedTab") private var settingsTab = "profile"

    var body: some View {
        // Stacked, not ViewThatFits: the notice sits in pages that stay alive while hidden.
        VStack(alignment: .leading, spacing: Theme.spaceXS) { message; if !keptAsGiven { button } }
    }

    private var message: some View {
        Text("This project has no dub languages, so only the original is made.")
            .font(.caption).foregroundStyle(.orange).lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var button: some View {
        Button(store.activeProject != nil && !store.isHomeProject ? "Project Languages…" : "Profile Dub Languages…") {
            if let project = store.activeProject, !store.isHomeProject {
                store.languageEditorProject = project
            } else {
                settingsTab = "profile"
                openSettings()
            }
        }
        .controlSize(.small).lineLimit(1).fixedSize()
        .help("Choose the languages this project dubs into")
    }
}
