import CoreGraphics
import Foundation

// Pure geometry shared by the editor and painter; no view or actor dependencies.
extension TelestrationRules {
    /// `progress` is geometric progress, already eased by `state` when animated.
    /// All distances and directions use frame-height units (source x * aspect).
    static func paths(for figure: Telestration.Figure, progress: Double, aspect: CGFloat) -> [[CGPoint]] {
        guard aspect.isFinite, aspect > 0, progress.isFinite, progress > 0,
              figure.points.count >= 2 else { return [] }
        let amount = min(1, progress)
        let start = figure.points[0], end = figure.points[1]
        switch figure.kind {
        case .line:
            return [revealed(spine(of: figure), progress: amount, aspect: aspect)]
        case .free, .arrow:
            let hasHead = figure.kind == .arrow || figure.head == true
            let spine = spine(of: figure)
            let stroke = revealed(spine, progress: hasHead ? min(1, amount / 0.8) : amount, aspect: aspect)
            // A curve's head follows the tangent at its tip, which runs from
            // the curve's control point; the short last piece of its polyline
            // would also make the head tiny.
            // A control point on the tip itself gives no direction: the
            // polyline's own last pieces do then.
            let towards = Array(spine.dropLast()) + (curveControl(of: figure).map { [$0] } ?? [])
            guard hasHead, amount > 0.8, let tip = spine.last,
                  let previous = towards.last(where: { distance($0, tip, aspect: aspect) > 1e-6 }) else {
                return [stroke]
            }
            let length = distance(previous, tip, aspect: aspect)
            let dx = (tip.x - previous.x) * aspect / length, dy = (tip.y - previous.y) / length
            // A curve's head is sized by its span, not by how near its control point is to the tip.
            let reach = figure.isCurved ? max(length, distance(start, end, aspect: aspect)) : length
            let size = min(figure.width * 5, reach * 0.4) * CGFloat((amount - 0.8) / 0.2)
            let left = CGPoint(x: tip.x + (-dx - dy * 0.55) * size / aspect,
                               y: tip.y + (-dy + dx * 0.55) * size)
            let right = CGPoint(x: tip.x + (-dx + dy * 0.55) * size / aspect,
                                y: tip.y + (-dy - dx * 0.55) * size)
            // Do not clamp constructed branches: that skews their geometry at a
            // frame edge. The painter clips to the frame; stored points stay bounded.
            return [stroke, [tip, left], [tip, right]]
        case .oval:
            let center = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            let rx = abs(end.x - start.x) / 2, ry = abs(end.y - start.y) / 2
            var points = (0..<96).map { index in
                let angle = CGFloat(index) * 2 * .pi / 96 - .pi / 2
                return CGPoint(x: center.x + rx * cos(angle), y: center.y + ry * sin(angle))
            }
            points.append(points[0])
            return [revealed(points, progress: amount, aspect: aspect)]
        case .rectangle:
            return [revealed(boxCorners(for: figure), progress: amount, aspect: aspect)]
        case .cross:
            let box = boxCorners(for: figure)
            var result = [revealed([box[0], box[2]], progress: min(1, amount * 2), aspect: aspect)]
            if amount > 0.5 {
                result.append(revealed([box[1], box[3]], progress: (amount - 0.5) * 2, aspect: aspect))
            }
            return result
        case .stamp:
            return [] // Scale and opacity, never a traced stroke.
        }
    }

    /// Pieces in a curved line's polyline: smooth at 4K, cheap to hit-test.
    static let curveSegments = 48

    /// The stroke of a line, arrow or free line from start to end: the stored
    /// points, or the arc through `bend` for a curved line or arrow.
    static func spine(of figure: Telestration.Figure) -> [CGPoint] {
        guard let control = curveControl(of: figure) else { return figure.points }
        let start = figure.points[0], end = figure.points[1]
        return (0...curveSegments).map { index in
            let t = CGFloat(index) / CGFloat(curveSegments), u = 1 - t
            return CGPoint(x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                           y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
        }
    }

    /// The control point of the quadratic curve that passes through `bend`
    /// halfway along; nil for a straight or other figure. It may lie outside
    /// the frame: the painter clips, stored points stay bounded.
    static func curveControl(of figure: Telestration.Figure) -> CGPoint? {
        guard figure.kind == .line || figure.kind == .arrow, figure.points.count == 2,
              let bend = figure.bend else { return nil }
        let start = figure.points[0], end = figure.points[1]
        return CGPoint(x: 2 * bend.x - (start.x + end.x) / 2, y: 2 * bend.y - (start.y + end.y) / 2)
    }

    /// The parts of a selected line or arrow that can be dragged on their own.
    nonisolated enum Handle: Equatable, Sendable { case start, end, bend }

    /// Where the handles of a line or arrow sit; none for other figures. The
    /// bend handle of a straight one waits at the middle.
    static func handles(of figure: Telestration.Figure) -> [(handle: Handle, point: CGPoint)] {
        guard figure.kind == .line || figure.kind == .arrow, figure.points.count == 2 else { return [] }
        let start = figure.points[0], end = figure.points[1]
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        return [(.start, start), (.end, end), (.bend, figure.bend ?? middle)]
    }

    /// The handle under the pointer. The bend wins a tie, so a short figure can
    /// still be bent. A handle reaches at most a fifth of the figure's length,
    /// so the stroke between handles is left for moving a short figure whole.
    static func handle(at point: CGPoint, of figure: Telestration.Figure, aspect: CGFloat,
                       tolerance: CGFloat = 0.025) -> Handle? {
        guard aspect.isFinite, aspect > 0, figure.points.count == 2 else { return nil }
        let tolerance = min(tolerance, distance(figure.points[0], figure.points[1], aspect: aspect) * 0.2)
        return handles(of: figure)
            .map { (handle: $0.handle, distance: distance($0.point, point, aspect: aspect)) }
            .filter { $0.distance <= tolerance }
            .min { ($0.distance, $0.handle == .bend ? 0 : 1) < ($1.distance, $1.handle == .bend ? 0 : 1) }?.handle
    }

    /// The figure with one handle moved. A bend brought back to within
    /// `snap` (frame heights) of the straight line makes it straight again.
    static func dragging(_ handle: Handle, of figure: Telestration.Figure, to point: CGPoint, aspect: CGFloat,
                         snap: CGFloat = 0.012) -> Telestration.Figure {
        guard figure.kind == .line || figure.kind == .arrow, figure.points.count == 2 else { return figure }
        var result = figure
        let point = clamped(point)
        switch handle {
        case .start: result.points[0] = point
        case .end: result.points[1] = point
        case .bend:
            let near = segmentDistance(point, figure.points[0], figure.points[1], aspect: aspect) <= snap
            result.bend = near ? nil : point
        }
        return result
    }

    /// Where the bend starts when a straight line or arrow is made curved: off
    /// the middle by a fifth of its length, to the left of its direction.
    static func defaultBend(of figure: Telestration.Figure, aspect: CGFloat) -> CGPoint? {
        guard figure.kind == .line || figure.kind == .arrow, figure.points.count == 2,
              aspect.isFinite, aspect > 0 else { return nil }
        let start = figure.points[0], end = figure.points[1]
        let dx = (end.x - start.x) * aspect, dy = end.y - start.y
        guard hypot(dx, dy) > 0 else { return nil }
        // Perpendicular in frame-height units, back in source units.
        return clamped(CGPoint(x: (start.x + end.x) / 2 + dy * 0.2 / aspect,
                               y: (start.y + end.y) / 2 - dx * 0.2))
    }

    static func boxCorners(for figure: Telestration.Figure) -> [CGPoint] {
        guard figure.points.count >= 2 else { return [] }
        let a = figure.points[0], b = figure.points[1]
        let topLeft = CGPoint(x: min(a.x, b.x), y: min(a.y, b.y))
        return [topLeft, CGPoint(x: max(a.x, b.x), y: topLeft.y),
                CGPoint(x: max(a.x, b.x), y: max(a.y, b.y)),
                CGPoint(x: topLeft.x, y: max(a.y, b.y)), topLeft]
    }

    static func stampState(for figure: Telestration.Figure, progress: Double) -> (scale: CGFloat, opacity: CGFloat) {
        let amount = figure.kind == .stamp && progress.isFinite ? CGFloat(min(1, max(0, progress))) : 0
        return (0.6 + 0.4 * amount, amount)
    }

    private static func revealed(_ points: [CGPoint], progress: Double, aspect: CGFloat) -> [CGPoint] {
        guard let first = points.first, progress > 0 else { return [] }
        if progress >= 1 { return points }
        let lengths = zip(points, points.dropFirst()).map { distance($0.0, $0.1, aspect: aspect) }
        var remaining = lengths.reduce(0, +) * CGFloat(progress)
        var result = [first]
        for (index, length) in lengths.enumerated() {
            if length == 0 { continue }
            if remaining <= 0 { break }
            if remaining >= length {
                result.append(points[index + 1])
                remaining -= length
            } else {
                let a = points[index], b = points[index + 1], fraction = remaining / length
                result.append(CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction))
                break
            }
        }
        return result
    }

    /// The last figure is painted on top and wins an overlapping hit.
    static func figure(at point: CGPoint, in figures: [Telestration.Figure], aspect: CGFloat,
                       tolerance: CGFloat = 0.015) -> Int? {
        guard aspect.isFinite, aspect > 0 else { return nil }
        return figures.indices.reversed().first { index in
            let figure = figures[index]
            if figure.kind == .stamp {
                let corners = boxCorners(for: figure)
                return corners.count == 5 && point.x >= corners[0].x && point.x <= corners[2].x
                    && point.y >= corners[0].y && point.y <= corners[2].y
            }
            return paths(for: figure, progress: 1, aspect: aspect).contains { points in
                zip(points, points.dropFirst()).contains {
                    segmentDistance(point, $0.0, $0.1, aspect: aspect) <= max(0, tolerance) + figure.width / 2
                }
            }
        }
    }

    /// Keep icon boxes square on screen, even when the drag reaches a frame edge.
    static func squareEnd(from start: CGPoint, to end: CGPoint, aspect: CGFloat) -> CGPoint {
        guard aspect.isFinite, aspect > 0 else { return start }
        let sx: CGFloat = end.x < start.x ? -1 : 1, sy: CGFloat = end.y < start.y ? -1 : 1
        let requested = max(abs(end.x - start.x) * aspect, abs(end.y - start.y))
        let availableX = (sx > 0 ? 1 - start.x : start.x) * aspect
        let availableY = sy > 0 ? 1 - start.y : start.y
        let side = min(requested, availableX, availableY)
        return CGPoint(x: start.x + sx * side / aspect, y: start.y + sy * side)
    }
}
