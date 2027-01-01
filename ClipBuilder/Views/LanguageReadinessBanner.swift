import SwiftUI
import Translation

struct LanguageReadinessBanner: View {
    @Environment(AppStore.self) private var store
    @Environment(\.workspacePageVisible) private var pageVisible
    @AppStorage("languageNotice.hidden") private var dismissed = ""
    @State private var mounted = false
    @State private var configuration: TranslationSession.Configuration?
    @State private var installing: LanguageAsset?
    @State private var generation = 0
    @State private var projectID: Int64?
    @State private var workID: UUID?
    @State private var requestID: UUID?

    var body: some View {
        if store.activeProject != nil {
            // What is wrong, with the button that fixes it. Nothing wrong
            // takes no room, but the row stays: translations install from it.
            VStack(spacing: 0) {
                Color.clear.frame(height: 0)
                if let message, dismissed != dismissal(message) {
                    HStack(spacing: Theme.spaceM) {
                        Label(message, systemImage: "exclamationmark.triangle").lineLimit(2).help(message)
                            .symbolRenderingMode(.multicolor)
                        LanguageReadinessFixes()
                        Button("Hide", systemImage: "xmark") { dismissed = dismissal(message) }
                            .labelStyle(.iconOnly).buttonStyle(.borderlessHover)
                            .help("Hide this until something else is missing")
                        Spacer(minLength: 0)
                    }
                    .font(.callout)
                    .controlSize(.small)
                    .padding(.horizontal, Theme.spaceM).padding(.vertical, Theme.spaceS)
                    .background(.bar)
                }
            }
            .onAppear { mounted = true; startNext() }
            .onChange(of: pageVisible) { _, visible in
                if visible { startNext() } else { cancel(requeue: true) }
            }
            .onChange(of: store.languageTranslationInstall?.pending, initial: true) { _, _ in startNext() }
            .onChange(of: store.languageTranslationInstall?.id) { _, id in
                if id != workID { cancel(requeue: false); startNext() }
            }
            .onChange(of: store.activeProjectID) { _, _ in cancel(requeue: false) }
            .onChange(of: store.profileGeneration) { _, _ in cancel(requeue: false) }
            .onReceive(NotificationCenter.default.publisher(for: ElevenLabsVoices.settingsChanged)) { _ in
                Task { await store.refreshLanguageReadiness() }
            }
            .translationTask(configuration) { session in
                guard let asset = installing, let capturedRequest = requestID else { return }
                let capturedGeneration = generation
                let capturedProject = projectID
                let capturedWork = workID
                var failure: String?
                do {
                    try await session.prepareTranslation()
                    try Task.checkCancellation()
                } catch { failure = "\(asset.title): \(error.userMessage)" }
                guard capturedGeneration == store.profileGeneration, capturedProject == store.activeProjectID,
                      capturedWork == store.languageTranslationInstall?.id, capturedRequest == requestID else { return }
                store.languageTranslationInstall?.current = nil
                store.languageTranslationInstall?.failure = failure
                if let failure { store.appendLog(\.analysisLog, [failure]) }
                installing = nil
                requestID = nil
                configuration = nil
                await store.refreshLanguageReadiness()
                Task { startNext() }
            }
            .onDisappear { mounted = false; cancel(requeue: true) }
        }
    }

    /// Nil while the languages are still being checked, and when all is well.
    private var message: String? {
        guard store.activeProjectID.flatMap({ store.projectLanguageAssets[$0] }) != nil else { return nil }
        return LanguageReadiness.summary(store.languageAssets)
    }

    private func dismissal(_ message: String) -> String { "\(store.activeProjectID ?? 0) \(message)" }

    private func startNext() {
        guard mounted, pageVisible, installing == nil, var work = store.languageTranslationInstall, work.failure == nil,
              work.current == nil, !work.pending.isEmpty,
              work.projectID == store.activeProjectID, work.generation == store.profileGeneration else { return }
        let asset = work.pending.removeFirst()
        let pair = asset.language.components(separatedBy: "→")
        guard pair.count == 2 else { return }
        generation = work.generation
        projectID = work.projectID
        workID = work.id
        requestID = UUID()
        installing = asset
        work.current = asset
        store.languageTranslationInstall = work
        configuration = TranslationSession.Configuration(source: Locale.Language(identifier: pair[0]), target: Locale.Language(identifier: pair[1]))
    }

    private func cancel(requeue: Bool) {
        if requeue, let asset = installing, store.languageTranslationInstall?.id == workID {
            store.languageTranslationInstall?.pending.insert(asset, at: 0)
            store.languageTranslationInstall?.current = nil
        }
        requestID = nil
        installing = nil
        configuration = nil
        workID = nil
    }
}

/// The project's languages, in the Sources toolbar.
struct LanguageReadinessControls: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if let project = store.activeProject {
            Button { store.languageEditorProject = project } label: {
                ToolbarBubbleLabel(text: "Languages…", systemImage: "globe")
            }
            .help("Choose the project's caption, translation and dub languages")
        }
    }
}

/// The buttons that fix what the banner says is missing.
struct LanguageReadinessFixes: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settings.selectedTab") private var settingsTab = "profile"
    /// Before anything opens: a sheet these are in closes first.
    var willStart: () -> Void = {}

    var body: some View {
        let missing = LanguageReadiness.missing(store.languageAssets)
        Group {
            if missing.contains(where: \.installable) {
                Button("Install") { willStart(); store.installLanguageAssets() }
                    .disabled(store.languageTranslationInstall?.current != nil
                              || store.jobs.running.contains { $0.kind == .languageAssets })
                    .help("Download what this Mac needs for these languages")
            }
            if missing.contains(where: { $0.kind == .dubVoice && $0.dubEngine == .elevenLabs }) {
                Button(missing.contains(where: \.missingElevenLabsKey) ? "Add Key…" : "Choose Voices…") {
                    willStart()
                    settingsTab = "ai"
                    openSettings()
                }
                .help("Your ElevenLabs key and voices, in Settings › AI")
            }
            if missing.contains(where: { $0.dubEngine != .elevenLabs && ($0.state == .unsupported || $0.kind == .dubVoice) }) {
                Button("Open System Settings") { openURL(SiriDubVoices.spokenContentSettingsURL) }
                    .help("Download voices in Spoken Content. Siri voices also need a Clip Builder Dub shortcut.")
            }
        }
        .lineLimit(1).fixedSize()
    }
}
