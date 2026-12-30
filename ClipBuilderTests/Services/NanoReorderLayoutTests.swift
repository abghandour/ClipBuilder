import Foundation
import Testing
@testable import Clip_Builder

struct NanoReorderLayoutTests {
    private let pitch = NanoReorderLayout.pitch

    @Test func aPassageNotYetMovedStaysPut() {
        let layout = NanoReorderLayout(from: 3, count: 8, startY: 60, height: 500)
        #expect(layout.place(at: 60) == 3)
    }

    @Test func oneRowDownIsOnePlace() {
        let layout = NanoReorderLayout(from: 0, count: 3, startY: 20, height: 600)
        #expect(layout.place(at: 20 + pitch) == 1)
    }

    @Test func theOthersOpenAGapWhereItLands() {
        let down = NanoReorderLayout(from: 1, count: 5, startY: 100, height: 600)
        #expect([0, 2, 3, 4].map { down.row(of: $0, making: 3) } == [0, 1, 2, 4])
        let up = NanoReorderLayout(from: 3, count: 5, startY: 100, height: 600)
        #expect([0, 1, 2, 4].map { up.row(of: $0, making: 1) } == [0, 2, 3, 4])
        #expect([0, 1, 2, 4].map { up.row(of: $0, making: 3) } == [0, 1, 2, 4])
    }

    @Test func aStalePlaceNeverCrossesTheList() {
        // The first card was last seen under the others, before it was moved up.
        let places = NanoReorderLayout.places(tops: [400, nil, 80, 200, nil], bottoms: [560, nil, 190, 320, nil], from: 2, height: 500)
        #expect(places.count == 5 && places[2] == 80...190 && places[3] == 200...320)
        for (before, after) in zip(places, places.dropFirst()) { #expect(before.upperBound <= after.lowerBound) }
        #expect(places[1].upperBound <= 0 && places[4].lowerBound >= 500)
        #expect(NanoReorderLayout.places(tops: [10], bottoms: [nil], from: 0, height: 500).count == 1)
    }

    @Test func everyPlaceIsWithinReachOfALongReel() {
        // Thirty rows are taller than the pane, wherever the drag begins.
        for start in [10.0, 250, 490] {
            for from in [0, 14, 29] {
                let layout = NanoReorderLayout(from: from, count: 30, startY: start, height: 500)
                #expect(layout.place(at: 0) == 0)
                #expect(layout.place(at: 500) == 29)
                let places = stride(from: 0.0, through: 500, by: 1).map(layout.place)
                #expect(places == places.sorted())
            }
        }
    }

    @Test func aPointerOutsideThePaneKeepsTheEnds() {
        let layout = NanoReorderLayout(from: 1, count: 4, startY: 100, height: 300)
        #expect(layout.place(at: -200) == 0)
        #expect(layout.place(at: 900) == 3)
    }
}
