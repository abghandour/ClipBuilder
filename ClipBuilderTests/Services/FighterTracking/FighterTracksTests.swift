import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

@Suite("Fighter tracks")
struct FighterTracksTests {
    static let red = FighterPose.RGB(red: 0.75, green: 0.15, blue: 0.12)
    static let blue = FighterPose.RGB(red: 0.12, green: 0.25, blue: 0.65)

    /// A standing person whose box starts at x, 0.6 of the frame tall.
    static func person(_ x: CGFloat, bare: CGFloat? = 0.6, shorts: FighterPose.RGB? = nil,
                       height: CGFloat = 0.6) -> FighterPose.Person {
        let box = CGRect(x: x, y: 0.2, width: 0.15, height: height)
        let pose = StrikeHighlightRules.Pose(joints: [.neck: CGPoint(x: box.midX, y: box.minY + 0.1),
                                                     .root: CGPoint(x: box.midX, y: box.midY)], bare: bare)
        return FighterPose.Person(box: box, score: 0.9, pose: pose, shorts: shorts)
    }

    static func frames(_ times: [Double], _ people: (Double) -> [FighterPose.Person]) -> [FighterTracks.Frame] {
        times.map { FighterTracks.Frame(time: $0, people: people($0)) }
    }

    @Test("two fighters keep their tracks, a missed still is bridged, the referee is told apart")
    func tracking() {
        let times = (0..<10).map { Double($0) / 10 }
        let frames = Self.frames(times) { time in
            var people = [Self.person(0.2 + time * 0.05, shorts: Self.red), Self.person(0.6 - time * 0.05, shorts: Self.blue),
                          Self.person(0.85, bare: 0.02)]
            if abs(time - 0.4) < 0.01 { people.remove(at: 1) }   // the blue fighter is missed once
            return people
        }
        let tracks = FighterTracks.tracks(frames, aspect: 16.0 / 9)
        #expect(tracks.count == 3)
        #expect(tracks.filter { $0.role == .fighter }.count == 2)
        #expect(tracks.first { $0.role == .referee } != nil)
        #expect(tracks.filter { $0.role == .fighter }.allSatisfy { $0.samples.count >= 9 })
    }

    @Test("a fighter gone for longer than the gap starts a new track; the crowd is not a fighter")
    func gapsAndCrowd() {
        let frames = Self.frames([0, 0.1, 0.2, 1.2, 1.3]) { _ in
            [Self.person(0.3), Self.person(0.05, bare: 0.6, height: 0.15)]
        }
        let tracks = FighterTracks.tracks(frames, aspect: 16.0 / 9)
        #expect(tracks.filter { $0.role == .fighter }.count == 2)
        #expect(tracks.filter { $0.role == .other }.count == 2)
    }

    @Test("kit colours name the shorts")
    func kitColours() {
        #expect(FighterTracks.kitColour("Shaved head, red shorts, tattoo on the left arm") == FighterTracks.colours.first { $0.word == "red" }?.rgb)
        #expect(FighterTracks.kitColour("black beard, blue trunks with white trim") == FighterTracks.colours.first { $0.word == "blue" }?.rgb)
        #expect(FighterTracks.kitColour("bald, tattoos") == nil)
    }

    @Test("fighters are bound by their shorts, and a fix wins over the colour")
    func binding() {
        let frames = Self.frames([0, 0.1, 0.2]) { _ in
            [Self.person(0.2, shorts: Self.red), Self.person(0.6, shorts: Self.blue)]
        }
        let roster = [FighterTracks.Fighter(key: "a", name: "A", descriptor: "red shorts"),
                      FighterTracks.Fighter(key: "b", name: "B", descriptor: "blue shorts")]
        let tracks = FighterTracks.tracks(frames, aspect: 16.0 / 9)
        var bound = FighterTracks.bound(tracks, fighters: roster, fixes: [])
        var seen = FighterTracks.fighters(in: bound, at: 0.1)
        #expect(seen.map(\.track.key) == ["a", "b"])
        #expect(seen.allSatisfy { !$0.track.fixed })

        // The user says the left one is B: the right one becomes A.
        let fix = FighterTracks.Fix(time: 0.1, point: CGPoint(x: 0.27, y: 0.5), key: "b")
        bound = FighterTracks.bound(tracks, fighters: roster, fixes: [fix])
        seen = FighterTracks.fighters(in: bound, at: 0.1)
        #expect(seen.map(\.track.key) == ["b", "a"])
        #expect(seen[0].track.fixed)

        // A fix on nobody changes nothing.
        let miss = FighterTracks.Fix(time: 0.1, point: CGPoint(x: 0.95, y: 0.05), key: "b")
        #expect(FighterTracks.fighters(in: FighterTracks.bound(tracks, fighters: roster, fixes: [miss]), at: 0.1)
            .map(\.track.key) == ["a", "b"])
    }

    @Test("unbound when the colours do not tell the fighters apart")
    func ambiguousColours() {
        let frames = Self.frames([0, 0.1]) { _ in
            [Self.person(0.2, shorts: Self.red), Self.person(0.6, shorts: Self.red)]
        }
        let roster = [FighterTracks.Fighter(key: "a", name: "A", descriptor: "red shorts"),
                      FighterTracks.Fighter(key: "b", name: "B", descriptor: "black shorts")]
        let bound = FighterTracks.bound(FighterTracks.tracks(frames, aspect: 16.0 / 9), fighters: roster, fixes: [])
        // Both are nearer red than black: one keeps "a", the other is given "b".
        #expect(Set(FighterTracks.fighters(in: bound, at: 0).compactMap(\.track.key)) == ["a", "b"])
    }

    @Test("\"short\" describing hair is not the shorts")
    func shortHair() {
        #expect(FighterTracks.kitColour("short black hair, red shorts") == FighterTracks.colours.first { $0.word == "red" }?.rgb)
        #expect(FighterTracks.kitColour("brown hair, short beard, blue trunks") == FighterTracks.colours.first { $0.word == "blue" }?.rgb)
    }

    @Test("a swap in a clinch binds each box's own track, and the newest fix wins")
    func clinchSwap() {
        // Overlapping boxes: the right fighter's middle lies inside the left one's box.
        let wide = FighterPose.Person(
            box: CGRect(x: 0.30, y: 0.2, width: 0.3, height: 0.6), score: 0.9,
            pose: StrikeHighlightRules.Pose(joints: [:], bare: 0.6), shorts: nil)
        let frames = Self.frames([0, 0.1, 0.2]) { _ in [wide, FighterTracksTests.person(0.40)] }
        let tracks = FighterTracks.tracks(frames, aspect: 16.0 / 9)
        let roster = [FighterTracks.Fighter(key: "a", name: "A", descriptor: ""),
                      FighterTracks.Fighter(key: "b", name: "B", descriptor: "")]
        let boxes = FighterTracks.fighters(in: tracks, at: 0.1).map(\.person.box)
        #expect(boxes.count == 2)
        func fixes(_ keys: [String], at time: Double) -> [FighterTracks.Fix] {
            zip(boxes, keys).map { FighterTracks.Fix(time: time, point: CGPoint(x: $0.midX, y: $0.midY), key: $1) }
        }
        var bound = FighterTracks.bound(tracks, fighters: roster, fixes: fixes(["a", "b"], at: 0.1))
        #expect(FighterTracks.fighters(in: bound, at: 0.1).map(\.track.key) == ["a", "b"])
        bound = FighterTracks.bound(tracks, fighters: roster, fixes: fixes(["a", "b"], at: 0.2) + fixes(["b", "a"], at: 0))
        #expect(FighterTracks.fighters(in: bound, at: 0.1).map(\.track.key) == ["b", "a"])
    }

    @Test("height is compared with the people seen at the same time, not a close-up elsewhere")
    func closeUpElsewhere() {
        let wide = Self.frames((0..<10).map { Double($0) / 10 }) { _ in
            [Self.person(0.2, height: 0.4), Self.person(0.6, height: 0.4)]
        }
        let closeUp = Self.frames([2.0, 2.1]) { _ in [Self.person(0.3, height: 0.95)] }
        let fighters = FighterTracks.tracks(wide + closeUp, aspect: 16.0 / 9).filter { $0.role == .fighter }
        #expect(fighters.count == 3)
    }

    @Test("with nobody bare-chested, the longest comparable tracks are the fighters, two at a time")
    func clothedSparring() {
        let frames = Self.frames((0..<10).map { Double($0) / 10 }) { time in
            [Self.person(0.2, bare: 0.05), Self.person(0.6, bare: 0.05)] + (time < 0.3 ? [Self.person(0.85, bare: 0.05)] : [])
        }
        let fighters = FighterTracks.tracks(frames, aspect: 16.0 / 9).filter { $0.role == .fighter }
        #expect(fighters.count == 2)
        #expect(fighters.allSatisfy { $0.samples.count == 10 })
    }

    @Test("a clothed fighter's split track leaves room for the other fighter")
    func clothedSplit() {
        let frames = Self.frames((0..<40).map { Double($0) / 10 }) { time in
            // B is missed for 0.7 s mid-way, so its track splits into two
            // longer than A's, which is seen on one still in three.
            let a = Int((time * 10).rounded()) % 3 == 0 ? [Self.person(0.2, bare: 0.05)] : []
            return a + (time >= 1.8 && time < 2.5 ? [] : [Self.person(0.6, bare: 0.05)])
        }
        let tracks = FighterTracks.tracks(frames, aspect: 16.0 / 9)
        #expect(tracks.count == 3)
        #expect(tracks.allSatisfy { $0.role == .fighter })
    }

    @Test("a sideways step is measured in the frame's real proportions")
    func aspectStep() {
        let a = Self.person(0.2), b = Self.person(0.5)
        // 0.3 of the width is 0.5 box heights on a square frame, 0.89 on 16:9.
        #expect(FighterTracks.cost(from: a, to: b, aspect: 1) != nil)
        #expect(FighterTracks.cost(from: a, to: b, aspect: 16.0 / 9) == nil)
    }

    @Test("the bout is the two people scored, else the first two")
    func bout() {
        let people = ["ref", "a", "b"].map { FighterTracks.Fighter(key: $0, name: $0, descriptor: "") }
        #expect(FighterTracks.bout(people, scored: ["a", "b"]).map(\.key) == ["a", "b"])
        #expect(FighterTracks.bout(people, scored: ["a"]).isEmpty)
        #expect(FighterTracks.bout(Array(people.dropFirst()), scored: []).map(\.key) == ["a", "b"])
        let described = zip(people, ["black shirt", "red shorts", "blue trunks"]).map {
            FighterTracks.Fighter(key: $0.key, name: $0.name, descriptor: $1)
        }
        #expect(FighterTracks.bout(described, scored: []).map(\.key) == ["a", "b"])
    }

    @Test("still times sit on the file-wide grid")
    func grid() {
        #expect(FighterTracking.times(range: 1.03...1.31, fps: 10) == [1.1, 1.2, 1.3])
    }
}

@Suite("Fighter tracking windows and technique placement")
struct FighterTrackingPlacementTests {
    @Test("the window around a moment is never inverted")
    func window() {
        #expect(FighterTracking.window(around: 5, before: 1, after: 0.5, duration: 0) == 4...5.5)
        #expect(FighterTracking.window(around: 5, before: 1, after: 0.5, duration: 5.2) == 4...5.2)
        #expect(FighterTracking.window(around: 0.2, before: 1, after: 0.5, duration: 0.1) == 0...0.1)
        #expect(FighterTracking.window(around: 9, before: 1, after: 0.5, duration: 3) == 8...8)
    }

    @Test("the window reaches back or forward to a fix in the same exchange, not further")
    func windowToFix() {
        func fix(_ time: Double) -> FighterTracks.Fix { .init(time: time, point: .zero, key: "a") }
        #expect(FighterTracking.window(around: 10, before: 1, after: 0.5, duration: 0, fixes: [fix(6), fix(2)]) == 5.75...10.5)
        #expect(FighterTracking.window(around: 10, before: 1, after: 0.5, duration: 0, fixes: [fix(8), fix(5)]) == 4.75...10.5)
        #expect(FighterTracking.window(around: 10, before: 1, after: 0.5, duration: 0, fixes: [fix(13)]) == 9...13.25)
        #expect(FighterTracking.window(around: 10, before: 1, after: 0.5, duration: 0, fixes: [fix(9.5), fix(30)]) == 9...10.5)
    }

    static func moment(fighter: String, side: TechniqueAnalysis.Side?) -> TechniqueAnalysis.Moment {
        TechniqueAnalysis.Moment(id: 0, time: 1, fighterKey: fighter, fighterName: fighter, side: side, title: "",
                                 kicker: nil, line: nil, marks: [], summary: nil)
    }

    @Test("the moment's fighter is found by key, else by side")
    func who() {
        let left = FighterTracksTests.person(0.2), right = FighterTracksTests.person(0.6)
        var found = TechniqueAnalysis.who(seen: [("a", left), ("b", right)], moment: Self.moment(fighter: "b", side: .left))
        #expect(found[.fighter] == right && found[.opponent] == left)
        found = TechniqueAnalysis.who(seen: [(nil, left), (nil, right)], moment: Self.moment(fighter: "b", side: .left))
        #expect(found[.fighter] == left)
        #expect(TechniqueAnalysis.who(seen: [(nil, left), (nil, right)], moment: Self.moment(fighter: "b", side: nil)).isEmpty)
        #expect(TechniqueAnalysis.who(seen: [("a", left)], moment: Self.moment(fighter: "a", side: .left)).isEmpty)
    }

    @Test("a pointed spot moves onto the nearer joint of its part, not one far away")
    func snapping() {
        let pose = StrikeHighlightRules.Pose(joints: [.leftWrist: CGPoint(x: 0.40, y: 0.30),
                                                     .rightWrist: CGPoint(x: 0.30, y: 0.35)])
        let hand = TechniqueAnalysis.Anchor(who: .fighter, part: .leadHand)
        let foot = TechniqueAnalysis.Anchor(who: .fighter, part: .leadFoot)
        let spots: [TechniqueAnalysis.Anchor: TechniqueAnalysis.Spot] = [
            hand: .init(point: CGPoint(x: 0.39, y: 0.32), radius: 0.04),
            foot: .init(point: CGPoint(x: 0.5, y: 0.9), radius: 0.04),
        ]
        let snapped = TechniqueAnalysis.snapped(spots, poses: [.fighter: pose], aspect: 16.0 / 9)
        #expect(snapped[hand]?.point == CGPoint(x: 0.40, y: 0.30))
        #expect(snapped[hand]?.radius == 0.04)
        #expect(snapped[foot]?.point == CGPoint(x: 0.5, y: 0.9))

        let far = [hand: TechniqueAnalysis.Spot(point: CGPoint(x: 0.8, y: 0.3), radius: 0.04)]
        #expect(TechniqueAnalysis.snapped(far, poses: [.fighter: pose], aspect: 16.0 / 9)[hand]?.point == CGPoint(x: 0.8, y: 0.3))
    }
}

@Suite("Fighter tracking scenarios")
struct FighterTrackScenarioTests {
    typealias T = FighterTracksTests

    @Test("fighters who clinch and cross keep their tracks by their shorts")
    func clinchAndCross() {
        // Red walks from 0.25 to 0.55, blue from 0.55 to 0.25: they meet in the middle.
        let times = (0..<11).map { Double($0) / 10 }
        let frames = T.frames(times) { time in
            [T.person(0.25 + time * 0.3, shorts: T.red), T.person(0.55 - time * 0.3, shorts: T.blue)]
        }
        let fighters = FighterTracks.tracks(frames, aspect: 16.0 / 9).filter { $0.role == .fighter }
        #expect(fighters.count == 2)
        for track in fighters {
            let colours = Set(track.samples.compactMap { $0.person.shorts.map { $0 == T.red ? "red" : "blue" } })
            #expect(colours.count == 1)
        }
    }

    @Test("a referee walking between the fighters does not take a fighter's track")
    func refereeBetween() {
        let times = (0..<10).map { Double($0) / 10 }
        let frames = T.frames(times) { time in
            [T.person(0.2, shorts: T.red), T.person(0.6, shorts: T.blue), T.person(0.1 + time * 0.6, bare: 0.02)]
        }
        let tracks = FighterTracks.tracks(frames, aspect: 16.0 / 9)
        #expect(tracks.filter { $0.role == .fighter }.allSatisfy { track in track.samples.allSatisfy { $0.person.pose.bare == 0.6 } })
        #expect(tracks.contains { $0.role == .referee })
    }

    @Test("a fighter who leaves the frame and comes back after the gap is a new track, bound again by colour")
    func leavesFrame() {
        let frames = T.frames([0, 0.1, 0.2, 1.5, 1.6]) { time in
            time < 1 ? [T.person(0.2, shorts: T.red), T.person(0.6, shorts: T.blue)] : [T.person(0.6, shorts: T.blue), T.person(0.2, shorts: T.red)]
        }
        let roster = [FighterTracks.Fighter(key: "a", name: "A", descriptor: "red shorts"),
                      FighterTracks.Fighter(key: "b", name: "B", descriptor: "blue shorts")]
        let bound = FighterTracks.bound(FighterTracks.tracks(frames, aspect: 16.0 / 9), fighters: roster, fixes: [])
        #expect(bound.filter { $0.role == .fighter }.count == 4)
        #expect(FighterTracks.fighters(in: bound, at: 1.6).map(\.track.key) == ["a", "b"])
    }

    @Test("the fighter model is used only when chosen and loaded")
    func backendFallback() {
        #expect(FighterPose.active(chosen: .fighterModel, loaded: true) == .fighterModel)
        #expect(FighterPose.active(chosen: .fighterModel, loaded: false) == .vision)
        #expect(FighterPose.active(chosen: .vision, loaded: true) == .vision)
    }

    @Test("tracked footage confirms a far stretch after two seconds, untracked after the longer run")
    func trackedFarRun() {
        let probes = stride(from: 0.0, through: 2.5, by: FightSampling.probeInterval).map { (time: $0, gap: Optional(1.0)) }
        #expect(!FightSampling.farRanges(probes: probes, minimumRun: FightSampling.trackedFarRun).isEmpty)
        #expect(FightSampling.trackedFarRun < FightSampling.minFarRun)
    }
}

@Suite("Fighter pose cache")
struct FighterTrackCacheTests {
    static func person() -> FighterPose.Person { FighterTracksTests.person(0.3, shorts: FighterTracksTests.red) }

    @Test("readings survive a new cache, merge across caches, and are dropped when the file changes")
    func cache() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cache-\(UUID().uuidString).mov")
        try Data(repeating: 1, count: 100).write(to: file)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("poses-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: folder)
        }
        let first = try #require(FighterTracking.Cache(url: file, folder: folder))
        await first.save([10: [Self.person()]])
        let second = try #require(FighterTracking.Cache(url: file, folder: folder))
        await second.save([20: []])
        let loaded = await try #require(FighterTracking.Cache(url: file, folder: folder)).load()
        #expect(Set(loaded.keys) == [10, 20])
        #expect(loaded[10]?.first?.box == Self.person().box)
        #expect(loaded[10]?.first?.pose.joints == Self.person().pose.joints)
        #expect(loaded[10]?.first?.shorts == FighterTracksTests.red)

        try Data(repeating: 1, count: 200).write(to: file)
        #expect(await try #require(FighterTracking.Cache(url: file, folder: folder)).load().isEmpty)
        #expect(FighterTracking.Cache(url: file.appendingPathExtension("missing")) == nil)
    }
}
