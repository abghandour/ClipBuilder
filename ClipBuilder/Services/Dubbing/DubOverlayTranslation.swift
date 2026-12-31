import CryptoKit
import Foundation
import Synchronization

/// The fixed overlay's words in a dub (docs/Talking-Head-Plan.md, phase 2b):
/// one short model call per language, remembered beside the profile's
/// database next to the accepted dub lines, and shown in Dub Review. A recipe
/// with `overlayTextLanguage == "original"` keeps the original words.
nonisolated enum DubOverlayTranslation {
    /// Translate unless the recipe asks for the original words.
    static func translates(_ options: WizardOptions) -> Bool {
        options.overlayTextLanguage?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "original"
    }

    /// `whole`: every text of the overlay, in order. They are read together,
    /// and a name can be split over two of them ("DANA" / "WHITE"), which
    /// alone would be translated as a word.
    static func prompt(texts: [String], language: String, whole: [String]) -> String {
        let name = Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
        let numbered = texts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let together = shownSlots(originals: whole).map { whole[$0] }
        let context = together.count < 2 ? "" : """


            They are shown together on screen and read as: \(together.joined(separator: " / "))
            One phrase or one person's name can run over several of them. A name split that way is still a name: \
            with "DANA" / "WHITE", both stay exactly as they are.
            """
        return """
        Translate these on-screen video titles into \(name) (\(language)). Keep each one about as short as \
        the original, keep numbers, and keep ALL CAPS where the original uses it. Never translate the name of a \
        person, team, place or event, even when it is also an ordinary word. Do not add quotes or explanations.\(context)

        \(numbered)

        Reply with JSON only: {"texts": ["…", …]} with exactly \(texts.count) entries, in the same order.
        """
    }

    /// Why a reply could not be used, for the log; nil when `parse` reads it.
    static func problem(_ reply: String, count: Int) -> String? {
        guard parse(reply, count: count) == nil else { return nil }
        guard let object = AIResponseParser.jsonObject(from: reply) else { return "the reply was not the JSON asked for" }
        guard let texts = object["texts"] as? [Any] else { return "the reply had no \"texts\" list" }
        let usable = texts.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return "the reply had \(usable.count) usable text(s), \(count) asked for"
    }

    /// The translations, one per original; nil unless the reply has exactly
    /// that many non-empty strings.
    static func parse(_ reply: String, count: Int) -> [String]? {
        guard let object = AIResponseParser.jsonObject(from: reply),
              let texts = object["texts"] as? [Any] else { return nil }
        let strings = texts.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard strings.count == count, !strings.contains(where: \.isEmpty) else { return nil }
        return strings
    }

    /// The Instagram post text of a dub version: the original's, translated.
    static func postTextPrompt(_ caption: String, language: String) -> String {
        let name = Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
        return """
        Translate this Instagram caption into \(name) (\(language)). Keep the line breaks, emojis, @handles and \
        names as they are. Translate hashtag words only when a \(name) hashtag is common; otherwise keep them. \
        Reply with the caption only, no quotes or notes.

        \(caption)
        """
    }

    // MARK: Remembered translations

    static func key(text: String, language: String) -> String {
        let data = Data("\(language.lowercased())|\(text.trimmingCharacters(in: .whitespacesAndNewlines))".utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Beside the profile's database, local to this Mac.
    static func file(database: URL) -> URL {
        database.deletingLastPathComponent().appendingPathComponent("dub_overlay_texts.json")
    }

    static func load(_ file: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: file),
              let stored = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return stored
    }

    /// Every text's remembered translation, or nil when any is missing
    /// (an empty one counts as missing).
    static func remembered(texts: [String], language: String, in stored: [String: String]) -> [String]? {
        let found = texts.map { text in
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text
                : stored[key(text: text, language: language)].flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        guard found.allSatisfy({ $0 != nil }) else { return nil }
        return found.compactMap { $0 }
    }

    /// The slots that say something and have no remembered translation.
    static func missingSlots(texts: [String], language: String, in stored: [String: String]) -> [Int] {
        shownSlots(originals: texts).filter { remembered(texts: [texts[$0]], language: language, in: stored) == nil }
    }

    static let limit = 5_000

    /// One translation typed or made, for `rememberAll`.
    struct Entry: Sendable, Equatable {
        var original: String
        var language: String
        var text: String
        /// When the words were chosen: a write that comes late (a debounced
        /// save overtaken by a newer one) never replaces newer words.
        var sequence: Int = DubOverlayTranslation.nextSequence()
    }

    private static let sequences = Mutex(0)

    static func nextSequence() -> Int {
        sequences.withLock { value in
            value &+= 1
            return value
        }
    }

    /// Every read-modify-write of the file in this app, one at a time (the
    /// Nano title fields, Translate and Dub Review all write it), with the
    /// newest sequence written for each file and slot.
    private static let writing = Mutex([String: Int]())

    static func remember(originals: [String], translations: [String], language: String, file: URL) throws {
        try rememberAll(entries(originals: originals, translations: translations, language: language), file: file)
    }

    /// One entry per slot, dated now; none when the counts differ.
    static func entries(originals: [String], translations: [String], language: String) -> [Entry] {
        guard originals.count == translations.count else { return [] }
        return zip(originals, translations).map { Entry(original: $0, language: language, text: $1) }
    }

    /// `entries` written in order, in one read and one write of the file.
    /// `filling` writes only where there is nothing, and does not count as the
    /// newest: words typed earlier whose save is still to come replace them.
    static func rememberAll(_ entries: [Entry], file: URL, filling: Bool = false) throws {
        guard !entries.isEmpty else { return }
        try writing.withLock { written in
            var marks: [String: Int] = [:]
            var changes: [(slot: String, text: String?)] = []
            for entry in entries where !entry.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let slot = key(text: entry.original, language: entry.language)
                let mark = file.path + "|" + slot
                // Newer (or these same) words for this slot were written already.
                if max(written[mark] ?? .min, marks[mark] ?? .min) >= entry.sequence { continue }
                marks[mark] = entry.sequence
                // An emptied translation is forgotten, never kept as blank words.
                changes.append((slot, entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : entry.text))
            }
            // Nothing newer: the file is not even read.
            guard !marks.isEmpty else { return }
            var stored = load(file)
            for change in changes where !filling
                || stored[change.slot]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { stored[change.slot] = change.text }
            if stored.count > limit { stored = Dictionary(uniqueKeysWithValues: stored.sorted { $0.key < $1.key }.suffix(limit).map { ($0.key, $0.value) }) }
            try JSONEncoder().encode(stored).write(to: file, options: .atomic)
            // Only words that reached the disk count as written.
            if !filling { written.merge(marks) { max($0, $1) } }
        }
    }

    /// The same, off the main actor (typed words, once typing pauses).
    @concurrent
    static func rememberLater(_ entries: [Entry], file: URL, filling: Bool = false) async {
        try? rememberAll(entries, file: file, filling: filling)
    }

    /// The same, off the main actor, reporting a failed write.
    @concurrent
    static func rememberOffMain(_ entries: [Entry], file: URL) async throws {
        try rememberAll(entries, file: file)
    }

    /// The words for one dub: remembered, else asked once. Only the slots
    /// with none remembered are sent, so words the user corrected stay. Blank
    /// slots stay blank. The original words come back when the call
    /// fails, with a log line saying so. A fresh translation is not remembered
    /// here: it is remembered once Dub Review commits it (AppStore+Dubbing).
    static func translate(_ texts: [String], language: String, database: URL, ai: AIService,
                          log: @escaping @Sendable (String) -> Void) async throws -> [String] {
        let stored = load(file(database: database))
        let missing = missingSlots(texts: texts, language: language, in: stored)
        // The remembered words in place, the originals where there are none.
        let resolved = texts.map { remembered(texts: [$0], language: language, in: stored)?.first ?? $0 }
        guard !missing.isEmpty else { return resolved }
        let shown = missing.map { texts[$0] }
        let name = DubLanguageChoices.languageName(language)
        log("Overlay text: translating to \(name)…")
        do {
            let reply = try await ai.call(prompt: prompt(texts: shown, language: language, whole: texts), task: .translate,
                                          timeout: 60, maximumAttempts: 2, log: log)
            guard let translated = parse(reply.text, count: shown.count) else {
                log("Overlay text: the \(name) translation came back unusable — keeping the original words")
                return resolved
            }
            return merged(resolved, shownIndices: missing, translations: translated)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            log("Overlay text: could not translate to \(name) (\(error.userMessage)) — keeping the original words")
            return resolved
        }
    }

    /// The originals with each non-blank slot replaced by its translation.
    static func merged(_ texts: [String], shownIndices: [Int], translations: [String]) -> [String] {
        var result = texts
        for (index, translation) in zip(shownIndices, translations) { result[index] = translation }
        return result
    }

    /// The slots Dub Review shows and asks for words in: those whose
    /// original says something. A slot the design leaves blank stays blank.
    static func shownSlots(originals: [String]) -> [Int] {
        originals.indices.filter { !originals[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// The languages, in `order`, with a shown slot emptied in review.
    static func languagesMissingText(originals: [String], byLanguage: [String: [String]], order: [String]) -> [String] {
        let shown = shownSlots(originals: originals)
        let codes = order + byLanguage.keys.filter { !order.contains($0) }.sorted()
        return codes.filter { code in
            guard let texts = byLanguage[code] else { return false }
            return shown.contains { index in
                (texts.indices.contains(index) ? texts[index] : "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }
}
