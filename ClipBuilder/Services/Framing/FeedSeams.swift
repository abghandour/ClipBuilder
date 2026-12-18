import CoreGraphics
import Foundation
import ImageIO
import Synchronization

/// Where the feeds of a multi-feed recording really meet. The layout pass
/// stores cells that divide the frame evenly, but an editor's split is
/// rarely exactly even and can move during the video (the Prates recording
/// sits at 50.8 % in one part and 49.4 % in another). A crop that uses the
/// whole cell then carries a strip of the neighbour's picture.
///
/// Two layers: every inner edge of a feed is pulled in by `inset` (always),
/// and where the seam was measured near the clip, the edge follows the
/// measured seam instead of the even division; when the seam moves within
/// the clip, each feed keeps the narrowest bounds so neither position bleeds.
nonisolated enum FeedSeams {
    /// Margin kept from an inner edge: blur, compression and detection error.
    static let inset = 0.01
    /// How far from the even division a seam is looked for.
    static let search = 0.08
    /// Frames sampled per clip.
    static let samplesPerClip = 3

    /// A small grayscale copy of a frame, top-left origin.
    struct Gray: Sendable {
        let width: Int
        let height: Int
        let luma: [UInt8]

        init(width: Int, height: Int, luma: [UInt8]) {
            self.width = width; self.height = height; self.luma = luma
        }

        init?(jpeg: Data, width: Int = 960) {
            guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width > 0, image.height > 0 else { return nil }
            let height = max(2, Int((Double(image.height) / Double(image.width) * Double(width)).rounded()))
            var luma = [UInt8](repeating: 0, count: width * height)
            let drawn = luma.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            // A bitmap context's memory runs top row first, so no flip.
            self.init(width: width, height: height, luma: luma)
        }

        func value(_ x: Int, _ y: Int) -> Int { Int(luma[y * width + x]) }
    }

    enum Axis: String, Sendable, Hashable { case vertical, horizontal }

    /// One inner boundary between feeds: `expected` is where the even
    /// division puts it (fraction of the frame along the axis).
    struct Boundary: Sendable, Hashable {
        var axis: Axis
        var expected: Double
    }

    /// A seam measured in one frame.
    struct Sample: Sendable, Equatable {
        var time: Double
        var axis: Axis
        var expected: Double
        /// Where the seam was found; nil when the frame shows none (a title
        /// card, a full-frame insert).
        var found: Double?
    }

    /// The inner boundaries of a set of cells.
    static func boundaries(of tiles: [PodcastTile]) -> [Boundary] {
        var result: Set<Boundary> = []
        for tile in tiles {
            for edge in [tile.x, tile.x + tile.w] where edge > 0.01 && edge < 0.99 {
                result.insert(Boundary(axis: .vertical, expected: rounded(edge)))
            }
            for edge in [tile.y, tile.y + tile.h] where edge > 0.01 && edge < 0.99 {
                result.insert(Boundary(axis: .horizontal, expected: rounded(edge)))
            }
        }
        return result.sorted { ($0.axis.rawValue, $0.expected) < ($1.axis.rawValue, $1.expected) }
    }

    /// The seam nearest `expected` in one frame: the line across the frame
    /// where the picture changes most sharply, provided it stands out from
    /// its surroundings and runs through most of the frame (a face's edge
    /// does not).
    static func seam(in frame: Gray, axis: Axis, near expected: Double) -> Double? {
        let along = axis == .vertical ? frame.width : frame.height
        let across = axis == .vertical ? frame.height : frame.width
        guard along >= 16, across >= 16 else { return nil }
        let lower = max(2, Int((expected - search) * Double(along)))
        let upper = min(along - 2, Int((expected + search) * Double(along)))
        guard upper > lower + 4 else { return nil }
        // Skip the outer twentieth across: burned-in logos and bars.
        let first = across / 20, last = across - across / 20
        func step(_ position: Int, _ cross: Int) -> Int {
            axis == .vertical
                ? abs(frame.value(position + 1, cross) - frame.value(position - 1, cross))
                : abs(frame.value(cross, position + 1) - frame.value(cross, position - 1))
        }
        var scores: [(position: Int, mean: Double, share: Double)] = []
        for position in lower..<upper {
            var total = 0, sharp = 0
            for cross in first..<last {
                let difference = step(position, cross)
                total += difference
                if difference > 18 { sharp += 1 }
            }
            let count = Double(last - first)
            scores.append((position, Double(total) / count, Double(sharp) / count))
        }
        guard let best = scores.max(by: { $0.mean < $1.mean }) else { return nil }
        let means = scores.map(\.mean).sorted()
        let typical = means[means.count / 2]
        guard best.mean >= 12, best.mean >= 3 * max(typical, 1), best.share >= 0.4 else { return nil }
        // The 2-pixel step peaks on both sides of a hard edge (pixels p and
        // p + 1 for an edge at p + 1): the seam lies between the two
        // strongest neighbours; a lone peak is a blurred edge through it.
        func strong(_ position: Int) -> Bool {
            scores.first { $0.position == position }.map { $0.mean >= best.mean * 0.8 } ?? false
        }
        let edge = strong(best.position + 1) ? Double(best.position + 1)
            : strong(best.position - 1) ? Double(best.position) : Double(best.position) + 0.5
        return edge / Double(along)
    }

    /// Seams of every boundary in one frame, at `time`.
    static func samples(in frame: Gray, at time: Double, boundaries: [Boundary]) -> [Sample] {
        boundaries.map { boundary in
            Sample(time: time, axis: boundary.axis, expected: boundary.expected,
                   found: seam(in: frame, axis: boundary.axis, near: boundary.expected))
        }
    }

    /// The tiles with their picture bounds kept clear of the neighbouring
    /// feeds: each inner edge follows the seams measured in `samples` (the
    /// narrowest bounds when they disagree), or the even division when
    /// fewer than half the frames showed a seam, then moves in by `inset`.
    /// Cells (`x`, `y`, `w`, `h`) stay as they are; turns and sides use them.
    static func adjusted(_ tiles: [PodcastTile], samples: [Sample] = []) -> [PodcastTile] {
        guard tiles.count >= 2 else { return tiles }
        func range(_ axis: Axis, _ edge: Double) -> (low: Double, high: Double) {
            let key = rounded(edge)
            let own = samples.filter { $0.axis == axis && abs($0.expected - key) < 0.0005 }
            let found = own.compactMap(\.found)
            guard !found.isEmpty, found.count * 2 >= own.count else { return (edge, edge) }
            return (found.min() ?? edge, found.max() ?? edge)
        }
        return tiles.map { tile in
            let picture = tile.picture
            var left = picture.x, right = picture.x + picture.w
            var top = picture.y, bottom = picture.y + picture.h
            if tile.x > 0.01 { left = max(left, range(.vertical, tile.x).high + inset) }
            if tile.x + tile.w < 0.99 { right = min(right, range(.vertical, tile.x + tile.w).low - inset) }
            if tile.y > 0.01 { top = max(top, range(.horizontal, tile.y).high + inset) }
            if tile.y + tile.h < 0.99 { bottom = min(bottom, range(.horizontal, tile.y + tile.h).low - inset) }
            // Never shrink a feed to a sliver on a bad reading.
            guard right - left >= picture.w * 0.6, bottom - top >= picture.h * 0.6 else { return tile }
            var result = tile
            result.pictureX = rounded(left)
            result.pictureY = rounded(top)
            result.pictureW = rounded(right - left)
            result.pictureH = rounded(bottom - top)
            return result
        }
    }

    /// Times to sample inside a clip: its quarter points.
    static func sampleTimes(_ range: ClosedRange<Double>) -> [Double] {
        let length = range.upperBound - range.lowerBound
        guard length > 0 else { return [range.lowerBound] }
        return (1...samplesPerClip).map { range.lowerBound + length * Double($0) / Double(samplesPerClip + 1) }
    }

    static func rounded(_ value: Double) -> Double { (value * 10000).rounded() / 10000 }
}

/// Seams measured so far, per source file, shared by every planner in the
/// process: the Wizard measures before it plans a cut, and the planners'
/// tile lookups for a range read what was measured inside it.
///
/// Measurements of one file run one at a time (`measure` queues behind the
/// one in flight), and each writes only when it ends, after checking the
/// file is still the one it decoded: two measurements never race, and a
/// cancelled one writes nothing.
nonisolated final class FeedSeamStore: Sendable {
    static let shared = FeedSeamStore()

    private struct Entry {
        /// The file the samples came from (`stamp(path:)`); nil for samples
        /// recorded by hand.
        var stamp: String?
        /// New on every write that is not a measurement (record, clear):
        /// a measurement that started before one does not store.
        var generation: UInt64 = 0
        var samples: [FeedSeams.Sample] = []
    }
    private struct State {
        var entries: [String: Entry] = [:]
        var nextGeneration: UInt64 = 1
        /// Bumped by `clear`, which removes entries a measurement may have read.
        var clears: UInt64 = 0
    }
    private let state = Mutex(State())
    /// Per path being measured, the callers waiting their turn (FIFO). A key
    /// with an empty list: one measurement running, nobody waiting.
    private let turns = Mutex<[String: [(id: UUID, continuation: CheckedContinuation<Void, Error>)]]>([:])

    /// The samples taken inside `range` (half a second of slack).
    func samples(path: String, range: ClosedRange<Double>) -> [FeedSeams.Sample] {
        state.withLock { state in
            (state.entries[path]?.samples ?? []).filter { $0.time >= range.lowerBound - 0.5 && $0.time <= range.upperBound + 0.5 }
        }
    }

    /// Whether a measurement of `path` runs, and how many wait (tests).
    func turnState(path: String) -> (active: Bool, waiting: Int) {
        turns.withLock { ($0[path] != nil, $0[path]?.count ?? 0) }
    }

    /// Whether anything is kept for `path` (tests).
    func hasEntry(path: String) -> Bool {
        state.withLock { $0.entries[path] != nil }
    }

    /// Adds samples by hand (tests), replacing any taken at the same time on
    /// the same boundary. They belong to no file version: the next
    /// measurement of the path starts over, and one in flight does not store.
    func record(_ new: [FeedSeams.Sample], path: String) {
        state.withLock { state in
            var entry = state.entries[path] ?? Entry()
            entry.stamp = nil
            entry.generation = state.nextGeneration
            state.nextGeneration &+= 1
            Self.merge(new, into: &entry)
            state.entries[path] = entry
        }
    }

    func clear() {
        state.withLock { state in
            state.entries = [:]
            state.clears &+= 1
        }
    }

    private static func merge(_ new: [FeedSeams.Sample], into entry: inout Entry) {
        for sample in new {
            entry.samples.removeAll { same($0, sample.axis, sample.expected, sample.time) }
            entry.samples.append(sample)
        }
    }

    private static func same(_ sample: FeedSeams.Sample, _ axis: FeedSeams.Axis, _ expected: Double, _ time: Double) -> Bool {
        sample.axis == axis && abs(sample.expected - expected) < 0.0005 && abs(sample.time - time) < 0.05
    }

    /// The file `path` leads to (through symlinks, in one stat): device,
    /// inode, size and modification time; nil when no regular file is there.
    /// Never called under the lock: a stat on a slow volume must not hold
    /// up readers.
    static func stamp(path: String) -> String? {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return "\(info.st_dev)|\(info.st_ino)|\(info.st_size)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }

    /// The sample times of `ranges` some boundary has no sample at yet.
    private static func missingTimes(ranges: [ClosedRange<Double>], boundaries: [FeedSeams.Boundary],
                                     known: [FeedSeams.Sample]) -> [Double] {
        var times: [Double] = []
        for time in ranges.flatMap(FeedSeams.sampleTimes)
        where !times.contains(where: { abs($0 - time) < 0.05 })
            && !boundaries.allSatisfy({ boundary in known.contains { same($0, boundary.axis, boundary.expected, time) } }) {
            times.append(time)
        }
        return times
    }

    /// Measures the seams at each range's sample times not measured yet, for
    /// every boundary of `tiles`, after any measurement of the same file in
    /// flight. Samples from a file that changed since are dropped. A Drive
    /// file stays local (leased) throughout. Decoding runs off the main actor.
    /// Returns the number of samples stored.
    @concurrent
    func measure(path: String, tiles: [PodcastTile], ranges: [ClosedRange<Double>]) async -> Int {
        let boundaries = FeedSeams.boundaries(of: tiles)
        guard tiles.count >= 2, !boundaries.isEmpty, !ranges.isEmpty, !Task.isCancelled else { return 0 }
        // Already known for this unchanged file: no need to wait for a turn.
        if isKnown(path: path, ranges: ranges, boundaries: boundaries) { return 0 }
        do { try await takeTurn(path: path) } catch { return 0 }
        defer { passTurn(path: path) }
        // Cancelled as the turn came: pass it on without working.
        guard !Task.isCancelled else { return 0 }
        return await measureNow(path: path, boundaries: boundaries, ranges: ranges)
    }

    private func isKnown(path: String, ranges: [ClosedRange<Double>], boundaries: [FeedSeams.Boundary]) -> Bool {
        // The entry is copied out: the scan runs outside the lock.
        guard let entry = state.withLock({ $0.entries[path] }), let stamp = entry.stamp,
              Self.missingTimes(ranges: ranges, boundaries: boundaries, known: entry.samples).isEmpty else { return false }
        return Self.stamp(path: path) == stamp
    }

    /// Waits until no other measurement of `path` runs (`measure`; internal
    /// for tests). Throws when the caller is cancelled while waiting. Any
    /// normal return holds the turn, even when the caller was cancelled as
    /// the turn came, and must be paired with exactly one `passTurn`.
    func takeTurn(path: String) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let admitted = turns.withLock { turns -> Bool? in
                    if Task.isCancelled { return nil }
                    guard turns[path] != nil else { turns[path] = []; return true }
                    turns[path]?.append((id, continuation))
                    return false
                }
                switch admitted {
                case true?: continuation.resume()
                case nil: continuation.resume(throwing: CancellationError())
                case false?: break
                }
            }
        } onCancel: {
            let waiting = turns.withLock { turns -> CheckedContinuation<Void, Error>? in
                guard let index = turns[path]?.firstIndex(where: { $0.id == id }) else { return nil }
                return turns[path]?.remove(at: index).continuation
            }
            waiting?.resume(throwing: CancellationError())
        }
    }

    /// Hands the turn to the next caller waiting, or frees the path. Only
    /// the holder of the turn calls it, once (`measure`; internal for tests).
    func passTurn(path: String) {
        let next = turns.withLock { turns -> CheckedContinuation<Void, Error>? in
            guard let waiting = turns[path], !waiting.isEmpty else { turns[path] = nil; return nil }
            return turns[path]?.removeFirst().continuation
        }
        next?.resume()
    }

    @concurrent
    private func measureNow(path: String, boundaries: [FeedSeams.Boundary], ranges: [ClosedRange<Double>]) async -> Int {
        let snapshot = state.withLock { state in (entry: state.entries[path], clears: state.clears) }
        // Everything known already for a local file that has not changed.
        if let entry = snapshot.entry, let stamp = entry.stamp,
           Self.missingTimes(ranges: ranges, boundaries: boundaries, known: entry.samples).isEmpty,
           Self.stamp(path: path) == stamp { return 0 }
        let url = URL(fileURLWithPath: path)
        guard let lease = try? await DriveMediaResolver.shared.acquire(url) else { return 0 }
        defer { withExtendedLifetime(lease) {} }
        guard !Task.isCancelled else { return 0 }
        let stamp = Self.stamp(path: path)
        // What is known of this very file; samples of another version are not.
        let known = stamp != nil && snapshot.entry?.stamp == stamp ? snapshot.entry?.samples ?? [] : []
        var measured: [FeedSeams.Sample] = []
        if stamp != nil {
            let times = Self.missingTimes(ranges: ranges, boundaries: boundaries, known: known)
            if !times.isEmpty {
                let frames = await ThumbnailService.jpegFrames(url: url, at: times, maxDimension: 1280, quality: 0.9)
                guard !Task.isCancelled else { return 0 }
                for (time, jpeg) in zip(times, frames) {
                    guard !Task.isCancelled else { return 0 }
                    guard let jpeg, let frame = FeedSeams.Gray(jpeg: jpeg) else { continue }
                    measured += FeedSeams.samples(in: frame, at: time, boundaries: boundaries)
                }
            }
        }
        guard !Task.isCancelled else { return 0 }
        let after = stamp == nil ? nil : Self.stamp(path: path)
        return state.withLock { state -> Int in
            // A clear or hand-recorded samples since the snapshot win; a
            // cancelled measurement writes nothing.
            guard !Task.isCancelled, state.clears == snapshot.clears,
                  state.entries[path]?.generation == snapshot.entry?.generation else { return 0 }
            guard let stamp, after == stamp else {
                // Gone, or changed while it was decoded: nothing known of it holds.
                state.entries[path] = nil
                return 0
            }
            var entry = Entry(stamp: stamp, generation: snapshot.entry?.generation ?? 0, samples: known)
            Self.merge(measured, into: &entry)
            state.entries[path] = entry
            return measured.count
        }
    }
}
