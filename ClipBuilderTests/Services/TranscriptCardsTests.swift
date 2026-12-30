import SwiftUI
import Testing
@testable import Clip_Builder

@MainActor struct TranscriptCardsTests {
    private func cards(_ sections: [(UUID, Range<Int>)], folded: Bool = false) -> TranscriptCards {
        TranscriptCards(sections: sections.map { .init(id: $0.0, lines: $0.1, namesTurns: false) }, folded: folded,
                        fill: { _ in .clear }, header: { _ in AnyView(EmptyView()) }, note: { _ in AnyView(EmptyView()) })
    }

    @Test func aLineKeepsItsIdentityWhenPassagesTradePlaces() {
        // By position alone, the moved passage kept the other's words on screen.
        let first = UUID(), second = UUID()
        let before = cards([(first, 0..<1), (second, 1..<3)]), after = cards([(second, 0..<2), (first, 2..<3)])
        #expect(before.itemID(ofLine: 0) == after.itemID(ofLine: 2))
        #expect(before.itemID(ofLine: 2) == after.itemID(ofLine: 1))
        #expect(before.itemID(ofLine: 0) != after.itemID(ofLine: 0))
    }

    @Test func aCardIsItsHeaderLinesAndFoot() {
        let id = UUID()
        let items = cards([(id, 0..<2), (UUID(), 2..<2)]).items(lineCount: 2)
        #expect(items.map(\.id.part) == [.header, .line(0), .line(1), .foot, .header, .foot])
        #expect(Set(items.map(\.id)).count == items.count)
    }

    @Test func foldedCardsHaveNoLines() {
        let folded = cards([(UUID(), 0..<2)], folded: true)
        #expect(folded.items(lineCount: 2).map(\.id.part) == [.header, .foot])
        #expect(folded.itemID(ofLine: 0) == nil)
    }

    @Test func linesTheTranscriptNoLongerHasAreNotDrawn() {
        #expect(cards([(UUID(), 0..<4)]).items(lineCount: 2).map(\.id.part) == [.header, .foot])
    }
}
