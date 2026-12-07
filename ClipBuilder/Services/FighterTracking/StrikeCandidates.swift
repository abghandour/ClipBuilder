import CoreGraphics
import Foundation

/// Moments where a fighter's hand or foot moves fast toward the other
/// fighter, from the fighter tracks: hints for the scoring model, which
/// still decides what was thrown and whether it landed. Pure, so it is
/// tested on recorded tracks.
///
/// A limb is measured in the fighter's body heights per second, so a far
/// camera and a close one give the same numbers. It must also end near the
/// opponent's head or body and be closing on it: a hand pulled back is fast
/// too.
nonisolated enum StrikeCandidates {
    typealias Joint = StrikeHighlightRules.Joint

    nonisolated enum Limb: String, Codable, Sendable { case hand, foot }

    /// One limb's movement between two stills of a fighter's track.
    nonisolated struct Motion: Equatable, Codable, Sendable {
        var time: Double
        var track: Int
        var key: String?
        var limb: Limb
        /// The attacker stands left of the opponent.
        var onLeft: Bool
        /// Body heights a second.
        var speed: Double
        /// From the limb's end to the opponent's nearest target, in body heights.
        var distance: Double
        /// How much nearer the target it came since the still before, in body heights.
        var closing: Double
    }

    nonisolated struct Candidate: Equatable, Sendable {
        var time: Double
        var key: String?
        var limb: Limb
        var onLeft: Bool
        var speed: Double
    }

    // Tuned on an 86 s bout against its 53 scored strikes (2026-12-05):
    // 50 candidates, 81% of the strikes within 0.5 s of one, 84% of the
    // candidates on a strike (42% by chance).
    static let minimumSpeed = 2.0
    static let maximumDistance = 0.35
    static let minimumClosing = 0.03
    /// Stills further apart than this are not compared.
    static let maximumStep = 0.25
    /// Candidates of one fighter closer than this are one strike.
    static let merge = 0.3

    private static let ends: [(Joint, Limb)] = [(.leftWrist, .hand), (.rightWrist, .hand), (.leftAnkle, .foot), (.rightAnkle, .foot)]
    private static let targets: [Joint] = [.nose, .neck, .root, .leftShoulder, .rightShoulder, .leftHip, .rightHip]

    /// Every limb movement of the fighters, with the opponent as the other
    /// fighter seen at the same still. `aspect` is the frame's width over height.
    static func motions(_ tracks: [FighterTracks.Track], aspect: CGFloat) -> [Motion] {
        let fighters = tracks.filter { $0.role == .fighter }
        var result: [Motion] = []
        for track in fighters {
            for (before, after) in zip(track.samples, track.samples.dropFirst()) {
                let step = after.time - before.time
                guard step > 0, step <= maximumStep else { continue }
                guard let other = opponent(of: track, at: after.time, among: fighters),
                      let previous = opponent(of: track, at: before.time, among: fighters) else { continue }
                let height = bodyHeight(after.person)
                guard height > 0.02 else { continue }
                for (joint, limb) in ends {
                    guard let from = before.person.pose.joints[joint], let to = after.person.pose.joints[joint] else { continue }
                    let travelled = hypot((to.x - from.x) * aspect, to.y - from.y) / height
                    guard let now = nearest(to, on: other, aspect: aspect),
                          let then = nearest(from, on: previous, aspect: aspect) else { continue }
                    result.append(Motion(time: after.time, track: track.id, key: track.key, limb: limb,
                                         onLeft: after.person.box.midX < other.box.midX,
                                         speed: Double(travelled) / step, distance: Double(now / height),
                                         closing: Double((then - now) / height)))
                }
            }
        }
        return result.sorted { $0.time < $1.time }
    }

    /// The motions that look like strikes, one per fighter per `merge`
    /// seconds (the fastest).
    static func candidates(_ motions: [Motion]) -> [Candidate] {
        let strikes = motions.filter {
            $0.speed >= minimumSpeed && $0.distance <= maximumDistance && $0.closing >= minimumClosing
        }
        var kept: [Motion] = []
        for motion in strikes.sorted(by: { $0.speed > $1.speed })
        where !kept.contains(where: { $0.track == motion.track && abs($0.time - motion.time) < merge }) {
            kept.append(motion)
        }
        return kept.sorted { $0.time < $1.time }.map {
            Candidate(time: $0.time, key: $0.key, limb: $0.limb, onLeft: $0.onLeft, speed: $0.speed)
        }
    }

    /// The hint lines for a stretch of video, read with the fighter model;
    /// empty when it is off or finds nothing. Off the caller's actor.
    @concurrent
    static func hints(url: URL, range: ClosedRange<Double>, fighters: [FighterTracks.Fighter],
                      fixes: [FighterTracks.Fix], aspect: CGFloat) async -> [String] {
        guard let tracks = await FighterTracking.tracks(url: url, range: range, fighters: fighters, fixes: fixes,
                                                       aspect: aspect)
        else { return [] }
        let names = Dictionary(fighters.map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
        return hints(candidates(motions(tracks, aspect: aspect)), names: names)
    }

    /// The lines the scoring prompt carries, one per candidate.
    static func hints(_ candidates: [Candidate], names: [String: String]) -> [String] {
        candidates.map { candidate in
            let who = candidate.key.flatMap { names[$0] } ?? "the fighter on the \(candidate.onLeft ? "left" : "right")"
            return String(format: "%.2fs: %@'s %@ moves fast toward the other fighter", candidate.time, who,
                          candidate.limb == .hand ? "hand" : "foot")
        }
    }

    private static func opponent(of track: FighterTracks.Track, at time: Double,
                                 among fighters: [FighterTracks.Track]) -> FighterPose.Person? {
        let others = fighters.filter { $0.id != track.id }.compactMap { $0.sample(at: time, tolerance: 0.06)?.person }
        guard let me = track.sample(at: time, tolerance: 0.06)?.person else { return nil }
        // The opponent is the other fighter nearest, should fragments overlap.
        return others.min { abs($0.box.midX - me.box.midX) < abs($1.box.midX - me.box.midX) }
    }

    private static func nearest(_ point: CGPoint, on person: FighterPose.Person, aspect: CGFloat) -> CGFloat? {
        targets.compactMap { person.pose.joints[$0] }.map { hypot(($0.x - point.x) * aspect, $0.y - point.y) }.min()
    }

    /// Nose to ankle where both show, else the box: arms out make a box wide, not tall.
    private static func bodyHeight(_ person: FighterPose.Person) -> CGFloat {
        let height = person.pose.height
        return height > person.box.height * 0.5 ? height : person.box.height
    }
}
