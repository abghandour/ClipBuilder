import Foundation

/// A recipe's settings as the `WizardOptions` a snapshot renders with: the
/// profile's defaults with the recipe laid over them. A field whose stored
/// shape no longer decodes is skipped, so one stale value never blanks a poster.
nonisolated enum RecipeOptions {
    static func options(_ settings: [String: JSONSetting], profile: BrandProfile) -> WizardOptions {
        var base = WizardOptions()
        base.renderSettings = profile.defaultRenderSettings
        base.pacing = profile.defaultPacing
        let settings = optionShaped(settings)
        var merged = JSONSetting.dictionary(base)
        for (key, value) in settings { merged[key] = value }
        if let options = decode(merged) { return options }
        var accepted = JSONSetting.dictionary(base)
        for (key, value) in settings.sorted(by: { $0.key < $1.key }) {
            var trial = accepted
            trial[key] = value
            if decode(trial) != nil { accepted = trial }
        }
        return decode(accepted) ?? base
    }

    /// The wizard stores some answers in a shape `WizardOptions` does not
    /// decode: framing and overlay edits as joined JSON text, the overlay's
    /// on/off and texts as their own keys. Turn them into the options' shape.
    static func optionShaped(_ settings: [String: JSONSetting]) -> [String: JSONSetting] {
        var result = settings
        if let text = settings["framing"]?.string {
            result["framing"] = Framing.split(text).map { JSONSetting.dictionaryValue($0) }
        }
        if let text = settings["fixedOverlayEdits"]?.string {
            result["fixedOverlayEdits"] = JSONSetting.dictionaryValue(OverlayEdits.split(text))
        }
        // Null, not removed: laid over other options, off must clear them.
        if settings["fixedOverlayEnabled"]?.bool == false {
            result["fixedOverlayTemplate"] = .null
        }
        if let joined = settings["fixedOverlayTextsJoined"] {
            let texts = WizardExpressExtras.splitTexts(joined.string)
            result["fixedOverlayTexts"] = texts.isEmpty ? .null : .array(texts.map(JSONSetting.string))
        }
        // Dub off (Express's switch or no language): a leftover language
        // list must not read as dubbing on in `dubbedRun`.
        if settings["dub"]?.bool == false || settings["dubLanguage"]?.string?.isEmpty == true
            || settings["dubLanguage"] == .null {
            result["dubLanguage"] = .null
            result["dubLanguages"] = .null
            result[WizardPresetBridge.dubLanguagesFromKey] = .null
        }
        // Whole video: 0 in the Full wizard, nil in the options.
        if let duration = settings["fixedOverlayDuration"]?.number, duration <= 0 {
            result["fixedOverlayDuration"] = .null
        }
        result["fixedOverlayEnabled"] = nil
        result["fixedOverlayTextsJoined"] = nil
        return result
    }

    static func decode(_ fields: [String: JSONSetting]) -> WizardOptions? {
        AISettingsJSON.decode(WizardOptions.self, AISettingsJSON.encode(JSONSetting.object(fields)))
    }
}

/// The disk-cache identity of one snapshot: the recipe's id, version and
/// settings, the moment, and the source file as it is on disk now (size and
/// modification date, read with `attributesOfItem`, which never caches).
nonisolated enum RecipeSnapshotKey {
    /// What the drawing itself looks like. Raise it when snapshots are drawn
    /// differently, so JPEGs an earlier build cached are not shown again.
    /// 2: captions are the original's spoken language, never a dub's
    /// (docs/Dub-All-Recipes-Plan.md, Captions follow the spoken language).
    static let renderRevision = 2

    static func make(recipe: VideoRecipe, moment: RecipeMoment, path: String, profileStamp: String = "",
                     attributes: (URL) -> [FileAttributeKey: Any]? = { try? FileManager.default.attributesOfItem(atPath: $0.path) }) -> String {
        let info = attributes(URL(fileURLWithPath: path))
        let size = (info?[.size] as? NSNumber)?.int64Value ?? -1
        let modified = (info?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let settings = (try? encoder.encode(JSONSetting.object(recipe.settings))).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let parts = [recipe.id, "v\(recipe.version)", settings, moment.role, String(format: "%.2f", moment.time),
                     path, "\(size)", String(format: "%.0f", modified), profileStamp, "r\(renderRevision)"]
        return stableHash(parts.joined(separator: "|"))
    }

    /// FNV-1a, 64-bit: stable across launches, unlike `Hasher`.
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
