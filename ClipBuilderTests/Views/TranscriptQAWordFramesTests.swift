import Foundation
import Testing
@testable import Clip_Builder

@MainActor
struct TranscriptQAWordFramesTests {
    private let view = UUID()
    private let placed: [Int: CGRect] = [3: CGRect(x: 0, y: 0, width: 20, height: 15), 4: CGRect(x: 23, y: 0, width: 30, height: 15)]

    @Test func aLinePublishesOnceItIsOnScreenPlacedAndPositioned() {
        let store = TranscriptQAWordFrames()
        store.place(line: 1, frames: placed)
        store.flush()
        #expect(store.frames.isEmpty)
        store.move(view: view, to: CGPoint(x: 10, y: 100))
        #expect(store.frames.isEmpty)
        store.appear(line: 1, view: view)
        #expect(store.frames[3] == CGRect(x: 10, y: 100, width: 20, height: 15))
        #expect(store.frames[4] == CGRect(x: 33, y: 100, width: 30, height: 15))
    }

    @Test func scrollingMovesTheWordsAndLeavingTheScreenRemovesThem() {
        let store = TranscriptQAWordFrames()
        store.appear(line: 1, view: view)
        store.move(view: view, to: .zero)
        store.place(line: 1, frames: placed); store.flush()
        store.move(view: view, to: CGPoint(x: 0, y: -40))
        #expect(store.frames[3]?.minY == -40)
        store.disappear(view: view)
        #expect(store.frames.isEmpty)
        // A view that comes back keeps the placement; only the origin is new.
        store.appear(line: 1, view: view)
        store.move(view: view, to: CGPoint(x: 0, y: 60))
        #expect(store.frames[4] == CGRect(x: 23, y: 60, width: 30, height: 15))
    }

    @Test func aNewPlacementReplacesTheOldWordsOfTheLine() {
        let store = TranscriptQAWordFrames()
        store.appear(line: 2, view: view)
        store.move(view: view, to: .zero)
        store.place(line: 2, frames: placed); store.flush()
        store.place(line: 2, frames: [9: CGRect(x: 0, y: 0, width: 5, height: 15)]); store.flush()
        #expect(store.frames.keys.sorted() == [9])
    }

    @Test func keepDropsWordsThatNoLongerExistAndKeepsTheRest() {
        let store = TranscriptQAWordFrames()
        store.appear(line: 1, view: view)
        store.move(view: view, to: .zero)
        store.place(line: 1, frames: placed); store.flush()
        store.keep(wordIDs: [3])
        #expect(store.frames.keys.sorted() == [3])
        store.move(view: view, to: CGPoint(x: 0, y: 5))
        #expect(store.frames.keys.sorted() == [3])
        #expect(store.frames[3]?.minY == 5)
    }

    private func word(_ id: Int) -> [Int: CGRect] { [id: CGRect(x: 0, y: 0, width: 10, height: 15)] }

    /// Two passages of one line each, the first removed: the second becomes
    /// line 0 in the same view. Whichever of the two views reports first.
    @Test(arguments: [true, false]) func aLineRenumberedByARemovalStaysClickable(leavesFirst: Bool) {
        let store = TranscriptQAWordFrames(), gone = UUID(), stays = UUID()
        store.appear(line: 0, view: gone); store.move(view: gone, to: .zero)
        store.appear(line: 1, view: stays); store.move(view: stays, to: CGPoint(x: 0, y: 50))
        store.place(line: 0, frames: word(0)); store.place(line: 1, frames: word(1)); store.flush()

        store.keep(wordIDs: [0])
        if leavesFirst { store.disappear(view: gone) }
        store.renumber(view: stays, line: 0)
        if !leavesFirst { store.disappear(view: gone) }
        #expect(store.frames == [0: CGRect(x: 0, y: 50, width: 10, height: 15)])
    }

    @Test func linesThatTradePlacesKeepTheirOwnWords() {
        let store = TranscriptQAWordFrames(), a = UUID(), b = UUID()
        store.appear(line: 0, view: a); store.move(view: a, to: .zero)
        store.appear(line: 1, view: b); store.move(view: b, to: CGPoint(x: 0, y: 50))
        store.place(line: 0, frames: word(0))
        store.place(line: 1, frames: word(1).merging(word(2)) { $1 }); store.flush()

        // The longer line comes first now, so the words are numbered anew.
        store.renumber(view: a, line: 1); store.renumber(view: b, line: 0)
        store.place(line: 0, frames: word(0).merging(word(1)) { $1 })
        store.place(line: 1, frames: word(2)); store.flush()
        #expect(store.frames.mapValues(\.minY) == [0: 50, 1: 50, 2: 0])
    }

    @Test func aLineRenumberedOffScreenPublishesNothing() {
        let store = TranscriptQAWordFrames()
        store.place(line: 0, frames: word(0)); store.flush()
        store.move(view: view, to: .zero)
        store.renumber(view: view, line: 0)
        #expect(store.frames.isEmpty)
        store.appear(line: 0, view: view)
        #expect(store.frames.keys.sorted() == [0])
    }
}
