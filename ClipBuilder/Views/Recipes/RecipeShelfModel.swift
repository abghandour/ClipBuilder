import Foundation

/// What a wizard's recipe shelf compares: the settings as loaded (the recipe
/// in use laid over the defaults) and the hand changes on top. Shared by
/// `RecipeShelf` and by anything that must ask before replacing a wizard's
/// settings the way Load Recipe does (Nano's Open In).
struct RecipeShelfModel {
    /// Live settings in the Full wizard's field shape.
    var current: [String: JSONSetting]
    /// Keys this wizard can show; nil compares everything (Full).
    var comparedKeys: Set<String>?
    /// Live settings as the wizard would hold them after a write.
    var projected: (([String: JSONSetting]) -> [String: JSONSetting])?
    /// The profile's default settings in `current`'s shape; nil counts every
    /// setting as made by hand.
    var defaults: (() -> [String: JSONSetting])?
    /// The recipe the wizard follows.
    var active: VideoRecipe?
    /// A teammate updated the recipe in use and the wizard holds an older version.
    var outdated: Bool

    /// The shelf's inputs for one wizard, with the recipe in use read from the store.
    init(store: AppStore, express: Bool, current: [String: JSONSetting], comparedKeys: Set<String>?,
         projected: (([String: JSONSetting]) -> [String: JSONSetting])?,
         defaults: (() -> [String: JSONSetting])?) {
        _ = store.recipesRevision
        let active = store.activeRecipe(express: express)
        self.current = current
        self.comparedKeys = comparedKeys
        self.projected = projected
        self.defaults = defaults
        self.active = active
        if let active, let ref = store.activeRecipeRef(express: express) {
            outdated = ref.version < active.version
        } else {
            outdated = false
        }
    }

    var compared: [String: JSONSetting] {
        guard let comparedKeys else { return current }
        return current.filter { comparedKeys.contains($0.key) }
    }

    /// `recipe` as this wizard would hold it, laid over `base` (the live
    /// settings unless said otherwise) for the keys a value pulls in with it.
    func recipeView(_ recipe: VideoRecipe, over base: [String: JSONSetting]? = nil) -> VideoRecipe {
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

    /// The settings as loaded, before any hand change: the recipe in use
    /// laid over the defaults, or the defaults alone for Custom. Nil when
    /// unknown (no defaults, or an outdated recipe).
    var baseline: [String: JSONSetting]? {
        guard !outdated, let base = defaults?() else { return nil }
        // Asked keys keep the default, as loading leaves an unanswered ask alone.
        var laid = active.map { VideoRecipes.applied(recipeView($0, over: base), over: base) } ?? base
        if let comparedKeys { laid = laid.filter { comparedKeys.contains($0.key) } }
        return laid
    }

    /// The baseline as a recipe that sets every key (the asked ones are
    /// expected to vary), for listing and reverting hand changes.
    var reference: VideoRecipe? {
        guard var settings = baseline else { return nil }
        // A key the defaults leave out (an empty brief) is unset there, so
        // typing into it is a hand change too.
        for key in compared.keys where settings[key] == nil { settings[key] = .null }
        var recipe = VideoRecipe(id: "baseline", name: active?.name ?? "Defaults", settings: settings)
        recipe.asks = active?.asks
        return recipe
    }

    /// Every hand change, one row per setting.
    var handChanges: [RecipeDiff.Row] {
        guard let reference else { return [] }
        return RecipeDiff.rows(recipe: reference, current: compared).filter { !RecipeShelf.perRun($0.key, recipe: active) }
    }

    /// How many hand changes a replacement would lose; nil when they cannot
    /// be told apart (no defaults, or an outdated recipe), which asks too.
    var handChangeCount: Int? { reference == nil ? nil : handChanges.count }
}
