import Foundation

/// Which recipe the editor opens, on which video, and from where: the
/// place it was opened from learns about a save.
struct RecipeEditorRequest: Identifiable, Equatable {
    enum Source: Equatable { case recipes, nano, express, full }

    var recipeID: String
    var videoID: Int64?
    var source: Source

    var id: String { "\(recipeID)|\(videoID ?? 0)" }
}

extension AppStore {
    /// Edit Recipe…: the editor sheet on `recipe`, previewed on `videoID`
    /// when given.
    func openRecipeEditor(_ recipe: VideoRecipe, videoID: Int64?, source: RecipeEditorRequest.Source) {
        recipeEditor = RecipeEditorRequest(recipeID: recipe.id, videoID: videoID, source: source)
    }

    /// A save from the editor reaches the place it was opened from: Nano's
    /// reel takes the new version, and Express or the AI Wizard loads it
    /// when that wizard follows the recipe.
    func recipeEditorSaved(_ recipe: VideoRecipe, source: RecipeEditorRequest.Source) {
        switch source {
        case .nano:
            if nano.settings.recipeID == recipe.id { nanoSyncRecipe() }
        case .express, .full:
            let express = source == .express
            if activeRecipeRef(express: express)?.id == recipe.id {
                pendingRecipe = PendingRecipe(id: recipe.id, express: express)
            }
        case .recipes:
            break
        }
    }
}
