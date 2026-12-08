import CoreGraphics
import Foundation
import Synchronization

/// The media half of `FighterTracks`: reads the people in a stretch of a
/// video with the fighter model, keeps every reading in a per-video cache
/// on disk (any Mac can make it again, so it is not synced), and returns
/// the tracks bound to the roster and the user's fixes.
nonisolated enum FighterTracking {
    /// Stills a second read for tracking. A punch lasts about a fifth of a
    /// second, so this sees most of one in two stills.
    static let framesPerSecond = 10.0
    /// Longest edge of a still read for tracking: the detector sees 640,
    /// the pose model reads each person from the larger picture.
    static let stillEdge: CGFloat = 1280
    static let cacheVersion = 1

    /// A fix this many seconds from the moment asked about is still read
    /// up to, so a fix made earlier in the same exchange binds its track.
    static let fixReach = 6.0

    /// The tracks across `range`, with roles and keys. Nil when the fighter
    /// model is not in use (Settings, or it failed to load), the video
    /// could not be read, or the task was cancelled. `aspect` is the
    /// frame's width over height. Off the caller's actor: the models run here.
    @concurrent
    static func tracks(url: URL, range: ClosedRange<Double>, fighters: [FighterTracks.Fighter],
                       fixes: [FighterTracks.Fix], aspect: CGFloat,
                       fps: Double = framesPerSecond) async -> [FighterTracks.Track]? {
        guard FighterPose.active == .fighterModel, let frames = await frames(url: url, range: range, fps: fps),
              !frames.isEmpty else { return nil }
        return FighterTracks.bound(FighterTracks.tracks(frames, aspect: aspect), fighters: fighters, fixes: fixes)
    }

    /// The bout's two fighters (`FighterTracks.bout`); empty when they
    /// cannot be told, and the tracks are then left unbound.
    static func roster(database: Database, videoID: Int64) async throws -> [FighterTracks.Fighter] {
        let people = try await database.fetchVideoPeople(videoID: videoID).map {
            FighterTracks.Fighter(key: $0.key, name: $0.displayName, descriptor: $0.descriptor)
        }
        let scored = Set(try await database.fetchFightEvents(videoID: videoID).map(\.fighterKey))
        return FighterTracks.bout(people, scored: scored)
    }

    /// `window(around:before:after:duration:)` stretched to every fix on
    /// either side within `fixReach`, so the tracks they name are read and
    /// the newest of them wins, wherever it is.
    static func window(around time: Double, before: Double, after: Double, duration: Double,
                       fixes: [FighterTracks.Fix]) -> ClosedRange<Double> {
        let earlier = fixes.map(\.time).filter { $0 < time - before && $0 >= time - fixReach }.min()
        let later = fixes.map(\.time).filter { $0 > time + after && $0 <= time + fixReach }.max()
        return window(around: time,
                      before: earlier.map { time - $0 + FighterTracks.fixTolerance } ?? before,
                      after: later.map { $0 - time + FighterTracks.fixTolerance } ?? after,
                      duration: duration)
    }

    /// The stretch read around a moment, inside the file when its length is
    /// known (0 means unknown). Never empty or inverted.
    static func window(around time: Double, before: Double, after: Double, duration: Double) -> ClosedRange<Double> {
        let start = max(0, time - before)
        let end = duration > 0 ? min(duration, time + after) : time + after
        return start...max(start, end)
    }

    /// The still times on the file-wide grid inside `range`.
    static func times(range: ClosedRange<Double>, fps: Double) -> [Double] {
        guard fps > 0, range.upperBound >= range.lowerBound else { return [] }
        let first = Int((range.lowerBound * fps).rounded(.up)), last = Int((range.upperBound * fps).rounded(.down))
        guard last >= first else { return [] }
        return (first...last).map { Double($0) / fps }
    }

    /// The people in every still across `range`, from the cache where it
    /// has them; nil when cancelled.
    @concurrent
    static func frames(url: URL, range: ClosedRange<Double>, fps: Double) async -> [FighterTracks.Frame]? {
        let times = times(range: range, fps: fps)
        guard !times.isEmpty else { return [] }
        let cache = Cache(url: url)
        var known = await cache?.load() ?? [:]
        let missing = times.filter { known[Cache.index($0)] == nil }
        if !missing.isEmpty {
            // In runs, so a long range does not hold every decoded still at once.
            reading: for start in stride(from: 0, to: missing.count, by: 40) {
                if Task.isCancelled { break }
                let batch = Array(missing[start..<min(start + 40, missing.count)])
                let stills = await ThumbnailService.jpegFrames(url: url, at: batch, maxDimension: stillEdge, tolerance: 0)
                for (time, jpeg) in zip(batch, stills) {
                    if Task.isCancelled { break reading }
                    guard let jpeg, let people = await FighterPose.people(jpeg: jpeg) else { continue }
                    known[Cache.index(time)] = people
                }
            }
            // What was read is kept even when cancelled: every reading is whole.
            await cache?.save(known)
            if Task.isCancelled { return nil }
        }
        return times.compactMap { time in known[Cache.index(time)].map { FighterTracks.Frame(time: time, people: $0) } }
    }

    /// Readings of one video, keyed by still on a 1/100 s grid, in one JSON
    /// file under the cache folder. The file's size and modification date
    /// name it, so an edited or replaced video starts afresh.
    actor Cache {
        private let file: URL
        /// Every instance of every video's cache saves under this, so two
        /// scoring windows' read-merge-write of one file cannot interleave.
        private static let writing = Mutex(())

        /// `folder` defaults to the data folder's cache; tests pass their own,
        /// since parallel suites swap the data folder.
        init?(url: URL, folder: URL? = nil) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attributes[.size] as? Int64 ?? (attributes[.size] as? NSNumber)?.int64Value else { return nil }
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let name = "\(url.path)|\(size)|\(Int(modified))|v\(FighterTracking.cacheVersion)"
            let hash = name.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
            file = (folder ?? SettingsStore.cacheDirectory.appendingPathComponent("fighter-poses", isDirectory: true))
                .appendingPathComponent(String(hash, radix: 16) + ".json")
        }

        static func index(_ time: Double) -> Int { Int((time * 100).rounded()) }

        func load() -> [Int: [FighterPose.Person]] {
            guard let data = try? Data(contentsOf: file),
                  let stored = try? JSONDecoder().decode([String: [FighterPose.Person]].self, from: data) else { return [:] }
            return Dictionary(uniqueKeysWithValues: stored.compactMap { key, people in Int(key).map { ($0, people) } })
        }

        /// Merged with what is on disk: scoring windows read one video in
        /// parallel, each with its own cache, and none may drop the others'.
        func save(_ readings: [Int: [FighterPose.Person]]) {
            Self.writing.withLock { _ in
                let merged = load().merging(readings) { _, new in new }
                let stored = Dictionary(uniqueKeysWithValues: merged.map { (String($0.key), $0.value) })
                guard let data = try? JSONEncoder().encode(stored) else { return }
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
        }
    }
}

/// Stored in the tracking cache: the box, score, shorts colour, bare-torso
/// share and joints by name.
nonisolated extension FighterPose.Person: Codable {
    private enum CodingKeys: String, CodingKey { case box, score, shorts, bare, joints }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let box = try container.decode([Double].self, forKey: .box)
        guard box.count == 4 else { throw DecodingError.dataCorruptedError(forKey: .box, in: container, debugDescription: "box") }
        let named = try container.decode([String: [Double]].self, forKey: .joints)
        var joints: [StrikeHighlightRules.Joint: CGPoint] = [:]
        for (name, point) in named {
            guard let joint = StrikeHighlightRules.Joint(rawValue: name), point.count == 2 else { continue }
            joints[joint] = CGPoint(x: point[0], y: point[1])
        }
        self.init(box: CGRect(x: box[0], y: box[1], width: box[2], height: box[3]),
                  score: try container.decode(Double.self, forKey: .score),
                  pose: StrikeHighlightRules.Pose(joints: joints,
                                                  bare: try container.decodeIfPresent(Double.self, forKey: .bare).map { CGFloat($0) }),
                  shorts: try container.decodeIfPresent(FighterPose.RGB.self, forKey: .shorts))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode([box.minX, box.minY, box.width, box.height].map(Double.init), forKey: .box)
        try container.encode(score, forKey: .score)
        try container.encodeIfPresent(shorts, forKey: .shorts)
        try container.encodeIfPresent(pose.bare.map(Double.init), forKey: .bare)
        try container.encode(Dictionary(uniqueKeysWithValues: pose.joints.map { ($0.key.rawValue, [Double($0.value.x), Double($0.value.y)]) }),
                             forKey: .joints)
    }
}
