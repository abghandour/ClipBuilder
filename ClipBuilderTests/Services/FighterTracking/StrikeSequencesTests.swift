import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

@Suite("Strike sequences")
struct StrikeSequencesTests {
    typealias P = StrikeCandidatesTests

    static func tracks(attackerOnLeft: Bool) -> [FighterTracks.Track] {
        let frames = (0..<30).map { index in
            let time = Double(index) / 10
            var left = P.person(0.4, wrist: CGPoint(x: 0.45, y: 0.3)), right = P.person(0.6)
            left.shorts = FighterTracksTests.red
            right.shorts = FighterTracksTests.blue
            return FighterTracks.Frame(time: time, people: attackerOnLeft ? [left, right] : [right, left])
        }
        let roster = [FighterTracks.Fighter(key: "red", name: "Red", descriptor: "red shorts"),
                      FighterTracks.Fighter(key: "blue", name: "Blue", descriptor: "blue shorts")]
        return FighterTracks.bound(FighterTracks.tracks(frames, aspect: 16.0 / 9), fighters: roster, fixes: [])
    }

    @Test("negatives keep clear of every event")
    func negatives() {
        let events = [StrikeSequences.Label(time: 5, fighterKey: "a", label: "punch", frameSide: nil)]
        let none = StrikeSequences.negatives(events: events, keys: ["a", "b"], range: 0...10)
        #expect(!none.isEmpty)
        #expect(none.allSatisfy { abs($0.time - 5) >= 1 && $0.label == StrikeSequences.none })
        #expect(Set(none.map(\.fighterKey)) == ["a", "b"])
    }

    @Test("an example has a row per still, the attacker found by key, the opponent always to the right")
    func examples() {
        let label = StrikeSequences.Label(time: 1.5, fighterKey: "red", label: "punch", frameSide: nil)
        let left = StrikeSequences.examples([label], tracks: Self.tracks(attackerOnLeft: true), aspect: 16.0 / 9)
        let right = StrikeSequences.examples([label], tracks: Self.tracks(attackerOnLeft: false), aspect: 16.0 / 9)
        #expect(left.count == 1 && right.count == 1)
        #expect(left[0].frames.count == StrikeSequences.stills)
        #expect(left[0].frames.allSatisfy { $0.count == StrikeSequences.featureCount })
        // Mirrored: the opponent's hips are at +x whichever side the attacker stands on.
        let hipsX = StrikeSequences.joints.count * 3
        #expect(left[0].frames[0][hipsX] > 0 && right[0].frames[0][hipsX] > 0)
        #expect(abs(left[0].frames[0][hipsX] - right[0].frames[0][hipsX]) < 1e-9)
    }

    @Test("without a key, the frame side picks the attacker; with neither, no example")
    func sides() {
        let unbound = Self.tracks(attackerOnLeft: true).map { var track = $0; track.key = nil; return track }
        #expect(StrikeSequences.examples([.init(time: 1.5, fighterKey: "x", label: "kick", frameSide: .left)],
                                         tracks: unbound, aspect: 1.7).count == 1)
        #expect(StrikeSequences.examples([.init(time: 1.5, fighterKey: "x", label: "kick", frameSide: nil)],
                                         tracks: unbound, aspect: 1.7).isEmpty)
        // A window running off the tracked stretch is skipped.
        #expect(StrikeSequences.examples([.init(time: 0.2, fighterKey: "x", label: "kick", frameSide: .left)],
                                         tracks: unbound, aspect: 1.7).isEmpty)
    }

    @Test("the CSV has a header and one line per still")
    func csv() {
        let example = StrikeSequences.Example(label: "punch", time: 1,
                                              frames: Array(repeating: Array(repeating: 0.5, count: StrikeSequences.featureCount),
                                                            count: StrikeSequences.stills))
        let lines = StrikeSequences.csv([("s1", example)]).split(separator: "\n")
        #expect(lines.count == StrikeSequences.stills + 1)
        #expect(lines[0].hasPrefix("session,label,f0,"))
        #expect(lines[1].hasPrefix("s1,punch,0.5000,"))
    }

    @Test("a scored strike becomes a label; a takedown does not")
    func labels() {
        var event = FightEventRecord(id: 1, videoID: 1, time: 3, fighterKey: "a", action: "strike", points: 1)
        event.detail = "kick|right|body|left"
        #expect(StrikeSequences.label(event) == .init(time: 3, fighterKey: "a", label: "kick", frameSide: .left))
        event.detail = nil
        #expect(StrikeSequences.label(event) == nil)
    }
}
