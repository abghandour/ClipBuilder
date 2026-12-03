import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

nonisolated struct TelestrationScriptTests {
    private func line(_ y: CGFloat = 0.5, say: String? = nil, wait: Double? = nil) -> Telestration.Figure {
        Telestration.Figure(kind: .line, points: [CGPoint(x: 0.1, y: y), CGPoint(x: 0.9, y: y)], say: say, wait: wait)
    }

    private func words(_ count: Int) -> String { Array(repeating: "word", count: count).joined(separator: " ") }

    @Test func aWaitDelaysItsFigureAndEveryLaterOne() {
        let drawing = Telestration(figures: [line(0.2), line(0.5, wait: 2), line(0.8)], stay: 1, drawSpeed: 0.5, fade: 0.5)
        #expect(TelestrationRules.starts(of: drawing) == [0, 2.5, 3])
        #expect(abs(drawing.duration - 5) < 0.000001)
        #expect(TelestrationRules.state(of: drawing, at: 1).figures.map(\.progress) == [1])
        #expect(TelestrationRules.state(of: drawing, at: 2.75).figures.count == 2)
        let held = TelestrationRules.state(of: drawing, at: 4.4)
        #expect(held.figures.map(\.progress) == [1, 1, 1])
        #expect(held.opacity == 1)
        #expect(abs(TelestrationRules.state(of: drawing, at: 4.75).opacity - 0.5) < 0.000001)
    }

    @Test func aDrawingWithoutWaitsKeepsItsOldClock() {
        let drawing = Telestration(figures: [line(0.2), line(0.8)], stay: 2, drawSpeed: 0.5, fade: 0.4)
        #expect(drawing.waits == 0)
        #expect(abs(drawing.duration - 3.4) < 0.000001)
        #expect(TelestrationRules.starts(of: drawing) == [0, 0.5])
    }

    @Test func scriptAndCaptionSurviveStorageAndOldDrawingsStillDecode() throws {
        let drawing = Telestration(time: 4, figures: [line(say: "  The hand drops. ", wait: 1.5)],
                                   caption: Telestration.Caption(kicker: "HANDS LOW", line: "The jab has a clear lane."),
                                   summary: "That is the opening.")
        #expect(drawing.figures[0].say == "The hand drops.")
        let decoded = try JSONDecoder().decode(Telestration.self, from: JSONEncoder().encode(drawing))
        #expect(decoded == drawing)

        let old = #"{"time":1,"figures":[{"kind":"line","points":[[0.1,0.5],[0.9,0.5]],"color":"red","width":0.01}],"stay":2,"drawSpeed":0.5,"fade":0.3}"#
        let legacy = try JSONDecoder().decode(Telestration.self, from: Data(old.utf8))
        #expect(legacy.caption == nil)
        #expect(legacy.summary == nil)
        #expect(legacy.figures.first?.say == nil)
        #expect(legacy.figures.first?.wait == nil)
        #expect(abs(legacy.duration - 2.8) < 0.000001)
    }

    @Test func emptyTextIsNoScript() {
        let drawing = Telestration(figures: [line(say: "   ")], caption: Telestration.Caption(kicker: " ", line: nil), summary: "")
        #expect(drawing.figures[0].say == nil)
        #expect(drawing.caption == nil)
        #expect(drawing.summary == nil)
        #expect(!TelestrationScript.hasScript(drawing))
    }

    @Test func pacingStartsEachFigureWithItsSentence() throws {
        // 13 words take 5 s, 5 words about 1.92 s.
        let drawing = Telestration(figures: [line(0.2, say: words(13)), line(0.8, say: words(5))], drawSpeed: 0.5)
        let paced = TelestrationScript.paced(drawing)
        #expect(paced.figures[0].wait == nil)
        #expect(abs(try #require(paced.figures[1].wait) - 4.65) < 0.011)
        let cues = TelestrationScript.cues(of: paced)
        #expect(cues.map(\.figure) == [0, 1])
        #expect(cues[0].start == 0)
        #expect(abs(cues[1].start - 5.15) < 0.011)
        // Every sentence starts with its figure.
        for (cue, start) in zip(cues, TelestrationRules.starts(of: paced)) { #expect(abs(cue.start - start) < 0.000001) }
        // The drawing stays until the second sentence is over.
        let spokenUntil = cues[1].start + TelestrationScript.seconds(for: words(5))
        let fadeStart = paced.duration - paced.fade
        #expect(fadeStart >= spokenUntil + TelestrationScript.tail - 0.000001)
        #expect(fadeStart - spokenUntil < TelestrationScript.tail + 0.11)
    }

    @Test func theSummaryIsSaidAfterTheLastFigure() throws {
        let drawing = Telestration(figures: [line(say: words(2))], drawSpeed: 0.5, summary: words(13))
        let paced = TelestrationScript.paced(drawing)
        let cues = TelestrationScript.cues(of: paced)
        let summary = try #require(cues.last)
        #expect(summary.figure == nil)
        // The first sentence (0.8 s minimum) outlasts the 0.5 s figure.
        #expect(abs(summary.start - (TelestrationScript.minimumSpoken + TelestrationScript.gap)) < 0.000001)
        #expect(paced.duration - paced.fade >= summary.start + 5 + TelestrationScript.tail - 0.000001)
    }

    @Test func measuredLengthsReplaceTheEstimate() throws {
        let drawing = Telestration(figures: [line(0.2, say: words(13)), line(0.8, say: words(5))], drawSpeed: 0.5)
        let paced = TelestrationScript.paced(drawing, durations: [2, 1])
        #expect(abs(try #require(paced.figures[1].wait) - 1.65) < 0.011)
        #expect(abs(TelestrationScript.cues(of: paced, durations: [2, 1])[1].start - 2.15) < 0.011)
    }

    @Test func pacingADrawingWithoutAScriptClearsItsWaits() {
        let drawing = Telestration(figures: [line(0.2), line(0.8, wait: 3)], stay: 4)
        let paced = TelestrationScript.paced(drawing)
        #expect(paced.waits == 0)
        #expect(paced.stay == 4)
    }

    @Test func aLongScriptIsKeptInsideTheRenderLimit() {
        let figures = (0..<8).map { line(CGFloat($0) / 10, say: words(22)) }
        let paced = TelestrationScript.paced(Telestration(figures: figures, summary: words(22)))
        #expect(paced.duration <= TelestrationScript.limit + 0.000001)
        #expect(paced.stay >= TelestrationScript.minimumStay - 0.000001)
        #expect(paced.figures.count == 8)
    }

    @Test func theTranscriptListsTheSentencesInOrder() {
        let drawing = Telestration(figures: [line(say: "First."), line(), line(say: "Second.")], summary: "Last.")
        #expect(TelestrationScript.transcript(of: drawing) == "First.\nSecond.\nLast.")
    }

    @Test func storedWordsAreTrimmedAndEmptyOnesDropped() {
        var drawing = Telestration(time: 1, figures: [Telestration.Figure(kind: .oval, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.4, y: 0.4)],
                                                                         say: "  Hands low. ")],
                                   caption: Telestration.Caption(kicker: " ", line: ""), summary: " \n")
        drawing = TelestrationScript.tidied(drawing)
        #expect(drawing.figures[0].say == "Hands low.")
        #expect(drawing.summary == nil)
        #expect(drawing.caption == nil)
    }
}
