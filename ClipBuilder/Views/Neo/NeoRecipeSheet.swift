import SwiftUI

/// Neo's Load a Recipe sheet: the same posters and review column as the one
/// Express and Full open (`RecipeShelf`), which also sets their recipe in
/// use; this one only touches Neo's look.
struct NeoRecipeSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let video: VideoRecord
    @AppStorage("recipes.snapshotSource") private var snapshotSource: RecipeSnapshotSource = .profile
    /// The recipe picked here; nil shows the one in use.
    @State private var picked: String?

    private var shown: VideoRecipe? {
        store.videoRecipes.first { $0.id == picked } ?? store.neoRecipe ?? store.videoRecipes.first
    }

    var body: some View {
        let width: CGFloat = 1020
        let gridWidth = (width - Theme.spaceL * 2 - Theme.spaceM) * 2 / 3
        VStack(alignment: .leading, spacing: Theme.spaceM) {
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
                .help("Original reel: the frames of the reel a recipe was made from, or the profile's analyzed moments when it has none. This run's footage: every recipe rendered on this video.")
            }
            if store.videoRecipes.isEmpty {
                ContentUnavailableView("No recipes yet", systemImage: "wand.and.stars",
                                       description: Text("Set a look, then save it as a recipe."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: Theme.spaceM) {
                    posters(width: gridWidth).frame(width: gridWidth)
                    ScrollView {
                        if let shown { review(shown) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
                    .overlay { RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Color.accentColor.opacity(0.35)) }
                }
            }
            HStack(spacing: Theme.spaceS) {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Load Recipe") { if let shown { load(shown) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(shown == nil)
            }
        }
        .padding(Theme.spaceL)
        .frame(width: width, height: 720)
        .task { await store.ensureVideoRecipes() }
    }

    private func load(_ recipe: VideoRecipe) {
        store.neoApply(recipe)
        dismiss()
    }

    private func posters(width: CGFloat) -> some View {
        let tileWidth = (width - Theme.spaceS * 2 - 16) / 3
        let rowWidth = tileWidth * 3 + Theme.spaceS * 2
        // One snapshot for the rows and the tiles: Team Sync can drop a recipe meanwhile.
        let list = store.videoRecipes
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spaceM) {
                ForEach(Array(RecipeShelfRows.rows(aspects: list.map(\.aspect)).enumerated()), id: \.offset) { _, row in
                    switch row {
                    case .wide(let index):
                        tile(list[index], fitting: CGSize(width: rowWidth, height: rowWidth / max(list[index].aspect, 0.1)))
                    case .tiles(let indices):
                        HStack(alignment: .top, spacing: Theme.spaceS) {
                            ForEach(indices, id: \.self) { index in
                                tile(list[index], fitting: CGSize(width: tileWidth, height: tileWidth * 16 / 9))
                            }
                        }
                    }
                }
            }
            .padding(2)
        }
    }

    private func tile(_ recipe: VideoRecipe, fitting: CGSize) -> some View {
        RecipeShelfTile(recipe: recipe, selected: recipe.id == shown?.id, applied: recipe.id == store.neo.settings.recipeID,
                        source: snapshotSource, runVideoIDs: [video.id], previewHelp: "Double-click to load it",
                        fitting: fitting) {
            picked = recipe.id
        } doubleClick: {
            load(recipe)
        }
    }

    /// What loading the recipe would change. Loading starts from the
    /// profile's plain look, so that counts as well.
    private func review(_ recipe: VideoRecipe) -> some View {
        let settings = store.neo.settings
        let next = VideoRecipe(id: recipe.id, name: recipe.name,
                               settings: settings.applying(recipe, profile: store.activeProfile).fields)
        let rows = settings.changes(from: next)
        let names = RecipeFields.names(profile: store.activeProfile)
        return VStack(alignment: .leading, spacing: Theme.spaceS) {
            RecipeCard(recipe: recipe)
            if recipe.id == settings.recipeID {
                Label("In use", systemImage: "checkmark.circle.fill").font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Text(rows.isEmpty ? "Your settings already match this recipe."
                     : rows.count == 1 ? "Loading it changes 1 setting" : "Loading it changes \(rows.count) settings")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.label).lineLimit(1)
                        HStack(spacing: 4) {
                            Text(RecipeFields.display(row.current, key: row.key, names: names))
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                            Text(RecipeFields.display(row.recipe, key: row.key, names: names)).bold()
                                .lineLimit(1).truncationMode(.tail)
                        }
                    }
                    .font(.callout)
                }
            }
        }
        .padding(Theme.spaceS)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
