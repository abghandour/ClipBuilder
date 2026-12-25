import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

struct TranscriptDensityTests {
    private func word(_ id: Int, _ text: String) -> TranscriptQATrim.Word {
        .init(id: id, text: text, start: Double(id), end: Double(id) + 0.8)
    }

    /// Alice: "One two. Three four" + "five. Six", then Marcello "Ok."
    private var transcript: TranscriptQATrim.Transcript {
        let words = ["One", "two.", "Three", "four", "five.", "Six", "Ok."].enumerated().map { word($0.offset, $0.element) }
        var result = TranscriptQATrim.Transcript()
        result.words = words
        result.lines = [
            .init(id: 0, start: 0, end: 4, speaker: "Alice", words: Array(words[0..<4]), continuesSpeaker: false),
            .init(id: 1, start: 4, end: 6, speaker: "Alice", words: Array(words[4..<6]), continuesSpeaker: true),
            .init(id: 2, start: 6, end: 7, speaker: "Marcello", words: Array(words[6..<7]), continuesSpeaker: false),
        ]
        result.lineOfWord = [0, 0, 0, 0, 1, 1, 2]
        return result
    }

    @Test func turnTakesEveryLineOfTheSpeaker() {
        let lines = transcript.lines
        #expect(TranscriptTurns.words(ofLine: 0, in: lines).map(\.id) == Array(0...5))
        #expect(TranscriptTurns.words(ofLine: 1, in: lines).map(\.id) == Array(0...5))
        #expect(TranscriptTurns.words(ofLine: 2, in: lines).map(\.id) == [6])
        #expect(TranscriptTurns.words(ofLine: 9, in: lines).isEmpty)
    }

    @Test func sentenceCrossesLinesButNotSpeakers() {
        #expect(TranscriptTurns.sentence(around: 1, in: transcript).map(\.id) == [0, 1])
        #expect(TranscriptTurns.sentence(around: 3, in: transcript).map(\.id) == [2, 3, 4])
        // No full stop before Marcello talks: it ends with the turn.
        #expect(TranscriptTurns.sentence(around: 5, in: transcript).map(\.id) == [5])
        #expect(TranscriptTurns.sentence(around: 99, in: transcript).isEmpty)
    }

    @Test func rangeNeedsTimedWords() {
        #expect(TranscriptTurns.range(Array(transcript.words[2...4])) == 2...4.8)
        #expect(TranscriptTurns.range([]) == nil)
        #expect(TranscriptTurns.range([.init(id: 0, text: "x", start: 3, end: 3)]) == nil)
    }

    @Test func shiftMovesTheEndOnTheWordsSide() {
        #expect(TranscriptTurns.extending(2...4.8, to: word(6, "x")) == 2...6.8)
        #expect(TranscriptTurns.extending(2...4.8, to: word(0, "x")) == 0...4.8)
        #expect(TranscriptTurns.extending(0...6.8, to: word(5, "x")) == 0...5.8)
        #expect(TranscriptTurns.extending(0...6.8, to: word(1, "x")) == 1...6.8)
    }

    @Test func marginPicksTheRowAtThePointer() {
        let frames = [0: CGRect(x: 100, y: 10, width: 30, height: 15), 4: CGRect(x: 100, y: 27, width: 30, height: 15),
                      6: CGRect(x: 100, y: 50, width: 30, height: 15)]
        let map = transcript.lineOfWord
        #expect(TranscriptTurns.line(atY: 15, frames: frames, lineOfWord: map) == 0)
        #expect(TranscriptTurns.line(atY: 30, frames: frames, lineOfWord: map) == 1)
        #expect(TranscriptTurns.line(atY: 400, frames: frames, lineOfWord: map) == 2)
        #expect(TranscriptTurns.line(atY: 5, frames: [:], lineOfWord: map) == nil)
    }

    @Test func layoutIsRememberedAndNeverStandard() {
        #expect(TranscriptWordLayout.remembered("colors") == .colors)
        #expect(TranscriptWordLayout.remembered("names") == .names)
        #expect(TranscriptWordLayout.remembered("standard") == .colors)
        #expect(TranscriptWordLayout.remembered("") == .colors)
    }

    @Test func shortNamesStayApart() {
        let names = ["Marcello Spinelli", "Alice Pereira", "Alice Souza", "Speaker 2"]
        #expect(SpeakerShortNames.short("Marcello Spinelli", among: names) == "Marcello")
        #expect(SpeakerShortNames.short("Alice Pereira", among: names) == "Alice Pereira")
        #expect(SpeakerShortNames.short("Speaker 2", among: names) == "Speaker 2")
        #expect(SpeakerShortNames.initials("Marcello Spinelli") == "MS")
        #expect(SpeakerShortNames.initials("Speaker 2") == "S2")
        #expect(SpeakerShortNames.initials("josé") == "J")
        #expect(SpeakerShortNames.initials("Unknown") == "?")
    }

    @Test func longerLinesOnlyWhereAskedFor() {
        let words = Array(repeating: word(0, "a"), count: 130)
        #expect(TranscriptQATrim.Transcript.chunks(words).map(\.count) == [60, 60, 10])
        #expect(TranscriptQATrim.Transcript.chunks(words, maximum: 120).map(\.count) == [120, 10])
    }

    @Test func cutShowsTheWordsAroundBothEnds() {
        let words = transcript.words
        let cut = NanoCut(2...4.8, words: words, kept: 2, left: 2)
        #expect(cut.before == "One two." && cut.first == "Three four")
        #expect(cut.last == "four five." && cut.after == "Six Ok." && cut.count == 3)
        // At the ends of the recording nothing is left out.
        let all = NanoCut(0...6.8, words: words, kept: 2, left: 2)
        #expect(all.before.isEmpty && all.after.isEmpty && all.count == 7)
        let one = NanoCut(3...3.8, words: words)
        #expect(one.first == "four" && one.last == "four" && one.count == 1)
        #expect(NanoCut(50...51, words: words).count == 0)
    }
}
