import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

@Suite struct TelestrationCaptionsTests {
    private func hold(_ start: Double, _ duration: Double, kicker: String?, line: String?) -> TimelineClip {
        var clip = TimelineClip()
        clip.hold = true
        clip.startTime = start
        clip.duration = duration
        clip.telestration = Telestration(time: 3, caption: Telestration.Caption(kicker: kicker, line: line))
        return clip
    }

    @Test func aDrawnPauseShowsItsTextForAsLongAsItLasts() {
        var moving = TimelineClip()
        moving.startTime = 0
        moving.duration = 4
        var plain = TimelineClip()
        plain.hold = true
        plain.startTime = 10
        plain.duration = 2
        plain.telestration = Telestration(time: 9)
        var document = TimelineDocument()
        document.videoTrack = [moving, hold(4, 6.5, kicker: "Hands low", line: "The jab comes back at the hip."), plain]
        let items = TelestrationCaptions.overlays(in: document)
        #expect(items.count == 1)
        #expect(items[0].startTime == 4)
        #expect(items[0].endTime == 10.5)
        #expect(items[0].text == "The jab comes back at the hip.")
        #expect(items[0].kicker == "HANDS LOW")
        #expect(items[0].design == "hero")
        #expect(TelestrationCaptions.overlays(in: document) == items)
    }

    @Test func aKickerAloneIsTheHeadlineAndEmptyTextIsNothing() {
        let only = TelestrationCaptions.overlay(Telestration.Caption(kicker: "Level change", line: " "), start: 0, end: 2)
        #expect(only?.text == "Level change")
        #expect(only?.kicker == nil)
        #expect(TelestrationCaptions.overlay(Telestration.Caption(kicker: " ", line: nil), start: 0, end: 2) == nil)
        #expect(TelestrationCaptions.overlay(Telestration.Caption(kicker: "A", line: "B"), start: 2, end: 2) == nil)
    }

    @Test func twoPiecesOfOnePauseShowTheTextOnce() {
        var document = TimelineDocument()
        document.videoTrack = [hold(2, 3, kicker: "A", line: "Same pause."), hold(5, 2, kicker: "A", line: "Same pause."),
                               hold(7, 2, kicker: "B", line: "Another one.")]
        let items = TelestrationCaptions.overlays(in: document)
        #expect(items.map(\.startTime) == [2, 7])
        #expect(items.map(\.endTime) == [7, 9])
    }
}
