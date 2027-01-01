import BugReporterKit
import SwiftUI

// THESIS: Project scope is the app's primary orientation; the old twelve-screen global sidebar is retired.
// OWN-WORLD: Native macOS split navigation, compact graphite surfaces, semantic color, and media-led rows.
// STORY: Pick a profile, enter one project, then move from sources through scenes and timelines to outputs.
// FIRST VIEWPORT: Profile and project switchers anchor the sidebar; the active project's working surface fills detail.
// FORM: User-pinned project workspace from docs/ui-projects/README.md; no generated seed applies.
// FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance

/// Cmd-Q: hold termination until the open timeline and project state are
/// in the database. The debounced autosave and the fire-and-forget state
/// writes would otherwise be lost with the process.
final class TerminationDelegate: NSObject, NSApplicationDelegate {
    weak var store: AppStore?

    func applicationDidFinishLaunching(_ notification: Notification) {
        BuildMarker.markDockIcon()
        Task { await StorageUse.leaveOutOfBackups(in: SettingsStore.cacheDirectory) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store, !store.hasFlushedForTermination else {
            BugReporter.markCleanExit()
            ProcessRunner.endAll()
            return .terminateNow
        }
        let work = store.workLostByQuitting
        if !work.isEmpty {
            let alert = NSAlert()
            // Reels on hold never end by themselves: there is nothing to wait for.
            let canWait = !store.runningWork.isEmpty
            alert.messageText = RunningWork.title(work, canWait: canWait)
            alert.informativeText = RunningWork.message(work, canWait: canWait)
            if canWait { alert.addButton(withTitle: "Quit When Done") }
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
            switch alert.runModal() {
            case .alertFirstButtonReturn where canWait:
                store.quitWhenDone()
                return .terminateCancel
            case canWait ? .alertThirdButtonReturn : .alertSecondButtonReturn: break
            default:
                store.stayOpen()
                return .terminateCancel
            }
        }
        // Deferring only works when `terminate` was reached from the event
        // loop (Cmd-Q). A caller inside a main-queue callout must flush first
        // and set `hasFlushedForTermination`, or the nested run loop below
        // never runs this task and the app hangs.
        Task { @MainActor in
            await store.flushForTermination()
            BugReporter.markCleanExit()
            ProcessRunner.endAll()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct ClipBuilderApp: App {
    @State private var store: AppStore
    @NSApplicationDelegateAdaptor(TerminationDelegate.self) private var terminationDelegate

    init() {
        // Tooltips (`.help`) appear after 300 ms instead of AppKit's default
        // second or more. `register` keeps a user override in the app domain.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 300])
#if PERFORMANCE_BASELINE
        let store = PerformanceBaseline.makeStore()
#else
        // The beta's first launch takes over the stable app's settings,
        // libraries and defaults before the store reads any of them.
        let imported = AppStore.importFromStableIfFirstLaunch()
        // Before any Sources table reads the stored column layout (review13
        // #8); once per launch, not in AnalyzeView.init (review14 #9).
        SourcesTableColumns.dropAbsurdStoredLayout()
        let store = AppStore()
        BugReporting.configureIfPossible(store: store)
        if let imported { store.presentChannelImport(imported) }
#endif
        _store = State(initialValue: store)
    }

    var body: some Scene {
        WindowGroup {
            if BugReporting.isTestHost {
                // The unit-test host only needs a process; the full window
                // tree has crashed under the test runner (SwiftUI executor
                // checks during hit-testing and alert bindings) and every
                // such crash is offered to the user as a real app crash.
                Text("Clip Builder test host").padding()
            } else {
                MainWindowView()
                    .environment(store)
                    .onAppear { terminationDelegate.store = store }
#if PERFORMANCE_BASELINE
                    .task { await PerformanceBaseline.run(store: store) }
#endif
            }
        }
        .defaultSize(width: 1200, height: 780)
        .commands {
            // A blessed stable build names its release in the About box
            // ("Version 1.152 “Harbor” (154)"); otherwise the standard panel.
            CommandGroup(replacing: .appInfo) {
                Button("About \(AppChannel.current.displayName)") { showAboutPanel() }
            }
            // .appInfo placement silently drops the item on this macOS, so
            // the updater lives below Settings… in the app menu instead.
            CommandGroup(after: .appSettings) {
                Button("Check for Updates…") {
                    store.checkForUpdates()
                }
                .disabled(store.isDownloadingUpdate)
            }
            CommandGroup(after: .newItem) {
                Button("Scan Input Folder") {
                    store.scanSourceFolder()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            CommandGroup(after: .importExport) {
                Button("Import Resources…") {
                    store.chooseResourceBundleToImport()
                }
                Button("Export Resources…") {
                    store.showResourceExport = true
                }
            }
            // Project-centered navigation: scoped production screens followed by
            // three profile-wide Studio screens.
            CommandGroup(after: .sidebar) {
                Divider()
                ForEach(SidebarSection.visibleSections(social: store.socialMenu.sections)) { section in
                    if let shortcut = section.shortcut {
                        Button(section.menuTitle) { store.requestedSection = section }
                            .keyboardShortcut(shortcut, modifiers: .command)
                    } else {
                        Button(section.menuTitle) { store.requestedSection = section }
                    }
                }
                Divider()
                Button("Switch Project…") { store.showProjectsHome() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Previous Project") { store.cycleProject(offset: -1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Button("Next Project") { store.cycleProject(offset: 1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Divider()
                Button("Previous Timeline") { store.cycleTimeline(offset: -1) }
                    .keyboardShortcut("[", modifiers: [.command, .option])
                    .disabled(store.openTimelineID == nil)
                Button("Next Timeline") { store.cycleTimeline(offset: 1) }
                    .keyboardShortcut("]", modifiers: [.command, .option])
                    .disabled(store.openTimelineID == nil)
                Divider()
                Button("Ask AI…") { store.assistant.openRequest = UUID() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
            }
            if BugReporting.isConfigured {
                BugReporterCommands()
            } else {
                CommandGroup(replacing: .help) {
                    Button("Report a Bug…") { BugReporting.presentReport() }
                        .keyboardShortcut("b", modifiers: [.command, .shift])
                    Button("My Reports…") { MyReportsWindowPresenter.show() }
                }
            }
            CommandGroup(before: .help) {
                Button("Set Up Clip Builder…") { store.showSetup = true }
                Button("Training Guide") {
                    store.showTrainingGuide = true
                }
                Button(AppChannel.current == .beta ? "Download the Stable App…" : "Try the Beta…") {
                    NSWorkspace.shared.open(UpdateService.releasesPage)
                }
            }
        }

        Settings {
            SettingsView()
                .environment(store)
        }
    }
}

/// The standard About panel, with the release name in its version line when
/// this is a blessed stable build.
@MainActor private func showAboutPanel() {
    var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    if let named = ReleaseName.aboutVersion(version: version, name: ReleaseName.current) {
        options[.applicationVersion] = named
    }
    NSApp.activate()
    NSApp.orderFrontStandardAboutPanel(options: options)
}

/// The visible project and Studio destinations use a compact ⌘1–⌘8 order.
/// Legacy cases remain as internal routing aliases so existing
/// handoffs can open their new consolidated destination.
enum SidebarSection: String, CaseIterable, Identifiable {
    case projects
    case sources
    case timelines
    case outputs
    case resources
    case analyze
    case scenes
    case people
    case music
    case fonts
    case images
    case text               // Captions, Name tags, Overlays and Named styles: one Text Looks studio
    case overlays           // legacy aliases: open Text on that tab
    case captions
    case tags
    case effects
    case looks
    case screenCrops
    case bumpers
    /// Video recipes: saved wizard settings shown as posters.
    case recipes
    case wizard
    case wizardMini
    case learned
    case builder
    case library
    case instagram          // Instagram → Posts (raw value kept for handoffs)
    case instagramReports
    case schedule           // legacy: Schedule before it was split by platform
    case instagramSchedule  // posts waiting for their time
    case youTubePosts
    case youTubeReports
    case youTubeSchedule
    case socialReport       // every connected account together

    var id: String { rawValue }

    /// People sit with the project: a project's People screen shows only
    /// people with footage in it (identities stay profile-wide).
    static let projectSections: [SidebarSection] = [.sources, .scenes, .wizard, .timelines, .outputs, .people]
    /// The profile's libraries, as the View menu lists them. The sidebar
    /// shows Recipes, Look and Files (`ResourceGroup`), whose pages are tabs.
    /// AI Lessons is beside Taste in Settings.
    static let resourceSections: [SidebarSection] = [
        .recipes,
        .text, .screenCrops, .looks, .effects,
        .images, .music, .bumpers,
    ]
    /// `social` is what `SocialMenu` lists for the open profile.
    static func visibleSections(social: [SidebarSection]) -> [SidebarSection] {
        projectSections + social + resourceSections
    }

    /// Project/studio shortcuts use ⌘1–⌘8; Bumpers uses the remaining ⌘9.
    private var shortcutDigit: Character? {
        switch self {
        case .bumpers: return "9"
        case .sources: return "1"
        case .scenes: return "2"
        case .wizard: return "3"
        case .timelines: return "4"
        case .outputs: return "5"
        case .people: return "6"
        case .instagram: return "7"
        case .instagramReports: return "8"
        case .projects, .analyze, .builder, .library, .resources, .learned, .wizardMini, .schedule,
             .instagramSchedule, .youTubePosts, .youTubeReports, .youTubeSchedule, .socialReport,
             .music, .fonts, .images, .text, .overlays, .captions, .tags, .effects, .looks, .screenCrops, .recipes: return nil
        }
    }

    var shortcut: KeyEquivalent? {
        shortcutDigit.map { KeyEquivalent($0) }
    }

    /// "⌘1"-style badge for the sidebar row.
    var shortcutLabel: String? {
        shortcutDigit.map { "⌘\($0)" }
    }

    var title: String {
        switch self {
        case .projects: return "All Projects"
        case .sources, .analyze: return "Sources"
        case .scenes: return "Scenes"
        case .people: return "People"
        case .timelines, .builder: return "Timelines"
        case .outputs, .library: return "Exports"
        case .learned: return "AI Lessons"
        case .wizard: return "AI Wizard"
        case .wizardMini: return "AI Wizard Express"
        case .instagram, .youTubePosts: return "Posts"
        case .instagramReports, .youTubeReports: return "Reports"
        case .schedule, .instagramSchedule, .youTubeSchedule: return "Schedule"
        case .socialReport: return "Social Report"
        case .resources: return "Resources"
        case .music: return AssetKind.music.title
        case .fonts: return AssetKind.fonts.title
        case .images: return AssetKind.images.title
        case .text: return "Text"
        case .captions: return "Captions"
        case .tags: return "Name Tags"
        case .overlays: return "Overlays"
        case .effects: return "Transitions"
        case .looks: return "Effects"
        case .bumpers: return "Bumpers"
        case .screenCrops: return "Screen Layouts"
        case .recipes: return "Recipes"
        }
    }

    /// With the platform's name, where the sidebar's grouping is missing.
    var menuTitle: String { platform.map { "\($0.name) \(title)" } ?? title }

    var systemImage: String {
        switch self {
        case .projects: return "square.grid.2x2"
        case .sources, .analyze: return "film"
        case .scenes: return "square.grid.3x3"
        case .people: return "person.2"
        case .timelines, .builder: return "timeline.selection"
        case .outputs, .library: return "tray.and.arrow.up"
        case .learned: return "graduationcap"
        case .wizard: return "wand.and.stars"
        case .wizardMini: return "wand.and.stars.inverse"
        case .instagram, .youTubePosts: return "rectangle.stack"
        case .instagramReports, .youTubeReports: return "chart.bar.xaxis"
        case .schedule, .instagramSchedule, .youTubeSchedule: return "calendar.badge.clock"
        case .socialReport: return "chart.pie"
        case .resources: return "line.3.horizontal"
        case .music: return AssetKind.music.systemImage
        case .fonts: return AssetKind.fonts.systemImage
        case .images: return AssetKind.images.systemImage
        case .text: return "textformat"
        case .captions: return "captions.bubble"
        case .tags: return "tag"
        case .overlays: return "square.on.square"
        case .effects: return "arrow.left.arrow.right"
        case .looks: return "sparkles"
        case .bumpers: return "film.stack"
        case .screenCrops: return "aspectratio"
        case .recipes: return "rectangle.portrait.on.rectangle.portrait.angled"
        }
    }

    var projectDestination: SidebarSection {
        switch self {
        case .projects: .projects
        case .sources, .analyze: .sources
        case .scenes: .scenes
        case .timelines, .builder: .timelines
        case .learned: .learned
        case .wizard, .wizardMini: .wizard
        case .outputs, .library: .outputs
        case .people: .people
        case .instagram: .instagram
        case .instagramReports: .instagramReports
        case .schedule, .instagramSchedule: .instagramSchedule
        case .youTubePosts: .youTubePosts
        case .youTubeReports: .youTubeReports
        case .youTubeSchedule: .youTubeSchedule
        case .socialReport: .socialReport
        case .resources, .music: .music
        case .fonts: .text
        case .images: .images
        case .text, .captions, .tags, .overlays: .text
        case .effects: .effects
        case .looks: .looks
        case .bumpers: .bumpers
        case .screenCrops: .screenCrops
        case .recipes: .recipes
        }
    }

    var help: String {
        switch self {
        case .wizardMini: "Choose one analyzed video, review its footage, then set the look."
        case .text: "Captions, name tags, overlays, named text styles and the fonts library."
        case .schedule, .instagramSchedule, .youTubeSchedule: "Posts waiting for their time, from every profile."
        case .socialReport: "The numbers of every connected account together."
        default: title
        }
    }
}

/// Sidebar rows that hold several libraries, one tab each.
enum ResourceGroup: String, CaseIterable, Identifiable {
    case look, files

    var id: String { rawValue }
    var title: String { self == .look ? "Look" : "Files" }
    var systemImage: String { self == .look ? "paintpalette" : "folder" }
    var help: String { members.map(\.title).joined(separator: ", ") }
    var members: [SidebarSection] { self == .look ? [.text, .screenCrops, .looks, .effects] : [.images, .music, .bumpers] }

    static func containing(_ section: SidebarSection) -> ResourceGroup? {
        allCases.first { $0.members.contains(section.projectDestination) }
    }

    /// The tab the row opens: the one on screen, else the last one used.
    /// Only Text opens without a project.
    func member(selected: SidebarSection, last: String?, hasProject: Bool = true) -> SidebarSection {
        guard hasProject else { return members[0] }
        let shown = selected.projectDestination
        if members.contains(shown) { return shown }
        return last.flatMap(SidebarSection.init).flatMap { members.contains($0) ? $0 : nil } ?? members[0]
    }

    var lastKey: String { "sidebar.last.\(rawValue)" }
}

struct MainWindowView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @AppStorage("qa.toolbarButton") private var showsQAButton = BugReporting.qaButtonDefault
    @AppStorage(SettingsStore.dataFolderDefaultsKey) private var dataFolder = ""
    @State private var appeared = false
    @State private var checkedForCrashes = false

    var body: some View {
        @Bindable var store = store
        // The status bar is part of the layout, never an inset: split-view
        // panes ignore safe-area insets and were painting under it.
        VStack(spacing: 0) {
            workspace
            AppStatusBar()
        }
    }

    private var workspace: some View {
        @Bindable var store = store
        @Bindable var jobs = store.jobs
        return NavigationSplitView {
            ProjectSidebarView()
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 290)
        } detail: {
            ProjectWorkspaceDetail()
        }
        .bugReporterCrashPrompt()
        .onAppear {
            // AppStore.init already loads the library; do not refresh again here.
            guard !appeared else { return }
            appeared = true
            checkForCrashesWhenReady()
        }
        .onChange(of: store.currentError) { _, error in
            if error == nil { checkForCrashesWhenReady() }
        }
        .onChange(of: dataFolder) {
            store.diagnosticsDataFolder = BugReporting.homeRelative(SettingsStore.dataDirectory)
        }
        .task(id: store.profileGeneration) {
            _ = store.youTubeLibrary   // takes note of a connection that ended
            await store.youTube.refresh(profile: store.activeProfile.profileName)
        }
        .onChange(of: store.socialMenuNow, initial: true) { store.updateSocialMenu() }
        // With the generation: a switch between two ready profiles counts too.
        .onChange(of: store.isSocialMenuReady ? store.profileGeneration : nil) { store.updateSocialMenu() }
        .onChange(of: store.requestedSection) { _, requested in
            handleRequestedSection(requested)
        }
        .modifier(AutoTranslationRunner())
        .modifier(TranscriptionModelChoiceDialog())
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await store.refreshLanguageReadiness() }
        }
        .sheet(item: $store.languageEditorProject) { project in
            ProjectLanguagesSheet(project: project)
        }
        .sheet(item: $store.recipeEditor) { request in
            RecipeEditorSheet(request: request)
        }
        .onChange(of: jobReviewBlocked, initial: true) { _, blocked in
            store.jobs.presentationBlocked = blocked
        }
        .sheet(item: $jobs.presentedReview, onDismiss: store.jobs.reviewDidDismiss) { job in
            AppJobReviewSheet(job: job)
        }
        // Results first; a queued A/B comparison presents after it closes.
        .sheet(item: $store.wizardResults) { results in
            WizardResultsSheet(results: results)
        }
        .sheet(item: $store.pendingPodcastHighlights, onDismiss: store.podcastHighlightReviewDidDismiss) { request in
            PodcastHighlightReviewSheet(request: request)
        }
        .sheet(item: $store.pendingWizardSelectionReview, onDismiss: store.wizardSelectionReviewDidDismiss) { request in
            WizardSelectionReviewSheet(request: request)
                .environment(store)
        }
        .sheet(item: $store.pendingComparison) { batch in
            ComparisonSheet(batch: batch)
        }
        .sheet(item: $store.pendingAnalysisDuplicate, onDismiss: store.analysisDuplicateDidDismiss) { prompt in
            AnalysisDuplicateSheet(prompt: prompt)
        }
        .sheet(item: $store.pendingPeopleReview) { request in
            PersonReviewSheet(request: request)
        }
        // Presents after the people review closes when both are pending.
        .sheet(item: $store.pendingRenameReview) { request in
            RenameReviewSheet(request: request)
        }
        .modifier(ProjectNameQuestionAlert(store: store))
        .alert(store.currentNotice?.title ?? "", isPresented: Binding(
            get: { store.currentNotice != nil },
            set: { if !$0 { store.dismissCurrentNotice() } }
        ), presenting: store.currentNotice) { _ in
            Button("OK", role: .cancel) {}
        } message: { notice in
            Text(notice.message)
        }
        .alert("Error", isPresented: Binding(
            get: { store.currentError != nil },
            set: { if !$0 { store.dismissCurrentError() } }
        ), presenting: store.currentError) { error in
            // Signing in is the fix, so it leads and takes Return.
            if let provider = error.signInProvider {
                Button("Sign In to \(AICatalog.provider(provider)?.label ?? provider)…") {
                    store.openProviderSignIn(provider)
                }
                .keyboardShortcut(.defaultAction)
            }
            Button("OK", role: .cancel) {}
            Button("Copy Details") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(error.message, forType: .string)
            }
            Button("Report…") {
                BugReporting.presentReport(title: error.context, details: error.details)
            }
        } message: { error in
            Text(error.message)
        }
        // Join a Team (docs/Team-Join-Plan.md): from an invite link, the
        // title bar, the status bar or a recipe picker. Settings › Team
        // presents its own copy over the Settings window.
        .sheet(isPresented: Binding(get: { store.teamSync.joinSheetShown && !store.teamSync.joinSheetInSettings },
                                    set: { if !$0, !store.teamSync.joinSheetInSettings { store.teamSync.joinSheetShown = false; store.teamSync.dismissInvite() } })) {
            TeamJoinSheet().environment(store)
        }
        // An invite link (clipbuilder://join?code=…&email=…) opens the
        // sheet in this window instead of a new one.
        .onOpenURL { url in _ = store.teamSync.openJoinLink(url) }
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        .sheet(item: $store.antigravitySignIn, onDismiss: { store.returnToSetup() }) { model in
            AntigravitySignInSheet(model: model)
        }
        .sheet(item: $store.providerSignIn, onDismiss: { store.returnToSetup() }) { model in
            ProviderSignInSheet(model: model)
        }
        .sheet(isPresented: $store.showTrainingGuide) {
            HelpSheet()
        }
        .modifier(SetupPresentation(blocked: jobReviewBlocked))
        .sheet(isPresented: $store.showResourceExport) {
            ResourceExportSheet()
        }
        .sheet(isPresented: Binding(
            get: { store.resourceImportURL != nil },
            set: { if !$0 { store.resourceImportURL = nil } })) {
            if let url = store.resourceImportURL {
                ResourceImportSheet(zipURL: url)
            }
        }
        .alert(updateAlertTitle, isPresented: Binding(
            get: { store.updateCheckResult != nil },
            set: { if !$0 { store.updateCheckResult = nil } }
        ), presenting: store.updateCheckResult) { result in
            switch result {
            case .updateAvailable(let update):
                Button("Download and Install") {
                    store.installUpdate(update)
                }
                Button("Later", role: .cancel) {}
            case .upToDate:
                Button("OK", role: .cancel) {}
            }
        } message: { result in
            switch result {
            case .updateAvailable(let update):
                Text(Self.updateMessage(for: update))
            case .upToDate:
                Text("Clip Builder \(UpdateService.currentVersion) is the latest version.")
            }
        }
        .overlay {
            if store.isDownloadingUpdate {
                ProgressView("Downloading update…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            } else if store.isInstallingTools {
                ProgressView("Installing video tools…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .task {
#if !PERFORMANCE_BASELINE
            store.checkForUpdatesAtLaunch()
            store.ensureToolsAtLaunch()
            store.applyDubDefaultsAtLaunch()
            // Directory creation plus a recursive font-library walk and
            // CoreText registration: off the main thread at launch.
            await Task.detached(priority: .utility) {
                AssetStore.ensureRoots()
                AssetStore.registerFonts()
            }.value
#endif
        }
        // The profile's recipes (migrated from presets when it has none),
        // then the dub pass: every recipe dubs into the project's languages,
        // once per profile (docs/Dub-All-Recipes-Plan.md). Whatever page is
        // open, so Make Talking Head and a new profile get it too; a team
        // profile waits for a completed sync.
        .task(id: "\(store.activeProfile.profileName)|\(store.profileGeneration)|\(store.teamSync.syncing)") {
            await store.ensureVideoRecipes()
        }
        // Translations and dub takes into a video's own spoken language,
        // left by older dub runs, are deleted (a team profile after its
        // sync). Keyed on the whole cycle, not only `syncing`: the cycle's
        // job is still attaching when `syncing` goes false, and the pass
        // waits for it to finish.
        .task(id: "\(store.activeProfile.profileName)|\(store.profileGeneration)|\(store.teamSync.cycleInFlight)") {
            await store.removeSameLanguageTranslations()
        }
        .onDisappear {
            store.builder.flushPendingAutosave()
            store.flushActiveProjectState()
        }
        .toolbar {
            // The beta is unmistakable: a blue BETA capsule leads every
            // window's toolbar (root items sort before a screen's own).
            if AppChannel.current == .beta {
                ToolbarItem(placement: .navigation) { BetaBadge() }
            }
        }
        // Rightmost control on every screen: a trailing title-bar accessory,
        // not a toolbar item (root toolbar items sort before a screen's own).
        .background(QATitlebarAccessoryInstaller(
            store: store,
            visible: BugReporting.qaButtonVisible(preference: showsQAButton, isDebug: BugReporting.isDebugBuild),
            syncVisible: store.teamSync.titlebarMode != .hidden,
            openSettings: { openSettings() }))
    }

    private var jobReviewBlocked: Bool {
        store.wizardResults != nil || store.pendingPodcastHighlights != nil || store.languageEditorProject != nil
            || store.pendingWizardSelectionReview != nil || store.pendingComparison != nil
            || store.pendingPeopleReview != nil || store.pendingRenameReview != nil || store.pendingAnalysisDuplicate != nil
            || store.showTrainingGuide || store.showSetup || store.setupSignIn != nil || store.setupReturns || store.showResourceExport || store.resourceImportURL != nil
            || store.currentError != nil || store.currentNotice != nil || store.isLoadingProject
            || store.antigravitySignIn != nil || store.providerSignIn != nil
            || store.teamSync.joinSheetShown || store.recipeEditor != nil
    }

    private func checkForCrashesWhenReady() {
        guard appeared, !checkedForCrashes, store.currentError == nil,
              BugReporting.isConfigured, !BugReporting.isTestHost else { return }
        checkedForCrashes = true
        BugReporter.checkForCrashesAndPrompt()
    }

    private func handleRequestedSection(_ requested: SidebarSection?) {
        guard let requested else { return }
        store.requestedSection = nil
        if requested == .projects {
            store.showProjectsHome()
        } else {
            store.selectSection(requested)
        }
    }

    private var updateAlertTitle: String {
        if case .updateAvailable = store.updateCheckResult {
            return "Update Available"
        }
        return "You're up to date"
    }

    /// Version line plus the release notes, kept short enough for an alert.
    private static func updateMessage(for update: AppUpdate) -> String {
        var message = "\(update.releaseName) is available — you have \(UpdateService.currentVersion). "
            + "The download opens in Installer; Clip Builder quits so it can update in place."
        let notes = update.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty {
            message += "\n\n\(notes.prefix(400))"
        }
        return message
    }
}

#Preview {
    MainWindowView()
        .environment(AppStore())
}

/// A project name that is already in use: open that one, or go on.
private struct ProjectNameQuestionAlert: ViewModifier {
    let store: AppStore

    func body(content: Content) -> some View {
        content
        .alert("That Name Is Taken", isPresented: Binding(get: { store.projectNameQuestion != nil },
                                                          set: { if !$0 { store.projectNameQuestion = nil } }),
               presenting: store.projectNameQuestion) { question in
            switch question.action {
            case .create(let videoIDs):
                Button("Open “\(question.existing.name)”") {
                    if question.existing.archived { store.setProjectArchived(question.existing, archived: false) }
                    if !videoIDs.isEmpty { store.addVideos(videoIDs, to: question.existing.id) }
                    store.selectProject(question.existing.id)
                }
                Button("Make Another") { store.createProject(named: question.name, videoIDs: videoIDs, sameName: true) }
            case .rename(let project):
                Button("Use It Anyway") { store.renameProject(project, to: question.name, sameName: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { question in
            Text(question.message)
        }
    }
}
