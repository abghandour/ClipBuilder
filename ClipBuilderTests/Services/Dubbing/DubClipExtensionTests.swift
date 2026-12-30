import Foundation
import Testing
@testable import Clip_Builder

/// Each language's version may have its own length, so a dub never stops
/// mid-sentence (user rule, December 29, 2026).
struct DubClipExtensionTests {
    /// One word a second from `start`, each 0.8 s long.
    private func row(_ text: String, start: Double, id: Int64 = 1) throws -> TranscriptRow {
        let words = text.split(separator: " ").enumerated().map {
            TranscriptWord(word: String($0.element), start: start + Double($0.offset), end: start + Double($0.offset) + 0.8)
        }
        return TranscriptRow(id: id, videoID: 7, language: "pt", isTranslation: false, startTime: start,
            endTime: words.last?.end ?? start, text: text, originalText: nil,
            wordsJSON: String(decoding: try JSONEncoder().encode(words), as: UTF8.self), provider: nil, model: nil)
    }

    private func whole(_ clips: [(Double, Double)], _ rows: [TranscriptRow],
                       edit: (inout WizardPlanClip) -> Void = { _ in }) -> DubClipExtension.Result {
        var plan = Fixtures.plan(clips: clips.map { Fixtures.planClip(sceneID: 3, start: $0.0, end: $0.1) })
        for index in plan.clips.indices { edit(&plan.clips[index]) }
        return DubClipExtension.wholeSentences(plan, sceneVideo: [3: 7], originals: [7: rows])
    }

    @Test func theEndRunsOnToFinishTheSentence() throws {
        let result = whole([(10, 13)], [try row("um dois três quatro cinco.", start: 10), try row("Outra.", start: 14.9, id: 2)])
        // Up to the last word, never into the next one.
        #expect(abs(result.plan.clips[0].end - 14.9) < 1e-9 && result.plan.clips[0].start == 10)
        #expect(result.clips == 1 && abs(result.seconds - 1.9) < 1e-9)
    }

    /// A clip already spoken in the dub's language has no rows here: what
    /// follows it is heard, so it never gets longer.
    @Test func noRoomIsTakenFromAVideoThatKeepsItsSpeech() {
        let plan = Fixtures.plan(clips: [Fixtures.planClip(sceneID: 3, start: 10, end: 13)])
        #expect(DubClipExtension.room(1, after: plan, sceneVideo: [3: 7], originals: [:], videoSeconds: [7: 100]).clips == 0)
    }

    @Test func theStartGoesBackToTheFirstWord() throws {
        let result = whole([(12, 14.9)], [try row("um dois três quatro cinco.", start: 10)])
        #expect(abs(result.plan.clips[0].start - 9.85) < 1e-9 && result.plan.clips[0].end == 14.9)
    }

    /// The reported answer: its sentence ends in the clip, the line goes on.
    @Test func aFinishedSentenceInsideALongLineStays() throws {
        let line = try row("É uma luta boa. Não vou dizer mais nada.", start: 10)
        #expect(whole([(10, 13.9)], [line]).clips == 0)
        let cut = try #require(DubClipPhrases.cut(line, start: 10, end: 13.9))
        #expect(cut.isCut && !cut.midSentence)
        #expect(try #require(DubClipPhrases.cut(line, start: 10, end: 13)).midSentence)
        #expect(try #require(DubClipPhrases.cut(line, start: 11, end: 13.9)).midSentence)
        #expect(try #require(DubClipPhrases.cut(line, start: 13.9, end: 19)).midSentence == false)
    }

    /// "So that's where I…": 11 more seconds of sentence, so the leftover goes.
    @Test func aFewWordsOfALongSentenceAreLeftOut() throws {
        let long = try row("a b c d e f g h i j k l m n.", start: 14, id: 2)
        let result = whole([(10, 16)], [try row("um dois três.", start: 10), long])
        #expect(abs(result.plan.clips[0].end - 13.85) < 1e-9 && result.seconds < 0)
        // More of it than that is kept, and stays marked as cut.
        #expect(whole([(10, 18)], [try row("um dois três.", start: 10), long]).clips == 0)
        // Never down to nothing.
        #expect(whole([(13.5, 16)], [long]).clips == 0)
    }

    @Test func footageOfAnotherClipIsNeverPlayedTwice() throws {
        let line = try row("um dois três quatro cinco seis.", start: 10)
        #expect(whole([(10, 12), (12, 15.9)], [line]).clips == 0)
        #expect(whole([(10, 12), (14, 15.9)], [line]).clips == 0)
    }

    @Test func blocksAndReplaysAndSyllablesAreLeftAlone() throws {
        let line = try row("um dois três quatro.", start: 10)
        #expect(whole([(10, 12)], [line]) { $0.replay = true }.clips == 0)
        #expect(whole([(10, 12)], [line]) { $0.layout = "Split" }.clips == 0)
        #expect(whole([(6, 10.45)], [line]).clips == 0)
    }

    @Test func aNameShownFromTheClipsStartStaysOnItsPicture() throws {
        let result = whole([(12, 14.9)], [try row("um dois três quatro cinco.", start: 10)]) {
            var item = TextOverlayItem()
            (item.startTime, item.endTime) = (0.5, 2)
            $0.speakerIntroductions = [item]
        }
        let item = try #require(result.plan.clips[0].speakerIntroductions.first)
        #expect(abs(item.startTime - 2.65) < 1e-9 && abs(item.endTime - 4.15) < 1e-9)
    }

    /// A translation longer than the reel gets quiet footage, not new speech.
    @Test func theLastLineGetsTheQuietAfterTheReel() throws {
        let plan = Fixtures.plan(clips: [Fixtures.planClip(sceneID: 3, start: 10, end: 13)])
        func room(_ seconds: Double, next: Double, length: Double = 100) throws -> Double {
            DubClipExtension.room(seconds, after: plan, sceneVideo: [3: 7], originals: [7: [try row("Outra.", start: next)]],
                                  videoSeconds: [7: length]).plan.clips[0].end
        }
        #expect(abs(try room(1, next: 20) - 14) < 1e-9)
        #expect(abs(try room(9, next: 20) - 16) < 1e-9)
        #expect(abs(try room(2, next: 13.5) - 13.48) < 1e-9)
        #expect(try room(2, next: 13) == 13)
        #expect(abs(try room(2, next: 20, length: 13.7) - 13.7) < 1e-9)
    }
}
