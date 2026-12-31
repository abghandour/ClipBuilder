import CryptoKit
import Foundation
import Synchronization

/// How a clip cuts the sentence a dub line comes from: the original words
/// heard in the clip, the whole original sentence, and which side is missing.
nonisolated struct DubLineCut: Codable, Sendable, Equatable {
    var heard: String
    var sentence: String
    /// Words said before the clip starts, and after it ends.
    var before: Bool
    var after: Bool
    /// The cut falls inside a sentence, not between two of the line's sentences.
    var midSentence = true
    /// The words translated, when this line says only its piece of them (a
    /// passage split by a pause or a camera cut).
    var across: String?

    /// False when the clip only trims the quiet around the sentence.
    var isCut: Bool { before || after }
}

/// What to dub when a clip holds only part of a transcript line. A
/// translation has no word times, and its word order differs from the
/// original's, so slicing it by time stops mid-phrase. The original's own word
/// times say what is heard, and those words are translated by themselves.
nonisolated enum DubClipPhrases {
    struct Phrase: Sendable, Equatable {
        /// Nil until translated; empty when the clip holds none of the words.
        var text: String?
        var cut: DubLineCut?
        /// The whole line's translation, for context.
        var translation: String
        var seconds: Double
        /// The language the words were spoken in, for this Mac's translator.
        var spoken = ""
        /// For one piece of a kept clip split by a pause or a camera cut: the
        /// cut across all its pieces, translated once for all of them...
        var across: DubLineCut?
        /// ...and this piece's share of that translation.
        var part: Range<Double>?
        /// The stretch its pieces make up, when no original says which words are heard.
        var span: Range<Double>?
        /// Nothing of the line is said here, whatever words it is given.
        var silent = false
        /// The user's own words for the line (`DubLineEdits`), in full.
        var edit: String?

        /// The words to translate.
        var asked: DubLineCut? { across ?? cut }

        func spokenText(_ translation: String) -> String {
            part.map { DubClipPhrases.share(translation, $0) } ?? translation
        }
    }

    /// The words of a text in a part of it (0 to 1). Parts that touch take
    /// every word between them exactly once.
    static func share(_ text: String, _ part: Range<Double>) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        func index(_ at: Double) -> Int { min(words.count, max(0, Int((at * Double(words.count)).rounded()))) }
        return words[index(part.lowerBound)..<index(part.upperBound)].joined(separator: " ")
    }

    /// Clip UID, then translated row ID.
    typealias Found = [UUID: [Int64: Phrase]]

    /// A shorter piece of a cut sentence is a clipped syllable, not speech.
    static let shortest = 0.5

    /// Every translated line a clip holds only part of. A line with no
    /// matching original, or no words in it, is left to `DubPlanning`.
    static func find(document: TimelineDocument, rows: [UUID: [TranscriptRow]],
                     originals: [UUID: [TranscriptRow]], language: String) -> Found {
        let clips = document.videoTrack.compactMap { clip in
            DubPlanning.spokenRange(clip, in: document).map { (clip: clip, range: $0) }
        }
        var found: Found = [:]
        for (clip, range) in clips {
            for row in (rows[clip.uid] ?? []).translations(into: language) {
                let start = max(range.lowerBound, row.startTime), end = min(range.upperBound, row.endTime)
                guard end > start, start > row.startTime || end < row.endTime else { continue }
                // A pause or a camera cut splits one kept clip into pieces
                // that go on from each other: what is cut is worked out over
                // all of them, and each says its share, however small.
                let heard = continuous(clip, range: range, clips: clips)
                if heard != range, heard.lowerBound < start && start > row.startTime
                    || heard.upperBound > end && end < row.endTime {
                    let from = max(heard.lowerBound, row.startTime), to = min(heard.upperBound, row.endTime)
                    let part = (start - from) / (to - from)..<(end - from) / (to - from)
                    let original = original(of: row, in: originals[clip.uid] ?? [])
                    let across = original.flatMap { Self.cut($0, start: from, end: to) }
                    var phrase = Phrase(text: nil, cut: nil, translation: row.text, seconds: to - from,
                                        spoken: original?.language ?? "", part: part)
                    if let original, let across, across.isCut {
                        // The piece names its own words, and is cut where the whole is.
                        phrase.cut = Self.cut(original, start: start, end: end).map {
                            DubLineCut(heard: $0.heard, sentence: $0.sentence, before: across.before, after: across.after,
                                       midSentence: across.midSentence, across: across.heard)
                        }
                        phrase.across = across
                        if across.heard.isEmpty || to - from < shortest { phrase.text = ""; phrase.silent = true }
                    } else if across != nil || from <= row.startTime && to >= row.endTime {
                        phrase.text = row.wordsJSON == nil ? phrase.spokenText(row.text) : DubPlanning.trimmedText(row, start: start, end: end)
                    } else if DubPlanning.keeps(from..<to, of: row, in: heard) {
                        // The lines `DubPlanning` keeps, each word said by one piece.
                        phrase.text = row.wordsJSON == nil ? phrase.spokenText(DubPlanning.trimmedText(row, start: from, end: to))
                            : DubPlanning.trimmedText(row, start: start, end: end)
                        phrase.span = from..<to
                    } else {
                        // Too little of it across all the pieces: none of them says it.
                        phrase.text = ""
                        phrase.silent = true
                    }
                    found[clip.uid, default: [:]][row.id] = phrase
                    continue
                }
                guard let original = original(of: row, in: originals[clip.uid] ?? []),
                      let cut = cut(original, start: start, end: end) else {
                    // Judged over the whole kept clip, wherever a cut splits it.
                    if !DubPlanning.keeps(start..<end, of: row, in: heard) {
                        found[clip.uid, default: [:]][row.id] = Phrase(text: "", cut: nil, translation: row.text, seconds: end - start,
                                                                       silent: true)
                    }
                    continue
                }
                var phrase = Phrase(text: nil, cut: cut, translation: row.text, seconds: end - start,
                                    spoken: original.language)
                if !cut.isCut {
                    phrase.text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if cut.heard.isEmpty || end - start < shortest {
                    phrase.text = ""
                    phrase.silent = true
                }
                found[clip.uid, default: [:]][row.id] = phrase
            }
        }
        return found
    }

    /// The source heard without a break around a clip: its own range, joined
    /// with the pieces of the same kept clip that continue it.
    private static func continuous(_ clip: TimelineClip, range: Range<Double>,
                                   clips: [(clip: TimelineClip, range: Range<Double>)]) -> Range<Double> {
        var result = range
        let pieces = clips.filter { $0.clip.originKey == clip.originKey && $0.clip.videoFile == clip.videoFile }
        var grew = true
        while grew {
            grew = false
            for piece in pieces {
                if abs(piece.range.upperBound - result.lowerBound) < 0.05, piece.range.lowerBound < result.lowerBound {
                    result = piece.range.lowerBound..<result.upperBound
                    grew = true
                }
                if abs(piece.range.lowerBound - result.upperBound) < 0.05, piece.range.upperBound > result.upperBound {
                    result = result.lowerBound..<piece.range.upperBound
                    grew = true
                }
            }
        }
        return result
    }

    /// The line a translation was made from: stored at the same times in the same transcript.
    static func original(of row: TranscriptRow, in originals: [TranscriptRow]) -> TranscriptRow? {
        originals.first {
            !$0.isTranslation && $0.videoID == row.videoID && $0.transcriptionKey == row.transcriptionKey
                && abs($0.startTime - row.startTime) < 0.02 && abs($0.endTime - row.endTime) < 0.02
        }
    }

    /// Which of a line's words fall in a range. A word belongs to the side its
    /// middle is on.
    static func cut(_ row: TranscriptRow, start: Double, end: Double) -> DubLineCut? {
        let words = words(of: row)
        guard !words.isEmpty else { return nil }
        func join(_ words: some Sequence<TranscriptWord>) -> String {
            words.map { $0.word.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ")
        }
        func middle(_ word: TranscriptWord) -> Double { (word.start + word.end) / 2 }
        let heard = words.filter { middle($0) >= start && middle($0) < end }
        let before = words.filter { middle($0) < start }, after = words.contains { middle($0) >= end }
        func finishes(_ word: TranscriptWord?) -> Bool { word.map { TranscriptQATrim.endsSentence($0.word) } ?? true }
        return DubLineCut(heard: join(heard), sentence: join(words), before: !before.isEmpty, after: after,
                          midSentence: !finishes(before.last) || (after && !finishes(heard.last)))
    }

    /// A line's words with their times. Without word times every word gets an equal share.
    static func words(of row: TranscriptRow) -> [TranscriptWord] {
        var words = row.wordsJSON.flatMap { try? JSONDecoder().decode([TranscriptWord].self, from: Data($0.utf8)) } ?? []
        words.removeAll { $0.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if words.isEmpty || !words.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.end >= $0.start }) {
            let texts = row.text.split(whereSeparator: \.isWhitespace)
            let share = (row.endTime - row.startTime) / Double(max(1, texts.count))
            words = texts.enumerated().map { index, text in
                TranscriptWord(word: String(text), start: row.startTime + Double(index) * share,
                               end: row.startTime + Double(index + 1) * share)
            }
        }
        return words
    }

    // MARK: Translating

    static func prompt(_ phrases: [Phrase], language: String) -> String {
        let name = Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
        let items = phrases.enumerated().map { index, phrase in
            """
            \(index + 1). Whole sentence: \(phrase.asked?.sentence ?? "")
               Its translation: \(phrase.translation)
               HEARD (\(phrase.seconds.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US_POSIX")))) s): \(phrase.asked?.heard ?? "")
            """
        }.joined(separator: "\n")
        return """
        A video is dubbed into \(name) (\(language)). Each clip below plays only part of a spoken sentence, marked HEARD. \
        Translate only the HEARD words, the way a person would say them. The whole sentence and its translation are \
        context: never add what is said outside HEARD. Do not end on a word that leaves the listener hanging, such as \
        "that's where I": when the HEARD words trail off, drop the trailing words so the phrase sounds finished, \
        but always give at least one word. \
        Keep names and meaning. The speaker is seen talking for the seconds given: keep it short enough to say in them, \
        and do not summarize or drop what is said, so the voice lasts about as long.

        \(items)

        Reply with JSON only: {"texts": ["…", …]} with exactly \(phrases.count) entries, in the same order.
        """
    }

    /// Fills in every phrase still to translate: remembered, else asked
    /// once with the sentence as context, else translated on this Mac.
    /// What nobody could translate falls back to `DubPlanning`'s time slice.
    static func translated(_ found: Found, language: String, file: URL, ai: AIService,
                           onDevice: TranscriptTranslator.InstalledTranslation,
                           log: @escaping @Sendable (String) -> Void) async throws -> Found {
        var stored = load(file)
        var open: [String: Phrase] = [:]
        for phrase in found.values.flatMap(\.values) where phrase.text == nil {
            guard let cut = phrase.asked else { continue }
            let slot = key(cut, language: language)
            if stored[slot] == nil { open[slot] = phrase }
        }
        let slots = open.keys.sorted()
        if !slots.isEmpty {
            log("Translating \(slots.count) sentence\(slots.count == 1 ? "" : "s") cut by a clip…")
            var answers: [String: String] = [:]
            for offset in stride(from: 0, to: slots.count, by: 20) {
                let batch = Array(slots[offset..<min(offset + 20, slots.count)])
                do {
                    let reply = try await ai.call(prompt: prompt(batch.compactMap { open[$0] }, language: language),
                                                  task: .dubTranslation, timeout: 120, maximumAttempts: 2, thinkingBudget: 0, log: log)
                    if let texts = DubOverlayTranslation.parse(reply.text, count: batch.count) {
                        for (slot, text) in zip(batch, texts) { answers[slot] = text }
                    }
                } catch {
                    if error is CancellationError { throw error }
                    try Task.checkCancellation()
                    log("Cut sentences: the translator failed (\(error.userMessage)); using this Mac's translation")
                }
            }
            // Only answers made with the sentence as context are remembered.
            if !answers.isEmpty { try? remember(answers, file: file) }
            let missing = slots.filter { answers[$0] == nil }
            if !missing.isEmpty {
                let requests = missing.enumerated().compactMap { index, slot -> TranscriptRow? in
                    guard let phrase = open[slot], let cut = phrase.asked else { return nil }
                    return TranscriptRow(id: Int64(index), videoID: 0, language: phrase.spoken, isTranslation: false,
                        startTime: 0, endTime: phrase.seconds, text: cut.heard, originalText: nil, wordsJSON: nil,
                        provider: nil, model: nil)
                }
                do {
                    for (id, text) in try await onDevice(requests, language) where missing.indices.contains(Int(id)) {
                        answers[missing[Int(id)]] = text
                    }
                } catch {
                    if error is CancellationError { throw error }
                    try Task.checkCancellation()
                }
            }
            stored.merge(answers) { $1 }
        }
        try Task.checkCancellation()
        return filled(found, stored: stored, language: language)
    }

    /// Every phrase whose translation is known, with its words.
    static func filled(_ found: Found, stored: [String: String], language: String) -> Found {
        var result = found
        for (clip, phrases) in found {
            for (rowID, phrase) in phrases where phrase.text == nil {
                guard let cut = phrase.asked else { continue }
                result[clip]?[rowID]?.text = stored[key(cut, language: language)]
                    .map { phrase.spokenText($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        }
        return result
    }

    // MARK: Remembered translations

    static func key(_ cut: DubLineCut, language: String) -> String {
        let data = (try? JSONEncoder().encode([language.lowercased(), cut.sentence, cut.heard])) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Beside the profile's database, local to this Mac. The same cut always
    /// reads the same, so its voice is never bought twice.
    static func file(database: URL) -> URL {
        database.deletingLastPathComponent().appendingPathComponent("dub_phrases.json")
    }

    static func load(_ file: URL) -> [String: String] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    private static let writing = Mutex(())
    static let limit = 5_000

    static func remember(_ answers: [String: String], file: URL) throws {
        try writing.withLock { _ in
            var stored = load(file).merging(answers) { $1 }
            if stored.count > limit {
                for key in stored.keys.filter({ answers[$0] == nil }).prefix(stored.count - limit) { stored[key] = nil }
            }
            try JSONEncoder().encode(stored).write(to: file, options: .atomic)
        }
    }
}
