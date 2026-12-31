import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

struct DubPassagesTests {
    private func line(_ id: String, original: String = "a faixa branca chega", seconds: Double = 4, edit: DubLineEdits.Edit? = nil,
                      paid: Bool = false, pause: Double = 0) -> DubPassages.Line {
        .init(id: id, speaker: "alice", original: original, now: "The white band arrives", base: "The white band arrives", seconds: seconds,
              pause: pause, edit: edit, paid: paid)
    }

    @Test func onlyUntouchedUnpaidLinesAreTranslatedByThemselves() {
        let typed = DubLineEdits.Edit(text: "x", base: "b"), short = DubLineEdits.Edit(text: "x", base: "b", shortened: true, translated: "y")
        let whole = DubLineEdits.Edit(text: "y", base: "b", translated: "y")
        #expect(typed.isTyped && !short.isTyped && whole.isTranslation && !whole.isTyped)
        #expect(DubPassages.wants(line("a"), again: false))
        for kept in [line("a", edit: typed), line("a", edit: short), line("a", edit: whole), line("a", paid: true)] {
            #expect(!DubPassages.wants(kept, again: false))
        }
        #expect(DubPassages.wants(line("a", paid: true), again: true) && DubPassages.wants(line("a", edit: whole), again: true))
        #expect(!DubPassages.wants(line("a", edit: typed), again: true))
        var asked = line("a"); asked.keepsTranscript = true
        #expect(!DubPassages.wants(asked, again: false) && DubPassages.wants(asked, again: true))
        // An edit saved before passages were translated still reads.
        let old = #"{"text":"x","base":"b","shortened":true}"#
        #expect((try? JSONDecoder().decode(DubLineEdits.Edit.self, from: Data(old.utf8)))?.isTyped == false)
    }

    @Test func thePromptHoldsTheWholePassage() {
        let words = [DubWord(term: "faixa branca", spokenIn: "pt", says: ["en": "white belt"])]
        let passage = DubPassages.Passage(lines: [line("a", pause: 1.2), line("b", original: "UFC", paid: true)], before: "antes", after: "depois")
        let text = DubPassages.prompt([(passage, ["a"])], language: "en-US", spoken: "pt", names: ["alice": "Alice Pereira"], words: words)
        #expect(text.contains("1. [Alice Pereira, 4.0 s: about") && text.contains("(pause 1.2 s)"))
        #expect(text.contains("already translated] UFC => The white band arrives"))
        #expect(text.contains("- faixa branca => white belt") && text.contains("exactly 1 entries"))
        #expect(text.contains("Said before it (context only): antes") && text.contains("Said after it (context only): depois"))
        #expect(!text.contains("An editor was told"))
        let told = DubPassages.prompt([(passage, ["a"])], language: "en-US", spoken: "pt", names: [:], words: [], remark: "It is a belt.")
        #expect(told.contains("Today the dub says: The white band arrives") && told.contains("It is a belt."))
        let goal = DubPassages.wordGoal(line("a", seconds: 4))
        #expect(goal.about >= 4 && goal.about <= goal.most)
    }

    @Test func plainFaultsAreFoundWithoutAsking() {
        let words = [DubWord(term: "faixa branca", spokenIn: "pt", says: ["en": "white belt"])]
        func flaws(_ text: String, _ original: String) -> Int {
            DubPassages.flaws(text, of: line("a", original: original), language: "en-US", words: words).count
        }
        #expect(flaws("The white belt arrives.", "a faixa branca chega") == 0)
        #expect(flaws("The white band arrives.", "a faixa branca chega") == 1)
        #expect(flaws("Eu ganhei a luta", "eu ganhei a luta") == 1 && flaws("UFC Rio", "UFC Rio") == 0)
        #expect(flaws("And then I...", "e aí eu") == 1 && flaws("And then I—", "e aí eu") == 1)
        #expect(flaws("I lost twenty kilos.", "perdi 20 quilos") == 0 && flaws("I lost 20 kilos.", "perdi 20 quilos") == 0)
        #expect(flaws("I lost weight.", "perdi 20 quilos") == 1)
        #expect(DubPassages.numbers(in: "1.000 pessoas às 10:00, 2.5 kg, 20.") == ["1000", "20"])
        #expect(flaws("1,000 people came at ten.", "1.000 pessoas às 10:00") == 0 && flaws("People came.", "1.000 pessoas") == 1)
    }

    @Test func aFaultyLineIsAskedOnceMoreAndOnlyKeptWhenBetter() async throws {
        let passage = DubPassages.Passage(lines: [line("a", original: "perdi 20 quilos"), line("b", original: "e ganhei")])
        for (second, kept) in [("I lost twenty kilos.", "I lost twenty kilos."), ("I lost a lot.", "I lost weight.")] {
            let stub = CaptionTranslationStub()
            let ai = stub.service { call, _ in
                call == 0 ? #"{"texts": ["I lost weight.", "And I won."]}"# : #"{"texts": ["\#(second)"]}"#
            }
            let edits = try await DubPassages.translate([passage], language: "en", spoken: "pt", words: [], again: false, ai: ai, log: { _ in })
            #expect(edits["a"]?.text == kept && edits["b"]?.text == "And I won.")
            let calls = stub.calls().map { $0.texts.joined(separator: "\n") }
            #expect(calls.count == 2 && calls[1].contains("does not say the number 20") && calls[1].contains("=> And I won."))
        }
    }

    @Test func passagesStayWholeUpToOneCall() {
        let lines = { (name: String, count: Int) in DubPassages.Passage(lines: (0..<count).map { self.line("\(name)\($0)") }) }
        let batches = DubPassages.batches([lines("a", 25), lines("b", 25), lines("c", 10), lines("d", 0)], again: false)
        #expect(batches.map { $0.map(\.wanted.count) } == [[25], [25, 10]])
        #expect(DubPassages.batches([lines("a", 90)], again: false).map { $0.map(\.wanted.count) } == [[40], [40], [10]])
    }

    private func seeded(_ temp: TempDatabase) async throws -> (Int64, TimelineDocument) {
        let video = try await temp.seedVideo()
        try await temp.database.replaceTranscripts(videoID: video, transcriptionKey: "k", language: "pt", isTranslation: false,
            segments: [.init(start: 0, end: 4, text: "Chega uma faixa branca.", words: nil), .init(start: 4, end: 8, text: "Vai na Alice.", words: nil)],
            provider: "fixture", model: nil)
        try await temp.database.replaceTranscripts(videoID: video, transcriptionKey: "k", language: "en", isTranslation: true,
            segments: [.init(start: 0, end: 4, text: "A white band arrives.", words: nil), .init(start: 4, end: 8, text: "Goes on Alice.", words: nil)],
            provider: "apple", model: nil)
        return (video, TimelineDocument())
    }

    private func passages(_ temp: TempDatabase, _ video: Int64) async throws -> [DubPassages.Passage] {
        let all = try await temp.database.fetchTranscripts(videoID: video)
        let clip = NanoClip(start: 0, end: 8)
        return try await DubPassages.read(document: NanoDubWords.document([clip], path: nil), rows: [clip.id: all.filter(\.isTranslation)],
            originals: [clip.id: all.filter { !$0.isTranslation }], language: "en",
            edits: DubLineEdits.load(DubLineEdits.file(database: temp.database.path)), database: temp.database, lipSynced: [])
    }

    private func ensure(_ temp: TempDatabase, _ video: Int64, reply: String, again: Bool = false,
                        words: [DubWord] = []) async throws -> (DubLineEdits.Stored, [String]) {
        let all = try await temp.database.fetchTranscripts(videoID: video)
        let clip = NanoClip(start: 0, end: 8)
        let stub = CaptionTranslationStub()
        let edits = try await DubPassages.ensure(document: NanoDubWords.document([clip], path: nil), rows: [clip.id: all.filter(\.isTranslation)],
            originals: [clip.id: all.filter { !$0.isTranslation }], language: "en", words: words, again: again,
            ai: stub.service { _, _ in reply }, database: temp.database, log: { _ in })
        return (edits, stub.calls().map { $0.texts.joined(separator: "\n") })
    }

    /// The transcript never changes, paid and typed words never do by
    /// themselves, and the AI is asked once.
    @Test func wordsAreKeptApartFromTheTranscript() async throws {
        let temp = try await TempDatabase()
        let (video, _) = try await seeded(temp)
        let before = try await passages(temp, video)
        #expect(before.count == 1 && before[0].lines.map(\.original) == ["Chega uma faixa branca.", "Vai na Alice."])
        #expect(before[0].lines.map(\.seconds) == [4, 4])
        let (edits, _) = try await ensure(temp, video, reply: #"{"texts": ["A white belt shows up.", "Goes with Alice."]}"#)
        #expect(Set(edits.values.map(\.text)) == ["A white belt shows up.", "Goes with Alice."] && edits.values.allSatisfy(\.isTranslation))
        #expect(try await temp.database.fetchTranscripts(videoID: video).filter(\.isTranslation).map(\.text) == ["A white band arrives.", "Goes on Alice."])
        #expect(try await ensure(temp, video, reply: "never asked").1.isEmpty)
        // Typed words stay when it is translated again.
        let first = try #require(before[0].lines.first)
        try DubLineEdits.save([first.id: .init(text: "A novice comes in.", base: first.base)], file: DubLineEdits.file(database: temp.database.path))
        let (again, _) = try await ensure(temp, video, reply: #"{"texts": ["She goes with Alice."]}"#, again: true)
        #expect(Set(again.values.map(\.text)) == ["A novice comes in.", "She goes with Alice."])
        // A reply that misses a line changes nothing.
        await #expect(throws: (any Error).self) { try await ensure(temp, video, reply: #"{"texts": []}"#, again: true) }
        #expect(DubLineEdits.load(DubLineEdits.file(database: temp.database.path)) == again)
    }

    @Test func aPaidVoiceKeepsItsWords() async throws {
        let temp = try await TempDatabase()
        let (video, _) = try await seeded(temp)
        let source = DubTakeSource(videoID: video, transcriptionKey: "k", rowStart: 0, rowEnd: 4, language: "en", text: "A white band arrives.")
        try await temp.database.upsertDubTake(DubTake(id: "t", source: source, speakerKey: "a", text: "A white band arrives.", voice: "elevenlabs:v",
            model: "m", settingsHash: "h", audioFile: "t.caf", alignment: nil, edited: false, driveFileID: "team"))
        #expect(try await passages(temp, video).flatMap(\.lines).map(\.paid) == [true, false])
        let (edits, _) = try await ensure(temp, video, reply: #"{"texts": ["Goes with Alice."]}"#)
        #expect(edits.values.map(\.text) == ["Goes with Alice."])
    }

    @Test func newerWordsWinOverALateAnswer() async throws {
        let temp = try await TempDatabase()
        let file = DubLineEdits.file(database: temp.database.path)
        try DubLineEdits.save(["a": .init(text: "typed", base: "b")], file: file)
        let stored = try DubLineEdits.save(["a": .init(text: "late", base: "b"), "c": .init(text: "new", base: "b")], unlessChangedFrom: [:], file: file)
        #expect(stored["a"]?.text == "typed" && stored["c"]?.text == "new")
    }
}

struct DubWordTests {
    private let belt = DubWord(term: "Faixa Branca", spokenIn: "pt-BR", says: ["en": "white belt"])

    @Test func termsAreFoundAsWholeWords() {
        #expect(belt.isSaid(in: "chega uma faixa branca, vai") && !belt.isSaid(in: "faixa brancas"))
        #expect(DubWord.used([belt], in: "faixa branca", spoken: "pt", language: "en-US") == [belt])
        #expect(DubWord.used([belt], in: "faixa branca", spoken: "es", language: "en").isEmpty)
        #expect(DubWord.used([belt], in: "faixa branca", spoken: "pt", language: "es").isEmpty)
    }

    @Test func theListIsCleanedWhenSaved() {
        var twice = belt; twice.id = UUID(); twice.says = ["en": "white-belt "]
        let cleaned = DubWord.cleaned([belt, .init(term: "  "), twice])
        #expect(cleaned.map(\.says) == [["en": "white-belt"]])
    }

    @Test func suggestionsAreCheckedAgainstTheTranscript() throws {
        let reply = #"{"words": [{"term": "faixa preta", "says": {"en": "black belt (rank)"}}, {"term": "guarda", "says": {"en": "guard"}}, {"term": "faixa branca", "says": {"en": "white belt"}}, {"term": "vai", "says": {"fr": "x"}}]}"#
        let found = try #require(DubWord.suggestions(reply, transcript: "A faixa preta e a faixa branca vai", spoken: "pt", languages: ["en"], known: [belt]))
        #expect(found.map(\.term) == ["faixa preta"] && found.first?.spokenIn == "pt" && found.first?.says == ["en": "black belt"])
        #expect(DubWord.suggestions("no", transcript: "", spoken: nil, languages: ["en"], known: []) == nil)
    }

    @Test func profilesFromBeforeStillRead() throws {
        var profile = BrandProfile(name: "Test")
        profile.dubWords = [belt]
        let data = try JSONEncoder().encode(profile)
        #expect(try JSONDecoder().decode(BrandProfile.self, from: data).dubWords == [belt])
    }
}
