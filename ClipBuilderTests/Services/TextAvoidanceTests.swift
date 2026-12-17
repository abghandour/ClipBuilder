import CoreGraphics
import Testing
@testable import Clip_Builder

/// docs/Text-Avoidance-Plan.md: text keeps clear of faces and other text,
/// over time, with a tolerance.
@Suite("Text avoidance")
struct TextAvoidanceTests {
    private let frame = CGRect(x: 0, y: 0, width: 1080, height: 1920)
    private let caption = CGRect(x: 140, y: 1400, width: 800, height: 120)
    private func face(_ start: Double, _ end: Double, y: CGFloat = 1350) -> TextAvoidance.Obstacle {
        .init(rect: CGRect(x: 300, y: y, width: 400, height: 300), start: start, end: end)
    }

    @Test func nothingInTheWayStays() {
        let plan = TextAvoidance.plan([.init(id: 1, rect: caption, start: 0, end: 5)], obstacles: [], frame: frame)
        #expect(plan == [.init(id: 1, parts: [.init(start: 0, end: 5, dx: 0, dy: 0)])])
    }

    @Test func aShortClashUpToTheToleranceIsAllowed() {
        let element = TextAvoidance.Element(id: 1, rect: caption, start: 0, end: 5)
        #expect(!TextAvoidance.plan([element], obstacles: [face(2, 2.9)], frame: frame)[0].moves)
        // Longer than the tolerance: it moves.
        #expect(TextAvoidance.plan([element], obstacles: [face(2, 3.5)], frame: frame)[0].moves)
        // A tolerance of 3 s lets that one pass.
        var settings = TextAvoidance.Settings()
        settings.tolerance = 3
        #expect(!TextAvoidance.plan([element], obstacles: [face(2, 3.5)], frame: frame, settings: settings)[0].moves)
    }

    @Test func oneNearbyPlaceIsUsedForTheWholeTime() throws {
        // A face just above the caption's top edge for the whole time: the caption slides down a little.
        let plan = TextAvoidance.plan([.init(id: 1, rect: caption, start: 0, end: 6)],
                                      obstacles: [face(0, 6, y: 1150)], frame: frame)
        let parts = plan[0].parts
        #expect(parts.count == 1 && parts[0].start == 0 && parts[0].end == 6)
        #expect(parts[0].dx == 0 && parts[0].dy > 0 && parts[0].dy < 1920 * 0.15)
        let moved = caption.offsetBy(dx: 0, dy: parts[0].dy)
        #expect(!moved.intersects(face(0, 6, y: 1150).rect))
    }

    @Test func tooFarForTheWholeTimeMovesOnlyDuringTheClash() {
        // A tall face in the middle of a long caption: clearing it needs a big move, so only that stretch moves.
        let tall = TextAvoidance.Obstacle(rect: CGRect(x: 300, y: 1000, width: 400, height: 700), start: 3, end: 6)
        let plan = TextAvoidance.plan([.init(id: 1, rect: caption, start: 0, end: 10)], obstacles: [tall], frame: frame)
        let parts = plan[0].parts
        #expect(parts.count == 3)
        #expect(parts[0] == .init(start: 0, end: 3, dx: 0, dy: 0))
        #expect(parts[1].start == 3 && parts[1].end == 6 && parts[1].dy != 0)
        #expect(parts[2] == .init(start: 6, end: 10, dx: 0, dy: 0))
    }

    @Test func theLaterElementMoves() {
        // Two captions-sized items in the same place: the one that comes later yields.
        let first = TextAvoidance.Element(id: 1, rect: caption, start: 0, end: 8)
        let later = TextAvoidance.Element(id: 2, rect: caption, start: 2, end: 8)
        let plan = TextAvoidance.plan([later, first], obstacles: [], frame: frame)
        #expect(!plan[1].moves && plan[0].moves)
        #expect(plan[0].id == 2)
    }

    @Test func fixedElementsNeverMove() {
        let fixed = TextAvoidance.Element(id: 1, rect: caption, start: 2, end: 8, movable: false)
        let flagged = TextAvoidance.Element(id: 2, rect: caption, start: 0, end: 8)
        let plan = TextAvoidance.plan([fixed, flagged], obstacles: [], frame: frame)
        #expect(!plan[0].moves && plan[1].moves)
    }

    @Test func nameTagsMaySlideSideways() {
        let tag = TextAvoidance.Element(id: 1, rect: CGRect(x: 60, y: 300, width: 300, height: 80), start: 0, end: 4,
                                        sideways: true)
        // A face over the tag's right end only: sliding left is shorter than moving down past it.
        let faceRight = TextAvoidance.Obstacle(rect: CGRect(x: 330, y: 100, width: 220, height: 600), start: 0, end: 4)
        let parts = TextAvoidance.plan([tag], obstacles: [faceRight], frame: frame)[0].parts
        #expect(parts.count == 1 && parts[0].dy == 0 && parts[0].dx < 0)
    }

    @Test func aNameTagCrossesToTheOtherSideBeforeDroppingFar() {
        // A wide tag top left, the head under all of it: the other side of the frame is nearer than below the chin.
        let tag = TextAvoidance.Element(id: 1, rect: CGRect(x: 40, y: 40, width: 460, height: 100), start: 0, end: 6,
                                        sideways: true)
        let head = TextAvoidance.Obstacle(rect: CGRect(x: 100, y: 0, width: 420, height: 850), start: 0, end: 6)
        let parts = TextAvoidance.plan([tag], obstacles: [head], frame: frame)[0].parts
        #expect(parts.count == 1 && parts[0].dy == 0)
        #expect(tag.rect.offsetBy(dx: parts[0].dx, dy: 0).minX > head.rect.maxX)
    }

    @Test func aNameTagNeverMovesFartherThanTheCap() {
        // A wide tag over a tall head: the only clear place is far below the chin.
        let tag = TextAvoidance.Element(id: 1, rect: CGRect(x: 40, y: 40, width: 1000, height: 100), start: 0, end: 6,
                                        sideways: true, capped: true)
        let head = TextAvoidance.Obstacle(rect: CGRect(x: 300, y: 0, width: 420, height: 850), start: 0, end: 6)
        let plan = TextAvoidance.plan([tag], obstacles: [head], frame: frame)[0]
        #expect(!plan.moves && plan.blocked)
        // Uncapped, the same element goes below the head.
        var free = tag
        free.capped = false
        #expect(TextAvoidance.plan([free], obstacles: [head], frame: frame)[0].moves)
    }

    @Test func nowhereToGoIsBlocked() {
        let wall = TextAvoidance.Obstacle(rect: frame, start: 0, end: 5)
        let plan = TextAvoidance.plan([.init(id: 1, rect: caption, start: 0, end: 5)], obstacles: [wall], frame: frame)
        #expect(plan[0].blocked && !plan[0].moves)
    }

    @Test func clashesCloserThanTheShortestPartJoin() {
        let tall = { (start: Double, end: Double) in
            TextAvoidance.Obstacle(rect: CGRect(x: 300, y: 1000, width: 400, height: 700), start: start, end: end)
        }
        // Two long clashes 0.3 s apart: one moved stretch, not a jump home and back.
        let plan = TextAvoidance.plan([.init(id: 1, rect: caption, start: 0, end: 12)],
                                      obstacles: [tall(3, 5), tall(5.3, 7)], frame: frame)
        let moved = plan[0].parts.filter { $0.dy != 0 || $0.dx != 0 }
        #expect(moved.count == 1 && moved[0].start == 3 && moved[0].end == 7)
    }
}
