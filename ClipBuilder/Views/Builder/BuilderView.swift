import SwiftUI
import UniformTypeIdentifiers

/// Clip Builder: scene browser on the left; preview + inspector above the
/// multi-track timeline on the right; Generate renders through the
/// multitrack pipeline into the Library.
struct BuilderView: View {
    @Environment(\.workspacePageVisible) private var pageVisible
    @Environment(AppStore.self) private var store
    @Environment(\.undoManager) private var undoManager

    @State private var playingClip: TimelineClip?
    @State private var drawingRequest: BuilderTelestratorRequest?
    @State private var drawingError: String?
    @State private var showScenePicker = false
    /// Width of the timeline pane. Under `compactControlsWidth` the controls
    /// bar drops its menu titles; under `tightControlsWidth` also the
    /// "Timeline" caption, the Add title, the zoom glyphs, the dividers and
    /// the effects badge, so the bar,
    /// and with it the track header column, never grows wider than the pane
    /// down to its 560-point minimum.
    @State private var timelinePaneWidth: CGFloat = 0
    private static let compactControlsWidth: CGFloat = 1200
    private static let tightControlsWidth: CGFloat = 800
    /// From here up the menus show a short word each; under it only icons.
    private static let wordsControlsWidth: CGFloat = 920
    @State private var showBRollPicker = false
    @AppStorage("builder.browserTab") private var browserTab = "scenes"
    @State private var pickerFind: BuilderWizardPickerRequest?
    @State private var wizardModel: WizardSheetModel?
    @State private var pendingPickerPreview: WizardSheetModel?
    @State private var showImagePicker = false
    @State private var showGenerateImage = false
    @State private var generateImagePrefill = ""
    @State private var confirmClear = false
    @State private var showAllTimelines = false
    #if DEBUG
    @State private var showScriptPreview = false
    #endif

    /// The open timeline's name is the switcher: every timeline in the
    /// project is one click away. It heads the left column, under the window
    /// title and above the browser tabs, with the timeline actions in a "…"
    /// menu beside it.
    private var timelineSwitcher: some View {
        HStack(spacing: Theme.spaceS) {
            Text("Timeline")
                .foregroundStyle(.secondary)
                .lineLimit(1).fixedSize()
            Menu {
                ForEach(store.switchableTimelines) { timeline in
                    Button {
                        store.switchTimeline(to: timeline)
                    } label: {
                        if timeline.id == store.openTimelineID {
                            Label(timeline.name, systemImage: "checkmark")
                        } else {
                            Text(timeline.name)
                        }
                    }
                }
            } label: {
                // The menu draws its own indicator; a chevron in the label doubled it.
                Text(store.openTimeline?.name ?? "Timeline")
            }
            .help("Switch to another timeline in this project. ⌥⌘[ and ⌥⌘] cycle.")
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 320)

            ViewThatFits(in: .horizontal) {
                allTimelinesButton.labelStyle(.titleAndIcon)
                allTimelinesButton.labelStyle(.iconOnly)
            }

            Menu {
                timelineActions
            } label: {
                timelineActionLabel("More Actions", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Timeline actions: new, duplicate")
            .accessibilityLabel("More Actions")
        }
        .padding(.horizontal, Theme.spaceM)
        .padding(.top, Theme.spaceS)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var timelineActions: some View {
        Button {
            store.createTimeline()
        } label: {
            timelineActionLabel("New Timeline", systemImage: "plus")
        }
        .help("New Timeline")
        Button {
            if let timeline = store.openTimeline {
                store.duplicateTimeline(timeline, openCopy: true)
            }
        } label: {
            timelineActionLabel("Duplicate This Timeline", systemImage: "plus.square.on.square")
        }
        .help("Duplicate This Timeline")
        .disabled(store.openTimeline == nil)
    }

    private var allTimelinesButton: some View {
        Button {
            showAllTimelines = true
        } label: {
            timelineActionLabel("All Timelines", systemImage: "list.bullet").lineLimit(1).fixedSize()
        }
        .help("See every timeline of this project")
    }

    /// Same-size icon for every timeline action, so the bordered buttons
    /// share one height whatever the symbol's shape.
    private func timelineActionLabel(_ title: String, systemImage: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .frame(width: 16, height: 16)
        }
    }

    private func openDrawing(_ clip: TimelineClip) {
        guard let request = BuilderTelestratorRequest(clip: clip, store: store) else {
            reportDrawingError("The clip's source file is unavailable.")
            return
        }
        store.stopBuilderPreview()
        drawingRequest = request
    }

    private func removeDrawing(_ clip: TimelineClip) {
        if case .failure(let error) = store.builder.setDrawing(clip.uid, drawing: nil) {
            reportDrawingError(error.reason)
        }
    }

    private func reportDrawingError(_ message: String) {
        ErrorLog.record("Builder drawing", message)
        drawingError = message
    }

    /// Developer script tools, shown as buttons in the Scripts tab.
    private var scriptTools: BuilderScriptTools? {
        #if DEBUG
        BuilderScriptTools(exportReference: exportScriptReference,
                           runJavaScriptFile: runJavaScriptFile,
                           previewJSON: { showScriptPreview = true })
        #else
        nil
        #endif
    }

    #if DEBUG
    private func runJavaScriptFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.javaScript]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let wizard = WizardSheetModel(store: store)
            showWizard(wizard)
            do {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                guard data.count <= 256 * 1024, let source = String(data: data, encoding: .utf8) else {
                    throw ScriptError.invalid("Expected a UTF-8 JavaScript file of at most 256 KiB.")
                }
                wizard.beginJavaScript(source: source)
            } catch { wizard.refuseJavaScriptFile(error) }
        }
    }
    #endif

    var body: some View {
        let model = store.builder
        VStack(spacing: 0) {
            if store.isPlanningIntoBuilder {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Preparing a timeline from the template… You can keep editing.")
                    Spacer()
                    Button("Stop") { store.cancelWizard() }
                }.padding(12).background(.quinary)
            }
            HSplitView {
                VStack(spacing: 0) {
                    timelineSwitcher
                    ClipBrowserPane(selectedTab: $browserTab, wizardModel: wizardModel,
                                    discardWizard: discardWizard, openWizardPicker: openWizardPicker,
                                    scriptTools: scriptTools)
                }
                    // Wide enough for the four browser tabs: a segmented picker
                    // never compresses and measures 328 points plus the pane's
                    // 8-point padding on each side. Narrower widths centre the
                    // content in the pane and clip both edges, which cut the
                    // Wizard's Run button at the old 320-point minimum.
                    .rememberedPaneWidth("pane.builder.browser", min: 352, initial: 360, max: 480)
                    .frame(maxHeight: .infinity, alignment: .top)
                // Preview/inspector above, timeline below, with a draggable
                // divider between them; the timeline's height is remembered.
                VSplitView {
                    HSplitView {
                        // The preview only needs room for its controls; the
                        // inspector may take most of the width when someone is
                        // editing settings rather than watching.
                        BuilderWorkspacePreview(onAddClip: { showScenePicker = true })
                            .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                            .layoutPriority(1)
                        BuilderInspector(onDrawing: openDrawing, onRemoveDrawing: removeDrawing)
                            .rememberedPaneWidth("pane.builder.inspector", min: 300, initial: 310, max: 1200)
                            .frame(maxHeight: .infinity)
                    }
                    .frame(minHeight: 220, maxHeight: .infinity)

                    VStack(spacing: 0) {
                    controlsBar
                    if let result = store.builderPlanResult, result.matches(store: store) {
                        HStack {
                            Text("Plan ready").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Fix with Wizard…", systemImage: "wand.and.stars") {
                                if let preview = result.makeWizard(store: store) { showWizard(preview) }
                            }
                            .labelStyle(.iconOnly)
                            .help("Fix with Wizard… Preview an editing request on this planned timeline, then Apply manually")
                        }
                        .padding(.horizontal, Theme.spaceM)
                        .padding(.bottom, Theme.spaceS)
                    }
                    Divider()

                    TimelineView(onPlayClip: { playingClip = $0 })
                        .frame(maxHeight: .infinity)
                    }
                    // Leading-aligned and clipped: if the bar is still wider than
                    // the pane, the overflow is cut on the right, never the
                    // "Timeline" text or the track header column on the left.
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { timelinePaneWidth = $0 }
                    .rememberedPaneHeight("pane.builder.timeline", min: 180, initial: 300)
                }
                .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Button("Show Wizard") {
                browserTab = "wizard"
                ensureWizard()
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .help("Switch to the Wizard tab. ⇧⌘W.")
            .disabled(store.openTimelineID == nil)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .screenTitle(store.openTimeline?.name ?? "Timeline", subtitle: "\(store.activeProject?.name ?? "Project") · \(model.document.videoTrack.count) clips · \(model.totalDuration.timecode)")
        .askAI(BuilderAssistant())
        .background { BuilderCleanupCutsPublisher() }
        .sheet(isPresented: $showAllTimelines) { TimelinesView(presentedAsSheet: true) }
        .toolbar {
            if pageVisible {
                ToolbarItem {
                    Button {
                        if let id = store.openTimelineID { store.startHookVariants(timelineID: id) }
                    } label: {
                        ToolbarBubbleLabel(text: "Hook variants…", systemImage: "rectangle.split.3x1")
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .disabled(model.document.videoTrack.isEmpty || store.openTimelineID == nil
                              || store.openTimelineID.map(store.isMakingHookVariants) == true
                              || FootageAvailability.missingSource(document: model.document, scenes: model.scenes) != nil)
                    .help(store.openTimelineID.map(store.isMakingHookVariants) == true
                          ? "Hook variants are being made for this timeline — see the status bar"
                          : "Render this timeline with alternative openings and pick the best hook side by side")
                }
                ToolbarItem {
                    Button(role: .destructive) {
                        confirmClear = true
                    } label: {
                        ToolbarBubbleLabel(text: "Clear", systemImage: "trash")
                    }
                    .disabled(model.document.isEmpty)
                    .help("Remove everything from the timeline")
                }
                ToolbarItem(placement: .primaryAction) {
                    if store.isBuilderRendering {
                        Button {
                            store.cancelBuilderRender()
                        } label: {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                ToolbarBubbleLabel(text: "Stop", systemImage: "stop.circle")
                            }
                        }
                        .help("Stop the render")
                    } else {
                        Button {
                            store.renderBuilderTimeline()
                        } label: {
                            ToolbarBubbleLabel(text: "Render to Exports", systemImage: "play.rectangle.fill")
                        }
                        .disabled(model.document.videoTrack.isEmpty || store.isBuilderPreviewRendering
                                  || FootageAvailability.missingSource(document: model.document, scenes: model.scenes) != nil)
                        .help(FootageAvailability.missingSource(document: model.document, scenes: model.scenes) != nil
                              ? VideoRecord.notPresentReason
                              : store.isBuilderPreviewRendering ? "Wait for the temporary Render Preview to finish"
                              : "Render the timeline to a video in Exports")
                    }
                }
            }
        }
        .confirmationDialog("Clear the timeline?", isPresented: $confirmClear) {
            Button("Clear Timeline", role: .destructive) {
                model.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes every clip, music block, and text overlay. You can undo this with ⌘Z.")
        }
        .onAppear {
            model.undoManager = undoManager
            browserTab = ClipBrowserPane.restoredTab(browserTab)
            wizardModel = store.builderWizard
            if browserTab == "wizard" || browserTab == "scripts" { ensureWizard() }
        }
        .onChange(of: model.pendingGenerateImagePrompt) { _, prompt in
            guard let prompt else { return }
            generateImagePrefill = prompt
            model.pendingGenerateImagePrompt = nil
            showGenerateImage = true
        }
        .onChange(of: model.pendingAssistantWizard) { _, token in
            guard token != nil, let wizard = store.builderWizard else { return }
            showWizard(wizard)
            model.pendingAssistantWizard = nil
        }
        .onChange(of: browserTab) { _, tab in
            let restored = ClipBrowserPane.restoredTab(tab)
            if restored != tab { browserTab = restored; return }
            if tab == "wizard" || tab == "scripts" { ensureWizard() }
        }
        .onChange(of: wizardModel?.identityMatches) { _, matches in
            if matches == false, wizardModel?.identityMatches == false {
                wizardModel?.dismiss()
                wizardModel = nil
                if browserTab == "wizard" || browserTab == "scripts" { ensureWizard() }
            }
        }
        .task(id: wizardModel.map { ObjectIdentifier($0) }) {
            guard let wizardModel else { return }
            await wizardModel.refreshExamples()
            await wizardModel.refreshBeforeVersion()
        }
        .onChange(of: undoManager) { _, manager in
            model.undoManager = manager
        }
        .sheet(item: Binding(
            get: { store.finishedBuilderRender },
            set: { if $0 == nil { store.finishedBuilderRender = nil } })) { render in
            PlayerSheet(url: render.url, title: "\(render.title) · \(render.duration.timecode)")
        }
        .sheet(item: $drawingRequest) { request in
            TelestratorSheet(videoURL: request.videoURL, initialTime: request.sourceTime,
                             duration: request.duration, aspect: request.aspect,
                             visibleRect: request.visibleRect, range: nil,
                             existing: request.clip.telestration, lockTime: true,
                             allowsMotion: false) { drawing in
                request.save(drawing, store: store)
            }
        }
        .alert("Drawing not changed", isPresented: Binding(
            get: { drawingError != nil }, set: { if !$0 { drawingError = nil } })) {
            Button("OK") { drawingError = nil }
        } message: {
            Text(drawingError ?? "")
        }
        .sheet(item: $playingClip) { clip in
            PlayerSheet(url: model.sourceURL(for: clip) ?? URL(fileURLWithPath: "/"),
                        title: model.scene(for: clip)?.videoFilename ?? "Clip",
                        startTime: clip.sourceStart ?? 0,
                        endTime: (clip.sourceStart ?? 0) + clip.sourceSpan)
        }
        .sheet(isPresented: $showScenePicker) {
            BuilderScenePickerSheet()
        }
        .onChange(of: store.builderPlanResult?.id, initial: true) { _, _ in
            if let result = store.builderPlanResult, result.openRequested,
               let preview = result.makeWizard(store: store) {
                store.builderPlanResult?.openRequested = false
                showWizard(preview)
            }
        }
        .sheet(isPresented: $showBRollPicker, onDismiss: {
            pickerFind = nil
            if let preview = pendingPickerPreview {
                pendingPickerPreview = nil
                showWizard(preview)
            }
        }) {
            BuilderBRollPickerSheet(wizardFind: pickerFind) { pendingPickerPreview = $0 }
        }
        .onChange(of: model.brollRequest) { _, request in
            if request != nil { showBRollPicker = true }
        }
        .sheet(isPresented: $showImagePicker) {
            ImagePickerSheet { urls in
                for url in urls { model.addImage(path: url.path) }
            }
        }
        .sheet(isPresented: $showGenerateImage, onDismiss: { generateImagePrefill = "" }) {
            GenerateImageSheet(builder: model, prefill: generateImagePrefill)
        }
        #if DEBUG
        .sheet(isPresented: $showScriptPreview) { BuilderScriptDebugView() }
        #endif
        .onDeleteCommand {
            deleteSelection()
        }
        .background {
            PlaybackSpaceKey(isActive: pageVisible && !model.document.videoTrack.isEmpty,
                             toggle: store.toggleBuilderPlayback)
        }
    }

    private func ensureWizard() {
        if let wizardModel, wizardModel.identityMatches { return }
        wizardModel?.dismiss()
        wizardModel = nil
        guard store.openTimelineID != nil else { return }
        let model = WizardSheetModel(store: store)
        wizardModel = model
        store.builderWizard = model
    }

    #if DEBUG
    private func exportScriptReference() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "Builder-Scripting-Reference.md"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try BuilderCommandCatalog.referenceText.write(to: url, atomically: true, encoding: .utf8)
            } catch { NSAlert(error: error).runModal() }
        }
    }
    #endif

    private func showWizard(_ model: WizardSheetModel) {
        if wizardModel !== model { wizardModel?.dismiss() }
        wizardModel = model
        store.builderWizard = model
        browserTab = "wizard"
    }

    private func discardWizard() {
        wizardModel?.dismiss()
        wizardModel = nil
        browserTab = "scenes"
    }

    private func openWizardPicker(_ request: BuilderWizardPickerRequest) {
        pickerFind = request
        store.builder.brollRequest = .init(time: request.time, track: request.track)
        showBRollPicker = true
    }

    // MARK: - Controls bar

    private var controlsBar: some View {
        let model = store.builder
        let _ = model.revision
        let undo = model.undoManager
        let compact = timelinePaneWidth > 0 && timelinePaneWidth < Self.compactControlsWidth
        let tight = timelinePaneWidth > 0 && timelinePaneWidth < Self.tightControlsWidth
        let iconsOnly = timelinePaneWidth > 0 && timelinePaneWidth < Self.wordsControlsWidth
        return HStack(spacing: tight ? Theme.spaceS : Theme.spaceM) {
            if !tight {
                Text("Timeline")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
            }

            HStack(spacing: Theme.spaceXS) {
                Button("Undo", systemImage: "arrow.uturn.backward") { undo?.undo() }
                    .disabled(!(undo?.canUndo ?? false))
                    .help(undo?.canUndo == true ? undo?.undoMenuItemTitle ?? "Undo" : "Nothing to undo")
                Button("Redo", systemImage: "arrow.uturn.forward") { undo?.redo() }
                    .disabled(!(undo?.canRedo ?? false))
                    .help(undo?.canRedo == true ? undo?.redoMenuItemTitle ?? "Redo" : "Nothing to redo")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderlessHover)

            BuilderAddMenu(showScenePicker: $showScenePicker,
                           showImagePicker: $showImagePicker,
                           showGenerateImage: $showGenerateImage,
                           showBRollPicker: $showBRollPicker)
                .labelStyle(TimelineControlLabelStyle(compact: tight))

            SplitClipButton()
                .labelStyle(TimelineControlLabelStyle(compact: iconsOnly))

            if !tight { Divider().frame(height: 16) }

            CropStyleMenu(short: compact)
                .labelStyle(TimelineControlLabelStyle(compact: iconsOnly))

            Menu {
                Picker("Canvas", selection: Binding(
                    get: { model.document.renderSettings.preset },
                    set: { preset in
                        var settings = model.document.renderSettings
                        settings.preset = preset
                        model.setRenderSettings(settings)
                    })) {
                    ForEach(RenderPreset.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                Toggle("Keep Clear of Platform Buttons", isOn: Binding(
                    get: { model.document.renderSettings.platformSafeArea.enabled },
                    set: { enabled in
                        var settings = model.document.renderSettings
                        settings.platformSafeArea.enabled = enabled
                        model.setRenderSettings(settings)
                    }))
                Menu("Platforms") {
                    ForEach(SocialPlatform.allCases) { platform in
                        Toggle(platform.label, isOn: Binding(
                            get: { model.document.renderSettings.platformSafeArea.platforms.contains(platform) },
                            set: { on in
                                var settings = model.document.renderSettings
                                if on {
                                    if !settings.platformSafeArea.platforms.contains(platform) {
                                        settings.platformSafeArea.platforms.append(platform)
                                    }
                                } else {
                                    settings.platformSafeArea.platforms.removeAll { $0 == platform }
                                }
                                model.setRenderSettings(settings)
                            }))
                    }
                }
                Picker("Quality", selection: Binding(
                    get: { model.document.renderSettings.quality },
                    set: { quality in
                        var settings = model.document.renderSettings
                        settings.quality = quality
                        model.setRenderSettings(settings)
                    })) {
                    ForEach(EncodeQuality.allCases) { quality in
                        Text(quality.label).tag(quality)
                    }
                }
            } label: {
                Label(compact ? "Shape" : model.document.renderSettings.preset.label, systemImage: "aspectratio")
            }
            .labelStyle(TimelineControlLabelStyle(compact: iconsOnly))
            .help("Output canvas (\(model.document.renderSettings.preset.label)) and encode quality for this timeline")

            Menu {
                Picker("Cadence", selection: Binding(
                    get: { model.document.pacing.cadence },
                    set: { cadence in
                        var pacing = model.document.pacing
                        pacing.cadence = cadence
                        model.setPacing(pacing)
                    })) {
                    ForEach(CutCadence.allCases) { cadence in
                        Text(cadence.label).tag(cadence)
                    }
                }
                Picker("Curve", selection: Binding(
                    get: { model.document.pacing.curve },
                    set: { curve in
                        var pacing = model.document.pacing
                        pacing.curve = curve
                        model.setPacing(pacing)
                    })) {
                    ForEach(PaceCurve.allCases) { curve in
                        Text(curve.label).tag(curve)
                    }
                }
            } label: {
                Label(compact ? "Cut guide" : "Cut guide: \(model.document.pacing.cadence.label)", systemImage: "metronome")
            }
            .labelStyle(TimelineControlLabelStyle(compact: iconsOnly))
            .help("Cadence guide shown on the timeline ruler (\(model.document.pacing.cadence.label))")

            Spacer(minLength: Theme.spaceS)

            if !tight {
                Image(systemName: "minus.magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Slider(value: Binding(
                get: { model.pointsPerSecond },
                set: { model.pointsPerSecond = $0 }),
                in: 20...200)
                .frame(width: tight ? 50 : compact ? 80 : 140)
                .accessibilityLabel("Timeline zoom")
                .accessibilityValue("\(Int(model.pointsPerSecond)) points per second")
            if !tight {
                Image(systemName: "plus.magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }

            if !tight { Divider().frame(height: 16) }

            BuilderPreviewControls(compact: compact, tight: tight)
        }
        .controlSize(.small)
        .padding(.horizontal, Theme.spaceM)
        .padding(.vertical, Theme.spaceS)
    }

    private func deleteSelection() {
        let model = store.builder
        switch model.selection {
        case .clip(let uid): model.removeClip(uid)
        case .sound(let uid): model.removeSound(uid)
        case .dubLine: break // Placement and deletion belong to Review lines.
        case .text(let uid): model.removeText(uid)
        case .image(let uid): model.removeImage(uid)
        case .overlay(let uid): model.removeOverlayBlock(uid)
        case .crop(let uid): model.removeCropBlock(uid)
        case nil: break
        }
    }
}

/// Timeline controls-bar menus: full title and icon when the pane is wide,
/// icon only when it is narrow. A plain style switch, not a ViewThatFits,
/// because these labels sit on AppKit-hosted menus.
struct TimelineControlLabelStyle: LabelStyle {
    var compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        if compact {
            // Keeps the title for VoiceOver.
            Label(configuration).labelStyle(.iconOnly)
        } else {
            HStack(spacing: Theme.spaceXS) {
                configuration.icon
                configuration.title.lineLimit(1)
            }
        }
    }
}

/// Cuts the clip under the playhead in two. Its own view because it reads
/// the playhead (see `CropStyleMenu`).
private struct SplitClipButton: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Button("Split", systemImage: "square.and.line.vertical.and.square") {
            if case .failure(let failure) = store.builder.splitAtPlayhead() {
                store.presentError("This clip can't be split here. \(failure.reason)")
            }
        }
        .fixedSize()
        .keyboardShortcut("b", modifiers: .command)
        .disabled(store.builder.playheadSplitTarget == nil)
        .help("Split the clip at the playhead: the selected clip, or the main clip under it (⌘B)")
    }
}

/// Crop style for the selected block, or the one under the playhead. Its
/// own view because it reads the playhead: inline in the controls bar it
/// would re-evaluate the whole Builder (browser, preview, every lane) on
/// each scrub pixel.
private struct CropStyleMenu: View {
    @Environment(AppStore.self) private var store
    /// Narrow bar: the word without the layout's name.
    var short = false

    var body: some View {
        let model = store.builder
        let target = model.targetCropBlock
        Menu {
            ForEach(BuilderTimelineModel.availableCropLayouts(including: target?.layout), id: \.self) { layout in
                Button {
                    if let target { model.setCropLayout(layout, for: target.uid) }
                } label: {
                    if let target, target.layout == layout {
                        Label(layout.displayName, systemImage: "checkmark")
                    } else {
                        Text(layout.displayName)
                    }
                }
            }
        } label: {
            Label(short ? "Screen" : "Screen: \(target?.layout.displayName ?? "—")", systemImage: "rectangle.split.1x2")
        }
        .disabled(target == nil)
        .help("Change the Screen Layout of the selected crop block (or the one at the playhead). Layouts come from Resources > Screen Layouts.")
    }
}
