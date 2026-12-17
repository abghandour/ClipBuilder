import CoreGraphics
import Foundation

/// "Avoid collision and faces" (docs/Text-Avoidance-Plan.md): where each
/// text element goes so it does not cover another one or a face for longer
/// than the allowed overlap. Pixels, y down; seconds on one clock.
///
/// Elements are placed in the order they appear, so the one that comes
/// later moves. Each first gets one place for its whole time on screen;
/// only when that is impossible, or too far from its own spot, does it move
/// for the stretch of each clash and come back after.
nonisolated enum TextAvoidance {
    /// A text element: where it is drawn and when.
    struct Element: Sendable, Equatable {
        var id: Int
        var rect: CGRect
        var start: Double
        var end: Double
        /// False: it is drawn where it is and other elements avoid it.
        var movable = true
        /// May also move left or right (name tags), as far as the other side.
        var sideways = false
        /// Never moves farther than `Settings.cappedDistance` (name tags): with
        /// nowhere that near, it stays and is reported blocked.
        var capped = false
    }

    /// Something to keep clear of: a face, the logo, or an unflagged element.
    struct Obstacle: Sendable, Equatable {
        var rect: CGRect
        var start: Double
        var end: Double
    }

    struct Settings: Sendable, Equatable {
        /// A clash up to this long (continuous) is allowed.
        var tolerance = 1.0
        /// Farther than this (fraction of the frame height) and one place for
        /// the whole time is "too far": the element moves only while it must.
        var maximumDistance = 0.15
        /// No part of a moving element is shorter than this.
        var shortestPart = 0.5
        /// Space kept between an element and what it avoids, fraction of the height.
        var gap = 0.012
        /// The farthest a capped element (a name tag) moves, fraction of the height.
        // 22 %: just under the chin from a tag over the face (take 1664, 374 px
        // of 1920) passes; a drop down to the chest (500–620 px) does not.
        var cappedDistance = 0.22
    }

    /// One stretch of an element's time and how far it is moved then.
    struct Part: Sendable, Equatable {
        var start: Double
        var end: Double
        var dx: CGFloat
        var dy: CGFloat
    }

    struct Placement: Sendable, Equatable {
        var id: Int
        /// In time order, covering the element's whole time. One part with
        /// no move means it stays where it is.
        var parts: [Part]
        /// It clashes longer than allowed and had nowhere clear to go.
        var blocked = false

        var moves: Bool { parts.contains { $0.dx != 0 || $0.dy != 0 } }
    }

    static func plan(_ elements: [Element], obstacles: [Obstacle], frame: CGRect,
                     settings: Settings = Settings()) -> [Placement] {
        var placed: [Obstacle] = obstacles
        // Fixed elements are obstacles from the start; movable ones in the order they appear.
        for element in elements where !element.movable {
            placed.append(Obstacle(rect: element.rect, start: element.start, end: element.end))
        }
        var result: [Int: Placement] = [:]
        let order = elements.enumerated().filter { $0.element.movable }
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        for element in order {
            let placement = place(element, among: placed, frame: frame, settings: settings)
            result[element.id] = placement
            for part in placement.parts {
                placed.append(Obstacle(rect: element.rect.offsetBy(dx: part.dx, dy: part.dy),
                                       start: part.start, end: part.end))
            }
        }
        return elements.map { result[$0.id] ?? Placement(id: $0.id, parts: [Part(start: $0.start, end: $0.end, dx: 0, dy: 0)]) }
    }

    // MARK: One element

    private static func place(_ element: Element, among obstacles: [Obstacle], frame: CGRect,
                              settings: Settings) -> Placement {
        let gap = frame.height * settings.gap
        let window = element.start...max(element.start, element.end)
        let home = Part(start: element.start, end: element.end, dx: 0, dy: 0)
        let clashes = longClashes(element.rect, window: window, obstacles: obstacles, gap: gap, tolerance: settings.tolerance)
        guard !clashes.isEmpty else { return Placement(id: element.id, parts: [home]) }

        let limit = frame.height * settings.maximumDistance
        let cap = element.capped ? frame.height * settings.cappedDistance : .greatestFiniteMagnitude
        let candidates = offsets(for: element, window: window, obstacles: obstacles, frame: frame, gap: gap)
            .filter { hypot($0.x, $0.y) <= cap }
        // One place for the whole time, if one is clear and near enough.
        if let whole = candidates.first(where: { offset in
            hypot(offset.x, offset.y) <= limit
                && longClashes(element.rect.offsetBy(dx: offset.x, dy: offset.y), window: window, obstacles: obstacles,
                               gap: gap, tolerance: settings.tolerance).isEmpty
        }) {
            return Placement(id: element.id, parts: [Part(start: element.start, end: element.end, dx: whole.x, dy: whole.y)])
        }

        // Otherwise move only while each clash lasts: home before and after.
        var parts: [Part] = []
        var blocked = false
        var cursor = element.start
        for stretch in widened(clashes, within: window, shortest: settings.shortestPart) {
            if stretch.lowerBound > cursor + 1e-6 { parts.append(Part(start: cursor, end: stretch.lowerBound, dx: 0, dy: 0)) }
            let near = offsets(for: element, window: stretch, obstacles: obstacles, frame: frame, gap: gap)
                .filter { hypot($0.x, $0.y) <= cap }
            if let offset = near.first(where: { offset in
                (offset.x != 0 || offset.y != 0)
                    && longClashes(element.rect.offsetBy(dx: offset.x, dy: offset.y), window: stretch,
                                   obstacles: obstacles, gap: gap, tolerance: settings.tolerance).isEmpty
            }) {
                parts.append(Part(start: stretch.lowerBound, end: stretch.upperBound, dx: offset.x, dy: offset.y))
            } else {
                blocked = true
                parts.append(Part(start: stretch.lowerBound, end: stretch.upperBound, dx: 0, dy: 0))
            }
            cursor = stretch.upperBound
        }
        if element.end > cursor + 1e-6 { parts.append(Part(start: cursor, end: element.end, dx: 0, dy: 0)) }
        parts = merged(parts)
        // Clear one place for the whole time beats moving back and forth when it is all there is.
        if blocked, let whole = candidates.first(where: { offset in
            longClashes(element.rect.offsetBy(dx: offset.x, dy: offset.y), window: window, obstacles: obstacles,
                        gap: gap, tolerance: settings.tolerance).isEmpty
        }) {
            return Placement(id: element.id, parts: [Part(start: element.start, end: element.end, dx: whole.x, dy: whole.y)])
        }
        return Placement(id: element.id, parts: parts, blocked: blocked)
    }

    /// The stretches (each longer than the tolerance) where `rect` covers
    /// something during `window`.
    static func longClashes(_ rect: CGRect, window: ClosedRange<Double>, obstacles: [Obstacle], gap: CGFloat,
                            tolerance: Double) -> [ClosedRange<Double>] {
        let padded = rect.insetBy(dx: -gap, dy: -gap)
        let spans = obstacles.compactMap { other -> ClosedRange<Double>? in
            let lower = max(window.lowerBound, other.start), upper = min(window.upperBound, other.end)
            guard upper > lower + 1e-6, padded.intersects(other.rect) else { return nil }
            return lower...upper
        }.sorted { $0.lowerBound < $1.lowerBound }
        var joined: [ClosedRange<Double>] = []
        for span in spans {
            if let last = joined.last, span.lowerBound <= last.upperBound + 1e-6 {
                joined[joined.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                joined.append(span)
            }
        }
        return joined.filter { $0.upperBound - $0.lowerBound > tolerance + 1e-6 }
    }

    /// Moves that could clear what is near `element` during `window`,
    /// nearest first: up or down to just past each obstacle's edge, and for
    /// a sideways element (a name tag) left or right too, as far as the
    /// other side of the frame. All stay inside `frame`.
    private static func offsets(for element: Element, window: ClosedRange<Double>, obstacles: [Obstacle],
                                frame: CGRect, gap: CGFloat) -> [CGPoint] {
        let rect = element.rect
        let during = obstacles.filter { $0.start < window.upperBound - 1e-6 && $0.end > window.lowerBound + 1e-6 }
        // Already past an edge: it may stay there, not go further.
        let up = min(0, frame.minY - rect.minY), down = max(0, frame.maxY - rect.maxY)
        let left = min(0, frame.minX - rect.minX), right = max(0, frame.maxX - rect.maxX)
        var result: [CGPoint] = [CGPoint(x: 0, y: 0)]
        func add(_ point: CGPoint) { if !result.contains(point) { result.append(point) } }
        for other in during {
            for dy in [other.rect.minY - gap - rect.maxY, other.rect.maxY + gap - rect.minY] {
                let dy = dy.rounded(dy < 0 ? .down : .up)
                if dy >= up, dy <= down { add(CGPoint(x: 0, y: dy)) }
            }
            guard element.sideways else { continue }
            for dx in [other.rect.minX - gap - rect.maxX, other.rect.maxX + gap - rect.minX] {
                let dx = dx.rounded(dx < 0 ? .down : .up)
                if dx >= left, dx <= right { add(CGPoint(x: dx, y: 0)) }
            }
        }
        // A name tag may also cross to the other side of the frame: flush
        // against either edge, at its own height or at any height tried above.
        if element.sideways {
            let heights = result.map(\.y)
            for dx in [left, right] where dx != 0 {
                for dy in heights { add(CGPoint(x: dx.rounded(dx < 0 ? .down : .up), y: dy)) }
            }
        }
        // Up wins a tie, as in OverlayAvoidance.
        return result.sorted { a, b in
            let da = hypot(a.x, a.y), db = hypot(b.x, b.y)
            return da != db ? da < db : (a.y, a.x) < (b.y, b.x)
        }
    }

    /// Clash stretches grown to the shortest part and joined when the gap
    /// between them is shorter than that, all inside `window`.
    private static func widened(_ clashes: [ClosedRange<Double>], within window: ClosedRange<Double>,
                                shortest: Double) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for clash in clashes {
            var lower = clash.lowerBound, upper = clash.upperBound
            if upper - lower < shortest {
                let grow = (shortest - (upper - lower)) / 2
                lower -= grow
                upper += grow
            }
            // A sliver of home before the start or after the end is not worth a jump.
            if lower - window.lowerBound < shortest { lower = window.lowerBound }
            if window.upperBound - upper < shortest { upper = window.upperBound }
            lower = max(window.lowerBound, lower)
            upper = min(window.upperBound, upper)
            if let last = result.last, lower - last.upperBound < shortest {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, upper)
            } else {
                result.append(lower...upper)
            }
        }
        return result
    }

    /// Neighbouring parts with the same move become one.
    private static func merged(_ parts: [Part]) -> [Part] {
        var result: [Part] = []
        for part in parts where part.end > part.start + 1e-6 {
            if let last = result.last, last.dx == part.dx, last.dy == part.dy, abs(last.end - part.start) < 1e-6 {
                result[result.count - 1].end = part.end
            } else {
                result.append(part)
            }
        }
        return result
    }
}

/// Which text elements avoid, and the allowed overlap, as a run's options say.
nonisolated enum TextAvoidanceOptions {
    enum Kind: String, CaseIterable, Sendable {
        case captions, nameTags, overlays, title, stats
    }

    static let defaultTolerance = 1.0
    static let toleranceRange: ClosedRange<Double> = 0...5

    static func avoids(_ kind: Kind, _ options: WizardOptions) -> Bool {
        switch kind {
        case .captions: options.avoidCaptions ?? true
        case .nameTags: options.avoidNameTags ?? true
        case .overlays: options.avoidOverlays ?? true
        case .title: options.avoidTitle ?? true
        case .stats: options.avoidStats ?? true
        }
    }

    static func tolerance(_ options: WizardOptions) -> Double {
        min(toleranceRange.upperBound, max(toleranceRange.lowerBound, options.avoidToleranceSeconds ?? defaultTolerance))
    }

    static func anyAvoids(_ options: WizardOptions) -> Bool { Kind.allCases.contains { avoids($0, options) } }

    /// The recipe keys, with the labels the recipe and settings show.
    static let keys: [(key: String, label: String)] = [
        ("avoidCaptions", "Captions avoid text and faces"), ("avoidNameTags", "Name tags avoid text and faces"),
        ("avoidOverlays", "Overlay avoids text and faces"), ("avoidTitle", "Title avoids text and faces"),
        ("avoidStats", "Stats avoid text and faces"), ("avoidToleranceSeconds", "Allowed overlap"),
    ]
}

/// The six avoidance settings as one value, for the settings rows and the
/// Express settings (nil is the default: on, and 1 s).
nonisolated struct TextAvoidanceValues: Codable, Sendable, Equatable, Hashable {
    var captions: Bool?
    var nameTags: Bool?
    var overlays: Bool?
    var title: Bool?
    var stats: Bool?
    var toleranceSeconds: Double?

    init(captions: Bool? = nil, nameTags: Bool? = nil, overlays: Bool? = nil, title: Bool? = nil,
         stats: Bool? = nil, toleranceSeconds: Double? = nil) {
        self.captions = captions
        self.nameTags = nameTags
        self.overlays = overlays
        self.title = title
        self.stats = stats
        self.toleranceSeconds = toleranceSeconds
    }

    init(_ options: WizardOptions) {
        self.init(captions: options.avoidCaptions, nameTags: options.avoidNameTags, overlays: options.avoidOverlays,
                  title: options.avoidTitle, stats: options.avoidStats, toleranceSeconds: options.avoidToleranceSeconds)
    }

    func apply(to options: inout WizardOptions) {
        options.avoidCaptions = captions
        options.avoidNameTags = nameTags
        options.avoidOverlays = overlays
        options.avoidTitle = title
        options.avoidStats = stats
        options.avoidToleranceSeconds = toleranceSeconds
    }

    func isOn(_ kind: TextAvoidanceOptions.Kind) -> Bool {
        switch kind {
        case .captions: captions ?? true
        case .nameTags: nameTags ?? true
        case .overlays: overlays ?? true
        case .title: title ?? true
        case .stats: stats ?? true
        }
    }

    /// On is the default and is kept as unset, so settings that never
    /// changed it compare equal to ones that state it.
    mutating func set(_ kind: TextAvoidanceOptions.Kind, _ on: Bool) {
        let on: Bool? = on ? nil : false
        switch kind {
        case .captions: captions = on
        case .nameTags: nameTags = on
        case .overlays: overlays = on
        case .title: title = on
        case .stats: stats = on
        }
    }

    var tolerance: Double { toleranceSeconds ?? TextAvoidanceOptions.defaultTolerance }

    /// The recipe fields, written whole so a recipe saved from here states each one.
    var fields: [String: JSONSetting] {
        var result: [String: JSONSetting] = [:]
        for kind in TextAvoidanceOptions.Kind.allCases { result[TextAvoidanceOptions.key(kind)] = .bool(isOn(kind)) }
        result["avoidToleranceSeconds"] = .number(tolerance)
        return result
    }

    /// Read back from recipe fields; a field it does not name keeps its value.
    mutating func read(_ fields: [String: JSONSetting]) {
        for kind in TextAvoidanceOptions.Kind.allCases {
            if let value = fields[TextAvoidanceOptions.key(kind)] { set(kind, value.bool ?? true) }
        }
        if let value = fields["avoidToleranceSeconds"] {
            toleranceSeconds = value.number.flatMap { $0 == TextAvoidanceOptions.defaultTolerance ? nil : $0 }
        }
    }
}

extension TextAvoidanceOptions {
    static func key(_ kind: Kind) -> String {
        switch kind {
        case .captions: "avoidCaptions"
        case .nameTags: "avoidNameTags"
        case .overlays: "avoidOverlays"
        case .title: "avoidTitle"
        case .stats: "avoidStats"
        }
    }

    /// Where the Full wizard keeps each (UserDefaults, as its other settings).
    static func defaultsKey(_ recipeKey: String) -> String { "wizard." + recipeKey }

    static func label(_ kind: Kind) -> String {
        switch kind {
        case .captions: "Captions"
        case .nameTags: "Name tags"
        case .overlays: "Overlay"
        case .title: "Title"
        case .stats: "Stats"
        }
    }

    /// The Full wizard's stored values.
    static func stored(_ defaults: UserDefaults = .standard) -> TextAvoidanceValues {
        var values = TextAvoidanceValues()
        for kind in Kind.allCases {
            let key = defaultsKey(key(kind))
            if defaults.object(forKey: key) != nil { values.set(kind, defaults.bool(forKey: key)) }
        }
        let key = defaultsKey("avoidToleranceSeconds")
        if defaults.object(forKey: key) != nil {
            let seconds = defaults.double(forKey: key)
            values.toleranceSeconds = abs(seconds - defaultTolerance) < 0.001 ? nil : seconds
        }
        return values
    }

    static func store(_ values: TextAvoidanceValues, _ defaults: UserDefaults = .standard) {
        for kind in Kind.allCases { defaults.set(values.isOn(kind), forKey: defaultsKey(key(kind))) }
        defaults.set(values.tolerance, forKey: defaultsKey("avoidToleranceSeconds"))
    }
}
