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
    /// With several kinds, the first of `kinds`, for older builds.
    var kind: String?
    /// Every video type the recipe is for (docs/Recipe-Kinds-Plan.md); nil
    /// reads `kind` alone. Read through `kindList`.
    var kinds: [String]?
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

    init(id: String = UUID().uuidString.lowercased(), name: String, kind: String? = nil, kinds: [String]? = nil, version: Int = 1,
         description: String? = nil, settings: [String: JSONSetting], asks: [String]? = nil,
         moments: [RecipeMoment]? = nil, sourceReel: RecipeSourceReel? = nil,
         createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.kinds = kinds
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

    /// The kinds the recipe is for: `kinds`, else `kind`; trimmed, blanks
    /// and repeats (any case) dropped. Empty: not sorted by type.
    var kindList: [String] { VideoRecipes.cleanedKinds(kinds ?? [kind ?? ""]) }

    /// Whether any of its kinds is `kind`, in any case.
    func matches(kind: String) -> Bool {
        let wanted = kind.trimmingCharacters(in: .whitespacesAndNewlines)
        return kindList.contains { $0.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    /// Stores `list` as the kinds: `kinds` only when there are several, and
    /// `kind` as the first, so older builds still see one.
    mutating func setKinds(_ list: [String]) {
        let cleaned = VideoRecipes.cleanedKinds(list)
        kinds = cleaned.count > 1 ? cleaned : nil
        kind = cleaned.first
    }

    /// "Interview · Podcast"; nil when unsorted.
    var kindsLabel: String? {
        let list = kindList
        return list.isEmpty ? nil : list.joined(separator: " · ")
    }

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

    /// Its posters and step previews look as `other`'s do: what they are
    /// keyed on is the same. A save of the name, description or kinds alone
    /// keeps the rendered snapshots (the views showing them do not ask again).
    func drawsLike(_ other: VideoRecipe) -> Bool {
        id == other.id && version == other.version && settings == other.settings
            && moments == other.moments && sourceReel == other.sourceReel
    }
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
    static let talkingHeadKind = "Talking head"

    /// The recipe kind made for a video type: Talking Head videos take
    /// "Talking head" recipes, the others recipes of their own kind.
    static func kind(for type: VideoType) -> String {
        switch type {
        case .talkingHead: talkingHeadKind
        case .fight, .recap: "Fight"
        case .training: "Training"
        case .interview: "Interview"
        case .podcast: "Podcast"
        case .screen: "Screen recording"
        case .other: "Other"
        }
    }

    /// Recipes split for a video of `type`: those of its kind first ("For
    /// this video"), newest change first, then the rest in their order. No
    /// type, or no recipe of its kind, puts everything in `others`.
    static func forVideo(_ recipes: [VideoRecipe], type: VideoType?) -> (matching: [VideoRecipe], others: [VideoRecipe]) {
        guard let type else { return ([], recipes) }
        let kind = kind(for: type)
        let matching = recipes.filter { $0.matches(kind: kind) }
            .sorted { $0.lastChanged > $1.lastChanged }
        let ids = Set(matching.map(\.id))
        return (matching, recipes.filter { !ids.contains($0.id) })
    }

    /// Kinds trimmed, blanks dropped, repeats (any case) dropped, in order.
    static func cleanedKinds(_ kinds: [String]) -> [String] {
        var seen = Set<String>()
        return kinds.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// The recipes a picker for a run lists (docs/Recipe-Kinds-Plan.md,
    /// "Picking shows only recipes for the video's type"): with a type, only
    /// recipes of its kind, newest change first (possibly none); with no
    /// type, or mixed types, every recipe.
    static func picking(_ recipes: [VideoRecipe], type: VideoType?) -> [VideoRecipe] {
        guard let type else { return recipes }
        return forVideo(recipes, type: type).matching
    }

    /// Whether `recipe` may be picked (or re-applied) for a run of `type`.
    static func pickable(_ recipe: VideoRecipe, type: VideoType?) -> Bool {
        guard let type else { return true }
        return recipe.matches(kind: kind(for: type))
    }

    /// The video type the recipe controls are working on: the one every
    /// run video shares, else nil.
    static func contextType(_ videos: [VideoRecord]) -> VideoType? {
        let types = Set(videos.map(\.type))
        guard types.count == 1, let type = types.first else { return nil }
        return type
    }

    /// Whether to offer Add Talking Head Recipe: a Talking Head video and
    /// no Talking head recipe in the profile.
    static func offersTalkingHeadStarter(type: VideoType?, recipes: [VideoRecipe]) -> Bool {
        type == .talkingHead && forVideo(recipes, type: .talkingHead).matching.isEmpty
    }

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

    /// A copy never carries a retired key (`RecipeFields.retiredKeys`), so
    /// an older teammate never applies one from it.
    static func duplicate(_ recipe: VideoRecipe, in recipes: [VideoRecipe], now: Date = Date()) -> VideoRecipe {
        let asks = recipe.asks?.filter { !RecipeFields.retiredKeys.contains($0) }
        return VideoRecipe(name: uniqueName(recipe.name + " copy", in: recipes), kind: recipe.kind, kinds: recipe.kinds, version: 1,
                    description: recipe.description, settings: recipe.settings.filter { !RecipeFields.retiredKeys.contains($0.key) },
                    asks: asks?.isEmpty == true ? nil : asks,
                    moments: recipe.moments, sourceReel: recipe.sourceReel, createdAt: now)
    }

    /// Saving `edited` over `saved` is a new version only when what the
    /// recipe sets or asks changes. Dropping a retired key alone is not:
    /// the sheet never writes one, so every older recipe would otherwise
    /// go up a version on its first save.
    static func bumpsVersion(from saved: VideoRecipe, to edited: VideoRecipe) -> Bool {
        func live(_ settings: [String: JSONSetting]) -> [String: JSONSetting] {
            settings.filter { !RecipeFields.retiredKeys.contains($0.key) }
        }
        func live(_ asks: [String]?) -> [String] {
            (asks ?? []).filter { !RecipeFields.retiredKeys.contains($0) }
        }
        return live(saved.settings) != live(edited.settings) || live(saved.asks) != live(edited.asks)
    }

    /// Fields a recipe never carries: the preset exclusions except the AI
    /// instructions, which a recipe owns (decision 2).
    /// Allowed transitions are left out too: the Full wizard reads them but
    /// never writes them back, so a recipe could not apply them.
    /// Retired keys (`RecipeFields.retiredKeys`) are never saved into a
    /// recipe, so an older teammate never applies them.
    static let excludedFields: Set<String> = WizardPresetStore.excludedFields.subtracting(["aiInstructions"])
        .union(["allowedTransitions"]).union(RecipeFields.retiredKeys)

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
