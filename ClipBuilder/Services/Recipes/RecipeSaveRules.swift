import Foundation

/// The Save as Recipe / Edit Recipe sheet's rules for the dub keys
/// (docs/Dub-Project-Languages-Plan.md): the dub language, its Express
/// copies, the list and where the languages come from are one row, set,
/// asked or left out together.
nonisolated enum RecipeSaveRules {
    /// Every key the one dub row stands for.
    static let dubKeys = RecipeDiff.dubSourceKeys

    /// The row that carries the dub languages: the list, else the one
    /// language; nil when the settings do not dub.
    static func dubRowKey(_ fields: [String: JSONSetting]) -> String? {
        guard RecipeDescription.dubLanguage(fields) != nil else { return nil }
        return fields["dubLanguages"] != nil ? "dubLanguages" : "dubLanguage"
    }

    /// The keys the list shows, one per control: while the settings dub,
    /// the dub keys show as the one dub row; otherwise "Dub languages" and
    /// its source, which mean nothing then, are not listed.
    static func listedKeys(_ keys: some Collection<String>, fields: [String: JSONSetting]) -> [String] {
        let row = dubRowKey(fields)
        let shown = keys.filter { key in
            guard dubKeys.contains(key) else { return true }
            if let row { return key == row }
            return key != "dubLanguages" && key != WizardPresetBridge.dubLanguagesFromKey
        }
        return RecipeFields.shownKeys(shown)
    }

    /// The keys a row's Set / Ask / Leave out choice applies to: a dub key
    /// takes every dub key present, anything else its choice group.
    static func linkedChoiceKeys(_ key: String, fields: [String: JSONSetting]) -> [String] {
        let group = dubKeys.contains(key) ? dubKeys : RecipeDiff.choiceGroup(key)
        return group.filter { $0 == key || fields[$0] != nil }
    }

    /// The fields Save as Recipe writes into `recipe` when replacing it:
    /// the run's, with what this wizard cannot show (Full-only settings from
    /// Express, an empty brief) kept as the recipe has it. The dub keys are
    /// never mixed: when the run names its dub, the recipe's source or list
    /// does not come back (a fixed run would otherwise turn into Project's
    /// languages, or keep a stale list).
    static func replacingFields(run: [String: JSONSetting], recipe: [String: JSONSetting]) -> [String: JSONSetting] {
        var next = run
        let runNamesDub = dubKeys.contains { run[$0] != nil }
        for (key, value) in recipe where next[key] == nil {
            if runNamesDub, dubKeys.contains(key) { continue }
            next[key] = value
        }
        return next
    }

    /// One choice for the whole dub row: every dub key present takes the
    /// row's choice, so the source is never left out apart from the languages.
    /// Replacing `recipe`, the row's choice is the one of a dub key the
    /// recipe sets (its list may be stored under another key than the run's).
    static func syncingDubChoices<Choice>(_ choices: [String: Choice], fields: [String: JSONSetting],
                                          recipe: [String: JSONSetting]? = nil) -> [String: Choice] {
        guard let row = dubRowKey(fields) else { return choices }
        let source = recipe.flatMap { stored in ([row] + dubKeys).first { stored[$0] != nil && choices[$0] != nil } } ?? row
        guard let choice = choices[source] else { return choices }
        var result = choices
        for key in dubKeys where fields[key] != nil { result[key] = choice }
        return result
    }
}
