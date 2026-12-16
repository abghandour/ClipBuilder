import Foundation

/// Live settings against a recipe: the "Changes from the recipe" rows.
/// Only settings the recipe sets are compared; asked fields are expected
/// to vary and never count as a change.
nonisolated enum RecipeDiff {
    struct Row: Sendable, Equatable, Identifiable {
        /// The flattened key ("renderSettings.preset", "addCaptions").
        var key: String
        var label: String
        var tab: WizardSettingsTab
        var recipe: JSONSetting?
        var current: JSONSetting?

        var id: String { key }
    }

    static func rows(recipe: VideoRecipe, current: [String: JSONSetting]) -> [Row] {
        var wanted = RecipeFields.flattened(VideoRecipes.recipeFields(recipe.settings))
        let live = RecipeFields.flattened(current)
        dubSourceCompared(&wanted, live: live)
        let asked = recipe.askedKeys
        var rows: [Row] = []
        var changed = wanted.filter { key, value in
            !asked.contains(key) && !asked.contains(topKey(key)) && !same(value, live[key])
        }
        // A changed Format or Quality row carries its custom size or CRF.
        for (field, extras) in companions where changed["renderSettings.\(field)"] != nil {
            for extra in extras { changed["renderSettings.\(extra)"] = nil }
        }
        for key in RecipeFields.shownKeys(changed.keys) {
            guard let value = changed[key] else { continue }
            let now = live[key]
            let field = RecipeFields.field(key)
            rows.append(Row(key: key, label: field.label, tab: field.tab, recipe: value, current: now))
        }
        let order = WizardSettingsTab.allCases
        return rows.sorted {
            let lhs = order.firstIndex(of: $0.tab) ?? 0, rhs = order.firstIndex(of: $1.tab) ?? 0
            return lhs == rhs ? $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending : lhs < rhs
        }
    }

    /// Whether a settings dictionary dubs: a language, and Express's switch not off.
    static func dubOn(_ settings: [String: JSONSetting]) -> Bool {
        guard settings["dub"]?.bool != false else { return false }
        let language = settings["dubLanguage"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !language.isEmpty || WizardPresetBridge.dubLanguages(settings["dubLanguages"]) != nil
    }

    /// Where the dub languages come from is compared only while both sides
    /// dub (Dub on or off is its own row), and a recipe that names languages
    /// without it has a fixed list. While either side reads the project's
    /// languages, the stored list and language are a snapshot of some
    /// project's, so they are not compared.
    static func dubSourceCompared(_ wanted: inout [String: JSONSetting], live: [String: JSONSetting]) {
        let key = WizardPresetBridge.dubLanguagesFromKey
        guard dubOn(wanted), dubOn(live) else {
            wanted[key] = nil
            return
        }
        if wanted[key] == nil { wanted[key] = .null }
        if LanguageTarget.followsProject(wanted[key]?.string) || LanguageTarget.followsProject(live[key]?.string) {
            for snapshot in dubSnapshotKeys { wanted[snapshot] = nil }
        }
    }

    /// The stored languages that are only a snapshot while a dub follows the project.
    static let dubSnapshotKeys = ["dubLanguages", "dubLanguage", "miniDubLanguage"]

    /// Every key the "Dub languages from" row stands for: the source and
    /// the languages it decides (the list, the language and its Express copies).
    static let dubSourceKeys = [WizardPresetBridge.dubLanguagesFromKey, "dubLanguages"] + choiceGroup("dubLanguage")

    /// Loading `incoming` over `current`: every setting it would replace, and
    /// those of them set by hand, meaning they differ from `baseline` (the
    /// recipe in use laid over the defaults, or the defaults alone). With no
    /// baseline every replaced setting counts as set by hand.
    static func loading(_ incoming: VideoRecipe, over current: [String: JSONSetting],
                        baseline: [String: JSONSetting]?) -> (replaced: [Row], byHand: [Row]) {
        let replaced = rows(recipe: incoming, current: current)
        guard let baseline else { return (replaced, replaced) }
        let base = RecipeFields.flattened(baseline), live = RecipeFields.flattened(current)
        // A row stands for its whole control: a custom size or CRF under
        // Format or Quality, and the linked keys of one choice, count too.
        func keys(_ key: String) -> [String] {
            // The source row hides the languages; a language set by hand still counts.
            if key == WizardPresetBridge.dubLanguagesFromKey { return dubSourceKeys }
            var all = choiceGroup(key)
            if key.hasPrefix("renderSettings."), let extras = companions[String(key.dropFirst("renderSettings.".count))] {
                all += extras.map { "renderSettings.\($0)" }
            }
            return all
        }
        return (replaced, replaced.filter { row in keys(row.key).contains { !same(base[$0] ?? .null, live[$0]) } })
    }

    /// A null in the recipe means "the default": a missing live key matches it.
    static func same(_ recipe: JSONSetting, _ current: JSONSetting?) -> Bool {
        if recipe == current { return true }
        if recipe == .null, current == nil { return true }
        if case .number(let a) = recipe, case .number(let b)? = current { return abs(a - b) < 0.0001 }
        // Empty text and an unset value read the same in every control.
        let unset: (JSONSetting?) -> Bool = { $0 == nil || $0 == .null || $0 == .string("") }
        if unset(recipe), unset(current) { return true }
        return false
    }

    /// Two recipes side by side: every setting either one sets, asked or not.
    static func comparing(_ left: VideoRecipe, _ right: VideoRecipe) -> [Row] {
        var lhs = RecipeFields.flattened(left.settings), rhs = RecipeFields.flattened(right.settings)
        // As against live settings: while either dubs into the project's
        // languages, the stored languages are snapshots, not a difference.
        let fromKey = WizardPresetBridge.dubLanguagesFromKey
        if dubOn(lhs), dubOn(rhs),
           LanguageTarget.followsProject(lhs[fromKey]?.string) || LanguageTarget.followsProject(rhs[fromKey]?.string) {
            for key in dubSnapshotKeys {
                lhs[key] = nil
                rhs[key] = nil
            }
            // A side that names languages without a source has a fixed
            // list: the row reads "Fixed list", not "Not set".
            if lhs[fromKey] == nil { lhs[fromKey] = .null }
            if rhs[fromKey] == nil { rhs[fromKey] = .null }
        }
        var rows: [Row] = []
        for key in RecipeFields.shownKeys(Set(lhs.keys).union(rhs.keys).filter { !same(lhs[$0] ?? .null, rhs[$0]) }) {
            let field = RecipeFields.field(key)
            rows.append(Row(key: key, label: field.label, tab: field.tab, recipe: lhs[key], current: rhs[key]))
        }
        let order = WizardSettingsTab.allCases
        return rows.sorted {
            let a = order.firstIndex(of: $0.tab) ?? 0, b = order.firstIndex(of: $1.tab) ?? 0
            return a == b ? $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending : a < b
        }
    }

    /// Render fields that come with a Custom format or quality.
    static let companions = ["preset": ["customWidth", "customHeight"], "quality": ["customCRF"]]

    static func topKey(_ key: String) -> String {
        key.split(separator: ".").first.map(String.init) ?? key
    }

    /// The live settings with one changed row put back to the recipe's value.
    /// Keys that make one choice together: captions and headlines are the
    /// Full wizard's single on-screen text mode.
    /// The same holds for branding (one Brand elements menu) and audio (one
    /// Audio menu): each group is a single control in the Full wizard.
    static let linkedGroups: [[String]] = [
        ["addCaptions", "enableTextOverlays"],
        ["includeWatermark", "includeHeadline", "includeOutro"],
        ["useMusic", "muteSource"],
    ]

    static let linkedKeys: [String: [String]] = {
        var keys: [String: [String]] = [:]
        for group in linkedGroups {
            for key in group { keys[key] = group.filter { $0 != key } }
        }
        return keys
    }()

    /// Keys set, asked or left out together: a linked group, or a Full key
    /// with the Express copies of it.
    static func choiceGroup(_ key: String) -> [String] {
        if let linked = linkedKeys[key] { return [key] + linked }
        for (full, copies) in WizardPresetBridge.expressMirrors where full == key || copies.contains(key) {
            return [full] + copies
        }
        return [key]
    }

    /// `recipe` supplies the Express copies of a Full key, so putting one
    /// back keeps the copies the recipe stores instead of clearing them.
    static func reverting(_ row: Row, in current: [String: JSONSetting], recipe: VideoRecipe? = nil) -> [String: JSONSetting] {
        var result = current
        let parts = row.key.split(separator: ".", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            var object: [String: JSONSetting] = [:]
            if case .object(let fields)? = result[parts[0]] { object = fields }
            object[parts[1]] = row.recipe
            // Back to Custom brings the recipe's custom size or CRF with it.
            if case .object(let stored)? = recipe?.settings[parts[0]] {
                for companion in companions[parts[1]] ?? [] where stored[companion] != nil { object[companion] = stored[companion] }
            }
            result[parts[0]] = .object(object)
        } else {
            // One control's keys go back together: a linked menu, or a Full
            // answer and its Express copies, whichever of them the row shows.
            var overrides = [row.key: RecipeFields.storedShape(row.key, recipe?.settings[row.key] ?? row.recipe ?? .null)]
            for other in choiceGroup(row.key) where other != row.key && !(recipe?.askedKeys.contains(other) ?? false) {
                if let value = recipe?.settings[other] { overrides[other] = value }
            }
            // Where the dub languages come from and the languages go back
            // together: the source brings the recipe's languages, and a
            // language or list brings the recipe's source (none: a fixed list).
            let fromKey = WizardPresetBridge.dubLanguagesFromKey
            let askedKeys = recipe?.askedKeys ?? []
            if overrides[fromKey] != nil {
                for key in ["dubLanguages"] + choiceGroup("dubLanguage") where overrides[key] == nil && !askedKeys.contains(key) {
                    if let value = recipe?.settings[key] { overrides[key] = value }
                }
            } else if let recipe, !askedKeys.contains(fromKey),
                      WizardPresetBridge.dubLanguageKeys.contains(where: { overrides[$0] != nil }) {
                overrides[fromKey] = recipe.settings[fromKey] ?? .null
            }
            // Putting the dub language back brings the recipe's list with it
            // instead of dropping the live list as stale.
            for (full, list) in WizardPresetBridge.staleLists where overrides[full] != nil && overrides[list] == nil {
                if let value = recipe?.settings[list], !(recipe?.askedKeys.contains(list) ?? false) { overrides[list] = value }
            }
            // Putting the list back alone, while the live language is not in
            // it, brings a language from it too: the recipe's when it is in
            // the list, else the list's first. Otherwise the list reads as
            // stale against the live language and the revert does nothing.
            for (full, list) in WizardPresetBridge.staleLists where overrides[list] != nil && overrides[full] == nil {
                guard let codes = WizardPresetBridge.dubLanguages(overrides[list]) else { continue }
                func listed(_ value: JSONSetting?) -> Bool {
                    guard let code = value?.string else { return false }
                    return codes.contains { $0.caseInsensitiveCompare(code.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }
                }
                guard !listed(current[full]) else { continue }
                let asked = recipe?.askedKeys ?? []
                if let value = recipe?.settings[full], !asked.contains(full), listed(value) {
                    overrides[full] = value
                    for other in choiceGroup(full) where other != full && overrides[other] == nil && !asked.contains(other) {
                        if let copy = recipe?.settings[other] { overrides[other] = copy }
                    }
                } else {
                    overrides[full] = .string(codes[0])
                }
            }
            result = WizardPresetBridge.overlaying(overrides, on: result)
        }
        return result
    }

    /// Everything the recipe sets, laid back over the live settings.
    static func revertingAll(recipe: VideoRecipe, in current: [String: JSONSetting]) -> [String: JSONSetting] {
        rows(recipe: recipe, current: current).reduce(current) { reverting($1, in: $0, recipe: recipe) }
    }

    /// The recipe updated to the live values of the changed rows: what
    /// "Update Recipe" saves (version + 1).
    static func updating(_ recipe: VideoRecipe, from current: [String: JSONSetting], now: Date = Date()) -> VideoRecipe {
        updating(recipe, rows: rows(recipe: recipe, current: current), current: current, now: now)
    }

    /// `rows` (compared on any view of the recipe) written into the recipe as
    /// it is stored: only those keys change. A format or quality change keeps
    /// the recipe's other render fields and brings its custom size or CRF; a
    /// linked menu moves whole; a Full answer brings its Express copies
    /// (removed when the live settings have none).
    static func updating(_ recipe: VideoRecipe, rows: [Row], current: [String: JSONSetting], now: Date = Date()) -> VideoRecipe {
        var updated = recipe
        for row in rows {
            let parts = row.key.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                var object: [String: JSONSetting] = [:]
                if case .object(let fields)? = updated.settings[parts[0]] { object = fields }
                object[parts[1]] = row.current ?? .null
                if case .object(let live)? = current[parts[0]] {
                    for companion in companions[parts[1]] ?? [] where live[companion] != nil { object[companion] = live[companion] }
                }
                updated.settings[parts[0]] = .object(object)
                continue
            }
            updated.settings[row.key] = RecipeFields.storedShape(row.key, row.current ?? .null)
            // The source of the dub languages is saved with the languages it
            // read: a fixed list is stored without the key, and the list, the
            // language and its Express copies all take the live values (one
            // the live settings lack is removed, so no stale list or copy wins).
            if row.key == WizardPresetBridge.dubLanguagesFromKey {
                updated.settings[row.key] = LanguageTarget.followsProject(row.current?.string)
                    ? .string(LanguageTarget.fromProject) : nil
                for key in dubSourceKeys where key != row.key && !recipe.askedKeys.contains(key) {
                    updated.settings[key] = current[key]
                }
                continue
            }
            // An emptied brief: the recipe stops setting one.
            if row.key == "aiInstructions", (row.current?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updated.settings[row.key] = nil
            }
            for other in choiceGroup(row.key) where other != row.key && !recipe.askedKeys.contains(other) {
                if linkedKeys[row.key] != nil {
                    // The other half of one menu, when this wizard holds it.
                    if let value = current[other] { updated.settings[other] = value }
                } else {
                    updated.settings[other] = current[other]
                }
            }
        }
        updated.version += 1
        updated.updatedAt = now
        return updated
    }
}
