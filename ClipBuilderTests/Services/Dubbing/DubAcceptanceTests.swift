import Foundation
import Testing
@testable import Clip_Builder

struct DubAcceptanceTests {
    private func line(_ text: String?, video: Int64 = 1, language: String = "en-US", spoken: String = "x") -> DubLine {
        DubLine(clipUID: UUID(), speakerKey: "a", voice: "v", text: spoken, sourceStart: 0, sourceEnd: 1, start: 0, duration: 1,
                takeSource: text.map { DubTakeSource(videoID: video, transcriptionKey: "k", rowStart: 0, rowEnd: 1,
                                                     language: language, text: $0) })
    }

    @Test func aDubIsCoveredOnlyWhenEveryLinesTranscriptWasAccepted() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dub-accepted-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(!DubAcceptance.covers([line("Olá, tudo bem?")], accepted: DubAcceptance.load(file)))
        try DubAcceptance.remember([line("Olá, tudo bem?"), line("Sim.")], file: file)
        let accepted = DubAcceptance.load(file)
        // The same words again, reworded dub text, or fewer lines: still accepted.
        #expect(DubAcceptance.covers([line("Olá, tudo bem?", spoken: "Hi there")], accepted: accepted))
        #expect(DubAcceptance.covers([line("Sim.")], accepted: accepted))
        // New transcript text, another language or video, or a line with no transcript: ask again.
        #expect(!DubAcceptance.covers([line("Sim."), line("Texto novo")], accepted: accepted))
        #expect(!DubAcceptance.covers([line("Sim.", language: "es-ES")], accepted: accepted))
        #expect(!DubAcceptance.covers([line("Sim.", video: 2)], accepted: accepted))
        #expect(!DubAcceptance.covers([line(nil)], accepted: accepted))
        #expect(!DubAcceptance.covers([], accepted: accepted))
        // Remembering again keeps what was there.
        try DubAcceptance.remember([line("Texto novo")], file: file)
        #expect(DubAcceptance.covers([line("Sim."), line("Texto novo")], accepted: DubAcceptance.load(file)))
    }

    /// Part of a sentence has its own wording, so it is reviewed once itself.
    @Test func aCutSentenceIsAcceptedByTheWordsHeard() {
        func cut(_ heard: String, after: Bool = true, spoken: String = "x") -> DubLine {
            var line = line("It's a good fight for me", spoken: spoken)
            line.cut = DubLineCut(heard: heard, sentence: "é uma luta boa pra mim", before: false, after: after)
            return line
        }
        let whole = DubAcceptance.keys([line("It's a good fight for me")])
        #expect(!DubAcceptance.covers([cut("é uma luta")], accepted: whole))
        #expect(DubAcceptance.covers([cut("é uma luta boa pra mim", after: false)], accepted: whole))
        let part = DubAcceptance.keys([cut("é uma luta")])
        #expect(DubAcceptance.covers([cut("é uma luta", spoken: "reworded")], accepted: part))
        #expect(!DubAcceptance.covers([cut("é uma luta boa")], accepted: part))
        // A camera cut inside the passage: accepted as the phrase translated,
        // not as a piece that could be a passage, and a translation, of its own.
        var first = cut("é uma"), second = cut("luta")
        first.cut?.across = "é uma luta"
        second.cut?.across = "é uma luta"
        #expect(DubAcceptance.covers([first, second], accepted: part))
        #expect(!DubAcceptance.covers([cut("é uma")], accepted: DubAcceptance.keys([first, second])))
        #expect(!DubAcceptance.covers([first], accepted: DubAcceptance.keys([cut("é uma")])))
    }
}
