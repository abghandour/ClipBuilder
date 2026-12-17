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
