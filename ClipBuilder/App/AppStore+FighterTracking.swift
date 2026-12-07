import CoreGraphics
import Foundation

/// Fighter tracking (docs/Fighter-Tracking-Plan.md): who is who in fight
/// footage, and the user's fixes to it, which sync with the team.
extension AppStore {
    /// What the tracker sees at one moment of a video.
    nonisolated struct FighterTrackStatus: Equatable, Sendable {
        /// The moment it describes.
        var time: Double
        /// The fighters seen, left to right, with their keys when bound.
        var seen: [(key: String?, box: CGRect, fixed: Bool)]
        /// The bout's two fighters as the roster has them.
        var roster: [FighterTracks.Fighter]
        var fixes: Int

        static func == (a: Self, b: Self) -> Bool {
            a.time == b.time && a.roster == b.roster && a.fixes == b.fixes && a.seen.count == b.seen.count
                && zip(a.seen, b.seen).allSatisfy { $0.key == $1.key && $0.box == $1.box && $0.fixed == $1.fixed }
        }
    }

    /// The tracks around `time`, bound with the roster and the fixes; nil
    /// when the fighter model is not in use or the video is not here.
    func fighterTrackStatus(video: VideoRecord, at time: Double) async -> FighterTrackStatus? {
        guard let database, video.isLocal, FighterPose.active == .fighterModel else { return nil }
        let url = video.url
        let aspect = video.width > 0 && video.height > 0 ? CGFloat(video.width) / CGFloat(video.height) : 16.0 / 9
        do {
            let roster = try await FighterTracking.roster(database: database, videoID: video.id)
            let fixes = try await database.fetchFighterBindings(videoID: video.id).map(\.fix)
            let range = FighterTracking.window(around: time, before: 1, after: 0.5, duration: video.duration, fixes: fixes)
            guard let tracks = await FighterTracking.tracks(url: url, range: range, fighters: roster, fixes: fixes,
                                                            aspect: aspect)
            else { return nil }
            let seen = FighterTracks.fighters(in: tracks, at: time).map {
                (key: $0.track.key, box: $0.person.box, fixed: $0.track.fixed)
            }
            return FighterTrackStatus(time: time, seen: seen, roster: roster, fixes: fixes.count)
        } catch {
            ErrorLog.record("Fighter tracking", error.localizedDescription)
            return nil
        }
    }

    /// Says who is who at one moment: `keys` left to right, for the fighters
    /// whose boxes are `boxes`. Saved as fixes the whole team gets.
    func setFighters(video: VideoRecord, at time: Double, boxes: [CGRect], keys: [String]) async {
        guard let database, boxes.count == keys.count, !boxes.isEmpty else { return }
        let fixes = zip(boxes, keys).map { box, key in
            FighterTracks.Fix(time: time, point: CGPoint(x: box.midX, y: box.midY), key: key)
        }
        do {
            try await database.saveFighterBindings(videoID: video.id, fixes: fixes)
            fighterBindingRevision += 1
        } catch {
            presentNotice("Fighters", "The fix could not be saved: \(error.localizedDescription)")
        }
    }

    /// Removes every fix of the video, for the whole team.
    func resetFighterFixes(video: VideoRecord) async {
        guard let database else { return }
        do {
            try await database.deleteFighterBindings(videoID: video.id)
            fighterBindingRevision += 1
        } catch {
            presentNotice("Fighters", "The fixes could not be removed: \(error.localizedDescription)")
        }
    }
}
