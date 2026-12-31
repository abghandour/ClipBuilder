import Foundation

/// One version per language (user rule, December 31, 2026): "en" and
/// "en-US" are English, "pt" and "pt-BR" Portuguese. Regions stay in stored
/// codes, because voices, recognizers and paid dub takes are filed under
/// them, but no list, menu or label shows a language twice.
nonisolated enum LanguageFamily {
    /// "en" for "en-US", "en_GB" and "EN"; empty for an empty code.
    static func base(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        guard !trimmed.isEmpty else { return "" }
        return ProjectLanguageResolver.languageCode(trimmed).lowercased()
    }

    /// An empty code is unknown, never the same as another.
    static func same(_ a: String, _ b: String) -> Bool {
        let a = base(a)
        return !a.isEmpty && a == base(b)
    }

    /// `codes` with one entry per language, at the place of its first. The
    /// spelling is the one in `keeping` (what is selected now), else the
    /// app's usual one (`VideoLanguage.common`), else the first given.
    static func onePerLanguage(_ codes: [String], keeping: [String] = []) -> [String] {
        var order: [String] = [], given: [String: [String]] = [:]
        for code in codes.map({ $0.replacingOccurrences(of: "_", with: "-") }) {
            let family = base(code)
            guard !family.isEmpty else { continue }
            if given[family] == nil { order.append(family) }
            given[family, default: []].append(code)
        }
        return order.compactMap { family in
            let variants = given[family] ?? []
            func listed(_ preferred: [String]) -> String? {
                preferred.lazy.map { $0.replacingOccurrences(of: "_", with: "-") }.first { code in
                    base(code) == family && variants.contains { $0.caseInsensitiveCompare(code) == .orderedSame }
                }
            }
            return listed(keeping) ?? listed(VideoLanguage.common) ?? variants.first
        }
    }

    /// Transcript rows with one translation per language in each set. Dub
    /// runs used to save their lines as "en-US" beside an "en" translation:
    /// both become one, under the code with a region, and a line both have
    /// is shown once. A line corrected by hand wins, then the dub's (its
    /// paid voices say those words). Nothing is deleted.
    static func merged(_ rows: [TranscriptRow]) -> [TranscriptRow] {
        struct Group: Hashable { var set: String; var family: String }
        var codes: [Group: Set<String>] = [:]
        for row in rows where row.isTranslation {
            let family = base(row.language)
            guard !family.isEmpty else { continue }
            codes[Group(set: row.transcriptionKey ?? "", family: family), default: []].insert(row.language)
        }
        let shared = codes.filter { $0.value.count > 1 }
        guard !shared.isEmpty else { return rows }
        var shown: [Int64: String] = [:], hidden: Set<Int64> = []
        // Two people talking at once overlap: two lines that each translate a
        // line of the transcript as it is now are both shown.
        struct Place: Hashable { var set: String; var start: Double; var end: Double }
        func place(_ row: TranscriptRow) -> Place { Place(set: row.transcriptionKey ?? "", start: row.startTime, end: row.endTime) }
        let lines = Set(rows.filter { !$0.isTranslation }.map(place))
        for (group, variants) in shared {
            let code = preferred(variants)
            let members = rows.filter {
                $0.isTranslation && ($0.transcriptionKey ?? "") == group.set && base($0.language) == group.family
            }
            func rank(_ row: TranscriptRow) -> Int { row.originalText != nil ? 0 : row.language == code ? 1 : 2 }
            var kept: [TranscriptRow] = []
            for row in members.sorted(by: { (rank($0), $0.language, $0.startTime, $0.id) < (rank($1), $1.language, $1.startTime, $1.id) }) {
                let covered = kept.contains { other in
                    guard other.language != row.language else { return false }
                    return other.startTime == row.startTime && other.endTime == row.endTime
                        || min(other.endTime, row.endTime) - max(other.startTime, row.startTime) > 0.05
                        && !(lines.contains(place(row)) && lines.contains(place(other)))
                }
                if covered { hidden.insert(row.id) } else { kept.append(row); shown[row.id] = code }
            }
        }
        return rows.compactMap { row in
            guard row.isTranslation else { return row }
            if hidden.contains(row.id) { return nil }
            guard let code = shown[row.id] else { return row }
            var row = row
            row.language = code
            return row
        }
    }

    /// The code a language's variants go by: one with a region, the usual one first.
    static func preferred(_ variants: some Collection<String>) -> String {
        let regional = variants.filter { $0.contains("-") || $0.contains("_") }.sorted()
        return regional.first { VideoLanguage.common.contains($0) } ?? regional.first ?? variants.min() ?? ""
    }
}

nonisolated extension Sequence where Element == TranscriptRow {
    /// The translation lines a dub or captions in `language` use, whatever
    /// region they were saved under. They carry the asked code, which is
    /// what voices, edits and paid takes are filed under.
    func translations(into language: String) -> [TranscriptRow] {
        compactMap { row in
            guard row.isTranslation else { return nil }
            if row.language == language { return row }
            guard LanguageFamily.same(row.language, language) else { return nil }
            var row = row
            row.language = language
            return row
        }
    }
}
