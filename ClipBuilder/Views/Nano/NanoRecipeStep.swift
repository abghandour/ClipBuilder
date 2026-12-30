import SwiftUI

/// Step 2 (mockup 02-recipe): the recipes for the video's type only, each
/// drawn on a frame of this video. A click picks one; the inspector lists what it sets. Looks are
/// changed in the recipe (Edit Recipe in Recipes…), never here.
struct NanoRecipeStep: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    /// The recipe column's width, for three posters to a row.
    @State private var gridWidth: CGFloat = 0

    var body: some View {
        let sections = NanoRecipeFilter.sections(store.videoRecipes, type: video.type)
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spaceL) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pick a recipe").font(.title3.weight(.semibold))
                        Text("Each one is shown with a frame from \(video.filename).")
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    if !store.videoRecipesReady {
                        TeamRecipesPending()
                    } else if sections.isEmpty {
                        // Only recipes for the video's type are listed (docs/Recipe-Kinds-Plan.md).
                        if let type = video.type {
                            RecipeNoMatchView(type: type, addedStarter: { store.nanoApply($0) })
                        } else {
                            RecipeTypeFilterNotice(videos: [video])
                        }
                    } else if video.type == nil {
                        RecipeTypeFilterNotice(videos: [video])
                    }
                    ForEach(sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: Theme.spaceS) {
                            SectionLabel(section.title)
                            posterRows(section.recipes)
                        }
                    }
                    if store.videoRecipesReady { hiddenLine }
                    TeamRecipesHint()
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(Theme.spaceL)
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            // Measured on the column, not its content, so the posters follow
            // the window both ways.
            // The width leaves room for a vertical scroller and moves in whole
            // steps, so a scroller that comes and goes with the posters' height
            // cannot resize them back and forth (a layout loop froze step 2).
            // The raw width is compared before snapping: it shrinks the grid
            // as soon as the grid no longer fits, and grows it only once a
            // whole 16 pt more is free, so a width wavering across a step
            // edge changes nothing.
            .onGeometryChange(for: CGFloat.self) {
                max(0, $0.size.width - Theme.spaceL * 2 - 16)
            } action: { width in
                if width < gridWidth || width >= gridWidth + 16 { gridWidth = (width / 8).rounded(.down) * 8 }
            }
            Divider()
            ScrollView {
                NanoLanguageList(video: video).padding([.horizontal, .top], Theme.spaceL)
                // Only a recipe offered for this video's type: one picked for
                // another type is not in use here (Continue is off for it too).
                if let recipe = store.nanoRecipe,
                   NanoRecipeFilter.offered(store.videoRecipes, type: video.type).contains(where: { $0.id == recipe.id }) {
                    NanoRecipeInspector(recipe: recipe, video: video)
                } else {
                    Text("Pick a recipe to see what it sets.")
                        .foregroundStyle(.secondary).padding(Theme.spaceL)
                }
            }
            .frame(width: 340)
        }
    }

    /// Recipes made for other video types are not offered here; say so,
    /// with a way to open one in Recipes (to add this video's type to it).
    @ViewBuilder
    private var hiddenLine: some View {
        let hidden = NanoRecipeFilter.hidden(store.videoRecipes, type: video.type)
        if let line = NanoRecipeFilter.hiddenLine(hidden) {
            VStack(alignment: .leading, spacing: 4) {
                Text(line).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Menu {
                    ForEach(hidden) { recipe in
                        Button(recipe.name) { store.nanoEditRecipe(recipe) }
                    }
                } label: {
                    Label("Open in Recipes", systemImage: "pencil").lineLimit(1)
                }
                .menuStyle(.button).fixedSize()
                .help("Open a recipe in Resources › Recipes and add \(video.type?.label ?? "this video's type") to its kinds to use it here")
            }
            .font(.callout)
        }
    }

    /// Three posters to a row; a landscape recipe takes a row of its own
    /// (the Load Recipe sheet's layout, `RecipeShelfRows`).
    @ViewBuilder
    private func posterRows(_ recipes: [VideoRecipe]) -> some View {
        let spacing = Theme.spaceM
        // Three columns that fit the measured width; a floor keeps them
        // legible before the first measurement lands.
        let tileWidth = max(80, ((gridWidth > 0 ? gridWidth : 480) - spacing * 2) / 3).rounded(.down)
        let rowWidth = tileWidth * 3 + spacing * 2
        VStack(alignment: .leading, spacing: spacing) {
            // Keyed by the recipes in the row, so a changed list never reuses
            // another recipe's poster state.
            let aspects = recipes.map(\.aspect)
            let rows = RecipeShelfRows.rows(aspects: aspects).map { row in
                switch row {
                case .wide(let index): (key: recipes[index].id, row: row)
                case .tiles(let indices): (key: indices.map { recipes[$0].id }.joined(separator: "|"), row: row)
                }
            }
            ForEach(rows, id: \.key) { entry in
                switch entry.row {
                case .wide(let index):
                    tile(recipes[index], fitting: CGSize(width: rowWidth, height: rowWidth / max(aspects[index], 0.1)))
                case .tiles(let indices):
                    HStack(alignment: .top, spacing: spacing) {
                        ForEach(indices.map { recipes[$0] }) { recipe in
                            tile(recipe, fitting: CGSize(width: tileWidth, height: tileWidth * 16 / 9))
                        }
                    }
                }
            }
        }
    }

    private func tile(_ recipe: VideoRecipe, fitting: CGSize) -> some View {
        let applied = recipe.id == store.nano.settings.recipeID
        return VStack(alignment: .leading, spacing: 2) {
            RecipeShelfTile(recipe: recipe, selected: applied, applied: applied, source: .run, runVideoIDs: [video.id],
                            previewHelp: "Double-click to use it and go on", fitting: fitting) {
                pick(recipe)
            } doubleClick: {
                pick(recipe)
                store.nanoContinue()
            }
            Text(NanoRecipeSummary.tileLine(recipe.settings))
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .frame(width: fitting.width, alignment: .leading)
        }
    }

    /// A click on the recipe in use applies it again only when it was
    /// saved since (a new version from Edit Recipe in Recipes…).
    private func pick(_ recipe: VideoRecipe) {
        let settings = store.nano.settings
        guard recipe.id != settings.recipeID || recipe.version != settings.recipeVersion else { return }
        if recipe.id == settings.recipeID { store.nanoSyncRecipe() } else { store.nanoApply(recipe) }
    }
}

/// What the picked recipe sets, and where to change it.
struct NanoRecipeInspector: View {
    @Environment(AppStore.self) private var store
    let recipe: VideoRecipe
    let video: VideoRecord

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Text(recipe.name).font(.headline).lineLimit(2)
                Text(recipe.shownDescription).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The recipe step by step through the reel, on this video.
            // Nano attaches no cutaways (`NanoSettings` sets manual B-roll), as step 4 shows.
            RecipeStepPreview(recipe: recipe, source: .run, runVideoIDs: [video.id],
                              fitting: CGSize(width: 240, height: 300), manualBRoll: true)
            SectionLabel("What it sets")
            NanoRecipeRows(rows: rows)
            SectionLabel("Want a different look?")
            Text("Change it in the recipe, so every reel made with it matches.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button { store.openRecipeEditor(recipe, videoID: video.id, source: .nano) } label: {
                Label("Edit Recipe…", systemImage: "pencil").lineLimit(1).fixedSize()
            }
            .disabled(!store.videoRecipesReady)
            .help("Change \(recipe.name)'s settings and move its captions, name tags and overlays, shown on this video")
        }
        .padding(Theme.spaceL)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rows: [NanoRecipeSummary.Row] {
        store.nanoRecipeRows(recipe.settings, video: video)
    }
}

/// Label and value rows, as the inspector and step 4 show them.
struct NanoRecipeRows: View {
    let rows: [NanoRecipeSummary.Row]
    var trailingValues = false

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Theme.spaceM, verticalSpacing: Theme.spaceS) {
            ForEach(rows) { row in
                GridRow {
                    Text(row.label).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    Text(row.value).lineLimit(2).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: trailingValues ? .trailing : .leading)
                }
            }
        }
        .font(.callout)
    }
}

extension AppStore {
    /// The rows of what a recipe sets, with this profile's caption style
    /// names and the people heard in the open video.
    func nanoRecipeRows(_ settings: [String: JSONSetting], video: VideoRecord) -> [NanoRecipeSummary.Row] {
        let styles = Dictionary((activeProfile.captionStyles ?? []).map { ($0.id.uuidString, $0.name) },
                                uniquingKeysWith: { first, _ in first })
        let speakers = nano.contentVideoID == video.id
            ? nano.content.roster.map { $0.name.split(separator: " ").first.map(String.init) ?? $0.name } : []
        let languages = projectLanguages
        // The spoken language as the run resolves it (the user's choice,
        // the active transcript, detection, the project's one language), so
        // step 2 says what step 4 and the render make.
        let spoken = runSpokenLanguages(videos: [video], languages: languages)
        let projectDubs = LanguageTarget.runDubLanguages(from: LanguageTarget.fromProject, fixed: [], project: languages,
                                                         spoken: spoken)
        return NanoRecipeSummary.rows(settings, captionStyles: styles, speakers: speakers,
                                      spokenLanguage: spoken.first, projectDubs: projectDubs,
                                      lipSyncModel: LipSync.model(self.settings.ai.lipSync?.model))
    }
}
