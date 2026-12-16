import Foundation

/// A "translation" of a transcript set into the language it is spoken in
/// (a pt-BR translation of a pt set, en-US of en) is not a translation.
/// Runs before 2026-12-15 could dub a video into its own language and left
/// such rows behind. Pure rules: everything that lists a set's translation
/// languages leaves these out, the writers refuse them, and a launch pass
/// deletes them (`Database.removeSameLanguageTranslations`).
nonisolated enum SameLanguageTranslations {
    /// True when `translation` has the spoken language's base code
    /// ("pt-BR" for "pt", "en_US" for "en-GB"), case-insensitively. An
    /// empty code on either side is unknown, never the same.
    static func isSame(_ translation: String, spoken: String?) -> Bool {
        let a = base(translation), b = base(spoken ?? "")
        return !a.isEmpty && a == b
    }

    /// Rows of transcript sets without the translations into each set's
    /// spoken language. A set's spoken language is its first original row's
    /// (by start time), as `TranscriptTranslationRows.languages` shows it;
    /// a set with no original rows keeps everything.
    static func filtered(_ rows: [TranscriptRow]) -> [TranscriptRow] {
        guard rows.contains(where: \.isTranslation) else { return rows }
        var spoken: [String: String] = [:]
        for row in rows where !row.isTranslation {
            let set = row.transcriptionKey ?? ""
            if spoken[set] == nil { spoken[set] = row.language }
        }
        return rows.filter { !$0.isTranslation || !isSame($0.language, spoken: spoken[$0.transcriptionKey ?? ""]) }
    }

    /// `translations` without the spoken language's own variants, in order.
    static func translationLanguages(_ translations: [String], spoken: String?) -> [String] {
        translations.filter { !isSame($0, spoken: spoken) }
    }

    private static func base(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        guard !trimmed.isEmpty else { return "" }
        return ProjectLanguageResolver.languageCode(trimmed).lowercased()
    }
}
