import SwiftUI

/// Edit Recipe (docs/Recipe-Editor-Plan.md): the recipe's look on one of
/// your videos on the left, where captions, name tags, the headline, the
/// logo and each overlay text or image are dragged into place or sent to a
/// spot from their position menus. On the right, Details (name, kinds,
/// description, and what the recipe sets, asks or leaves out) and every
/// setting, with Express's controls. One draft holds it all: one undo, and
/// one Save, which writes only what is changed here.
struct RecipeEditorSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let request: RecipeEditorRequest

    /// The recipe as the editor opened it.
    @State private var original: VideoRecipe?
    /// The recipe as edited.
    @State private var draft = RecipeDraft(VideoRecipe(id: "", name: "", settings: [:]))
    /// The draft's settings, as Express's controls hold them.
    @State private var mini = MiniWizardSettings()
    @State private var undoStack: [RecipeDraft] = []
    @State private var redoStack: [RecipeDraft] = []
    /// When the last undo step was taken: a slider's run of changes, or a
    /// run of typing, is one step.
    @State private var lastStep = Date.distantPast
    @AppStorage("recipeEditor.tab") private var tab: EditorTab = .details
    @State private var videoID: Int64?
    @State private var clips: [WizardPreviewClip] = []
    @State private var momentIndex = 0
    @State private var layout: WizardPreviewComposite.Layout?
    @State private var ordinals: [String: Int] = [:]
    @State private var problem: SaveProblem?
    @State private var confirmClose = false

    private enum SaveProblem: Identifiable {
        case newer(VideoRecipe)
        case deleted
        var id: String {
            switch self {
            case .newer(let recipe): "newer-\(recipe.version)"
            case .deleted: "deleted"
            }
        }
    }

    /// The editor's tabs: Details, then the settings' own.
    private enum EditorTab: String, CaseIterable {
        case details, picture, audio, overlays, package

        init(_ tab: WizardSettingsTab) { self = EditorTab(rawValue: tab.rawValue) ?? .details }
        /// nil for Details.
        var settings: WizardSettingsTab? { WizardSettingsTab(rawValue: rawValue) }
        var label: String { settings?.label ?? "Details" }
    }

    /// What the recipe would hold if saved now.
    private var fields: [String: JSONSetting] { draft.settings }

    private var video: VideoRecord? { store.videos.first { $0.id == videoID } }
    private var canvas: CGSize {
        let render = previewOptions.renderSettings
        return CGSize(width: render.width, height: render.height)
    }
    private var changes: RecipeDraft.Changes { original.map(draft.changes) ?? .init() }

    /// "2 changes: Caption position, Length asked each run", for the footer.
    private var changeLine: String {
        guard original != nil else { return "" }
        let labels = changes.labels(asked: draft.asked)
        guard !labels.isEmpty else { return "No changes yet." }
        return (labels.count == 1 ? "1 change: " : "\(labels.count) changes: ") + labels.joined(separator: ", ")
    }

    private var changed: Bool { !changes.isEmpty }

    /// Why Save is off; nil when the draft can be saved.
    private var saveProblem: String? {
        guard let original else { return nil }
        if let problem = draft.nameProblem(original: original, in: store.videoRecipes) { return problem }
        return fields.isEmpty && !original.settings.isEmpty ? "The recipe needs at least one setting." : nil
    }

    /// The tabs with unsaved changes in them.
    private var changedTabs: Set<EditorTab> {
        let changes = self.changes
        return Set(RecipeEditorRows.changedTabs(changes).map(EditorTab.init) + (changes.touchesDetails ? [.details] : []))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: 0) {
                previewColumn
                    .frame(width: 400)
                    .padding(Theme.spaceL)
                Divider()
                PageTabs(tabs: EditorTab.allCases, selection: $tab, label: \.label, fills: true, marked: changedTabs) { tab in
                    if let settings = tab.settings {
                        ScrollView {
                            settingsRows(settings)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        detailsTab
                    }
                }
                .padding(Theme.spaceL)
                .frame(minWidth: 0, maxWidth: .infinity)
            }
            Divider()
            footer
        }
        .frame(width: 1200, height: 860)
        .task { load() }
        .task(id: videoID) { await loadClips() }
        .alert(problemTitle, isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }),
               presenting: problem) { problem in
            if case .newer = problem {
                Button("Add My Changes to Theirs") { save(replacing: true) }
            }
            Button("Save as New Recipe") { saveAsNew() }
            Button("Cancel", role: .cancel) {}
        } message: { problem in
            switch problem {
            case .newer(let recipe):
                Text("\(recipe.version == original?.version ? "Its details were" : "Version \(recipe.version) was") saved while you were editing. Your changes can go on top of it (what you changed takes your values, the rest stays as it is), or into a new recipe.")
            case .deleted:
                Text("The recipe was deleted while you were editing. Your changes can be saved as a new recipe.")
            }
        }
        .confirmationDialog("Close without saving?", isPresented: $confirmClose) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("The changes made here are not in the recipe yet.")
        }
    }

    private var problemTitle: String {
        switch problem {
        case .newer: "“\(original?.name ?? "The recipe")” changed meanwhile"
        case .deleted: "“\(original?.name ?? "The recipe")” is gone"
        case nil: ""
        }
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(spacing: Theme.spaceS) {
            Text("Edit Recipe").font(.title3.weight(.semibold)).lineLimit(1).fixedSize()
            if let original {
                Text(VideoRecipes.cleaned(draft.name).isEmpty ? original.name : VideoRecipes.cleaned(draft.name))
                    .font(.title3).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Text(changes.bumpsVersion ? "v\(original.version) → v\(original.version + 1)" : "v\(original.version)")
                    .font(.badge).foregroundStyle(changes.bumpsVersion ? Color.accentColor : .secondary).lineLimit(1).fixedSize()
                    .help(changes.bumpsVersion ? "Saving makes the recipe's next version" : "The recipe's version")
            }
            Spacer(minLength: Theme.spaceS)
            RecipeChipsRow(chips: RecipeDescription.chips(fields)).fixedSize()
        }
        .padding(.horizontal, Theme.spaceL).padding(.vertical, Theme.spaceM)
    }

    private var footer: some View {
        HStack(spacing: Theme.spaceS) {
            Button { undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward").lineLimit(1).fixedSize() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(undoStack.isEmpty)
            Button { redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward").lineLimit(1).fixedSize() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(redoStack.isEmpty)
            if let saveProblem {
                FormCaption(saveProblem, tone: .warning)
            } else if !store.videoRecipesReady {
                FormCaption("The team's recipes have not arrived yet; sync first.", tone: .warning)
            } else {
                Text(changeLine)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .help(changeLine)
            }
            Spacer(minLength: Theme.spaceS)
            Button("Cancel") { changed ? (confirmClose = true) : dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Save as New Recipe") { saveAsNew() }
                .lineLimit(1).fixedSize()
                .disabled(original == nil || fields.isEmpty || !store.videoRecipesReady)
                .help("Keep the recipe as it is and save these settings as a new one")
            Button("Save") { save(replacing: false) }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!changed || saveProblem != nil || !store.videoRecipesReady)
                .help("Save the changes in every tab (for the whole team when the profile is shared)")
        }
        .padding(.horizontal, Theme.spaceL).padding(.vertical, Theme.spaceM)
    }

    // MARK: Preview and positions

    private var moment: WizardPreviewMoment? {
        guard clips.indices.contains(momentIndex) else { return nil }
        let clip = clips[momentIndex]
        return WizardPreviewMoment(clipID: clip.id, time: (clip.start + clip.end) / 2)
    }

    @ViewBuilder
    private var previewColumn: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            HStack(spacing: Theme.spaceS) {
                videoMenu
                Spacer(minLength: 0)
                if clips.count > 1 {
                    Button { momentIndex = (momentIndex - 1 + clips.count) % clips.count } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderlessHover)
                    .help("The moment before")
                    Text("Moment \(momentIndex + 1) of \(clips.count)")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
                    Button { momentIndex = (momentIndex + 1) % clips.count } label: {
                        Image(systemName: "chevron.right")
                    }
                    .buttonStyle(.borderlessHover)
                    .help("Another moment of the video")
                }
            }
            if let moment {
                WizardPreviewColumn(scenes: clips.map(\.scene), clips: clips, options: previewOptions,
                                    profile: store.activeProfile, thumbnails: store.thumbnails,
                                    onMove: { element, position in move(element, to: position) },
                                    onPlaceOverlay: { component, box in placeOverlay(component, box) },
                                    pinned: moment, drawsHeadline: true,
                                    onLayout: { layout = $0; ordinals = $1 })
                    .aspectRatio(max(0.1, previewOptions.renderSettings.aspectRatio), contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
                    .accessibilityLabel("Preview of the recipe; drag a caption, name tag, headline, logo or overlay item to place it")
                FormCaption("Drag anything on the picture to move it; drag an overlay item's edges to resize it. With two speakers a caption drag moves both; hold Option to move one. Hold Command to drag without snapping.")
            } else {
                RoundedRectangle(cornerRadius: Theme.mediaRadius).fill(.quaternary)
                    .aspectRatio(max(0.1, previewOptions.renderSettings.aspectRatio), contentMode: .fit)
                    .overlay {
                        Text(video == nil ? "Add a video to this project to see the recipe on it."
                             : "This video has nothing to show yet.")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                    }
            }
            positionRows
        }
    }

    private var videoMenu: some View {
        let videos = store.videos.filter(\.isPresent)
        return Menu {
            ForEach(videos) { video in
                Button(video.filename) { videoID = video.id; momentIndex = 0 }
            }
        } label: {
            Label(video?.filename ?? "Pick a Video", systemImage: "film").lineLimit(1).truncationMode(.middle)
        }
        .menuStyle(.button)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 220, alignment: .leading)
        .disabled(videos.isEmpty)
        .help("The video the recipe is shown on")
    }

    /// One row per element on the still: a spot on the reel, or back to its own place.
    @ViewBuilder
    private var positionRows: some View {
        let elements = placeableElements
        if !elements.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                SectionLabel("Positions")
                ForEach(elements, id: \.label) { element in
                    HStack(spacing: Theme.spaceS) {
                        Text(element.label).lineLimit(1).fixedSize()
                        Spacer(minLength: Theme.spaceS)
                        Menu {
                            ForEach(RecipeEditorEdits.Spot.allCases) { spot in
                                Button(spot.label) { place(element, at: spot) }
                            }
                        } label: {
                            Label("Move To", systemImage: "square.grid.3x3").lineLimit(1).fixedSize()
                        }
                        .menuStyle(.button).controlSize(.small).fixedSize()
                        .help("Put the \(element.label.lowercased()) at a spot on the reel")
                        Button("Reset") { reset(element) }
                            .controlSize(.small).lineLimit(1).fixedSize()
                            .disabled(!element.isMoved(fields))
                            .help("Back to where the \(element.label.lowercased()) goes on its own")
                    }
                    .font(.callout)
                }
            }
        }
    }

    private enum Element {
        case captions(CGRect), nameTags(CGRect), headline(CGRect), logo(CGRect), overlay(CGRect)

        var label: String {
            switch self {
            case .captions: "Captions"
            case .nameTags: "Name tags"
            case .headline: "Headline"
            case .logo: "Logo"
            case .overlay: "Overlay"
            }
        }

        var rect: CGRect {
            switch self {
            case .captions(let rect), .nameTags(let rect), .headline(let rect), .logo(let rect), .overlay(let rect): rect
            }
        }

        var keys: [String] {
            switch self {
            case .captions: ["captionPosition", "speakerCaptionPositions"]
            case .nameTags: ["nameTagPlacement"]
            case .headline: ["headlinePosition"]
            case .logo: ["watermarkPosition"]
            case .overlay: ["fixedOverlayPosition", "fixedOverlayEdits"]
            }
        }

        func isMoved(_ fields: [String: JSONSetting]) -> Bool {
            keys.contains { key in
                guard let value = fields[key] else { return false }
                return !RecipeDiff.same(.null, value)
            }
        }
    }

    private var placeableElements: [Element] {
        guard let layout else { return [] }
        var elements: [Element] = []
        if let caption = layout.captions.first { elements.append(.captions(caption.rect)) }
        if let tag = layout.tags.first { elements.append(.nameTags(tag)) }
        if let rect = layout.headline { elements.append(.headline(rect)) }
        if let rect = layout.logo { elements.append(.logo(rect)) }
        if let rect = layout.overlay { elements.append(.overlay(rect)) }
        return elements
    }

    // MARK: Details

    /// The name, kinds and description, then what the recipe sets, asks or leaves out.
    private var detailsTab: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Grid(alignment: .topLeading, horizontalSpacing: Theme.spaceM, verticalSpacing: Theme.spaceM) {
                GridRow {
                    detailLabel("Name")
                    TextField("Name", text: Binding(get: { draft.name }, set: { name in revise { $0.name = name } }),
                              prompt: Text("Fight Impact"))
                        .labelsHidden()
                }
                GridRow {
                    detailLabel("For")
                    RecipeKindsField(kinds: Binding(get: { draft.kinds }, set: { kinds in revise { $0.kinds = kinds } }),
                                     showsLabel: false)
                }
                GridRow {
                    detailLabel("Description")
                    VStack(alignment: .leading, spacing: Theme.spaceXS) {
                        TextEditor(text: Binding(get: { draft.shownDescription }, set: { text in
                            guard text != draft.shownDescription else { return }
                            revise { $0.description = text }
                        }))
                            .font(.callout).frame(height: 72)
                            .scrollContentBackground(.hidden)
                            .padding(4).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                            .accessibilityLabel("Description")
                        HStack {
                            let own = draft.description != nil
                            FormCaption(!own ? "Written from the settings, and follows them."
                                : draft.shownDescription.allSatisfy(\.isWhitespace) ? "Left blank, it is written from the settings."
                                : "Your own words; they stay as written.")
                            Spacer(minLength: Theme.spaceS)
                            Button("Write from Settings") { revise { $0.description = nil } }
                                .controlSize(.small).lineLimit(1).fixedSize()
                                .disabled(!own)
                                .help("Replace the description with a sentence written from what the recipe sets")
                        }
                    }
                }
            }
            .environment(\.formCaptionIndent, 0)
            RecipeChoiceList(fields: draft.fields, choice: draft.choice, choose: { choice, key in
                lastStep = .distantPast
                revise(rederive: true) { $0.choose(choice, for: key) }
            }, followProjectDubs: { useProject in
                change { $0[WizardPresetBridge.dubLanguagesFromKey] = useProject ? .string(LanguageTarget.fromProject) : nil }
            }, summary: "\(fields.count) set · \(draft.asked.count) asked",
               // Under the tab that changes it, whichever video is previewed.
               group: { RecipeEditorRows.tab($0, shown: .init()) ?? RecipeFields.field($0).tab },
               editTab: { RecipeEditorRows.tab($0, shown: shownRows) }, onEdit: { tab = EditorTab($0) })
        }
        .disabled(original == nil)
    }

    private func detailLabel(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            .accessibilityHidden(true)
    }

    // MARK: Settings

    /// The rows the previewed video brings: without a video, the settings
    /// tabs show only the reel's own.
    private var shownRows: RecipeEditorRows.Shown {
        guard let video else { return .init(video: false) }
        let flow = flow(video)
        return .init(nameTags: flow.showsNameTags, strikes: flow.showsStrikeActions,
                     audio: flow.showsAudioOptions, bRoll: flow.isPodcastOrInterview)
    }

    private func settingsRows(_ tab: WizardSettingsTab) -> some View {
        VStack(alignment: .leading, spacing: SettingsRowMetrics.plainRowSpacing) {
            if tab == .package { reelRows }
            settingsCard(tab)
        }
        .environment(\.settingsRowMarks, RecipeEditorRows.marks(draft))
    }

    /// What Express has no control for: the reel's length and the end card.
    /// (The headline card leads the Overlays tab.)
    @ViewBuilder
    private var reelRows: some View {
        VStack(alignment: .leading, spacing: SettingsRowMetrics.plainRowSpacing) {
            MiniRow("Length") {
                Picker("Length", selection: Binding(
                    get: { fields["targetDurationSeconds"]?.number.flatMap { $0 > 0 ? Int($0.rounded()) : nil } ?? 0 },
                    set: { seconds in change { $0["targetDurationSeconds"] = seconds > 0 ? .number(Double(seconds)) : .null } })) {
                    Text("Automatic").lineLimit(1).fixedSize().tag(0)
                    ForEach(lengthChoices, id: \.self) { seconds in
                        Text(seconds < 60 ? "\(seconds) s" : String(format: "%d:%02d", seconds / 60, seconds % 60)).lineLimit(1).fixedSize().tag(seconds)
                    }
                }
                .pickerStyle(.menu).fixedSize()
            }
            MiniRow("End card") {
                Toggle("End card", isOn: Binding(
                    get: { fields["includeOutro"]?.bool ?? false },
                    set: { on in change { $0["includeOutro"] = .bool(on) } }))
                    .labelsHidden().toggleStyle(.switch)
            }
        }
        .environment(\.settingsRowDividers, false)
    }

    /// The headline card, configured like the other overlays: the built-in
    /// card or a saved design, with its timing when it is a design.
    @ViewBuilder
    private var headlineRows: some View {
        let templates = OverlayTemplateStore.list().filter { !$0.composition.isEmpty }
        let on = fields["includeHeadline"]?.bool ?? false
        MiniRow("Headline") {
            Toggle("Headline", isOn: Binding(get: { on }, set: { value in change { $0["includeHeadline"] = .bool(value) } }))
                .labelsHidden().toggleStyle(.switch)
                .help("A title card with the reel's headline, written by the AI from the footage")
        }
        if on {
            let chosen = fields["headlineOverlayTemplate"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let design = templates.first { $0.name.caseInsensitiveCompare(chosen) == .orderedSame }?.name ?? ""
            MiniDependents {
                MiniRow("Headline design") {
                    Picker("Headline design", selection: Binding(
                        get: { design.isEmpty ? chosen : design },
                        set: { name in change { $0["headlineOverlayTemplate"] = name.isEmpty ? .null : .string(name) } })) {
                        Text("Built-in").lineLimit(1).fixedSize().tag("")
                        if design.isEmpty, !chosen.isEmpty {
                            Text("\(chosen) (not on this Mac)").lineLimit(1).fixedSize().tag(chosen)
                        }
                        ForEach(templates) { template in
                            Text(template.name).lineLimit(1).fixedSize().tag(template.name)
                        }
                    }
                    .pickerStyle(.menu).fixedSize()
                }
                if design.isEmpty {
                    FormCaption(chosen.isEmpty
                        ? "The headline in white capitals under your brand name, for the whole video. Pick a design from Resources → Overlays to style it yourself."
                        : "The design \u{201C}\(chosen)\u{201D} is not on this Mac, so the built-in card is used here.")
                        .lineLimit(nil)
                } else {
                    MiniRow("Starts at") {
                        HStack(spacing: Theme.spaceXS) {
                            TextField("Start", value: Binding(
                                get: { fields["headlineStart"]?.number ?? 0 },
                                set: { value in change { $0["headlineStart"] = value > 0 ? .number(value) : .null } }),
                                format: .number.precision(.fractionLength(0...1)))
                                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 64)
                                .accessibilityLabel("Headline start")
                            Text("s").foregroundStyle(.secondary)
                        }
                    }
                    MiniRow("Duration") {
                        let seconds = fields["headlineDuration"]?.number.flatMap { $0 > 0 ? $0 : nil }
                        HStack(spacing: Theme.spaceS) {
                            Picker("Duration", selection: Binding(
                                get: { seconds == nil },
                                set: { whole in change { $0["headlineDuration"] = whole ? .null : .number(3) } })) {
                                Text("Whole video").lineLimit(1).fixedSize().tag(true)
                                Text("Seconds").lineLimit(1).fixedSize().tag(false)
                            }
                            .pickerStyle(.segmented).fixedSize()
                            .accessibilityLabel("Headline duration")
                            if let seconds {
                                TextField("Seconds", value: Binding(
                                    get: { seconds },
                                    set: { value in change { $0["headlineDuration"] = value > 0 ? .number(value) : .null } }),
                                    format: .number.precision(.fractionLength(0...1)))
                                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 64)
                                    .accessibilityLabel("Headline seconds")
                                Text("s").foregroundStyle(.secondary)
                            }
                        }
                    }
                    FormCaption("The design's first replaceable text gets the headline, the second your brand name. Drag it on the preview or use Move To to place it.")
                        .lineLimit(nil)
                }
            }
        }
    }

    /// The preset lengths, plus the recipe's own when it is none of them.
    private var lengthChoices: [Int] {
        var choices = NanoPassagePick.lengths.map { Int($0) }
        if let own = fields["targetDurationSeconds"]?.number.map({ Int($0.rounded()) }), own > 0, !choices.contains(own) {
            choices.append(own)
            choices.sort()
        }
        return choices
    }

    @ViewBuilder
    private func settingsCard(_ tab: WizardSettingsTab) -> some View {
        if let video {
            MiniSettingsCard(settings: miniBinding, tab: .constant(tab), flow: flow(video),
                             run: MiniWizardRun(projectID: store.activeProjectID ?? 0, video: video, footageKind: .transcript,
                                                length: .automatic, batchID: "", candidates: [], options: previewOptions),
                             tabs: WizardSettingsTab.available(audio: true, voiceOver: false), fillsWords: false,
                             overlaysLead: AnyView(headlineRows), showsTabs: false)
                // Only what the user changes is an edit: the rows never
                // correct a missing design, track or key by themselves.
                .environment(\.settingsKeptAsGiven, true)
        } else {
            FormCaption("Pick a video to change the recipe's other settings with it on screen.")
        }
    }

    private func flow(_ video: VideoRecord) -> MiniWizardFlow {
        var flow = MiniWizardFlow()
        flow.video = video
        flow.hasTranscript = true
        flow.captionsEnabled = mini.captions
        // A recipe's strike settings are edited whether or not this video's strikes are scored yet.
        flow.hasScoredStrikes = video.type == .fight
        return flow
    }

    /// Express's controls write through `RecipeEditorEdits.applying`, so
    /// only what they change reaches the recipe.
    private var miniBinding: Binding<MiniWizardSettings> {
        Binding(get: { mini }, set: { new in
            let old = mini
            guard new != old else { return }
            var shown = new
            revise { shown = $0.apply(new, over: old) }
            mini = shown
        })
    }

    // MARK: Options for the preview

    private var previewOptions: WizardOptions {
        var options = RecipeOptions.options(fields, profile: store.activeProfile)
        // As Nano makes it: a headline card only when the recipe asks for one.
        options.includeHeadline = fields["includeHeadline"]?.bool ?? false
        options.projectID = store.activeProjectID
        if let path = video?.path { options.sourceVideoPaths = [path] }
        return options
    }

    // MARK: Changes

    /// A change to the settings: undoable, and Express's controls follow it
    /// unless they made it.
    private func change(rederive: Bool = true, _ edit: (inout [String: JSONSetting]) -> Void) {
        revise(rederive: rederive) { $0.edit(edit) }
    }

    /// One step of the edit, whatever it changes.
    private func revise(rederive: Bool = false, _ edit: (inout RecipeDraft) -> Void) {
        var next = draft
        edit(&next)
        guard next != draft else { return }
        let now = Date()
        if now.timeIntervalSince(lastStep) > 0.6 || undoStack.isEmpty { undoStack.append(draft) }
        lastStep = now
        redoStack.removeAll()
        draft = next
        if rederive { rederiveMini() }
    }

    /// Express's controls from the fields alone: a key the fields lack
    /// shows its default, not what the control showed before.
    private func rederiveMini() {
        mini = WizardPresetBridge.miniSettings(from: fields, base: MiniWizardSettings.defaults(profile: store.activeProfile))
    }

    private func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(draft)
        draft = previous
        lastStep = .distantPast
        rederiveMini()
    }

    private func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(draft)
        draft = next
        lastStep = .distantPast
        rederiveMini()
    }

    private func slot(_ caption: WizardPreviewComposite.CaptionBox) -> String? {
        caption.personKey.flatMap { ordinals[$0] }.map(CaptionSpeakerOrder.slot)
    }

    /// A caption, name tag, headline or logo dropped on the still.
    private func move(_ element: PreviewElement, to position: CustomPosition) {
        lastStep = .distantPast
        switch element {
        case .caption(let slot):
            moveCaptions(dragged: layout?.captions.firstIndex { self.slot($0) == slot } ?? 0, to: position,
                         alone: NSEvent.modifierFlags.contains(.option))
        case .nameTag:
            change { $0["nameTagPlacement"] = .string(position.string) }
        case .headline:
            change { $0["headlinePosition"] = .string(position.string) }
        case .logo:
            change { $0["watermarkPosition"] = .string(position.string) }
        }
    }

    private func moveCaptions(dragged: Int, to position: CustomPosition, alone: Bool) {
        guard let layout else { return }
        let boxes = layout.captions.map { RecipeEditorEdits.CaptionBox(slot: slot($0), rect: $0.rect) }
        let speakers: [String: String]? = fields["speakerCaptionPositions"]?.decodeValue()
        let result = RecipeEditorEdits.movingCaptions(boxes, dragged: dragged, to: position, alone: alone, canvas: canvas,
                                                      captionPosition: fields["captionPosition"]?.string,
                                                      speakerPositions: speakers)
        change {
            RecipeEditorEdits.put(result.captionPosition.map(JSONSetting.string), "captionPosition", in: &$0)
            RecipeEditorEdits.put(result.speakerPositions.map(JSONSetting.dictionaryValue), "speakerCaptionPositions", in: &$0)
        }
    }

    /// An overlay text or image moved or resized on the still.
    private func placeOverlay(_ component: OverlayComponent, _ box: CGRect) {
        lastStep = .distantPast
        var edits = OverlayEdits.split(fields["fixedOverlayEdits"]?.string)
        var placed = box
        // A whole-design position re-centres the design after every item
        // move: build it into each item first, then place this one where
        // it was dropped (the handle reports it without that position).
        if CustomPosition(fields["fixedOverlayPosition"]?.string) != nil, let template = overlayTemplate {
            edits = WizardFixedOverlay.bakedEdits(options: previewOptions, template: template)
            if let shift = layout?.overlayShift, canvas.width > 0, canvas.height > 0 {
                placed = box.offsetBy(dx: shift.x / canvas.width, dy: shift.y / canvas.height)
            }
        }
        edits.place(component, at: placed)
        change {
            RecipeEditorEdits.put(edits.trimmed.map { .string($0.joined) }, "fixedOverlayEdits", in: &$0)
            RecipeEditorEdits.put(nil, "fixedOverlayPosition", in: &$0)
        }
    }

    /// The overlay design the recipe uses, when it still exists.
    private var overlayTemplate: OverlayTemplate? {
        guard let name = previewOptions.fixedOverlayTemplate else { return nil }
        return OverlayTemplateStore.list().first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The whole overlay to a spot: every item moves by the same amount,
    /// written into its own placement.
    private func moveOverlay(to position: CustomPosition, from rect: CGRect) {
        guard let template = overlayTemplate, canvas.width > 0, canvas.height > 0 else { return }
        let moving = CGPoint(x: position.x - rect.midX / canvas.width, y: position.y - rect.midY / canvas.height)
        let edits = WizardFixedOverlay.bakedEdits(options: previewOptions, template: template, moving: moving)
        change {
            RecipeEditorEdits.put(edits.trimmed.map { .string($0.joined) }, "fixedOverlayEdits", in: &$0)
            RecipeEditorEdits.put(nil, "fixedOverlayPosition", in: &$0)
        }
    }

    private func place(_ element: Element, at spot: RecipeEditorEdits.Spot) {
        lastStep = .distantPast
        let position = RecipeEditorEdits.position(spot, size: element.rect.size, canvas: canvas)
        switch element {
        case .captions: moveCaptions(dragged: 0, to: position, alone: false)
        case .nameTags: change { $0["nameTagPlacement"] = .string(position.string) }
        case .headline: change { $0["headlinePosition"] = .string(position.string) }
        case .logo: change { $0["watermarkPosition"] = .string(position.string) }
        case .overlay: moveOverlay(to: position, from: element.rect)
        }
    }

    private func reset(_ element: Element) {
        lastStep = .distantPast
        change { fields in
            for key in element.keys { RecipeEditorEdits.put(nil, key, in: &fields) }
        }
    }

    // MARK: Loading and saving

    private func load() {
        guard original == nil, let recipe = store.videoRecipe(id: request.recipeID) else { return }
        original = recipe
        draft = RecipeDraft(recipe)
        rederiveMini()
        let videos = store.videos.filter(\.isPresent)
        videoID = request.videoID.flatMap { id in videos.first { $0.id == id }?.id }
            ?? videos.first { video in video.type.map { recipe.matches(kind: VideoRecipes.kind(for: $0)) } ?? false }?.id
            ?? videos.first?.id
    }

    private func loadClips() async {
        layout = nil
        guard let video, let database = store.database else { clips = []; return }
        let scenes = (try? await database.fetchScenes(videoID: video.id)) ?? []
        // Another video picked meanwhile: its own load fills the moments.
        guard !Task.isCancelled, videoID == video.id else { return }
        let shown = RecipeSnapshotScenes.plan(scenes: scenes, videos: [video], runOnly: true, runVideoIDs: [video.id])
            .filter { $0.videoID == video.id }
        clips = shown.prefix(60).enumerated().map { index, scene in
            WizardPreviewClip(id: "\(scene.id)", title: "Moment \(index + 1)", scene: scene,
                              start: scene.startTime, end: scene.endTime)
        }
        momentIndex = min(momentIndex, max(0, clips.count - 1))
    }

    private func save(replacing: Bool) {
        guard let original else { return }
        guard let latest = store.videoRecipe(id: original.id) else { problem = .deleted; return }
        switch RecipeEditorEdits.save(original: original, latest: latest, draft: draft, replacing: replacing) {
        case .unchanged:
            dismiss()
        case .conflict(let newer):
            problem = .newer(newer)
        case .save(let recipe):
            guard store.saveVideoRecipe(recipe) else { return }
            store.recipeEditorSaved(recipe, source: request.source)
            dismiss()
        }
    }

    private func saveAsNew() {
        guard let original else { return }
        let recipe = RecipeEditorEdits.newRecipe(from: store.videoRecipe(id: original.id) ?? original, draft: draft,
                                                 in: store.videoRecipes)
        guard store.saveVideoRecipe(recipe) else { return }
        store.requestedRecipeID = request.source == .recipes ? recipe.id : nil
        dismiss()
    }
}
