import SwiftUI

/// The Express cards share the full Wizard’s saved selections and renderer.
struct MiniWizardView: View {
    @Environment(\.workspacePageVisible) private var pageVisible
    @State private var drawingRequest: TelestratorRequest?
    @Environment(AppStore.self) private var store
    let profileName: String

    @AppStorage private var videoPath: String
    @AppStorage private var footageKind: MiniWizardFlow.FootageKind
    @AppStorage private var settingsTab: MiniWizardFlow.SettingsTab
    @AppStorage private var length: MiniWizardFlow.Length
    @FocusState private var instructionsFocused: Bool
    @State private var instructionsDirty = false
    @State private var videos: [VideoRecord] = []
    @State private var projectHasVideos = false
    @State private var podcastVideoIDs: Set<Int64> = []
    @State private var loadedProjectID: Int64?
    @State private var loadedGeneration: Int?
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var reloadID = 0
    @State private var miniSettings = MiniWizardSettings()
    @State private var loadedPreset: MiniWizardPresetStore.Loaded?
    @State private var settingsProfile: String?
    @State private var transcriptLanguage: String?
    @State private var hasTranscript = false
    @State private var hasScoredStrikes = false
    @State private var strikeFactsKey: String?
    @State private var strikeSnapshot: StrikeClipStatusRules.Saved?
    @State private var strikeSnapshotKey: String?
    @State private var completedStrikeRequest: MiniStrikeStatusRequest?
    @State private var strikeResult: MiniStrikeStatusRequest.Result?
    @State private var strikeStatusError: String?
    /// Videos with active scenes; the others in `videos` are transcript-only.
    @State private var sceneVideoIDs: Set<Int64> = []
    @State private var transcriptVideoID: Int64?
    @State private var confirmRemoveBRoll = false
    @State private var collapsedCard: MiniWizardFlow.Card?
    /// Nano's Open In waiting for a yes: loading it replaces work of Express's own.
    @State private var nanoOpenAsk: NanoOpenIn.Request?
    /// What the question was asked about: the write requires that set.
    @State private var nanoOpenFootage: NanoExpressFootage?
    @State private var nanoOpenAskMessage = ""
    @State private var nanoOpenChecking = false
    /// Nano's passages are being written, then its look applied.
    @State private var nanoOpenLoading = false
    /// This instance of the tab, for `AppStore.nanoOpenHosts`.
    @State private var nanoHostID = UUID()
    /// The source Nano's reel was loaded for: its recipe is not swapped for
    /// the profile's Talking Head recipe.
    @State private var nanoLoadedVideoPath: String?
    /// The open step, held by the store so it survives this view being
    /// rebuilt. A run's `requestedCard` moves it only when the run on
    /// screen asks (see the `RunStep` change handler).
    private var pendingCard: MiniWizardFlow.Card {
        get { store.miniStep }
        nonmutating set { store.miniStep = newValue }
    }

    private struct RunStep: Equatable {
        var batchID: String?
        var card: MiniWizardFlow.Card?
    }

    private struct ReelRevealRequest: Equatable {
        var item: MiniReelRules.Key?
        var videoID: Int64?
        var visible: Bool
        var running: Bool
    }

    init(profileName: String) {
        self.profileName = profileName
        _videoPath = AppStorage(wrappedValue: "", MiniWizardMemory.key(for: .videoPath, profileName: profileName))
        _footageKind = AppStorage(wrappedValue: .highlights, MiniWizardMemory.key(for: .footageKind, profileName: profileName))
        _settingsTab = AppStorage(wrappedValue: .picture, MiniWizardMemory.key(for: .settingsTab, profileName: profileName))
        _length = AppStorage(wrappedValue: .automatic, MiniWizardMemory.key(for: .length, profileName: profileName))
    }

    private struct SourceKey: Equatable {
        var generation: Int
        var projectID: Int64?
        var videosVersion: Int
        var scenesVersion: Int
        var reloadID: Int
    }

    private var sourceKey: SourceKey {
        SourceKey(generation: store.profileGeneration, projectID: store.activeProjectID,
                  videosVersion: store.videosVersion, scenesVersion: store.scenesVersion, reloadID: reloadID)
    }

    private var projectVideos: [VideoRecord] {
        guard loadedProjectID == store.activeProjectID, loadedGeneration == store.profileGeneration else { return [] }
        return videos
    }

    @State private var transcriptSets: [TranscriptionSet] = []
    /// Transcript picks of this source kept off the list because they were
    /// made on another transcript, counted per transcript set.
    private var selectedVideo: VideoRecord? { projectVideos.first { $0.path == videoPath } }

    /// A voice over can be recorded in the drawing editor over the reel's own
    /// video: it joins that reel's Voice Over recordings.
    private func drawingVoice(_ request: TelestratorRequest) -> TelestratorVoice? {
        guard let run = currentRun, run.video.id == request.videoID, request.clipRange != nil else { return nil }
        return TelestratorVoice(owner: .init(projectID: run.projectID, videoIDs: [run.video.id],
                                             library: store.database?.path.path ?? ""),
                                videoID: request.videoID)
    }

    private var currentRun: MiniWizardRun? {
        guard let video = selectedVideo else { return nil }
        let expected = MiniWizardFlow(video: video,
            hasPodcastExchangeScenes: podcastVideoIDs.contains(video.id),
            hasTranscript: hasTranscript, hasScenes: sceneVideoIDs.contains(video.id),
            footageKind: footageKind).effectiveFootageKind
        guard let run = store.miniRuns[expected], run.projectID == store.activeProjectID,
              run.video.id == video.id, (expected != .highlights || run.length == length) else { return nil }
        return run
    }

    /// Every loaded section for the source, in a fixed order so each keeps
    /// its view identity across switches.
    private var mountedRuns: [MiniWizardRun] {
        guard let video = selectedVideo, let projectID = store.activeProjectID else { return [] }
        return MiniWizardFlow.FootageKind.allCases.compactMap { kind in
            guard let run = store.miniRuns[kind], run.projectID == projectID, run.video.id == video.id,
                  kind != .highlights || run.length == length else { return nil }
            return run
        }
    }

    /// The open section's review, with the other loaded sections kept
    /// mounted but hidden: switching back costs no rebuild of their word
    /// layouts and lists, and their scroll and selection state survive.
    /// Hidden sections take no height, no clicks, no accessibility focus,
    /// and see the page as hidden so their players pause.
    private func footageReviews(pageHeight: CGFloat) -> some View {
        let openKind = currentRun?.footageKind
        return ZStack(alignment: .top) {
            ForEach(mountedRuns, id: \.footageKind) { run in
                let visible = run.footageKind == openKind
                VStack(alignment: .leading, spacing: Theme.spaceS) {
                    MiniFootageCard(run: run, pageHeight: pageHeight,
                                    strikeStatuses: visibleStrikeStatuses, strikeStatusFallback: strikeStatusFallback)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: visible ? nil : 0, alignment: .top)
                // A hidden section clips to nothing; the open one keeps the
                // review's spill past the card edge (MiniFootageCard.resizable
                // pads it out by spaceS), where the list's colour bars sit.
                .clipShape(Rectangle().inset(by: visible ? -Theme.spaceS : 0))
                .opacity(visible ? 1 : 0)
                .allowsHitTesting(visible)
                .accessibilityHidden(!visible)
                .environment(\.workspacePageVisible, visible && pageVisible)
            }
        }
    }

    /// The List tab: drops reorder the reel, Delete takes a clip out of it.
    private var previewListConfig: WizardPreviewListConfig {
        WizardPreviewListConfig(onReorder: { store.reorderMiniReel($0) },
                                canEdit: !store.isWizardRunning && !store.isLoadingMiniFootage && !store.miniEditsBlocked,
                                onDelete: { store.removeMiniReelItem(clipID: $0) },
                                onDeleteAll: { store.removeAllMiniReelItems() },
                                onSelect: { store.revealMiniReelItem(clipID: $0) },
                                barSlot: { clipID in
                                    guard let item = MiniReelRules.item(store.miniReelItems, clipID: clipID),
                                          let index = MiniReelRules.paletteIndex(of: item, runs: store.miniRuns,
                                                                                 cached: store.miniReelSectionOrder) else { return nil }
                                    return RangeReviewPalette.slot(index, family: .init(item.kind))
                                },
                                groupKeys: store.miniReelGroupKeys,
                                summary: generateSummary,
                                strikeStatuses: visibleStrikeStatuses,
                                strikeStatusFallback: strikeStatusFallback,
                                strikeSummary: strikeSummary)
    }

    private var strikeStatusRequest: MiniStrikeStatusRequest {
        let chosen = miniSettings.effective(for: flow,
            introAvailable: store.bumpers.contains { $0.placements.contains(.intro) },
            outroAvailable: store.bumpers.contains { $0.placements.contains(.outro) })
        let runs = store.miniRuns.values.filter {
            $0.video.id == selectedVideo?.id && $0.projectID == store.activeProjectID
        }
        let run = runs.first { $0.footageKind == flow.effectiveFootageKind }
            ?? MiniReelRules.kinds(store.miniReelItems).compactMap { kind in runs.first { $0.footageKind == kind } }.first
        var base = run?.options ?? WizardOptions()
        base.manualBRoll = true
        base.pacing = store.activeProfile.defaultPacing
        var options = chosen.previewOptions(profile: store.activeProfile, base: base)
        if options.formatPreset == ReelRecipe.podcastHighlights.id { options.formatPreset = "podcast" }
        options = options.neutralized(for: ReelRecipe.recipe(id: options.formatPreset) ?? .custom)
        return MiniStrikeStatusRequest(dataKey: transcriptKey, videoID: selectedVideo?.id,
            isFight: selectedVideo?.type == .fight,
            clips: MiniStrikeStatusRequest.clips(selectedVideo.map { reelClips(videoID: $0.id) } ?? [], runs: runs),
            options: options, xfadeDuration: store.editingDefaults.transitions.xfadeDuration)
    }

    private var visibleStrikeStatuses: [String: StrikeClipStatus] {
        let request = strikeStatusRequest
        guard completedStrikeRequest == request else { return [:] }
        let statuses = strikeResult?.statuses ?? [:]
        // With the strike controls off, only a clip that has something to say
        // about a drawing gets a line; "no strike" is not news on a podcast.
        return request.visible ? statuses : statuses.filter { $0.value.line != StrikeClipStatus.noStrike }
    }

    private var strikeStatusFallback: String? {
        let request = strikeStatusRequest
        guard request.visible || (request.options.drawnPauses != false && strikeSnapshot?.hasDrawings == true) else { return nil }
        guard completedStrikeRequest == request else { return "Checking strike status…" }
        return strikeStatusError
    }

    private var strikeSummary: String? {
        let request = strikeStatusRequest
        guard request.visible || (request.options.drawnPauses != false && strikeSnapshot?.hasDrawings == true) else { return nil }
        guard completedStrikeRequest == request else { return "Checking strike status…" }
        return strikeStatusError ?? strikeResult?.summary
    }

    private func refreshStrikeStatuses() async {
        let request = strikeStatusRequest
        guard request.visible || request.options.drawnPauses != false,
              let videoID = request.videoID, let database = store.database else {
            strikeResult = nil
            completedStrikeRequest = request
            return
        }
        do {
            let saved: StrikeClipStatusRules.Saved
            if strikeSnapshotKey == request.snapshotKey, let strikeSnapshot {
                saved = strikeSnapshot
            } else {
                saved = try await database.sharedStrikeClipStatusSnapshot(videoID: videoID, companionSceneIDs: request.companionSceneIDs)
            }
            guard !Task.isCancelled, request == strikeStatusRequest else { return }
            strikeSnapshot = saved
            strikeSnapshotKey = request.snapshotKey
            let result = await Task.detached(priority: .userInitiated) { request.evaluate(saved: saved) }.value
            guard !Task.isCancelled, request == strikeStatusRequest else { return }
            strikeResult = result
            strikeStatusError = nil
            completedStrikeRequest = request
        } catch {
            guard !Task.isCancelled, request == strikeStatusRequest else { return }
            strikeResult = nil
            ErrorLog.record("Strike status", error.localizedDescription)
            strikeStatusError = "Strike status unavailable — could not read saved marks"
            completedStrikeRequest = request
        }
    }

    /// The output format's width / height, for the plain player column.
    private var playerAspect: CGFloat {
        let options = miniSettings.effective(for: flow,
            introAvailable: store.bumpers.contains { $0.placements.contains(.intro) },
            outroAvailable: store.bumpers.contains { $0.placements.contains(.outro) })
        return CGFloat(options.previewOptions(profile: store.activeProfile).renderSettings.aspectRatio)
    }

    /// The reel as preview clips: every selected item across the sections.
    private func reelClips(videoID: Int64) -> [WizardPreviewClip] {
        WizardPreviewClips.reel(items: store.miniReelItems, runs: store.miniRuns, videoID: videoID, scenes: store.scenes)
    }

    private var flow: MiniWizardFlow {
        MiniWizardFlow(video: selectedVideo,
                       hasPodcastExchangeScenes: selectedVideo.map { podcastVideoIDs.contains($0.id) } ?? false,
                       hasTranscript: hasTranscript,
                       hasScenes: selectedVideo.map { sceneVideoIDs.contains($0.id) } ?? true,
                       hasScoredStrikes: strikeFactsKey == transcriptKey && hasScoredStrikes,
                       footageKind: footageKind, length: length,
                       captionsEnabled: miniSettings.captions, transcriptLanguage: transcriptLanguage,
                       hasFootage: currentRun?.hasFootage == true || !store.miniReelItems.isEmpty,
                       hasKeptFootage: (currentRun?.keptCount ?? 0) > 0 || !store.miniReelItems.isEmpty,
                       requestedCard: pendingCard, collapsedCard: collapsedCard,
                       outputMode: miniSettings.outputMode)
    }

    private var instructions: Binding<String> {
        Binding(
            get: { store.activeProfile.profileName == profileName ? store.activeProfile.miniInstructions ?? "" : "" },
            set: { text in
                guard store.activeProfile.profileName == profileName else { return }
                store.activeProfile.miniInstructions = text.isEmpty ? nil : text
                instructionsDirty = true
            }
        )
    }

    /// Width of the Reel column, dragged by the gap on its left.
    @AppStorage("pane.express.preview.width") private var previewWidth = 340.0

    var body: some View {
        // Not an HSplitView: its divider line cannot be hidden. The gap
        // between the columns is the resize handle (a line shows under the pointer).
        GeometryReader { geometry in
        let previewLimit = max(300, min(900, geometry.size.width - 480 - TranscriptQAColumns.dividerWidth))
        let preview = min(previewLimit, max(300, CGFloat(previewWidth)))
        HStack(spacing: 0) {
            settingsColumn.frame(maxWidth: .infinity)
                // The Voice Over preferences and these settings kept equal (recipes carry them).
                .background { VoiceOverSettingsSync(settings: $miniSettings, profile: profileName).id(profileName) }
            if let video = selectedVideo {
                TranscriptQAColumnDivider(column: .transcript, width: preview,
                                          onResize: { previewWidth = Double(min(previewLimit, max(300, $0))) },
                                          onReset: { previewWidth = 340 }, isLeading: false)
                WizardPlayerColumn(clips: reelClips(videoID: video.id), aspect: playerAspect,
                    footer: generateFooter,
                    emptyMessage: sceneVideoIDs.contains(video.id) ? "No kept footage yet. Keep footage in the Footage step to play it here."
                        : "No scenes to preview yet. Run Analyze on this source in Sources to see it here.",
                    list: previewListConfig)
                    .id("\(store.profileGeneration):\(store.activeProjectID ?? 0):\(video.id)")
                    // Wide enough for the three tabs and the action rows at their
                    // full size: narrower, the column's content was cut at the left.
                    .frame(width: preview)
                    // The column's own 12-point inset is for the Full wizard's
                    // split; here the gap to the cards is 18 points in all.
                    .padding(.leading, -(Theme.spaceM - 2))
            }
        }
        }
        .screenTitle("AI Wizard", subtitle: "Express")
        .unreviewedTranscriptAlert([.express])
        .confirmationDialog("Replace the current Express setup?",
                            isPresented: Binding(get: { nanoOpenAsk != nil }, set: { if !$0 { nanoOpenAsk = nil } }),
                            presenting: nanoOpenAsk) { request in
            Button("Replace with Nano's Reel", role: .destructive) {
                if let footage = nanoOpenFootage { loadNanoOpen(request, footage: footage) }
            }
            Button("Cancel", role: .cancel) { if store.pendingNanoOpen == request { store.nanoOpenCancelled() } }
        } message: { _ in Text(nanoOpenAskMessage) }
        // Nano's Open In › AI Wizard · Express (docs/Nano-Open-In-Plan.md).
        .onChange(of: store.pendingNanoOpen, initial: true) { _, _ in considerNanoOpen() }
        .onChange(of: settingsProfile) { _, _ in considerNanoOpen() }
        .onChange(of: pageVisible) { _, _ in considerNanoOpen() }
        .onChange(of: store.miniEditsBlocked) { _, blocked in if !blocked { considerNanoOpen() } }
        // A request that came while one was checked or loaded (review16 #5),
        // and the footage load held while it was (review16 #3).
        .onChange(of: nanoOpenBusy) { _, busy in
            guard !busy else { return }
            autoLoad(autoLoadKey)
            applyPendingRecipe()
        }
        .onChange(of: nanoOpenChecking) { _, checking in if !checking { considerNanoOpen() } }
        .onChange(of: nanoOpenLoading) { _, loading in if !loading { considerNanoOpen() } }
        .confirmationDialog("Remove all B-rolls from this reel?", isPresented: $confirmRemoveBRoll) {
            Button("Remove All B-Rolls", role: .destructive) {
                guard let run = currentRun else { return }
                store.removeAllMiniBRoll(batchID: run.batchID)
                miniSettings.didEditBRoll()
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The kept footage will stay in the reel.") }
        .environment(\.requestTelestration, { drawingRequest = $0 })
        .sheet(item: $drawingRequest) { request in
            TelestratorSheet(videoURL: request.videoURL, initialTime: request.initialTime,
                duration: request.duration, aspect: request.aspect, range: request.range,
                clipRange: request.clipRange, existing: request.existing?.drawing,
                voice: drawingVoice(request)) { drawing in
                    await request.save(drawing, store: store)
                }
        }
        .task(id: sourceKey) { await loadSources() }
        .task(id: HistoryKey(generation: store.profileGeneration, scope: historyScope)) {
            if let scope = historyScope { await store.loadHighlightHistory(scope) }
        }
        .onAppear {
            store.nanoOpenHosts[.express] = nanoHostID
            restoreAnswers()
        }
        .onChange(of: store.pendingRecipe, initial: true) { _, _ in applyPendingRecipe() }
        .onChange(of: settingsProfile) { _, _ in applyPendingRecipe() }
        .onChange(of: footageKind) { _, kind in
            UITiming.expressTabChanged(to: kind.rawValue)
            if currentRun != nil { UITiming.responseReady(screen: "Express", what: kind.rawValue) }
        }
        .onChange(of: currentRun?.batchID) { _, _ in
            if currentRun != nil { UITiming.responseReady(screen: "Express", what: footageKind.rawValue) }
        }
        .onChange(of: store.profileGeneration) { _, _ in restoreAnswers() }
        // The focus frame was dragged on the previous source's picture.
        // Not Nano's: its Watch Rough Cut framing came with it (review17 #6).
        .onChange(of: videoPath) { _, path in if path != nanoLoadedVideoPath { miniSettings.framing.focusFrame = nil } }
        // Also once the profile's recipes arrive, and after a profile switch
        // that lands on a video with the same id.
        .onChange(of: DefaultRecipeKey(generation: store.profileGeneration, videoID: selectedVideo?.id,
                                       videoType: selectedVideo?.type,
                                       recipeID: store.profileTalkingHeadRecipe?.id), initial: true) { _, _ in
            applyDefaultTalkingHeadRecipe()
        }
        .onChange(of: miniSettings) { _, value in
            guard settingsProfile == profileName, store.activeProfile.profileName == profileName else { return }
            value.remember(profileName: profileName)
        }
        .task(id: transcriptKey) { await loadTranscriptLanguage() }
        .task(id: strikeStatusRequest) { await refreshStrikeStatuses() }
        .onChange(of: store.scenesVersion) { _, _ in store.refreshMiniQASections() }
        .onChange(of: store.transcriptCountsVersion) { _, _ in
            if store.isLoadingMiniFootage, [.qa, .transcript].contains(store.miniFootageKind) {
                store.cancelMiniFootageLoad()
                autoLoad(autoLoadKey)
            }
        }
        // The page owns the open step. A step the run on screen asks for
        // (generate, keep) is followed; a run that only just loaded, because
        // a source was picked or the footage kind changed, takes the page's
        // step instead of moving it to Footage.
        .onChange(of: RunStep(batchID: currentRun?.batchID, card: currentRun?.requestedCard), initial: true) { old, new in
            collapsedCard = nil
            guard let card = new.card, let kind = currentRun?.footageKind else { return }
            if old.batchID == new.batchID {
                pendingCard = card
            } else if card != pendingCard {
                store.miniRuns[kind]?.requestedCard = pendingCard
            }
        }
        // `initial` so a request parked while this form was being re-created
        // (profile switch, page hidden) runs as soon as it is on screen.
        .onChange(of: store.pendingWizardAssistantRequest, initial: true) { _, request in
            guard let request, store.wizardMode == .express, pageVisible else { return }
            store.pendingWizardAssistantRequest = nil
            runAssistantRequest(request.text)
        }
        // Ask AI suggestions and actions that need this form's settings and
        // flow: only Express's own commands, also when the page comes back
        // into view after one was sent.
        .onAssistantCommand("\(WizardAssistant.expressNamespace).") { runAssistantCommand($0) }
        // What Ask AI reads: the form as resolved here, not the remembered answers.
        .onChange(of: assistantPage, initial: true) { _, page in store.assistant.expressPage = page }
        // Sources → AI Wizard with one video: take it as the source and open
        // Footage so its scenes, exchanges or transcript picks can be chosen.
        .onChange(of: store.pendingExpressSourcePath, initial: true) { _, path in
            guard let path, store.wizardMode == .express, pageVisible else { return }
            store.pendingExpressSourcePath = nil
            instructionsFocused = false
            videoPath = path
            open(.footage)
        }
        // Select on a List row: show that item's section; the section's
        // review selects the item and clears the request.
        .onChange(of: store.miniReelReveal, initial: true) { _, reveal in
            guard let reveal, pageVisible else { return }
            instructionsFocused = false
            if flow.footageKinds.contains(reveal.kind) { footageKind = reveal.kind }
            open(.footage)
        }
        .task(id: ReelRevealRequest(item: store.miniReelReveal, videoID: selectedVideo?.id,
                                  visible: pageVisible, running: store.isWizardRunning)) {
            await revealHighlightBatch()
        }
        .onChange(of: autoLoadKey, initial: true) { _, key in autoLoad(key) }
        // A load skipped while another run was busy, or while sources were
        // still loading, happens once that finishes.
        // A recipe queued while the run was busy applies once it finishes.
        .onChange(of: store.isWizardRunning) { _, running in
            if !running { autoLoad(autoLoadKey); applyPendingRecipe(); considerNanoOpen() }
        }
        .onChange(of: isLoading) { _, loading in if !loading { autoLoad(autoLoadKey); considerNanoOpen() } }
        .onChange(of: instructionsFocused) { _, focused in
            if !focused { saveInstructions() }
        }
        .onChange(of: pageVisible) { _, visible in if !visible { saveInstructions() } }
        .onDisappear {
            if store.nanoOpenHosts[.express] == nanoHostID { store.nanoOpenHosts[.express] = nil }
            saveInstructions()
        }
    }

    private func revealHighlightBatch() async {
        guard let reveal = store.miniReelReveal, reveal.kind == .highlights, pageVisible, !store.isWizardRunning,
              flow.footageKinds.contains(.highlights) else { return }
        if let run = store.miniRuns[.highlights], run.candidates.contains(where: { $0.id == reveal.itemID }) {
            length = run.length
            return
        }
        guard let video = selectedVideo, let projectID = store.activeProjectID, let database = store.database else { return }
        let generation = store.profileGeneration
        let selections = try? await database.fetchWizardSelections(projectID: projectID)
        guard !Task.isCancelled, generation == store.profileGeneration, projectID == store.activeProjectID,
              selectedVideo?.id == video.id, store.miniReelReveal == reveal,
              let batch = selections?.first(where: { $0.id == reveal.itemID })?.miniBatch else { return }
        let setKey = store.transcriptFacts[video.id]?.transcriptionKey ?? ""
        guard let owningLength = MiniWizardFlow.Length.allCases.first(where: {
            MiniWizardMemory.highlightBatch(profileName: profileName, projectID: projectID,
                videoID: video.id, length: $0, setKey: setKey) == batch
        }) else { return }
        // The normal Length change restores the batch; its review consumes the request when ready.
        length = owningLength
    }

    /// The run summary and Generate sit under the preview, outside the
    /// collapsible cards, so a collapsed Settings card never hides the button.
    private var generateFooter: AnyView? {
        guard let projectID = store.activeProjectID, flow.canExpand(.settings), settingsProfile == profileName else { return nil }
        return AnyView(MiniGeneratePanel(settings: $miniSettings, flow: flow, projectID: projectID))
    }

    /// The preview column's Summary tab, under the same condition as the footer.
    private var generateSummary: AnyView? {
        // A Reel holding only Highlights from another Length still generates,
        // so the Summary uses the same stand-in run as the Settings card.
        guard let run = currentRun ?? store.miniStandInRun(flow: flow), flow.canExpand(.settings),
              settingsProfile == profileName else { return nil }
        return AnyView(MiniGenerateSummary(settings: miniSettings, flow: flow, run: run))
    }

    /// Anything a fresh page would not have: a source, a run, a loaded
    /// preset, or a setting that differs from the profile's defaults.
    private var hasChangesToReset: Bool {
        selectedVideo != nil || currentRun != nil || loadedPreset != nil
            || footageKind != .highlights || length != .automatic
            || miniSettings != Self.resetSettings(profile: store.activeProfile)
    }

    /// Forget the source, the footage runs and every answer, and reopen
    /// Source. The AI instructions stay: they belong to the profile.
    private func startOver() {
        instructionsFocused = false
        saveInstructions()
        store.resetMiniFootage()
        miniSettings = Self.resetSettings(profile: store.activeProfile)
        MiniWizardPresetStore.rememberLoaded(nil, profileName: profileName)
        loadedPreset = nil
        store.setActiveRecipe(nil, express: true)
        nanoLoadedVideoPath = nil
        footageKind = .highlights
        length = .automatic
        settingsTab = .picture
        videoPath = ""
        collapsedCard = nil
        pendingCard = .source
        store.appendLog(\.wizardLog, ["Express: reset to Source"])
    }

    private var brollCount: Int {
        currentRun.map { MiniBRollRules.pieces($0).reduce(0) { $0 + $1.cuts.count } } ?? 0
    }

    /// Reloaded with the source, and whenever its transcript or the library changes.
    private var transcriptSetsKey: String {
        "\(selectedVideo?.id ?? 0).\(store.miniFootageRevision).\(store.transcriptCountsVersion).\(store.transcriptSetNamesVersion).\(store.libraryRefreshes)"
    }

    private var settingsColumn: some View {
        GeometryReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spaceS) {
                    NanoOpenNoticeBar(target: .express)
                    stepTabs(pageHeight: page.size.height)
                }
                // Half the trailing space: the Reel column has its own.
                .padding([.top, .leading, .bottom], Theme.spaceL)
                .padding(.trailing, Theme.spaceS)
                // minWidth 0: a card that still outgrows the column overflows
                // on the right instead of being centred and cut on both sides.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        }
        // Express cards part their rows with space, not rules.
        .environment(\.settingsRowDividers, false)
        .task(id: transcriptSetsKey) {
            guard let videoID = selectedVideo?.id, store.activeProjectID != nil else {
                transcriptSets = []
                return
            }
            transcriptSets = (try? await store.database?.transcriptionSets(videoID: videoID)) ?? []
        }
    }

    /// The steps as tabs, in order; B-roll only for talk footage.
    private var stepCards: [MiniWizardFlow.Card] {
        [.source, .footage] + (flow.isPodcastOrInterview ? [.broll] : []) + [.settings]
    }

    private func stepLabel(_ card: MiniWizardFlow.Card) -> String {
        switch card {
        case .source: "Source"
        case .footage: "Footage"
        case .broll: "B-roll"
        case .settings: "Settings"
        }
    }

    /// What a collapsed card used to say under its title: the tab's tooltip.
    private func stepSummary(_ card: MiniWizardFlow.Card) -> String {
        switch card {
        case .source, .broll: flow.summary(for: card)
        case .footage: currentRun?.summary ?? flow.summary(for: .footage)
        case .settings:
            flow.canExpand(.settings)
                ? flow.settingsSummary(store.resolvingProjectDubs(miniSettings, flow: flow).effective(for: flow,
                    introAvailable: store.bumpers.contains { $0.placements.contains(.intro) },
                    outroAvailable: store.bumpers.contains { $0.placements.contains(.outro) }))
                : flow.summary(for: .settings)
        }
    }

    /// One step open at a time. A remembered B-roll step on footage that has
    /// none opens Footage.
    private func stepTabs(pageHeight: CGFloat) -> some View {
        let cards = stepCards
        let current = cards.contains(flow.openCard) ? flow.openCard : .footage
        return PageTabs(tabs: cards,
                        selection: Binding(get: { current }, set: { card in
                            open(card)
                            if card == .settings || card == .broll { keepFootage(for: card) }
                        }),
                        label: stepLabel,
                        surface: AnyShapeStyle(.quaternary.opacity(0.5)),
                        help: stepSummary,
                        accessory: AnyView(HStack(spacing: Theme.spaceS) {
                            // Load, Save and Reset of the Settings step sit beside New.
                            if current == .settings, settingsProfile == profileName {
                                recipeShelf(.actions, flow: flow)
                            }
                            MiniStartOverButton(hasChanges: hasChangesToReset, startOver: startOver)
                        })) { card in
            stepContents(card, pageHeight: pageHeight)
        }
    }

    @ViewBuilder
    private func stepContents(_ card: MiniWizardFlow.Card, pageHeight: CGFloat) -> some View {
        switch card {
        case .source:
            sourceGrid.disabled(store.isWizardRunning)
        case .footage:
            if let video = selectedVideo {
                HStack(spacing: Theme.spaceM) {
                    Text(stepSummary(.footage)).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: Theme.spaceS)
                    MiniTranscriptSetControl(videoID: video.id, sets: transcriptSets)
                }
                footageControls.disabled(store.isWizardRunning)
                // Space, not a rule, parts the controls from the review.
                footageReviews(pageHeight: pageHeight)
                    .padding(.top, Theme.spaceS)
            } else {
                FormCaption("Pick a source in \(stepLabel(.source)) first.")
            }
        case .broll:
            HStack(spacing: Theme.spaceM) {
                Button("Remove All B-Rolls", role: .destructive) { confirmRemoveBRoll = true }
                    .lineLimit(1).fixedSize().disabled(brollCount == 0 || store.isWizardRunning)
                Spacer(minLength: Theme.spaceS)
                if brollCount > 0 {
                    Text(brollCount == 1 ? "1 B-roll" : "\(brollCount) B-rolls")
                        .font(.caption.weight(.semibold)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 4).background(.quaternary, in: .capsule)
                }
            }
            if let run = currentRun, flow.canExpand(.broll) {
                MiniBRollPanel(run: run, settings: $miniSettings)
                    .id(run.batchID)
            } else {
                FormCaption("Keep footage in \(stepLabel(.footage)) first.")
            }
        case .settings:
            if settingsProfile == profileName {
                recipeShelf(.header, flow: flow)
                if let run = currentRun ?? store.miniStandInRun(flow: flow), flow.canExpand(.settings) {
                    MiniSettingsCard(settings: $miniSettings, tab: $settingsTab, flow: flow, run: run)
                    recipeShelf(.footer, flow: flow)
                } else {
                    FormCaption(selectedVideo == nil ? "Pick a source in \(stepLabel(.source)) first."
                        : "Choose and keep footage in \(stepLabel(.footage)) first.")
                }
            }
        }
    }

    /// Live settings as Express would hold them after a recipe writes `fields`.
    private func projectedRecipeFields(_ fields: [String: JSONSetting]) -> [String: JSONSetting] {
        var next = WizardPresetBridge.miniSettings(from: fields, base: miniSettings)
        if next.lipSync, LipSyncService.rememberedKeyState == false { next.lipSync = false }
        return WizardPresetBridge.wizardFields(from: next)
    }

    private func recipeDefaultFields() -> [String: JSONSetting] {
        WizardPresetBridge.wizardFields(from: MiniWizardSettings.defaults(profile: store.activeProfile))
    }

    /// The shelf's view of the settings: what Load Recipe would ask about.
    private var recipeModel: RecipeShelfModel {
        RecipeShelfModel(store: store, express: true, current: WizardPresetBridge.wizardFields(from: miniSettings),
                         comparedKeys: Self.recipeKeys, projected: projectedRecipeFields, defaults: recipeDefaultFields)
    }

    /// The recipe header above the settings tabs, or its footer under them.
    private func recipeShelf(_ part: RecipeShelf.Part, flow: MiniWizardFlow) -> some View {
        RecipeShelf(part: part, express: true, current: WizardPresetBridge.wizardFields(from: miniSettings),
                    comparedKeys: Self.recipeKeys,
                    runVideoIDs: selectedVideo.map { [$0.id] } ?? [],
                    write: writeRecipeSettings,
                    buttonsInHeader: false,
                    live: { WizardPresetBridge.wizardFields(from: miniSettings) },
                    projected: projectedRecipeFields,
                    defaults: recipeDefaultFields,
                    reset: {
                        miniSettings = Self.resetSettings(profile: store.activeProfile)
                        MiniWizardPresetStore.rememberLoaded(nil, profileName: profileName)
                        loadedPreset = nil
                    },
                    preview: {
                        // Read now, not when the shelf was drawn: the recipe
                        // just written (captions, language) shapes the flow,
                        // and an overlay fill may have waited on the footage.
                        guard recipePreviewBlocked == nil else { return }
                        store.generateMiniReel(settings: miniSettings, flow: self.flow,
                                               mode: .quickPreview(seconds: RecipeShelf.previewSeconds))
                    },
                    previewBlocked: recipePreviewBlocked)
    }

    // MARK: - Highlight history

    private struct HistoryKey: Equatable {
        var generation: Int
        var scope: HighlightHistoryScope?
    }

    /// Express history lists the project's saved highlights of this source.
    private var historyScope: HighlightHistoryScope? {
        guard let projectID = store.activeProjectID, let video = selectedVideo, !video.hash.isEmpty else { return nil }
        return .express(projectID: projectID, videoHash: video.hash)
    }

    private func historyBar(_ scope: HighlightHistoryScope) -> some View {
        HighlightHistoryBar(entries: store.highlightHistory(scope), selectedID: store.selectedHighlightIDs[scope],
            unavailable: store.unavailableHighlightIDs, disabled: store.isWizardRunning || settingsProfile != profileName,
            reRenderTitle: "Re-render",
            reRenderHelp: "Open this highlight and render it again with its settings",
            onSelect: { openHighlight($0) }, onOpen: { openHighlight($0) },
            onReRender: { openHighlight($0, thenRender: true) },
            transcripts: transcriptSets)
    }

    /// The transcript the selected history entry was made on, when the
    /// source has it and another one is in use.
    private func otherTranscript(of scope: HighlightHistoryScope) -> TranscriptionSet? {
        guard let record = store.selectedHighlight(scope), let key = TranscriptSetSwitch.transcriptKey(of: record) else { return nil }
        return transcriptSets.first(where: { $0.id == key && !$0.isActive })
    }

    @ViewBuilder
    private func historyCaption(_ scope: HighlightHistoryScope) -> some View {
        // Opening an entry leaves the transcript alone; this is the way to its own.
        if let other = otherTranscript(of: scope), let video = selectedVideo {
            HStack(spacing: Theme.spaceS) {
                FormCaption("Made on another transcript (\(TranscriptSetSwitch.label(other))). It may not preview on the one in use.",
                            tone: .warning)
                Button {
                    store.setMiniTranscriptSet(videoID: video.id, key: other.id)
                } label: {
                    Text("Use Its Transcript").lineLimit(1).fixedSize()
                }
                .controlSize(.small)
                .disabled(store.isWizardRunning || store.miniEditsBlocked)
                .help("Switch this source to the transcript the highlight was made on")
            }
        }
        if let id = store.selectedHighlightIDs[scope] {
            HighlightHistoryCaption(warning: store.highlightOpenWarnings[id],
                detail: store.openedExpressBatch(for: id) != nil
                    ? store.selectedHighlight(scope).map { record in
                        "Opened " + ([HighlightHistoryNavigation.shortLabel(for: record),
                                      HighlightHistoryNavigation.planSummary(record.plan)]
                            .compactMap { $0 }.joined(separator: " · ")) + ". Its settings are in Settings."
                    } : nil)
        }
    }

    /// Open: the entry's plan becomes the Highlights candidate and its
    /// Settings, length and output mode replace the page's. Re-render opens
    /// it first unless it is the run on screen, then renders.
    private func openHighlight(_ id: Int64, thenRender: Bool = false) {
        guard let scope = historyScope, let video = selectedVideo else { return }
        Task {
            // An entry opens on the transcript in use, whichever it was made on.
            // Re-render of the run on screen needs no Open.
            if !thenRender || store.openedExpressBatch(for: id) == nil {
                guard let opened = await store.openExpressHighlight(id: id, scope: scope, video: video),
                      selectedVideo?.id == video.id else { return }
                instructionsFocused = false
                footageKind = .highlights
                length = opened.length
                if let mini = opened.mini { miniSettings = mini }
                if let mode = opened.outputMode { miniSettings.outputMode = mode }
                collapsedCard = nil
            }
            guard thenRender else { return }
            var renderFlow = flow
            renderFlow.footageKind = .highlights
            renderFlow.length = store.miniRuns[.highlights]?.length ?? length
            renderFlow.outputMode = miniSettings.outputMode
            // The reel now holds the opened candidates (the run change
            // reconciled it); Re-render makes that highlight again, from the
            // reel's Highlights items of the opened batch alone, not those
            // kept from other Lengths.
            store.generateMiniReel(settings: miniSettings, flow: renderFlow, only: [.highlights], otherLengths: false)
        }
    }

    private func open(_ card: MiniWizardFlow.Card) {
        collapsedCard = nil
        pendingCard = card
        store.miniRun?.requestedCard = card
    }

    /// Q&A and Transcript picks become kept footage when Settings opens (the
    /// step the old "Video Generation Settings" button performed).
    private func keepFootage(for card: MiniWizardFlow.Card) {
        guard let run = currentRun, run.keptCount > 0, !store.isWizardRunning else { return }
        switch run.footageKind {
        case .qa: store.recordMiniQASelections(opening: card) { open(card) }
        case .transcript: store.recordMiniTranscriptSelections(opening: card) { open(card) }
        case .fightMetrics: store.recordMiniFightSelections()
        case .highlights: break
        }
    }

    @ViewBuilder
    private var footageControls: some View {
        // Fight picks have no history.
        let undoKind = flow.effectiveFootageKind == .fightMetrics ? nil : flow.effectiveFootageKind
        if flow.showsFootageKind {
            MiniRow("Footage") {
                HStack(spacing: Theme.spaceS) {
                    Picker("Footage", selection: $footageKind) {
                        ForEach(flow.footageKinds, id: \.self) { kind in
                            Text(kind.label).lineLimit(1).fixedSize().tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Footage")
                    Spacer(minLength: Theme.spaceS)
                    if let undoKind { MiniUndoButtons(kind: undoKind) }
                }
            }
        } else if let undoKind {
            HStack {
                Spacer()
                MiniUndoButtons(kind: undoKind)
            }
        }
        if flow.showsLength {
            MiniRow("Length") {
                Picker("Length", selection: $length) {
                    ForEach(flow.lengthOptions, id: \.self) { option in
                        Text(option.label).lineLimit(1).fixedSize().tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Length")
            }
        }
        // Only Highlights asks a model, so only Highlights has instructions
        // and a model to choose. Q&A lists the exchanges analysis found.
        let usesAI = flow.effectiveFootageKind == .highlights
        if usesAI {
            // Saved highlights belong to this tab alone.
            if let scope = historyScope {
                MiniRow("History") {
                    HStack(spacing: Theme.spaceS) {
                        historyBar(scope)
                        Spacer(minLength: 0)
                    }
                }
                historyCaption(scope)
            }
            FormGroupHeader("Instructions for the AI")
            TextEditor(text: instructions)
                .font(.body)
                .frame(minHeight: 80, idealHeight: 100)
                .focused($instructionsFocused)
                .accessibilityLabel("Instructions for the AI")
                .onSubmit { saveInstructions() }
            FormCaption("Optional. Saved with this profile and shared by its projects.")
            HStack(spacing: Theme.spaceS) {
                Button {
                    instructionsFocused = false
                    saveInstructions()
                    store.generateMiniFootage(flow: flow)
                } label: {
                    Text("Generate highlights").lineLimit(1).fixedSize()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedVideo == nil || store.isWizardRunning)
                MiniModelButton(tasks: [flow.isPodcastOrInterview ? "highlights" : "wizard"])
            }
        } else {
            // Q&A, Transcript and Fight metrics load on their own (see autoLoadKey); no button to press.
            let kind = flow.effectiveFootageKind
            let caption: String = switch kind {
                case .qa: "Q&A lists the question-and-answer exchanges found when this video was analyzed. No AI model runs for this step."
                case .fightMetrics: "Fight metrics lists every scored action in time order. Select actions and add them as separate picks or as one stretch. Picks are kept with this video. No AI model runs for this step."
                default: "Drag across words to mark a passage, then press Add Selection. Hold Shift to add more passages to the same selection. Only checked selections become footage."
            }
            FormCaption(caption)
            if let selectedVideo, !selectedVideo.isPresent {
                FormCaption(VideoRecord.notPresentReason, tone: .warning)
            }
        }
        if currentRun == nil, store.isLoadingMiniFootage {
            ProgressView(store.miniFootageStage ?? "Loading footage…")
        }
    }

    private struct AutoLoadKey: Equatable {
        var videoID: Int64?
        var kind: MiniWizardFlow.FootageKind?
        var hasRun: Bool
        var length: MiniWizardFlow.Length
        var revision: Int
    }

    /// Q&A, Transcript and Fight metrics need no model: they load as soon as a
    /// source is chosen, whichever card is open, so saved picks count as kept
    /// footage after a relaunch without a visit to the Footage card.
    private var autoLoadKey: AutoLoadKey {
        // A source without scenes offers nothing until its transcript check
        // lands; loading Highlights for it would only fail.
        let kind = flow.footageKinds.isEmpty ? nil : flow.effectiveFootageKind
        return AutoLoadKey(videoID: selectedVideo?.id,
                           kind: kind,
                           hasRun: currentRun != nil, length: length, revision: store.miniFootageRevision)
    }

    private func autoLoad(_ key: AutoLoadKey) {
        // Nano's reel decides the picks first: a load now could seed a
        // whole-clip pick under the question (review16 #3).
        guard let selectedVideo, !isLoading, !nanoOpenBusy else { return }
        // One snapshot of the form decides and is what runs. The key can be a
        // change behind the form (the transcript check lands between the two),
        // and Highlights must never generate from here: that spends a model
        // call and saves a new batch on a source pick.
        let flow = flow
        store.selectMiniFootage(flow: flow)
        guard key.kind != nil, !flow.footageKinds.isEmpty, !key.hasRun, selectedVideo.isPresent,
              !store.isWizardRunning else { return }
        if flow.effectiveFootageKind == .highlights { store.restoreMiniHighlights(flow: flow) }
        else { store.generateMiniFootage(flow: flow) }
    }

    @ViewBuilder
    private var sourceGrid: some View {
        if let loadError {
            FormCaption(loadError, tone: .warning)
            Button { reloadID += 1 } label: {
                Text("Reload sources").lineLimit(1).fixedSize()
            }
        } else if isLoading && projectVideos.isEmpty {
            ProgressView("Loading analyzed videos…")
        } else if projectVideos.isEmpty {
            FormCaption("No analyzed or transcribed videos in this project")
            Button { store.requestedSection = .sources } label: {
                Text("Open Sources").lineLimit(1).fixedSize()
            }
            if projectHasVideos {
                FormCaption("Analyze a video first")
                Button { store.requestedSection = .analyze } label: {
                    Text("Open Analyze").lineLimit(1).fixedSize()
                }
            }
        } else {
            FormCaption("Choose one analyzed or transcribed video.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 240), spacing: Theme.spaceM,
                                        alignment: .top)], spacing: Theme.spaceM) {
                ForEach(projectVideos) { video in
                    sourceCell(video)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sourceCell(_ video: VideoRecord) -> some View {
        SourceCell(choice: SourceChoice(video), selected: selectedVideo?.id == video.id) {
            instructionsFocused = false
            nanoLoadedVideoPath = nil
            videoPath = video.path ?? ""
        }
    }

    private func loadSources() async {
        let key = sourceKey
        guard let database = store.database, let projectID = key.projectID else {
            videos = []
            podcastVideoIDs = []
            projectHasVideos = false
            isLoading = false
            return
        }
        isLoading = true
        loadError = nil
        do {
            let fetchedVideos = try await database.fetchVideos(projectID: projectID)
            let scenes = try await database.fetchScenes(projectID: projectID, scope: .active)
            let transcribedIDs = try await database.videoIDsWithOriginalTranscripts()
            guard !Task.isCancelled, key == sourceKey, store.activeProfile.profileName == profileName else { return }
            let analyzedIDs = Set(scenes.map(\.videoID))
            // Analyzed sources offer every footage kind; a source that was only
            // transcribed still offers Transcript picks, so it is listed too.
            sceneVideoIDs = analyzedIDs.filter { id in fetchedVideos.contains { $0.id == id && $0.analyzedAt != nil } }
            // Footage that is not on this Mac is left to Sources (download it there).
            videos = fetchedVideos.filter { MiniWizardMemory.eligibleSource($0, hasScenes: sceneVideoIDs.contains($0.id),
                                                                            hasTranscript: transcribedIDs.contains($0.id)) }
            projectHasVideos = fetchedVideos.contains(where: \.isLocal)
            let validated = MiniWizardMemory.validatedVideoPath(videoPath, videos: videos, transcribedIDs: transcribedIDs)
            if validated != videoPath {
                store.resetMiniFootage()
                videoPath = validated
            }
            podcastVideoIDs = Set(scenes.filter { $0.tags.contains("podcast-exchange") }.map(\.videoID))
            loadedProjectID = projectID
            loadedGeneration = key.generation
            isLoading = false
        } catch {
            guard !Task.isCancelled, key == sourceKey, store.activeProfile.profileName == profileName else { return }
            videos = []
            podcastVideoIDs = []
            sceneVideoIDs = []
            loadError = "Could not load analyzed videos: \(error.logged())"
            isLoading = false
        }
    }

    private var transcriptKey: String {
        "\(store.profileGeneration):\(selectedVideo?.id ?? -1):\(store.videosVersion):\(store.scenesVersion):\(store.transcriptCountsVersion):\(store.strikeHighlightRevision):\(store.telestrationRevision)"
    }

    private func loadTranscriptLanguage() async {
        if transcriptVideoID != selectedVideo?.id {
            transcriptLanguage = nil
            hasTranscript = false
            transcriptVideoID = selectedVideo?.id
        }
        let key = transcriptKey
        guard let video = selectedVideo, let database = store.database else { return }
        // Original segments carry the language; translated English rows must not hide this choice.
        let language = try? await database.originalTranscriptLanguage(videoID: video.id)
        let strikes = video.type == .fight
            ? (try? await database.strikeHighlightStatus(videoID: video.id).hasStrikes) ?? false : false
        guard !Task.isCancelled, key == transcriptKey else { return }
        hasScoredStrikes = strikes
        strikeFactsKey = key
        transcriptLanguage = language
        hasTranscript = language != nil
    }

    /// The Full-wizard keys Express has controls for: a recipe's other
    /// settings are listed on its card as "Full wizard only".
    /// Every key Express writes, the ones it adds only once set included.
    /// Every setting back to the profile's defaults, the Voice Over pair
    /// included: stated, so `VoiceOverSettingsSync` writes them back too
    /// (left unset, it would read the old preferences again).
    static func resetSettings(profile: BrandProfile) -> MiniWizardSettings {
        var settings = MiniWizardSettings.defaults(profile: profile)
        settings.voiceOverLevel = VoiceOverMixer.defaultBedLevel
        settings.voiceOverInclude = true
        return settings
    }

    static let recipeKeys: Set<String> = {
        var settings = MiniWizardSettings()
        settings.slowIntoContact = true
        settings.slowIntoContactStrength = "medium"
        settings.flashOnContact = true
        // Filled in from the profile's Voice Over preferences while the page is open.
        settings.voiceOverLevel = 0.5
        settings.voiceOverInclude = false
        return Set(WizardPresetBridge.wizardFields(from: settings).keys)
    }()

    /// A recipe, its asks or a revert write the whole Express settings.
    /// Why a recipe's 10 s preview cannot run now; nil when it can.
    private var recipePreviewBlocked: String? {
        guard let projectID = store.activeProjectID, flow.canExpand(.settings) else { return "Pick a source first to preview a recipe" }
        if store.miniReelItems.isEmpty { return "Keep footage in the Reel first to preview a recipe" }
        if store.isWizardBatchJobRunning(projectID: projectID) { return "Wait for the running render or preview to finish" }
        return nil
    }

    private func writeRecipeSettings(_ fields: [String: JSONSetting]) {
        var next = WizardPresetBridge.miniSettings(from: fields, base: miniSettings)
        // Paid, and shown off without a key: stored off as well.
        if next.lipSync, LipSyncService.rememberedKeyState == false { next.lipSync = false }
        miniSettings = next
    }

    /// A Talking Head source with no recipe in use takes the newest
    /// "Talking head" recipe in the profile, through the same path as
    /// "Use in Express".
    private struct DefaultRecipeKey: Equatable {
        var generation: Int
        var videoID: Int64?
        /// The video re-typed to Talking Head keeps its id.
        var videoType: VideoType?
        var recipeID: String?
    }

    private func applyDefaultTalkingHeadRecipe() {
        // No recipe in use, or one not made for Talking Head videos: never kept silently.
        guard selectedVideo?.type == .talkingHead, selectedVideo?.path != nanoLoadedVideoPath,
              store.activeRecipe(express: true).map({ !VideoRecipes.pickable($0, type: .talkingHead) }) ?? true,
              store.pendingRecipe == nil, !nanoOpenBusy,
              let recipe = store.profileTalkingHeadRecipe else { return }
        store.pendingRecipe = AppStore.PendingRecipe(id: recipe.id, express: true)
    }

    // MARK: - Nano's Open In

    /// Nano's reel is waiting for this tab or being loaded: recipe loads
    /// (the default Talking Head recipe, "Use in Express") wait, or they
    /// would replace settings the question is about.
    private var nanoOpenBusy: Bool {
        store.pendingNanoOpen?.target == .express || nanoOpenAsk != nil || nanoOpenChecking || nanoOpenLoading
    }

    /// The request can be acted on here, now.
    private func nanoOpenReady(_ request: NanoOpenIn.Request) -> Bool {
        store.pendingNanoOpen == request && store.wizardMode == .express && pageVisible
            && store.nanoOpenHosts[.express] == nanoHostID
            && store.nanoOpenIsCurrent(request) && !store.isWizardRunning && !store.miniEditsBlocked
            && store.activeProfile.profileName == profileName && settingsProfile == profileName
    }

    /// Loads Nano's reel when it is for Express and the form is ready; asks
    /// first when that replaces hand-set settings or other footage of this
    /// video (as Load Recipe asks about hand-set settings).
    private func considerNanoOpen() {
        guard let request = store.pendingNanoOpen, request.target == .express, store.wizardMode == .express,
              pageVisible, nanoOpenAsk == nil, !nanoOpenChecking, !nanoOpenLoading, !isLoading,
              store.activeProfile.profileName == profileName, settingsProfile == profileName else { return }
        guard store.nanoOpenIsCurrent(request) else { store.pendingNanoOpen = nil; return }
        // Only a mounted instance gets here (onChange may run before onAppear).
        store.nanoOpenHosts[.express] = nanoHostID
        // A run or an Undo holds the picks: this waits for it (both re-run this).
        guard !store.isWizardRunning, !store.miniEditsBlocked else { return }
        nanoOpenChecking = true
        Task {
            defer { nanoOpenChecking = false }
            guard let footage = await store.nanoExpressFootage(request) else {
                if store.pendingNanoOpen == request { store.nanoOpenCancelled() }
                return
            }
            // Left the tab or something changed meanwhile: asked again on return.
            guard nanoOpenReady(request) else { return }
            let message = NanoOpenIn.expressConflict(handChanges: recipeModel.handChangeCount, picks: footage.picks,
                                                     otherReelItems: footage.otherReelItems,
                                                     passages: request.passages, videoName: request.videoName)
            if let message {
                nanoOpenAskMessage = message
                nanoOpenFootage = footage
                nanoOpenAsk = request
            } else {
                loadNanoOpen(request, footage: footage)
            }
        }
    }

    /// Nano's passages first; once Express holds them, Nano's look, video
    /// and title, then Footage opens. A failed write changes nothing here.
    private func loadNanoOpen(_ request: NanoOpenIn.Request, footage: NanoExpressFootage) {
        nanoOpenAsk = nil
        nanoOpenFootage = nil
        guard nanoOpenReady(request), !nanoOpenLoading else { return }
        nanoOpenLoading = true
        Task {
            defer { nanoOpenLoading = false }
            switch await store.nanoWriteExpressPicks(request, footage: footage) {
            case .failed:
                if store.pendingNanoOpen == request { store.nanoOpenCancelled() }
                return
            case .changed:
                // Still pending: asked again about the picks as they are now.
                return
            case .loaded:
                break
            }
            // The passages are in. The rest is this tab's state: applied only
            // if this instance is still the one on screen; otherwise the
            // request waits, and on return its picks match and it applies.
            guard store.pendingNanoOpen == request, store.nanoOpenHosts[.express] == nanoHostID,
                  store.wizardMode == .express else { return }
            store.pendingNanoOpen = nil
            guard store.nanoOpenIsCurrent(request), store.activeProfile.profileName == profileName,
                  settingsProfile == profileName else { return }
            applyNanoOpen(request)
        }
    }

    private func applyNanoOpen(_ request: NanoOpenIn.Request) {
        instructionsFocused = false
        // Nano's look over the profile's Express defaults: nothing of the
        // last setup is left behind, as Nano applies a recipe.
        var next = NanoOpenIn.expressSettings(request.settings, base: MiniWizardSettings.defaults(profile: store.activeProfile))
        var notes: [String] = []
        if next.lipSync, LipSyncService.rememberedKeyState == false {
            next.lipSync = false
            notes.append("Lip sync is off: there is no Sync Labs key.")
        }
        if !NanoOpenIn.expressCarriesTitle(request), let title = request.headline {
            notes.append("The title “\(title)” was not carried over: Express has no headline card. A fixed overlay with words shows it.")
        }
        miniSettings = next
        // Saved now, not only through .onChange(of: miniSettings) (review16 #1).
        next.remember(profileName: profileName)
        // A recipe queued for Express would replace Nano's look next.
        if store.pendingRecipe?.express == true { store.pendingRecipe = nil }
        // The version Nano's settings came from, not a newer one they do not hold.
        var recipe = store.videoRecipe(id: request.recipeID)
        if let version = request.settings.recipeVersion { recipe?.version = version }
        store.setActiveRecipe(recipe, express: true)
        MiniWizardPresetStore.rememberLoaded(nil, profileName: profileName)
        loadedPreset = nil
        nanoLoadedVideoPath = request.videoPath
        footageKind = .transcript
        videoPath = request.videoPath
        collapsedCard = nil
        open(.footage)
        store.nanoOpenNotice = notes.isEmpty ? nil : NanoOpenNotice(target: .express, text: notes.joined(separator: " "))
    }

    /// "Use in Express" from Resources › Recipes.
    private func applyPendingRecipe() {
        guard let pending = store.pendingRecipe, pending.express, !store.isWizardRunning, !nanoOpenBusy,
              store.activeProfile.profileName == profileName, settingsProfile == profileName,
              let recipe = store.videoRecipe(id: pending.id) else { return }
        store.pendingRecipe = nil
        let shown = recipe.settings.filter { Self.recipeKeys.contains($0.key) }
        var applied = recipe
        applied.settings = shown
        writeRecipeSettings(VideoRecipes.applied(applied, over: WizardPresetBridge.wizardFields(from: miniSettings)))
        store.setActiveRecipe(recipe, express: true)
        if currentRun != nil || store.miniStandInRun(flow: flow) != nil { open(.settings) }
    }

    private func restoreAnswers() {
        guard store.activeProfile.profileName == profileName else { return }
        // Source answers use profile-keyed AppStorage; Settings restores from the same key catalog.
        miniSettings = MiniWizardSettings.remembered(profile: store.activeProfile)
        loadedPreset = MiniWizardPresetStore.loaded(profileName: profileName)
        settingsProfile = profileName
        store.refreshMiniQASections()
    }

    /// Ask AI: the text becomes the Highlights instructions and Generate is pressed.
    private func runAssistantRequest(_ text: String) {
        guard selectedVideo != nil else {
            store.presentNotice("Ask AI", "Choose a source video first.")
            return
        }
        instructionsFocused = false
        instructions.wrappedValue = text
        saveInstructions()
        footageKind = .highlights
        store.generateMiniFootage(flow: flow)
    }

    // MARK: - Ask AI

    private var introAvailable: Bool { store.bumpers.contains { $0.placements.contains(.intro) } }
    private var outroAvailable: Bool { store.bumpers.contains { $0.placements.contains(.outro) } }

    /// The Generate footer's own condition (`generateFooter` plus the
    /// panel's disabled state).
    private var canGenerateKept: Bool {
        guard let projectID = store.activeProjectID, flow.canExpand(.settings), settingsProfile == profileName else { return false }
        return !store.miniReelItems.isEmpty && !store.isWizardRunning && !store.isWizardBatchJobRunning(projectID: projectID)
    }

    /// The Highlights candidate selected in Footage, when the run on screen has one.
    private var selectedCandidate: MiniWizardCandidate? {
        guard let run = currentRun, run.footageKind == .highlights, let id = run.selectedSelectionID else { return nil }
        return run.candidates.first { $0.id == id }
    }

    /// What Ask AI reads from Express (WizardAssistant.ExpressPage).
    private var assistantPage: WizardAssistant.ExpressPage {
        var page = WizardAssistant.ExpressPage()
        let flow = flow
        page.projectID = store.activeProjectID
        page.sourceName = selectedVideo?.filename
        page.sourceSeconds = selectedVideo?.duration
        page.hasTranscript = hasTranscript
        page.footageKind = flow.effectiveFootageKind
        page.length = length
        page.settings = miniSettings.effective(for: flow, introAvailable: introAvailable, outroAvailable: outroAvailable)
        page.keptCount = currentRun?.keptCount ?? 0
        page.canGenerate = canGenerateKept
        page.selectedCandidate = selectedCandidate?.selection.name
        return page
    }

    /// Ask AI actions (WizardAssistant.actions): the same calls this form's
    /// own controls make, with their checks.
    private func runAssistantCommand(_ command: AssistantCommand) {
        // An Ask AI settings patch (WizardAssistant.expressSettings) lands
        // first, so an action sent with it runs on the new settings.
        if let patch = command.settings, settingsProfile == profileName {
            var instructionsText: String?
            let kindBefore = footageKind
            WizardAssistant.applyExpress(patch, settings: &miniSettings, length: &length, instructions: &instructionsText,
                                         footageKind: &footageKind)
            if let instructionsText {
                instructions.wrappedValue = instructionsText
                saveInstructions()
            }
            // The store's footage selection follows the form at once, so an
            // action in the same answer runs on the kind just chosen rather
            // than the batch the store still holds.
            if footageKind != kindBefore { store.selectMiniFootage(flow: flow) }
        }
        if command.isSettingsOnly { return }
        let id = command.actionID
        // The rough cut sheet's Apply (and its Generate): the sheet's framing
        // becomes the page's before anything runs.
        if id == WizardAssistant.applyFramingAction || id == WizardAssistant.generateWithFramingAction {
            guard settingsProfile == profileName else { return }
            if let value = Framing.split(command.text) { miniSettings.framing = value }
            // The sheet's Overlays tab: its choices replace the page's, the
            // rest of the settings stay.
            if let overlays = command.expressOverlays {
                miniSettings = miniSettings.adoptingOverlays(from: overlays.settings, nameTags: overlays.showsNameTags,
                                                             captionLanguage: overlays.showsCaptionLanguage,
                                                             strikeActions: overlays.showsStrikeActions)
            }
        }
        if id == WizardAssistant.findHighlightsAction {
            // The brief is already in the instructions (from the patch or
            // typed earlier); find the highlights with it.
            runAssistantRequest(instructions.wrappedValue)
            return
        }
        if let toggle = WizardAssistant.expressToggles.first(where: {
            id == WizardAssistant.setActionID($0.field, on: true, express: true)
                || id == WizardAssistant.setActionID($0.field, on: false, express: true)
        }) {
            guard settingsProfile == profileName else { return }
            miniSettings[keyPath: toggle.keyPath] = id.hasSuffix(".on")
            return
        }
        switch id {
        case "express.length.30":
            length = .thirty
        case "wizard.history":
            open(.footage)
        case "wizard.regenerate":
            // The candidate's own Regenerate (MiniHighlightReviewView): the
            // selected one, with the typed note or the note already on it.
            guard !store.isWizardRunning else {
                store.presentNotice("Ask AI", "The Wizard is already working.")
                return
            }
            guard let candidate = selectedCandidate else {
                store.presentNotice("Ask AI", "Select a Highlights candidate in Footage first, then Regenerate.")
                return
            }
            var note = candidate.note
            if let typed = command.text?.trimmingCharacters(in: .whitespacesAndNewlines), !typed.isEmpty {
                note = typed
                if let index = store.miniRun?.candidates.firstIndex(where: { $0.id == candidate.id }) {
                    store.miniRun?.candidates[index].note = typed
                }
            }
            store.regenerateMiniCandidate(selectionID: candidate.id, note: note)
        case WizardAssistant.applyFramingAction:
            break
        case "wizard.generate", WizardAssistant.generateWithFramingAction, "wizard.openInEditor", "wizard.roughCut":
            guard canGenerateKept else {
                store.presentNotice("Ask AI", store.isWizardRunning ? "The Wizard is already working."
                                    : "Keep footage in Footage first, then Generate.")
                return
            }
            store.generateMiniReel(settings: miniSettings, flow: flow,
                mode: id == "wizard.openInEditor" ? .openInEditor : id == "wizard.roughCut" ? .roughCut : .render)
        default:
            break
        }
    }

    private func saveInstructions() {
        guard instructionsDirty, store.activeProfile.profileName == profileName else { return }
        store.saveActiveProfile()
        instructionsDirty = false
    }
}
