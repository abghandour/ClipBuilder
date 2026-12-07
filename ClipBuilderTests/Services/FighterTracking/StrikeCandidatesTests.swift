import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

@Suite("Strike candidates")
struct StrikeCandidatesTests {
    /// A fighter standing at x with a right wrist at `wrist`; nose to ankle 0.6.
    static func person(_ x: CGFloat, wrist: CGPoint? = nil) -> FighterPose.Person {
        var joints: [StrikeHighlightRules.Joint: CGPoint] = [
            .nose: CGPoint(x: x, y: 0.2), .neck: CGPoint(x: x, y: 0.28), .root: CGPoint(x: x, y: 0.5),
            .leftAnkle: CGPoint(x: x - 0.02, y: 0.8), .rightAnkle: CGPoint(x: x + 0.02, y: 0.8),
        ]
        joints[.rightWrist] = wrist
        return FighterPose.Person(box: CGRect(x: x - 0.06, y: 0.18, width: 0.12, height: 0.64), score: 0.9,
                                  pose: StrikeHighlightRules.Pose(joints: joints, bare: 0.6), shorts: nil)
    }

    static func tracks(_ wrists: [CGPoint]) -> [FighterTracks.Track] {
        let frames = wrists.enumerated().map { index, wrist in
            FighterTracks.Frame(time: Double(index) / 10, people: [person(0.4, wrist: wrist), person(0.6)])
        }
        return FighterTracks.tracks(frames, aspect: 16.0 / 9)
    }

    @Test("a fast hand ending on the opponent's head is a candidate; the hand pulled back is not")
    func punch() {
        let tracks = Self.tracks([CGPoint(x: 0.42, y: 0.3), CGPoint(x: 0.5, y: 0.25), CGPoint(x: 0.59, y: 0.21),
                                  CGPoint(x: 0.42, y: 0.3)])
        let candidates = StrikeCandidates.candidates(StrikeCandidates.motions(tracks, aspect: 16.0 / 9))
        #expect(candidates.count == 1)
        #expect(candidates.first?.limb == .hand && candidates.first?.onLeft == true)
        #expect(abs((candidates.first?.time ?? 0) - 0.2) < 0.15)
        #expect(StrikeCandidates.hints(candidates, names: [:]).first?.contains("the fighter on the left's hand") == true)
    }

    @Test("a hand that stays home is not a candidate")
    func still() {
        let tracks = Self.tracks(Array(repeating: CGPoint(x: 0.43, y: 0.3), count: 5))
        #expect(StrikeCandidates.candidates(StrikeCandidates.motions(tracks, aspect: 16.0 / 9)).isEmpty)
    }

    @Test("the scoring prompt carries the hints only when there are some")
    func prompt() {
        let without = Analyzer.fightScorePrompt(domain: "MMA", windowStart: 0, windowEnd: 10, roster: [], hasReferences: false)
        #expect(!without.contains("MOTION TRACKING"))
        let with = Analyzer.fightScorePrompt(domain: "MMA", windowStart: 0, windowEnd: 10, roster: [], hasReferences: false,
                                             motionHints: ["1.20s: Red's hand moves fast toward the other fighter"])
        #expect(with.contains("MOTION TRACKING") && with.contains("  - 1.20s: Red's hand"))
    }
}
