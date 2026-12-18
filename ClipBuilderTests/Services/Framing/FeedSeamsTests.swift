import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import Clip_Builder

struct FeedSeamsTests {
    /// A frame with a textured left feed and a darker right feed meeting at
    /// `seam` (fraction of the width). `rows` limits the edge to a share of
    /// the rows, as a face's outline would; elsewhere both sides match.
    private func frame(seam: Double, width: Int = 960, height: Int = 540, rows: Double = 1) -> FeedSeams.Gray {
        var luma = [UInt8](repeating: 0, count: width * height)
        var state: UInt32 = 12345
        func noise() -> Int { state = state &* 1_103_515_245 &+ 12345; return Int((state >> 16) % 21) - 10 }
        let edge = Int(seam * Double(width))
        for y in 0..<height {
            let edged = Double(y) < Double(height) * rows
            for x in 0..<width {
                let base = x < edge || !edged ? 150 : 30
                luma[y * width + x] = UInt8(max(0, min(255, base + noise())))
            }
        }
        return FeedSeams.Gray(width: width, height: height, luma: luma)
    }

    private let halves = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1),
                          PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]

    @Test func findsAnOffCentreSeamEitherSideOfTheMiddle() throws {
        let right = try #require(FeedSeams.seam(in: frame(seam: 0.508), axis: .vertical, near: 0.5))
        #expect(abs(right - 0.508) < 0.002)
        let left = try #require(FeedSeams.seam(in: frame(seam: 0.494), axis: .vertical, near: 0.5))
        #expect(abs(left - 0.494) < 0.002)
    }

    @Test func anEdgeThroughPartOfTheFrameIsNotASeam() {
        // A face or shoulder outline: sharp, but only through a third of the rows.
        #expect(FeedSeams.seam(in: frame(seam: 0.51, rows: 0.3), axis: .vertical, near: 0.5) == nil)
        // Plain texture, no edge at all.
        #expect(FeedSeams.seam(in: frame(seam: 1), axis: .vertical, near: 0.5) == nil)
    }

    @Test func eachFeedStopsShortOfTheMeasuredSeam() throws {
        // The Prates recording: the split sits at 50.8 % in this clip.
        let samples = FeedSeams.samples(in: frame(seam: 0.508), at: 200, boundaries: FeedSeams.boundaries(of: halves))
        let tiles = FeedSeams.adjusted(halves, samples: samples)
        let left = tiles[0].picture, right = tiles[1].picture
        #expect(abs((left.x + left.w) - (0.508 - FeedSeams.inset)) < 0.002) // Carlos's feed reaches the seam
        #expect(abs(right.x - (0.508 + FeedSeams.inset)) < 0.002) // Marcello's crop starts past the seam
        #expect(abs((right.x + right.w) - 1) < 0.0001)
        // Cells are unchanged: turns and sides still use the even halves.
        #expect(tiles[1].x == 0.5 && tiles[1].w == 0.5)
    }

    @Test func aSeamThatMovesKeepsTheNarrowestBounds() {
        let boundaries = FeedSeams.boundaries(of: halves)
        let samples = FeedSeams.samples(in: frame(seam: 0.494), at: 10, boundaries: boundaries)
            + FeedSeams.samples(in: frame(seam: 0.508), at: 11, boundaries: boundaries)
        let tiles = FeedSeams.adjusted(halves, samples: samples)
        let left = tiles[0].picture, right = tiles[1].picture
        #expect(abs((left.x + left.w) - (0.494 - FeedSeams.inset)) < 0.002)
        #expect(abs(right.x - (0.508 + FeedSeams.inset)) < 0.002)
    }

    @Test func withoutASeamTheEvenDivisionMovesInByTheMargin() {
        let boundaries = FeedSeams.boundaries(of: halves)
        // A title card: no seam in two of three frames is not trusted.
        let samples = FeedSeams.samples(in: frame(seam: 1), at: 1, boundaries: boundaries)
            + FeedSeams.samples(in: frame(seam: 1), at: 2, boundaries: boundaries)
            + FeedSeams.samples(in: frame(seam: 0.53), at: 3, boundaries: boundaries)
        for tiles in [FeedSeams.adjusted(halves), FeedSeams.adjusted(halves, samples: samples)] {
            #expect(abs((tiles[0].picture.x + tiles[0].picture.w) - (0.5 - FeedSeams.inset)) < 0.0001)
            #expect(abs(tiles[1].picture.x - (0.5 + FeedSeams.inset)) < 0.0001)
            #expect(tiles[0].picture.x == 0)
        }
    }

    @Test func letterboxBoundsStillApply() {
        var tiles = halves
        tiles[1].pictureX = 0.5; tiles[1].pictureY = 0.1; tiles[1].pictureW = 0.5; tiles[1].pictureH = 0.8
        let right = FeedSeams.adjusted(tiles)[1].picture
        #expect(abs(right.y - 0.1) < 0.0001 && abs(right.h - 0.8) < 0.0001)
        #expect(abs(right.x - 0.51) < 0.0001)
    }

    @Test func stackedFeedsAreReadTopDownFromAJPEG() throws {
        // Top feed bright down to 40 % of the height, dark below.
        let width = 640, height = 720, seam = 0.4
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.12, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0.7, alpha: 1))
        // CoreGraphics' origin is the bottom: the top 40 % starts at 60 %.
        context.fill(CGRect(x: 0, y: Double(height) * (1 - seam), width: Double(width), height: Double(height) * seam))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let gray = try #require(FeedSeams.Gray(jpeg: data as Data, width: 320))
        let found = try #require(FeedSeams.seam(in: gray, axis: .horizontal, near: 0.45))
        #expect(abs(found - seam) < 0.01)
    }

    @Test func tileLookupsUseTheSeamsMeasuredInTheirRange() {
        let path = "/tmp/feed-seams-\(UUID().uuidString).mov"
        var video = VideoRecord(id: 1, hash: "", filename: "split.mov", path: path, duration: 600,
                                width: 3840, height: 2160, wide: true, videoType: VideoType.podcast.rawValue)
        video.podcastLayout = PodcastLayout.splitHorizontal.rawValue
        let boundaries = FeedSeams.boundaries(of: halves)
        FeedSeamStore.shared.record(FeedSeams.samples(in: frame(seam: 0.508), at: 200, boundaries: boundaries), path: path)
        FeedSeamStore.shared.record(FeedSeams.samples(in: frame(seam: 0.494), at: 500, boundaries: boundaries), path: path)
        let early = CropRecipePlanner.tiles(video: video, roster: [], range: 198...212)
        #expect(abs(early[1].picture.x - 0.518) < 0.002)
        #expect(abs((early[0].picture.x + early[0].picture.w) - 0.498) < 0.002)
        let late = CropRecipePlanner.tiles(video: video, roster: [], range: 495...505)
        #expect(abs((late[0].picture.x + late[0].picture.w) - 0.484) < 0.002)
        // No range, nothing measured: the margin alone.
        let plain = CropRecipePlanner.tiles(video: video, roster: [])
        #expect(abs(plain[1].picture.x - 0.51) < 0.0001)
    }

    @Test func aSingleCameraIsNeverTrimmed() {
        // One camera, two people: the columns between their portraits are
        // not feeds, so no seam is looked for and no margin is taken.
        let video = VideoRecord(id: 2, hash: "", filename: "studio.mov", path: "/tmp/studio.mov", duration: 60,
                                width: 1920, height: 1080, wide: true, videoType: VideoType.podcast.rawValue)
        #expect(CropRecipePlanner.recordedFeeds(video: video) == nil)
        let roster = [VideoPersonRecord(videoID: 2, personID: 1, key: "a", name: "A", descriptor: "", portraitAt: 0,
                                        portraitBox: .init(x: 0.2, y: 0.2, w: 0.1, h: 0.2)),
                      VideoPersonRecord(videoID: 2, personID: 2, key: "b", name: "B", descriptor: "", portraitAt: 0,
                                        portraitBox: .init(x: 0.7, y: 0.2, w: 0.1, h: 0.2))]
        let columns = CropRecipePlanner.tiles(video: video, roster: roster, range: 0...10)
        #expect(columns.count == 2 && columns.allSatisfy { $0.pictureX == nil })
    }

    @Test func aSingleCameraWithStoredTilesIsNeverTrimmed() throws {
        // Analysis stores a tile per person even on one camera: still not feeds.
        var video = VideoRecord(id: 3, hash: "", filename: "studio.mov", path: "/tmp/studio.mov", duration: 60,
                                width: 1920, height: 1080, wide: true, videoType: VideoType.podcast.rawValue)
        video.podcastLayout = PodcastLayout.singleCamera.rawValue
        video.podcastTilesJSON = String(decoding: try JSONEncoder().encode([
            PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1),
        ]), as: UTF8.self)
        #expect(CropRecipePlanner.recordedFeeds(video: video) == nil)
        let tiles = CropRecipePlanner.tiles(video: video, roster: [], range: 0...10)
        #expect(tiles.count == 2 && tiles.allSatisfy { $0.pictureX == nil })
    }

    @Test func measuringAMissingFileStoresNothing() async {
        let path = "/private/tmp/no-such-feed-\(UUID().uuidString).mov"
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        let measured = await FeedSeamStore.shared.measure(path: path, tiles: tiles, ranges: [0...10])
        #expect(measured == 0)
        #expect(FeedSeamStore.shared.samples(path: path, range: 0...10).isEmpty)
        #expect(!FeedSeamStore.shared.hasEntry(path: path))
    }

    @Test func aDeletedFileLosesWhatWasKnownOfIt() async throws {
        // A file that is no video still gets an entry (nothing decodes);
        // once it is deleted, measuring again drops the entry.
        let path = "/private/tmp/feed-\(UUID().uuidString).mov"
        try Data("not a video".utf8).write(to: URL(fileURLWithPath: path))
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        _ = await FeedSeamStore.shared.measure(path: path, tiles: tiles, ranges: [0...10])
        #expect(FeedSeamStore.shared.hasEntry(path: path))
        try FileManager.default.removeItem(atPath: path)
        _ = await FeedSeamStore.shared.measure(path: path, tiles: tiles, ranges: [0...10])
        #expect(!FeedSeamStore.shared.hasEntry(path: path))
    }

    @Test func measuresARealRecordingOnceAndThenFromMemory() async throws {
        // Two feeds side by side, the seam at 666 of 1280 px (52%).
        let path = "/private/tmp/feed-real-\(UUID().uuidString).mp4"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "color=c=0x8a5a2b:s=1280x720:d=4",
                              "-f", "lavfi", "-i", "color=c=0x203040:s=614x720:d=4",
                              "-filter_complex", "[0][1]overlay=x=666:y=0", "-c:v", "libx264", "-pix_fmt", "yuv420p", path])
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        // Two at once: queued, so the second finds everything known.
        async let first = FeedSeamStore.shared.measure(path: path, tiles: tiles, ranges: [0...4])
        async let second = FeedSeamStore.shared.measure(path: path, tiles: tiles, ranges: [0...4])
        let counts = await [first, second]
        #expect(counts.sorted() == [0, FeedSeams.samplesPerClip])
        let samples = FeedSeamStore.shared.samples(path: path, range: 0...4)
        #expect(samples.count == FeedSeams.samplesPerClip)
        #expect(samples.allSatisfy { abs(($0.found ?? 0) - 666.0 / 1280) < 0.004 })
        #expect(await FeedSeamStore.shared.measure(path: path, tiles: tiles, ranges: [0...4]) == 0)
        // Rewritten: what was known of the old file is dropped and measured again.
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "color=c=0x8a5a2b:s=1280x720:d=4",
                              "-f", "lavfi", "-i", "color=c=0x203040:s=640x720:d=4",
                              "-filter_complex", "[0][1]overlay=x=640:y=0", "-c:v", "libx264", "-pix_fmt", "yuv420p", path])
        #expect(await FeedSeamStore.shared.measure(path: path, tiles: tiles, ranges: [0...4]) == FeedSeams.samplesPerClip)
        #expect(FeedSeamStore.shared.samples(path: path, range: 0...4).allSatisfy { abs(($0.found ?? 0) - 0.5) < 0.004 })
    }

    /// Polls `condition` until it holds, for up to 10 s.
    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    @Test(.timeLimit(.minutes(1)))
    func turnsPassInOrderAndACancelledWaiterLeavesTheQueue() async throws {
        let store = FeedSeamStore()
        let path = "/private/tmp/turns-\(UUID().uuidString).mov"
        // Each waiter sets its flag once admitted, or once it gave up.
        let admitted = Mutex<[Int: Bool]>([:])
        var tasks: [Task<Void, Never>] = []
        defer {
            // A broken queue must not leave a waiter suspended for the host's life.
            tasks.forEach { $0.cancel() }
            // At most the holder and every waiter: bounded even if passTurn breaks.
            for _ in 0...tasks.count {
                guard store.turnState(path: path).active else { break }
                store.passTurn(path: path)
            }
        }
        try await store.takeTurn(path: path)
        for index in 0..<3 {
            tasks.append(Task.detached {
                let got: Bool
                do { try await store.takeTurn(path: path); got = true } catch { got = false }
                admitted.withLock { $0[index] = got }
            })
            try await waitFor { store.turnState(path: path).waiting == index + 1 }
        }
        // The middle waiter leaves; the other two keep their places.
        tasks[1].cancel()
        try await waitFor { admitted.withLock { $0[1] } == false }
        #expect(store.turnState(path: path) == (true, 2))
        // Turns pass first come, first served.
        store.passTurn(path: path)
        try await waitFor { admitted.withLock { $0[0] } == true }
        #expect(admitted.withLock { $0[2] } == nil)
        #expect(store.turnState(path: path) == (true, 1))
        store.passTurn(path: path)
        try await waitFor { admitted.withLock { $0[2] } == true }
        #expect(store.turnState(path: path) == (true, 0))
        store.passTurn(path: path)
        #expect(store.turnState(path: path) == (false, 0))
    }

    @Test(.timeLimit(.minutes(1)))
    func aMeasurementCancelledWhileWaitingItsTurnStoresNothing() async throws {
        let store = FeedSeamStore()
        let path = "/private/tmp/feed-wait-\(UUID().uuidString).mov"
        try Data("not a video".utf8).write(to: URL(fileURLWithPath: path))
        defer { try? FileManager.default.removeItem(atPath: path) }
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        let result = Mutex<Int?>(nil)
        try await store.takeTurn(path: path)
        let waiting = Task.detached {
            let count = await store.measure(path: path, tiles: tiles, ranges: [0...10])
            result.withLock { $0 = count }
        }
        var holding = true
        defer {
            waiting.cancel()
            // Only the turn this test holds; measure passes its own.
            if holding { store.passTurn(path: path) }
        }
        try await waitFor { store.turnState(path: path).waiting == 1 }
        waiting.cancel()
        try await waitFor { result.withLock { $0 } != nil }
        #expect(result.withLock { $0 } == 0)
        #expect(store.turnState(path: path) == (true, 0))
        #expect(!store.hasEntry(path: path))
        store.passTurn(path: path)
        holding = false
    }

    @Test func aCancelledMeasurementWritesNothing() async throws {
        let path = "/private/tmp/feed-cancel-\(UUID().uuidString).mov"
        try Data("not a video".utf8).write(to: URL(fileURLWithPath: path))
        defer { try? FileManager.default.removeItem(atPath: path) }
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await FeedSeamStore.shared.measure(path: path, tiles: tiles, ranges: [0...10])
        }
        #expect(await task.value == 0)
        #expect(!FeedSeamStore.shared.hasEntry(path: path))
    }

    @Test func aDanglingSymlinkIsNoFile() async throws {
        let path = "/private/tmp/feed-link-\(UUID().uuidString).mov"
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: "/private/tmp/missing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        _ = await FeedSeamStore.shared.measure(path: path, tiles: tiles, ranges: [0...10])
        #expect(!FeedSeamStore.shared.hasEntry(path: path))
    }

    @Test func aLetterboxedFeedStillGetsItsMargin() {
        // A 16:9 picture letterboxed in a half-width cell is half the cell's
        // height; the seam margin still applies to its inner edge.
        var left = PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1)
        left.pictureX = 0; left.pictureY = 0.25; left.pictureW = 0.5; left.pictureH = 0.5
        let right = PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)
        let adjusted = FeedSeams.adjusted([left, right])
        #expect(abs((adjusted[0].pictureW ?? 0) - (0.5 - FeedSeams.inset)) < 1e-6)
        #expect(adjusted[0].pictureH == 0.5)
    }
}
