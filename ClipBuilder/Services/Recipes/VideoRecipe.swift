import Foundation

/// A named bundle of wizard settings shown as posters of the reel it makes.
/// Synced in the profile document as `video_recipes`, merged by `id`.
/// `settings` uses the Full wizard's field shape (as `WizardPreset` does);
/// Express applies it through `WizardPresetBridge.miniSettings(from:)`.
nonisolated struct VideoRecipe: Codable, Identifiable, Sendable, Hashable {
    /// Stable across renames and Macs.
    var id: String
    var name: String
    /// "Interview", "Fight", "Training" or free text; nil when unsorted.
    var kind: String?
    /// +1 on Update Recipe.
    var version: Int
    /// nil: the card shows a sentence written from the settings.
    var description: String?
    var settings: [String: JSONSetting]
    /// Field keys the recipe leaves open each run.
    var asks: [String]?
    /// Where its snapshots are rendered; nil picks from the footage.
    var moments: [RecipeMoment]?
    /// The published reel the recipe was modelled on; its frames stand in
    /// for the rendered snapshots when this Mac has them.
    var sourceReel: RecipeSourceReel?
    var createdAt: Date
    var updatedAt: Date?

    init(id: String = UUID().uuidString.lowercased(), name: String, kind: String? = nil, version: Int = 1,
         description: String? = nil, settings: [String: JSONSetting], asks: [String]? = nil,
         moments: [RecipeMoment]? = nil, sourceReel: RecipeSourceReel? = nil,
         createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.version = version
        self.description = description
        self.settings = settings
        self.asks = asks
        self.moments = moments
        self.sourceReel = sourceReel
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var askedKeys: Set<String> { Set(asks ?? []) }

    /// The user's sentence, else one written from the settings.
    var shownDescription: String {
        let written = description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return written.isEmpty ? RecipeDescription.sentence(settings) : written
    }

    /// The output aspect (width / height) the posters are drawn at.
    var aspect: Double {
        let render: RenderSettings? = settings["renderSettings"]?.decodeValue()
        return (render ?? RenderSettings()).aspectRatio
    }

    var lastChanged: Date { updatedAt ?? createdAt }
}

/// A published reel a recipe recreates. Its frames are JPEG files under
/// `RecipeSourceReel.directory`, named `<recipe id>-<role>.jpg`; a Mac
/// without them shows the rendered snapshots instead.
nonisolated struct RecipeSourceReel: Codable, Sendable, Hashable {
    var permalink: String?
    var account: String?
    var postedAt: Date?
    /// Roles ("hook", "words", "signature", "end") that have a frame.
    var roles: [String]?

    static var directory: URL {
        ProfileStore.profilesDirectory.appendingPathComponent("assets/recipe_sources", isDirectory: true)
    }

    static func frameURL(recipeID: String, role: String) -> URL {
        directory.appendingPathComponent("\(ProfileStore.sanitize(recipeID))-\(ProfileStore.sanitize(role)).jpg")
    }

    /// The frame for `role`, else the first one there is.
    func frameURL(recipeID: String, role: String) -> URL? {
        let roles = roles ?? []
        guard !roles.isEmpty else { return nil }
        return Self.frameURL(recipeID: recipeID, role: roles.contains(role) ? role : roles[0])
    }
}

/// One still a recipe's snapshots are rendered on.
nonisolated struct RecipeMoment: Codable, Sendable, Hashable {
    /// The recording's sync id; a teammate without the file falls back to a local scene.
    var videoSyncID: String?
    /// The local video id when the moment was picked on this Mac.
    var videoID: Int64?
    var time: Double
    /// "hook", "words", "signature", "end".
    var role: String
}

/// Pure list rules for recipes.
nonisolated enum VideoRecipes {
    static func sorted(_ recipes: [VideoRecipe]) -> [VideoRecipe] {
        recipes.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    static func cleaned(_ name: String) -> String { NamedPresets.cleaned(name) }

    /// Replace by id, or add.
    static func upsert(_ recipe: VideoRecipe, into recipes: [VideoRecipe]) -> [VideoRecipe] {
        var result = recipes.filter { $0.id != recipe.id }
        result.append(recipe)
        return sorted(result)
    }

    static func delete(_ id: String, in recipes: [VideoRecipe]) -> [VideoRecipe] {
        recipes.filter { $0.id != id }
    }

    /// "Fight Impact copy", "Fight Impact copy 2", ...
    static func uniqueName(_ base: String, in recipes: [VideoRecipe]) -> String {
        let taken = Set(recipes.map { $0.name.lowercased() })
        let cleaned = cleaned(base).isEmpty ? "Recipe" : cleaned(base)
        if !taken.contains(cleaned.lowercased()) { return cleaned }
        var index = 2
        while taken.contains("\(cleaned) \(index)".lowercased()) { index += 1 }
        return "\(cleaned) \(index)"
    }

    static func duplicate(_ recipe: VideoRecipe, in recipes: [VideoRecipe], now: Date = Date()) -> VideoRecipe {
        VideoRecipe(name: uniqueName(recipe.name + " copy", in: recipes), kind: recipe.kind, version: 1,
                    description: recipe.description, settings: recipe.settings, asks: recipe.asks,
                    moments: recipe.moments, sourceReel: recipe.sourceReel, createdAt: now)
    }

    /// Fields a recipe never carries: the preset exclusions except the AI
    /// instructions, which a recipe owns (decision 2).
    /// Allowed transitions are left out too: the Full wizard reads them but
    /// never writes them back, so a recipe could not apply them.
    static let excludedFields: Set<String> = WizardPresetStore.excludedFields.subtracting(["aiInstructions"]).union(["allowedTransitions"])

    /// The recipe shape of a settings dictionary.
    /// Null is an answer for these too: an Automatic length is kept, not dropped.
    static let nullableFields: Set<String> = WizardPresetStore.nullableFields.union(["targetDurationSeconds", "fixedOverlayDuration"])

    static func recipeFields(_ settings: [String: JSONSetting]) -> [String: JSONSetting] {
        var settings = settings
        // One spelling of "no length": Automatic length and a Whole-video
        // overlay were stored as 0 by older wizards and presets.
        for key in ["targetDurationSeconds", "fixedOverlayDuration"] {
            if let number = settings[key]?.number, number <= 0 { settings[key] = .null }
        }
        return settings.filter {
            !excludedFields.contains($0.key)
                && ($0.value != .null || nullableFields.contains($0.key))
                && !($0.key == "aiInstructions" && ($0.value.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    /// The live settings with a recipe laid over them: what applying it writes.
    static func applied(_ recipe: VideoRecipe, over current: [String: JSONSetting], keepingAsks: Bool = true) -> [String: JSONSetting] {
        let laid = recipe.settings.filter { !(keepingAsks && recipe.askedKeys.contains($0.key) && current[$0.key] != nil) }
        return WizardPresetBridge.overlaying(laid, on: current)
    }

    /// The remembered recipe a wizard applied last, per profile and wizard.
    static func lastAppliedKey(profileName: String, express: Bool) -> String {
        (express ? "mini." : "wizard.") + "\(profileName).recipeID"
    }
}
