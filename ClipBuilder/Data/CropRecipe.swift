import CoreGraphics
import Foundation

/// What one cell of a crop recipe shows.
nonisolated enum CropRecipeSubject: Sendable, Hashable, Codable {
    /// Whoever is talking.
    case talker
    case vip
    /// The n-th most recent other speaker (1 = the previous one).
    case recent(Int)
    /// The n-th person who is not talking, in tile order (1 = the first).
    case others(Int)
    /// A fixed feed of the recording.
    case tile(Int)
    /// A named person from the roster.
    case person(String)
    /// The people who are not talking, one after another, each for this
    /// many seconds.
    case rotate(Double)

    /// "talker", "previous", "recent:2", "others:1", "tile:0", "person:<key>", "rotate:5".
    init?(token raw: String) {
        let token = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if token == "talker" || token == "speaker" { self = .talker; return }
        if token == "vip" { self = .vip; return }
        if token == "previous" { self = .recent(1); return }
        let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "recent": guard let n = Int(parts[1]), n >= 1 else { return nil }; self = .recent(n)
        case "others": guard let n = Int(parts[1]), n >= 1 else { return nil }; self = .others(n)
        case "tile": guard let n = Int(parts[1]), n >= 0 else { return nil }; self = .tile(n)
        case "rotate":
            guard let seconds = Double(parts[1]), CropRecipe.rotationRange.contains(seconds) else { return nil }
            self = .rotate(seconds)
        case "person":
            let key = raw.trimmingCharacters(in: .whitespaces).dropFirst("person:".count)
            guard !key.isEmpty else { return nil }
            self = .person(String(key))
        default: return nil
        }
    }

    var token: String {
        switch self {
        case .vip: "vip"
        case .talker: "talker"
        case .recent(let n): "recent:\(n)"
        case .others(let n): "others:\(n)"
        case .tile(let n): "tile:\(n)"
        case .person(let key): "person:\(key)"
        case .rotate(let seconds): "rotate:\(seconds.formatted(.number.precision(.fractionLength(0...2))))"
        }
    }

    var label: String {
        switch self {
        case .vip: "VIP"
        case .talker: "Talker"
        case .recent(1): "Previous speaker"
        case .recent(let n): "Speaker \(n) back"
        case .others(let n): "Other \(n)"
        case .tile(let n): "Feed \(n + 1)"
        case .person(let key): key
        case .rotate: "Rotating others"
        }
    }
}

/// A way to lay a whole recording out on the canvas: a Screen Crop layout
/// plus what each area shows, built from the recording's speaker turns and
/// feeds. The layout picks itself by the number of people unless named.
nonisolated struct CropRecipe: Codable, Sendable, Hashable, Identifiable {
    enum Kind: String, CaseIterable, Sendable, Codable {
        /// Full screen, following whoever is talking.
        case talker
        case vip
        case vipBRoll = "vip_broll"
        case interview = "interview_focus"
        /// Everyone at once: 50/50, thirds, 2×2 or 2×3 by head count.
        case grid
        /// The talker in the top half, everyone else across the bottom.
        case talkerAndRest = "talker_and_rest"
        /// The talker on top, the previous speaker below.
        case talkerAndPrevious = "talker_and_previous"
        /// The talker on top; the bottom cell takes turns showing the others.
        case talkerAndRotation = "talker_and_rotation"

        var name: String {
            switch self {
            case .vip: "VIP on screen"
            case .vipBRoll: "VIP B-Roll Focus"
            case .interview: "VIP focus"
            case .talker: "Talker full screen"
            case .grid: "Everyone in a grid"
            case .talkerAndRest: "Talker and the rest"
            case .talkerAndPrevious: "Talker and previous"
            case .talkerAndRotation: "Talker and rotating others"
            }
        }

        var summary: String {
            switch self {
            case .vip: "Keep the VIP on screen: the VIP full screen, and their reaction while others talk."
            case .vipBRoll: "Follow the talker, with short breaks to the VIPs on their expressive moments."
            case .interview: "Full screen on whoever talks; a question returns to the VIP after 2 s, and a long answer cuts away to the asker for 2 s every 8 s."
            case .talker: "One person at a time, cutting to whoever is talking. After the Max continuous shot the picture cuts to the most recent other speaker for the Min continuous shot."
            case .grid: "Every feed in its own cell; 50/50 for two, thirds for three, 2×2 for four, 2×3 for five or six."
            case .talkerAndRest: "The talker in the top half; the others share the bottom."
            case .talkerAndPrevious: "The talker on top, the previous speaker below."
            case .talkerAndRotation: "The talker on top; the bottom cell takes turns showing the others every few seconds."
            }
        }
    }

    var kind: Kind
    /// Whole-picture tracking, independent of speaker turns. Nil for older recipes.
    var centerStage: Bool?
    /// Center stage keeps only the tagged VIPs in the picture. Nil frames everyone.
    var centerStageVIPs: Bool?
    /// The run's own VIP keys for `centerStageVIPs`; nil uses the People tags.
    var centerStageVIPKeys: [String]?
    var fighterFocus: Bool?
    /// A Screen Crop layout to use instead of the automatic one.
    var layout: String? = nil
    /// What each area shows, instead of the recipe's own assignment.
    var slots: [CropRecipeSubject]? = nil
    /// Outline the talker's cell (layouts with two or more areas).
    var highlightTalker = false
    /// Seconds a cell keeps its subject before the next speaker takes it.
    var minimumHold = FramingHolds.recipeHold
    /// Seconds a rotating cell shows each person.
    var rotationSeconds = 5.0
    /// VIP focus pull-back, 0 (face-tight) to 1 (full source height).
    var interviewZoom = 0.0
    /// A stored setting of the former Interview focus; VIP focus ignores it
    /// (kept so saved recipes decode), as is `interviewPunchIn`.
    var interviewZoomMoves = false
    /// Hard cuts between shots instead of 0.8 s glides (single camera).
    var interviewCuts = false
    var interviewPunchIn: InterviewPunchIn = .vip
    /// VIP focus: seconds an asker or a cutaway stays on screen (nil: 2 s),
    /// seconds a talker holds the picture before the other side is shown
    /// (nil: 8 s), and whether a change waits for the end of the sentence.
    var vipShow: Double?
    var vipStretch: Double?
    var vipSentences: Bool?
    /// Talker full screen's shot clock (both set by Speaker focus): the
    /// longest one person holds the picture and the shortest any shot
    /// lasts. Nil keeps the plain cut to whoever talks.
    var talkerMaxShot: Double?
    var talkerMinShot: Double?
    /// Still cells (a fixed feed or person) get the tracking camera inside
    /// their feed instead of a fixed crop of it.
    var tracking = true
    /// Steady camera: the talker cell tracks the person inside their feed
    /// with the calm "steady" camera instead of holding a fixed crop, so the
    /// recording camera's own movement is absorbed. Nil is off.
    var steady: Bool?

    var id: String { kind.rawValue }
    var name: String { kind.name }

    static let holdRange = 0.4...30.0
    static let rotationRange = 1.0...60.0
    static let interviewZoomRange = 0.0...1.0
    static let builtIn: [CropRecipe] = Kind.allCases.map { CropRecipe(kind: $0) }
}

/// Turns a recipe and a recording's analysis into a layout and one window
/// or camera path per area. Pure: the store applies the plan.
nonisolated enum CropRecipePlanner {
    struct TrackingSpan: Sendable, Equatable {
        var start: Double
        var end: Double
        var region: FreeCropRect
        var focus: AreaFocus?
    }

    struct Slot: Sendable, Equatable {
        var subject: CropRecipeSubject
        /// A fixed part of the source, at the area's aspect.
        var window: FreeCropRect?
        /// Hard cuts between parts of the source, at the area's aspect.
        var path: [CameraPathKeyframe]?
        /// The feed the tracking camera stays inside (a still cell).
        var region: FreeCropRect?
        /// Known face center, as fractions of the full source frame.
        var focus: (x: Double, y: Double)?
        /// Source spans during which this cell shows the talker.
        var talking: [ClosedRange<Double>] = []
        /// VIP feed changes; each stretch tracks inside its feed on the relative source clock.
        var trackingSpans: [TrackingSpan]? = nil

        static func == (lhs: Slot, rhs: Slot) -> Bool {
            lhs.subject == rhs.subject && lhs.window == rhs.window && lhs.path == rhs.path
                && lhs.region == rhs.region && lhs.focus?.x == rhs.focus?.x && lhs.focus?.y == rhs.focus?.y
                && lhs.talking == rhs.talking && lhs.trackingSpans == rhs.trackingSpans
        }
    }

    struct Plan: Sendable, Equatable {
        var layout: CropLayoutRef
        var slots: [Slot]
        var notes: [String] = []
        /// The feed tiles the plan was cut from, named by portrait and (for
        /// VIP focus) by the speech fallback, so name tags follow the
        /// same identities as the picture.
        var tiles: [PodcastTile] = []
        var areas: [AreaSegment]? = nil
        var snapshot: ScreenCropLayout? = nil
        var framingPlan: FramingPlan? = nil
        var sources: [VideoRecord] = []
        var programSource: VideoRecord? = nil
        var programRange: ClosedRange<Double>? = nil
    }

    /// One stretch of the recording with a stable talker.
    struct Segment: Sendable, Equatable {
        var start: Double
        var end: Double
        var talker: Int
        /// Other tiles by how recently they spoke, most recent first.
        var recent: [Int]
    }

    struct Failure: Error, CustomStringConvertible, Sendable {
        var description: String
    }

    /// The built-in layout for a head count, or nil above six.
    static func layoutName(kind: CropRecipe.Kind, people: Int) -> String? {
        switch kind {
        case .talker, .vip, .vipBRoll: return CropLayoutRef.fullScreenName
        // One person at a time on separate feeds too: the VIP, cutting to
        // whoever talks (user decision of November 2, 2026; the 2-cell
        // VIP-over-talker layout read as a split screen).
        case .interview: return CropLayoutRef.fullScreenName
        case .talkerAndPrevious, .talkerAndRotation: return "50-50 Horizontal"
        case .grid:
            switch people {
            case ...1: return CropLayoutRef.fullScreenName
            case 2: return "50-50 Horizontal"
            case 3: return "33-33-33 Horizontal"
            case 4: return "2x2 Grid"
            case 5, 6: return "2x3 Grid"
            default: return nil
            }
        case .talkerAndRest:
            switch people {
            case ...1: return CropLayoutRef.fullScreenName
            case 2: return "50-50 Horizontal"
            case 3: return "Talker + 2"
            case 4: return "Talker + 3"
            default: return nil
            }
        }
    }

    /// The recipe's own assignment of subjects to areas.
    static func defaultSlots(_ recipe: CropRecipe, areas: Int, tiles: [PodcastTile]) -> [CropRecipeSubject] {
        switch recipe.kind {
        case .vip: return [.vip]
        case .interview: return [.talker]
        case .talker, .vipBRoll: return [.talker]
        case .grid: return tiles.sorted { $0.index < $1.index }.prefix(areas).map { .tile($0.index) }
        case .talkerAndRest: return [.talker] + (1..<max(1, areas)).map { .others($0) }
        case .talkerAndPrevious: return [.talker, .recent(1)]
        case .talkerAndRotation: return [.talker, .rotate(recipe.rotationSeconds)]
        }
    }

    /// Feeds to lay out: the analyzed tiles, or halves for a side-by-side
    /// recording, or a column per roster portrait for a single camera.
    ///
    /// Recorded feeds (stored tiles, side-by-side halves) keep their picture
    /// clear of the neighbouring feed: inner edges follow the seams measured
    /// inside `range` (`FeedSeamStore`), else the even division, and move in
    /// by a small margin. A single camera's portrait columns share one picture.
    static func tiles(video: VideoRecord, roster: [VideoPersonRecord],
                      range: ClosedRange<Double>? = nil) -> [PodcastTile] {
        let stored = video.podcastTiles
        if let feeds = recordedFeeds(video: video) {
            let samples = range.map { FeedSeamStore.shared.samples(path: video.url.path, range: $0) } ?? []
            return FeedSeams.adjusted(feeds, samples: samples)
        }
        // One camera with two people found in it: their columns, as stored.
        if stored.count >= 2 { return stored.sorted { $0.index < $1.index } }
        struct Portrait { var key: String; var center: Double }
        let portraits: [Portrait] = roster.compactMap { person in
            guard let box = person.portraitBox else { return nil }
            return Portrait(key: person.key, center: box.x + box.w / 2)
        }.sorted { $0.center < $1.center }
        guard portraits.count >= 2 else { return stored }
        // A column per person, split midway between neighboring portraits.
        var result: [PodcastTile] = []
        for (index, entry) in portraits.enumerated() {
            let left: Double = index == 0 ? 0 : (portraits[index - 1].center + entry.center) / 2
            let right: Double = index == portraits.count - 1 ? 1 : (entry.center + portraits[index + 1].center) / 2
            result.append(PodcastTile(index: index, x: left, y: 0, w: max(0.05, right - left), h: 1, personKey: entry.key))
        }
        return result
    }

    /// The feeds the recording itself shows, as the layout pass stored them
    /// (cells, no seam adjustment); nil for a single camera, even one whose
    /// analysis stored a tile per person.
    static func recordedFeeds(video: VideoRecord) -> [PodcastTile]? {
        guard video.podcastLayout != PodcastLayout.singleCamera.rawValue else { return nil }
        let stored = video.podcastTiles
        if stored.count >= 2 { return stored.sorted { $0.index < $1.index } }
        if video.podcastLayout == PodcastLayout.splitHorizontal.rawValue {
            return [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        }
        return nil
    }

    /// The tile a turn belongs to: the named person's tile first, since the
    /// name is what the user corrects (Speakers menu, hand attribution) and a
    /// correction leaves the tracker's tile index as it was; then the tile
    /// the turn was seen or heard in; then the side.
    static func tile(for turn: SpeakerTurn, tiles: [PodcastTile]) -> Int? {
        if let key = turn.personKey, let match = tiles.first(where: { $0.personKey == key }) { return match.index }
        if let index = turn.tile, tiles.contains(where: { $0.index == index }) { return index }
        if tiles.count == 2, turn.resolvedSide == .left { return tiles[0].index }
        if tiles.count == 2, turn.resolvedSide == .right { return tiles[1].index }
        return nil
    }

    /// A turn shorter than this is an interjection and never takes a cell.
    static let minimumTurn = 1.0

    /// VIP focus's shot changes with the recipe's timings; sentence ends apply
    /// only when the recipe asks to finish sentences.
    static func vipFocusEvents(_ recipe: CropRecipe, segments: [Segment], tiles: [PodcastTile], vipTiles: [PodcastTile],
                               range: ClosedRange<Double>, hold: Double, sentenceEnds: [Double]) -> [(time: Double, tile: Int)] {
        VIPFocusPlanning.events(segments: segments, tiles: tiles.map(\.index), vipTiles: vipTiles.map(\.index),
            range: range, hold: hold, show: recipe.vipShow ?? VIPFocusPlanning.askerShow,
            stretch: recipe.vipStretch ?? VIPFocusPlanning.vipStretch,
            sentenceEnds: recipe.vipSentences == true ? sentenceEnds : [])
    }

    /// The hold between shot changes a recipe plans with: the VIP rotation's
    /// for VIP cells, VIP focus's own, else the recipe's minimum hold.
    static func hold(for recipe: CropRecipe) -> Double {
        switch recipe.kind {
        case .vip, .vipBRoll: max(recipe.minimumHold, VIPRotation.minimumHold)
        case .interview: max(recipe.minimumHold, VIPFocusPlanning.hold)
        default: recipe.minimumHold
        }
    }

    /// Stretches with a stable talker over `range` of the recording (source
    /// seconds): the tile only changes after `hold` seconds, silence keeps
    /// the last talker, and the range starts on whoever is speaking at its
    /// start (or the first speaker after it). Interview punch-ins can preserve
    /// an unknown opening with `fillOpening: false` instead of anticipating speech.
    static func segments(turns: [SpeakerTurn], tiles: [PodcastTile], range: ClosedRange<Double>,
                         hold: Double, fillOpening: Bool = true) -> [Segment] {
        let placed = turns.sorted { $0.start < $1.start }
            .filter { $0.end > range.lowerBound && $0.start < range.upperBound }
            .compactMap { turn -> (start: Double, end: Double, tile: Int)? in
                guard let tile = tile(for: turn, tiles: tiles) else { return nil }
                return (max(turn.start, range.lowerBound), min(turn.end, range.upperBound), tile)
            }
            .enumerated()
            .filter { $0.offset == 0 || $0.element.end - $0.element.start >= minimumTurn }
            .map(\.element)
        guard let first = placed.first else { return [] }
        let start = range.lowerBound, end = range.upperBound
        var order = tiles.map(\.index).filter { $0 != first.tile }
        var segments = [Segment(start: fillOpening ? start : first.start, end: end, talker: first.tile, recent: order)]
        var heldSince = start
        for turn in placed.dropFirst() {
            let current = segments[segments.count - 1]
            guard turn.tile != current.talker else { continue }
            let time = max(turn.start, heldSince + hold)
            guard time < min(turn.end, end) else { continue }
            segments[segments.count - 1].end = time
            order.removeAll { $0 == turn.tile }
            order.insert(current.talker, at: 0)
            segments.append(Segment(start: time, end: end, talker: turn.tile, recent: order))
            heldSince = time
        }
        return segments
    }

    /// The largest crop of `aspect` (output width ÷ height) inside a tile,
    /// centered on the face when known, else on the tile.
    static func crop(tile cell: PodcastTile, aspect: Double, sourceAspect: Double,
                     center: (x: Double, y: Double)? = nil, face: CGRect? = nil) -> FreeCropRect {
        let tile = cell.picture
        var h = tile.h
        var w = h * aspect / sourceAspect
        if w > tile.w { w = tile.w; h = w * sourceAspect / aspect }
        let cx = center?.x ?? tile.centerX, cy = center?.y ?? tile.centerY
        let x = min(min(1 - w, tile.x + tile.w - w), max(max(0, tile.x), cx - w / 2))
        let desiredY = face.map { $0.minY - h * FaceGuard.headroom } ?? (cy - h / 2)
        let y = min(min(1 - h, tile.y + tile.h - h), max(max(0, tile.y), desiredY))
        if let face {
            let bounds = CGRect(x: tile.x * sourceAspect, y: tile.y, width: tile.w * sourceAspect, height: tile.h)
            let pixels = CGRect(x: face.minX * sourceAspect, y: face.minY,
                                width: face.width * sourceAspect, height: face.height)
            let guarded = FaceGuard.contain(CGRect(x: x * sourceAspect, y: y, width: w * sourceAspect, height: h),
                                            faces: [pixels], bounds: bounds)
            return FreeCropRect(xFrac: round4(guarded.minX / sourceAspect), yFrac: round4(guarded.minY),
                                wFrac: round4(guarded.width / sourceAspect), hFrac: round4(guarded.height))
        }
        return FreeCropRect(xFrac: round4(x), yFrac: round4(y), wFrac: round4(w), hFrac: round4(h))
    }

    private static func round4(_ value: Double) -> Double { (value * 10000).rounded() / 10000 }

    /// What a talker cell shows: the talker, except while another cell
    /// (`avoiding`, a VIP cell's timeline) already shows that feed. Then it
    /// holds the previous talker, or failing that the first other feed, like
    /// a rotation cell never shows the talker. Boundaries come from both
    /// timelines so the swap happens the moment the VIP cell moves.
    static func talkerEvents(segments: [Segment], avoiding shown: [(time: Double, tile: Int?)],
                             order: [Int]) -> [(time: Double, tile: Int?)] {
        guard !shown.isEmpty else { return segments.map { ($0.start, $0.talker) } }
        var events: [(time: Double, tile: Int?)] = []
        for segment in segments {
            let boundaries = [segment.start] + shown.map(\.time).filter { $0 > segment.start && $0 < segment.end }
            for time in boundaries {
                let avoided = shown.last(where: { $0.time <= time + 1e-9 })?.tile
                let tile = segment.talker == avoided
                    ? segment.recent.first { $0 != avoided } ?? order.first { $0 != avoided }
                    : segment.talker
                events.append((time, tile))
            }
        }
        return events
    }

    /// Touching spans joined, so a cell that keeps the talker across
    /// several turns is one stretch.
    static func merged(_ spans: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, span.lowerBound <= last.upperBound + 1e-6 {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                result.append(span)
            }
        }
        return result
    }

    /// Lay a recording out, or `range` of it (source seconds; a scene is
    /// one, the whole file the default). Keyframe times count from the
    /// range's start; talking spans stay in source seconds. `canvasAspect`
    /// is the output width ÷ height.
    static func plan(_ recipe: CropRecipe, video: VideoRecord, range: ClosedRange<Double>? = nil,
                     turns: [SpeakerTurn], roster: [VideoPersonRecord], layouts: [ScreenCropLayout],
                     canvasAspect: Double, availableTiles: [PodcastTile]? = nil,
                     sentenceEnds: [Double] = []) throws -> Plan {
        guard video.duration.isFinite, video.duration > 0 else { throw Failure(description: "The file has no duration.") }
        let span = range ?? 0...video.duration
        guard span.lowerBound >= 0, span.upperBound <= video.duration + 0.05, span.upperBound - span.lowerBound > 0.05 else {
            throw Failure(description: "The range lies outside the file.")
        }
        let length = span.upperBound - span.lowerBound
        guard video.width > 0, video.height > 0 else {
            throw Failure(description: "The file's frame size is unknown; analyze it first.")
        }
        let sourceAspect = Double(video.width) / Double(video.height)
        var tiles = availableTiles ?? tiles(video: video, roster: roster, range: range)
        if recipe.kind == .vip || recipe.kind == .interview, tiles.isEmpty {
            tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 1, h: 1)]
        }
        if recipe.kind == .vip || recipe.kind == .interview { tiles = VIPRecipePlanning.namedTiles(tiles, roster: roster) }
        var interviewNote: String?
        if recipe.kind == .interview {
            let placed = VIPRecipePlanning.placingUnplacedVIP(tiles, roster: roster, turns: turns)
            tiles = VIPRecipePlanning.namingLastFreeFeed(placed.tiles, roster: roster)
            interviewNote = placed.note
        }
        let vipTiles = VIPRecipePlanning.tiles(tiles, roster: roster)
        if recipe.kind == .interview, vipTiles.isEmpty {
            let vips = roster.filter(\.isVIP)
            guard !vips.isEmpty else { throw Failure(description: "VIP focus needs a VIP on this recording.") }
            // A VIP exists but no feed holds their portrait: an analysis before
            // portraits were snapped to faces can leave a box covering the
            // whole frame, which places nobody.
            let names = vips.map { $0.name.isEmpty ? $0.key : $0.name }.joined(separator: ", ")
            throw Failure(description: "VIP focus cannot place \(names) in the picture: the portrait from analysis "
                + "does not land on a feed. Analyze this recording again with people detection; a resumed run keeps the old roster.")
        }
        // A single camera may have several stored person columns; only separate
        // recorded feeds are cut between as feeds (VIP focus).
        let interviewFeeds = video.podcastLayout == PodcastLayout.singleCamera.rawValue
            ? 1 : max(1, availableTiles?.count ?? VIPRecipePlanning.recordedFeeds(video: video, roster: roster).count)
        let people = recipe.kind == .interview ? interviewFeeds : max(1, tiles.count)
        guard recipe.kind == .talker || recipe.kind == .vip || recipe.kind == .vipBRoll || recipe.kind == .interview || tiles.count >= 2 else {
            throw Failure(description: "This recipe needs a recording with two or more feeds or people; only the full-screen talker works here.")
        }
        guard let layoutName = recipe.layout ?? layoutName(kind: recipe.kind, people: people) else {
            throw Failure(description: "No built-in layout holds \(people) people; name a Screen Layout.")
        }
        let ref = CropLayoutRef(name: layoutName)
        let areas: [ScreenCropArea]
        if ref.isFullScreen {
            areas = [ScreenCropArea(name: CropLayoutRef.fullScreenName, points: [
                ScreenCropPoint(x: 0, y: 0), ScreenCropPoint(x: 1, y: 0), ScreenCropPoint(x: 1, y: 1), ScreenCropPoint(x: 0, y: 1)])]
        } else {
            guard let layout = layouts.first(where: { $0.name.caseInsensitiveCompare(layoutName) == .orderedSame }),
                  !layout.areas.isEmpty else {
                throw Failure(description: "Layout \"\(layoutName)\" is not available.")
            }
            areas = layout.areasInTrackOrder
        }
        let subjects = recipe.slots ?? defaultSlots(recipe, areas: areas.count, tiles: tiles)
        guard !subjects.isEmpty, subjects.count <= areas.count, subjects.count <= TimelineDocument.maxTracks else {
            throw Failure(description: "The layout has \(areas.count) areas for \(subjects.count) subjects (at most \(TimelineDocument.maxTracks)).")
        }
        let hold = hold(for: recipe)
        // VIP focus decides its own opening (the VIP), so the first speaker
        // is not stretched back over it.
        var segments = segments(turns: turns, tiles: tiles, range: span, hold: hold,
            fillOpening: recipe.kind != .interview)
        if recipe.kind == .vip, tiles.count == 1, segments.isEmpty {
            segments = [.init(start: span.lowerBound, end: span.upperBound, talker: tiles[0].index, recent: [])]
        }
        let needsTurns = subjects.contains { if case .tile = $0 { false } else if case .person = $0 { false } else { true } }
        guard !needsTurns || !segments.isEmpty || ((recipe.kind == .vip || recipe.kind == .interview) && !vipTiles.isEmpty) else {
            throw Failure(description: "No speaker turns for this file; run Analyze so the recording knows who talks when.")
        }
        var notes: [String] = []
        if let interviewNote { notes.append(interviewNote) }
        if recipe.kind == .vip, vipTiles.isEmpty {
            notes.append("No VIP on this recording; following the talker.")
        }
        let faces = Dictionary(uniqueKeysWithValues: tiles.map { ($0.index, faceFocus(of: $0, roster: roster)) })
        let faceBoxes = faces.compactMapValues { $0.faceBox }
        let faceCenters = faces.compactMapValues { $0.center }
        if recipe.kind == .interview, interviewFeeds < 2, ref.isFullScreen {
            func face(_ tile: PodcastTile) -> CGRect {
                if let box = faceBoxes[tile.index], box.minX < 1, box.minY < 1 { return box }
                // Face sampling refines these bounds at shot starts. Until then
                // a layout face centre (or the tile centre) supplies a small box.
                let center = faceCenters[tile.index] ?? (x: tile.centerX, y: tile.centerY)
                return CGRect(x: min(0.98, max(0, center.x - 0.01)),
                              y: min(0.98, max(0, center.y - 0.01)), width: 0.02, height: 0.02)
            }
            // One face-tight shot per person, opened by Pull back; VIP focus
            // moves the single camera between them like cuts between feeds.
            let rectangles = Dictionary(uniqueKeysWithValues: tiles.map { tile in
                (tile.index, InterviewFocusPlanning.rects(vipFace: face(tile), otherFaces: [],
                    sourceAspect: sourceAspect, canvasAspect: canvasAspect, zoom: recipe.interviewZoom).tight)
            })
            let indices = vipTiles.map(\.index)
            let events = vipFocusEvents(recipe, segments: segments, tiles: tiles, vipTiles: vipTiles, range: span,
                hold: hold, sentenceEnds: sentenceEnds)
            let shots = events.compactMap { event -> (time: Double, shot: InterviewFocusPlanning.Shot)? in
                rectangles[event.tile].map { (event.time, .init(kind: .tight, rect: $0)) }
            }
            let path = InterviewFocusPlanning.path(shots: shots, length: length,
                moveSeconds: recipe.interviewCuts ? 0 : InterviewFocusPlanning.moveSeconds)
            if recipe.highlightTalker { notes.append("The talker is not outlined in Full Screen.") }
            return Plan(layout: ref, slots: [Slot(subject: .vip, path: path,
                talking: merged(segments.filter { indices.contains($0.talker) }.map { $0.start...$0.end }))],
                notes: notes, tiles: tiles)
        }
        func rect(_ index: Int, area: ScreenCropArea) -> FreeCropRect? {
            guard let tile = tiles.first(where: { $0.index == index }) else { return nil }
            let bounds = area.bounds
            let aspect = canvasAspect * bounds.w / max(0.001, bounds.h)
            return crop(tile: tile, aspect: aspect, sourceAspect: sourceAspect, center: faceCenters[index], face: faceBoxes[index])
        }
        func fullFrame(area: ScreenCropArea) -> FreeCropRect {
            let bounds = area.bounds
            let aspect = canvasAspect * bounds.w / max(0.001, bounds.h)
            return crop(tile: PodcastTile(index: -1, x: 0, y: 0, w: 1, h: 1), aspect: aspect, sourceAspect: sourceAspect)
        }
        var slots: [Slot] = []
        let order = tiles.map(\.index)
        for (position, subject) in subjects.enumerated() {
            let area = areas[position]
            // What the cell shows over time: (source time, tile), nil where
            // the subject has nobody.
            var events: [(time: Double, tile: Int?)] = []
            var talking: [ClosedRange<Double>] = []
            switch subject {
            case .tile(let index):
                guard tiles.contains(where: { $0.index == index }) else {
                    throw Failure(description: "Feed \(index) does not exist; the recording has \(tiles.count).")
                }
                events = [(span.lowerBound, index)]
                talking = segments.filter { $0.talker == index }.map { $0.start...$0.end }
            case .person(let key):
                guard let tile = tiles.first(where: { $0.personKey?.caseInsensitiveCompare(key) == .orderedSame }) else {
                    throw Failure(description: "Nobody named \"\(key)\" sits in a feed of this recording.")
                }
                events = [(span.lowerBound, tile.index)]
                talking = segments.filter { $0.talker == tile.index }.map { $0.start...$0.end }
            case .vip:
                events = VIPRecipePlanning.events(segments: segments, tiles: tiles, roster: roster,
                                                  turns: turns, start: span.lowerBound, end: span.upperBound)
                let vipKeys = Set(roster.filter(\.isVIP).map(\.key))
                if vipTiles.isEmpty {
                    talking = segments.map { $0.start...$0.end }
                } else {
                    for (index, event) in events.enumerated() {
                        let end = events[safe: index + 1]?.time ?? span.upperBound
                        for turn in turns {
                            let isVIP = turn.personKey.map(vipKeys.contains)
                                ?? (CropRecipePlanner.tile(for: turn, tiles: tiles).map { tile in vipTiles.contains { $0.index == tile } } ?? false)
                            guard isVIP, CropRecipePlanner.tile(for: turn, tiles: tiles) == event.tile,
                                  turn.end > event.time, turn.start < end else { continue }
                            talking.append(max(turn.start, event.time)...min(turn.end, end))
                        }
                    }
                }
            case .talker:
                // Beside a VIP cell the talker cell never repeats the feed the
                // VIP cell is on.
                let vipShown: [(time: Double, tile: Int?)] = subjects.contains(.vip) && !vipTiles.isEmpty
                    ? VIPRecipePlanning.events(segments: segments, tiles: tiles, roster: roster,
                                               turns: turns, start: span.lowerBound, end: span.upperBound)
                    : []
                var cellSegments = segments
                if recipe.kind == .interview {
                    // VIP focus on separate feeds: the same rhythm as the
                    // single camera, cut between feeds.
                    events = vipFocusEvents(recipe, segments: segments, tiles: tiles, vipTiles: vipTiles, range: span,
                        hold: hold, sentenceEnds: sentenceEnds).map { ($0.time, $0.tile) }
                } else if recipe.kind == .talker, let maxShot = recipe.talkerMaxShot, let minShot = recipe.talkerMinShot {
                    // The shot clock is the only timing: segments without the
                    // recipe hold, so a Min below it is not lost.
                    let timings = TalkerShotPlanning.timings(max: maxShot, min: minShot)
                    cellSegments = Self.segments(turns: turns, tiles: tiles, range: span, hold: 0)
                    events = TalkerShotPlanning.events(segments: cellSegments, range: span, order: order,
                                                       maxShot: timings.max, minShot: timings.min)
                } else {
                    events = talkerEvents(segments: segments, avoiding: vipShown, order: order)
                }
                // A stand-in for the talker is not speaking; only stretches
                // where the cell shows the actual talker are outlined.
                for (index, event) in events.enumerated() {
                    let end = events[safe: index + 1]?.time ?? span.upperBound
                    for segment in cellSegments where segment.talker == event.tile && segment.end > event.time && segment.start < end {
                        talking.append(max(segment.start, event.time)...min(segment.end, end))
                    }
                }
            case .recent(let n):
                events = segments.map { ($0.start, $0.recent[safe: n - 1]) }
            case .others(let n):
                events = segments.map { segment in (segment.start, order.filter { $0 != segment.talker }[safe: n - 1]) }
            case .rotate(let every):
                // Round-robin through everyone but the talker, on a steady
                // beat from the range's start; a cell never shows the talker.
                var pointer = -1
                func next(excluding talker: Int) -> Int? {
                    for _ in order {
                        pointer = (pointer + 1) % max(1, order.count)
                        if order[safe: pointer] != talker { return order[safe: pointer] }
                    }
                    return nil
                }
                var shown: Int?
                for segment in segments {
                    if shown == nil || shown == segment.talker {
                        shown = next(excluding: segment.talker)
                        events.append((segment.start, shown))
                    }
                    // The next beat at or after the segment's start that is
                    // not the moment the cell just changed.
                    var tick = span.lowerBound + ceil((segment.start - span.lowerBound) / every - 1e-9) * every
                    if let lastTime = events.last?.time, tick <= lastTime + 1e-6 { tick += every }
                    while tick < segment.end - 0.5 {
                        shown = next(excluding: segment.talker)
                        events.append((tick, shown))
                        tick += every
                    }
                }
            }
            if events.contains(where: { $0.tile == nil }) {
                notes.append("\(subject.label): no one to show during part of the recording; the cell holds its last person.")
            }
            // Fill gaps with the nearest shown tile so every cell has someone.
            var filled: [(time: Double, tile: Int)] = []
            var last: Int? = events.compactMap(\.tile).first
            for event in events { if let tile = event.tile { last = tile }; if let last { filled.append((event.time, last)) } }
            guard !filled.isEmpty else { throw Failure(description: "\(subject.label): nobody to show.") }
            func rectFor(_ index: Int) throws -> FreeCropRect {
                if ref.isFullScreen && tiles.count < 2 && faceBoxes[index] == nil { return fullFrame(area: area) }
                guard let rect = rect(index, area: area) else { throw Failure(description: "Feed \(index) is missing.") }
                return rect
            }
            var slot = Slot(subject: subject, talking: merged(talking))
            // A VIP cell, and the talker cell under Steady camera, track the
            // person inside their feed instead of holding a fixed crop of it.
            let tracksInsideFeed = recipe.tracking
                && ((subject == .vip && !vipTiles.isEmpty) || (subject == .talker && recipe.steady == true))
            if tracksInsideFeed {
                var stretches: [TrackingSpan] = []
                for (index, event) in filled.enumerated() {
                    guard let tile = tiles.first(where: { $0.index == event.tile })?.picture else { continue }
                    let end = filled[safe: index + 1]?.time ?? span.upperBound
                    let region = FreeCropRect(xFrac: tile.x, yFrac: tile.y, wFrac: tile.w, hFrac: tile.h)
                    if stretches.last?.region == region {
                        stretches[stretches.count - 1].end = end - span.lowerBound
                    } else {
                        stretches.append(TrackingSpan(start: event.time - span.lowerBound, end: end - span.lowerBound,
                            region: region, focus: faceCenters[event.tile].map { AreaFocus(x: $0.x, y: $0.y) }))
                    }
                }
                if stretches.count > 1 { slot.trackingSpans = stretches }
            }
            // Hard cuts between the rectangles the cell shows, dropping
            // repeats; one rectangle means a still cell.
            var path: [CameraPathKeyframe] = []
            for event in filled {
                let rect = try rectFor(event.tile)
                let at = max(0, event.time - span.lowerBound)
                if var previous = path.last {
                    if previous.x == rect.xFrac && previous.y == rect.yFrac && previous.w == rect.wFrac && previous.h == rect.hFrac {
                        continue
                    }
                    previous.t = at - CameraKeyframes.cutGap
                    if previous.t > path[path.count - 1].t { path.append(previous) }
                }
                path.append(CameraPathKeyframe(t: at, x: rect.xFrac, y: rect.yFrac, w: rect.wFrac, h: rect.hFrac))
            }
            if path.count == 1, let only = path.first {
                if tracksInsideFeed, let tile = tiles.first(where: { $0.index == filled[0].tile })?.picture {
                    slot.region = FreeCropRect(xFrac: tile.x, yFrac: tile.y, wFrac: tile.w, hFrac: tile.h)
                    slot.focus = faceCenters[filled[0].tile]
                } else if ref.isFullScreen {
                    var end = only; end.t = length
                    slot.path = [only, end]
                } else if recipe.tracking, let tile = tiles.first(where: { $0.index == filled[0].tile })?.picture {
                    // A still cell: the tracking camera inside the feed's picture.
                    slot.region = FreeCropRect(xFrac: tile.x, yFrac: tile.y, wFrac: tile.w, hFrac: tile.h)
                    slot.focus = faceCenters[filled[0].tile]
                } else {
                    slot.window = FreeCropRect(xFrac: only.x, yFrac: only.y, wFrac: only.w, hFrac: only.h)
                }
            } else {
                if let last = path.last, last.t < length {
                    var hold = last; hold.t = length; path.append(hold)
                }
                slot.path = path
            }
            slots.append(slot)
        }
        if recipe.highlightTalker, ref.isFullScreen {
            notes.append("The talker is not outlined in Full Screen.")
        }
        return Plan(layout: ref, slots: slots, notes: notes, tiles: tiles)
    }
}
