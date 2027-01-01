import Foundation
import Synchronization

/// What a dub says instead of the transcript's translation: words the AI
/// translated with their passage (`DubPassages`), had shortened or lengthened
/// to fit, or the user typed in Nano. Kept apart from the transcript's translation. Every dub of the same words
/// says them, whichever reel it is; the transcript is not touched.
nonisolated enum DubLineEdits {
    struct Edit: Codable, Equatable, Sendable {
        /// What the dub says instead.
        var text: String
        /// The line's translation when this was written. Another translation
        /// since (the transcript was corrected) drops the edit.
        var base: String
        /// Written by Shorten to Fit, not typed.
        var shortened: Bool?
        /// Written by Lengthen to Fit, not typed.
        var lengthened: Bool?
        /// What the AI translated with the whole passage, to go back to.
        var translated: String?
        /// The user asked for the transcript's translation here.
        var usesTranscript: Bool?
        /// The words are the passage's translation, as it came.
        var isTranslation: Bool { translated == text && shortened != true && lengthened != true && usesTranscript != true }
        var isTyped: Bool { usesTranscript != true && shortened != true && lengthened != true && !isTranslation }
    }
    typealias Stored = [String: Edit]

    /// One line of one video in one language: the whole line, or the words
    /// of it a clip plays (`heard`).
    static func key(videoID: Int64, rowStart: Double, rowEnd: Double, language: String, cut: DubLineCut?) -> String {
        key(videoID: videoID, rowStart: rowStart, rowEnd: rowEnd, language: language,
            heard: cut.flatMap { $0.isCut ? $0.across ?? $0.heard : nil } ?? "")
    }

    private static func key(videoID: Int64, rowStart: Double, rowEnd: Double, language: String, heard: String) -> String {
        "\(language.lowercased())|\(videoID)|\(String(format: "%.3f-%.3f", rowStart, rowEnd))|\(heard)"
    }

    /// For the part of a translated line between `start` and `end`. One with
    /// no original to say which words are heard goes by its times.
    static func key(_ row: TranscriptRow, phrase: DubClipPhrases.Phrase?, start: Double, end: Double) -> String {
        // Its edit makes it a phrase, with nothing asked and no part.
        if phrase?.span != nil || phrase?.asked == nil && phrase?.part == nil && (start > row.startTime || end < row.endTime) {
            // A clip split in pieces is still the passage it was edited as.
            let start = phrase?.span?.lowerBound ?? start, end = phrase?.span?.upperBound ?? end
            return key(videoID: row.videoID, rowStart: row.startTime, rowEnd: row.endTime, language: row.language,
                       heard: String(format: "@%.3f-%.3f", start, end))
        }
        return key(videoID: row.videoID, rowStart: row.startTime, rowEnd: row.endTime, language: row.language, cut: phrase?.asked)
    }

    static func key(_ line: DubLine) -> String? {
        line.wordsKey ?? line.takeSource.map {
            key(videoID: $0.videoID, rowStart: $0.rowStart, rowEnd: $0.rowEnd, language: $0.language, cut: line.cut)
        }
    }

    /// The edit for a line, while its translation is the one it was made from.
    static func current(_ key: String, translation: String, in edits: Stored) -> Edit? {
        edits[key].flatMap { $0.usesTranscript != true && $0.base == DubTakeCutter.normalized(translation) ? $0 : nil }
    }

    /// The AI's words of a line that was asked to say the transcript's.
    static func kept(_ key: String, translation: String, in edits: Stored) -> String? {
        edits[key].flatMap { $0.usesTranscript == true && $0.base == DubTakeCutter.normalized(translation) ? $0.translated : nil }
    }

    /// `found` with the user's words in place, before anything is translated.
    static func applied(to found: DubClipPhrases.Found, document: TimelineDocument, rows: [UUID: [TranscriptRow]],
                        language: String, edits: Stored) -> DubClipPhrases.Found {
        guard !edits.isEmpty else { return found }
        var result = found
        for clip in document.videoTrack {
            guard let range = DubPlanning.spokenRange(clip, in: document) else { continue }
            for row in (rows[clip.uid] ?? []).translations(into: language) where row.startTime < range.upperBound && row.endTime > range.lowerBound {
                let phrase = found[clip.uid]?[row.id]
                let start = max(range.lowerBound, row.startTime), end = min(range.upperBound, row.endTime)
                guard let edit = current(key(row, phrase: phrase, start: start, end: end), translation: row.text, in: edits) else { continue }
                if var phrase {
                    guard !phrase.silent else { continue }
                    phrase.text = phrase.spokenText(edit.text)
                    phrase.edit = edit.text
                    result[clip.uid]?[row.id] = phrase
                } else if start == row.startTime && end == row.endTime || DubPlanning.keeps(start..<end, of: row, in: range) {
                    result[clip.uid, default: [:]][row.id] = DubClipPhrases.Phrase(
                        text: edit.text, cut: nil, translation: row.text, seconds: end - start, edit: edit.text)
                }
            }
        }
        return result
    }

    /// The edits heard in a stretch of the recording: part of what a
    /// passage's check was asked about.
    static func words(in range: ClosedRange<Double>, language: String, rows: [TranscriptRow], edits: Stored) -> [String] {
        guard !edits.isEmpty else { return [] }
        // Asked of the dub's own rules, so both always name the same lines.
        let near = rows.filter { $0.startTime < range.upperBound && $0.endTime > range.lowerBound }
        let translated = near.translations(into: language).sorted { ($0.startTime, $0.id) < ($1.startTime, $1.id) }
        let clip = NanoClip(start: range.lowerBound, end: range.upperBound)
        let document = NanoDubWords.document([clip], path: nil), byClip = [clip.id: translated]
        let found = applied(to: DubClipPhrases.find(document: document, rows: byClip, originals: [clip.id: near.filter { !$0.isTranslation }],
                                                    language: language),
                            document: document, rows: byClip, language: language, edits: edits)
        return translated.compactMap { found[clip.id]?[$0.id]?.edit }
    }

    /// The line with words given in Dub Review as its edit, so the finished
    /// reel names the words it really says.
    static func renamed(_ line: DubLine, edits: Stored) -> DubLine {
        guard let key = key(line), let edit = reviewed([line], edits: edits)[key] else { return line }
        var line = line
        line.wordsEdit = edit.text
        // Reviewed again later, it is compared with these.
        line.plannedText = edit.text
        return line
    }

    /// Edited lines reworded again in Dub Review: the newer words win.
    static func reviewed(_ lines: [DubLine], edits: Stored) -> Stored {
        var result: Stored = [:]
        for line in lines {
            // A line split over two pieces has no words of its own to keep.
            guard let edit = line.wordsEdit, line.plannedText.map(DubTakeCutter.normalized) == DubTakeCutter.normalized(edit),
                  DubTakeCutter.normalized(line.text) != DubTakeCutter.normalized(edit),
                  let key = key(line), var known = edits[key] else { continue }
            known.text = DubTakeCutter.normalized(line.text)
            known.shortened = nil
            known.lengthened = nil
            result[key] = known
        }
        return result
    }

    // MARK: Remembered

    /// In the library's own folder, local to this Mac.
    static func file(database: URL) -> URL {
        LibraryFiles.url("dub_line_edits.json", database: database)
    }

    static func load(_ file: URL) -> Stored {
        KeptFile.read(Stored.self, from: file) ?? [:]
    }

    private static let writing = Mutex(())

    /// When a line's words were last changed here, or taken back, and whether
    /// they came with a teammate's voice. Beside the edits, never in them.
    private struct Mark: Codable {
        var at: Date
        var team: Bool?
        /// Filled in by the AI where there was nothing, not asked for.
        var isFill: Bool?
    }

    private static func marksFile(_ file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("dub_line_edits_dates.json")
    }

    private static func marks(_ file: URL) -> [String: Mark] {
        (try? Data(contentsOf: marksFile(file))).flatMap { try? JSONDecoder().decode([String: Mark].self, from: $0) } ?? [:]
    }

    struct Received: Sendable {
        var edit: Edit?
        var at: Date
    }

    /// Words that came with a teammate's voices. They fill what this Mac has
    /// no words for and replace the AI's or the team's older ones; what was
    /// typed or taken back here stays. A paid voice's words win over ones
    /// the AI only filled in here, newer or not: they would be bought again.
    static func receive(_ received: [String: Received], file: URL) throws {
        try writing.withLock { _ in
            var stored = load(file), marks = marks(file), changed = false
            for (key, words) in received where stored[key] != words.edit {
                let mark = marks[key]
                if let mark, mark.at >= words.at, mark.isFill != true || words.edit == nil { continue }
                if let own = stored[key], mark?.team != true, own.isTyped || own.usesTranscript == true || words.edit == nil { continue }
                stored[key] = words.edit
                marks[key] = Mark(at: words.at, team: true)
                changed = true
            }
            guard changed else { return }
            try KeptFile.write(stored, to: file)
            try JSONEncoder().encode(marks).write(to: marksFile(file), options: .atomic)
        }
    }

    /// Saves `changes` (nil forgets one) and returns everything stored.
    @discardableResult
    static func save(_ changes: [String: Edit?], unlessChangedFrom before: Stored? = nil, file: URL) throws -> Stored {
        try writing.withLock { _ in
            var stored = load(file), marks = marks(file)
            // Changed since `before` was read: those words are newer.
            for (key, edit) in changes where before == nil || stored[key] == before?[key] {
                let isFill = stored[key] == nil && marks[key] == nil && edit?.isTranslation == true
                stored[key] = edit
                marks[key] = Mark(at: Date(), isFill: isFill ? true : nil)
            }
            try KeptFile.write(stored, to: file)
            try? JSONEncoder().encode(marks).write(to: marksFile(file), options: .atomic)
            return stored
        }
    }
}
