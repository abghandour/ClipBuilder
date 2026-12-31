import Combine
import SwiftUI

// MAP: persisted answers, lifecycle, source policy, handoffs and submission.
// WizardView+Steps: four cards (Source, Plan, Footage, Settings) and navigation;
// WizardView+Fields: source/outcome/planning rows; WizardView+Look: presentation
// controls. WizardCardFlow owns the pure navigation and summary rules.

/// Footage and idea entry converge on one reviewable run configuration.
struct WizardView: View {
    // Internal members are shared only with this view's step/field extensions.
    @Environment(\.workspacePageVisible) private var pageVisible
    @State private var drawingRequest: TelestratorRequest?
    @Environment(AppStore.self) var store
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settings.selectedTab") private var settingsTab = "profile"

    @AppStorage("wizard.entryMode") var entryMode = "footage"
    @AppStorage("wizard.sourceGridExpanded") var sourceGridExpanded = true
    @FocusState var sourcesFocused: Bool
    @State var enteredWithHandoff = false
    @State var reviewingIdea = false
    @State var proposedSceneIDs: Set<Int64>?

    @AppStorage("wizard.aiInstructions") var aiInstructions = ""
    @AppStorage("wizard.highlightMaxCount") var highlightMaxCount = 0
    @State var highlightMaxSeconds = 30.0
    @State var highlightVideoPath = ""
    @AppStorage("wizard.formatPreset") var formatPreset = "custom"
    @AppStorage("wizard.lastSceneRecipe") private var lastSceneRecipeID = "custom"
    @AppStorage("wizard.tastePreset") var tastePreset = ""
    @AppStorage(WizardDefaults.durationModeKey) private var durationModeRaw = WizardDurationMode.automatic.rawValue
    @AppStorage(WizardDefaults.customDurationKey) var customDuration = 20
    @AppStorage(WizardDefaults.audioModeKey) private var audioModeRaw = WizardAudioMode.mix.rawValue
    @AppStorage(WizardDefaults.textModeKey) private var textModeRaw = WizardTextMode.automatic.rawValue
    @AppStorage("wizard.useFightResearch") private var useFightResearch = true
    @AppStorage("wizard.critiqueLoop") private var critiqueLoop = true
    @AppStorage("wizard.outcome") private var outcomeRaw = "oneReel"
    @AppStorage("wizard.critiqueTargetScore") var critiqueTargetScore = 85
    @AppStorage("wizard.critiqueMaxVersions") var critiqueMaxVersions = 3
    @AppStorage("wizard.strikeStats") var strikeStats = false
    @AppStorage("wizard.drawnPauses") var drawnPauses = true
    @AppStorage("wizard.removeFillerWords") var removeFillerWords = false
    @AppStorage("wizard.strikeHighlightStyle") var strikeHighlightStyle = "outline"
    @AppStorage("wizard.strikeHighlights") var strikeHighlights = false
    @AppStorage("wizard.strikeImpactFreeze") var strikeImpactFreeze = 0.0
    @AppStorage("wizard.strikeImpactFreezeSeconds") var strikeImpactFreezeSeconds = StrikeHighlightRules.impactHold
    @AppStorage("wizard.strikeSlowMotion") var strikeSlowMotion = ""
    @AppStorage("wizard.strikeFlash") var strikeFlash = false
    @AppStorage("wizard.strikeUnits") var strikeUnits = "km/h"
    @AppStorage("wizard.strikeSpeedCallouts") var strikeSpeedCallouts = true
    @AppStorage("wizard.strikeGrapplingCard") var strikeGrapplingCard = true
    @AppStorage("wizard.strikeRoundCard") var strikeRoundCard = true
    @AppStorage("wizard.nameTags") var nameTags = false
    @AppStorage("wizard.nameTagContent") private var nameTagContent: String?
    @AppStorage("wizard.nameTagStyle") private var nameTagStyle: String?
    @AppStorage("wizard.nameTagStyleID") var nameTagStyleID: String?
    @AppStorage("wizard.nameTagPosition") var nameTagPosition: String?
    @AppStorage("wizard.nameTagPlacement") var nameTagPlacement: String?
    @AppStorage("wizard.headlinePosition") var headlinePosition: String?
    @AppStorage("wizard.headlineOverlayTemplate") var headlineOverlayTemplate: String?
    @AppStorage("wizard.headlineStart") var headlineStart: Double?
    @AppStorage("wizard.headlineDuration") var headlineDuration: Double?
    @AppStorage("wizard.watermarkPosition") var watermarkPosition: String?
    @AppStorage("wizard.safeAreaOnly") var safeAreaOnly = false
    @AppStorage("wizard.safeAreaPlatforms") var safeAreaPlatforms = ""
    @State var captionPosition: String?
    @State var captionStyleID: String?
    @State var speakerCaptionPositions: [String: String]?
    @State var captionOrdinals: [String: Int] = [:]
    // "wizard.captionLanguage" may still be stored by older builds; it is
    // never read: captions follow the language spoken in each version.
    @AppStorage("wizard.dubLanguage") var dubLanguage = ""
    /// Every dub language as a JSON list (`WizardDubLanguagesStorage`); empty reads `dubLanguage`.
    @AppStorage(WizardDubLanguagesStorage.key) var dubLanguagesJSON = ""
    /// "project": Generate dubs into the project's languages; "" is the fixed list.
    @AppStorage("wizard.dubLanguagesFrom") var dubLanguagesFromRaw = ""
    @AppStorage("wizard.lipSync") var lipSync = false
    @AppStorage("wizard.dubRoomSound") var dubRoomSound = false
    @AppStorage("wizard.dubContext") var dubContext = false
    @AppStorage("wizard.dubExpressive") var dubExpressive = false
    @AppStorage("wizard.reelSpeed") var reelSpeed: Double?
    @AppStorage(WizardDefaults.workflowKey) var reviewWorkflowRaw = WizardWorkflow.automatic.rawValue
    @AppStorage("wizard.musicTrack") var musicTrackRaw = ""
    @AppStorage("wizard.overlayStyle") var overlayStyleRaw = ""
    @AppStorage("wizard.pinnedOverlayTemplate") var overlayTemplateRaw = ""
    @AppStorage("wizard.overlayAnimation") var overlayAnimationRaw = ""
    @AppStorage("wizard.overlayPlacement") var overlayPlacementRaw = ""
    @AppStorage(WizardDefaults.limitTransitionsKey) var limitTransitions = false
    @AppStorage(WizardDefaults.allowedTransitionsKey) var transitionsRaw = ""
    /// Express navigation: the requested card is the open card; any header opens.
    @State var requestedCard: WizardCardFlow.Card = .source
    @State var collapsedCard: WizardCardFlow.Card?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var deletingSelection: WizardSelectionSummary?
    @State var musicTracks: [String] = []
    @State var overlayTemplates: [String] = []
    @AppStorage("wizard.useBRoll") var useBRoll = true
    @AppStorage("wizard.brollInstructions") var brollInstructions = ""
    @AppStorage(WizardDefaults.layoutModeKey) private var layoutModeRaw = WizardLayoutMode.automatic.rawValue
    @AppStorage(WizardDefaults.selectedLayoutsKey) private var selectedLayoutsRaw = ""
    @AppStorage("wizard.bumperIntro") var includeIntroBumper = false
    @AppStorage("wizard.bumperOutro") var includeOutroBumper = false
    @AppStorage("wizard.bumperMiddle") var includeMiddleBumper = false
    @AppStorage(WizardDefaults.brandingOverrideKey) private var brandingOverrideRaw = WizardBrandingOverride.savedDefault.rawValue
    /// On by default: footage starts with nothing selected and the clicked
    /// videos are remembered across launches. "All" is an explicit choice
    /// in the source picker.
    @AppStorage("wizard.limitToSelection") var limitToSelection = true
    @AppStorage("wizard.favoritesOnly") var favoritesOnly = false
    /// Express parity: kept selections render as separate videos or one reel.
    @AppStorage("wizard.outputMode") var outputModeRaw = MiniWizardFlow.OutputMode.separateVideos.rawValue
    @AppStorage("wizard.settingsTab") var settingsTabRaw = ""
    @AppStorage(WizardExpressExtras.transitionChoiceKey) var transitionChoiceRaw = ""
    @AppStorage(WizardExpressExtras.lookPresetKey) var lookPresetRaw = ""
    @AppStorage(WizardExpressExtras.lookIntensityKey) var lookIntensity = 1.0
    @AppStorage(WizardExpressExtras.overlayEnabledKey) var fixedOverlayOn = false
    @AppStorage(WizardExpressExtras.overlayTemplateKey) var fixedOverlayTemplate = ""
    @AppStorage(WizardExpressExtras.overlayStartKey) var fixedOverlayStart = 0.0
    @AppStorage(WizardExpressExtras.overlayDurationKey) var fixedOverlayDuration = 0.0
    @AppStorage(WizardExpressExtras.overlayTextsKey) var fixedOverlayTexts = ""
    @AppStorage(WizardExpressExtras.overlayPositionKey) var fixedOverlayPosition = ""
    @AppStorage(WizardExpressExtras.framingKey) var framing = ""
    @AppStorage(WizardExpressExtras.overlayEditsKey) var fixedOverlayEdits = ""
    @AppStorage(WizardExpressExtras.overlayAvoidOverlapKey) var fixedOverlayAvoidOverlap = false
    // Avoid text and faces (docs/Text-Avoidance-Plan.md); unset reads as on and 1 s.
    @AppStorage("wizard.avoidCaptions") var avoidCaptions = true
    @AppStorage("wizard.avoidNameTags") var avoidNameTags = true
    @AppStorage("wizard.avoidOverlays") var avoidOverlays = true
    @AppStorage("wizard.avoidTitle") var avoidTitle = true
    @AppStorage("wizard.avoidStats") var avoidStats = true
    @AppStorage("wizard.avoidToleranceSeconds") var avoidToleranceSeconds = TextAvoidanceOptions.defaultTolerance
    @AppStorage(WizardExpressExtras.watermarkOverlayKey) var watermarkOverlay = ""
    @AppStorage(WizardExpressExtras.watermarkOpacityKey) var watermarkOpacity = 0.0
    @AppStorage(WizardExpressExtras.introBumperKey) var introBumperLibraryPath = ""
    @AppStorage(WizardExpressExtras.outroBumperKey) var outroBumperLibraryPath = ""
    @State var availableLookIDs: Set<String>?
    /// Footage follows the source: selections from other sources hide unless asked for.
    @State var showAllSelections = false
    /// Nano's Open In waiting for a yes: loading it replaces hand-set settings.
    @State var nanoOpenAsk: NanoOpenIn.Request?
    @State var nanoOpenAskMessage = ""
    /// Nano's reel is being saved as a selection, then its settings applied.
    @State var nanoOpenLoading = false
    /// This instance of the tab, for `AppStore.nanoOpenHosts`.
    @State var nanoHostID = UUID()
    /// Nano's reel waits for this tab or is being loaded: recipe and
    /// template hand-offs wait, or they would replace what the question is
    /// about (review16 #4).
    var nanoOpenBusy: Bool { store.pendingNanoOpen?.target == .full || nanoOpenAsk != nil || nanoOpenLoading }
    /// The recording Nano's reel was loaded for: a recipe's format change
    /// picks it instead of the first recording.
    @State var nanoHeldSourcePath: String?
    var outputMode: MiniWizardFlow.OutputMode { MiniWizardFlow.OutputMode(rawValue: outputModeRaw) ?? .separateVideos }
    /// Comma-joined Analyze batch IDs — AppStorage cannot persist a Set.
    @AppStorage("wizard.selectedRunIDs") var selectedRunIDsRaw = ""
    /// Comma-joined person keys (empty means anyone in the selected scenes).
    @AppStorage("wizard.sourcePeople") var sourcePeopleRaw = ""
    @AppStorage(SceneStacks.levelKey) var stackLevelRaw = SceneStackLevel.standard.rawValue

    @AppStorage("wizard.modelOverride") var copiedModelOverride = ""
    @AppStorage(AISettingsPreferences.sourceNameKey) var pastedSourceName = "another run"
    @AppStorage(AISettingsPreferences.snapshotKey) var pastedSnapshot = ""
    @AppStorage(WizardDefaults.musicFolderKey) var musicFolderRaw = ""
    @State var runPacing: EditPacing?
    @State var runRenderSettings: RenderSettings?
    @State var musicCount = 0
    @State private var libraryMusicCount = 0
    @State var musicFolders: [String] = []
    @State private var showTrainingGuide = false
    @State private var primaryProviderUnavailable = false
    @State var showSourcePicker = false
    @State private var showManualBuild = false
    @State private var transcriptVideoIDs: Set<Int64> = []
    @State private var pendingDispatch: PendingDispatch?
    /// Presets and per-profile memory for the answers (Express parity).
    @State var presetTitle = "Settings"
    /// The answers in a recipe's shape, refreshed with the title.
    @State var recipeCurrent: [String: JSONSetting] = [:]
    @State private var answersProfile: String?
    private let defaultsChanged = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
        .debounce(for: .milliseconds(250), scheduler: RunLoop.main)

    private struct SourcePoolKey: Equatable {
        var scenesVersion: Int
        var favoritesOnly: Bool
        var limitToSelection: Bool
        var selectedRunIDsRaw: String
        var personTags: Set<String>
        var recipeID: String
        var stackLevel: String
        var proposedSceneIDs: Set<Int64>?
        /// A pasted settings snapshot restricts sources; part of the key so it can be memoized too.
        var pastedSnapshot: String
    }
    @State private var sourcePoolMemo = MemoBox<SourcePoolKey, [SceneRecord]>()
    /// `centerStagePath` decodes JSON on every read; count saved framings once per pool.
    @State private var framingCountMemo = MemoBox<SourcePoolKey, (wide: Int, saved: Int)>()

    var recipe: ReelRecipe { ReelRecipe.recipe(id: formatPreset) ?? .custom }
    var formPlan: WizardFormPlan { WizardFormPlan(recipe: recipe) }
    var capabilities: ReelRecipe.Capabilities { formPlan.capabilities }

    var fromIdea: Bool { entryMode == "idea" && !enteredWithHandoff }
    var needsFootageProposal: Bool { fromIdea && !reviewingIdea }
    var isFindingFootage: Bool {
        store.jobs.running.contains { $0.kind == .generateRequest && $0.projectID == store.activeProjectID }
    }
    var canStart: Bool {
        if needsFootageProposal {
            return !aiInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !store.scenes.isEmpty && !isFindingFootage && !store.isWizardRunning
        }
        return canGenerate && !isFindingFootage
    }

    private func loadCaptionChoices() {
        let saved = WizardCaptionChoices.load(profileName: store.activeProfile.profileName)
        captionPosition = saved.captionPosition
        captionStyleID = saved.captionStyleID
        speakerCaptionPositions = saved.speakerCaptionPositions
    }

    var speakerPositionChoices: Binding<[String: String]?> {
        Binding(get: { speakerCaptionPositions }, set: { positions in
            speakerCaptionPositions = positions
            WizardCaptionChoices(captionPosition: captionPosition, captionStyleID: captionStyleID,
                speakerCaptionPositions: positions).save(profileName: store.activeProfile.profileName)
        })
    }

    func captionChoice(_ path: WritableKeyPath<WizardCaptionChoices, String?>) -> Binding<String?> {
        Binding(get: {
            let choices = WizardCaptionChoices(captionPosition: captionPosition, captionStyleID: captionStyleID,
                speakerCaptionPositions: speakerCaptionPositions)
            return choices[keyPath: path]
        }, set: { value in
            var choices = WizardCaptionChoices(captionPosition: captionPosition, captionStyleID: captionStyleID,
                speakerCaptionPositions: speakerCaptionPositions)
            choices[keyPath: path] = value
            captionPosition = choices.captionPosition
            captionStyleID = choices.captionStyleID
            choices.save(profileName: store.activeProfile.profileName)
        })
    }

    var copiedOptions: WizardOptions? {
        AISettingsJSON.decode(WizardOptions.self, pastedSnapshot)
    }

    var effectivePacing: EditPacing {
        WizardDefaults.resolvedPacing(run: runPacing, copied: copiedOptions, profile: store.activeProfile.defaultPacing)
    }

    var effectiveRenderSettings: RenderSettings {
        WizardDefaults.resolvedRenderSettings(run: runRenderSettings, copied: copiedOptions,
                                             profile: store.activeProfile.defaultRenderSettings)
    }

    var pacingBinding: Binding<EditPacing> {
        Binding(get: { effectivePacing }, set: { runPacing = $0 })
    }

    var renderSettingsBinding: Binding<RenderSettings> {
        Binding(get: { effectiveRenderSettings }, set: { runRenderSettings = $0 })
    }

    func settingOrigin(edited: Bool, copied: Bool) -> String {
        edited ? "This run" : copied ? "Copied override" : "Profile default"
    }

    var fightResearchBinding: Binding<Bool> {
        Binding(
            get: {
                AISettingsJSON.decode(WizardOptions.self, pastedSnapshot)?.useFightResearch ?? useFightResearch
            },
            set: {
                useFightResearch = $0
                updateCopiedOption("useFightResearch", .bool($0))
            }
        )
    }

    var durationMode: WizardDurationMode {
        WizardDurationMode(rawValue: durationModeRaw) ?? .automatic
    }

    var durationModeBinding: Binding<WizardDurationMode> {
        Binding(
            get: { durationMode },
            set: { durationModeRaw = $0.rawValue }
        )
    }

    var audioMode: WizardAudioMode {
        WizardAudioMode(rawValue: audioModeRaw) ?? .mix
    }

    var audioModeBinding: Binding<WizardAudioMode> {
        Binding(
            get: { audioMode },
            set: { audioModeRaw = $0.rawValue }
        )
    }

    var textMode: WizardTextMode {
        WizardTextMode(rawValue: textModeRaw) ?? .automatic
    }

    var textModeBinding: Binding<WizardTextMode> {
        Binding(
            get: { textMode },
            set: { textModeRaw = $0.rawValue }
        )
    }

    var layoutMode: WizardLayoutMode {
        WizardLayoutMode(rawValue: layoutModeRaw) ?? .automatic
    }

    /// Multi-select of Screen Crop layouts for the "Choose layouts…" mode.
    private var selectedLayouts: Set<String> {
        Set(selectedLayoutsRaw.split(separator: ",").map(String.init))
    }

    var layoutChecklist: some View {
        let layouts = ScreenCropStore.offered()
        return VStack(alignment: .leading, spacing: 4) {
            if layouts.isEmpty {
                Text("No layouts yet — create some under Resources → Screen Layouts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(layouts) { layout in
                    Toggle(isOn: Binding(
                        get: { selectedLayouts.contains(layout.name) },
                        set: { on in
                            var chosen = selectedLayouts
                            if on { chosen.insert(layout.name) } else { chosen.remove(layout.name) }
                            selectedLayoutsRaw = chosen.sorted().joined(separator: ",")
                        })) {
                        HStack(spacing: 6) {
                            Text(layout.name)
                            Text(layout.areas.map(\.name).joined(separator: " · "))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .font(.callout)
                    }
                    .toggleStyle(.checkbox)
                }
                if selectedLayouts.isDisjoint(with: layouts.map(\.name)) {
                    Text("Pick at least one layout, or the run stays single scene.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.leading, 4)
    }

    var layoutModeBinding: Binding<WizardLayoutMode> {
        Binding(
            get: { layoutMode },
            set: { layoutModeRaw = $0.rawValue }
        )
    }

    private var brandingOverride: WizardBrandingOverride {
        WizardBrandingOverride(rawValue: brandingOverrideRaw) ?? .savedDefault
    }

    var brandingOverrideBinding: Binding<WizardBrandingOverride> {
        Binding(
            get: { brandingOverride },
            set: {
                brandingOverrideRaw = $0.rawValue
                let branding = $0.resolved()
                updateCopiedOption("includeWatermark", .bool(branding.includeWatermark))
                updateCopiedOption("includeHeadline", .bool(branding.includeHeadline))
                updateCopiedOption("includeOutro", .bool(branding.includeOutro))
            }
        )
    }

    var resolvedBranding: WizardBrandingMode {
        brandingOverride.resolved()
    }

    /// The saved batch selection is a global preference; only batches that
    /// belong to the current project count (Home: every batch).
    var selectedRunIDs: Set<Int64> {
        let saved = Set(selectedRunIDsRaw.split(separator: ",").compactMap { Int64($0) })
        return saved.intersection(Set(store.analysisRuns.map(\.id)))
    }

    func setSelectedRunIDs(_ ids: Set<Int64>) {
        selectedRunIDsRaw = ids.sorted().map(String.init).joined(separator: ",")
    }

    func activeRunIDs(forVideoIDs videoIDs: Set<Int64>) -> Set<Int64> {
        Set(videoIDs.compactMap { store.activeLayer(videoID: $0).run?.id })
    }

    private var analyzedSceneCount: Int {
        store.sceneIndex.usableCount
    }

    /// People who appear in this project's scenes. Identities are
    /// profile-wide, but a project can only plan around people it has
    /// footage of.
    var projectPeople: [PersonRecord] {
        let tags = Set(store.sceneIndex.personTagsByVideo.values.flatMap { $0 })
        return store.people.filter { tags.contains($0.tag) }
    }

    /// The saved people filter is a global preference; names without
    /// footage in this project are ignored rather than filtering to nothing.
    var selectedSourcePeople: Set<String> {
        let saved = Set(sourcePeopleRaw.split(separator: ",").map(String.init))
        return saved.intersection(Set(projectPeople.map(\.key)))
    }

    var eligibleSourcePeople: [PersonRecord] {
        guard limitToSelection, !selectedRunIDs.isEmpty else { return projectPeople }
        var tags = Set<String>()
        for runID in selectedRunIDs {
            tags.formUnion(store.sceneIndex.personTagsByRun[runID] ?? [])
        }
        return store.people.filter { tags.contains($0.tag) }
    }

    /// Readiness and caption summaries use the same original transcript rows.
    private var transcriptsAvailable: Bool {
        !Set(sourcePool.map(\.videoID)).isDisjoint(with: transcriptVideoIDs)
    }

    private var manualTargetDuration: Int {
        switch durationMode {
        case .custom:
            WizardDefaults.clampedCustomDuration(customDuration)
        default:
            durationMode.duration ?? 20
        }
    }

    var podcastHighlightVideos: [VideoRecord] {
        WizardFormPlan.podcastHighlightVideos(videos: store.localVideos, scenes: store.scenes)
    }

    var readiness: [WizardFormPlan.Readiness] {
        formPlan.readiness(pool: capabilities.sources == .podcastRecording ? store.scenes : sourcePool,
                           videos: store.localVideos, transcripts: transcriptVideoIDs,
                           selectedVideoPath: highlightVideoPath, limitToSelection: limitToSelection,
                           selectedRunIDs: selectedRunIDs, favoritesOnly: favoritesOnly,
                           providerIssue: capabilities.sources == .scenes && primaryProviderUnavailable
                               ? "No AI provider is available" : nil)
    }

    private var canGenerate: Bool {
        !store.isWizardRunning && !readiness.contains(where: \.isBlocking)
    }

    var workflow: ReelRecipe.Workflow {
        recipe.workflow == .highlights ? .highlights : (ReelRecipe.Workflow(rawValue: outcomeRaw) == .iterate ? .iterate : .oneReel)
    }

    var workflowBinding: Binding<ReelRecipe.Workflow> {
        Binding(get: { workflow }, set: { workflow in
            outcomeRaw = workflow.rawValue
            critiqueLoop = workflow == .iterate
            formatPreset = workflow == .highlights ? ReelRecipe.podcastHighlights.id
                : WizardFormPlan.recipeForSceneHandoff(current: recipe, lastSceneRecipeID: lastSceneRecipeID).id
        })
    }

    private var transcriptRefreshKey: String {
        "\(store.profileGeneration):\(store.activeProjectID ?? 0):\(store.scenesVersion):"
            + store.videos.map { "\($0.id):\($0.speechAnalyzedAt ?? "")" }.joined(separator: ",")
    }

    private func refreshTranscriptAvailability() async {
        transcriptVideoIDs = []
        let key = transcriptRefreshKey
        guard let database = store.database else { return }
        let available = (try? await database.videoIDsWithOriginalTranscripts()) ?? []
        guard !Task.isCancelled, key == transcriptRefreshKey else { return }
        transcriptVideoIDs = available.intersection(store.videos.map(\.id))
    }

    var body: some View {
        configurationForm
        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            store.nanoOpenHosts[.full] = nanoHostID
            if UserDefaults.standard.object(forKey: "wizard.dubLanguage") == nil {
                let profileList = store.editingDefaults.footage.profileDubLanguages
                dubLanguage = profileList.first ?? ""
                if profileList.count > 1 { dubLanguagesJSON = WizardDubLanguagesStorage.encode(profileList) }
            }
            adoptAnswers(for: store.activeProfile)
            loadCaptionChoices()
            enteredWithHandoff = !nanoOpenBusy
                && (store.pendingWizardPrompt?.proposesFootage == false || store.pendingWizardTemplate != nil)
            if store.pendingWizardTemplate != nil, !nanoOpenBusy {
                formatPreset = WizardFormPlan.recipeForSceneHandoff(current: recipe, lastSceneRecipeID: lastSceneRecipeID).id
            }
            if capabilities.sources == .scenes { lastSceneRecipeID = recipe.id }
            if enteredWithHandoff { open(.source) }
            sourcesFocused = !fromIdea
            highlightMaxSeconds = store.editingDefaults.podcast.highlightMaxSeconds
            if highlightVideoPath.isEmpty { highlightVideoPath = podcastHighlightVideos.first?.path ?? "" }
        }
        .onChange(of: pastedSnapshot) { oldValue, newValue in
            let old = AISettingsJSON.decode(WizardOptions.self, oldValue)
            let new = AISettingsJSON.decode(WizardOptions.self, newValue)
            if old?.pacing != new?.pacing { runPacing = nil }
            if old?.renderSettings != new?.renderSettings { runRenderSettings = nil }
            loadCaptionChoices()
            if old?.sourcesRestricted != new?.sourcesRestricted
                || old?.sourceSceneSelection != new?.sourceSceneSelection
                || old?.sourceSceneIDs != new?.sourceSceneIDs
                || old?.sourceVideoPaths != new?.sourceVideoPaths
                || old?.selectedRunIDs != new?.selectedRunIDs
                || old?.sourcePeople != new?.sourcePeople {
                open(.source)
            }
        }
        .onChange(of: store.activeProfile.id) { _, _ in
            runPacing = nil
            runRenderSettings = nil
            adoptAnswers(for: store.activeProfile)
            loadCaptionChoices()
            proposedSceneIDs = nil
            reviewingIdea = false
            resetCardProgress()
        }
        .onChange(of: store.activeProjectID) { _, _ in
            resetCardProgress()
            proposedSceneIDs = nil
            reviewingIdea = false
            enteredWithHandoff = store.pendingWizardPrompt?.proposesFootage == false || store.pendingWizardTemplate != nil
            if let handoff = store.pendingWizardPrompt { applyPromptHandoff(handoff) }
        }
        .onChange(of: store.pendingWizardTemplate) { _, handoff in
            if handoff != nil, !nanoOpenBusy {
                enteredWithHandoff = true
                open(.source)
                formatPreset = WizardFormPlan.recipeForSceneHandoff(current: recipe, lastSceneRecipeID: lastSceneRecipeID).id
                sourcesFocused = true
            }
        }
        .onChange(of: aiInstructions) { _, value in
            if reviewingIdea, value != store.pendingWizardPrompt?.description {
                reviewingIdea = false
            }
        }
        .onChange(of: store.pendingWizardAssistantRequest, initial: true) { _, request in
            guard let request, store.wizardMode == .full, pageVisible else { return }
            store.pendingWizardAssistantRequest = nil
            aiInstructions = request.text
            guard canStart else {
                store.presentNotice("Ask AI", "Added to the Wizard's instructions. Choose sources, then press Generate.")
                return
            }
            startGeneration()
        }
        // Ask AI actions that need this form's state (WizardAssistant.actions):
        // only the full Wizard's own commands, also when the page comes back
        // into view after one was sent.
        .onAssistantCommand("\(WizardAssistant.fullNamespace).") { runAssistantCommand($0) }
        .unreviewedTranscriptAlert([.fullWizard])
        // What Ask AI reads: the form as resolved here.
        .onChange(of: assistantPage, initial: true) { _, page in store.assistant.fullPage = page }
        .onChange(of: entryMode) { _, _ in
            open(.source)
            reviewingIdea = false
            if store.pendingWizardPrompt?.proposesFootage == true {
                store.cancelGenerateRequest()
                proposedSceneIDs = nil
            }
        }
        .onChange(of: formatPreset) { oldValue, newValue in
            if let previous = ReelRecipe.recipe(id: oldValue), previous.capabilities.sources == .scenes {
                lastSceneRecipeID = previous.id
            }
            if (ReelRecipe.recipe(id: newValue) ?? .custom).capabilities.sources == .podcastRecording {
                outcomeRaw = ReelRecipe.Workflow.highlights.rawValue
                critiqueLoop = false
                highlightMaxSeconds = store.editingDefaults.podcast.highlightMaxSeconds
                // Nano's reel keeps its own recording.
                if let held = nanoHeldSourcePath, podcastHighlightVideos.contains(where: { $0.path == held }) {
                    highlightVideoPath = held
                } else {
                    highlightVideoPath = podcastHighlightVideos.first?.path ?? ""
                }
            } else {
                if outcomeRaw == ReelRecipe.Workflow.highlights.rawValue {
                    outcomeRaw = ReelRecipe.Workflow.oneReel.rawValue
                    critiqueLoop = false
                }
                lastSceneRecipeID = newValue
            }
        }
        .onChange(of: customDuration) { _, value in
            let clamped = WizardDefaults.clampedCustomDuration(value)
            if clamped != value { customDuration = clamped }
        }
        .onChange(of: limitTransitions) { _, limited in
            updateCopiedOption("allowedTransitions", limited
                ? .array(transitionsRaw.split(separator: ",").map { .string(String($0)) }) : .null)
        }
        .onChange(of: includeIntroBumper) { _, enabled in updateCopiedOption("includeIntroBumper", .bool(enabled)) }
        .onChange(of: includeOutroBumper) { _, enabled in updateCopiedOption("includeOutroBumper", .bool(enabled)) }
        .onChange(of: includeMiddleBumper) { _, enabled in updateCopiedOption("includeMiddleBumper", .bool(enabled)) }
        .onChange(of: musicFolderRaw) { refreshMusicCount() }
        .onChange(of: podcastHighlightVideos.compactMap(\.path)) {
            if !podcastHighlightVideos.contains(where: { $0.path == highlightVideoPath }) {
                highlightVideoPath = podcastHighlightVideos.first { $0.path == nanoHeldSourcePath }?.path
                    ?? podcastHighlightVideos.first?.path ?? ""
            }
        }
        .screenTitle("AI Wizard", subtitle: store.videos.isEmpty ? "No sources in this project"
                                                 : capabilities.sources == .podcastRecording
                                                    ? "Choose a recording for highlights" : "\(analyzedSceneCount) scenes available")
        .toolbar {
            if pageVisible {
                ToolbarItem { AIPasteSettingsBar(kind: .wizard) }
                ToolbarItemGroup {
                    Button {
                        showTrainingGuide = true
                    } label: {
                        ToolbarBubbleLabel(text: "Training Guide", systemImage: "questionmark.circle")
                    }
                    .help("How to teach the Wizard your taste")
                }
            }
        }
        .environment(\.requestTelestration, { drawingRequest = $0 })
        .sheet(item: $drawingRequest) { request in
            TelestratorSheet(videoURL: request.videoURL, initialTime: request.initialTime,
                duration: request.duration, aspect: request.aspect, range: request.range,
                clipRange: request.clipRange, existing: request.existing?.drawing) { drawing in
                    await request.save(drawing, store: store)
                }
        }
        .sheet(isPresented: $showTrainingGuide) {
            HelpSheet()
        }
        .sheet(isPresented: $showSourcePicker) {
            WizardSourcePickerSheet(favoritesOnly: $favoritesOnly,
                                    limitToSelection: $limitToSelection,
                                    selectedRunIDsRaw: $selectedRunIDsRaw,
                                    sourcePeopleRaw: $sourcePeopleRaw)
                .environment(store)
        }
        .sheet(isPresented: $showManualBuild) {
            ManualBuildSheet(
                scenes: manualBuildPool,
                targetDuration: manualTargetDuration,
                includeOutro: resolvedBranding.includeOutro,
                batchNames: Dictionary(uniqueKeysWithValues: store.analysisRuns.map {
                    ($0.id, $0.name.isEmpty ? $0.videoFilename : $0.name)
                }),
                selectedBatchIDs: limitToSelection
                    ? store.analysisRuns.map(\.id).filter(selectedRunIDs.contains)
                    : []
            )
        }
        .sheet(item: $pendingDispatch) { pending in
            DispatchPlanSheet(operation: pending.operation, onStart: pending.run)
        }
        .task(id: WizardFormPlan.ProviderAvailabilityKey(task: formPlan.primaryTask, config: store.effectiveAIConfig)) {
            let candidates = await store.ai.dispatchCandidates(task: formPlan.primaryTask)
            guard !Task.isCancelled else { return }
            primaryProviderUnavailable = candidates.isEmpty
        }
        .task(id: transcriptRefreshKey) { await refreshTranscriptAvailability() }
        .task {
            migrateLegacySelections()
            refreshMusicCount()
        }
        .task {
            // Nano's reel, waiting for this tab, replaces any hand-off.
            if let handoff = store.pendingWizardPrompt, !nanoOpenBusy {
                applyPromptHandoff(handoff)
            }
        }
        .onChange(of: store.pendingWizardPrompt) { _, handoff in
            if let handoff, !nanoOpenBusy {
                applyPromptHandoff(handoff)
                if handoff.statusMessage != nil || handoff.parseFailed { open(.source) }
            }
        }
        .onReceive(defaultsChanged) { _ in
            guard answersProfile == store.activeProfile.profileName else { return }
            // Only a real change refreshes the title; an identical write posts nothing.
            if WizardMemory.remember(profile: store.activeProfile, renderSettings: runRenderSettings, pacing: runPacing) {
                refreshPresetTitle()
            } else {
                // The brief and other recipe-only answers are not preset fields.
                refreshRecipeCurrent()
            }
        }
        .onChange(of: runRenderSettings) { _, _ in refreshRecipeCurrent() }
        .onChange(of: runPacing) { _, _ in refreshRecipeCurrent() }
        .onChange(of: store.pendingRecipe, initial: true) { _, _ in applyPendingRecipe() }
        // Nano's Open In › AI Wizard · Full (docs/Nano-Open-In-Plan.md).
        .onChange(of: store.pendingNanoOpen, initial: true) { _, _ in considerNanoOpen() }
        .onChange(of: store.isWizardRunning) { _, running in if !running { considerNanoOpen() } }
        .confirmationDialog("Replace the current AI Wizard setup?",
                            isPresented: Binding(get: { nanoOpenAsk != nil }, set: { if !$0 { nanoOpenAsk = nil } }),
                            presenting: nanoOpenAsk) { request in
            Button("Replace with Nano's Reel", role: .destructive) { loadNanoOpen(request) }
            Button("Cancel", role: .cancel) { if store.pendingNanoOpen == request { store.nanoOpenCancelled() } }
        } message: { _ in Text(nanoOpenAskMessage) }
        .onChange(of: pageVisible) { _, visible in if !visible { rememberAnswers() } else { considerNanoOpen() } }
        .onDisappear {
            if store.nanoOpenHosts[.full] == nanoHostID { store.nanoOpenHosts[.full] = nil }
            rememberAnswers()
        }
        // A request that came while one was loaded (review16 #5); a recipe
        // held while Nano's reel was pending applies once it is done.
        .onChange(of: nanoOpenLoading) { _, loading in if !loading { considerNanoOpen() } }
        .onChange(of: nanoOpenBusy) { _, busy in if !busy { applyPendingRecipe() } }
    }

    /// The page stays mounted while another section shows; save on hide as on removal.
    private func rememberAnswers() {
        if answersProfile == store.activeProfile.profileName {
            WizardMemory.remember(profile: store.activeProfile, renderSettings: runRenderSettings, pacing: runPacing)
        }
        store.saveActiveProfile()
    }

    /// Bring this profile's remembered answers into the live keys. A profile
    /// never remembered keeps whatever is live, so an install migrates in place.
    private func adoptAnswers(for profile: BrandProfile) {
        guard answersProfile != profile.profileName else { return }
        if let restored = WizardMemory.restore(profileName: profile.profileName) {
            runRenderSettings = restored.renderSettings
            runPacing = restored.pacing
        }
        answersProfile = profile.profileName
        refreshPresetTitle()
        applyPendingRecipe()
        considerNanoOpen()
    }

    func refreshPresetTitle() {
        let loaded = WizardPresetStore.loaded(profileName: store.activeProfile.profileName)
        presetTitle = WizardPresetStore.cardTitle(loaded: loaded,
            current: WizardMemory.capture(profile: store.activeProfile, renderSettings: runRenderSettings, pacing: runPacing))
        refreshRecipeCurrent()
    }

    /// The shelf's "changes from the recipe" read this; assigned only on a change.
    func refreshRecipeCurrent() {
        let captured = recipeCapture()
        if captured != recipeCurrent { recipeCurrent = captured }
    }

    func loadPreset(_ preset: WizardPreset) {
        let profileName = store.activeProfile.profileName
        let restored = WizardMemory.apply(preset.settings, profileName: profileName)
        runRenderSettings = restored.renderSettings
        runPacing = restored.pacing
        loadCaptionChoices()
        WizardPresetStore.rememberLoaded(.init(name: preset.name, settings: preset.settings), profileName: profileName)
        refreshPresetTitle()
    }

    /// The answers as a recipe sees them: the preset fields plus the AI instructions.
    func recipeCapture() -> [String: JSONSetting] {
        var settings = AISettingsPreferences.wizard(defaults: .standard, profile: store.activeProfile)
        if let runRenderSettings { settings["renderSettings"] = JSONSetting.dictionaryValue(runRenderSettings) }
        if let runPacing { settings["pacing"] = JSONSetting.dictionaryValue(runPacing) }
        var fields = VideoRecipes.recipeFields(settings)
        // An empty brief is an answer: re-applying a recipe that asks for it keeps it empty.
        if settings["aiInstructions"] != nil, fields["aiInstructions"] == nil { fields["aiInstructions"] = .string("") }
        return fields
    }

    /// A recipe, its asks or a revert write the answers.
    func writeRecipeSettings(_ settings: [String: JSONSetting]) {
        let profileName = store.activeProfile.profileName
        let fields = VideoRecipes.recipeFields(settings)
        // Answers pasted from another run win over what is written here, so
        // they take the recipe's values too (in the options' own shapes).
        // Format and pacing stay: the run's values set below already win.
        // Key by key: a value the options cannot hold (Automatic on-screen
        // text is null, the options' captions a plain Bool) is skipped alone
        // instead of dropping every other change with it.
        if var pasted = AISettingsJSON.decode([String: JSONSetting].self, pastedSnapshot) {
            let shaped = RecipeOptions.optionShaped(fields)
            var changed = false
            // A key the pasted run left unset (an optional it had off) takes
            // the recipe's value too; a key the options do not read is skipped.
            func fingerprint(_ fields: [String: JSONSetting]) -> Data? {
                guard let options = RecipeOptions.decode(fields) else { return nil }
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                return try? encoder.encode(options)
            }
            var before = fingerprint(pasted)
            for (key, value) in shaped.sorted(by: { $0.key < $1.key })
            where key != "renderSettings" && key != "pacing" && pasted[key] != value {
                var trial = pasted
                trial[key] = value
                guard let after = fingerprint(trial), after != before else { continue }
                pasted = trial
                before = after
                changed = true
            }
            if let brief = settings["aiInstructions"]?.string, brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               pasted["aiInstructions"] != nil {
                pasted["aiInstructions"] = nil
                changed = true
            }
            if changed, let encoded = AISettingsJSON.encode(pasted) { pastedSnapshot = encoded }
        }
        AISettingsPreferences.write(fields, kind: .wizard,
                                    scopes: [.options, .prompts], profileName: profileName,
                                    defaults: .standard, recordSnapshot: false)
        // An emptied brief is an answer too; the recipe shape leaves it out.
        if let brief = settings["aiInstructions"]?.string, brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            UserDefaults.standard.set("", forKey: "wizard.aiInstructions")
        }
        if let render: RenderSettings = settings["renderSettings"]?.decodeValue() { runRenderSettings = render }
        if let pacing: EditPacing = settings["pacing"]?.decodeValue() { runPacing = pacing }
        loadCaptionChoices()
        refreshPresetTitle()
    }

    // MARK: - Nano's Open In

    /// The request can be acted on here, now.
    private func nanoOpenReady(_ request: NanoOpenIn.Request) -> Bool {
        store.pendingNanoOpen == request && store.wizardMode == .full && pageVisible
            && store.nanoOpenHosts[.full] == nanoHostID
            && store.nanoOpenIsCurrent(request) && !store.isWizardRunning
            && answersProfile == store.activeProfile.profileName
    }

    /// Loads Nano's reel when it is for the Full wizard and the form is
    /// ready; asks first when that replaces settings made by hand, as Load
    /// Recipe asks.
    func considerNanoOpen() {
        guard let request = store.pendingNanoOpen, request.target == .full, store.wizardMode == .full, pageVisible,
              nanoOpenAsk == nil, !nanoOpenLoading, answersProfile == store.activeProfile.profileName else { return }
        guard store.nanoOpenIsCurrent(request) else { store.pendingNanoOpen = nil; return }
        guard !store.isWizardRunning else { return }
        // Only a mounted instance gets here (onChange may run before onAppear).
        store.nanoOpenHosts[.full] = nanoHostID
        let hand = recipeModel.handChangeCount
        if hand == 0 { loadNanoOpen(request); return }
        nanoOpenAskMessage = hand.map { "\($0) setting\($0 == 1 ? "" : "s") changed by hand \($0 == 1 ? "is" : "are") replaced by Nano's recipe." }
            ?? "The settings are replaced by Nano's recipe; the recipe in use was updated since it was loaded, so changes made by hand cannot be told apart."
        nanoOpenAsk = request
    }

    /// Nano's passages first, as a kept selection; once saved, its recipe
    /// and title, its video as the source; then Settings opens, ready to
    /// Generate. A failed save changes nothing here.
    func loadNanoOpen(_ request: NanoOpenIn.Request) {
        nanoOpenAsk = nil
        guard nanoOpenReady(request), !nanoOpenLoading else { return }
        nanoOpenLoading = true
        store.nanoOpenNotice = nil
        Task {
            defer { nanoOpenLoading = false }
            guard await store.nanoSaveFullSelection(request) != nil else {
                if store.pendingNanoOpen == request { store.nanoOpenCancelled() }
                return
            }
            // The selection is saved. The rest is this tab's state: applied
            // only if this instance is still the one on screen; otherwise
            // the request waits and applies on return, without saving the
            // selection again (review16 #1).
            guard store.pendingNanoOpen == request, store.nanoOpenHosts[.full] == nanoHostID,
                  store.wizardMode == .full else { return }
            store.pendingNanoOpen = nil
            guard store.nanoOpenIsCurrent(request), answersProfile == store.activeProfile.profileName else { return }
            var notes = applyNanoOpen(request)
            // Read right away (review16 #2): applyNanoOpen sets the source
            // the recipe's format needs itself, so nothing waits on onChange.
            if !sourceVideoIDs.contains(request.videoID) {
                // Footage lists only the sources' selections: this one would hide.
                showAllSelections = true
                notes.append("“\(request.videoName)” is not among this recipe's sources (it needs analyzed scenes, or a recording for Podcast Highlights); Nano's passages are in the selection “\(NanoOpenIn.fullSelectionName(request))”, listed under Show All.")
            }
            store.nanoOpenNotice = notes.isEmpty ? nil : NanoOpenNotice(target: .full, text: notes.joined(separator: " "))
            open(.settings)
        }
    }

    /// Nano's recipe and source over whatever this tab was set up for.
    /// Returns notes for what could not be carried.
    private func applyNanoOpen(_ request: NanoOpenIn.Request) -> [String] {
        // Nothing of an earlier idea, paste or hand-off filters the source
        // or overrides the recipe.
        AISettingsPreferences.clearWizardPaste(defaults: .standard)
        entryMode = "footage"
        reviewingIdea = false
        proposedSceneIDs = nil
        enteredWithHandoff = false
        sourcePeopleRaw = ""
        showAllSelections = false
        store.pendingWizardTemplate = nil
        store.pendingWizardPrompt = nil
        if store.pendingRecipe?.express == false { store.pendingRecipe = nil }
        let recipe = store.videoRecipe(id: request.recipeID)
        writeRecipeSettings(NanoOpenIn.fullFields(recipe: recipe, nano: request.settings, defaults: recipeDefaultFields()))
        store.setActiveRecipe(recipe, express: false)
        // The source: the recording (podcast recipes) and the video's Analyze batch.
        nanoHeldSourcePath = request.videoPath
        // The same choice .onChange(of: formatPreset) makes, made now.
        highlightVideoPath = podcastHighlightVideos.contains(where: { $0.id == request.videoID })
            ? request.videoPath : podcastHighlightVideos.first?.path ?? ""
        let runs = activeRunIDs(forVideoIDs: [request.videoID])
        if !runs.isEmpty {
            setSelectedRunIDs(runs)
            limitToSelection = true
            favoritesOnly = false
        }
        // Remembered now as well as on hide.
        WizardMemory.remember(profile: store.activeProfile, renderSettings: runRenderSettings, pacing: runPacing)
        // Full's headline card comes only with Standard branding.
        if NanoOpenIn.fullPlanHeadline(request) != nil, !brandingOverride.resolved().includeHeadline {
            return ["The title is the plan's headline, but the headline card shows only with Standard branding; choose it in Settings to show the title."]
        }
        return []
    }

    /// "Use in AI Wizard" from Resources › Recipes.
    func applyPendingRecipe() {
        guard let pending = store.pendingRecipe, !pending.express, !store.isWizardRunning, !nanoOpenBusy,
              answersProfile == store.activeProfile.profileName,
              let recipe = store.videoRecipe(id: pending.id) else { return }
        store.pendingRecipe = nil
        writeRecipeSettings(VideoRecipes.applied(recipe, over: recipeCapture()))
        store.setActiveRecipe(recipe, express: false)
        open(.settings)
    }

    var reviewWorkflow: WizardWorkflow {
        WizardWorkflow(rawValue: reviewWorkflowRaw) ?? .automatic
    }

    private var selectionReview: Bool { reviewWorkflow != .automatic }

    private var lookRecipe: ReelRecipe {
        store.currentWizardSelection.flatMap { ReelRecipe.recipe(id: $0.selection.recipe) } ?? recipe
    }

    var lookFormPlan: WizardFormPlan { WizardFormPlan(recipe: lookRecipe) }
    /// Per-clip headlines are on, so Fill with AI offers their style fields.
    var lookHeadlinesOn: Bool {
        textMode.output(transcriptsAvailable: lookTranscriptsAvailable, recipe: lookRecipe.id).headlines
    }
    var lookCapabilities: ReelRecipe.Capabilities { lookFormPlan.capabilities }

    var lookHasFightSources: Bool {
        guard lookCapabilities.fightResearch else { return false }
        let planned = store.currentWizardSelection?.bestTake?.plan.footage?.compactMap(\.videoID) ?? []
        let videoIDs = Set(planned.isEmpty ? sourcePool.map(\.videoID) : planned)
        return store.videos.contains { videoIDs.contains($0.id) && $0.type?.supportsFightFeatures == true }
    }

    var lookTranscriptsAvailable: Bool {
        guard let take = store.currentWizardSelection?.bestTake else { return transcriptsAvailable }
        let videoIDs = Set((take.plan.footage ?? []).compactMap(\.videoID))
        return !transcriptVideoIDs.isDisjoint(with: videoIDs)
    }

    func presentationOptions(for selection: WizardSelectionSummary? = nil) -> WizardOptions {
        let selectedRecipe = selection.flatMap { ReelRecipe.recipe(id: $0.selection.recipe) } ?? lookRecipe
        let videoIDs = Set((selection?.bestTake?.plan.footage ?? []).compactMap(\.videoID))
        let available = selection == nil ? lookTranscriptsAvailable : !transcriptVideoIDs.isDisjoint(with: videoIDs)
        // A saved selection's dubs leave out its own videos' spoken
        // language, not the page's current sources'.
        let spoken: [String]? = selection == nil || videoIDs.isEmpty ? nil
            : heardVideos(of: [selection?.bestTake?.plan].compactMap { $0 }).map { store.runSpokenLanguages(videos: $0) } ?? []
        var options = formOptions(spoken: spoken)
        options.formatPreset = selectedRecipe.id
        let text = textMode.output(transcriptsAvailable: available, recipe: selectedRecipe.id)
        options.captionPosition = captionPosition
        options.speakerCaptionPositions = speakerCaptionPositions
        options.captionStyleID = captionStyleID
        options.addCaptions = text.captions
        options.enableTextOverlays = text.headlines
        options.nameTags = selectedRecipe.capabilities.offersCameraFocus && nameTags
        options.nameTagContent = nameTagContent
        options.nameTagStyle = nameTagStyle
        options.nameTagStyleID = nameTagStyleID
        options.nameTagPosition = nameTagPosition
        options.nameTagPlacement = nameTagPlacement.flatMap { CustomPosition.isCustom($0) ? $0 : nil }
        options.headlinePosition = headlinePosition.flatMap { CustomPosition.isCustom($0) ? $0 : nil }
        options.headlineOverlayTemplate = headlineOverlayTemplate.flatMap { $0.isEmpty ? nil : $0 }
        options.headlineStart = headlineStart
        options.headlineDuration = headlineDuration.flatMap { $0 > 0 ? $0 : nil }
        options.watermarkPosition = watermarkPosition.flatMap { CustomPosition.isCustom($0) ? $0 : nil }
        options.safeAreaOnly = safeAreaOnly
        let platforms = safeAreaPlatforms.split(separator: ",").compactMap { SocialPlatform(rawValue: String($0)) }
        options.safeAreaPlatforms = platforms.isEmpty ? nil : platforms
        options.strikeStats = strikeStats
        options.drawnPauses = drawnPauses
        options.removeFillerWords = available && removeFillerWords
        options.strikeHighlightStyle = strikeHighlightStyle == "outline" ? nil : strikeHighlightStyle
        options.strikeHighlights = strikeHighlights
        options.strikeImpactFreeze = strikeImpactFreeze > 0 ? strikeImpactFreeze : nil
        options.strikeSlowMotion = StrikeImpactRules.strength(saved: strikeSlowMotion)
        options.strikeFlash = strikeFlash ? true : nil
        options.strikeUnits = strikeUnits
        options.strikeSpeedCallouts = strikeSpeedCallouts
        options.strikeGrapplingCard = strikeGrapplingCard
        options.strikeRoundCard = strikeRoundCard

        return options.neutralized(for: selectedRecipe)
    }

    var projectSelections: [WizardSelectionSummary] {
        store.wizardSelections.filter { $0.selection.projectID == store.activeProjectID }
    }

    var editingSummary: String {
        let text = textMode.output(transcriptsAvailable: lookTranscriptsAvailable, recipe: lookRecipe.id)
        let effectiveAudio = libraryMusicCount == 0 && audioMode.useMusic ? WizardAudioMode.original : audioMode
        return lookFormPlan.editingSummary(audio: effectiveAudio, captions: text.captions, headlines: text.headlines,
            critique: critiqueLoop, branding: brandingOverride == .savedDefault ? "Brand default" : brandingOverride.title,
            useBRoll: useBRoll)
    }

    /// Videos with at least one Analyze batch, in library order.
    var analyzedVideos: [VideoRecord] {
        let ids = Set(store.analysisRuns.map(\.videoID))
        return store.localVideos.filter { ids.contains($0.id) }
    }

    private func runs(of video: VideoRecord) -> [AnalysisRun] {
        store.analysisRuns.filter { $0.videoID == video.id }
    }

    /// Whether this video's scenes are in the pool: everything contributes
    /// until the run is limited to chosen batches.
    func videoContributes(_ video: VideoRecord) -> Bool {
        WizardFormPlan.videoContributes(runIDs: runs(of: video).map(\.id),
                                        limitToSelection: limitToSelection, selectedRunIDs: selectedRunIDs)
    }

    func toggleVideo(_ video: VideoRecord) {
        let change = WizardFormPlan.togglingVideo(
            runIDs: runs(of: video).map(\.id),
            newestRunID: runs(of: video).max { ($0.createdAt ?? "") < ($1.createdAt ?? "") }?.id,
            allRunsByVideo: Dictionary(grouping: store.analysisRuns, by: \.videoID).mapValues { runs in
                runs.max { ($0.createdAt ?? "") < ($1.createdAt ?? "") }.map { [$0.id] } ?? []
            },
            limitToSelection: limitToSelection, selectedRunIDs: selectedRunIDs)
        limitToSelection = change.limitToSelection
        setSelectedRunIDs(change.selectedRunIDs)
    }

    func recordingSubtitle(_ video: VideoRecord) -> String {
        let exchanges = store.scenes.count {
            $0.videoID == video.id && !$0.excluded && !$0.ignored && $0.tags.contains("podcast-exchange")
        }
        return "\(video.duration.timecode) · \(transcriptVideoIDs.contains(video.id) ? "transcript" : "no transcript") · \(exchanges) exchange\(exchanges == 1 ? "" : "s")"
    }

    func analyzedSubtitle(_ video: VideoRecord) -> String {
        let scenes = sourcePool.count { $0.videoID == video.id }
        let batches = runs(of: video).count
        return "\(video.duration.timecode) · \(scenes) scene\(scenes == 1 ? "" : "s") · \(batches) batch\(batches == 1 ? "" : "es")"
    }

    func recover(_ action: WizardFormPlan.RecoveryAction) {
        switch action {
        case .sources:
            sourceGridExpanded = true
            if store.videos.isEmpty { store.requestedSection = .sources }
            else if capabilities.sources == .scenes { showSourcePicker = true }
            else { sourcesFocused = true }
        case .analyze: store.requestedSection = .analyze
        case .aiSettings:
            settingsTab = "ai"
            openSettings()
        }
    }

    var framingVideo: VideoRecord? {
        store.videos.first { $0.path == highlightVideoPath }
            ?? sourcePool.first.flatMap { scene in store.videos.first { $0.id == scene.videoID } }
    }

    var framingBinding: Binding<Framing> {
        Binding(get: {
            Framing.split(framing) ?? WizardExpressExtras.storedFraming(type: framingVideo?.type ?? .other)
        }, set: { framing = $0.joined })
    }

    private var runSummary: String {
        let selected = selectedSourcePeople
        let names = projectPeople.filter { selected.contains($0.key) }.map(\.displayName)
        let source = capabilities.sources == .podcastRecording
            ? store.videos.first(where: { $0.path == highlightVideoPath })?.filename ?? "the selected recording"
            : names.isEmpty ? "in this project" : "of " + names.joined(separator: ", ")
        return formPlan.runSummary(sceneCount: sourcePool.count, source: source,
            targetSeconds: durationMode.duration ?? (durationMode == .custom ? customDuration : nil),
            highlightCount: highlightMaxCount, highlightSeconds: highlightMaxSeconds,
            captions: textMode.output(transcriptsAvailable: transcriptsAvailable, recipe: formatPreset).captions,
            critique: workflow == .iterate, selectionReview: selectionReview,
            critiqueTargetScore: critiqueTargetScore, critiqueMaxVersions: critiqueMaxVersions)
            + (capabilities.offersCameraFocus ? " · " + framingBinding.wrappedValue.subject.label(type: framingVideo?.type ?? .other) : "")
    }

    func bumperToggle(_ title: String, placement: BumperPlacement, value: Binding<Bool>,
                      bumper: Binding<String>? = nil) -> some View {
        let eligible = store.bumpers.filter { $0.placements.contains(placement) }
        let count = eligible.count
        let help: FieldHelp = switch placement {
        case .intro: WizardFieldHelp.bumperIntro
        case .outro: WizardFieldHelp.bumperOutro
        case .anywhere: WizardFieldHelp.bumperMiddle
        }
        return Group {
            WizardControlRow(title) {
                Toggle(title, isOn: value).disabled(count == 0)
            }
            .fieldHelp(help)
            FormCaption(count == 0 ? "No bumpers allow this placement. Add one in Resources → Bumpers."
                        : "\(count) bumper\(count == 1 ? "" : "s") allow\(count == 1 ? "s" : "") this placement.")
                .formDependent()
            // Express parity: a chosen bumper for this slot; Any keeps the planner's pick.
            if let bumper, value.wrappedValue, !eligible.isEmpty {
                WizardControlRow("\(placement == .intro ? "Intro" : "Outro") bumper") {
                    Picker(title, selection: Binding(
                        get: { eligible.contains { $0.libraryPath == bumper.wrappedValue } ? bumper.wrappedValue : "" },
                        set: { bumper.wrappedValue = $0 })) {
                        Text("Any").lineLimit(1).fixedSize().tag("")
                        ForEach(eligible) { asset in
                            Text(asset.displayName).lineLimit(1).fixedSize().tag(asset.libraryPath)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityLabel("\(title) bumper")
                }
                .formDependent()
            }
        }
    }

    func referenceTemplateChip(_ handoff: WizardTemplateHandoff) -> some View {
        HStack(spacing: 10) {
            if let url = handoff.thumbnailURL {
                CachedImage(url: url, maxPixel: 160)
                    .frame(width: 34, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
            } else {
                RoundedRectangle(cornerRadius: 5)
                    .fill(.quaternary)
                    .frame(width: 34, height: 56)
                    .overlay {
                        Image(systemName: "play.rectangle")
                            .foregroundStyle(.secondary)
                    }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(handoff.label)
                Text("Hook, pacing, and text style will guide this reel.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove Template", systemImage: "xmark.circle.fill") {
                store.pendingWizardTemplate = nil
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .help("Remove this reference template")
        }
    }

    var generationBar: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            Text(generationSummary)
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            // The Generate panel shows it once takes are kept.
            if !cardFlow.settingsRenders {
                ReviewedGenerateBar(panel: .fullWizard, videoIDs: reviewedGenerateVideoIDs)
            }
            if dubsFollowProject, !dubLanguage.isEmpty, !generateMutesSource, generateDubLanguages.isEmpty { NoProjectDubLanguagesNotice() }
            // Earlier highlights: Open one, then Generate again with its settings.
            HStack {
                Spacer(minLength: 0)
                WizardHighlightHistoryBar()
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.spaceM) {
                    generationAction
                    roughCutAction
                    openInEditorAction
                    Spacer(minLength: Theme.spaceS)
                    manualBuildAction
                }
                VStack(alignment: .leading, spacing: Theme.spaceS) {
                    HStack(spacing: Theme.spaceM) {
                        generationAction
                        roughCutAction
                        openInEditorAction
                    }
                    manualBuildAction
                }
            }
        }
        .padding(.horizontal, Theme.spaceL)
        .padding(.vertical, Theme.spaceM)
        .background(.bar)
    }

    var generationSummary: String {
        if needsFootageProposal {
            return "Find matching footage in this project, then review the selection before generating."
        }
        let flow = cardFlow
        if flow.settingsRenders {
            let count = flow.outputCount(oneReel: outputMode == .oneReel)
            return (count == 1 ? "1 video" : "\(count) videos") + " from the kept takes · " + flow.summary(for: .settings)
        }
        return runSummary
    }

    /// What the Generate button does now. The button and Ask AI's Generate
    /// both dispatch on it, so they always run the same operation.
    enum GenerateRoute: Equatable {
        case stopFindingFootage, stopWizard, renderKept, start, findMoments
    }

    var generateRoute: GenerateRoute { generateRoute(flow: cardFlow) }

    func generateRoute(flow: WizardCardFlow) -> GenerateRoute {
        if isFindingFootage { return .stopFindingFootage }
        if store.isWizardRunning { return .stopWizard }
        if flow.settingsRenders { return .renderKept }
        if reviewWorkflow == .automatic || needsFootageProposal || capabilities.sources == .podcastRecording { return .start }
        return .findMoments
    }

    /// The Generate button's enabled state for `generateRoute`.
    var generateEnabled: Bool {
        let flow = cardFlow
        return generateEnabled(route: generateRoute(flow: flow), flow: flow)
    }

    func generateEnabled(route: GenerateRoute, flow: WizardCardFlow) -> Bool {
        switch route {
        case .stopFindingFootage, .stopWizard: false
        case .renderKept: !flow.isBusy && !store.isWizardBatchJobRunning(projectID: store.activeProjectID)
        case .start, .findMoments: canStart
        }
    }

    /// Every kept selection renders (or opens in the Builder), as Express
    /// renders its kept candidates.
    /// A render first checks the transcript reviews of the kept takes'
    /// videos; `languages` is the split button's choice (nil: every language).
    func renderKeptSelections(mode: WizardBatchMode = .render, languages: [LanguageTarget]? = nil) {
        let options = presentationOptions()
        let oneReel = outputMode == .oneReel
        let selectionIDs = Set(visibleSelections.map(\.id))
        let allDubs = options.effectiveDubLanguages
        let render = { [store] (skipped: Set<String>) in
            store.generateWizardSelections(options: options, oneReel: oneReel, selectionIDs: selectionIDs, mode: mode,
                languages: UnreviewedTranscriptNotice.targets(requested: languages, allDubs: allDubs, skipping: skipped))
        }
        guard mode == .render else { render([]); return }
        // A dub checks voices first; the dubbing alert's Skip drops a language.
        store.generateCheckingTranscripts(panel: .fullWizard, videos: keptTakeVideos, captions: options.addCaptions,
                                          dubLanguages: (languages ?? LanguageTarget.all(for: options)).compactMap(\.dubLanguage),
                                          lipSync: options.lipSync == true,
                                          generateSkipping: render)
    }

    /// The videos heard in `plans`, read as `WizardEngine.renderSelection`
    /// reads them: the clips' sources only, not a layout block's muted
    /// other areas. Nil when one is not in this library, so its language
    /// is unknown and no dub is left out (the render reads it the same way).
    func heardVideos(of plans: [WizardPlan]) -> [VideoRecord]? {
        var ids = Set<Int64>()
        for plan in plans {
            let heard = Set(plan.clips.map(\.sceneID))
            for reference in plan.footage ?? [] {
                guard let video = reference.videoID else { continue }
                // A reference without a scene cannot be told apart: it counts.
                if reference.sceneID.map(heard.contains) ?? true { ids.insert(video) }
            }
        }
        let videos = store.videos.filter { ids.contains($0.id) }
        return videos.count == ids.count ? videos : nil
    }

    /// The source videos of the kept takes Generate renders.
    var keptTakeVideos: [VideoRecord] {
        let ids = Set(visibleSelections.filter { $0.selection.bestTakeID != nil }
            .flatMap { ($0.bestTake?.plan.footage ?? []).compactMap(\.videoID) })
        return store.videos.filter { ids.contains($0.id) }
    }

    /// The videos Generate checks now, by route: the kept takes' when it
    /// renders them, else the source pool's. The "Transcripts reviewed" bar
    /// shows only for a held Generate on the same videos.
    var reviewedGenerateVideoIDs: Set<Int64> {
        cardFlow.settingsRenders ? Set(keptTakeVideos.map(\.id)) : sourceVideoIDs.intersection(store.videos.map(\.id))
    }

    /// The dub languages the look makes; empty with dub off.
    /// Never the sources' own language, even on a fixed list, and none when
    /// the reel mutes its source (no speech to dub): the voice and review
    /// checks ask only for what the render makes.
    var generateDubLanguages: [String] {
        generateDubLanguages(spoken: dubSpokenLanguages, mutesSource: generateMutesSource)
    }

    /// The dub languages a run on videos spoken in `spoken` makes, none
    /// when it mutes its source. `formOptions` passes the mute it sets, so
    /// the options never read a stale music count.
    func generateDubLanguages(spoken: [String], mutesSource: Bool) -> [String] {
        guard !dubLanguage.isEmpty, !mutesSource else { return [] }
        let fixed = WizardDubLanguagesStorage.resolved(json: dubLanguagesJSON, single: dubLanguage)
        return LanguageTarget.runDubLanguages(from: dubsFollowProject ? dubLanguagesFromRaw : nil, fixed: fixed,
                                              project: store.projectLanguages, spoken: spoken)
    }

    /// The reel plays music only (`formOptions` sets `muteSource` the same way).
    var generateMutesSource: Bool { audioMode.muteSource && audioMode.useMusic && libraryMusicCount > 0 }

    /// Open in Editor shows only when Generate renders saved takes.
    var openInEditorShown: Bool { generateRoute == .renderKept }
    var openInEditorEnabled: Bool { openInEditorShown && generateEnabled }

    /// Open in Editor, next to Generate: the kept takes as Builder timelines
    /// with every Settings choice applied. Only when Generate renders saved
    /// takes; the AI planning modes have nothing to open yet.
    @ViewBuilder var openInEditorAction: some View {
        if openInEditorShown {
            let flow = cardFlow
            Button {
                renderKeptSelections(mode: .openInEditor)
            } label: {
                Label("Open in Editor", systemImage: "hammer")
            }
            .labelStyle(.iconOnly).controlSize(.large)
            .disabled(!openInEditorEnabled)
            .help(flow.outputCount(oneReel: outputMode == .oneReel) == 1
                  ? "Open in Editor: build the kept take as a Builder timeline with these settings, without rendering"
                  : "Open in Editor: build \(flow.outputCount(oneReel: false)) Builder timelines, one per kept selection, without rendering")
        }
    }

    /// Preview, next to Generate: the kept takes rendered small and plain so
    /// framing and focus can be checked in motion before the final render.
    @ViewBuilder var roughCutAction: some View {
        if openInEditorShown {
            let flow = cardFlow
            Button {
                renderKeptSelections(mode: .roughCut)
            } label: {
                Text("Preview").lineLimit(1).fixedSize()
            }
            .controlSize(.large)
            .disabled(!openInEditorEnabled)
            .help(flow.outputCount(oneReel: outputMode == .oneReel) == 1
                  ? "Preview: a quick small render of the kept take to check framing and focus in motion, without \(WizardRoughCut.leftOut); nothing is saved"
                  : "Preview: quick small renders of the \(flow.outputCount(oneReel: false)) kept selections to check framing and focus in motion, without \(WizardRoughCut.leftOut); nothing is saved")
        }
    }

    @ViewBuilder var generationAction: some View {
        switch generateRoute {
        case .stopFindingFootage:
            Button("Stop finding footage", role: .destructive) { store.cancelGenerateRequest() }
                .lineLimit(1).fixedSize()
        case .stopWizard:
            Button(role: .destructive) { store.cancelWizard() } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .controlSize(.large).lineLimit(1).fixedSize()
        case .renderKept:
            let flow = cardFlow
            let count = flow.outputCount(oneReel: outputMode == .oneReel)
            let dubs = generateDubLanguages
            if dubs.isEmpty {
                Button {
                    renderKeptSelections()
                } label: {
                    Label(flow.generateTitle(oneReel: outputMode == .oneReel), systemImage: "film")
                }
                .controlSize(.large).lineLimit(1).fixedSize()
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!generateEnabled)
                .help(count == 1 ? "Render one video from the kept take"
                      : "Render \(count) videos, one per kept selection")
            } else {
                GenerateLanguagesButton(reelCount: count, icon: "film", controlSize: .large,
                                        shortcut: KeyboardShortcut(.return, modifiers: .command),
                                        help: count == 1 ? "Render the kept take in every language"
                                            : "Render \(count) videos, one per kept selection, in every language",
                                        videoIDs: keptTakeVideos.map(\.id), dubLanguages: dubs) { languages in
                    renderKeptSelections(languages: languages)
                }
                .disabled(!generateEnabled)
            }
        case .start:
            let dubs = generateDubLanguages
            // Only the direct render splits; Find footage and Find highlights stay plain.
            if !needsFootageProposal, capabilities.sources != .podcastRecording, !dubs.isEmpty {
                GenerateLanguagesButton(icon: "wand.and.stars", controlSize: .large,
                                        shortcut: KeyboardShortcut(.return, modifiers: .command),
                                        help: "Plan and render the reel in every language",
                                        videoIDs: Array(sourceVideoIDs).sorted(), dubLanguages: dubs) { languages in
                    startGeneration(languages: languages)
                }
                .disabled(!generateEnabled)
            } else {
                Button {
                    startGeneration()
                } label: {
                    Label(needsFootageProposal ? "Find footage" : (capabilities.sources == .podcastRecording ? "Find highlights" : "Generate reel"), systemImage: "wand.and.stars")
                }
                .controlSize(.large).lineLimit(1).fixedSize()
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!generateEnabled)
            }
        case .findMoments:
            Button("Find the moments", systemImage: "wand.and.stars", action: findMoments)
                .controlSize(.large).lineLimit(1).fixedSize()
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!generateEnabled)
        }
    }

    @ViewBuilder var manualBuildAction: some View {
        if capabilities.sources == .scenes {
            Button("Build manually…") { showManualBuild = true }
                .lineLimit(1).fixedSize()
                .disabled(!canGenerate || isFindingFootage || store.isManualBuildRendering)
                .help("Build this reel yourself from the same source selection, scene by scene")
        }
    }

    @ViewBuilder var copiedSourceRestrictions: some View {
        if let copied = copiedOptions, copied.sourcesRestricted {
            VStack(alignment: .leading, spacing: 6) {
                if copied.sourceSceneSelection {
                    restrictionChip("Copied scenes: \(copied.sourceSceneIDs.count)") {
                        updateCopiedOption("sourceSceneSelection", .bool(false))
                        updateCopiedOption("sourceSceneIDs", .array([]))
                        updateCopiedOption("sourcesRestricted", .bool(false))
                    }
                } else if !copied.sourceVideoPaths.isEmpty {
                    ForEach(copied.sourceVideoPaths.sorted(), id: \.self) { path in
                        restrictionChip("Copied video: " + URL(fileURLWithPath: path).lastPathComponent) {
                            let remaining = copied.sourceVideoPaths.subtracting([path])
                            updateCopiedOption("sourceVideoPaths", .array(remaining.sorted().map { .string($0) }))
                            if remaining.isEmpty { updateCopiedOption("sourcesRestricted", .bool(false)) }
                        }
                    }
                } else {
                    restrictionChip("Copied Analyze batches: \(copied.selectedRunIDs.count)") {
                        updateCopiedOption("sourcesRestricted", .bool(false))
                    }
                }
            }
        }
    }

    func restrictionChip(_ title: String, remove: @escaping () -> Void) -> some View {
        HStack {
            Label(title, systemImage: "line.3.horizontal.decrease.circle")
                .font(.caption).lineLimit(1)
            Button("Remove restriction", systemImage: "xmark.circle.fill", action: remove)
                .labelStyle(.iconOnly).buttonStyle(.borderlessHover)
        }
    }

    var sourceSummary: String {
        var summary: String
        if limitToSelection {
            summary = selectedRunIDs.isEmpty
                ? "Choose Analyze batches"
                : "\(selectedRunIDs.count) Analyze batch\(selectedRunIDs.count == 1 ? "" : "es")"
        } else if favoritesOnly {
            summary = "Favorite scenes"
        } else {
            summary = proposedSceneIDs != nil ? "Footage matched to your idea"
                : copiedOptions?.sourcesRestricted == true ? "Copied source selection" : "All analyzed scenes"
        }

        let selected = selectedSourcePeople
        let names = projectPeople
            .filter { selected.contains($0.key) }
            .map(\.displayName)
        if !names.isEmpty {
            summary += " · " + names.prefix(2).joined(separator: ", ")
            if names.count > 2 { summary += " +\(names.count - 2)" }
        }
        return summary
    }

    var framingStatus: String {
        let pool = sourcePool
        let counts = framingCountMemo(sourcePoolKey) {
            let wideScenes = pool.filter(\.wide)
            return (wideScenes.count, wideScenes.filter { $0.centerStagePath != nil }.count)
        }
        guard counts.wide > 0 else {
            return "No wide scenes in this source selection."
        }
        if counts.saved == counts.wide {
            return "Framing: all \(counts.saved) wide scenes use their saved 9:16 framing."
        }
        return "Framing: \(counts.saved) of \(counts.wide) wide scenes use saved 9:16 framing; the rest use an automatic crop."
    }

    /// Shared source policy for both AI planning and the manual alternative.
    /// Memoized because the form reads the eligible selection in several rows.
    var sourcePool: [SceneRecord] {
        let key = sourcePoolKey
        return sourcePoolMemo(key) { computeSourcePool(personTags: key.personTags) }
    }

    private var sourcePoolKey: SourcePoolKey {
        let selected = selectedSourcePeople
        let personTags = Set(store.people
            .filter { selected.contains($0.key) }
            .map(\.tag))
        return SourcePoolKey(scenesVersion: store.scenesVersion,
                                favoritesOnly: favoritesOnly,
                                limitToSelection: limitToSelection,
                                selectedRunIDsRaw: selectedRunIDsRaw,
                                personTags: personTags, recipeID: recipe.id, stackLevel: stackLevelRaw, proposedSceneIDs: proposedSceneIDs,
                                pastedSnapshot: pastedSnapshot)
    }

    private func computeSourcePool(personTags: Set<String>) -> [SceneRecord] {
        let copied = AISettingsJSON.decode(WizardOptions.self, pastedSnapshot)
        let explicitSources = (limitToSelection && !selectedRunIDs.isEmpty) || copied?.sourceSceneSelection == true || !(copied?.selectedRunIDs.isEmpty ?? true)
        var pool = (explicitSources ? store.historyScenes : store.scenes).filter { !$0.excluded && !$0.ignored }
        if let copied, copied.sourcesRestricted {
            pool = pool.filter { copied.includesCopiedSource($0) }
        }
        if let proposedSceneIDs { pool = pool.filter { proposedSceneIDs.contains($0.id) } }
        if limitToSelection {
            let runIDs = selectedRunIDs
            pool = pool.filter { $0.runID.map(runIDs.contains) ?? false }
        }
        pool = SceneStacks.tops(pool, level: .from(stackLevelRaw))
        if favoritesOnly {
            pool = pool.filter(\.favorite)
        }

        if !personTags.isEmpty {
            pool = pool.filter { !personTags.isDisjoint(with: $0.tags) }
        }
        if recipe.id == ReelRecipe.podcast.id {
            pool = WizardEngine.podcastScenes(pool, log: { _ in })
        }
        let positivelyRated = pool.filter { !($0.gradeCount > 0 && ($0.gradeAverage ?? 5) <= 2) }
        return positivelyRated.isEmpty ? pool : positivelyRated
    }

    /// The manual wizard proposes focused beats from the same source pool.
    private var manualBuildPool: [SceneRecord] {
        var pool = sourcePool
        let byVideo = Dictionary(grouping: pool, by: \.videoID)
        pool = pool.filter { scene in
            guard let group = byVideo[scene.videoID] else { return true }
            return !group.contains {
                $0.id != scene.id
                    && $0.startTime >= scene.startTime - 0.25
                    && $0.endTime <= scene.endTime + 0.25
                    && $0.duration <= scene.duration - 1.0
            }
        }
        pool = SceneStacks.tops(pool, level: .from(stackLevelRaw))

        func rank(_ scene: SceneRecord) -> Double {
            var value = scene.score ?? scene.excitement.map { $0 * 10 } ?? -1
            if scene.tags.contains(where: { $0.hasPrefix("highlight") }) { value += 5 }
            return value
        }

        if pool.contains(where: { rank($0) >= 0 }) {
            let groups = Dictionary(grouping: pool) { $0.runID ?? -1 }
            let batchCount = max(1, groups.count)
            let totalBudget = max(Double(manualTargetDuration) * 4, 60)
            let perBatchBudget = max(totalBudget / Double(batchCount), 30)
            let perBatchMinimum = max(12 / batchCount, 6)
            var shortlist: [SceneRecord] = []
            for scenes in groups.values {
                var total = 0.0
                var kept = 0
                for scene in scenes.sorted(by: { rank($0) > rank($1) }) {
                    if total >= perBatchBudget, kept >= perBatchMinimum { break }
                    shortlist.append(scene)
                    total += scene.duration
                    kept += 1
                }
            }
            pool = shortlist
        }

        return pool.sorted {
            if $0.videoID != $1.videoID { return $0.videoID < $1.videoID }
            return $0.startTime < $1.startTime
        }
    }

    private func refreshMusicCount() {
        musicFolders = WizardEngine.musicFolders()
        libraryMusicCount = WizardEngine.availableMusic().count
        // A folder that was renamed or emptied falls back to the library.
        if !musicFolderRaw.isEmpty,
           let resolved = AssetStore.resolveFolderName(musicFolderRaw, of: .music),
           resolved != musicFolderRaw {
            musicFolderRaw = resolved
        }
        musicTracks = WizardEngine.availableMusic(inFolder: musicFolderRaw).map(\.name)
        musicCount = musicTracks.count
        if !musicTrackRaw.isEmpty && !musicTracks.contains(musicTrackRaw) { musicTrackRaw = "" }
        overlayTemplates = OverlayTemplateStore.list().map(\.name)
    }

    private func migrateLegacySelections() {
        let defaults = UserDefaults.standard
        WizardDefaults.migrateLegacy(defaults: defaults)
        if defaults.string(forKey: "wizard.outcome") == nil {
            outcomeRaw = WizardFormPlan.outcome(recipe: recipe, critiqueLoop: critiqueLoop).rawValue
        }
        critiqueLoop = workflow == .iterate
        critiqueTargetScore = min(95, max(60, critiqueTargetScore))
        critiqueMaxVersions = min(5, max(2, critiqueMaxVersions))
        audioModeRaw = WizardDefaults.audioMode(defaults: defaults).rawValue
        textModeRaw = WizardDefaults.textMode(defaults: defaults).rawValue
        durationModeRaw = WizardDefaults.durationMode(defaults: defaults).rawValue
        layoutModeRaw = WizardLayoutMode(rawValue: defaults.string(forKey: WizardDefaults.layoutModeKey) ?? "")?.rawValue
            ?? WizardLayoutMode.automatic.rawValue
        brandingOverrideRaw = WizardDefaults.brandingOverride(defaults: defaults).rawValue

        // Learned categories used to appear as recipes. Keep the person's
        // intent, but put it in the optional style reference where it belongs.
        if formatPreset.hasPrefix("cat:") {
            if tastePreset.isEmpty { tastePreset = formatPreset }
            formatPreset = "custom"
        }
    }

    // MARK: - Ask AI

    /// What Ask AI reads from the full Wizard (WizardAssistant.FullPage):
    /// the Source card's resolved selection, the kept takes it shows and
    /// the presentation the run will apply.
    var assistantPage: WizardAssistant.FullPage {
        var page = WizardAssistant.FullPage()
        page.projectID = store.activeProjectID
        if capabilities.sources == .podcastRecording {
            page.sourceSummary = store.videos.first { $0.path == highlightVideoPath }?.filename ?? "Choose a recording"
            page.poolScenes = store.scenes.count { scene in sourceVideoIDs.contains(scene.videoID) }
        } else {
            page.sourceSummary = sourceSummary
            page.poolScenes = sourcePool.count
        }
        page.poolVideos = sourceVideoIDs.count
        page.keptTakes = visibleSelections.count { $0.selection.bestTakeID != nil }
        page.presentation = assistantPresentation
        let flow = cardFlow
        let route = generateRoute(flow: flow)
        page.canGenerate = generateEnabled(route: route, flow: flow)
        page.canOpenInEditor = route == .renderKept && page.canGenerate
        return page
    }

    /// The choices `presentationOptions()` will apply, read from the same
    /// answers (without its music-library scan).
    private var assistantPresentation: WizardAssistant.FullPresentation {
        var p = WizardAssistant.FullPresentation()
        let text = textMode.output(transcriptsAvailable: lookTranscriptsAvailable, recipe: lookRecipe.id)
        p.captions = text.captions
        p.headlines = text.headlines
        p.nameTags = lookCapabilities.offersCameraFocus && nameTags
        p.safeAreaOnly = safeAreaOnly
        p.safeAreaPlatforms = safeAreaPlatforms.split(separator: ",").map(String.init)
        p.useBRoll = useBRoll
        p.critiqueLoop = critiqueLoop
        p.music = audioMode.useMusic && libraryMusicCount > 0
        p.muteSource = audioMode.muteSource && p.music
        p.musicTrack = musicTrackRaw.isEmpty ? nil : musicTrackRaw
        p.captionStyle = captionStyleID.map { id in
            (store.activeProfile.captionStyles ?? []).first { $0.id.uuidString == id }?.name ?? id
        }
        p.captionPosition = captionPosition
        p.dubLanguage = dubLanguage.isEmpty ? nil : dubLanguage
        p.overlayStyle = overlayStyleRaw.isEmpty ? nil : overlayStyleRaw
        p.branding = brandingOverride == .savedDefault ? nil : brandingOverride.title
        p.format = effectiveRenderSettings.preset.label
        p.strikeStats = strikeStats
        p.drawnPauses = drawnPauses
        p.removeFillerWords = removeFillerWords
        p.strikeHighlightStyle = strikeHighlightStyle == "outline" ? nil : strikeHighlightStyle
        p.strikeHighlights = strikeHighlights
        p.strikeImpactFreeze = strikeImpactFreeze > 0 ? strikeImpactFreeze : nil
        p.strikeSlowMotion = StrikeImpactRules.strength(saved: strikeSlowMotion)
        p.strikeFlash = strikeFlash ? true : nil
        p.fightResearch = useFightResearch
        p.favoritesOnly = favoritesOnly
        let people = selectedSourcePeople
        p.people = projectPeople.filter { people.contains($0.key) }.map(\.displayName)
        return p
    }

    /// The same calls Generate, Open in Editor and the history bar make,
    /// through the same route and checks as the buttons.
    private func runAssistantCommand(_ command: AssistantCommand) {
        if let patch = command.settings { WizardAssistant.applyFull(patch) }
        // The rough cut sheet's Apply (and its Generate): the sheet's framing
        // becomes the page's before anything runs.
        if command.actionID == WizardAssistant.applyFramingAction || command.actionID == WizardAssistant.generateWithFramingAction,
           let value = Framing.split(command.text) {
            framing = value.joined
        }
        switch command.actionID {
        case "wizard.generate", WizardAssistant.generateWithFramingAction:
            guard generateEnabled else {
                store.presentNotice("Ask AI", generateUnavailableMessage)
                return
            }
            switch generateRoute {
            case .renderKept: renderKeptSelections()
            case .start: startGeneration()
            case .findMoments: findMoments()
            case .stopFindingFootage, .stopWizard: break
            }
        case WizardAssistant.applyFramingAction:
            break
        case "wizard.openInEditor", "wizard.roughCut":
            guard openInEditorEnabled else {
                store.presentNotice("Ask AI", openInEditorShown ? generateUnavailableMessage
                                    : "\(command.actionID == "wizard.roughCut" ? "Preview" : "Open in Editor") needs kept takes. Keep a take in Footage first.")
                return
            }
            renderKeptSelections(mode: command.actionID == "wizard.roughCut" ? .roughCut : .openInEditor)
        case "wizard.history":
            // The history bar sits with Generate under Settings.
            open(.settings)
        default:
            break
        }
    }

    private var generateUnavailableMessage: String {
        switch generateRoute {
        case .stopFindingFootage: "The Wizard is finding footage. Wait for it, or press Stop."
        case .stopWizard: "The Wizard is already working."
        case .renderKept: "Wait for the current render or Open in Editor to finish, then press Generate."
        case .start, .findMoments: "Choose sources and footage first, then press Generate."
        }
    }

    /// `languages` is the split button's choice (nil: every language). The
    /// direct render checks the source videos' transcript reviews first.
    func startGeneration(languages: [LanguageTarget]? = nil) {
        if needsFootageProposal {
            guard canStart else { return }
            store.proposeFootage(for: aiInstructions)
            return
        }
        if capabilities.sources == .podcastRecording {
            runWizard()
            return
        }
        guard canGenerate, !isFindingFootage else { return }
        let options = formOptions()
        let videoIDs = sourceVideoIDs
        let allDubs = options.effectiveDubLanguages
        // A dub checks voices first; the dubbing alert's Skip drops a language.
        store.generateCheckingTranscripts(panel: .fullWizard, videos: store.videos.filter { videoIDs.contains($0.id) },
                                          captions: options.addCaptions,
                                          dubLanguages: (languages ?? LanguageTarget.all(for: options)).compactMap(\.dubLanguage),
                                          lipSync: options.lipSync == true) { skipped in
            // The options checked, not the form read again: project languages
            // changed while a prompt held the run do not reach it.
            dispatchGeneration(languages: UnreviewedTranscriptNotice.targets(requested: languages, allDubs: allDubs, skipping: skipped),
                               options: options)
        }
    }

    private func dispatchGeneration(languages: [LanguageTarget]?, options: WizardOptions) {
        if store.settings.ai.mutedDispatchPlans.contains(DispatchOperation.generate.rawValue) {
            runWizard(languages: languages, options: options)
            store.appendLog(\.wizardLog, ["Model-plan prompt is muted — reset Smart Dispatcher in Settings → AI to show it again."])
        } else {
            pendingDispatch = PendingDispatch(operation: .generate) {
                runWizard(languages: languages, options: options)
            }
        }
    }

    private func applyPromptHandoff(_ handoff: WizardPromptHandoff) {
        if handoff.proposesFootage {
            guard handoff.statusMessage == nil else { return }
            reviewingIdea = true
            open(.source)
            sourcesFocused = true
            proposedSceneIDs = handoff.proposedSceneIDs ?? []
            limitToSelection = false
            favoritesOnly = false
            sourcePeopleRaw = ""
            updateCopiedOption("sourcesRestricted", .bool(false))
            aiInstructions = handoff.description
            if capabilities.sources == .podcastRecording {
                highlightVideoPath = store.videos.first { handoff.videoIDs.contains($0.id) }?.path ?? ""
            }
            return
        }
        enteredWithHandoff = true
        open(.source)
        proposedSceneIDs = nil
        if !handoff.runIDs.isEmpty || !handoff.videoIDs.isEmpty {
            formatPreset = WizardFormPlan.recipeForSceneHandoff(
                current: recipe, lastSceneRecipeID: lastSceneRecipeID).id
        }
        if !handoff.runIDs.isEmpty {
            setSelectedRunIDs(handoff.runIDs)
            limitToSelection = true
            favoritesOnly = false
        } else if !handoff.videoIDs.isEmpty {
            setSelectedRunIDs(activeRunIDs(forVideoIDs: handoff.videoIDs))
            limitToSelection = true
            favoritesOnly = false
        }
        if !handoff.personKeys.isEmpty {
            sourcePeopleRaw = handoff.personKeys.sorted().joined(separator: ",")
        }

        guard let parsed = handoff.parsed else {
            aiInstructions = ([tagFilterLine(handoff.tags), handoff.description]
                .compactMap { $0 }).joined(separator: "\n")
            return
        }

        if let duration = parsed.targetDurationSeconds {
            customDuration = WizardDefaults.clampedCustomDuration(duration)
            durationModeRaw = WizardDurationMode.custom.rawValue
        }
        if capabilities.offersCameraFocus, let framing = parsed.highlightFraming {
            framingBinding.wrappedValue.subject = Framing.Subject.legacy(framing)
        }
        if capabilities.bRoll, let enabled = parsed.useBRoll { useBRoll = enabled }
        if let useMusic = parsed.useMusic {
            if useMusic, audioMode == .original {
                audioModeRaw = WizardAudioMode.mix.rawValue
            } else if !useMusic {
                audioModeRaw = WizardAudioMode.original.rawValue
            }
        }
        if let folder = parsed.musicFolder {
            musicFolderRaw = folder
            refreshMusicCount()
        }
        applyParsedTextOptions(captions: parsed.addCaptions,
                               headlines: parsed.enableTextOverlays)
        if let template = parsed.overlayTemplate { overlayTemplateRaw = template }

        var lines: [String] = []
        let contentTags = handoff.tags + parsed.contentTags.filter { !handoff.tags.contains($0) }
        if let tagLine = tagFilterLine(contentTags) {
            lines.append(tagLine)
        }
        if !parsed.residualInstructions.isEmpty {
            lines.append(parsed.residualInstructions)
        }
        aiInstructions = lines.joined(separator: "\n")
    }

    private func applyParsedTextOptions(captions: Bool?, headlines: Bool?) {
        switch (captions, headlines) {
        case let (.some(captions), .some(headlines)):
            switch (captions, headlines) {
            case (true, true): textModeRaw = WizardTextMode.both.rawValue
            case (true, false): textModeRaw = WizardTextMode.captions.rawValue
            case (false, true): textModeRaw = WizardTextMode.headlines.rawValue
            case (false, false): textModeRaw = WizardTextMode.none.rawValue
            }
        case (.some(true), nil):
            textModeRaw = WizardTextMode.captions.rawValue
        case (nil, .some(true)):
            textModeRaw = WizardTextMode.headlines.rawValue
        case (.some(false), nil), (nil, .some(false)), (nil, nil):
            break
        }
    }

    private func tagFilterLine(_ tags: [String]) -> String? {
        tags.isEmpty ? nil
            : "Only use footage tagged: \(tags.joined(separator: ", ")). Skip everything else."
    }

    func updateCopiedOption(_ key: String, _ value: JSONSetting) {
        guard var settings = AISettingsJSON.decode([String: JSONSetting].self, pastedSnapshot) else { return }
        settings[key] = value
        pastedSnapshot = AISettingsJSON.encode(settings) ?? ""
    }

    func findMoments() {
        if needsFootageProposal { startGeneration(); return }
        guard canGenerate, !isFindingFootage else { return }
        let options = formOptions()
        if capabilities.sources == .podcastRecording { store.runWizard(options: store.stampingRecipe(options, express: false)) }
        else { store.findWizardMoments(options: store.stampingRecipe(options, express: false), presentReview: false) }
    }

    /// `options`: the run as Generate checked it; nil reads the form now.
    private func runWizard(languages: [LanguageTarget]? = nil, options checked: WizardOptions? = nil) {
        guard canGenerate, !isFindingFootage else { return }
        var options = checked ?? formOptions()
        options.workflow = .automatic
        store.runWizard(options: store.stampingRecipe(options, express: false), languages: languages)
    }

    /// `spoken`: the run's spoken language when it is not the page's
    /// sources' (a saved selection's videos); nil reads the page.
    private func formOptions(spoken: [String]? = nil) -> WizardOptions {

        let musicAvailable = !WizardEngine.availableMusic().isEmpty
        let audio = audioMode
        let text = textMode.output(transcriptsAvailable: transcriptsAvailable, recipe: formatPreset)
        let branding = resolvedBranding
        let pasted = AISettingsJSON.decode(WizardOptions.self, UserDefaults.standard.string(forKey: AISettingsPreferences.snapshotKey))
        var options = pasted ?? WizardOptions()
        options.stackLevel = stackLevelRaw
        options.modelOverride = copiedModelOverride.isEmpty ? nil : copiedModelOverride
        options.useMusic = audio.useMusic && musicAvailable
        options.musicFolder = options.useMusic && !musicFolderRaw.isEmpty ? musicFolderRaw : nil
        options.renderSettings = effectiveRenderSettings
        options.pacing = effectivePacing
        // Resolved now: a project's languages are read when Generate starts.
        let dubs = generateDubLanguages(spoken: spoken ?? dubSpokenLanguages, mutesSource: audio.muteSource && options.useMusic)
        options.dubLanguage = dubs.first
        options.dubLanguages = dubs.isEmpty ? nil : dubs
        options.dubLanguagesFrom = !dubLanguage.isEmpty && dubsFollowProject ? LanguageTarget.fromProject : nil
        options.lipSync = !dubs.isEmpty && lipSync ? true : nil
        options.dubRoomSound = !dubs.isEmpty && dubRoomSound ? true : nil
        options.dubContext = !dubs.isEmpty && dubContext ? true : nil
        options.dubExpressive = !dubs.isEmpty && dubExpressive ? true : nil
        options.reelSpeed = ReelSpeed.valid(reelSpeed)
        options.workflow = reviewWorkflow
        options.projectID = store.activeProjectID
        options.musicTrack = musicTrackRaw.isEmpty ? nil : musicTrackRaw
        options.overlayStyle = overlayStyleRaw.isEmpty ? nil : overlayStyleRaw
        options.pinnedOverlayTemplate = overlayTemplateRaw.isEmpty ? nil : overlayTemplateRaw
        options.overlayAnimation = overlayAnimationRaw.isEmpty ? nil : overlayAnimationRaw
        options.overlayPlacement = overlayPlacementRaw.isEmpty ? nil : overlayPlacementRaw
        options.muteSource = audio.muteSource && options.useMusic
        options.captionPosition = captionPosition
        options.speakerCaptionPositions = speakerCaptionPositions
        options.captionStyleID = captionStyleID
        options.addCaptions = text.captions
        options.enableTextOverlays = text.headlines
        options.nameTags = capabilities.offersCameraFocus && nameTags
        options.nameTagContent = nameTagContent
        options.nameTagStyle = nameTagStyle
        options.nameTagStyleID = nameTagStyleID
        options.nameTagPosition = nameTagPosition
        options.nameTagPlacement = nameTagPlacement.flatMap { CustomPosition.isCustom($0) ? $0 : nil }
        options.headlinePosition = headlinePosition.flatMap { CustomPosition.isCustom($0) ? $0 : nil }
        options.headlineOverlayTemplate = headlineOverlayTemplate.flatMap { $0.isEmpty ? nil : $0 }
        options.headlineStart = headlineStart
        options.headlineDuration = headlineDuration.flatMap { $0 > 0 ? $0 : nil }
        options.watermarkPosition = watermarkPosition.flatMap { CustomPosition.isCustom($0) ? $0 : nil }
        options.safeAreaOnly = safeAreaOnly
        let platforms = safeAreaPlatforms.split(separator: ",").compactMap { SocialPlatform(rawValue: String($0)) }
        options.safeAreaPlatforms = platforms.isEmpty ? nil : platforms
        options.strikeStats = strikeStats
        options.drawnPauses = drawnPauses
        options.removeFillerWords = transcriptsAvailable && removeFillerWords
        options.strikeHighlightStyle = strikeHighlightStyle == "outline" ? nil : strikeHighlightStyle
        options.strikeHighlights = strikeHighlights
        options.strikeImpactFreeze = strikeImpactFreeze > 0 ? strikeImpactFreeze : nil
        options.strikeSlowMotion = StrikeImpactRules.strength(saved: strikeSlowMotion)
        options.strikeFlash = strikeFlash ? true : nil
        options.strikeUnits = strikeUnits
        options.strikeSpeedCallouts = strikeSpeedCallouts
        options.strikeGrapplingCard = strikeGrapplingCard
        options.strikeRoundCard = strikeRoundCard

        options.framing = framingBinding.wrappedValue
        options.screenCropLayouts = WizardDefaults.screenCropLayouts(for: layoutMode)
        options.allowedTransitions = pasted?.allowedTransitions ?? WizardOptions.allowedTransitionsFromDefaults()
        options.useFightResearch = pasted?.useFightResearch ?? useFightResearch
        options.aiInstructions = aiInstructions
        options.targetDurationSeconds = durationMode.duration
            ?? (durationMode == .custom ? WizardDefaults.clampedCustomDuration(customDuration) : nil)
        options.formatPreset = formatPreset
        options.useBRoll = useBRoll
        options.brollInstructions = brollInstructions
        options = WizardFormPlan.applyingOutcome(workflow, to: options)
        options.critiqueTargetScore = critiqueTargetScore
        options.critiqueMaxVersions = critiqueMaxVersions
        options.tastePreset = tastePreset.isEmpty ? nil : tastePreset
        options.includeWatermark = pasted?.includeWatermark ?? branding.includeWatermark
        options.includeHeadline = pasted?.includeHeadline ?? branding.includeHeadline
        options.includeOutro = pasted?.includeOutro ?? branding.includeOutro
        options.includeIntroBumper = pasted?.includeIntroBumper ?? includeIntroBumper
        options.includeOutroBumper = pasted?.includeOutroBumper ?? includeOutroBumper
        options.includeMiddleBumper = pasted?.includeMiddleBumper ?? includeMiddleBumper
        options.selectedRunIDs = limitToSelection ? selectedRunIDs : []
        options.favoritesOnly = favoritesOnly

        let eligibleKeys = Set(eligibleSourcePeople.map(\.key))
        options.sourcePeople = Array(selectedSourcePeople).sorted()
            .filter(eligibleKeys.contains)

        if let handoff = store.pendingWizardTemplate {
            options.templateJSON = handoff.templateJSON
            options.templateLabel = handoff.label
        }
        if store.pendingWizardPrompt?.proposesFootage != true, let parsed = store.pendingWizardPrompt?.parsed {
            options.pinnedOverlayText = parsed.overlayText
        }
        WizardExpressExtras.apply(to: &options) { libraryPath, placement in
            store.bumpers.first { $0.libraryPath == libraryPath && $0.placements.contains(placement) }?.path
        }
        options = formPlan.applyingIdeaSources(to: options, proposedSceneIDs: proposedSceneIDs)
        if capabilities.sources == .podcastRecording {
            options.highlightMaxSeconds = highlightMaxSeconds
            options.highlightMaxCount = highlightMaxCount
            options.sourcesRestricted = true
            options.sourceSceneSelection = false
            options.sourceSceneIDs = []
            options.sourceVideoPaths = [highlightVideoPath]
            options.selectedRunIDs = []
            options.sourcePeople = []
        }
        return WizardOptions.merge(step1: options.step1, step2: options.step2, base: options)
    }
}
