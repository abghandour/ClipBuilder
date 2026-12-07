import Foundation

/// Express and Full presets become recipes once, the first time a profile
/// has no `video_recipes`. Ids come from the preset name, so two Macs that
/// migrate the same synced presets produce the same recipes and the
/// id-keyed merge keeps one of each. The old lists stay for older clients.
nonisolated enum RecipeMigration {
    static func id(forPresetNamed name: String) -> String {
        "preset-" + NamedPresets.cleaned(name).lowercased()
    }

    static func recipes(express: [MiniWizardPreset], wizard: [WizardPreset]) -> [VideoRecipe] {
        var byID: [String: VideoRecipe] = [:]
        // Express first, so a Full preset with the same name (richer) replaces it.
        for preset in express {
            let fields = VideoRecipes.recipeFields(WizardPresetBridge.wizardFields(from: preset.settings))
            let recipe = VideoRecipe(id: id(forPresetNamed: preset.name), name: NamedPresets.cleaned(preset.name),
                                     kind: kind(fields), settings: fields, createdAt: preset.savedAt)
            byID[recipe.id] = recipe
        }
        for preset in wizard {
            let fields = VideoRecipes.recipeFields(preset.settings)
            var recipe = VideoRecipe(id: id(forPresetNamed: preset.name), name: NamedPresets.cleaned(preset.name),
                                     kind: kind(fields), settings: fields, createdAt: preset.savedAt)
            if let express = byID[recipe.id] {
                // Keep Express-only answers the Full preset does not carry.
                recipe.settings = WizardPresetBridge.overlaying(fields, on: express.settings)
                recipe.createdAt = min(express.createdAt, preset.savedAt)
            }
            byID[recipe.id] = recipe
        }
        return VideoRecipes.sorted(byID.values.filter { !$0.name.isEmpty })
    }

    /// A kind read from the reel type, for the gallery filter.
    static func kind(_ settings: [String: JSONSetting]) -> String? {
        guard let type = settings["formatPreset"]?.string else { return nil }
        if type.hasPrefix("mma-") { return type == "mma-technique" ? "Training" : "Fight" }
        if type == "interview" || type.hasPrefix("podcast") { return "Interview" }
        return nil
    }
}
