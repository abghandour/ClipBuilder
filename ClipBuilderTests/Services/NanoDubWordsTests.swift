import Foundation
import Testing
@testable import Clip_Builder

/// Dub words edited in Nano, or shortened to fit (December 29, 2026).
@Suite("Nano dub words")
struct NanoDubWordsTests {
    private static let long = "It's a good fight for me and I would like it a lot"

    private func original() throws -> TranscriptRow {
        let words = ["é", "uma", "luta", "boa", "pra", "mim", "eu", "gostaria", "não", "vou"].enumerated().map {
            TranscriptWord(word: $0.element, start: Double($0.offset), end: Double($0.offset) + 0.8)
        }
        return TranscriptRow(id: 1, videoID: 7, language: "pt", isTranslation: false, startTime: 0, endTime: 10,
            text: words.map(\.word).joined(separator: " "), originalText: nil,
            wordsJSON: String(decoding: try JSONEncoder().encode(words), as: UTF8.self), provider: nil, model: nil)
    }

    private func translated(_ text: String = long) -> TranscriptRow {
        TranscriptRow(id: 2, videoID: 7, language: "en-US", isTranslation: true, startTime: 0, endTime: 10,
            text: text, originalText: nil, wordsJSON: nil, provider: nil, model: nil)
    }

    private func edit(_ text: String, base: String = long) -> DubLineEdits.Edit { .init(text: text, base: base) }

    private func lines(_ clip: TimelineClip, row: TranscriptRow, edits: DubLineEdits.Stored) throws -> [DubLine] {
        let document = Fixtures.timelineDocument(clips: [clip])
        let rows = [clip.uid: [row]]
        let found = DubClipPhrases.find(document: document, rows: rows, originals: [clip.uid: [try original()]], language: "en-US")
        return DubPlanning.lines(document: document, rows: rows, turns: [:], settings: DubSettings(language: "en-US"),
            phrases: DubLineEdits.applied(to: found, document: document, rows: rows, language: "en-US", edits: edits))
    }

    @Test func theDubSaysTheEditedWords() throws {
        let clip = Fixtures.timelineClip(sourceStart: 0, duration: 10)
        let key = DubLineEdits.key(videoID: 7, rowStart: 0, rowEnd: 10, language: "en-US", cut: nil)
        let line = try #require(try lines(clip, row: translated(), edits: [key: edit("A good fight")]).first)
        #expect(line.text == "A good fight" && line.wordsEdit == "A good fight")
        #expect(DubLineEdits.key(line) == key)
        // The voice is bought for the new words, never cut from the old take.
        #expect(DubTakeStore.requestSource(line)?.text == "A good fight")
    }

    /// Part of a line is its own words: an edit there leaves the whole line alone.
    @Test func aCutLineHasItsOwnEdit() throws {
        let part = Fixtures.timelineClip(sourceStart: 0, duration: 4)
        let whole = DubLineEdits.key(videoID: 7, rowStart: 0, rowEnd: 10, language: "en-US", cut: nil)
        #expect(try lines(part, row: translated(), edits: [whole: edit("A good fight")]).first?.wordsEdit == nil)
        let cut = try #require(DubClipPhrases.cut(try original(), start: 0, end: 4))
        let key = DubLineEdits.key(videoID: 7, rowStart: 0, rowEnd: 10, language: "en-US", cut: cut)
        #expect(key != whole)
        let line = try #require(try lines(part, row: translated(), edits: [key: edit("Good fight")]).first)
        #expect(line.text == "Good fight" && DubLineEdits.key(line) == key)
    }

    @Test func aCorrectedTranscriptDropsTheEdit() throws {
        let clip = Fixtures.timelineClip(sourceStart: 0, duration: 10)
        let key = DubLineEdits.key(videoID: 7, rowStart: 0, rowEnd: 10, language: "en-US", cut: nil)
        let line = try #require(try lines(clip, row: translated("Another translation"), edits: [key: edit("A good fight")]).first)
        #expect(line.text == "Another translation" && line.wordsEdit == nil)
    }

    @Test func anEditAsksForANewCheck() {
        let rows = [translated()]
        let key = DubLineEdits.key(videoID: 7, rowStart: 0, rowEnd: 10, language: "en-US", cut: nil)
        func check(_ edits: DubLineEdits.Stored) -> String {
            NanoPassageCheck.key(0...10, language: "en-US", meaning: "en", original: "a", rows: rows, edits: edits)
        }
        #expect(check([:]) != check([key: edit("A good fight")]))
        #expect(check([:]) == check(["en-us|8|0.000-10.000|": edit("A good fight")]))
    }

    @Test func savedAndForgotten() async throws {
        let temp = try await TempDatabase()
        let file = DubLineEdits.file(database: temp.database.path)
        try DubLineEdits.save(["a": edit("x"), "b": edit("y")], file: file)
        #expect(try DubLineEdits.save(["a": nil], file: file) == ["b": edit("y")])
        #expect(DubLineEdits.load(file) == ["b": edit("y")])
        // An unreadable file is kept before it is written over: it holds the user's words.
        try Data("{".utf8).write(to: file)
        #expect(try DubLineEdits.save(["c": edit("z")], file: file) == ["c": edit("z")])
        let aside = file.deletingLastPathComponent().appendingPathComponent(KeptFile.folderName)
        let kept = try #require(try FileManager.default.contentsOfDirectory(at: aside, includingPropertiesForKeys: nil).first)
        #expect(try Data(contentsOf: kept) == Data("{".utf8))
    }

    @Test func aLaterReviewWins() throws {
        let clip = Fixtures.timelineClip(sourceStart: 0, duration: 10)
        let key = DubLineEdits.key(videoID: 7, rowStart: 0, rowEnd: 10, language: "en-US", cut: nil)
        let edits = [key: edit("A good fight")]
        var line = try #require(try lines(clip, row: translated(), edits: edits).first)
        #expect(DubLineEdits.reviewed([line], edits: edits).isEmpty)
        line.text = "A great fight"
        #expect(DubLineEdits.reviewed([line], edits: edits) == [key: edit("A great fight")])
        var renamed = DubLineEdits.renamed(line, edits: edits)
        #expect(renamed.wordsEdit == "A great fight")
        // And once more, from the finished reel.
        renamed.text = "An epic fight"
        #expect(DubLineEdits.reviewed([renamed], edits: [key: edit("A great fight")]) == [key: edit("An epic fight")])
    }

    /// Without the original's words, a trimmed line is told by its times.
    @Test func aTrimmedLineWithNoOriginalCanBeEdited() throws {
        let clip = Fixtures.timelineClip(sourceStart: 0, duration: 6)
        let document = Fixtures.timelineDocument(clips: [clip]), rows = [clip.uid: [translated()]]
        func lines(_ edits: DubLineEdits.Stored) -> [DubLine] {
            DubPlanning.lines(document: document, rows: rows, turns: [:], settings: DubSettings(language: "en-US"),
                phrases: DubLineEdits.applied(to: [:], document: document, rows: rows, language: "en-US", edits: edits))
        }
        let key = try #require(lines([:]).first.flatMap(DubLineEdits.key))
        #expect(key != DubLineEdits.key(videoID: 7, rowStart: 0, rowEnd: 10, language: "en-US", cut: nil))
        #expect(lines([key: edit("Good fight")]).map(\.text) == ["Good fight"])
        // Edited, it keeps its own name: it can be changed again and taken back.
        #expect(lines([key: edit("Good fight")]).first.flatMap(DubLineEdits.key) == key)
        // Split by a pause, its pieces share the edit.
        let first = Fixtures.timelineClip(sourceStart: 0, duration: 3)
        var second = Fixtures.timelineClip(sourceStart: 3, duration: 3, startTime: 3)
        second.originKey = first.originKey
        second.videoFile = first.videoFile
        let split = Fixtures.timelineDocument(clips: [first, second])
        let both = [first.uid: [translated()], second.uid: [translated()]], edits = [key: edit("Good fight")]
        let pieces = DubPlanning.lines(document: split, rows: both, turns: [:], settings: DubSettings(language: "en-US"),
            phrases: DubLineEdits.applied(to: DubClipPhrases.find(document: split, rows: both, originals: [:], language: "en-US"),
                                          document: split, rows: both, language: "en-US", edits: edits))
        #expect(pieces.map(\.text) == ["Good", "fight"] && pieces.allSatisfy { DubLineEdits.key($0) == key })
        // A piece too short for a word of the translation still says its share.
        let short = Fixtures.timelineClip(sourceStart: 0, duration: 0.6)
        var rest = Fixtures.timelineClip(sourceStart: 0.6, duration: 5.4, startTime: 0.6)
        rest.originKey = short.originKey
        rest.videoFile = short.videoFile
        let uneven = Fixtures.timelineDocument(clips: [short, rest])
        let rowsOf = [short.uid: [translated()], rest.uid: [translated()]]
        func said(_ edits: DubLineEdits.Stored) -> String {
            DubPlanning.lines(document: uneven, rows: rowsOf, turns: [:], settings: DubSettings(language: "en-US"),
                phrases: DubLineEdits.applied(to: DubClipPhrases.find(document: uneven, rows: rowsOf, originals: [:], language: "en-US"),
                                              document: uneven, rows: rowsOf, language: "en-US", edits: edits)).map(\.text).joined(separator: " ")
        }
        #expect(said([key: edit("Good fight for all of us")]) == "Good fight for all of us")
        #expect(said([:]) == lines([:]).first?.text)
        #expect(DubLineEdits.words(in: 0...6, language: "en-US", rows: [translated()], edits: [key: edit("Good fight")]) == ["Good fight"])
    }

    /// Dropped from the whole passage, a line is not said by one of its pieces.
    @Test(arguments: [1.5, 0, -0.5]) func aPieceDoesNotSayALineItsPassageDrops(split: Double) {
        let first = Fixtures.timelineClip(sourceStart: -10, duration: 10 + split)
        var second = Fixtures.timelineClip(sourceStart: split, duration: 3 - split, startTime: 10 + split)
        second.originKey = first.originKey
        second.videoFile = first.videoFile
        let document = Fixtures.timelineDocument(clips: [first, second])
        let rows = [first.uid: [translated()], second.uid: [translated()]]
        let whole = DubLineEdits.key(videoID: 7, rowStart: 0, rowEnd: 10, language: "en-US", cut: nil)
        let found = DubLineEdits.applied(to: DubClipPhrases.find(document: document, rows: rows, originals: [:], language: "en-US"),
                                         document: document, rows: rows, language: "en-US", edits: [whole: edit("Good fight")])
        #expect(DubPlanning.lines(document: document, rows: rows, turns: [:], settings: DubSettings(language: "en-US"), phrases: found).isEmpty)
        // Nor does the passage in one piece, for an edit made on a shorter one.
        let short = [DubLineEdits.key(translated(), phrase: nil, start: 0, end: 3): edit("Good fight")]
        #expect(DubLineEdits.words(in: -10...3, language: "en-US", rows: [translated()], edits: short).isEmpty)
        #expect(DubLineEdits.words(in: 0...3, language: "en-US", rows: [translated()], edits: short) == ["Good fight"])
    }

    /// The next line's edit is not this passage's, though its ends touch.
    @Test func anEditIsNotReadIntoThePassageBefore() throws {
        let whole = DubLineEdits.key(videoID: 7, rowStart: 0, rowEnd: 10, language: "en-US", cut: nil)
        #expect(DubLineEdits.words(in: -5...0.2, language: "en-US", rows: [try original(), translated()], edits: [whole: edit("x")]).isEmpty)
        #expect(DubLineEdits.words(in: -5...10, language: "en-US", rows: [try original(), translated()], edits: [whole: edit("x")]) == ["x"])
    }

    /// Leaving in any way keeps the words, in the profile they were typed in.
    @MainActor @Test func typedWordsAreSavedWhenTheProfileChanges() async throws {
        let temp = try await TempDatabase()
        let file = DubLineEdits.file(database: await temp.database.path)
        let nano = NanoModel()
        var draft = NanoWordsDraft(passage: UUID(), language: "en-US", file: file, lines: [line("a", "One", seconds: 3)])
        draft.texts["a"] = "Two"
        nano.wordsDraft = draft
        nano.reset(generation: 9)
        #expect(nano.wordsDraft == nil && nano.lineEdits.isEmpty)
        #expect(DubLineEdits.load(file)["a"]?.text == "Two")
    }

    // MARK: Time

    @Test func rushedAndTooLong() {
        // 100 letters: 8 s at normal speed.
        let text = String(repeating: "a", count: 100)
        #expect(NanoDubWords.fit(text, in: 8) == .fits && NanoDubWords.fit(text, in: 6.5) == .fits)
        guard case .rushed(let share) = NanoDubWords.fit(text, in: 6) else { Issue.record("not rushed"); return }
        #expect(abs(share - 1.0 / 3) < 0.01)
        guard case .over(let seconds) = NanoDubWords.fit(text, in: 4) else { Issue.record("not over"); return }
        #expect(seconds > 1 && seconds < 2)
        // One word over by a moment is not worth a warning.
        #expect(NanoDubWords.fit("Exhaustion.", in: 0.65) == .fits)
        // The worst line speaks for the passage.
        #expect(NanoDubWords.problem([(text, 8), (text, 4)]) == NanoDubWords.message(.over(seconds)))
        #expect(NanoDubWords.problem([(text, 8)]) == nil)
    }

    private func line(_ id: String, _ text: String, seconds: Double) -> NanoDubWords.Line {
        .init(id: id, text: text, base: text, original: "o", seconds: seconds, edit: nil)
    }

    @Test func shorteningMustShorten() {
        let one = line("a", "I know that it is not, that a beer does not throw away a week", seconds: 2)
        #expect(NanoDubWords.tooLong([one, line("b", "Yes", seconds: 5)]).map(\.id) == ["a"])
        #expect(NanoDubWords.wordLimit(one) < one.text.split(separator: " ").count)
        #expect(NanoDubWords.shortened(#"{"texts": ["One beer won't ruin a week"]}"#, lines: [one]) == ["a": "One beer won't ruin a week"])
        #expect(NanoDubWords.shortened(#"{"texts": ["\#(one.text) at all, ever"]}"#, lines: [one]) == nil)
        #expect(NanoDubWords.shortened(#"{"texts": []}"#, lines: [one]) == nil)
    }

    @Test func aDubOverTooSoonIsSaidMoreFully() {
        let text = "I just want to be the best in my category"
        var short = line("a", text, seconds: 6)
        // How long the original speaks is not known: no opinion.
        #expect(NanoDubWords.problem([short]) == nil && NanoDubWords.tooShort([short]).isEmpty)
        short.spoken = DubPacing(spoken: [0..<5.5])
        guard case .short(let left) = NanoDubWords.fit(text, in: 6, spoken: short.spoken) else { Issue.record("not short"); return }
        #expect(left > 2 && left < 3.5)
        #expect(NanoDubWords.problem([short]) == NanoDubWords.message(.short(left)))
        #expect(NanoDubWords.tooShort([short]).map(\.id) == ["a"] && NanoDubWords.tooLong([short]).isEmpty)
        // Slowing makes up for a little.
        #expect(NanoDubWords.fit(text, in: 6, spoken: DubPacing(spoken: [0..<3.5])) == .fits)
        // A pause of the original is filled by one of the dub, when it has one.
        let paused = DubPacing(spoken: [0..<1.8, 4..<5.8])
        #expect(NanoDubWords.fit(text, in: 6, spoken: paused) != .fits)
        #expect(NanoDubWords.fit("I just want to be the best, in my category", in: 6, spoken: paused) == .fits)
        #expect(NanoDubWords.wordGoal(short) > text.split(separator: " ").count)
        #expect(NanoDubWords.wordGoal(short) <= NanoDubWords.wordLimit(short))
        // Too long is said first.
        let long = line("b", "I know that it is not, that a beer does not throw away a week", seconds: 1)
        #expect(NanoDubWords.problem([short, long]) == NanoDubWords.problem([long]))
        let fuller = "I just want to be the best fighter there is in my category"
        #expect(NanoDubWords.lengthened(#"{"texts": ["\#(fuller)"]}"#, lines: [short]) == ["a": fuller])
        // Not longer, or too long to say.
        #expect(NanoDubWords.lengthened(#"{"texts": ["I want to be the best"]}"#, lines: [short]) == nil)
        let endless = Array(repeating: fuller, count: 4).joined(separator: " ")
        #expect(NanoDubWords.lengthened(#"{"texts": ["\#(endless)"]}"#, lines: [short]) == nil)
        // Of several versions, the one that fits.
        #expect(NanoDubWords.lengthened(#"{"texts": [["\#(endless)", "\#(fuller)", "I want to be the best"]]}"#, lines: [short]) == ["a": fuller])
        #expect(NanoDubWords.lengths(short) == NanoDubWords.lengths(short).sorted())
        // One of two is better than none.
        var other = short
        other.id = "c"
        #expect(NanoDubWords.lengthened(#"{"texts": ["Me", "\#(fuller)"]}"#, lines: [short, other]) == ["c": fuller])
    }

    @Test func onlyChangedLinesAreSaved() {
        var draft = NanoWordsDraft(passage: UUID(), language: "en-US", file: URL(fileURLWithPath: "/tmp/none.json"), lines: [line("a", "One", seconds: 3), line("b", "Two", seconds: 3)])
        #expect(draft.changes.isEmpty && draft.isComplete)
        draft.texts["b"] = " Three  words now "
        #expect(draft.changes == ["b": .init(text: "Three words now", base: "Two")])
        draft.texts["a"] = " "
        #expect(!draft.isComplete)
    }
}
