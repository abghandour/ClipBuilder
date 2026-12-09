import SwiftUI

/// Resources › Recipes: every recipe as a card of three moments of the reel
/// it makes, with an inspector for the selected one (one large snapshot,
/// the moments it renders on, every ingredient marked Set or Ask, Use in
/// Express / Use in AI Wizard, Compare, Duplicate, Edit, Delete).
struct RecipesView: View {
    @Environment(AppStore.self) private var store
    @State private var selectedID: String?
    @State private var kindFilter = ""
    @State private var useCounts: [String: Int] = [:]
    @State private var editing: RecipeSaveSheet.Mode?
    @State private var confirmDelete: VideoRecipe?
    @State private var compareID: String?
    @State private var seed = 0
    /// The pick both compared posters draw on, planned in a task, not per redraw.
    /// Keyed by what it was picked for, so a stale pick never draws for a moment.
    @State private var sharedMoments: (key: String, moments: [RecipeMoment])?

    private var compareTaskID: String {
        "\(selected?.id ?? "")|\(selected?.version ?? 0)|\(compareID ?? "")|\(store.activeProjectID ?? 0)|\(store.scenesVersion)|\(store.videosVersion)"
    }

    private var recipes: [VideoRecipe] {
        store.videoRecipes.filter { kindFilter.isEmpty || ($0.kind ?? "") == kindFilter }
    }

    private var kinds: [String] {
        Array(Set(store.videoRecipes.compactMap(\.kind).filter { !$0.isEmpty })).sorted()
    }

    private var selected: VideoRecipe? { store.videoRecipe(id: selectedID) ?? recipes.first }

    var body: some View {
        HSplitView {
            gallery.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            Group {
                if let recipe = selected {
                    inspector(recipe)
                } else {
                    ContentUnavailableView("No recipe selected", systemImage: SidebarSection.recipes.systemImage,
                                           description: Text("Save a recipe from the Settings step of either wizard."))
                }
            }
            .frame(minWidth: 300, idealWidth: 340, maxWidth: 420, maxHeight: .infinity)
        }
        .task(id: "\(store.activeProfile.profileName)|\(store.teamSync.syncing)") { await store.ensureVideoRecipes() }
        // The page stays mounted while hidden: count again each time it shows.
        .task(id: "\(store.activeProfile.profileName)|\(store.selectedSection == .recipes)|\(store.libraryRefreshes)") {
            useCounts = await store.recipeUseCounts()
        }
        .onChange(of: selectedID) { _, _ in seed = 0; compareID = nil }
        .onChange(of: store.activeProfile.profileName) { _, _ in
            selectedID = nil; compareID = nil; seed = 0; kindFilter = ""
        }
        .onChange(of: kinds) { _, kinds in if !kindFilter.isEmpty, !kinds.contains(kindFilter) { kindFilter = "" } }
        .task(id: compareTaskID) {
            guard let recipe = selected, compareID != nil else { sharedMoments = nil; return }
            let key = compareTaskID
            let moments = recipe.moments ?? RecipeSnapshotPlanner.moments(
                for: recipe, scenes: RecipeSnapshotPlanner.scenes(source: .profile, runVideoIDs: [], store: store), store: store).map(\.0)
            sharedMoments = (key, moments)
        }
        .sheet(item: $editing) { mode in RecipeSaveSheet(mode: mode) }
        .confirmationDialog("Delete “\(confirmDelete?.name ?? "")”?", isPresented: Binding(
            get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete Recipe", role: .destructive) {
                if let recipe = confirmDelete, store.deleteVideoRecipe(id: recipe.id) { selectedID = nil }
                confirmDelete = nil
            }
            Button("Cancel", role: .cancel) { confirmDelete = nil }
        } message: {
            Text(store.activeProfile.teamID == nil ? "Reels already made from it are kept."
                 : "It is removed for the whole team. Reels already made from it are kept.")
        }
    }

    // MARK: - Gallery

    private var kindPicker: some View {
        Picker("Kind", selection: $kindFilter) {
            Text("All").tag("")
            ForEach(kinds, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.spaceS) {
                Text("Recipes").font(.title3.weight(.semibold)).lineLimit(1).fixedSize()
                Text("\(store.videoRecipes.count)").font(.badge).foregroundStyle(.secondary)
                Spacer(minLength: Theme.spaceS)
                if !kinds.isEmpty {
                    // Segments while they fit; a menu once kinds pile up or the pane narrows.
                    ViewThatFits(in: .horizontal) {
                        kindPicker.pickerStyle(.segmented).fixedSize()
                        kindPicker.pickerStyle(.menu).fixedSize()
                    }
                }
                Menu {
                    let have = Set(store.videoRecipes.map(\.id))
                    ForEach(RecipeStarters.menuSections, id: \.kind) { section in
                        Section(section.kind) {
                            ForEach(section.names, id: \.self) { name in
                                Button(name) { if let added = store.addStarterRecipe(named: name) { selectedID = added.id } }
                                    .disabled(have.contains(RecipeStarters.id(name)))
                            }
                        }
                    }
                } label: {
                    Label("Add Starter", systemImage: "plus").lineLimit(1).fixedSize()
                }
                .menuStyle(.button).fixedSize()
                .disabled(!store.videoRecipesReady)
                .help("Add a ready-made recipe: fight highlights, fight analysis, podcast layouts and more")
            }
            .padding(Theme.spaceM)
            Divider()
            if store.videoRecipes.isEmpty {
                ContentUnavailableView("No recipes yet", systemImage: SidebarSection.recipes.systemImage,
                                       description: Text("Add a ready-made one with Add Starter, or open the AI Wizard's Settings step and choose Save as Recipe."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: Theme.spaceM, alignment: .top)], spacing: Theme.spaceM) {
                        ForEach(recipes) { recipe in
                            card(recipe)
                        }
                    }
                    .padding(Theme.spaceM)
                }
            }
        }
    }

    private func card(_ recipe: VideoRecipe) -> some View {
        let isSelected = recipe.id == selected?.id
        // Three posters side by side inside the narrowest card.
        let poster = RecipePoster.size(aspect: recipe.aspect, fitting: CGSize(width: 76, height: 118))
        return Button { selectedID = recipe.id } label: {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                HStack(spacing: 4) {
                    ForEach(RecipeMoments.roles, id: \.self) { role in
                        RecipePoster(recipe: recipe, role: role).frame(width: poster.width, height: poster.height)
                    }
                }
                HStack(spacing: Theme.spaceXS) {
                    Text(recipe.name).font(.callout.weight(.semibold)).lineLimit(1)
                    if BuiltInItems.isBuiltIn(recipe) { BuiltInBadge() }
                    Text("v\(recipe.version)").font(.badge).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    Spacer(minLength: 0)
                }
                Text(recipe.shownDescription).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                RecipeChipsRow(chips: RecipeDescription.chips(recipe.settings), limit: 4)
                HStack(spacing: Theme.spaceXS) {
                    if let asks = recipe.asks, !asks.isEmpty {
                        Text("Asks: " + asks.map { RecipeFields.field($0).label }.joined(separator: ", "))
                            .font(.caption2).foregroundStyle(.orange).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(usedLabel(recipe)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.cardPadding)
            .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(0.4)),
                        in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.cardRadius)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderlessHover)
    }

    private func usedLabel(_ recipe: VideoRecipe) -> String {
        switch useCounts[recipe.id] ?? 0 {
        case 0: "Not used yet"
        case 1: "Used for 1 reel"
        case let count: "Used for \(count) reels"
        }
    }

    // MARK: - Inspector

    private func inspector(_ recipe: VideoRecipe) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceM) {
                HStack(spacing: Theme.spaceS) {
                    Text(recipe.name).font(.title3.weight(.semibold)).lineLimit(1)
                    if BuiltInItems.isBuiltIn(recipe) { BuiltInBadge() }
                    Text("v\(recipe.version)").font(.badge).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    Spacer(minLength: 0)
                    Text(usedLabel(recipe)).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                snapshotArea(recipe)
                HStack(spacing: Theme.spaceS) {
                    Button { use(recipe, express: true) } label: {
                        Label("Use in Express", systemImage: WizardMode.express.systemImage).lineLimit(1).fixedSize()
                    }
                    Button { use(recipe, express: false) } label: {
                        Label("Use in AI Wizard", systemImage: WizardMode.full.systemImage).lineLimit(1).fixedSize()
                    }
                }
                .controlSize(.small)
                .disabled(store.isWizardRunning)
                Text(recipe.shownDescription).font(.callout).fixedSize(horizontal: false, vertical: true)
                RecipeChipsRow(chips: RecipeDescription.chips(recipe.settings))
                if let compare = store.videoRecipe(id: compareID), compare.id != recipe.id {
                    comparison(recipe, compare)
                }
                ingredients(recipe)
                HStack(spacing: Theme.spaceS) {
                    Button("Edit…") { editing = .edit(recipe.id) }.lineLimit(1).fixedSize()
                        .disabled(!store.videoRecipesReady)
                    Menu("Compare") {
                        ForEach(store.videoRecipes.filter { $0.id != recipe.id }) { other in
                            Button(other.name) { compareID = other.id }
                        }
                        if compareID != nil {
                            Divider()
                            Button("Stop Comparing") { compareID = nil }
                        }
                    }
                    .fixedSize()
                    .disabled(store.videoRecipes.count < 2)
                    Button("Duplicate") {
                        let copy = VideoRecipes.duplicate(recipe, in: store.videoRecipes)
                        if store.saveVideoRecipe(copy) { selectedID = copy.id }
                    }
                    .lineLimit(1).fixedSize()
                    .disabled(!store.videoRecipesReady)
                    Spacer(minLength: 0)
                    Button("Delete…", role: .destructive) { confirmDelete = recipe }.lineLimit(1).fixedSize()
                        .disabled(!store.videoRecipesReady)
                }
                .controlSize(.small)
            }
            .padding(Theme.spaceM)
        }
    }

    private func snapshotArea(_ recipe: VideoRecipe) -> some View {
        // Inside the inspector's narrowest inner width.
        let height: CGFloat = 300
        let width = min(256, height * recipe.aspect)
        return VStack(alignment: .leading, spacing: Theme.spaceXS) {
            let large = RecipePoster.size(aspect: recipe.aspect, fitting: CGSize(width: width, height: height))
            RecipePoster(recipe: recipe, role: "words", seed: seed, showsTime: true)
                .frame(width: large.width, height: large.height)
                .frame(maxWidth: .infinity)
            HStack(spacing: 4) {
                ForEach(RecipeMoments.roles, id: \.self) { role in
                    RecipePoster(recipe: recipe, role: role, seed: seed, showsTime: true)
                        .frame(width: RecipePoster.size(aspect: recipe.aspect, fitting: CGSize(width: 82, height: 140)).width,
                               height: RecipePoster.size(aspect: recipe.aspect, fitting: CGSize(width: 82, height: 140)).height)
                }
            }
            HStack(spacing: Theme.spaceS) {
                Button("Another Moment") { seed += 1 }.lineLimit(1).fixedSize()
                    .help("Render the recipe on other moments of the footage")
                if seed > 0 {
                    Button("Keep These Moments") { keepMoments(recipe) }.lineLimit(1).fixedSize()
                        .disabled(!store.videoRecipesReady)
                        .help("Show this recipe on these moments everywhere, for the whole team")
                }
                Spacer(minLength: 0)
            }
            .controlSize(.small)
            if let saved = recipe.moments, !saved.isEmpty, seed == 0,
               saved.contains(where: { RecipeSnapshotPlanner.localVideoID(for: $0, videos: store.videos) == nil }) {
                FormCaption("Some of this recipe's moments are in footage that is not on this Mac; its snapshots use local scenes instead.")
            }
        }
    }

    private func comparison(_ recipe: VideoRecipe, _ other: VideoRecipe) -> some View {
        let rows = RecipeDiff.comparing(other, recipe)
        // One pick for both (the selected recipe's), so only the recipe differs.
        let shared = recipe.moments ?? (sharedMoments?.key == compareTaskID ? sharedMoments?.moments : nil)
        return VStack(alignment: .leading, spacing: Theme.spaceXS) {
            Text("Compared with \(other.name)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: Theme.spaceS) {
                ForEach([recipe, other], id: \.id) { item in
                    VStack(spacing: 2) {
                        // The same moment for both, so only the recipe differs;
                        // a swatch until it is picked, so neither renders its own.
                        Group {
                            if let shared {
                                RecipePoster(recipe: item.withMoments(shared), role: "words")
                            } else {
                                RoundedRectangle(cornerRadius: Theme.mediaRadius).fill(Color(white: 0.11))
                            }
                        }
                            .frame(width: RecipePoster.size(aspect: item.aspect, fitting: CGSize(width: 120, height: 180)).width,
                                   height: RecipePoster.size(aspect: item.aspect, fitting: CGSize(width: 120, height: 180)).height)
                        Text(item.name).font(.caption2).lineLimit(1)
                    }
                }
            }
            ForEach(rows.prefix(12)) { row in
                HStack(spacing: Theme.spaceXS) {
                    Text(row.label).font(.caption).lineLimit(1).frame(minWidth: 100, alignment: .leading)
                    Text(RecipeFields.display(row.current, key: row.key, names: RecipeFields.names(profile: store.activeProfile))).font(.caption).lineLimit(1)
                    Text("vs").font(.caption2).foregroundStyle(.tertiary)
                    Text(RecipeFields.display(row.recipe, key: row.key, names: RecipeFields.names(profile: store.activeProfile))).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if rows.count > 12 { Text("and \(rows.count - 12) more").font(.caption2).foregroundStyle(.secondary) }
        }
        .padding(Theme.spaceS)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
    }

    private func ingredients(_ recipe: VideoRecipe) -> some View {
        let flat = RecipeFields.flattened(recipe.settings)
        return VStack(alignment: .leading, spacing: Theme.spaceS) {
            ForEach(WizardSettingsTab.allCases, id: \.self) { tab in
                let keys = RecipeFields.shownKeys(flat.keys.filter { RecipeFields.field($0).tab == tab })
                    .sorted { RecipeFields.field($0).label.localizedCaseInsensitiveCompare(RecipeFields.field($1).label) == .orderedAscending }
                if !keys.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tab.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(keys, id: \.self) { key in
                            let asked = recipe.askedKeys.contains(key) || recipe.askedKeys.contains(RecipeDiff.topKey(key))
                            HStack(spacing: Theme.spaceXS) {
                                Text(RecipeFields.field(key).label).font(.caption).lineLimit(1)
                                Spacer(minLength: Theme.spaceXS)
                                Text(RecipeFields.display(flat[key], key: key, names: RecipeFields.names(profile: store.activeProfile))).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.tail)
                                Text(asked ? "Ask" : "Set").font(.badge)
                                    .foregroundStyle(asked ? Color.orange : Color.secondary)
                                    .frame(width: 28)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func use(_ recipe: VideoRecipe, express: Bool) {
        store.pendingRecipe = AppStore.PendingRecipe(id: recipe.id, express: express)
        store.wizardMode = express ? .express : .full
        store.selectSection(express ? .wizardMini : .wizard)
    }

    private func keepMoments(_ recipe: VideoRecipe) {
        let scenes = RecipeSnapshotPlanner.scenes(source: .profile, runVideoIDs: [], store: store)
        let picked = RecipeSnapshotPlanner.moments(for: recipe, scenes: scenes, store: store, seed: seed, preferSaved: false)
        guard !picked.isEmpty else { return }
        var updated = recipe
        updated.moments = picked.map(\.0)
        updated.updatedAt = Date()
        guard store.saveVideoRecipe(updated) else { return }
        seed = 0
    }
}

private extension VideoRecipe {
    func withMoments(_ moments: [RecipeMoment]?) -> VideoRecipe {
        var copy = self
        copy.moments = moments
        return copy
    }
}
