import Foundation

/// How Neo's reel looks: a recipe's fields (the Full wizard's shape, as
/// recipes store them) with the user's changes on top. Read straight into
/// `WizardOptions`, so a recipe's music and headline survive. Kept under
/// `neo.<profile>.*`; Express and Full never read or write it.
nonisolated struct NeoSettings: Codable, Equatable, Sendable {
    var fields: [String: JSONSetting] = [:]
    var recipeID: String?
    var recipeVersion: Int?
    /// Typed for this reel, not part of the recipe.
    var headline: String?

    static func key(profileName: String) -> String { "neo.\(profileName).settings" }
    static func videoKey(profileName: String, projectID: Int64) -> String { "neo.\(profileName).video.\(projectID)" }

    /// The profile's plain look: no recipe, nothing switched on.
    static func plain(profile: BrandProfile) -> Self {
        Self(fields: WizardPresetBridge.wizardFields(from: MiniWizardSettings.defaults(profile: profile)))
    }

    static func remembered(profile: BrandProfile, defaults: UserDefaults = .standard) -> Self {
        AISettingsJSON.decode(Self.self, defaults.string(forKey: key(profileName: profile.profileName))) ?? plain(profile: profile)
    }

    func remember(profileName: String, defaults: UserDefaults = .standard) {
        defaults.setIfChanged(AISettingsJSON.encode(self), forKey: Self.key(profileName: profileName))
    }

    func applying(_ recipe: VideoRecipe, profile: BrandProfile) -> Self {
        // Over the plain look, not the last recipe's: nothing is left behind.
        var next = Self.plain(profile: profile)
        next.fields = VideoRecipes.applied(recipe, over: next.fields, keepingAsks: false)
        next.recipeID = recipe.id
        next.recipeVersion = recipe.version
        next.headline = headline
        return next
    }

    func changes(from recipe: VideoRecipe) -> [RecipeDiff.Row] {
        // The overlay's words belong to the video, unless the recipe writes its own.
        let ownWords = recipe.settings[OverlayTextFill.textsKey]?.string?.isEmpty == false
        return RecipeDiff.rows(recipe: recipe, current: fields).filter { ownWords || $0.key != OverlayTextFill.textsKey }
    }

    func bool(_ key: String) -> Bool { fields[key]?.bool ?? false }
    func string(_ key: String) -> String? { fields[key]?.string.flatMap { $0.isEmpty ? nil : $0 } }

    mutating func set(_ key: String, _ value: JSONSetting) {
        fields = WizardPresetBridge.overlaying([key: value], on: fields)
    }

    /// The recipe's length; nil is automatic.
    var targetSeconds: Double? {
        fields["targetDurationSeconds"]?.number.flatMap { $0 > 0 ? $0 : nil }
    }

    func options(profile: BrandProfile, conversational: Bool, bumpers: [BumperAsset] = []) -> WizardOptions {
        var settings = fields
        // The reel is already chosen: fields that steer planning have no say.
        for key in ["targetDurationSeconds", "aiInstructions", "outputMode", "formatPreset"] { settings[key] = nil }
        if settings["dub"]?.bool == false || settings["dubLanguage"]?.string?.isEmpty == true { settings["dubLanguage"] = .null }
        var options = RecipeOptions.options(settings, profile: profile)
        options.formatPreset = conversational ? "podcast" : "custom"
        options.workflow = .automatic
        options.critiqueLoop = false
        options.manualBRoll = true
        options.enableTextOverlays = bool("nameTags")
        options.nameTagsOnly = true
        options.nameTags = bool("nameTags")
        options.includeHeadline = bool("includeHeadline")
        options.includeOutro = bool("includeOutro")
        options.useMusic = bool("useMusic")
        func bumper(_ key: String, _ placement: BumperPlacement) -> String? {
            guard let path = string(key) else { return nil }
            return bumpers.first { $0.libraryPath == path && $0.placements.contains(placement) }?.path
        }
        options.introBumperPath = options.includeIntroBumper ? bumper("introBumperLibraryPath", .intro) : nil
        options.outroBumperPath = options.includeOutroBumper ? bumper("outroBumperLibraryPath", .outro) : nil
        // The typed headline is also the overlay design's first text.
        let typed = headline?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !typed.isEmpty, options.fixedOverlayTemplate != nil {
            var texts = options.fixedOverlayTexts ?? []
            if texts.isEmpty { texts = [typed] } else { texts[0] = typed }
            options.fixedOverlayTexts = texts
        }
        options.recipeID = recipeID
        options.recipeVersion = recipeVersion
        return options
    }
}
