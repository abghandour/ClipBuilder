import Foundation
import Testing
@testable import Clip_Builder

/// docs/Nano-Steps-Plan.md, "Voices before a dub".
struct DubVoiceCheckTests {
    private func voice(_ id: String, cloned: Bool = false) -> DubSynthesizer.Voice {
        DubSynthesizer.Voice(identifier: id, language: "es", name: id, isCloned: cloned)
    }

    @Test func aPersonWithNoVoiceOrAnUnofferedOneIsAGap() {
        let gaps = DubVoiceCheck.gaps(speakers: ["raoni", "marcello", "alice"],
                                      voices: ["raoni": "el:raoni", "alice": "el:gone"],
                                      available: ["es": ["el:raoni", "el:adam"], "fr": ["el:raoni", "el:adam"]])
        #expect(gaps["raoni"] == nil)
        #expect(gaps["marcello"] == ["es", "fr"])
        #expect(gaps["alice"] == ["es", "fr"])
        #expect(DubVoiceCheck.needsVoices(gaps))
    }

    @Test func aLanguageWithNoVoiceListHoldsNobody() {
        let gaps = DubVoiceCheck.gaps(speakers: ["raoni"], voices: [:], available: ["es": []])
        #expect(gaps.isEmpty)
        #expect(!DubVoiceCheck.needsVoices(gaps))
    }

    @Test func usableVoicesAreOfferedInEveryLanguage() {
        let usable = DubVoiceCheck.usable(available: ["es": [voice("a"), voice("b")], "fr": [voice("b"), voice("c")]])
        #expect(usable.map(\.identifier) == ["b"])
        #expect(DubVoiceCheck.usable(available: [:]).isEmpty)
    }

    @Test func aloneSecondsLeaveOutOverlaps() {
        let turns = [
            Fixtures.speakerTurn(videoID: 1, start: 0, end: 10, personKey: "raoni"),
            Fixtures.speakerTurn(videoID: 1, start: 8, end: 12, personKey: "marcello"),
            Fixtures.speakerTurn(videoID: 1, start: 20, end: 30, personKey: "raoni"),
            // Another video's turn never overlaps this one.
            Fixtures.speakerTurn(videoID: 2, start: 20, end: 30, personKey: "marcello"),
        ]
        #expect(abs(DubVoiceCheck.aloneSeconds(personKey: "raoni", turns: turns) - 18) < 0.001)
        #expect(abs(DubVoiceCheck.aloneSeconds(personKey: "marcello", turns: turns) - 12) < 0.001)
        #expect(DubVoiceCheck.canClone(aloneSeconds: 30))
        #expect(!DubVoiceCheck.canClone(aloneSeconds: 18))
    }

    private func row(_ id: Int64, _ start: Double, _ end: Double, speaker: String? = nil,
                     translation: Bool = false, videoID: Int64 = 1) -> TranscriptRow {
        TranscriptRow(id: id, videoID: videoID, language: translation ? "es" : "en", isTranslation: translation,
                      startTime: start, endTime: end, text: "words", originalText: nil, wordsJSON: nil,
                      provider: nil, model: nil, speakerKey: speaker)
    }

    @Test func aVideoNeverSpeakerMappedIsOneUnknownSpeaker() {
        // A Talking Head video: rows, no turns.
        let heard = DubVoiceCheck.heard(rows: [row(1, 0, 20), row(2, 20, 45), row(3, 0, 45, translation: true)], turns: [])
        #expect(heard == [DubVoiceCheck.Heard(key: "unknown", aloneSeconds: 45)])
    }

    @Test func aLineSetToAPersonCountsAsTheDubDoes() {
        let turns = [Fixtures.speakerTurn(videoID: 1, start: 0, end: 10, personKey: "raoni"),
                     Fixtures.speakerTurn(videoID: 1, start: 10, end: 20, personKey: "marcello")]
        // Row 2 is set to Alice by hand: the dub gives it her voice, not Marcello's.
        let heard = DubVoiceCheck.heard(rows: [row(1, 0, 10), row(2, 10, 20, speaker: "alice")], turns: turns)
        #expect(heard.map(\.key) == ["raoni", "alice"])
        #expect(heard[0].aloneSeconds == 10)
        // Alice is not in the turns and not alone in the video.
        #expect(heard[1].aloneSeconds == 0)
    }

    @Test func aFewUnattributedSecondsAreNotASpeaker() {
        let turns = [Fixtures.speakerTurn(videoID: 1, start: 0, end: 10, personKey: "raoni")]
        let short = DubVoiceCheck.heard(rows: [row(1, 0, 10), row(2, 30, 32)], turns: turns)
        #expect(short.map(\.key) == ["raoni"])
        let long = DubVoiceCheck.heard(rows: [row(1, 0, 10), row(2, 30, 40), row(3, 50, 52, speaker: "")], turns: turns)
        #expect(long.map(\.key) == ["raoni", "unknown"])
    }

    @Test func unnamedTurnsTakeTheirNamingKeys() {
        let turns = DubPlanning.namingTurns([Fixtures.speakerTurn(videoID: 1, start: 0, end: 10, cluster: 1, personKey: nil)],
                                            roster: [])
        let heard = DubVoiceCheck.heard(rows: [row(1, 0, 10)], turns: turns)
        #expect(heard.map(\.key) == ["speaker-2"])
    }

    @Test func noLinesFallsBackToTheTurns() {
        let turns = [Fixtures.speakerTurn(videoID: 1, start: 0, end: 10, personKey: "raoni")]
        #expect(DubVoiceCheck.heard(rows: [], turns: turns).map(\.key) == ["raoni"])
    }

    /// A reel with only Alice does not ask for Marcello's voice.
    @Test func onlyWhoSpeaksInTheReelCounts() {
        let turns = [Fixtures.speakerTurn(videoID: 1, start: 0, end: 10, personKey: "alice"),
                     Fixtures.speakerTurn(videoID: 1, start: 10, end: 20, personKey: "marcello"),
                     Fixtures.speakerTurn(videoID: 1, start: 20, end: 60, personKey: "alice")]
        let rows = [row(1, 0, 10), row(2, 10, 20), row(3, 20, 60)]
        // The first passage ends where Marcello starts: touching is not hearing.
        let reel = DubVoiceCheck.heard(rows: rows, turns: turns, within: [2...10, 25...30])
        // A clone may still use everything they say in the video.
        #expect(reel == [.init(key: "alice", aloneSeconds: 50)])
        // A dub that left every passage out hears nobody, not the whole video.
        #expect(DubVoiceCheck.heard(rows: rows, turns: turns, within: []).isEmpty)
        #expect(DubVoiceCheck.heard(rows: rows, turns: turns, within: [8...12]).map(\.key) == ["alice", "marcello"])
        #expect(DubVoiceCheck.heard(rows: rows, turns: turns).map(\.key) == ["alice", "marcello"])
        #expect(DubVoiceCheck.message(recipe: nil, languages: ["en"], inReel: true).contains("in this reel"))
    }

    @Test func severalVideosAddUpAloneTime() {
        let merged = DubVoiceCheck.merging([.init(key: "raoni", aloneSeconds: 10), .init(key: "unknown", aloneSeconds: 5)],
                                           [.init(key: "alice", aloneSeconds: 3), .init(key: "raoni", aloneSeconds: 25)])
        #expect(merged == [.init(key: "raoni", aloneSeconds: 35), .init(key: "unknown", aloneSeconds: 5),
                           .init(key: "alice", aloneSeconds: 3)])
    }

    @Test func titleAndStatus() {
        #expect(DubVoiceCheck.title(languages: ["es"]).hasPrefix("Voices for the "))
        #expect(DubVoiceCheck.title(languages: ["es", "fr"]).hasSuffix(" dubs"))
        #expect(DubVoiceCheck.status(voiceName: nil, aloneSeconds: 72) == "No voice yet · speaks 1:12 alone in this video")
        #expect(DubVoiceCheck.status(voiceName: nil, aloneSeconds: 0) == "No voice yet")
        #expect(DubVoiceCheck.status(voiceName: "Raoni · cloned voice", aloneSeconds: 72) == "Raoni · cloned voice")
    }
}

/// docs/Nano-Steps-Plan.md, point 5: the dubbing review prompt.
struct DubReviewPromptTests {
    private typealias Notice = UnreviewedTranscriptNotice

    private func entry(_ id: Int64, _ name: String, _ lines: [Notice.Line]) -> Notice.Entry {
        Notice.Entry(videoID: id, name: name, lines: lines)
    }

    private let englishReviewed = Notice.Line(code: "en", isOriginal: true, state: .reviewed)
    private let englishOpen = Notice.Line(code: "en", isOriginal: true, state: .notReviewed)
    private let spanishOpen = Notice.Line(code: "es", isOriginal: false, state: .notReviewed)
    private let frenchOpen = Notice.Line(code: "fr", isOriginal: false, state: .missing)
    private let frenchReviewed = Notice.Line(code: "fr", isOriginal: false, state: .reviewed)

    @Test func namesTheUnreviewedDubAndWhatIsReviewed() throws {
        let prompt = try #require(Notice.dubPrompt([entry(1, "Raoni.mov", [englishReviewed, spanishOpen])], dubLanguages: ["es"]))
        #expect(prompt.code == "es")
        #expect(!prompt.isOriginal)
        #expect(prompt.title.contains("“Raoni.mov” is not reviewed"))
        #expect(prompt.message.hasPrefix("The dub speaks it as the AI translated it."))
        #expect(prompt.message.hasSuffix("is reviewed."))
        // The only dub: no Skip.
        #expect(!prompt.canSkip)
    }

    @Test func theSpokenLanguageComesFirstAndCannotBeSkipped() throws {
        let prompt = try #require(Notice.dubPrompt([entry(1, "a.mov", [englishOpen, spanishOpen, frenchOpen])],
                                                   dubLanguages: ["es", "fr"]))
        #expect(prompt.isOriginal)
        #expect(!prompt.canSkip)
    }

    @Test func skipIsOfferedWhenOtherDubsRemain() throws {
        let entries = [entry(1, "a.mov", [englishReviewed, spanishOpen, frenchReviewed])]
        let prompt = try #require(Notice.dubPrompt(entries, dubLanguages: ["es", "fr"]))
        #expect(prompt.code == "es")
        #expect(prompt.canSkip)
        let after = Notice.skipping("es", in: entries)
        #expect(Notice.dubPrompt(after, dubLanguages: Notice.remaining(["es", "fr"], skipping: ["es"])) == nil)
    }

    @Test func everythingReviewedNoPrompt() {
        #expect(Notice.dubPrompt([entry(1, "a.mov", [englishReviewed, frenchReviewed])], dubLanguages: ["fr"]) == nil)
    }

    @Test func severalFilesAreCountedAndNamed() throws {
        let entries = (1...7).map { entry(Int64($0), "clip\($0).mov", [englishReviewed, spanishOpen]) }
        let prompt = try #require(Notice.dubPrompt(entries, dubLanguages: ["es"], namesPerLanguage: 5))
        #expect(prompt.title.hasSuffix("of 7 files are not reviewed"))
        #expect(prompt.message.contains("clip1.mov, clip2.mov, clip3.mov, clip4.mov, clip5.mov and 2 more."))
    }

    @Test func severalSpokenLanguagesAreNotNamedAsOne() throws {
        let portuguese = Notice.Line(code: "pt", isOriginal: true, state: .notReviewed)
        let prompt = try #require(Notice.dubPrompt([entry(1, "a.mov", [englishOpen, spanishOpen]),
                                                    entry(2, "b.mov", [portuguese, spanishOpen])], dubLanguages: ["es"]))
        #expect(prompt.isOriginal)
        #expect(prompt.title == "The transcripts of 2 files are not reviewed")
        let same = try #require(Notice.dubPrompt([entry(1, "a.mov", [englishOpen]), entry(2, "b.mov", [englishOpen])],
                                                 dubLanguages: ["es"]))
        #expect(same.title.hasSuffix("transcripts of 2 files are not reviewed"))
        #expect(same.title != "The transcripts of 2 files are not reviewed")
    }

    @Test func missingIsSaidOnlyWhenEveryFileLacksIt() throws {
        let englishMissing = Notice.Line(code: "en", isOriginal: true, state: .missing)
        let mixed = try #require(Notice.dubPrompt([entry(1, "a.mov", [englishMissing]), entry(2, "b.mov", [englishOpen])],
                                                  dubLanguages: ["es"]))
        #expect(!mixed.message.hasPrefix("There is no transcript"))
        #expect(mixed.message.contains("Some are not transcribed yet."))
        let all = try #require(Notice.dubPrompt([entry(1, "a.mov", [englishMissing]), entry(2, "b.mov", [englishMissing])],
                                                dubLanguages: ["es"]))
        #expect(all.message.hasPrefix("There is no transcript to make the dub from yet."))
    }

    @Test func skippingTakesTheLanguageOutOfTheRender() {
        #expect(Notice.targets(requested: nil, allDubs: ["es", "fr"], skipping: []) == nil)
        #expect(Notice.targets(requested: nil, allDubs: ["es", "fr"], skipping: ["es"]) == [.native, .dub("fr")])
        #expect(Notice.targets(requested: [.dub("es"), .dub("fr")], allDubs: ["es", "fr"], skipping: ["FR"]) == [.dub("es")])
        #expect(Notice.remaining(["es", "fr"], skipping: ["es"]) == ["fr"])
    }
}
