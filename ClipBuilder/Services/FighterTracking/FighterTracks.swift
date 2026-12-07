import CoreGraphics
import Foundation

/// The people read from consecutive stills, strung into tracks that keep
/// one person's identity from frame to frame, with the fighters told from
/// the referee and the crowd and, where possible, tied to a person key.
///
/// Association: a person continues the track whose last box overlaps theirs
/// most, then whose middle is nearest, with shorts of the same colour as a
/// tie-breaker after a clinch. A track that misses frames stays open for
/// `maximumGap`, so one missed still does not end it.
///
/// Fighters: a fight has two, stripped to the waist; the referee and corner
/// staff wear shirts, the crowd is small. Binding: the shorts colour named
/// in each fighter's kit description, then the user's fixes, which win.
/// Pure, so it is tested without video or models.
nonisolated enum FighterTracks {
    typealias Joint = StrikeHighlightRules.Joint

    nonisolated struct Frame: Sendable {
        var time: Double
        var people: [FighterPose.Person]
    }

    nonisolated enum Role: String, Codable, Sendable { case fighter, referee, other }

    nonisolated struct Sample: Equatable, Sendable {
        var time: Double
        var person: FighterPose.Person
    }

    nonisolated struct Track: Equatable, Sendable, Identifiable {
        var id: Int
        var samples: [Sample]
        var role: Role = .other
        /// The person key this track is, when known.
        var key: String?
        /// The key came from a user's fix rather than the kit colour.
        var fixed = false

        var start: Double { samples.first?.time ?? 0 }
        var end: Double { samples.last?.time ?? 0 }

        /// The sample nearest `time`, if one is within `tolerance` seconds.
        func sample(at time: Double, tolerance: Double = FighterTracks.maximumGap) -> Sample? {
            guard let nearest = samples.min(by: { abs($0.time - time) < abs($1.time - time) }),
                  abs(nearest.time - time) <= tolerance else { return nil }
            return nearest
        }

        var bare: Double? {
            let values = samples.compactMap { $0.person.pose.bare.map(Double.init) }
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }

        var height: Double {
            let heights = samples.map { Double($0.person.box.height) }.sorted()
            return heights.isEmpty ? 0 : heights[heights.count / 2]
        }

        var shorts: FighterPose.RGB? {
            FighterTracks.mean(samples.compactMap(\.person.shorts))
        }
    }

    /// A fighter as the roster knows them.
    nonisolated struct Fighter: Equatable, Sendable {
        var key: String
        var name: String
        var descriptor: String
    }

    /// A user's fix: at `time`, the person whose box holds `point` (0…1,
    /// top-left) is `key`. Portable, so it syncs (`fighter_bindings`).
    nonisolated struct Fix: Equatable, Sendable {
        var time: Double
        var point: CGPoint
        var key: String
    }

    /// Seconds a track stays open without being seen.
    static let maximumGap = 0.5
    /// Below this box overlap, a person continues a track only if their
    /// middle is within `maximumStep` box heights of the track's last one.
    /// 0.8 with x in the frame's real proportions (2026-12-05, 86 s bout at
    /// 2.17:1): strike candidates found 82% of the scored strikes, 80% of
    /// them on one; 0.5 split tracks and found 73%.
    static let minimumOverlap: CGFloat = 0.1
    static let maximumStep: CGFloat = 0.8
    /// A track whose torso is at least this bare is a fighter's.
    static let bareTorso = Double(StrikeHighlightRules.bareTorso)
    /// One seen to be less bare than this is someone dressed.
    static let clothedTorso = Double(StrikeHighlightRules.clothedTorso)
    /// A fighter or referee is at least this tall relative to the tallest track.
    static let comparableHeight = 0.6
    /// A kit colour must be this much nearer one fighter than the other
    /// (RGB distance, 0…√3) to bind by colour.
    static let colourMargin = 0.12
    /// A fix finds its track within this many seconds of its time.
    static let fixTolerance = 0.25

    // MARK: Tracking

    /// Tracks through `frames` (in time order), with roles; not yet bound.
    /// `aspect` is the frame's width over height.
    static func tracks(_ frames: [Frame], aspect: CGFloat) -> [Track] {
        var tracks: [Track] = []
        for frame in frames.sorted(by: { $0.time < $1.time }) {
            let open = tracks.indices.filter { frame.time - tracks[$0].end <= maximumGap && frame.time > tracks[$0].end }
            var pairs: [(track: Int, person: Int, cost: CGFloat)] = []
            for track in open {
                let last = tracks[track].samples[tracks[track].samples.count - 1].person
                for (index, person) in frame.people.enumerated() {
                    if let cost = cost(from: last, to: person, aspect: aspect) { pairs.append((track, index, cost)) }
                }
            }
            var takenTracks: Set<Int> = [], takenPeople: Set<Int> = []
            for pair in pairs.sorted(by: { $0.cost < $1.cost })
            where !takenTracks.contains(pair.track) && !takenPeople.contains(pair.person) {
                tracks[pair.track].samples.append(Sample(time: frame.time, person: frame.people[pair.person]))
                takenTracks.insert(pair.track)
                takenPeople.insert(pair.person)
            }
            for (index, person) in frame.people.enumerated() where !takenPeople.contains(index) {
                tracks.append(Track(id: tracks.count, samples: [Sample(time: frame.time, person: person)]))
            }
        }
        return assignRoles(tracks)
    }

    /// How unlikely it is that `next` is the person last seen as `last`;
    /// nil when they are too far apart to be. The step is measured in box
    /// heights, so x is scaled by `aspect` into the same units as y.
    static func cost(from last: FighterPose.Person, to next: FighterPose.Person, aspect: CGFloat) -> CGFloat? {
        let overlap = FighterPose.iou(last.box, next.box)
        let height = max(0.01, (last.box.height + next.box.height) / 2)
        let step = hypot((last.box.midX - next.box.midX) * aspect, last.box.midY - next.box.midY) / height
        guard overlap >= minimumOverlap || step <= maximumStep else { return nil }
        var cost = (1 - overlap) + step
        if let a = last.shorts, let b = next.shorts { cost += CGFloat(distance(a, b)) }
        return cost
    }

    /// Height is compared with the tallest track seen at the same time, so
    /// a close-up elsewhere in the range does not make the wide shot's
    /// fighters small. When nobody is bare-chested (sparring in rash
    /// guards), the longest comparable tracks are the fighters, at most two
    /// at a time.
    static func assignRoles(_ tracks: [Track]) -> [Track] {
        let comparable = tracks.map { track in
            track.height >= (tracks.filter { overlaps($0, track) }.map(\.height).max() ?? 0) * comparableHeight
        }
        var result = tracks.enumerated().map { index, track in
            var track = track
            switch track.bare {
            case let bare? where bare >= bareTorso && comparable[index]: track.role = .fighter
            case let bare? where bare < clothedTorso && comparable[index]: track.role = .referee
            default: track.role = .other
            }
            return track
        }
        guard !result.contains(where: { $0.role == .fighter }) else { return result }
        // Counted at each still, so one fighter's track split in two still
        // leaves room for the other.
        for index in result.indices.filter({ comparable[$0] }).sorted(by: { tracks[$0].samples.count > tracks[$1].samples.count }) {
            let crowded = result[index].samples.contains { sample in
                result.filter { $0.role == .fighter && $0.start <= sample.time && sample.time <= $0.end }.count >= 2
            }
            if !crowded { result[index].role = .fighter }
        }
        return result
    }

    // MARK: Binding

    /// The two of `people` the bout is between: those `scored` in its fight
    /// events when two are; else all of them when there are two; else the
    /// two whose description names shorts or trunks. Otherwise none: binding
    /// a fighter to a referee's key is worse than leaving them unnamed.
    static func bout(_ people: [Fighter], scored: Set<String>) -> [Fighter] {
        let fighters = people.filter { scored.contains($0.key) }
        if fighters.count >= 2 { return Array(fighters.prefix(2)) }
        if people.count == 2 { return people }
        let kitted = people.filter { person in
            person.descriptor.lowercased().split(whereSeparator: { !$0.isLetter }).contains { $0 == "shorts" || $0 == "trunks" }
        }
        return kitted.count == 2 ? kitted : []
    }

    /// Tracks with person keys: the kit colours first, then the fixes in the
    /// order given (oldest first, so the newest wins). `fighters` should be
    /// the bout's two.
    static func bound(_ tracks: [Track], fighters: [Fighter], fixes: [Fix]) -> [Track] {
        var tracks = tracks
        let kits = fighters.compactMap { fighter in kitColour(fighter.descriptor).map { (fighter.key, $0) } }
        if kits.count == 2 {
            for index in tracks.indices where tracks[index].role == .fighter {
                guard let shorts = tracks[index].shorts else { continue }
                let first = distance(shorts, kits[0].1), second = distance(shorts, kits[1].1)
                guard abs(first - second) >= colourMargin else { continue }
                tracks[index].key = first < second ? kits[0].0 : kits[1].0
            }
            // Two fighters seen together cannot be the same person: the one
            // nearer the colour keeps the key, the other gets the other one.
            for a in tracks.indices where tracks[a].role == .fighter {
                for b in tracks.indices where b > a && tracks[b].role == .fighter
                    && tracks[a].key != nil && tracks[a].key == tracks[b].key && overlaps(tracks[a], tracks[b]) {
                    guard let key = tracks[a].key, let kit = kits.first(where: { $0.0 == key })?.1,
                          let other = kits.first(where: { $0.0 != key })?.0 else { continue }
                    let aDistance = tracks[a].shorts.map { distance($0, kit) } ?? .infinity
                    let bDistance = tracks[b].shorts.map { distance($0, kit) } ?? .infinity
                    if aDistance <= bDistance { tracks[b].key = other } else { tracks[a].key = other }
                }
            }
        }
        let keys = fighters.map(\.key)
        for fix in fixes {
            // Of the boxes holding the point, a fighter's before anyone
            // else's, then the one centred nearest it: a fix is saved at a
            // box's middle, which may also lie inside the other fighter's
            // box in a clinch.
            let holding = tracks.indices.compactMap { index -> (index: Int, fighter: Bool, distance: CGFloat)? in
                guard let box = tracks[index].sample(at: fix.time, tolerance: fixTolerance)?.person.box,
                      box.contains(fix.point) else { return nil }
                return (index, tracks[index].role == .fighter, hypot(box.midX - fix.point.x, box.midY - fix.point.y))
            }
            guard let index = holding.min(by: { a, b in
                a.fighter != b.fighter ? a.fighter : a.distance < b.distance
            })?.index else { continue }
            let previous = tracks[index].key
            tracks[index].key = fix.key
            tracks[index].fixed = true
            if tracks[index].role != .fighter { tracks[index].role = .fighter }
            // The fighter seen with it that had this key takes the one it gave up.
            for other in tracks.indices where other != index && tracks[other].key == fix.key
                && overlaps(tracks[other], tracks[index]) {
                tracks[other].key = previous ?? keys.first { $0 != fix.key }
            }
        }
        return tracks
    }

    /// The fighters seen at `time`, left to right, with their keys if bound.
    static func fighters(in tracks: [Track], at time: Double, tolerance: Double = 0.2) -> [(track: Track, person: FighterPose.Person)] {
        tracks.filter { $0.role == .fighter }
            .compactMap { track in track.sample(at: time, tolerance: tolerance).map { (track, $0.person) } }
            .sorted { $0.person.box.midX < $1.person.box.midX }
    }

    static func mean(_ colours: [FighterPose.RGB]) -> FighterPose.RGB? {
        guard !colours.isEmpty else { return nil }
        var red = 0.0, green = 0.0, blue = 0.0
        for colour in colours {
            red += colour.red
            green += colour.green
            blue += colour.blue
        }
        let n = Double(colours.count)
        return FighterPose.RGB(red: red / n, green: green / n, blue: blue / n)
    }

    private static func overlaps(_ a: Track, _ b: Track) -> Bool { a.start <= b.end && b.start <= a.end }

    static func distance(_ a: FighterPose.RGB, _ b: FighterPose.RGB) -> Double {
        sqrt(pow(a.red - b.red, 2) + pow(a.green - b.green, 2) + pow(a.blue - b.blue, 2))
    }

    // MARK: Kit colours

    /// Colours a kit description may name, as they look on camera.
    static let colours: [(word: String, rgb: FighterPose.RGB)] = [
        ("red", .init(red: 0.75, green: 0.12, blue: 0.12)), ("blue", .init(red: 0.12, green: 0.25, blue: 0.65)),
        ("navy", .init(red: 0.08, green: 0.12, blue: 0.3)), ("black", .init(red: 0.08, green: 0.08, blue: 0.08)),
        ("white", .init(red: 0.9, green: 0.9, blue: 0.9)), ("green", .init(red: 0.15, green: 0.55, blue: 0.2)),
        ("yellow", .init(red: 0.9, green: 0.8, blue: 0.15)), ("gold", .init(red: 0.8, green: 0.65, blue: 0.2)),
        ("orange", .init(red: 0.9, green: 0.45, blue: 0.1)), ("purple", .init(red: 0.45, green: 0.2, blue: 0.6)),
        ("pink", .init(red: 0.9, green: 0.45, blue: 0.65)), ("grey", .init(red: 0.5, green: 0.5, blue: 0.5)),
        ("gray", .init(red: 0.5, green: 0.5, blue: 0.5)), ("brown", .init(red: 0.4, green: 0.25, blue: 0.15)),
    ]

    /// The shorts colour a kit description names: the colour word nearest
    /// before "shorts" or "trunks", else the first colour word.
    static func kitColour(_ descriptor: String) -> FighterPose.RGB? {
        let words = descriptor.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        let named = words.enumerated().compactMap { index, word -> (Int, FighterPose.RGB)? in
            colours.first { $0.word == word }.map { (index, $0.rgb) }
        }
        guard !named.isEmpty else { return nil }
        if let garment = words.firstIndex(where: { ["shorts", "trunks"].contains($0) }),
           let before = named.last(where: { $0.0 < garment }) {
            return before.1
        }
        return named[0].1
    }
}
