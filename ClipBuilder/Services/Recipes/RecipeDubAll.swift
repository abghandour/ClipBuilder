import Foundation

/// Every recipe dubs into the project's languages, with lip sync
/// (docs/Dub-All-Recipes-Plan.md): Dub on, `dubLanguagesFrom` "project" and
/// Lip sync on, set (never asked, never left out). The spoken language of
/// the video is dropped at run time (`LanguageTarget.runDubLanguages`), so
/// the original is never dubbed or lip-synced.
nonisolated enum RecipeDubAll {
    /// Raise to run the pass again on every profile.
    static let version = 1

    /// The keys the pass sets: the dub row (`RecipeSaveRules.dubKeys`) and lip sync.
    static let keys = RecipeDiff.dubSourceKeys + ["lipSync"]

    /// The recipe already dubs into the project's languages with lip sync,
    /// all set: the pass leaves it alone.
    static func isApplied(_ settings: [String: JSONSetting], asks: [String]?) -> Bool {
        let asked = Set(asks ?? [])
        return settings["dub"] == .bool(true)
            && LanguageTarget.followsProject(settings[WizardPresetBridge.dubLanguagesFromKey]?.string)
            && settings["lipSync"] == .bool(true)
            // Dub on in the Full wizard's shape too: a blank language reads as off.
            && !(settings["dubLanguage"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !keys.contains { asked.contains($0) }
    }

    /// `settings` dubbing into the project's languages with lip sync. The
    /// languages it already names stay as the snapshot older builds dub
    /// into; with none, `snapshot` (the profile's list) is written.
    static func applying(_ settings: [String: JSONSetting], snapshot: [String]) -> [String: JSONSetting] {
        var result = settings
        let named = WizardPresetBridge.dubLanguages(settings["dubLanguages"])
            ?? LanguageTarget.cleaned([settings["dubLanguage"]?.string ?? ""]).nilIfEmpty
        let list = named ?? LanguageTarget.cleaned(snapshot).nilIfEmpty ?? [DubLanguageChoices.defaultLanguage]
        result["dub"] = .bool(true)
        result["dubLanguage"] = .string(list[0])
        result["miniDubLanguage"] = .string(list[0])
        result["dubLanguages"] = .array(list.map(JSONSetting.string))
        result[WizardPresetBridge.dubLanguagesFromKey] = .string(LanguageTarget.fromProject)
        result["lipSync"] = .bool(true)
        return result
    }

    /// A recipe that mutes the source sound (a music-only reel like Fighter
    /// Hype) has no speech to dub: every dub of it would fail with no
    /// translated speech in its audible clips, so the pass leaves Dub off.
    static func mutesSource(_ settings: [String: JSONSetting]) -> Bool {
        settings["muteSource"] == .bool(true)
    }

    /// One recipe after the pass: unchanged when it already has the settings
    /// or mutes its source; else the settings set, taken out of its asks,
    /// one version up and stamped.
    static func migrated(_ recipe: VideoRecipe, snapshot: [String], now: Date) -> VideoRecipe {
        guard !isApplied(recipe.settings, asks: recipe.asks), !mutesSource(recipe.settings) else { return recipe }
        var updated = recipe
        updated.settings = applying(recipe.settings, snapshot: snapshot)
        if let asks = recipe.asks {
            updated.asks = asks.filter { !keys.contains($0) }
        }
        updated.version += 1
        updated.updatedAt = now
        return updated
    }

    /// A team profile's pass may run: nothing open (join, adoption, no pull
    /// yet), and this Mac holds the team's editing defaults if it has any,
    /// so the dub engine is set on the team's, never on this Mac's.
    static func teamPassMayRun(blocked: Bool, hasEditing: Bool, teamHasEditing: Bool) -> Bool {
        !blocked && (hasEditing || !teamHasEditing)
    }

    /// The pass over a profile's recipes, and the ids it changed. With
    /// `teamVersions` (a team profile: each recipe's version in the team's
    /// document as this Mac last pulled it) only a recipe at the team's
    /// version is touched: one edited here and not uploaded yet, or one the
    /// team does not have, is left as it is, so the pass never writes over
    /// a teammate's newer copy or brings back one the team deleted.
    static func migrated(_ recipes: [VideoRecipe], snapshot: [String], now: Date,
                         teamVersions: [String: Int]? = nil) -> (recipes: [VideoRecipe], changed: [String]) {
        var changed: [String] = []
        let result = recipes.map { recipe in
            if let teamVersions, teamVersions[recipe.id] != recipe.version { return recipe }
            let updated = migrated(recipe, snapshot: snapshot, now: now)
            if updated != recipe { changed.append(recipe.id) }
            return updated
        }
        return (result, changed)
    }
}

private extension Array {
    var nilIfEmpty: [Element]? { isEmpty ? nil : self }
}

/// The app's dub defaults, set once on each Mac (docs/Dub-All-Recipes-Plan.md):
/// lip sync with Sync 3, dubs with Eleven v4 when the account offers it.
nonisolated enum DubDefaults {
    /// Raise to set the lip-sync model again on every Mac.
    static let version = 1
    /// Raise to choose the ElevenLabs model again on every Mac.
    static let elevenLabsVersion = 1
    static let elevenV4 = "eleven_v4"

    /// What this Mac knows of the ElevenLabs account.
    enum Account: Sendable, Equatable {
        /// No key saved: nothing is known yet.
        case noKey
        /// The keychain or the account could not be read now (offline, a
        /// timeout, a server error, a rejected key, a locked keychain):
        /// asked again later.
        case unavailable(String)
        /// The account's speech models; nil when it would not say (a key
        /// without the models permission), read as offering every model, as
        /// Settings' model picker does.
        case models(Set<String>?)
    }

    /// The account as a failed model list reads: a key without the models
    /// permission is a known answer (every model offered, as Settings reads
    /// it); anything else is not known now.
    static func account(after error: Error) -> Account {
        // 401 reads as a rejected key, 403 as a bad request; either says
        // "permission" when the key lacks the models one.
        if case ElevenLabsError.keyRejected(let message?) = error,
           message.localizedCaseInsensitiveContains("permission") {
            return .models(nil)
        }
        if case ElevenLabsError.badRequest(let message) = error,
           message.localizedCaseInsensitiveContains("permission") {
            return .models(nil)
        }
        return .unavailable((error as? ElevenLabsError)?.userMessage ?? error.localizedDescription)
    }

    /// The choice for this launch.
    struct Choice: Equatable {
        /// The model to save.
        var model: String
        /// Why it is not Eleven v4; nil when it is.
        var reason: String?
        /// The answer is known: stamp it so it is not asked again. False
        /// leaves the model as it is and asks on a later launch or key save.
        var settled: Bool
    }

    /// The ElevenLabs model to use, and why it stayed when it is not Eleven v4.
    static func elevenLabsModel(current: String, account: Account) -> Choice {
        switch account {
        case .noKey:
            return Choice(model: current, reason: "Dubs stay on \(current) for now: there is no ElevenLabs key on this Mac to check for Eleven v4. It is checked again when a key is saved.", settled: false)
        case .unavailable(let why):
            return Choice(model: current, reason: "Dubs stay on \(current) for now: the ElevenLabs account could not be read (\(why)). It is checked again on the next launch.", settled: false)
        case .models(let models):
            if models?.contains(elevenV4) == false {
                return Choice(model: current, reason: "Dubs stay on \(current): this ElevenLabs account does not offer Eleven v4.", settled: true)
            }
            return Choice(model: elevenV4, reason: nil, settled: true)
        }
    }

    /// What is saved once the account answered: Eleven v4 only while the
    /// model is still the one the check started from. A model the user
    /// picked in Settings while the check waited stays.
    static func modelToSave(choice: Choice, startedFrom: String, now: String) -> String? {
        guard choice.settled, now == startedFrom, choice.model != now else { return nil }
        return choice.model
    }
}
