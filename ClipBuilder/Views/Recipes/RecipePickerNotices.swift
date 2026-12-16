import SwiftUI

// What a recipe picker for a run shows around its list
// (docs/Recipe-Kinds-Plan.md, "Picking shows only recipes for the video's
// type"): a line when nothing is filtered because the videos have no type
// or mix types, and an empty state when no recipe is for the type.

/// "Set the video type to see only its recipes", with the type control:
/// the video's own picker for one video, a menu that types them all for several.
struct RecipeTypeFilterNotice: View {
    @Environment(AppStore.self) private var store
    let videos: [VideoRecord]

    var body: some View {
        HStack(spacing: Theme.spaceS) {
            Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(.secondary)
            Text(videos.count > 1 && Set(videos.compactMap(\.type)).count > 1
                 ? "These videos are of different types. Set one type to see only its recipes."
                 : "Set the video type to see only its recipes.")
                .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.spaceS)
            if videos.count == 1, let video = videos.first {
                VideoTypePicker(video: video)
            } else if !videos.isEmpty {
                Menu {
                    ForEach(VideoType.allCases, id: \.rawValue) { type in
                        Button(type.label) { setType(type) }
                    }
                } label: {
                    Text("Set Type").lineLimit(1).fixedSize()
                }
                .menuStyle(.button).controlSize(.small).fixedSize()
                .help("Give every video of this run the same type")
            }
        }
    }

    private func setType(_ type: VideoType) {
        let ids = videos.map(\.id)
        Task { [store] in
            do { try await store.setVideoTypes(Dictionary(uniqueKeysWithValues: ids.map { ($0, Optional(type)) })) }
            catch is CancellationError {}
            catch { store.presentError("Could not save the video type", error) }
        }
    }
}

/// No recipe for the type: say so, offer a new recipe of its kind (opens
/// Resources › Recipes) and the type's starter when the profile lacks it.
struct RecipeNoMatchView: View {
    @Environment(AppStore.self) private var store
    let type: VideoType
    /// Runs before leaving for Recipes (a sheet closes itself).
    var leaving: () -> Void = {}
    /// The starter was added; the picker can use it.
    var addedStarter: (VideoRecipe) -> Void = { _ in }

    private var starter: String? {
        let have = Set(store.videoRecipes.map(\.id))
        return RecipeStarters.names(for: type).first { !have.contains(RecipeStarters.id($0)) }
    }

    var body: some View {
        ContentUnavailableView {
            Label("No recipes for \(type.label) videos yet", systemImage: "wand.and.stars")
        } description: {
            Text("Only recipes made for \(type.label) videos are listed here.")
        } actions: {
            HStack(spacing: Theme.spaceS) {
                Button("New Recipe for \(type.label)") {
                    leaving()
                    store.requestNewRecipe(for: type)
                }
                .lineLimit(1).fixedSize()
                .disabled(!store.videoRecipesReady)
                .help("Open Recipes with a new \(VideoRecipes.kind(for: type)) recipe")
                if let starter {
                    Button("Add \(starter)") {
                        if let recipe = store.addStarterRecipe(named: starter) { addedStarter(recipe) }
                    }
                    .lineLimit(1).fixedSize()
                    .disabled(!store.videoRecipesReady)
                    .help("Add the ready-made \(starter) recipe to this profile")
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }
}
