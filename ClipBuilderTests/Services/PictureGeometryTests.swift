import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

/// docs/Text-Avoidance-Plan.md: faces measured on a picture land where the
/// render draws that picture, over time.
@Suite("Picture geometry")
struct PictureGeometryTests {
    private let canvas = CGRect(x: 0, y: 0, width: 1080, height: 1920)
    private let face = CGRect(x: 0.45, y: 0.2, width: 0.1, height: 0.1)

    private func piece(_ map: PictureGeometry.Map, start: Double = 0, end: Double = 4, pictureStart: Double = 10,
                       speed: Double = 1, holdAt: Double? = nil, visible: CGRect? = nil, order: Int = 0) -> PictureGeometry.Piece {
        .init(start: start, end: end, path: "/v.mp4", videoID: 1, pictureStart: pictureStart, speed: speed,
              holdAt: holdAt, map: map, visible: visible ?? canvas, order: order)
    }

    private func samples(_ times: [Double], _ rect: CGRect) -> [SourceFaceTrack.Sample] {
        times.map { .init(t: $0, f: [[rect.minX, rect.minY, rect.width, rect.height]]) }
    }

    @Test func aFaceInACroppedWindowLandsWhereTheWindowIsDrawn() {
        // The middle third of the picture stretched over the canvas.
        let map = PictureGeometry.Map.fixed(source: CGRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1), destination: canvas)
        let plan = PictureGeometry.Plan(pieces: [piece(map)])
        let found = PictureGeometry.obstacles(plan, step: 0.25) { _ in samples([10.125, 10.375], face) }
        let rect = try! #require(found.first).rect
        #expect(abs(rect.midX - 540) < 4)
        #expect(abs(rect.minY - (0.2 - 0.012) * 1920) < 4)
        #expect(found.first?.start == 0 && abs((found.first?.end ?? 0) - 0.5) < 1e-6)
    }

    @Test func timeFollowsTheSpeedAndAHoldShowsOneFrame() {
        let map = PictureGeometry.Map.fixed(source: CGRect(x: 0, y: 0, width: 1, height: 1), destination: canvas)
        let slow = PictureGeometry.Plan(pieces: [piece(map, speed: 0.5)])
        // Picture second 11 is shown at timeline second 2 at half speed.
        let found = PictureGeometry.obstacles(slow, step: 0.25) { _ in samples([11], face) }
        #expect(found.count == 1 && found[0].start < 2 && found[0].end > 2)
        let held = PictureGeometry.Plan(pieces: [piece(map, holdAt: 12)])
        let still = PictureGeometry.obstacles(held, step: 0.25) { _ in samples([12], face) }
        #expect(still.count == 1 && still[0].start == 0 && still[0].end == 4)
    }

    @Test func aCameraPathMovesTheFaceAcrossTheCanvas() {
        let keys = [CameraPathKeyframe(t: 0, x: 0, y: 0, w: 0.5, h: 1), CameraPathKeyframe(t: 4, x: 0.5, y: 0, w: 0.5, h: 1)]
        let plan = PictureGeometry.Plan(pieces: [piece(.path(keys: keys, start: 10, destination: canvas))])
        let found = PictureGeometry.obstacles(plan, step: 0.25) { _ in samples([10.125, 13.875], face) }
        #expect(found.count == 2)
        // The window pans right, so the same face moves left on the canvas.
        #expect(found[0].rect.midX > found[1].rect.midX)
    }

    @Test func aFaceUnderAPictureDrawnOverItIsHidden() {
        let map = PictureGeometry.Map.fixed(source: CGRect(x: 0, y: 0, width: 1, height: 1), destination: canvas)
        let cutaway = piece(map, visible: canvas, order: 100)
        let plan = PictureGeometry.Plan(pieces: [piece(map), cutaway])
        let found = PictureGeometry.obstacles(plan, step: 0.25) { piece in piece.order == 0 ? samples([10.125], face) : [] }
        #expect(found.isEmpty)
    }

    @Test func coverAndFitKeepTheAspect() {
        let wide = CGRect(x: 0, y: 0, width: 1, height: 1)
        let cover = PictureGeometry.fitted(wide, size: CGSize(width: 1920, height: 1080), into: canvas, cover: true)
        #expect(abs(cover.height - 1920) < 0.5 && abs(cover.midX - 540) < 0.5 && cover.width > 1080)
        let fit = PictureGeometry.fitted(wide, size: CGSize(width: 1920, height: 1080), into: canvas, cover: false)
        #expect(abs(fit.width - 1080) < 0.5 && abs(fit.midY - 960) < 0.5)
    }

    @Test func aSavedTrackKnowsWhatIsMissingAndJoinsWhatIsAdded() {
        var track = SourceFaceTrack()
        #expect(track.missing(0...10) == [0...10])
        track = track.adding(samples([1, 2], face), over: 0...5)
        #expect(track.missing(0...10) == [5...10])
        track = track.adding(samples([6], face), over: 5...10)
        #expect(track.missing(0...10).isEmpty && track.coveredRanges == [0...10])
        #expect(track.samples(from: 1.5, to: 6).map(\.t) == [2, 6])
    }
}
