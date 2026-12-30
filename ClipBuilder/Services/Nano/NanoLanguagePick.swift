import Foundation

/// Step 4's languages (user request 2026-12-16): each one can be switched
/// off; Generate, its menu, the title translations and the preview follow
/// what is left, and nothing can be made with none.
nonisolated enum NanoLanguagePick {
    static func key(_ target: LanguageTarget) -> String {
        target.dubLanguage.map { ProjectLanguageResolver.languageCode($0).lowercased() } ?? "native"
    }

    /// The original, then each dub, as the recipe makes them.
    static func all(dubs: [String]) -> [LanguageTarget] {
        [.native] + dubs.map { .dub($0) }
    }

    static func selected(_ all: [LanguageTarget], skipped: Set<String>) -> [LanguageTarget] {
        all.filter { !skipped.contains(key($0)) }
    }

    /// `options` making one version only.
    static func only(_ target: LanguageTarget, _ options: WizardOptions) -> WizardOptions {
        var copy = options
        copy.dubLanguagesFrom = nil
        copy.dubLanguage = target.dubLanguage
        copy.dubLanguages = target.dubLanguage.map { [$0] }
        if !target.isDub { copy.lipSync = nil }
        return copy
    }

    /// `options` dubbing into `added` too: languages chosen for one reel,
    /// after the recipe's. Never the one spoken, nor without sound to dub.
    static func adding(_ added: [String], to options: WizardOptions, spoken: [String]) -> WizardOptions {
        guard !options.muteSource else { return options }
        var known = Set((spoken + options.effectiveDubLanguages).map { key(.dub($0)) })
        let new = LanguageTarget.cleaned(added).filter { known.insert(key(.dub($0))).inserted }
        guard !new.isEmpty else { return options }
        var copy = options
        let all = options.effectiveDubLanguages + new
        copy.dubLanguagesFrom = nil
        copy.dubLanguages = all
        copy.dubLanguage = all.first
        return copy
    }

    /// One language in step 2's list.
    struct Row: Equatable, Sendable, Identifiable {
        enum Source: Equatable, Sendable {
            case original, recipe, project, added
            /// The project's (else the profile's), when the recipe does not dub: off until picked.
            case offered
        }
        var target: LanguageTarget
        var source: Source
        var isOn: Bool
        var id: String { NanoLanguagePick.key(target) }
    }

    /// The original, the recipe's dubs, the added ones, and with no dub from
    /// the recipe the project's or profile's languages, switched off.
    static func rows(recipe: [String], followsProject: Bool, added: [String], offered: [String],
                     spoken: [String], skipped: Set<String>) -> [Row] {
        var rows = [Row(target: .native, source: .original, isOn: !skipped.contains("native"))]
        var known = Set(spoken.map { key(.dub($0)) })
        func append(_ codes: [String], _ source: Row.Source) {
            for code in codes where known.insert(key(.dub(code))).inserted {
                rows.append(Row(target: .dub(code), source: source,
                                isOn: source != .offered && !skipped.contains(key(.dub(code)))))
            }
        }
        append(recipe, followsProject ? .project : .recipe)
        append(added, .added)
        if recipe.isEmpty { append(offered, .offered) }
        return rows
    }

    static func toggled(_ target: LanguageTarget, in skipped: Set<String>) -> Set<String> {
        var next = skipped
        let key = key(target)
        if next.contains(key) { next.remove(key) } else { next.insert(key) }
        return next
    }

    /// The words a preview in `target` shows: the remembered translation of
    /// each, else the original.
    static func translated(_ text: String?, into target: LanguageTarget?, lookup: (String, String) -> String?) -> String? {
        guard let text, let code = target?.dubLanguage,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        guard let words = lookup(text, code), !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        return words
    }
}
