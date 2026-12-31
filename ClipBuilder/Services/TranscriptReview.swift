import CryptoKit
import Foundation

/// Per-language transcript review (docs/Talking-Head-Plan.md, phase 1).
/// Pure rules: the portable hash a review is stamped with, how a stored
/// review becomes a state, and how a requested language finds its rows.
///
/// A language counts as reviewed only while the hash of its rows matches
/// the stamp, so any AI rewrite (re-transcription, re-translation, a dub
/// gate rewrite) clears it with no hooks. The user's own edits re-stamp.
nonisolated enum TranscriptReview {
    /// The spoken language (`isTranslation == false`, whatever its code) or
    /// one translation, keyed by its code as the rows store it.
    typealias Language = TranscriptTranslationRows.Language

    enum State: String, Sendable, Equatable {
        case reviewed
        /// Marked reviewed, but the text changed since (an AI rewrite).
        case changedSinceReview
        case notReviewed
        /// The language was asked about but the transcript has no rows in it.
        case missing
    }

    /// One stored review (a `transcript_reviews` row of one transcript set).
    struct Stamp: Sendable, Equatable {
        var language: Language
        var contentHash: String
        var reviewedAt: Double
        var reviewedBy: String?
    }

    // MARK: Hash

    /// SHA256 over portable fields only: start and end rounded to whole
    /// milliseconds and the text, rows sorted by those. Never the row id,
    /// which is local to each Mac, so a review synced from a teammate
    /// matches the same text here.
    static func hash(rows: [TranscriptRow]) -> String {
        hash(lines: rows.map { (start: $0.startTime, end: $0.endTime, text: $0.text) })
    }

    static func hash(lines: [(start: Double, end: Double, text: String)]) -> String {
        let portable = lines.map { (start: milliseconds($0.start), end: milliseconds($0.end), text: $0.text) }
            .sorted { ($0.start, $0.end, $0.text) < ($1.start, $1.end, $1.text) }
        var data = Data()
        for line in portable {
            data.append(Data("\(line.start)\t\(line.end)\t".utf8))
            data.append(Data(line.text.utf8))
            data.append(0x0A)
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func milliseconds(_ seconds: Double) -> Int64 {
        guard seconds.isFinite else { return 0 }
        return Int64((seconds * 1000).rounded())
    }

    // MARK: Languages

    /// The rows of one transcript set grouped by language. Every original
    /// row belongs to the spoken language, keyed by the first original
    /// row's code (as `TranscriptTranslationRows.languages` shows it).
    static func groups(_ rows: [TranscriptRow]) -> [Language: [TranscriptRow]] {
        var result: [Language: [TranscriptRow]] = [:]
        if let spoken = rows.first(where: { !$0.isTranslation }) {
            result[Language(code: spoken.language, isTranslation: false)] = rows.filter { !$0.isTranslation }
        }
        for row in rows where row.isTranslation {
            result[Language(code: row.language, isTranslation: true), default: []].append(row)
        }
        return result
    }

    static func hashes(_ rows: [TranscriptRow]) -> [Language: String] {
        groups(rows).mapValues { hash(rows: $0) }
    }

    /// The language a row's edit touches, keyed as `groups` keys it.
    static func language(of row: TranscriptRow, in rows: [TranscriptRow]) -> Language {
        guard !row.isTranslation else { return Language(code: row.language, isTranslation: true) }
        return Language(code: rows.first { !$0.isTranslation }?.language ?? row.language, isTranslation: false)
    }

    /// The stored review of `language`. The spoken language is keyed by
    /// `isTranslation == false` alone (an "en-US" original and an "en"
    /// translation never collide); the newest wins if several were stored.
    /// A translation's may be under another region ("en" for "en-US"); one
    /// that matches the text (`hash`) wins over a newer one that does not.
    static func stamp(for language: Language, in stamps: [Stamp], hash: String? = nil) -> Stamp? {
        let own = stamps.filter { language.isTranslation
            ? $0.language.isTranslation && LanguageFamily.same($0.language.code, language.code)
            : !$0.language.isTranslation }
        let current = own.filter { $0.contentHash == hash }
        return (language.isTranslation && !current.isEmpty ? current : own).max { $0.reviewedAt < $1.reviewedAt }
    }

    static func state(hash: String?, stamp: Stamp?) -> State {
        guard let hash else { return .missing }
        guard let stamp else { return .notReviewed }
        return stamp.contentHash == hash ? .reviewed : .changedSinceReview
    }

    /// Which present language a requested code (a dub or caption target)
    /// means: the spoken language when the base codes match ("en" for
    /// "en-US"), else a translation with that exact code, else one with
    /// the same base code.
    static func resolve(_ code: String, among languages: some Collection<Language>) -> Language? {
        let base = ProjectLanguageResolver.languageCode(code)
        if let spoken = languages.first(where: { !$0.isTranslation && ProjectLanguageResolver.languageCode($0.code) == base }) {
            return spoken
        }
        if let exact = languages.first(where: { $0.isTranslation && $0.code == code }) { return exact }
        return languages.filter { $0.isTranslation && ProjectLanguageResolver.languageCode($0.code) == base }
            .min { $0.code < $1.code }
    }

    /// The state of every language present in `rows` (one transcript set),
    /// plus each requested language: resolved to a present one, or
    /// `.missing` under its own code as a translation key.
    static func states(rows: [TranscriptRow], stamps: [Stamp], requested: [String] = []) -> [Language: State] {
        let current = hashes(rows)
        var result: [Language: State] = [:]
        for (language, hash) in current {
            result[language] = state(hash: hash, stamp: stamp(for: language, in: stamps, hash: hash))
        }
        for code in requested where !code.isEmpty {
            if resolve(code, among: Array(current.keys)) == nil {
                result[Language(code: code, isTranslation: true)] = .missing
            }
        }
        return result
    }

    // MARK: Labels

    /// Spoken language first, then translations by code.
    static func ordered(_ languages: some Collection<Language>) -> [Language] {
        languages.sorted { a, b in
            if a.isTranslation != b.isTranslation { return !a.isTranslation }
            return a.code < b.code
        }
    }

    static func phrase(_ state: State) -> String {
        switch state {
        case .reviewed: "reviewed"
        case .changedSinceReview: "changed since review"
        case .notReviewed: "not reviewed"
        case .missing: "not translated yet"
        }
    }

    /// "EN reviewed · ES not reviewed", for a narrow sub-line.
    static func summary(_ states: [Language: State]) -> String {
        let all = ordered(states.keys)
        return all.map { TranscriptTranslationRows.shortLabel($0) + " " + phrase(states[$0] ?? .notReviewed) }
            .joined(separator: " · ")
    }

    /// The same, said once when every language is in the same state:
    /// "PT and EN reviewed".
    static func shortSummary(_ states: [Language: State]) -> String {
        let all = ordered(states.keys)
        guard all.count > 1, let first = states[all[0]], states.values.allSatisfy({ $0 == first }) else { return summary(states) }
        let names = all.map { TranscriptTranslationRows.shortLabel($0) }
        return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1] + " " + phrase(first)
    }

    /// The Review button's title: "Reviewed 1 of 3" across several
    /// languages, the one state for a single language.
    static func menuTitle(_ states: [Language: State]) -> String {
        let present = states.filter { $0.value != .missing }
        guard present.count > 1 else {
            switch present.first?.value {
            case .reviewed: return "Reviewed"
            case .changedSinceReview: return "Changed Since Review"
            default: return "Not Reviewed"
            }
        }
        return "Reviewed \(present.count { $0.value == .reviewed }) of \(present.count)"
    }
}
