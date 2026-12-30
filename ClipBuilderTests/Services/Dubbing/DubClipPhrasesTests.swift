import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

/// A dubbed reel stopped mid-sentence ("So that's where I…") and left an
/// answer silent, because translations have no word times (December 29, 2026).
struct DubClipPhrasesTests {
    private static let words = ["é", "uma", "luta", "boa", "pra", "mim", "eu", "gostaria", "não", "vou"]
    private static let translation = "It's a good fight for me, I would like it, I'm not going to"

    /// A ten-word line over 0–10 s, one word a second, and its translation.
    private func original(words: [TranscriptWord]? = nil) throws -> TranscriptRow {
        let words = words ?? Self.words.enumerated().map {
            TranscriptWord(word: $0.element, start: Double($0.offset), end: Double($0.offset) + 0.8)
        }
        return TranscriptRow(id: 1, videoID: 7, language: "pt", isTranslation: false, startTime: 0, endTime: 10,
            text: Self.words.joined(separator: " "), originalText: nil,
            wordsJSON: String(decoding: try JSONEncoder().encode(words), as: UTF8.self), provider: nil, model: nil)
    }

    private func translated(id: Int64 = 2) -> TranscriptRow {
        TranscriptRow(id: id, videoID: 7, language: "en-US", isTranslation: true, startTime: 0, endTime: 10,
            text: Self.translation, originalText: nil, wordsJSON: nil, provider: nil, model: nil)
    }

    private func find(_ clips: [TimelineClip], original: TranscriptRow?) -> DubClipPhrases.Found {
        DubClipPhrases.find(document: Fixtures.timelineDocument(clips: clips),
            rows: Dictionary(uniqueKeysWithValues: clips.map { ($0.uid, [translated()]) }),
            originals: Dictionary(uniqueKeysWithValues: clips.map { ($0.uid, original.map { [$0] } ?? []) }), language: "en-US")
    }

    private func lines(_ clips: [TimelineClip], _ found: DubClipPhrases.Found) -> [DubLine] {
        DubPlanning.lines(document: Fixtures.timelineDocument(clips: clips),
            rows: Dictionary(uniqueKeysWithValues: clips.map { ($0.uid, [translated()]) }), turns: [:],
            settings: DubSettings(language: "en-US"), phrases: found)
    }

    @Test func theOriginalsWordTimesSayWhatIsHeard() throws {
        let clip = Fixtures.timelineClip(sourceStart: 2, duration: 3)
        let cut = try #require(find([clip], original: original())[clip.uid]?[2]?.cut)
        #expect(cut.heard == "luta boa pra")
        #expect(cut.before && cut.after && cut.isCut)
        #expect(cut.sentence == Self.words.joined(separator: " "))
        // A word belongs to the side its middle is on.
        let edge = try #require(DubClipPhrases.cut(original(), start: 2.3, end: 4.5))
        #expect(edge.heard == "luta boa pra")
        #expect(DubClipPhrases.cut(try original(), start: 2.5, end: 4.3)?.heard == "boa")
    }

    /// The answer at the end of a clip: 1.6 s of a 10 s line, a third of
    /// the clip. It used to be left out, silent.
    @Test func aShortStartOfALongLineIsDubbed() throws {
        let clip = Fixtures.timelineClip(sourceStart: -3, duration: 4.6)
        #expect(lines([clip], [:]).isEmpty)
        var found = find([clip], original: try original())
        #expect(found[clip.uid]?[2]?.cut?.heard == "é uma")
        #expect(found[clip.uid]?[2]?.text == nil)
        found[clip.uid]?[2]?.text = "It's a fight"
        let line = try #require(lines([clip], found).first)
        #expect(line.text == "It's a fight" && line.plannedText == line.text)
        #expect(line.cut?.after == true && line.cut?.before == false)
        #expect(line.start == 3 && abs(line.duration - 1.6) < 1e-9)
        // The voice is bought for this span and wording, not sliced from the whole line's.
        let source = try #require(DubTakeStore.requestSource(line))
        #expect(source.text == "It's a fight" && source.rowStart == 0 && abs(source.rowEnd - 1.6) < 1e-9)
    }

    /// Trimming only the quiet at the end must not drop the last words.
    @Test func aLineWithEveryWordHeardIsSaidWhole() throws {
        let clip = Fixtures.timelineClip(sourceStart: 0, duration: 9.8)
        #expect(lines([clip], [:]).first?.text != Self.translation)
        let line = try #require(lines([clip], find([clip], original: try original())).first)
        #expect(line.text == Self.translation && line.cut?.isCut == false)
    }

    @Test func aClippedSyllableOrAPauseSaysNothing() throws {
        let syllable = Fixtures.timelineClip(sourceStart: -4, duration: 4.4)
        #expect(lines([syllable], find([syllable], original: try original())).isEmpty)
        let gap = [TranscriptWord(word: "é", start: 0, end: 1), TranscriptWord(word: "vou", start: 9, end: 10)]
        let pause = Fixtures.timelineClip(sourceStart: 2, duration: 5)
        #expect(lines([pause], find([pause], original: try original(words: gap))).isEmpty)
    }

    @Test func wholeLinesAndLinesWithNoOriginalAreLeftAlone() throws {
        let whole = Fixtures.timelineClip(sourceStart: -1, duration: 12)
        #expect(find([whole], original: try original()).isEmpty)
        let part = Fixtures.timelineClip(sourceStart: 0, duration: 5)
        #expect(find([part], original: nil).isEmpty)
        var other = try original(); other.transcriptionKey = "another transcript"
        #expect(find([part], original: other).isEmpty)
    }

    /// A pause splits one kept clip: the sentence goes on across the
    /// pieces, so it is not cut, and the small first piece is not dropped.
    @Test func piecesOfOneClipShareTheirSentence() throws {
        var first = Fixtures.timelineClip(sourceStart: -8, duration: 10.5)
        var second = Fixtures.timelineClip(sourceStart: 2.5, duration: 7.5, startTime: 12)
        second.originKey = first.originKey
        second.videoFile = first.videoFile
        let found = find([first, second], original: try original())
        let both = lines([first, second], found)
        #expect(both.count == 2 && both.allSatisfy { $0.cut == nil })
        #expect(both.first?.clipUID == first.uid && both.first?.text.hasPrefix("It's a") == true)
        // Two kept clips that touch are two cuts.
        first.originKey = "another"
        #expect(find([first, second], original: try original())[first.uid]?[2]?.cut?.isCut == true)
    }

    /// A camera cut inside a passage that stops mid-sentence: the words are
    /// translated once for the passage, as step 3 showed them, and shared out.
    @Test func piecesOfACutPassageShareItsTranslation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("phrases-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (length, seam) in [(6.0, 3.0), (3.0, 0.7)] {
            let whole = Fixtures.timelineClip(sourceStart: 0, duration: length)
            let first = Fixtures.timelineClip(sourceStart: 0, duration: seam)
            var second = Fixtures.timelineClip(sourceStart: seam, duration: length - seam, startTime: seam)
            second.originKey = first.originKey
            second.videoFile = first.videoFile
            let stub = CaptionTranslationStub()
            let ai = stub.service { _, _ in #"{"texts": ["It is a good fight for me today"]}"# }
            func said(_ clips: [TimelineClip]) async throws -> [DubLine] {
                let found = try await DubClipPhrases.translated(find(clips, original: try original()), language: "en-US",
                    file: DubClipPhrases.file(database: folder.appendingPathComponent("\(length).db")), ai: ai,
                    onDevice: { _, _ in [:] }, log: { _ in })
                return lines(clips, found)
            }
            let shown = try await said([whole]).map(\.text).joined(separator: " ")
            let pieces = try await said([first, second])
            #expect(shown == "It is a good fight for me today")
            #expect(pieces.map(\.text).joined(separator: " ") == shown && pieces.count == 2)
            #expect(pieces.allSatisfy { $0.cut?.isCut == true } && pieces[0].cut?.heard != pieces[1].cut?.heard)
            #expect(stub.calls().count == 1)
        }
    }

    @Test func partsThatTouchTakeEveryWordOnce() {
        let text = "one two three four five six seven"
        for seam in stride(from: 0.0, through: 1, by: 0.07) {
            let parts = [DubClipPhrases.share(text, 0..<seam), DubClipPhrases.share(text, seam..<1)].filter { !$0.isEmpty }
            #expect(parts.joined(separator: " ") == text)
        }
    }

    @Test func theTranslatorIsAskedOnceWithTheSentenceAsContext() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("phrases-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = DubClipPhrases.file(database: folder.appendingPathComponent("a.db"))
        let clip = Fixtures.timelineClip(sourceStart: 0, duration: 4)
        let found = find([clip], original: try original())
        let prompt = DubClipPhrases.prompt(found.values.flatMap(\.values), language: "en-US")
        #expect(prompt.contains("HEARD (4.0 s): é uma luta boa") && prompt.contains(Self.translation))
        let stub = CaptionTranslationStub()
        let ai = stub.service { _, _ in #"{"texts": ["It's a good fight"]}"# }
        for _ in 0..<2 {
            let result = try await DubClipPhrases.translated(found, language: "en-US", file: file, ai: ai,
                onDevice: { _, _ in Issue.record("The translator answered"); return [:] }, log: { _ in })
            #expect(result[clip.uid]?[2]?.text == "It's a good fight")
        }
        #expect(stub.calls().count == 1)
    }

    /// An unusable answer: this Mac translates the words heard, and that
    /// weaker translation is not remembered.
    @Test func thisMacTranslatesWhenTheTranslatorCannot() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("phrases-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let clip = Fixtures.timelineClip(sourceStart: 0, duration: 4)
        let found = find([clip], original: try original())
        let asked = Mutex<[TranscriptRow]>([])
        let ai = CaptionTranslationStub().service { _, _ in "sorry" }
        let result = try await DubClipPhrases.translated(found, language: "en-US", file: file, ai: ai,
            onDevice: { rows, _ in
                asked.withLock { $0 = rows }
                return Dictionary(uniqueKeysWithValues: rows.map { ($0.id, "A good fight") })
            }, log: { _ in })
        #expect(result[clip.uid]?[2]?.text == "A good fight")
        #expect(asked.withLock { $0.map(\.text) } == ["é uma luta boa"])
        #expect(asked.withLock { $0.map(\.language) } == ["pt"])
        #expect(DubClipPhrases.load(file).isEmpty)
        // Nobody could: the slice by time is better than silence.
        let none = try await DubClipPhrases.translated(found, language: "en-US", file: file, ai: ai,
            onDevice: { _, _ in [:] }, log: { _ in })
        #expect(lines([clip], none).first?.text.isEmpty == false)
    }

    @Test func aCutLineKeepsItsWordsWhenTheWholeLineWasReviewed() async throws {
        let temp = try await TempDatabase()
        let video = try await temp.seedVideo()
        let source = DubTakeSource(videoID: video, transcriptionKey: "k", rowStart: 0, rowEnd: 10, language: "en-US",
                                   text: Self.translation)
        try await temp.database.upsertDubTake(DubTake(id: "take", source: source, speakerKey: "alice",
            text: "Reworded whole sentence that is long", voice: "elevenlabs:v", model: "m", settingsHash: "h",
            audioFile: "take.caf", alignment: nil, edited: true))
        func line(cut: Bool) -> DubLine {
            var line = DubLine(clipUID: UUID(), speakerKey: "unknown", voice: "v", text: "It's a good fight",
                sourceStart: 0, sourceEnd: cut ? 4 : 9.8, start: 0, duration: 4, takeSource: source)
            line.cut = DubLineCut(heard: "é uma luta boa", sentence: "é uma luta boa pra mim", before: false, after: cut)
            return line
        }
        let reviewed = try await DubTakeStore.applyingReviews([line(cut: true), line(cut: false)], database: temp.database)
        #expect(reviewed.map(\.text) == ["It's a good fight", "Reworded whole sentence that is long"])
        #expect(reviewed.allSatisfy { $0.speakerKey == "alice" })
    }

    @Test func preparingADubTranslatesTheWordsHeard() async throws {
        let temp = try await TempDatabase()
        let video = try await temp.seedVideo()
        let scenes = try await temp.database.fetchScenes(includeExcluded: true)
        var clip = TimelineClip(); clip.sceneID = try #require(scenes.first).id
        clip.sourceStart = 0; clip.duration = 4
        let words = Self.words.enumerated().map {
            TranscriptWord(word: $0.element, start: Double($0.offset), end: Double($0.offset) + 0.8)
        }
        try await temp.database.replaceTranscripts(videoID: video, transcriptionKey: "dub", language: "pt",
            isTranslation: false, segments: [.init(start: 0, end: 10, text: Self.words.joined(separator: " "), words: words)],
            provider: "fixture", model: nil)
        let ai = CaptionTranslationStub().service { _, _ in #"{"texts": ["It's a good fight"]}"# }
        let prepared = try await DubPreparation.prepare(document: Fixtures.timelineDocument(clips: [clip]), scenes: scenes,
            settings: .init(language: "en-US"), database: temp.database, ai: ai,
            speech: .init(voices: { _ in [.init(identifier: "v", language: "en-US", name: "V")] },
                          synthesize: { _, _, _ in URL(fileURLWithPath: "/tmp/v.caf") }, duration: { _ in 1 }),
            onDevice: { rows, _ in Dictionary(uniqueKeysWithValues: rows.map { ($0.id, Self.translation) }) })
        #expect(prepared.lines.map(\.text) == ["It's a good fight"])
        #expect(prepared.lines.first?.cut?.heard == "é uma luta boa")

        // Words the user gives it in Nano are said instead, and nothing is asked again.
        let line = try #require(prepared.lines.first)
        try DubLineEdits.save([try #require(DubLineEdits.key(line)):
            .init(text: "Good fight", base: try #require(line.takeSource).text)], file: DubLineEdits.file(database: temp.database.path))
        let edited = try await DubPreparation.prepare(document: Fixtures.timelineDocument(clips: [clip]), scenes: scenes,
            settings: .init(language: "en-US"), database: temp.database,
            ai: CaptionTranslationStub().service { _, _ in Issue.record("asked again"); return "" },
            speech: .init(voices: { _ in [.init(identifier: "v", language: "en-US", name: "V")] },
                          synthesize: { _, _, _ in URL(fileURLWithPath: "/tmp/v.caf") }, duration: { _ in 1 }),
            onDevice: { _, _ in [:] })
        #expect(edited.lines.map(\.text) == ["Good fight"] && edited.lines.first?.wordsEdit == "Good fight")
    }
}
