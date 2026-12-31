import CoreFoundation
import Foundation

@MainActor enum AISettingsPreferences {
    static let snapshotKey = "wizard.aiRunOptions"
    static let sourceNameKey = "wizard.aiRunSourceName"

    static func clearWizardPaste(defaults: UserDefaults) {
        for key in [
            snapshotKey, sourceNameKey, "wizard.modelOverride", "wizard.selectedRunIDs",
            "wizard.limitToSelection", "wizard.sourcePeople", "wizard.favoritesOnly",
            "wizard.sourcesRestricted", "wizard.sourceSceneSelection", "wizard.sourceSceneIDs",
            "wizard.sourceVideoPaths", SceneStacks.levelKey,
        ] {
            defaults.removeObject(forKey: key)
        }
    }
    static let wizardKeys: [String: String] = [
        "aiInstructions": "wizard.aiInstructions", "formatPreset": "wizard.formatPreset",
        "tastePreset": "wizard.tastePreset",
        // No "captionLanguage": retired (`RecipeFields.retiredKeys`); a value
        // older builds left in "wizard.captionLanguage" is never read.
        "dubLanguage": "wizard.dubLanguage",
        "dubLanguagesFrom": "wizard.dubLanguagesFrom",
        "lipSync": "wizard.lipSync", "dubRoomSound": "wizard.dubRoomSound",
        "dubContext": "wizard.dubContext", "dubExpressive": "wizard.dubExpressive",
        "reelSpeed": "wizard.reelSpeed",
        "drawnPauses": "wizard.drawnPauses",
        "removeFillerWords": "wizard.removeFillerWords",
        "strikeHighlightStyle": "wizard.strikeHighlightStyle",
        "strikeHighlights": "wizard.strikeHighlights",
        "strikeImpactFreeze": "wizard.strikeImpactFreeze",
        "strikeSlowMotion": "wizard.strikeSlowMotion",
        "strikeFlash": "wizard.strikeFlash",
        "strikeStats": "wizard.strikeStats", "strikeUnits": "wizard.strikeUnits",
        "strikeSpeedCallouts": "wizard.strikeSpeedCallouts", "strikeGrapplingCard": "wizard.strikeGrapplingCard",
        "strikeRoundCard": "wizard.strikeRoundCard",
        "nameTags": "wizard.nameTags", "nameTagContent": "wizard.nameTagContent",
        "nameTagStyle": "wizard.nameTagStyle", "nameTagPosition": "wizard.nameTagPosition",
        "nameTagStyleID": "wizard.nameTagStyleID",
        "nameTagPlacement": "wizard.nameTagPlacement", "headlinePosition": "wizard.headlinePosition",
        "watermarkPosition": "wizard.watermarkPosition",
        "headlineOverlayTemplate": "wizard.headlineOverlayTemplate", "headlineStart": "wizard.headlineStart",
        "headlineDuration": "wizard.headlineDuration",
        "safe_area_only": "wizard.safeAreaOnly",
        "workflow": WizardDefaults.workflowKey,
        "musicTrack": "wizard.musicTrack", "overlayStyle": "wizard.overlayStyle",
        "overlayAnimation": "wizard.overlayAnimation", "overlayPlacement": "wizard.overlayPlacement",
        "pinnedOverlayTemplate": "wizard.pinnedOverlayTemplate", "framingCamera": "wizard.framingCamera",
        "highlightFraming": "wizard.highlightFraming", "interviewZoom": "wizard.interviewZoom", "interviewZoomMoves": "wizard.interviewZoomMoves",
        "interviewCuts": "wizard.interviewCuts", "interviewPunchIn": "wizard.interviewPunchIn", "useBRoll": "wizard.useBRoll",
        "brollInstructions": "wizard.brollInstructions",
        "podcastFraming": "wizard.podcastFraming", "critiqueLoop": "wizard.critiqueLoop",
        "critiqueTargetScore": "wizard.critiqueTargetScore", "critiqueMaxVersions": "wizard.critiqueMaxVersions",
        "favoritesOnly": "wizard.favoritesOnly",
        "modelOverride": "wizard.modelOverride", "stackLevel": SceneStacks.levelKey,
        "useFightResearch": "wizard.useFightResearch",
        "includeIntroBumper": "wizard.bumperIntro", "includeOutroBumper": "wizard.bumperOutro",
        "includeMiddleBumper": "wizard.bumperMiddle",
        "lookPreset": WizardExpressExtras.lookPresetKey, "transitionChoice": WizardExpressExtras.transitionChoiceKey,
        "lookIntensity": WizardExpressExtras.lookIntensityKey,
        "fixedOverlayEnabled": WizardExpressExtras.overlayEnabledKey,
        "fixedOverlayTemplate": WizardExpressExtras.overlayTemplateKey,
        "fixedOverlayStart": WizardExpressExtras.overlayStartKey,
        "fixedOverlayDuration": WizardExpressExtras.overlayDurationKey,
        "fixedOverlayTextsJoined": WizardExpressExtras.overlayTextsKey,
        "fixedOverlayPosition": WizardExpressExtras.overlayPositionKey,
        "fixedOverlayEdits": WizardExpressExtras.overlayEditsKey,
        "fixedOverlayAvoidOverlap": WizardExpressExtras.overlayAvoidOverlapKey,
        "avoidCaptions": "wizard.avoidCaptions", "avoidNameTags": "wizard.avoidNameTags",
        "avoidOverlays": "wizard.avoidOverlays", "avoidTitle": "wizard.avoidTitle", "avoidStats": "wizard.avoidStats",
        "avoidToleranceSeconds": "wizard.avoidToleranceSeconds",
        // Stored for the Talking Head recipe; the run reads them in a later phase.
        "trimEdges": "wizard.trimEdges", "overlayTextLanguage": "wizard.overlayTextLanguage",
        "framing": WizardExpressExtras.framingKey,
        "watermarkOverlayTemplate": WizardExpressExtras.watermarkOverlayKey,
        "watermarkOpacity": WizardExpressExtras.watermarkOpacityKey,
        "introBumperLibraryPath": WizardExpressExtras.introBumperKey,
        "outroBumperLibraryPath": WizardExpressExtras.outroBumperKey,
        "outputMode": "wizard.outputMode",
    ]
    static let analysisKeys: [String: String] = [
        "instructions": "analysis.instructions", "sampleInterval": "analysis.sampleInterval",
        "smartSampling": "analysis.smartSampling",
        "includeTranscript": "analysis.includeTranscript",
        "autoZoomUnframed": "analysis.autoZoomUnframed", "detectPeople": "analysis.detectPeople",
        "language": "analysis.language",
        "provider": "analysis.provider", "model": "analysis.model",
    ]
    /// What the Full wizard holds after `write(_:)` of `fields`, without
    /// writing: keys it never stores keep the live value, and choices it keeps
    /// as one menu (brand elements, audio, on-screen text) come back as that
    /// menu reads them. Recipes compare and update through this.
    nonisolated static func wizardHeld(_ fields: [String: JSONSetting], current: [String: JSONSetting],
                                       pasted: Bool, lipSyncKey: () -> Bool?) -> [String: JSONSetting] {
        var held = fields
        for copies in WizardPresetBridge.expressMirrors.values {
            for copy in copies { held[copy] = current[copy] }
        }
        // With Dub off the wizard reads no list back (see `wizard`).
        if held["dubLanguages"] != nil, (held["dubLanguage"]?.string ?? "").isEmpty, held["dubLanguage"] != nil {
            held["dubLanguages"] = .null
        }
        // Nor where the list comes from.
        if held["dubLanguagesFrom"] != nil, (held["dubLanguage"]?.string ?? "").isEmpty, held["dubLanguage"] != nil {
            held["dubLanguagesFrom"] = .null
        }
        held["allowedTransitions"] = current["allowedTransitions"]
        for key in ["fixedOverlayDuration", "targetDurationSeconds"] {
            if let length = held[key]?.number, length <= 0 { held[key] = .null }
        }
        if let speed = held["reelSpeed"]?.number { held["reelSpeed"] = ReelSpeed.valid(speed).map(JSONSetting.number) ?? .null }
        // Read the keychain only when a recipe asks for lip sync.
        if held["lipSync"] == .bool(true), lipSyncKey() == false { held["lipSync"] = .bool(false) }
        if !pasted, let watermark = held["includeWatermark"]?.bool {
            let headline = held["includeHeadline"]?.bool ?? watermark
            let outro = held["includeOutro"]?.bool ?? watermark
            let mode: WizardBrandingMode = !watermark ? .none : (headline && outro ? .standard : .minimal)
            held["includeWatermark"] = .bool(mode.includeWatermark)
            held["includeHeadline"] = .bool(mode.includeHeadline)
            held["includeOutro"] = .bool(mode.includeOutro)
        }
        if held["useMusic"] != nil || held["muteSource"] != nil {
            let music = held["useMusic"] == .bool(true)
            held["useMusic"] = .bool(music)
            held["muteSource"] = .bool(music && held["muteSource"] == .bool(true))
        }
        let captions = held["addCaptions"], headlines = held["enableTextOverlays"]
        if captions != nil || headlines != nil {
            let automatic = captions?.bool == nil && headlines?.bool == nil
            held["addCaptions"] = automatic ? .null : .bool(captions == .bool(true))
            held["enableTextOverlays"] = automatic ? .null : .bool(headlines == .bool(true))
        }
        return held
    }

    /// Spots and the headline design, unset unless chosen: written as null
    /// when unset (`wizard`) and cleared when a profile's answers lack them.
    static let placementFields = ["headlinePosition", "watermarkPosition", "nameTagPlacement",
                                  "headlineOverlayTemplate", "headlineStart", "headlineDuration"]

    static func wizard(defaults: UserDefaults, profile: BrandProfile) -> [String: JSONSetting] {
        WizardDefaults.migrateLegacy(defaults: defaults)
        var options = WizardOptions()
        options.renderSettings = profile.defaultRenderSettings
        options.pacing = profile.defaultPacing
        options.dubLanguage = profile.editing?.footage.dubLanguage
        var result = JSONSetting.dictionary(options)
        result.removeValue(forKey: "framing")
        if let saved = AISettingsJSON.decode(
            [String: JSONSetting].self, defaults.string(forKey: snapshotKey))
        {
            result.merge(WizardOptions.normalizeSettings(saved)) { _, new in new }
        }
        for (field, key) in wizardKeys {
            if let value = defaults.object(forKey: key) { result[field] = setting(value) }
        }
        // Normal speed is stored as no value: a pasted run's speed must not
        // come back, and a recipe saved at Normal says so.
        if defaults.object(forKey: "wizard.reelSpeed") == nil { result["reelSpeed"] = .null }
        // Unset is an answer for these: a snapshot or recipe that carries
        // the null clears what another profile or recipe left behind.
        for field in placementFields where result[field] == nil { result[field] = .null }
        // Whole video is stored as 0; everywhere else it is no length (null).
        if let duration = result["fixedOverlayDuration"]?.number, duration <= 0 { result["fixedOverlayDuration"] = .null }
        // The Full wizard keeps its dub languages as a JSON list, used only
        // while Dub is on and the list still holds the language (as Generate
        // reads it); with Dub off a leftover list is not an answer.
        let storedLanguages = defaults.string(forKey: WizardDubLanguagesStorage.key)
        let languages = WizardDubLanguagesStorage.resolved(json: storedLanguages, single: result["dubLanguage"]?.string ?? "")
        if WizardDubLanguagesStorage.decode(storedLanguages) != nil, !languages.isEmpty {
            result["dubLanguages"] = .array(languages.map(JSONSetting.string))
        } else if result["dubLanguages"] != nil {
            result["dubLanguages"] = .null
        }
        // "project" counts only while Dub is on; otherwise a fixed list (null).
        if (result["dubLanguage"]?.string ?? "").isEmpty || !LanguageTarget.followsProject(result["dubLanguagesFrom"]?.string) {
            result["dubLanguagesFrom"] = nil
        }
        if let selected = defaults.string(forKey: "wizard.safeAreaPlatforms") {
            let platforms = selected.split(separator: ",").map(String.init)
            result["safe_area_platforms"] = platforms.isEmpty ? .null : .array(platforms.map(JSONSetting.string))
        }
        let captionChoices = WizardCaptionChoices.load(profileName: profile.profileName, defaults: defaults)
        result["captionPosition"] = captionChoices.captionPosition.map(JSONSetting.string) ?? .null
        result["speakerCaptionPositions"] = captionChoices.speakerCaptionPositions.map(JSONSetting.dictionaryValue) ?? .null
        result["captionStyleID"] = captionChoices.captionStyleID.map(JSONSetting.string) ?? .null
        if CropRecipe.Kind(rawValue: result["highlightFraming"]?.string ?? "") == nil {
            result["highlightFraming"] = .null
        }
        if result["allowedTransitions"] == nil {
            result["allowedTransitions"] =
                WizardDefaults.allowedTransitions(defaults: defaults).map {
                    .array($0.map(JSONSetting.string))
                } ?? .null
        }
        let layout =
            WizardLayoutMode(rawValue: defaults.string(forKey: WizardDefaults.layoutModeKey) ?? "")
            ?? .automatic
        result["screenCropLayouts"] = .array(
            WizardDefaults.screenCropLayouts(for: layout, defaults: defaults).map(
                JSONSetting.string))
        let branding = WizardDefaults.brandingOverride(defaults: defaults).resolved(
            defaults: defaults)
        for (key, enabled) in [
            ("includeWatermark", branding.includeWatermark),
            ("includeHeadline", branding.includeHeadline), ("includeOutro", branding.includeOutro),
        ] {
            if defaults.string(forKey: snapshotKey) == nil { result[key] = .bool(enabled) }
        }
        let duration = WizardDefaults.durationModeKey
        if let mode = defaults.string(forKey: duration) {
            let choice = WizardDurationMode(rawValue: mode) ?? .automatic
            result["targetDurationSeconds"] =
                (choice.duration
                ?? (choice == .custom
                    ? defaults.integer(forKey: WizardDefaults.customDurationKey) : nil))
                .map { .number(Double($0)) } ?? .null
        }
        // write(_:) stores captions and headlines as one text mode; read them
        // back from it, or a remembered answer set switches captions off.
        switch WizardDefaults.textMode(defaults: defaults) {
        case .captions: result["addCaptions"] = .bool(true); result["enableTextOverlays"] = .bool(false)
        case .headlines: result["addCaptions"] = .bool(false); result["enableTextOverlays"] = .bool(true)
        case .both: result["addCaptions"] = .bool(true); result["enableTextOverlays"] = .bool(true)
        case .none: result["addCaptions"] = .bool(false); result["enableTextOverlays"] = .bool(false)
        case .automatic:
            // Automatic is neither on nor off: both null, which write(_:)
            // stores back as Automatic. The run reads the text mode, not a
            // pasted run's flags, so these win over the pasted ones.
            result["addCaptions"] = .null
            result["enableTextOverlays"] = .null
        }
        let audio = WizardDefaults.audioMode(defaults: defaults)
        result["useMusic"] = .bool(audio.useMusic)
        result["muteSource"] = .bool(audio.muteSource)
        result["selectedRunIDs"] = .array(
            (defaults.string(forKey: "wizard.selectedRunIDs") ?? "").split(separator: ",")
                .compactMap {
                    Double($0).map(JSONSetting.number)
                })
        result["sourcePeople"] = .array(
            (defaults.string(forKey: "wizard.sourcePeople") ?? "").split(separator: ",").map {
                .string(String($0))
            })
        let framing = WizardPresetBridge.miniSettings(from: result).framing
        result["framing"] = JSONSetting.dictionaryValue(framing)
        for key in legacyFramingKeys { result.removeValue(forKey: key) }
        return result
    }
    static func analysis(defaults: UserDefaults) -> [String: JSONSetting] {
        var result = JSONSetting.dictionary(AnalysisRunSettings())
        for (field, key) in analysisKeys {
            if let value = defaults.object(forKey: key) { result[field] = setting(value) }
        }
        result["breakdownTags"] = .array(
            (defaults.string(forKey: "analysis.breakdownTags") ?? "").split(separator: ",").map {
                .string(String($0))
            })
        return result
    }
    private static func setting(_ value: Any) -> JSONSetting {
        if let value = value as? String { return .string(value) }
        if let value = value as? NSNumber {
            return CFGetTypeID(value) == CFBooleanGetTypeID()
                ? .bool(value.boolValue) : .number(value.doubleValue)
        }
        return .null
    }
    private static let legacyFramingKeys: Set<String> = ["cameraFocus", "highlightFraming", "podcastFraming",
        "interviewZoom", "interviewZoomMoves", "interviewCuts", "interviewPunchIn", "framingCamera"]

    static func write(
        _ result: [String: JSONSetting], kind: AISettingsEnvelope.Kind,
        scopes: Set<AISettingsScope> = Set(AISettingsScope.allCases),
        sourceName: String = "another run", profileName: String? = nil, defaults: UserDefaults,
        recordSnapshot: Bool = true,
        lipSyncKey: () -> Bool? = { LipSyncService.keyState }
    ) {
        var result = kind == .wizard ? WizardOptions.normalizeSettings(result) : result
        if kind == .wizard, scopes.contains(.options) {
            if let framing: Framing = result["framing"]?.decodeValue() {
                result["framing"] = .string(framing.joined)
            } else if result["framing"] == nil,
                      ["podcastFraming", "highlightFraming", "interviewZoom", "interviewZoomMoves", "interviewCuts", "interviewPunchIn", "framingCamera"].contains(where: { result[$0] != nil }) {
                // Loading an old preset replaces a previous run's migrated preference.
                result["framing"] = .string(WizardPresetBridge.miniSettings(from: result).framing.joined)
            }
        }
        if kind == .wizard {
            for key in legacyFramingKeys { result.removeValue(forKey: key) }
        }
        let mapping = kind == .wizard ? wizardKeys.filter { !Self.legacyFramingKeys.contains($0.key) } : analysisKeys
        let allowed = scopes.reduce(into: Set<String>()) {
            $0.formUnion(AISettingsEnvelope.keys($1, kind: kind))
        }
        if kind == .wizard, let profileName, scopes.contains(.options) {
            var choices = WizardCaptionChoices.load(profileName: profileName, defaults: defaults)
            if let value = result["captionPosition"] { choices.captionPosition = value.string }
            if let value = result["speakerCaptionPositions"] { choices.speakerCaptionPositions = value.decodeValue() }
            if let value = result["captionStyleID"] { choices.captionStyleID = value.string }
            choices.save(profileName: profileName, defaults: defaults)
        }
        for (field, key) in mapping where allowed.contains(field) {
            guard let value = result[field] else { continue }
            if key == "wizard.strikeImpactFreeze" {
                if case .null = value {
                    defaults.removeObject(forKey: key)
                } else {
                    StrikePausePreference.setActive(value.number ?? 0, defaults: defaults)
                }
                continue
            }
            switch value {
            case .null: defaults.removeObject(forKey: key)
            case .bool(let v): defaults.set(v, forKey: key)
            case .number(let v): defaults.set(v, forKey: key)
            case .string(let v): defaults.set(v, forKey: key)
            default: break
            }
        }
        // Paid: a preset that does not ask for lip sync turns it off, never leaves it as it was.
        // Nor how its dubs sound or how fast it plays, which another profile or preset may have set.
        for field in ["lipSync", "dubRoomSound", "dubContext", "dubExpressive", "reelSpeed"]
        where kind == .wizard && allowed.contains(field) && result[field] == nil {
            defaults.removeObject(forKey: "wizard." + field)
        }
        // A preset asking for it while no key is saved is stored off too: the
        // toggle shows off then, and a key added later must not switch it on.
        if kind == .wizard, allowed.contains("lipSync"), case .bool(true)? = result["lipSync"], lipSyncKey() == false {
            defaults.set(false, forKey: "wizard.lipSync")
        }
        func list(_ key: String) -> String {
            guard case .array(let values) = result[key] else { return "" }
            return values.compactMap { $0.string ?? $0.number.map { String(Int64($0)) } }.joined(
                separator: ",")
        }
        if kind == .analysis {
            guard scopes.contains(.options) else { return }
            defaults.set(list("breakdownTags"), forKey: "analysis.breakdownTags")
            defaults.set(!list("breakdownTags").isEmpty, forKey: "analysis.autoBreakdown")
        } else {
            if recordSnapshot {
                defaults.set(AISettingsJSON.encode(result), forKey: snapshotKey)
                defaults.set(sourceName, forKey: sourceNameKey)
            } else if scopes.contains(.options), let watermark = result["includeWatermark"]?.bool {
                // Without a snapshot the brand elements come from the override
                // key, so derive it from the three flags the dictionary carries.
                let headline = result["includeHeadline"]?.bool ?? watermark
                let outro = result["includeOutro"]?.bool ?? watermark
                let override: WizardBrandingOverride = !watermark ? .none : (headline && outro ? .standard : .minimal)
                defaults.set(override.rawValue, forKey: WizardDefaults.brandingOverrideKey)
            }
            if scopes.contains(.options) {
                switch result["dubLanguages"] {
                case .array(let values)?:
                    defaults.set(WizardDubLanguagesStorage.encode(values.compactMap(\.string)), forKey: WizardDubLanguagesStorage.key)
                case .null?: defaults.removeObject(forKey: WizardDubLanguagesStorage.key)
                default:
                    // An older recipe names one language (or Dub off) without
                    // a list: the saved list must not add languages to it.
                    if result["dubLanguage"] != nil { defaults.removeObject(forKey: WizardDubLanguagesStorage.key) }
                }
                // Languages named without saying where from are a fixed list.
                if result["dubLanguagesFrom"] == nil, result["dubLanguage"] != nil || result["dubLanguages"] != nil {
                    defaults.removeObject(forKey: "wizard.dubLanguagesFrom")
                }
                if result["safe_area_platforms"] != nil {
                    defaults.set(list("safe_area_platforms"), forKey: "wizard.safeAreaPlatforms")
                }
                if result["workflow"]?.string == nil {
                    defaults.set(WizardWorkflow.automatic.rawValue, forKey: WizardDefaults.workflowKey)
                }
                defaults.set(true, forKey: WizardCameraFocus.migrationKey)
                let recipe = ReelRecipe.recipe(id: defaults.string(forKey: "wizard.formatPreset") ?? "custom") ?? .custom
                let outcome = WizardFormPlan.outcome(recipe: recipe, critiqueLoop: defaults.bool(forKey: "wizard.critiqueLoop"))
                defaults.set(outcome.rawValue, forKey: "wizard.outcome")
            }
            if scopes.contains(.sources) {
                defaults.set(list("selectedRunIDs"), forKey: "wizard.selectedRunIDs")
                defaults.set(!list("selectedRunIDs").isEmpty, forKey: "wizard.limitToSelection")
                defaults.set(list("sourcePeople"), forKey: "wizard.sourcePeople")
            }
            guard scopes.contains(.options) else { return }
            // A pasted value outside any sane length (or not finite) must not trap Int().
            if let seconds = result["targetDurationSeconds"]?.number, seconds.isFinite,
               seconds > 0, seconds <= 24 * 3600 {
                defaults.set("custom", forKey: WizardDefaults.durationModeKey)
                defaults.set(Int(seconds), forKey: WizardDefaults.customDurationKey)
            } else {
                defaults.set("automatic", forKey: WizardDefaults.durationModeKey)
            }
            let useMusic = result["useMusic"] == .bool(true)
            let mute = result["muteSource"] == .bool(true)
            defaults.set(
                useMusic ? (mute ? "music" : "mix") : "original",
                forKey: WizardDefaults.audioModeKey)
            // Neither key: the text mode is left as it is. No on or off in
            // either (null or missing): Automatic. Otherwise null reads as off.
            let captionsKey = result["addCaptions"], headlinesKey = result["enableTextOverlays"]
            if captionsKey == nil, headlinesKey == nil {
            } else if captionsKey?.bool == nil, headlinesKey?.bool == nil {
                defaults.set(WizardTextMode.automatic.rawValue, forKey: WizardDefaults.textModeKey)
            } else {
                let captions = result["addCaptions"] == .bool(true)
                let headlines = result["enableTextOverlays"] == .bool(true)
                defaults.set(
                    captions ? (headlines ? "both" : "captions") : (headlines ? "headlines" : "none"),
                    forKey: WizardDefaults.textModeKey)
            }
            defaults.set(list("screenCropLayouts"), forKey: WizardDefaults.selectedLayoutsKey)
            defaults.set(
                list("screenCropLayouts").isEmpty ? "singleScene" : "selected",
                forKey: WizardDefaults.layoutModeKey)
        }
    }
}
