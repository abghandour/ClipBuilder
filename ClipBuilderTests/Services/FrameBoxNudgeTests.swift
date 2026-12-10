import CoreGraphics
import Testing
@testable import Clip_Builder

@Suite("FrameBoxNudge")
struct FrameBoxNudgeTests {
    /// 9:16 inside a 16:9 source.
    private let ratio = (9.0 / 16.0) * 9 / 16
    private func box(x: Double = 0.3, y: Double = 0.2, height: Double = 0.5) -> CGRect {
        CGRect(x: x, y: y, width: height * ratio, height: height)
    }
    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test("arrows move by one step, and by more with shift")
    func moves() {
        let start = box()
        #expect(close(FrameBoxNudge.left.applied(to: start, large: false, widthPerHeight: ratio).minX, 0.3 - FrameBoxNudge.step))
        #expect(close(FrameBoxNudge.right.applied(to: start, large: true, widthPerHeight: ratio).minX, 0.3 + FrameBoxNudge.largeStep))
        #expect(close(FrameBoxNudge.up.applied(to: start, large: false, widthPerHeight: ratio).minY, 0.2 - FrameBoxNudge.step))
        #expect(close(FrameBoxNudge.down.applied(to: start, large: false, widthPerHeight: ratio).minY, 0.2 + FrameBoxNudge.step))
    }

    @Test("the box stops at the frame's edges")
    func edges() {
        #expect(FrameBoxNudge.left.applied(to: box(x: 0), large: true, widthPerHeight: ratio).minX == 0)
        let right = FrameBoxNudge.right.applied(to: box(x: 1 - 0.5 * ratio), large: true, widthPerHeight: ratio)
        #expect(close(right.maxX, 1))
        #expect(close(FrameBoxNudge.down.applied(to: box(y: 0.5), large: true, widthPerHeight: ratio).maxY, 1))
    }

    @Test("resizing keeps 9:16 and the centre, within limits")
    func resize() {
        let start = box()
        let larger = FrameBoxNudge.larger.applied(to: start, large: false, widthPerHeight: ratio)
        #expect(larger.height > start.height)
        #expect(close(larger.width, larger.height * ratio))
        #expect(close(larger.midX, start.midX) && close(larger.midY, start.midY))
        #expect(close(FrameBoxNudge.larger.applied(to: box(x: 0.3, y: 0, height: 1), large: true, widthPerHeight: ratio).height, 1))
        #expect(close(FrameBoxNudge.smaller.applied(to: box(height: FrameBoxNudge.minimumHeight), large: true, widthPerHeight: ratio).height,
                      FrameBoxNudge.minimumHeight))
    }
}
