import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

@Suite struct TelestrationVoiceTests {
    private func figure(_ say: String?) -> Telestration.Figure {
        Telestration.Figure(kind: .oval, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.4, y: 0.4)], say: say)
    }
    private var drawing: Telestration {
        Telestration(time: 12.345, figures: [figure("Watch the lead hand."), figure(nil), figure(" The counter lands. ")],
                     summary: "That is the opening.")
    }

    @Test func theScriptIsSaidInOrderWithTheClosingLast() {
        #expect(TelestrationVoice.sentences(of: drawing) == [
            .init(text: "Watch the lead hand.", figure: 0), .init(text: "The counter lands.", figure: 2),
            .init(text: "That is the opening.", figure: nil),
        ])
    }

    @Test func takesStartWithTheirFiguresAndThePauseFollowsTheVoice() {
        let spoken: [TelestrationVoice.Spoken?] = [.init(file: "a.caf", duration: 2), .init(file: "b.caf", duration: 3),
                                                   .init(file: "c.caf", duration: 1.5)]
        let plan = TelestrationVoice.plan(drawing, spoken: spoken, projectID: 7, videoID: 5, language: "en")
        #expect(plan.takes.map(\.text) == ["Watch the lead hand.", "The counter lands.", "That is the opening."])
        #expect(plan.takes.map(\.file) == ["a.caf", "b.caf", "c.caf"])
        #expect(plan.takes.allSatisfy { $0.sourceTime == 12.345 && $0.state == .done && $0.projectID == 7 && $0.videoID == 5 })
        #expect(plan.takes.allSatisfy { TelestrationVoice.belongs($0, videoID: 5, time: 12.345) })
        #expect(Set(plan.takes.map(\.id)).count == 3)
        let starts = TelestrationRules.starts(of: plan.drawing)
        let offsets = plan.takes.compactMap(\.holdOffset)
        #expect(abs(offsets[0] - starts[0]) < 0.011)
        #expect(abs(offsets[1] - starts[2]) < 0.011)
        // No sentence starts before the one before it has ended.
        #expect(offsets[1] >= offsets[0] + 2)
        #expect(offsets[2] >= offsets[1] + 3)
        // The pause lasts until the last word.
        #expect(plan.drawing.duration >= offsets[2] + 1.5)
    }

    @Test func aSentenceTheVoiceFailedOnHasNoTakeAndKeepsItsEstimate() {
        let plan = TelestrationVoice.plan(drawing, spoken: [.init(file: "a.caf", duration: 2), nil, .init(file: "c.caf", duration: 1.5)],
                                          projectID: 7, videoID: 5, language: "en")
        #expect(plan.takes.map(\.text) == ["Watch the lead hand.", "That is the opening."])
        #expect(plan.takes.map(\.file) == ["a.caf", "c.caf"])
        #expect(Set(plan.takes.map(\.id)).count == 2 && plan.takes.allSatisfy(TelestrationVoice.isGenerated))
    }

    @Test func aTakeIsStaleOnceItsSentenceIsEdited() {
        let plan = TelestrationVoice.plan(drawing, spoken: [.init(file: "a.caf", duration: 2), nil, nil],
                                          projectID: 7, videoID: 5, language: "en")
        var edited = TelestrationScript.tidied(drawing)
        #expect(!TelestrationVoice.isStale(plan.takes[0], drawing: edited))
        edited.figures[0].say = "Watch the rear hand."
        #expect(TelestrationVoice.isStale(plan.takes[0], drawing: edited))
        var recorded = plan.takes[0]
        recorded.id = "9f0c"
        #expect(!TelestrationVoice.isStale(recorded, drawing: edited))
    }

    @Test func wordClocksCoverTheAudio() {
        let words = TelestrationVoice.words("Watch the lead hand.", duration: 2)
        #expect(words.map(\.word) == ["Watch", "the", "lead", "hand."])
        #expect(words.first?.start == 0)
        #expect(abs((words.last?.end ?? 0) - 2) < 0.001)
        #expect(zip(words, words.dropFirst()).allSatisfy { $0.end == $1.start })
    }

    @Test func generatedCommentaryIsSaidOverSilence() {
        let recorded = VoiceOverMixer.Line(url: URL(fileURLWithPath: "/a"), start: 1, duration: 2)
        let generated = VoiceOverMixer.Line(url: URL(fileURLWithPath: "/b"), start: 5, duration: 2, bed: 0)
        #expect(VoiceOverMixer.bedExpression(lines: [recorded], level: 0.25)
                == "1-0.750*min(1,clip((t-0.850)/0.150,0,1)*clip((3.150-t)/0.150,0,1))")
        let mixed = VoiceOverMixer.bedExpression(lines: [recorded, generated], level: 0.25)
        #expect(mixed.hasPrefix("(1-0.750*min(1,"))
        #expect(mixed.contains(")*(1-1.000*min(1,clip((t-4.850)"))
    }
}
