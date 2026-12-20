import Foundation

/// Video recipes (docs/Video-Recipes-Plan.md) live on the active profile so
/// Team Sync carries them to every member. Views read and write through here.
extension AppStore {
    var videoRecipes: [VideoRecipe] { activeProfile.videoRecipes ?? [] }

    func videoRecipe(id: String?) -> VideoRecipe? {
        guard let id else { return nil }
        return videoRecipes.first { $0.id == id }
    }

    /// Migrate the presets once, then add the starter set the profile has
    /// not had yet (presets or not). A newer set adds only its missing
    /// starters, once, so a deleted starter stays deleted. A team profile
    /// first takes the recipes the team's synced document already holds (a
    /// Mac upgraded from a build without recipes), waits while a sync, join
    /// or adoption is open, and seeds only when the team's document holds an
    /// older set, so the team's recipes and deletions are never uploaded over.
    func ensureVideoRecipes() async {
        // One run at a time; a call made meanwhile (another profile opened)
        // runs again as soon as the first is done.
        guard !ensuringVideoRecipes else { ensureVideoRecipesAgain = true; return }
        ensuringVideoRecipes = true
        defer { ensuringVideoRecipes = false }
        repeat {
            ensureVideoRecipesAgain = false
            await ensureVideoRecipesOnce()
            // Recipes migrated or taken from the team just now get the dub
            // pass. Inside the loop: a call made while it waits (another
            // profile, a sync, an import) runs both again.
            await ensureRecipeDubs()
        } while ensureVideoRecipesAgain
    }

    /// Recipes can be saved: a team profile has taken the team's recipes first.
    var videoRecipesReady: Bool {
        activeProfile.teamID == nil || (activeProfile.videoRecipes != nil && activeProfile.startersVersion != nil)
    }

    private func ensureVideoRecipesOnce() async {
        let profileName = activeProfile.profileName
        let generation = profileGeneration
        guard activeProfile.videoRecipes == nil || (activeProfile.startersVersion ?? 0) < RecipeStarters.version else { return }
        // A profile joining a team takes the team's recipes, not the starters.
        guard activeProfile.teamID != nil
              || (teamSync.joiningProfileName != profileName && !teamSync.attaching) else { return }
        var seedable = true
        var changed = false
        if activeProfile.teamID != nil {
            guard !teamSync.syncing, let database,
                  let state = try? await database.videoRecipeSeedState(startersVersion: RecipeStarters.version)
            else { return }
            guard generation == profileGeneration, activeProfile.profileName == profileName, !teamSync.syncing else { return }
            guard !state.blocked else { return }
            if let team = state.recipes, activeProfile.startersVersion == nil {
                // Recipes made here before the team's arrived stay, next to the team's.
                let local = activeProfile.videoRecipes ?? []
                let merged = team + local.filter { mine in !team.contains { $0.id == mine.id } }
                if activeProfile.videoRecipes != merged {
                    activeProfile.videoRecipes = VideoRecipes.sorted(merged)
                    changed = true
                }
            }
            if let version = state.startersVersion, version > (activeProfile.startersVersion ?? 0) {
                activeProfile.startersVersion = version
                changed = true
            }
            // The team's recipes already had the dub pass: the save below
            // must carry it, or it would upload the document without it.
            if let version = state.recipeDubsVersion, version > (activeProfile.recipeDubsVersion ?? 0) {
                activeProfile.recipeDubsVersion = version
                changed = true
            }
            seedable = (state.startersVersion ?? 0) < RecipeStarters.version
                && (activeProfile.videoRecipes != nil || state.recipes == nil)
            // The team has its starters and no recipes (all deleted): an empty
            // library, not a missing one, so saving opens.
            if !seedable, state.recipes == nil, activeProfile.videoRecipes == nil {
                activeProfile.videoRecipes = []
                changed = true
            }
        }
        let migrating = activeProfile.videoRecipes == nil
        let needsStarters = (activeProfile.startersVersion ?? 0) < RecipeStarters.version
        if seedable, migrating || needsStarters {
            var recipes = activeProfile.videoRecipes ?? []
            if migrating {
                let express = activeProfile.expressPresets ?? MiniWizardPresetStore.legacyPresets(profileName: profileName)
                recipes = RecipeMigration.recipes(express: express, wizard: activeProfile.wizardPresets ?? [])
            }
            // Starters are never added on their own: a profile holds only
            // what was saved or added from the gallery's Add Starter menu.
            // The version still moves, so older apps do not add them either.
            activeProfile.videoRecipes = VideoRecipes.sorted(recipes)
            activeProfile.startersVersion = RecipeStarters.version
            changed = true
        }
        // One save, after taking the team's recipes and migrating: a
        // save in between would read as an unadopted document.
        guard changed else { return }
        recipesRevision += 1
        _ = saveActiveProfile()
    }

    /// The gallery's Add Starter menu: a starter not in the library yet.
    func addStarterRecipe(named name: String) -> VideoRecipe? {
        guard let recipe = RecipeStarters.recipe(named: name, dubSnapshot: profileRecipeDubSnapshot),
              videoRecipe(id: recipe.id) == nil,
              saveVideoRecipe(recipe) else { return nil }
        return recipe
    }

    /// False when nothing was saved: before a team profile has the team's
    /// recipes, a save would be uploaded over them or lost in the adoption.
    @discardableResult
    func saveVideoRecipes(_ recipes: [VideoRecipe]) -> Bool {
        guard videoRecipesReady else {
            presentNotice("Recipes", "The team's recipes have not arrived on this Mac yet. Sync, then try again.")
            return false
        }
        activeProfile.videoRecipes = VideoRecipes.sorted(recipes)
        recipesRevision += 1
        _ = saveActiveProfile()
        return true
    }

    @discardableResult
    func saveVideoRecipe(_ recipe: VideoRecipe) -> Bool {
        let old = videoRecipe(id: recipe.id)
        guard saveVideoRecipes(VideoRecipes.upsert(recipe, into: videoRecipes)) else { return false }
        // An edited recipe's posters are drawn again; its old ones go. A
        // rename or a new description draws the same, so they stay.
        if let old, !old.drawsLike(recipe) { RecipeSnapshotCache.shared.forget(recipeID: recipe.id) }
        return true
    }

    @discardableResult
    func deleteVideoRecipe(id: String) -> Bool {
        guard saveVideoRecipes(VideoRecipes.delete(id, in: videoRecipes)) else { return false }
        for express in [true, false] where activeRecipeRef(express: express)?.id == id {
            setActiveRecipe(nil, express: express)
        }
        RecipeSnapshotCache.shared.forget(recipeID: id)
        return true
    }

    // MARK: - The recipe each wizard is following

    /// "Use in Express / Use in AI Wizard" from the gallery: the wizard page
    /// applies it when it next shows.
    struct PendingRecipe: Equatable, Sendable {
        var id: String
        var express: Bool
    }

    struct ActiveRecipeRef: Codable, Equatable, Sendable {
        var id: String
        var version: Int
    }

    func activeRecipeRef(express: Bool) -> ActiveRecipeRef? {
        let key = VideoRecipes.lastAppliedKey(profileName: activeProfile.profileName, express: express)
        return AISettingsJSON.decode(ActiveRecipeRef.self, UserDefaults.standard.string(forKey: key))
    }

    /// The recipe a wizard follows, nil when it was deleted or none was chosen.
    func activeRecipe(express: Bool) -> VideoRecipe? {
        videoRecipe(id: activeRecipeRef(express: express)?.id)
    }

    func setActiveRecipe(_ recipe: VideoRecipe?, express: Bool) {
        let key = VideoRecipes.lastAppliedKey(profileName: activeProfile.profileName, express: express)
        UserDefaults.standard.setIfChanged(recipe.map { AISettingsJSON.encode(ActiveRecipeRef(id: $0.id, version: $0.version)) },
                                           forKey: key)
        recipesRevision += 1
    }

    /// Output provenance: the recipe and version the run follows.
    func stampingRecipe(_ options: WizardOptions, express: Bool) -> WizardOptions {
        var options = options
        if let recipe = activeRecipe(express: express) {
            options.recipeID = recipe.id
            // The version the wizard applied, not a newer one it has not taken.
            options.recipeVersion = activeRecipeRef(express: express)?.version ?? recipe.version
        } else {
            options.recipeID = nil
            options.recipeVersion = nil
        }
        return options
    }

    /// Reels made from each recipe in this library, by recipe id.
    func recipeUseCounts() async -> [String: Int] {
        guard let database else { return [:] }
        return (try? await database.recipeUseCounts()) ?? [:]
    }
}

extension Database {
    /// Generated videos per recipe id, read from their run settings.
    func recipeUseCounts() throws -> [String: Int] {
        let rows = try connection.query("""
            SELECT json_extract(settings_json, '$.options.recipeID') AS recipe, COUNT(*) AS uses
            FROM generated_videos
            WHERE settings_json IS NOT NULL AND json_valid(settings_json) AND COALESCE(deleted, 0) = 0
              AND json_extract(settings_json, '$.options.recipeID') IS NOT NULL
            GROUP BY recipe
            """)
        var counts: [String: Int] = [:]
        for row in rows {
            guard let id = row["recipe"]?.stringValue, let uses = row["uses"]?.intValue else { continue }
            counts[id] = Int(uses)
        }
        return counts
    }
}
