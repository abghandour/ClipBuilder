import SwiftUI

/// The recipe controls of a wizard's Settings step (Express and Full), in
/// two places. The header, above the settings tabs, names the recipe in use
/// ("Custom" when none is) with Load Recipe… (a sheet: posters three to a
/// row, a wide one across the row, the picked recipe's settings in a column
/// beside them), Save as Recipe… (only with changes) and Reset, then its
/// team update and asks.
/// The footer, under the tabs, lists every hand change with a revert per row.
/// Both wizards show the buttons as `.actions` at the end of the step tabs
/// row instead (beside New in Express), and the header (`buttonsInHeader`
/// false) only names the recipe.
/// Loading, and Reset, ask first when they replace settings made by hand.
/// Loading a recipe whose overlay has replaceable texts keeps the words
/// typed before it, or fills them from the run's footage.
/// The wizard owns its settings; this view reads them as the Full wizard's
/// dictionary (`current`) and hands back whole dictionaries to write.
struct RecipeShelf: View {
    enum Part { case header, footer, actions }

    @Environment(AppStore.self) private var store
    let part: Part
    let express: Bool
    /// Live settings in the Full wizard's field shape.
    let current: [String: JSONSetting]
    /// Keys this wizard can show; nil compares everything (Full).
    var comparedKeys: Set<String>? = nil
    /// Videos of the run on screen, for "This run's footage".
    var runVideoIDs: Set<Int64> = []
    /// Write a whole settings dictionary back into the wizard.
    let write: ([String: JSONSetting]) -> Void
    /// False when the buttons sit elsewhere as the `.actions` part.
    var buttonsInHeader = true
    /// The wizard's settings as they are now, for work that finishes after
    /// a wait (`current` is the value when this view was made). It must
    /// read the wizard's live state; nil turns off filling overlay texts.
    var live: (() -> [String: JSONSetting])? = nil
    /// Live settings as the wizard would hold them after a write. Recipe
    /// values it cannot hold are compared as what it would make of them, so
    /// they never show as changes.
    var projected: (([String: JSONSetting]) -> [String: JSONSetting])? = nil
    /// The profile's default settings in `current`'s shape: what "Custom"
    /// compares against. Nil counts every setting as made by hand.
    var defaults: (() -> [String: JSONSetting])? = nil
    /// "Reset": back to the profile's defaults; nil hides it.
    var reset: (() -> Void)? = nil
    /// A 10 s rough cut of this run with the settings on screen, run after a
    /// double-clicked recipe loads; nil turns that off.
    var preview: (() -> Void)? = nil
    /// Why Preview cannot run now (no kept takes, a job running); nil when it
    /// can. Read when the shelf is drawn, for the hint: `preview` itself
    /// re-checks live state, since a load can finish after a job ends or starts.
    var previewBlocked: String? = nil
    static let previewSeconds: Double = 10
    @AppStorage("recipes.snapshotSource") private var snapshotSource: RecipeSnapshotSource = .profile
    @State private var saveSheet: RecipeSaveSheet.Mode?
    @State private var loadSheet = false
    @State private var confirmReset = false
    /// The recipe picked in the Load sheet; nil shows the one in use.
    @State private var picked: String?
    @State private var pendingLoad: PendingLoad?
    /// Writing the overlay's words from the footage after a load. Shared by
    /// every part of this wizard's shelf: the actions part starts a fill and
    /// the header part shows it, and a load from either cancels the other's.
    private var fill: RecipeOverlayFill { express ? .express : .full }
    private var fillingOverlay: Bool { fill.task != nil }

    /// A load that replaces settings made by hand, waiting for a yes.
    private struct PendingLoad: Identifiable {
        var recipe: VideoRecipe
        var byHand: [RecipeDiff.Row]
        var preview: Bool
        /// False when hand changes cannot be told apart (an outdated recipe):
        /// the alert then lists what loading replaces without blaming the hand.
        var known: Bool
        var id: String { recipe.id }
    }

    private var recipes: [VideoRecipe] { store.videoRecipes }

    /// The type of the run's footage, when every run video has the same one.
    private var contextType: VideoType? {
        VideoRecipes.contextType(runVideos)
    }

    private var runVideos: [VideoRecord] { store.videos.filter { runVideoIDs.contains($0.id) } }

    /// The recipes the Load sheet lists: only those for the run's shared
    /// video type; every recipe when there is none (docs/Recipe-Kinds-Plan.md).
    private var pickable: [VideoRecipe] { VideoRecipes.picking(recipes, type: contextType) }

    /// Adds the Talking Head starter to the profile and loads it.
    private func addTalkingHeadStarter() {
        guard !store.isWizardRunning,
              let recipe = store.addStarterRecipe(named: RecipeStarters.talkingHeadName) else { return }
        requestLoad(recipe)
    }
    private var active: VideoRecipe? {
        _ = store.recipesRevision
        return store.activeRecipe(express: express)
    }

    private var compared: [String: JSONSetting] {
        guard let comparedKeys else { return current }
        return current.filter { comparedKeys.contains($0.key) }
    }

    /// `recipe` as this wizard would hold it, laid over `base` (the live
    /// settings unless said otherwise) for the keys a value pulls in with it.
    private func recipeView(_ recipe: VideoRecipe, over base: [String: JSONSetting]? = nil) -> VideoRecipe {
        guard comparedKeys != nil || projected != nil else { return recipe }
        var shown = recipe
        if let comparedKeys {
            // Express has no Automatic on-screen text: a null there is the Full wizard's.
            shown.settings = recipe.settings.filter {
                comparedKeys.contains($0.key) && !(RecipeDiff.linkedKeys[$0.key] != nil && $0.value == .null)
            }
        }
        if let projected {
            let after = projected(VideoRecipes.applied(shown, over: base ?? current, keepingAsks: false))
            for key in shown.settings.keys { shown.settings[key] = after[key] ?? .null }
        }
        return shown
    }

    /// A teammate updated the recipe in use and this wizard still holds the
    /// version it loaded: what was loaded is not known, so nothing is
    /// counted as a hand change and loading or Reset always asks.
    private var outdated: Bool {
        guard let active, let ref = store.activeRecipeRef(express: express) else { return false }
        return ref.version < active.version
    }

    /// The settings as loaded, before any hand change: the recipe in use
    /// laid over the defaults, or the defaults alone for Custom. Nil when
    /// unknown (no defaults, or an outdated recipe).
    private var baseline: [String: JSONSetting]? {
        guard !outdated, let base = defaults?() else { return nil }
        // Asked keys keep the default, as loading leaves an unanswered ask alone.
        var laid = active.map { VideoRecipes.applied(recipeView($0, over: base), over: base) } ?? base
        if let comparedKeys { laid = laid.filter { comparedKeys.contains($0.key) } }
        return laid
    }

    /// The baseline as a recipe that sets every key (the asked ones are
    /// expected to vary), for listing and reverting hand changes.
    private var reference: VideoRecipe? {
        guard var settings = baseline else { return nil }
        // A key the defaults leave out (an empty brief) is unset there, so
        // typing into it is a hand change too.
        for key in compared.keys where settings[key] == nil { settings[key] = .null }
        var recipe = VideoRecipe(id: "baseline", name: active?.name ?? "Defaults", settings: settings)
        recipe.asks = active?.asks
        return recipe
    }

    /// Every hand change, one row per setting.
    private var handChanges: [RecipeDiff.Row] {
        guard let reference else { return [] }
        return RecipeDiff.rows(recipe: reference, current: compared).filter { !Self.perRun($0.key, recipe: active) }
    }

    /// The overlay's words belong to the footage, like an asked setting,
    /// unless the recipe writes its own: not a hand change, and loading
    /// another recipe keeps them.
    static func perRun(_ key: String, recipe: VideoRecipe?) -> Bool {
        guard key == OverlayTextFill.textsKey, let recipe else { return false }
        return (recipe.settings[key]?.string ?? "").isEmpty
    }

    /// Reset asks first when it loses hand changes, or when they cannot be told.
    private var resetNeedsConfirmation: Bool { reference == nil || !handChanges.isEmpty }

    var body: some View {
        switch part {
        case .header: headerPart
        case .footer: footerPart
        case .actions: actionsPart
        }
    }

    /// Load, Save and Reset on their own, for a tabs row: regular size, to
    /// match the buttons beside them.
    private var actionsPart: some View {
        attachLifecycle(HStack(spacing: Theme.spaceS) {
            if fillingOverlay {
                ProgressView().controlSize(.small)
                    .help("Writing the overlay's text from this footage…")
            }
            recipeButtons
            resetButton
        })
    }

    @ViewBuilder
    private var resetButton: some View {
        if reset != nil {
            Button {
                if resetNeedsConfirmation { confirmReset = true } else { runReset() }
            } label: {
                Label("Reset", systemImage: "arrow.counterclockwise").lineLimit(1).fixedSize()
            }
            .controlSize(buttonSize)
            .help("Restore every setting to its default and follow no recipe")
            .disabled(store.isWizardRunning)
        }
    }

    private var buttonSize: ControlSize { part == .actions ? .regular : .small }

    // MARK: - Header

    private var headerPart: some View {
        attachLifecycle(VStack(alignment: .leading, spacing: Theme.spaceS) {
            HStack(spacing: Theme.spaceS) {
                Text("Recipe - \(active?.name ?? "Custom")").font(.headline)
                    .lineLimit(1).truncationMode(.tail)
                if let active {
                    if BuiltInItems.isBuiltIn(active) { BuiltInBadge() }
                    RecipeVersionBadges(recipe: active)
                    if let type = contextType, !VideoRecipes.pickable(active, type: type) {
                        Text("Not for \(type.label) videos").font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize()
                            .help("The recipe in use is made for other video types; Load Recipe lists the ones for \(type.label) videos")
                    }
                }
                Spacer(minLength: Theme.spaceS)
                if buttonsInHeader {
                    recipeButtons
                    resetButton
                }
            }
            // The settings below and the summary column already say what the
            // recipe set; its description and chips belong to the Load sheet.
            if let recipe = active {
                teamUpdate(recipe)
                asks(recipe)
            }
            if fillingOverlay {
                HStack(spacing: Theme.spaceS) {
                    ProgressView().controlSize(.small)
                    Text("Writing the overlay's text from this footage…").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        })
    }

    /// The loading, sheets and alerts behind the buttons, for each part that shows them.
    private func attachLifecycle(_ content: some View) -> some View {
        content
        .task(id: "\(store.activeProfile.profileName)|\(store.teamSync.syncing)") { await store.ensureVideoRecipes() }
        // Words being written for other footage, or a wizard no longer on screen, are dropped.
        .onChange(of: runVideoIDs) { cancelFill() }
        .onChange(of: store.activeProfile.profileName) { cancelFill() }
        .onDisappear { cancelFill() }
        .sheet(item: $saveSheet) { mode in
            RecipeSaveSheet(mode: mode, express: express, current: current, runVideoIDs: runVideoIDs,
                            replaceable: active?.id) { saved in
                store.setActiveRecipe(saved, express: express)
            }
        }
        .sheet(isPresented: $loadSheet) { loadSheetContent }
        .alert("Reset every setting?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { runReset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It puts every setting back to the profile's defaults and follows no recipe. "
                 + (handChanges.isEmpty ? "Settings you changed by hand are lost. This can't be undone."
                    : Self.byHandMessage(handChanges, display: { RecipeFields.display($0.current, key: $0.key, names: RecipeFields.names(profile: store.activeProfile)) })))
        }
    }

    private func runReset() {
        guard !store.isWizardRunning else { return }
        cancelFill()
        reset?()
        store.setActiveRecipe(nil, express: express)
    }

    @ViewBuilder
    private func teamUpdate(_ recipe: VideoRecipe) -> some View {
        if let ref = store.activeRecipeRef(express: express), ref.version < recipe.version {
            HStack(spacing: Theme.spaceS) {
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.blue)
                Text("This recipe was updated to v\(recipe.version).").font(.callout).lineLimit(1)
                Spacer(minLength: Theme.spaceS)
                Button("Apply v\(recipe.version)") { requestLoad(recipe) }.lineLimit(1).fixedSize()
                    .controlSize(.small)
                    .disabled(store.isWizardRunning)
            }
            .alert(pendingLoad.map { "Load “\($0.recipe.name)”?" } ?? "",
                   isPresented: pendingBinding, presenting: pendingLoad, actions: pendingActions, message: pendingMessage)
        }
    }

    @ViewBuilder
    private func asks(_ recipe: VideoRecipe) -> some View {
        // The recipe's own value says what kind of control; the live one may be unset (null).
        let keys = (recipe.asks ?? []).filter {
            (comparedKeys?.contains($0) ?? true) && RecipeFields.askable($0, recipe.settings[$0])
        }
        if !keys.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Label("Asks each run", systemImage: "questionmark.bubble").font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                ForEach(keys, id: \.self) { key in
                    RecipeAskControl(key: key, value: askedValue(key, recipe: recipe), kind: recipe.settings[key]) { value in
                        write(WizardPresetBridge.overlaying([key: value], on: current))
                    }
                }
                Text("Everything else comes from the recipe.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(Theme.spaceS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            .disabled(store.isWizardRunning)
        }
    }

    /// The live answer to an asked field. An empty brief is left out of the
    /// live settings, and reads as empty rather than as the recipe's text.
    private func askedValue(_ key: String, recipe: VideoRecipe) -> JSONSetting? {
        if let value = current[key] { return value }
        return key == "aiInstructions" && !express ? .string("") : recipe.settings[key]
    }

    // MARK: - Footer

    private var footerPart: some View {
        let rows = handChanges
        // The keys the recipe in use sets as this wizard holds them.
        let recipeKeys = Set(active.map { recipeView($0).settings.keys } ?? [:].keys)
        return VStack(alignment: .leading, spacing: Theme.spaceS) {
            if !rows.isEmpty, let reference {
                VStack(alignment: .leading, spacing: Theme.spaceXS) {
                    Text(Self.changesTitle(rows.count, from: active?.name))
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(rows) { row in
                        HStack(spacing: Theme.spaceS) {
                            Text(row.label).font(.callout).lineLimit(1).frame(minWidth: 110, alignment: .leading)
                            Text(RecipeFields.display(row.recipe, key: row.key, names: RecipeFields.names(profile: store.activeProfile))).strikethrough()
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                            Text(RecipeFields.display(row.current, key: row.key, names: RecipeFields.names(profile: store.activeProfile))).bold()
                                .lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: Theme.spaceS)
                            Button {
                                write(RecipeDiff.reverting(row, in: current, recipe: reference))
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                            }
                            .buttonStyle(.borderlessHover)
                            .help(!recipeKeys.contains(RecipeDiff.topKey(row.key)) ? "Put \(row.label) back to the default"
                                  : "Put \(row.label) back to the recipe's value")
                        }
                    }
                }
                .padding(Theme.spaceS)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            }
        }
        .disabled(store.isWizardRunning)
    }

    /// Load Recipe… and, with changes to keep, Save as Recipe… in the header.
    @ViewBuilder
    private var recipeButtons: some View {
        Button {
            picked = nil
            loadSheet = true
        } label: {
            Label("Load Recipe…", systemImage: "square.and.arrow.down").lineLimit(1).fixedSize()
        }
        .controlSize(buttonSize)
        .disabled(recipes.isEmpty || store.isWizardRunning)
        .help(recipes.isEmpty ? "No recipes yet: save these settings as the first one"
              : "Pick a recipe, see what it sets, and load it")
        if VideoRecipes.offersTalkingHeadStarter(type: contextType, recipes: recipes) {
            Button(action: addTalkingHeadStarter) {
                Label("Add Talking Head Recipe", systemImage: "plus.rectangle.on.rectangle").lineLimit(1).fixedSize()
            }
            .controlSize(buttonSize)
            .disabled(!store.videoRecipesReady || store.isWizardRunning)
            .help("Add the Talking Head starter recipe (captions and an AI title) to this profile and load it")
        }
        if !handChanges.isEmpty || reference == nil || recipes.isEmpty {
            Button { saveSheet = .new } label: {
                Label("Save as Recipe…", systemImage: "plus.rectangle.on.rectangle").lineLimit(1).fixedSize()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(buttonSize)
            .disabled(!store.videoRecipesReady || store.isWizardRunning)
            .help(store.videoRecipesReady ? "Save these settings as a new recipe, or into an existing one"
                  : "Wait for the team's recipes to arrive with the next sync")
        }
    }

    static func changesTitle(_ count: Int, from recipe: String?) -> String {
        let changes = count == 1 ? "1 change" : "\(count) changes"
        return recipe.map { "\(changes) from \($0)" } ?? "\(changes) from the profile's defaults"
    }

    // MARK: - Load sheet

    private var shownRecipe: VideoRecipe? {
        let list = pickable
        if let picked, let recipe = list.first(where: { $0.id == picked }) { return recipe }
        // The recipe in use only while it is for this type; else the newest that is.
        if let active, VideoRecipes.pickable(active, type: contextType) { return active }
        return list.first
    }

    /// One poster in the Load sheet: a click picks it, a double-click loads it.
    private func loadTile(_ recipe: VideoRecipe, fitting: CGSize) -> some View {
        RecipeShelfTile(recipe: recipe, selected: recipe.id == shownRecipe?.id,
                        applied: recipe.id == active?.id,
                        source: snapshotSource, runVideoIDs: runVideoIDs,
                        previewHelp: preview == nil ? "Double-click to load it"
                            : previewBlocked.map { "Double-click to load it. \($0)" }
                            ?? "Double-click to load it and preview 10 s",
                        fitting: fitting) {
            picked = recipe.id
        } doubleClick: {
            if !store.isWizardRunning { requestLoad(recipe, preview: true) }
        }
    }

    private var loadSheetContent: some View {
        let width: CGFloat = 1020
        let gridWidth = (width - Theme.spaceL * 2 - Theme.spaceM) * 2 / 3
        let tileWidth = (gridWidth - Theme.spaceS * 2 - 16) / 3
        let rowWidth = tileWidth * 3 + Theme.spaceS * 2
        return VStack(alignment: .leading, spacing: Theme.spaceM) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Load a Recipe").font(.title3.weight(.semibold))
                    Text("Pick a recipe to see what it sets. Nothing changes until you load it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: Theme.spaceS)
                Picker("Snapshots", selection: $snapshotSource) {
                    ForEach(RecipeSnapshotSource.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu).fixedSize()
                .help("Original reel: the frames of the reel a recipe was made from, or the profile's analyzed moments when it has none. This run's footage: every recipe rendered on the clips kept in this run.")
            }
            HStack(alignment: .top, spacing: Theme.spaceM) {
                // One snapshot for the rows and the tiles: a Team Sync pull can
                // drop a recipe while the sheet is open, and a live read could
                // then be shorter than the indices the rows were built from.
                let type = contextType
                let list = VideoRecipes.picking(recipes, type: type)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.spaceM) {
                        // Only recipes for the run's video type; with no shared type, all of them.
                        // Only videos this page knows: the notice needs one to offer the type control.
                        if type == nil, case let videos = runVideos, !videos.isEmpty {
                            RecipeTypeFilterNotice(videos: videos)
                        }
                        if let type {
                            if list.isEmpty {
                                RecipeNoMatchView(type: type, leaving: { loadSheet = false },
                                                  addedStarter: { picked = $0.id })
                            } else {
                                SectionLabel("For \(type.label) videos")
                            }
                        }
                        posterRows(list, tileWidth: tileWidth, rowWidth: rowWidth)
                    }
                    .padding(2)
                }
                .frame(width: gridWidth)
                ScrollView {
                    if let recipe = shownRecipe { review(recipe) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
                .overlay { RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Color.accentColor.opacity(0.35)) }
            }
            HStack(spacing: Theme.spaceS) {
                Spacer()
                Button("Cancel", role: .cancel) { loadSheet = false }.keyboardShortcut(.cancelAction)
                Button("Load Recipe") { if let recipe = shownRecipe { requestLoad(recipe) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(shownRecipe == nil || store.isWizardRunning)
            }
        }
        .padding(Theme.spaceL)
        .frame(width: width, height: 720)
        .environment(store)
        .alert(pendingLoad.map { "Load “\($0.recipe.name)”?" } ?? "",
               isPresented: pendingBinding, presenting: pendingLoad, actions: pendingActions, message: pendingMessage)
    }

    /// Posters in rows: three to a row, a wide one across the row.
    @ViewBuilder
    private func posterRows(_ list: [VideoRecipe], tileWidth: CGFloat, rowWidth: CGFloat) -> some View {
        ForEach(Array(RecipeShelfRows.rows(aspects: list.map(\.aspect)).enumerated()), id: \.offset) { _, row in
            switch row {
            case .wide(let index):
                // Landscape across all three columns.
                loadTile(list[index], fitting: CGSize(width: rowWidth, height: rowWidth / max(list[index].aspect, 0.1)))
            case .tiles(let indices):
                HStack(alignment: .top, spacing: Theme.spaceS) {
                    ForEach(indices, id: \.self) { index in
                        loadTile(list[index], fitting: CGSize(width: tileWidth, height: tileWidth * 16 / 9))
                    }
                }
            }
        }
    }

    /// The right column: what the shown recipe would set, before anything changes.
    private func review(_ recipe: VideoRecipe) -> some View {
        let load = loading(recipe)
        let byHand = baseline == nil ? Set<String>() : Set(load.byHand.map(\.key))
        let asked = (recipe.asks ?? []).filter {
            (comparedKeys?.contains($0) ?? true) && RecipeFields.askable($0, recipe.settings[$0])
        }
        return VStack(alignment: .leading, spacing: Theme.spaceS) {
            // The recipe step by step through the reel, on the sheet's snapshot footage.
            RecipeStepPreview(recipe: recipe, source: snapshotSource, runVideoIDs: runVideoIDs,
                              fitting: CGSize(width: 220, height: 260))
            RecipeCard(recipe: recipe, express: express, comparedKeys: comparedKeys)
            if recipe.id == active?.id {
                Label("In use", systemImage: "checkmark.circle.fill").font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Text(load.replaced.isEmpty ? "Your settings already match this recipe."
                     : load.replaced.count == 1 ? "Loading it changes 1 setting"
                     : "Loading it changes \(load.replaced.count) settings")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(load.replaced) { row in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(row.label).font(.callout).lineLimit(1)
                            if byHand.contains(row.key) {
                                Image(systemName: "hand.raised.fill").font(.caption).foregroundStyle(.orange)
                                    .help("You set this by hand; loading the recipe replaces it")
                                    .accessibilityLabel("Set by hand")
                            }
                        }
                        HStack(spacing: 4) {
                            Text(RecipeFields.display(row.current, key: row.key, names: RecipeFields.names(profile: store.activeProfile)))
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                            Text(RecipeFields.display(row.recipe, key: row.key, names: RecipeFields.names(profile: store.activeProfile))).bold()
                                .lineLimit(1).truncationMode(.tail)
                        }
                        .font(.callout)
                    }
                }
                if !asked.isEmpty {
                    Text("Asks each run: " + asked.map { RecipeFields.field($0).label }.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.orange).lineLimit(3)
                }
            }
        }
        .padding(Theme.spaceS)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Loading

    private var pendingBinding: Binding<Bool> {
        Binding(get: { pendingLoad != nil }, set: { if !$0 { pendingLoad = nil } })
    }

    @ViewBuilder
    private func pendingActions(_ pending: PendingLoad) -> some View {
        Button("Load Recipe", role: .destructive) { load(pending.recipe, preview: pending.preview) }
        Button("Cancel", role: .cancel) {}
    }

    private func pendingMessage(_ pending: PendingLoad) -> some View {
        Text(Self.byHandMessage(pending.byHand, known: pending.known,
                                display: { RecipeFields.display($0.current, key: $0.key, names: RecipeFields.names(profile: store.activeProfile)) }))
    }

    /// What loading `recipe` replaces, and which of that was set by hand:
    /// anything that differs from the recipe in use laid over the defaults,
    /// or from the defaults when no recipe is in use.
    private func loading(_ recipe: VideoRecipe) -> (replaced: [RecipeDiff.Row], byHand: [RecipeDiff.Row]) {
        RecipeDiff.loading(recipeView(recipe), over: compared, baseline: baseline)
    }

    /// Load now, or ask first when it replaces settings made by hand.
    /// Loading the recipe in use again puts its values back.
    private func requestLoad(_ recipe: VideoRecipe, preview: Bool = false) {
        guard !store.isWizardRunning else { return }
        // Overlay words the new recipe keeps are not lost; words it would
        // drop or rewrite are, so they still ask.
        let keepsWords: Bool
        if case .keep = loadingPlan(recipe).plan { keepsWords = true } else { keepsWords = false }
        let byHand = loading(recipe).byHand.filter { !(keepsWords && Self.perRun($0.key, recipe: recipe)) }
        if byHand.isEmpty {
            load(recipe, preview: preview)
        } else {
            pendingLoad = PendingLoad(recipe: recipe, byHand: byHand, preview: preview, known: baseline != nil)
        }
    }

    /// The settings loading `recipe` writes, and what it does to the overlay's words.
    private func loadingPlan(_ recipe: VideoRecipe) -> (next: [String: JSONSetting], plan: OverlayTextFill.Plan) {
        let next = VideoRecipes.applied(recipeView(recipe), over: current)
        guard live != nil else { return (next, .none) }
        return (next, OverlayTextFill.plan(before: current, after: next, recipe: recipe.settings,
                                           templates: OverlayTemplateStore.list()))
    }

    private func cancelFill() {
        fill.task?.cancel()
        fill.task = nil
    }

    private func load(_ recipe: VideoRecipe, preview: Bool) {
        guard !store.isWizardRunning else { return }
        cancelFill()
        // The overlay's words: the user's earlier ones when they fit the
        // design, else the design's own until the footage's arrive.
        let loaded = loadingPlan(recipe)
        var next = loaded.next
        let plan = loaded.plan
        switch plan {
        case .keep(let texts): next[OverlayTextFill.textsKey] = .string(WizardExpressExtras.joinedTexts(texts))
        case .infer(_, let design, _): next[OverlayTextFill.textsKey] = .string(WizardExpressExtras.joinedTexts(design))
        case .none: break
        }
        write(next)
        store.setActiveRecipe(recipe, express: express)
        pendingLoad = nil
        loadSheet = false
        if case let .infer(template, design, hints) = plan {
            fillOverlay(template: template, design: design, hints: hints, preview: preview)
        } else if preview {
            runPreview()
        }
    }

    /// Writes the overlay's words from the run's footage, then previews when
    /// asked. Only while the overlay still shows the design's own words:
    /// anything the user typed or chose in the meantime wins.
    private func fillOverlay(template: String, design: [String], hints: [String], preview: Bool) {
        guard let live else { return }
        let videoIDs = runVideoIDs
        let write = write
        let store = store
        let fill = fill
        // What the design says each slot should hold ("a 3–7 word hook…").
        let slotHints = OverlayTextFill.template(named: template, in: OverlayTemplateStore.list())
            .map { WizardFixedOverlay.dynamicHints(in: $0.composition) }
        fill.task = Task { @MainActor in
            let texts = await store.inferOverlayTexts(template: template, design: design, hints: hints,
                                                      slotHints: slotHints, videoIDs: videoIDs)
            // A later load, a reset, leaving, or other footage cancelled it: these words are stale.
            guard !Task.isCancelled else { return }
            fill.task = nil
            let now = live()
            if let texts, !store.isWizardRunning, now["fixedOverlayEnabled"]?.bool == true,
               OverlayTextFill.template(named: now["fixedOverlayTemplate"]?.string, in: OverlayTemplateStore.list())?.name == template,
               WizardExpressExtras.splitTexts(now[OverlayTextFill.textsKey]?.string) == design {
                // The whole live dictionary: a write treats a missing key as unset.
                var next = now
                next[OverlayTextFill.textsKey] = .string(WizardExpressExtras.joinedTexts(texts))
                write(next)
            }
            if preview { runPreview() }
        }
    }

    /// Preview once the wizard holds the new settings.
    private func runPreview() {
        // `previewBlocked` is this view's copy from when it was drawn, and an
        // overlay fill may have awaited since; `preview` checks the live state.
        guard let preview, !store.isWizardRunning else { return }
        Task { @MainActor in
            await Task.yield()
            guard !store.isWizardRunning else { return }
            preview()
        }
    }

    static func byHandMessage(_ rows: [RecipeDiff.Row], known: Bool = true,
                              display: (RecipeDiff.Row) -> String) -> String {
        let shown = rows.prefix(6).map { "\($0.label) (\(display($0)))" }
        let more = rows.count > shown.count ? ", and \(rows.count - shown.count) more" : ""
        let count = rows.count == 1 ? "1 setting" : "\(rows.count) settings"
        let list = shown.joined(separator: ", ") + more
        return known ? "You lose \(count) you set by hand: \(list). This can't be undone."
            : "It replaces \(count): \(list). This can't be undone."
    }
}

/// One poster on the shelf: the hook snapshot at the recipe's own aspect,
/// the name under it. One click picks the recipe for review; a check marks the one in use.
struct RecipeShelfTile: View {
    @Environment(AppStore.self) private var store
    let recipe: VideoRecipe
    /// Picked on the shelf: the one shown below.
    let selected: Bool
    /// The recipe the wizard's settings come from.
    var applied = false
    let source: RecipeSnapshotSource
    let runVideoIDs: Set<Int64>
    /// The tooltip's second line; nil when the wizard has no preview.
    var previewHelp: String? = nil
    /// The box the poster fits in, at the recipe's own aspect.
    var fitting = CGSize(width: 240, height: 150)
    let action: () -> Void
    var doubleClick: (() -> Void)? = nil

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                RecipePoster(recipe: recipe, role: "hook", source: source, runVideoIDs: runVideoIDs)
                    .frame(width: posterSize.width, height: posterSize.height)
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.mediaRadius)
                            .strokeBorder(selected ? Color.accentColor : Color.white.opacity(0.08), lineWidth: selected ? 2 : 1)
                    }
                    .overlay(alignment: .topTrailing) {
                        if applied {
                            Image(systemName: "checkmark.circle.fill").font(.callout)
                                .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                                .padding(5).help("In use")
                        }
                    }
                    .frame(height: fitting.height, alignment: .bottom)
                HStack(spacing: 4) {
                    Text(recipe.name).font(.caption.weight(selected ? .semibold : .regular))
                        .lineLimit(1).truncationMode(.tail)
                    if BuiltInItems.isBuiltIn(recipe) { BuiltInBadge() }
                }.frame(width: posterSize.width, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderlessHover)
        .simultaneousGesture(TapGesture(count: 2).onEnded { doubleClick?() })
        .help(previewHelp.map { recipe.shownDescription + "\n\n" + $0 } ?? recipe.shownDescription)
        .accessibilityAction(named: "Preview 10 seconds") { doubleClick?() }
        .accessibilityLabel("Recipe \(recipe.name)\(BuiltInItems.isBuiltIn(recipe) ? ", \(BuiltInItems.help)" : "")\(applied ? ", in use" : selected ? ", picked" : "")")
    }

    /// The recipe's own shape inside one row height; landscape is not cropped square.
    private var posterSize: CGSize { RecipePoster.size(aspect: recipe.aspect, fitting: fitting) }
}

/// A recipe's version, team badge and kind, beside its name.
struct RecipeVersionBadges: View {
    @Environment(AppStore.self) private var store
    let recipe: VideoRecipe

    var body: some View {
        HStack(spacing: Theme.spaceS) {
            Text("v\(recipe.version)").font(.badge).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            if store.activeProfile.teamID != nil {
                Text("Team").font(.badge).lineLimit(1).fixedSize().padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.blue.opacity(0.2), in: RoundedRectangle(cornerRadius: Theme.chipRadius))
            }
            if let kinds = recipe.kindsLabel {
                Text(kinds).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// The chosen recipe: name, version, team badge, description and chips.
struct RecipeCard: View {
    @Environment(AppStore.self) private var store
    let recipe: VideoRecipe
    var express = false
    var comparedKeys: Set<String>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceS) {
                Text(recipe.name).font(.callout.weight(.semibold)).lineLimit(1)
                if BuiltInItems.isBuiltIn(recipe) { BuiltInBadge() }
                RecipeVersionBadges(recipe: recipe)
            }
            Text(recipe.shownDescription).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            RecipeChipsRow(chips: RecipeDescription.chips(recipe.settings))
            if let comparedKeys {
                let fullOnly = Set(recipe.settings.keys).subtracting(comparedKeys)
                    .map { RecipeFields.field($0).label }
                if !fullOnly.isEmpty {
                    Text("Full wizard only: " + Array(Set(fullOnly)).sorted().joined(separator: ", "))
                        .font(.caption).foregroundStyle(.tertiary).lineLimit(2)
                }
            }
        }
    }
}

struct RecipeChipsRow: View {
    let chips: [String]
    var limit = 8

    var body: some View {
        // Scrolls sideways in a narrow pane instead of pushing it wider.
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(Array(chips.prefix(limit).enumerated()), id: \.offset) { _, chip in
                    Text(chip).font(.caption2.weight(.bold)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.chipRadius))
                }
            }
        }
        .scrollIndicators(.never)
    }
}

/// An "asks each run" control: a switch, a length menu, or a text field.
struct RecipeAskControl: View {
    let key: String
    let value: JSONSetting?
    /// The recipe's value: its type picks the control when the live one is unset.
    var kind: JSONSetting? = nil
    let set: (JSONSetting) -> Void

    static let lengths: [Int] = [0, 15, 20, 30, 45, 60, 90]

    var body: some View {
        let label = RecipeFields.field(key).label
        HStack(spacing: Theme.spaceS) {
            Text(label).font(.callout).lineLimit(1).frame(minWidth: 110, alignment: .leading)
            switch key {
            case "targetDurationSeconds":
                Picker(label, selection: Binding(get: { Int(value?.number ?? 0) },
                                                 set: { set($0 == 0 ? .null : .number(Double($0))) })) {
                    ForEach(Self.lengths, id: \.self) { Text($0 == 0 ? "Automatic" : "\($0) s").tag($0) }
                    if let seconds = value?.number, !Self.lengths.contains(Int(seconds)) {
                        Text("\(Int(seconds)) s").tag(Int(seconds))
                    }
                }
                .labelsHidden().fixedSize()
            default:
                if case .bool? = kind ?? value {
                    Toggle(label, isOn: Binding(get: { value?.bool ?? false }, set: { set(.bool($0)) })).labelsHidden()
                } else if case .number? = kind ?? value {
                    TextField(label, value: Binding(get: { value?.number ?? 0 }, set: { set(.number($0)) }), format: .number)
                        .frame(maxWidth: 90)
                } else {
                    TextField(label, text: Binding(get: { value?.string ?? "" }, set: { set(.string($0)) }),
                              axis: key == "aiInstructions" ? .vertical : .horizontal)
                        .lineLimit(key == "aiInstructions" ? 3 : 1)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The overlay words being written from the footage after a recipe load,
/// one per wizard; a later load, a reset or leaving cancels it.
@Observable
final class RecipeOverlayFill {
    static let express = RecipeOverlayFill()
    static let full = RecipeOverlayFill()
    var task: Task<Void, Never>?
}
