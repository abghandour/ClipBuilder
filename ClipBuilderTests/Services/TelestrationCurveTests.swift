import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

/// Curved lines and arrows: a bend the stroke passes through, its handles in
/// the editor, and the arrow head on the curve's tangent.
@MainActor struct TelestrationCurveTests {
    private let start = CGPoint(x: 0.2, y: 0.5), end = CGPoint(x: 0.8, y: 0.5)
    private func figure(_ kind: Telestration.Figure.Kind = .line, bend: CGPoint? = CGPoint(x: 0.5, y: 0.3)) -> Telestration.Figure {
        Telestration.Figure(kind: kind, points: [start, end], bend: bend)
    }
    private func close(_ a: CGPoint, _ b: CGPoint, _ tolerance: CGFloat = 1e-9) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
    }

    @Test func aCurveRunsFromStartToEndThroughItsBend() {
        let spine = TelestrationRules.spine(of: figure())
        #expect(spine.count == TelestrationRules.curveSegments + 1)
        #expect(close(spine[0], start) && close(spine[spine.count - 1], end))
        #expect(close(spine[TelestrationRules.curveSegments / 2], CGPoint(x: 0.5, y: 0.3)))
        // Above the straight line all the way, as the bend is.
        #expect(spine.dropFirst().dropLast().allSatisfy { $0.y < 0.5 })
        #expect(TelestrationRules.spine(of: figure(bend: nil)) == [start, end])
        #expect(TelestrationRules.paths(for: figure(), progress: 1, aspect: 1) == [spine])
    }

    @Test func onlyLinesAndArrowsKeepABendAndOldDrawingsDecodeStraight() throws {
        #expect(figure(.arrow).isCurved && figure(.arrow).label == "Arrow, curved")
        #expect(figure(.line, bend: nil).label == "Line")
        for kind in [Telestration.Figure.Kind.oval, .rectangle, .cross, .stamp, .free] {
            #expect(Telestration.Figure(kind: kind, points: [start, end], bend: CGPoint(x: 0.5, y: 0.3)).bend == nil)
        }
        #expect(figure(bend: CGPoint(x: 1.4, y: -2)).bend == CGPoint(x: 1, y: 0))
        #expect(figure(bend: CGPoint(x: CGFloat.nan, y: 0.2)).bend == nil)

        let drawing = Telestration(time: 1, figures: [figure(.arrow)])
        let decoded = try JSONDecoder().decode(Telestration.self, from: JSONEncoder().encode(drawing))
        #expect(decoded == drawing && decoded.figures[0].bend == CGPoint(x: 0.5, y: 0.3))
        let old = Data(#"{"time":1,"figures":[{"kind":"arrow","points":[[0.2,0.5],[0.8,0.5]],"color":"yellow","width":0.01}]}"#.utf8)
        #expect(try JSONDecoder().decode(Telestration.self, from: old).figures.first?.bend == nil)
    }

    @Test func aCurvedArrowsHeadFollowsTheTangentAtItsTip() {
        // The curve arrives at its end heading right and down; a straight arrow heads right.
        let paths = TelestrationRules.paths(for: figure(.arrow), progress: 1, aspect: 1)
        #expect(paths.count == 3)
        #expect(TelestrationRules.curveControl(of: figure(.arrow)).map { close($0, CGPoint(x: 0.5, y: 0.1)) } == true)
        let left = paths[1][1], right = paths[2][1]
        let middle = CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2)
        // The head's middle lies back along the tangent, from the end towards the control point.
        let back = CGPoint(x: middle.x - end.x, y: middle.y - end.y)
        let tangent = CGPoint(x: 0.5 - end.x, y: 0.1 - end.y)
        #expect(abs(back.x * tangent.y - back.y * tangent.x) < 1e-9)
        #expect(back.x * tangent.x + back.y * tangent.y > 0)
        // As large as a straight arrow's head, not shrunk to the last small piece of the polyline.
        let straight = TelestrationRules.paths(for: figure(.arrow, bend: nil), progress: 1, aspect: 1)
        let size = { (path: [CGPoint]) in hypot(path[1].x - path[0].x, path[1].y - path[0].y) }
        #expect(abs(size(paths[1]) - size(straight[1])) < 1e-9)
        // The shaft is drawn first; the head opens over the last fifth.
        #expect(TelestrationRules.paths(for: figure(.arrow), progress: 0.8, aspect: 1).count == 1)
    }

    @Test func aCurveIsHitOnItsArcNotOnItsChord() {
        let figures = [figure()]
        #expect(TelestrationRules.figure(at: CGPoint(x: 0.5, y: 0.3), in: figures, aspect: 1) == 0)
        #expect(TelestrationRules.figure(at: CGPoint(x: 0.5, y: 0.5), in: figures, aspect: 1) == nil)
    }

    @Test func handlesSitOnTheEndsAndTheBendAndOnlyOnLinesAndArrows() {
        #expect(TelestrationRules.handles(of: figure()).map(\.handle) == [.start, .end, .bend])
        #expect(TelestrationRules.handles(of: figure()).map(\.point) == [start, end, CGPoint(x: 0.5, y: 0.3)])
        #expect(TelestrationRules.handles(of: figure(bend: nil)).last?.point == CGPoint(x: 0.5, y: 0.5))
        #expect(TelestrationRules.handles(of: Telestration.Figure(kind: .oval, points: [start, end])).isEmpty)
        #expect(TelestrationRules.handle(at: CGPoint(x: 0.21, y: 0.5), of: figure(), aspect: 1) == .start)
        #expect(TelestrationRules.handle(at: CGPoint(x: 0.5, y: 0.31), of: figure(), aspect: 1) == .bend)
        #expect(TelestrationRules.handle(at: CGPoint(x: 0.5, y: 0.5), of: figure(), aspect: 1) == nil)
        // A short figure: its handles reach a fifth of its length, so the
        // stroke between them is left for moving it whole.
        let short = Telestration.Figure(kind: .line, points: [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.6, y: 0.5)])
        #expect(TelestrationRules.handle(at: CGPoint(x: 0.55, y: 0.5), of: short, aspect: 1) == .bend)
        #expect(TelestrationRules.handle(at: CGPoint(x: 0.515, y: 0.5), of: short, aspect: 1) == .start)
        #expect(TelestrationRules.handle(at: CGPoint(x: 0.525, y: 0.5), of: short, aspect: 1) == nil)
        #expect(TelestrationRules.handle(at: CGPoint(x: 0.575, y: 0.5), of: short, aspect: 1) == nil)
    }

    @Test func draggingAHandleReshapesAndABendBroughtBackStraightens() {
        let bent = TelestrationRules.dragging(.bend, of: figure(bend: nil), to: CGPoint(x: 0.5, y: 0.2), aspect: 1)
        #expect(bent.bend == CGPoint(x: 0.5, y: 0.2) && bent.points == [start, end])
        #expect(TelestrationRules.dragging(.bend, of: bent, to: CGPoint(x: 0.4, y: 0.505), aspect: 1).bend == nil)
        let moved = TelestrationRules.dragging(.end, of: bent, to: CGPoint(x: 0.9, y: 1.4), aspect: 1)
        #expect(moved.points == [start, CGPoint(x: 0.9, y: 1)] && moved.bend == bent.bend)
        let oval = Telestration.Figure(kind: .oval, points: [start, end])
        #expect(TelestrationRules.dragging(.bend, of: oval, to: CGPoint(x: 0.5, y: 0.2), aspect: 1) == oval)
    }

    @Test func theDefaultBendIsOffTheMiddleAndMovingAFigureCarriesItsBend() throws {
        let bend = try #require(TelestrationRules.defaultBend(of: figure(bend: nil), aspect: 1))
        #expect(close(bend, CGPoint(x: 0.5, y: 0.38)))
        // On a 2:1 frame a vertical line bends sideways by a fifth of its on-screen length.
        let vertical = Telestration.Figure(kind: .line, points: [CGPoint(x: 0.5, y: 0.2), CGPoint(x: 0.5, y: 0.8)])
        #expect(close(try #require(TelestrationRules.defaultBend(of: vertical, aspect: 2)), CGPoint(x: 0.56, y: 0.5)))
        #expect(TelestrationRules.defaultBend(of: Telestration.Figure(kind: .line, points: [start, start]), aspect: 1) == nil)

        let moved = TelestrationRules.moved(figure(), by: CGSize(width: 0.1, height: -0.9))
        // Held inside the frame by the bend, the highest point.
        #expect(close(try #require(moved.bend), CGPoint(x: 0.6, y: 0)))
        #expect(close(moved.points[0], CGPoint(x: 0.3, y: 0.2)))
    }

    @Test func theEditorCurvesStraightensAndTurnsALineIntoAnArrow() {
        let editor = TelestratorEditor(initialTime: 0, duration: 10, aspect: 1,
                                       existing: Telestration(figures: [figure(bend: nil)]))
        editor.select(0)
        #expect(editor.canCurve && editor.canSetHead && !editor.showsCurved && !editor.showsHead)
        editor.setCurved(true)
        #expect(editor.drawing.figures[0].bend.map { close($0, CGPoint(x: 0.5, y: 0.38)) } == true)
        editor.setHead(true)
        #expect(editor.drawing.figures[0].kind == .arrow && editor.drawing.figures[0].isCurved)
        #expect(editor.showsCurved && editor.showsHead)
        // The selected arrow's head and curve are its own: the next figure drawn gets neither.
        #expect(!editor.head && !editor.curved)
        editor.setCurved(false)
        editor.setHead(false)
        #expect(editor.drawing.figures[0] == figure(bend: nil))
        editor.undo()
        #expect(editor.drawing.figures[0].kind == .arrow)
    }

    @Test func draggingAFigureInTheListReordersAndKeepsTheSelectionOnItsFigure() {
        let a = figure(), b = figure(.arrow), c = figure(bend: nil)
        let editor = TelestratorEditor(initialTime: 0, duration: 10, aspect: 1,
                                       existing: Telestration(figures: [a, b, c]))
        editor.select(0)
        editor.move(from: IndexSet(integer: 0), to: 3) // The first row dropped after the last.
        #expect(editor.drawing.figures == [b, c, a] && editor.selected == 2)
        editor.move(from: IndexSet(integer: 2), to: 1)
        #expect(editor.drawing.figures == [b, a, c] && editor.selected == 1)
        // Dropped where it already is: nothing changes, nothing to undo.
        editor.undo()
        editor.move(from: IndexSet(integer: 1), to: 1)
        editor.move(from: IndexSet(integer: 1), to: 2)
        #expect(editor.drawing.figures == [b, c, a] && editor.undoDrawing == nil)
    }

    @Test func deletingAFigureFromTheListKeepsTheSelectionOnItsFigure() {
        let editor = TelestratorEditor(initialTime: 0, duration: 10, aspect: 1,
                                       existing: Telestration(figures: [figure(), figure(.arrow), figure(bend: nil)]))
        editor.select(2)
        editor.delete(0)
        #expect(editor.drawing.figures.count == 2 && editor.selected == 1)
        editor.delete(1)
        #expect(editor.selected == nil && editor.drawing.figures == [figure(.arrow)])
    }

    @Test func aCurvedArrowKeepsItsHeadWhenItsControlPointSitsOnTheTip() {
        // The control point is 2·bend − (start + end)/2, here exactly the end.
        let tip = CGPoint(x: 0.6, y: 0.25)
        let bend = CGPoint(x: (0.2 + 3 * tip.x) / 4, y: (0.5 + 3 * tip.y) / 4)
        let arrow = Telestration.Figure(kind: .arrow, points: [start, tip], width: 0.01, bend: bend)
        let paths = TelestrationRules.paths(for: arrow, progress: 1, aspect: 1)
        #expect(paths.count == 3)
        let branch = paths[1]
        // Full size: five widths, not shrunk by the zero-length control-to-tip distance.
        #expect(abs(TelestrationRules.distance(branch[0], branch[1], aspect: 1) - 0.05 * (1 + 0.55 * 0.55).squareRoot()) < 1e-6)
    }

    @Test func pickingADrawingToolLeavesTheSelectionAndRowsKeepTheirIDs() {
        let editor = TelestratorEditor(initialTime: 0, duration: 10, aspect: 1,
            existing: Telestration(figures: [figure(.arrow), Telestration.Figure(kind: .stamp, points: [start, end])]))
        let ids = editor.rowIDs
        #expect(ids.count == 2 && ids[0] != ids[1])
        editor.selectRow(ids[1])
        #expect(editor.selected == 1 && editor.tool == .select && editor.showsSymbols)
        // The icon is selected: the Line tool's controls are for the next figure only once it is chosen.
        editor.choose(.line)
        #expect(editor.selected == nil && editor.tool == .line && !editor.showsSymbols && editor.canCurve)
        editor.selectRow(ids[0])
        editor.choose(.stamp)
        #expect(editor.selected == nil && editor.showsSymbols && !editor.canCurve)
        // Clearing the selection from the list keeps the drawing tool.
        editor.selectRow(nil)
        #expect(editor.tool == .stamp)
        editor.move(from: IndexSet(integer: 0), to: 2)
        #expect(editor.rowIDs == [ids[1], ids[0]])
        editor.delete(0)
        #expect(editor.rowIDs == [ids[0]])
    }
}
