import Foundation

/// One named set of AI Wizard answers: the same JSON shape the paste bar
/// exchanges between runs, minus anything about sources or a project.
nonisolated struct WizardPreset: NamedPreset, Hashable {
    var name: String
    var savedAt: Date
    var settings: [String: JSONSetting]

    var id: String { name.lowercased() }
}

/// Saved Wizard answers live on the brand profile (`wizard_presets`), so
/// Team Sync shares them with every member through the profile document.
/// The answers themselves stay in the `wizard.*` defaults the pipeline,
/// the paste bar and resource bundles already read; a preset is a snapshot
/// of those keys, and loading one writes them back.
nonisolated enum WizardPresetStore {
    /// Fields a preset never carries: they describe one project's footage
    /// or one run, not how the user likes reels made.
    static let excludedFields: Set<String> = [
        "projectID", "sourceSceneSelection", "sourcesRestricted", "selectedRunIDs", "sourcePeople",
        "favoritesOnly", "stackLevel", "sourceProfile", "sourceVideoPaths", "sourceSceneIDs",
        "templateJSON", "templateLabel", "pinnedOverlayText", "modelOverride", "aiInstructions",
        "recipeID", "recipeVersion",
    ]

    static func lastUsedKey(profileName: String) -> String { "wizard.\(profileName).presetName" }
    static func baselineKey(profileName: String) -> String { "wizard.\(profileName).presetBaseline" }
    /// Where a profile's answers rest while another profile is active.
    static func answersKey(profileName: String) -> String { "wizard.\(profileName).answers" }

    struct Loaded: Equatable, Sendable {
        var name: String
        var settings: [String: JSONSetting]
    }

    static func rememberLoaded(_ loaded: Loaded?, profileName: String, defaults: UserDefaults = .standard) {
        guard let loaded else {
            defaults.setIfChanged(nil, forKey: lastUsedKey(profileName: profileName))
            defaults.setIfChanged(nil, forKey: baselineKey(profileName: profileName))
            return
        }
        defaults.setIfChanged(loaded.name, forKey: lastUsedKey(profileName: profileName))
        defaults.setIfChanged(AISettingsJSON.encode(loaded.settings), forKey: baselineKey(profileName: profileName))
    }

    static func loaded(profileName: String, defaults: UserDefaults = .standard) -> Loaded? {
        guard let name = defaults.string(forKey: lastUsedKey(profileName: profileName)), !name.isEmpty,
              let settings = AISettingsJSON.decode([String: JSONSetting].self,
                                                   defaults.string(forKey: baselineKey(profileName: profileName)))
        else { return nil }
        return Loaded(name: name, settings: settings)
    }

    /// An explicit default replaces a previous choice; an absent key leaves it alone.
    static let nullableFields: Set<String> = [
        "captionStyleID", "captionPosition", "speakerCaptionPositions", "speakerCaptionStyles", "aiModels",
        // Null at the default: saved there, applying puts the default back.
        "voiceOverLevel", "voiceOverInclude",
        // Both null: Automatic on-screen text.
        "addCaptions", "enableTextOverlays",
        "strikeHighlights", "strikeImpactFreeze", "strikeSlowMotion", "strikeFlash", "slowIntoContact", "slowIntoContactStrength", "flashOnContact", "removeFillerWords", "drawnPauses", "strikeHighlightStyle", "pauseOnContact", "pauseOnContactSeconds",
        "introBumperLibraryPath", "outroBumperLibraryPath",
        "nameTagContent", "nameTagStyle", "nameTagStyleID", "nameTagPosition", "safe_area_platforms",
        "watermarkOverlayTemplate", "watermarkOpacity", "lookPreset", "musicTrack", "useBRoll",
        "fixedOverlayTemplate", "fixedOverlayDuration", "fixedOverlayTextsJoined", "fixedOverlayPosition", "fixedOverlayEdits",
        "headlinePosition", "watermarkPosition", "nameTagPlacement",
        "headlineOverlayTemplate", "headlineStart", "headlineDuration",
        "fixedOverlayAvoidOverlap", "avoidCaptions", "avoidNameTags", "avoidOverlays", "avoidTitle", "avoidStats", "avoidToleranceSeconds", "trimEdges", "overlayTextLanguage", "dubLanguages", "dubLanguagesFrom", "reelSpeed",
    ]

    /// The preset shape of a settings dictionary: run and source fields and
    /// other unset values removed.
    static func presetFields(_ settings: [String: JSONSetting]) -> [String: JSONSetting] {
        settings.filter {
            !excludedFields.contains($0.key) && !RecipeFields.retiredKeys.contains($0.key)
                && ($0.value != .null || nullableFields.contains($0.key))
        }
    }

    static func cardTitle(loaded: Loaded?, current: [String: JSONSetting]) -> String {
        // Presets saved before nulls were kept simply lack those keys.
        func compared(_ settings: [String: JSONSetting]) -> [String: JSONSetting] {
            presetFields(settings).filter { $0.value != .null }
        }
        return NamedPresets.cardTitle(loadedName: loaded?.name,
                                      modified: loaded.map { compared($0.settings) != compared(current) } ?? false)
    }

    /// A one-line description for the Load sheet.
    static func summary(_ preset: WizardPreset) -> String {
        let fields = preset.settings
        var parts: [String] = [preset.savedAt.formatted(date: .abbreviated, time: .shortened)]
        if let recipe = fields["formatPreset"]?.string, let title = ReelRecipe.recipe(id: recipe)?.title { parts.append(title) }
        if let seconds = fields["targetDurationSeconds"]?.number { parts.append("\(Int(seconds))s") }
        if fields["critiqueLoop"] == .bool(true) { parts.append("critique") }
        if fields["addCaptions"] == .bool(true) { parts.append("captions") }
        if fields["useMusic"] == .bool(true) { parts.append("music") }
        if let look = fields["lookPreset"]?.string, !look.isEmpty, look != "none" {
            parts.append(EffectCatalog.preset(for: look)?.name ?? look)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Lists (shared rules)

    static func sorted(_ presets: [WizardPreset]) -> [WizardPreset] { NamedPresets.sorted(presets) }
    static func cleaned(_ name: String) -> String { NamedPresets.cleaned(name) }
    static func preset(named name: String, in presets: [WizardPreset]) -> WizardPreset? { NamedPresets.preset(named: name, in: presets) }
    static func upsert(name: String, settings: [String: JSONSetting], savedAt: Date = Date(),
                       into presets: [WizardPreset]) -> [WizardPreset] {
        NamedPresets.upsert(WizardPreset(name: name, savedAt: savedAt, settings: presetFields(settings)), into: presets)
    }
    static func rename(_ oldName: String, to newName: String, in presets: [WizardPreset]) -> [WizardPreset]? {
        NamedPresets.rename(oldName, to: newName, in: presets)
    }
    static func delete(_ name: String, in presets: [WizardPreset]) -> [WizardPreset] { NamedPresets.delete(name, in: presets) }
    static func suggestedName(lastUsed: String?, presets: [WizardPreset]) -> String {
        NamedPresets.suggestedName(lastUsed: lastUsed, presets: presets)
    }
}

/// Snapshots of the Wizard's answers per profile, so switching profiles
/// brings each one's own answers back, as Express does with its memory keys.
/// Before the first switch a profile simply keeps the app-wide answers, so an
/// existing install migrates without losing anything.
@MainActor enum WizardMemory {
    /// The current answers as a preset-shaped dictionary.
    static func capture(profile: BrandProfile, renderSettings: RenderSettings?, pacing: EditPacing?,
                        defaults: UserDefaults = .standard) -> [String: JSONSetting] {
        var settings = AISettingsPreferences.wizard(defaults: defaults, profile: profile)
        if let renderSettings { settings["renderSettings"] = JSONSetting.dictionaryValue(renderSettings) }
        if let pacing { settings["pacing"] = JSONSetting.dictionaryValue(pacing) }
        return WizardPresetStore.presetFields(settings)
    }

    /// Write preset-shaped answers into the live defaults. Returns the render
    /// settings and pacing carried by the dictionary, which the view keeps as
    /// its run edits (they have no defaults key of their own).
    @discardableResult
    static func apply(_ settings: [String: JSONSetting], profileName: String,
                      defaults: UserDefaults = .standard) -> (renderSettings: RenderSettings?, pacing: EditPacing?) {
        AISettingsPreferences.write(WizardPresetStore.presetFields(settings), kind: .wizard,
                                    scopes: [.options, .prompts], profileName: profileName,
                                    defaults: defaults, recordSnapshot: false)
        return (settings["renderSettings"].flatMap { $0.decodeValue() },
                settings["pacing"].flatMap { $0.decodeValue() })
    }

    /// True when the stored answers changed. Writing an identical value would
    /// post `didChangeNotification` and re-run every listener for nothing.
    @discardableResult
    static func remember(profile: BrandProfile, renderSettings: RenderSettings?, pacing: EditPacing?,
                         defaults: UserDefaults = .standard) -> Bool {
        let captured = capture(profile: profile, renderSettings: renderSettings, pacing: pacing, defaults: defaults)
        return defaults.setIfChanged(AISettingsJSON.encode(captured),
                                     forKey: WizardPresetStore.answersKey(profileName: profile.profileName))
    }

    /// The profile's Full wizard answers without reading the live `wizard.*`
    /// keys, which hold whichever profile's answers the Full wizard last
    /// adopted: its remembered answers over the profile's defaults (render
    /// settings, pacing and its own caption choices; Dub off).
    static func answers(profile: BrandProfile, defaults: UserDefaults = .standard) -> [String: JSONSetting] {
        var options = WizardOptions()
        options.renderSettings = profile.defaultRenderSettings
        options.pacing = profile.defaultPacing
        var result = JSONSetting.dictionary(options)
        result.removeValue(forKey: "framing")
        let captions = WizardCaptionChoices.load(profileName: profile.profileName, defaults: defaults)
        result["captionPosition"] = captions.captionPosition.map(JSONSetting.string) ?? .null
        result["speakerCaptionPositions"] = captions.speakerCaptionPositions.map(JSONSetting.dictionaryValue) ?? .null
        result["captionStyleID"] = captions.captionStyleID.map(JSONSetting.string) ?? .null
        if let stored = AISettingsJSON.decode([String: JSONSetting].self,
                                              defaults.string(forKey: WizardPresetStore.answersKey(profileName: profile.profileName))) {
            result.merge(WizardOptions.normalizeSettings(stored)) { _, new in new }
        }
        return result
    }

    /// Nil when this profile has never been remembered: the live answers stand.
    @discardableResult
    static func restore(profileName: String, defaults: UserDefaults = .standard) -> (renderSettings: RenderSettings?, pacing: EditPacing?)? {
        guard let stored = AISettingsJSON.decode([String: JSONSetting].self,
                                                 defaults.string(forKey: WizardPresetStore.answersKey(profileName: profileName)))
        else { return nil }
        // The whole profile's answers: a dub it did not have (Dub off, or a
        // fixed list) must not stay on from the profile active before, which
        // a preset that leaves dub alone would rightly keep.
        if stored["dubLanguage"] == nil { defaults.removeObject(forKey: "wizard.dubLanguage") }
        if stored[WizardPresetBridge.dubLanguagesFromKey] == nil { defaults.removeObject(forKey: "wizard.dubLanguagesFrom") }
        // Spots and the headline design the profile never set are not kept from the one before.
        for field in AISettingsPreferences.placementFields where stored[field] == nil {
            if let key = AISettingsPreferences.wizardKeys[field] { defaults.removeObject(forKey: key) }
        }
        return apply(stored, profileName: profileName, defaults: defaults)
    }
}
