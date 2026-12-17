import CoreGraphics
import Foundation

/// Avoid text and faces for one extracted clip (docs/Text-Avoidance-Plan.md):
/// the clip's burned-in pictures, sorted into elements, placed by
/// `TextAvoidance` around the faces in the clean picture and the text that
/// stays put, and split where an element moves only for part of its time.
nonisolated enum ClipTextPlacement {
    /// What one burned-in picture is.
    struct Role: Sendable, Equatable {
        /// nil: never moves (brand layers); the others move when their switch is on.
        var kind: TextAvoidanceOptions.Kind?
        /// Pictures with the same group move together. Captions leave it nil:
        /// pages that follow one another at one place are grouped here, so
        /// pages shorter than the allowed overlap still move over a face.
        var group: Int?

        static let fixed = Role(kind: nil, group: nil)
    }

    /// Everything a clip's extraction needs to place its text.
    struct Request: Sendable {
        var roles: [Role]
        /// The kinds that may move.
        var moving: Set<TextAvoidanceOptions.Kind>
        var tolerance: Double
        /// Where text may go, in output pixels.
        var frame: CGRect
        /// Text drawn into the picture before burn-in (strike stats), on the clip clock.
        var drawn: [TextAvoidance.Obstacle] = []
    }

    /// The pictures as they will be burned in, and what moved.
    struct Result: Sendable {
        var overlays: [RenderEngine.ClipOverlay]
        var moved: Int
        var blocked: Int
        /// One line per element that moved or had nowhere to go: kind, time, offset.
        var notes: [String] = []
    }

    /// Ink rects are measured once per picture.
    static func placed(_ overlays: [RenderEngine.ClipOverlay], request: Request, faces: [TextAvoidance.Obstacle],
                       duration: Double) -> Result {
        var inks: [URL: CGRect?] = [:]
        func ink(_ overlay: RenderEngine.ClipOverlay) -> CGRect? {
            let measured = inks[overlay.png] ?? OverlayMeasure.ink(of: overlay.png)
            inks[overlay.png] = measured
            return measured?.offsetBy(dx: CGFloat(overlay.x), dy: CGFloat(overlay.y))
        }
        let groups = grouped(overlays, roles: request.roles, duration: duration)
        var elements: [TextAvoidance.Element] = []
        for (id, group) in groups.enumerated() {
            let rects = group.members.compactMap { ink(overlays[$0]) }
            guard let first = rects.first else { continue }
            let rect = rects.dropFirst().reduce(first) { $0.union($1) }
            let windows = group.members.map { window(overlays[$0], duration: duration) }
            let kind = group.kind
            elements.append(TextAvoidance.Element(
                id: id, rect: rect, start: windows.map(\.lowerBound).min() ?? 0,
                end: windows.map(\.upperBound).max() ?? duration,
                movable: kind.map { request.moving.contains($0) } ?? false,
                sideways: kind == .nameTags, capped: kind == .nameTags))
        }
        guard elements.contains(where: \.movable) else { return Result(overlays: overlays, moved: 0, blocked: 0) }
        var settings = TextAvoidance.Settings()
        settings.tolerance = request.tolerance
        let placements = TextAvoidance.plan(elements, obstacles: faces + request.drawn, frame: request.frame,
                                            settings: settings)
        var byGroup: [Int: TextAvoidance.Placement] = [:]
        for placement in placements { byGroup[placement.id] = placement }
        var memberGroup: [Int: Int] = [:]
        for (id, group) in groups.enumerated() { for member in group.members { memberGroup[member] = id } }

        var result: [RenderEngine.ClipOverlay] = []
        for (index, overlay) in overlays.enumerated() {
            guard let id = memberGroup[index], let placement = byGroup[id], placement.moves else {
                result.append(overlay)
                continue
            }
            result += split(overlay, by: placement.parts, duration: duration)
        }
        let notes = placements.filter { $0.moves || $0.blocked }.map { placement in
            let name = groups[placement.id].kind.map(TextAvoidanceOptions.label) ?? "Fixed"
            let parts = placement.parts.filter { $0.dx != 0 || $0.dy != 0 }.map {
                String(format: "%.1f–%.1f s by (%d, %d)", $0.start, $0.end, Int($0.dx), Int($0.dy))
            }
            return "\(name): " + (parts.isEmpty ? "stays" : parts.joined(separator: ", "))
                + (placement.blocked ? " (nowhere clear for part of it)" : "")
        }
        return Result(overlays: result, moved: placements.filter(\.moves).count,
                      blocked: placements.filter(\.blocked).count, notes: notes)
    }

    /// One picture over the parts of its element's placement: a copy per
    /// part it is up in, moved by that part's offset.
    static func split(_ overlay: RenderEngine.ClipOverlay, by parts: [TextAvoidance.Part],
                      duration: Double) -> [RenderEngine.ClipOverlay] {
        let own = window(overlay, duration: duration)
        var pieces: [RenderEngine.ClipOverlay] = []
        for part in parts {
            let start = max(own.lowerBound, part.start), end = min(own.upperBound, part.end)
            guard end > start + 1e-3 else { continue }
            var piece = overlay
            piece.x += Int(part.dx.rounded())
            piece.y += Int(part.dy.rounded())
            if parts.count > 1 || overlay.start != nil || overlay.end != nil {
                piece.start = start
                piece.end = end
                // The renderer animates whole-clip pictures only: a timed piece cuts in.
                piece.animation = nil
            }
            pieces.append(piece)
        }
        return pieces.isEmpty ? [overlay] : pieces
    }

    static func window(_ overlay: RenderEngine.ClipOverlay, duration: Double) -> ClosedRange<Double> {
        let start = max(0, overlay.start ?? 0)
        return start...max(start, overlay.end ?? duration)
    }

    struct Group: Equatable {
        var kind: TextAvoidanceOptions.Kind?
        var members: [Int]
    }

    /// The elements: pictures with the same group, each fixed picture on
    /// its own, and captions in runs of pages that follow one another at
    /// one height (a gap under 0.3 s still follows).
    static func grouped(_ overlays: [RenderEngine.ClipOverlay], roles: [Role], duration: Double) -> [Group] {
        var result: [Group] = []
        var named: [Int: Int] = [:]
        var captions: [Int] = []
        for index in overlays.indices {
            let role = roles.indices.contains(index) ? roles[index] : .fixed
            if role.kind == .captions, role.group == nil {
                captions.append(index)
            } else if let group = role.group, role.kind != nil {
                if let at = named[group] { result[at].members.append(index) } else {
                    named[group] = result.count
                    result.append(Group(kind: role.kind, members: [index]))
                }
            } else {
                result.append(Group(kind: role.kind, members: [index]))
            }
        }
        // Runs per caption line (its y): the states of one page share it.
        let lines = Dictionary(grouping: captions) { overlays[$0].y }
        for line in lines.keys.sorted() {
            let members = lines[line, default: []].sorted {
                window(overlays[$0], duration: duration).lowerBound < window(overlays[$1], duration: duration).lowerBound
            }
            var run: [Int] = []
            var runEnd = -Double.infinity
            for member in members {
                let span = window(overlays[member], duration: duration)
                if !run.isEmpty, span.lowerBound > runEnd + 0.3 {
                    result.append(Group(kind: .captions, members: run))
                    run = []
                }
                run.append(member)
                runEnd = max(runEnd, span.upperBound)
            }
            if !run.isEmpty { result.append(Group(kind: .captions, members: run)) }
        }
        return result
    }
}
