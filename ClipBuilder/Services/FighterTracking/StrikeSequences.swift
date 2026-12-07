import CoreGraphics
import Foundation

/// Training examples for a strike classifier (docs/Fighter-Tracking-Plan.md,
/// phase 5): the attacker's skeleton over the second around a labelled
/// event, from the fighter tracks, plus "none" examples away from any event.
///
/// Each still becomes `featureCount` numbers: the attacker's joints relative
/// to their hips in body heights, mirrored so the opponent is always to the
/// right (+x), then the opponent's hips and nose the same way. A missing
/// joint is 0 with its visibility flag 0. Pure, so it is tested without video.
///
/// Nothing in the app trains or runs a classifier yet: the plan's gate
/// needs hand-corrected labels that do not exist (2026-12-05).
nonisolated enum StrikeSequences {
    typealias Joint = StrikeHighlightRules.Joint

    /// One labelled event to learn from.
    nonisolated struct Label: Equatable, Sendable {
        var time: Double
        var fighterKey: String
        /// "punch", "kick", "knee", "elbow", or `none`.
        var label: String
        /// Where the attacker stood in the picture, when known.
        var frameSide: StrikeDetail.Side?
    }

    nonisolated struct Example: Equatable, Sendable {
        var label: String
        var time: Double
        /// `stills` rows of `featureCount` numbers.
        var frames: [[Double]]
    }

    static let none = "none"
    /// Stills before and after the labelled one: 0.6 s of wind-up and 0.3 s of follow-through at 10 a second.
    static let before = 6
    static let after = 3
    static var stills: Int { before + after + 1 }

    static let joints: [Joint] = [.nose, .leftShoulder, .rightShoulder, .leftElbow, .rightElbow, .leftWrist, .rightWrist,
                                  .leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
    /// x, y and a visibility flag per joint, then the opponent's hips and nose (x, y each).
    static var featureCount: Int { joints.count * 3 + 4 }

    /// A label from a scored event; nil for anything that is not a strike.
    static func label(_ event: FightEventRecord) -> Label? {
        guard let detail = StrikeDetail(event.detail) else { return nil }
        return Label(time: event.time, fighterKey: event.fighterKey, label: detail.technique.rawValue,
                     frameSide: detail.frameSide)
    }

    /// "none" labels for each fighter key every `spacing` seconds where no
    /// event is within `clearance` seconds.
    static func negatives(events: [Label], keys: [String], range: ClosedRange<Double>,
                          spacing: Double = 2, clearance: Double = 1) -> [Label] {
        guard spacing > 0 else { return [] }
        var result: [Label] = []
        for time in stride(from: range.lowerBound + clearance, through: range.upperBound - clearance, by: spacing)
        where !events.contains(where: { abs($0.time - time) < clearance }) {
            for key in keys { result.append(Label(time: time, fighterKey: key, label: none, frameSide: nil)) }
        }
        return result
    }

    /// The examples the tracks can show: both fighters seen on every still
    /// of the window and the attacker found by key, else by their frame
    /// side at the labelled still; that track is followed through the
    /// window, so fighters crossing sides do not swap roles mid-example.
    static func examples(_ labels: [Label], tracks: [FighterTracks.Track], aspect: CGFloat,
                         fps: Double = FighterTracking.framesPerSecond) -> [Example] {
        labels.compactMap { label in
            let anchor = (label.time * fps).rounded() / fps
            let tolerance = 0.5 / fps
            let atAnchor = FighterTracks.fighters(in: tracks, at: anchor, tolerance: tolerance)
            guard atAnchor.count == 2 else { return nil }
            let attackerTrack: Int
            if let index = atAnchor.firstIndex(where: { $0.track.key == label.fighterKey }),
               atAnchor[1 - index].track.key != label.fighterKey {
                attackerTrack = atAnchor[index].track.id
            } else if let side = label.frameSide {
                attackerTrack = atAnchor[side == .left ? 0 : 1].track.id
            } else {
                return nil
            }
            var frames: [[Double]] = []
            for offset in -before...after {
                let seen = FighterTracks.fighters(in: tracks, at: anchor + Double(offset) / fps, tolerance: tolerance)
                guard seen.count == 2, let attacker = seen.firstIndex(where: { $0.track.id == attackerTrack }) else { return nil }
                frames.append(features(seen[attacker].person, opponent: seen[1 - attacker].person, aspect: aspect))
            }
            return Example(label: label.label, time: label.time, frames: frames)
        }
    }

    static func features(_ person: FighterPose.Person, opponent: FighterPose.Person, aspect: CGFloat) -> [Double] {
        let pose = person.pose
        let hips = pose.joints[.root]
            ?? pose.joints[.leftHip].flatMap { left in pose.joints[.rightHip].map { CGPoint(x: (left.x + $0.x) / 2, y: (left.y + $0.y) / 2) } }
            ?? CGPoint(x: person.box.midX, y: person.box.midY)
        let height = max(0.02, pose.height > person.box.height * 0.5 ? pose.height : person.box.height)
        let facing: CGFloat = opponent.box.midX >= person.box.midX ? 1 : -1
        func relative(_ point: CGPoint) -> [Double] {
            [Double((point.x - hips.x) * aspect * facing / height), Double((point.y - hips.y) / height)]
        }
        var row: [Double] = []
        for joint in joints {
            if let point = pose.joints[joint] { row += relative(point) + [1] } else { row += [0, 0, 0] }
        }
        let opponentHips = opponent.pose.joints[.root] ?? CGPoint(x: opponent.box.midX, y: opponent.box.midY)
        row += relative(opponentHips)
        row += opponent.pose.joints[.nose].map(relative) ?? [0, 0]
        return row
    }

    /// Create ML activity-classifier rows: one line per still, with the
    /// example's id as the session so each example is one recording.
    static func csv(_ examples: [(session: String, example: Example)]) -> String {
        let header = (["session", "label"] + (0..<featureCount).map { "f\($0)" }).joined(separator: ",")
        var lines = [header]
        for (session, example) in examples {
            for frame in example.frames {
                lines.append(([session, example.label] + frame.map { String(format: "%.4f", $0) }).joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
