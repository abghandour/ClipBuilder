import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

/// docs/Text-Avoidance-Plan.md: a clip's burned-in pictures sorted into
/// elements, moved, and split where they move for part of their time.
@Suite("Clip text placement")
struct ClipTextPlacementTests {
    private func overlay(name: String = "a.png", x: Int = 0, y: Int = 0, _ start: Double?, _ end: Double?,
                         animation: String? = nil) -> RenderEngine.ClipOverlay {
        .init(png: URL(fileURLWithPath: "/tmp/\(name)"), x: x, y: y, start: start, end: end, animation: animation)
    }

    @Test func captionPagesThatFollowOneAnotherAreOneElement() {
        let overlays = [overlay(y: 1400, 0, 0.8), overlay(y: 1400, 0.8, 1.6), overlay(y: 1400, 1.7, 2.4),
                        overlay(y: 1400, 4, 5), overlay(y: 900, 0, 1)]
        let roles = Array(repeating: ClipTextPlacement.Role(kind: .captions), count: overlays.count)
        let groups = ClipTextPlacement.grouped(overlays, roles: roles, duration: 6)
        #expect(Set(groups.map(\.members)) == [[0, 1, 2], [3], [4]])
    }

    @Test func picturesOfOneGroupMoveTogetherAndFixedOnesStandAlone() {
        let overlays = [overlay(nil, nil), overlay(nil, nil), overlay(0, 1), overlay(0, 1)]
        let roles: [ClipTextPlacement.Role] = [.fixed, .fixed, .init(kind: .overlays, group: 7), .init(kind: .overlays, group: 7)]
        let groups = ClipTextPlacement.grouped(overlays, roles: roles, duration: 6)
        #expect(groups == [.init(kind: nil, members: [0]), .init(kind: nil, members: [1]),
                           .init(kind: .overlays, members: [2, 3])])
    }

    @Test func aPictureMovingForPartOfItsTimeIsSplitAndCutsIn() {
        let parts: [TextAvoidance.Part] = [.init(start: 0, end: 2, dx: 0, dy: 0), .init(start: 2, end: 4, dx: 0, dy: -150),
                                           .init(start: 4, end: 6, dx: 0, dy: 0)]
        let pieces = ClipTextPlacement.split(overlay(y: 1400, 1, 5, animation: nil), by: parts, duration: 6)
        #expect(pieces.map { [$0.start ?? -1, $0.end ?? -1, Double($0.y)] } == [[1, 2, 1400], [2, 4, 1250], [4, 5, 1400]])
        // A whole-clip animated picture split in time loses its entrance (the renderer animates whole-clip pictures only).
        let animated = ClipTextPlacement.split(overlay(nil, nil, animation: "fade"), by: parts, duration: 6)
        #expect(animated.count == 3 && animated.allSatisfy { $0.animation == nil && $0.start != nil })
        // Moved for the whole time: one picture, still animated, still whole-clip.
        let whole = ClipTextPlacement.split(overlay(nil, nil, animation: "fade"),
                                            by: [.init(start: 0, end: 6, dx: 0, dy: -90)], duration: 6)
        #expect(whole.count == 1 && whole[0].animation == "fade" && whole[0].start == nil && whole[0].y == -90)
    }

    @Test func aCaptionOverAFaceMovesAndTheWatermarkStays() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let caption = try picture(CGSize(width: 800, height: 120), in: directory, named: "caption.png")
        let mark = try picture(CGSize(width: 1080, height: 1920), solid: CGRect(x: 900, y: 60, width: 120, height: 120),
                               in: directory, named: "mark.png")
        let overlays: [RenderEngine.ClipOverlay] = [.init(png: mark, x: 0, y: 0, start: 0, end: 6),
                                                    .init(png: caption, x: 140, y: 1400, start: 0, end: 6)]
        let request = ClipTextPlacement.Request(roles: [.fixed, .init(kind: .captions)], moving: [.captions],
                                                tolerance: 1, frame: CGRect(x: 0, y: 0, width: 1080, height: 1920))
        let face = TextAvoidance.Obstacle(rect: CGRect(x: 300, y: 1300, width: 400, height: 300), start: 0, end: 6)
        let placed = ClipTextPlacement.placed(overlays, request: request, faces: [face], duration: 6)
        #expect(placed.moved == 1)
        #expect(placed.overlays[0].y == 0)
        let moved = try #require(placed.overlays.last)
        #expect(CGFloat(moved.y) + 120 <= 1300 || CGFloat(moved.y) >= 1600)

        // Captions switched off: nothing moves.
        var off = request
        off.moving = [.overlays]
        #expect(ClipTextPlacement.placed(overlays, request: off, faces: [face], duration: 6).overlays.map(\.y) == [0, 1400])
    }

    @Test func aFaceBoxCoversTheHead() {
        let head = FaceTrackSampler.head(CGRect(x: 0.4, y: 0.5, width: 0.2, height: 0.1), in: CGSize(width: 1000, height: 2000))
        #expect(head.minY < 1000 - 200 && head.maxY > 1000)
        #expect(head.minX < 400 && head.maxX > 600)
    }

    @Test func oneStillFaceOverBackToBackSamplesIsOneObstacle() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 200)
        let faces = (0..<4).map { TextAvoidance.Obstacle(rect: rect, start: Double($0) * 0.25, end: Double($0 + 1) * 0.25) }
        #expect(FaceTrackSampler.joined(faces, step: 0.25) == [.init(rect: rect, start: 0, end: 1)])
        // A head that moves far starts a new one.
        let moved = faces + [.init(rect: rect.offsetBy(dx: 500, dy: 0), start: 1, end: 1.25)]
        #expect(FaceTrackSampler.joined(moved, step: 0.25).count == 2)
    }

    private func picture(_ size: CGSize, solid: CGRect? = nil, in directory: URL, named name: String) throws -> URL {
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        let box = solid ?? CGRect(origin: .zero, size: size)
        // CGContext's y points up: flip so `solid` reads top-down like the frame.
        context.fill(CGRect(x: box.minX, y: size.height - box.maxY, width: box.width, height: box.height))
        let image = try #require(context.makeImage())
        let url = directory.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }
}
