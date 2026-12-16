import Foundation
import Testing
@testable import Clip_Builder

struct DubCaptionTimingTests {
    /// "ab cd ef", a word per second, each spoken for half of it.
    private let alignment = DubTakeAlignment(
        characters: ["a", "b", " ", "c", "d", " ", "e", "f"],
        starts: [0, 0.25, 0.5, 1, 1.25, 1.5, 2, 2.25],
        ends: [0.25, 0.5, 1, 1.25, 1.5, 2, 2.25, 2.5])

    private func source(_ text: String = "ab cd ef") -> DubTakeSource {
        DubTakeSource(videoID: 1, transcriptionKey: "k", rowStart: 10, rowEnd: 13, language: "en-US", text: text, wordsJSON: nil)
    }

    private func take() -> DubTake {
        DubTake(id: "t", source: source(), speakerKey: "a", text: "ab cd ef", voice: "elevenlabs:x", model: "m", settingsHash: "",
                audioFile: "t.caf", alignment: alignment, edited: false)
    }

    private func line(_ text: String = "ab cd ef", start: Double = 10, end: Double = 13, duration: Double = 2.5) -> DubLine {
        var line = DubLine(clipUID: UUID(), speakerKey: "a", voice: "elevenlabs:x", text: text, sourceStart: start, sourceEnd: end,
                           start: 0, duration: duration)
        line.takeSource = source()
        line.takeID = "t"
        return line
    }

    @Test func aWholeTakeKeepsItsOwnClock() {
        let words = DubCaptionTiming.words(line: line(), take: take())
        #expect(words?.map(\.word) == ["ab", "cd", "ef"])
        #expect(words?.map(\.start) == [0, 1, 2] && words?.map(\.end) == [0.5, 1.5, 2.5])
    }

    @Test func aFasterVoiceBringsItsWordsForward() {
        var fast = line(duration: 2)
        fast.rate = 1.25
        #expect(DubCaptionTiming.words(line: fast, take: take())?.map(\.start) == [0, 0.8, 1.6])
    }

    @Test func partOfATakeStartsAtItsFirstWord() {
        let words = DubCaptionTiming.words(line: line("cd ef", start: 11, duration: 1.5), take: take())
        #expect(words?.map(\.word) == ["cd", "ef"] && words?.map(\.start) == [0, 1])
    }

    @Test func aTakeOfOtherWordsOrOtherAudioIsNotUsed() {
        var other = take()
        other.text = "ab cd gh"
        #expect(DubCaptionTiming.words(line: line(), take: other) == nil)
        #expect(DubCaptionTiming.words(line: line(duration: 1), take: take()) == nil)
    }

    @Test func withoutAClockWordsSkipThePausesInTheAudio() throws {
        let levels: [Float] = Array(repeating: 0, count: 20) + Array(repeating: 0.5, count: 50)
            + Array(repeating: 0, count: 40) + Array(repeating: 0.5, count: 50)
        let speech = DubCaptionTiming.speech(levels: levels, step: 0.01)
        #expect(speech.count == 2)
        let words = try #require(DubCaptionTiming.words(text: "um do", speech: speech))
        #expect(abs(words[0].start - 0.2) < 0.001 && abs(words[0].end - 0.7) < 0.001)
        #expect(abs(words[1].start - 1.1) < 0.001 && abs(words[1].end - 1.6) < 0.001)
        #expect(DubCaptionTiming.words(text: "um", speech: []) == nil)
        #expect(DubCaptionTiming.speech(levels: [0, 0], step: 0.01).isEmpty)
    }

    /// Captions are in the language heard: a dubbed timeline's follow the dub
    /// even when an older build stored another caption language.
    @Test func builderCaptionsFollowTheDub() {
        var document = TimelineDocument()
        #expect(!MultitrackRenderer.captionsFollowDub(document))
        document.dub = DubSettings(language: "en-US")
        document.dubLines = [line()]
        #expect(MultitrackRenderer.captionsFollowDub(document))
        document.captionLanguage = "en"
        #expect(MultitrackRenderer.captionsFollowDub(document))
        document.captionLanguage = "pt"
        #expect(MultitrackRenderer.captionsFollowDub(document))
        document.captionLanguage = nil
        document.dub?.enabled = false
        #expect(!MultitrackRenderer.captionsFollowDub(document))
    }

    /// Review 12 #4: a stored caption language from an older timeline never
    /// picks the dubbed captions' language; the dub's does.
    @Test func dubbedCaptionsUseTheDubLanguageOverAStoredOne() {
        var document = TimelineDocument()
        document.captionLanguage = "en"
        #expect(MultitrackRenderer.captionLanguage(document) == nil)
        document.dub = DubSettings(language: "es")
        document.dubLines = [line()]
        #expect(MultitrackRenderer.captionLanguage(document) == "es")
        document.captionLanguage = "pt"
        #expect(MultitrackRenderer.captionLanguage(document) == "es")
        document.dub?.enabled = false
        #expect(MultitrackRenderer.captionLanguage(document) == nil)
    }
}
