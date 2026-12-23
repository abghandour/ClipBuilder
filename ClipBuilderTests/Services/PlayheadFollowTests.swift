import Testing
@testable import Clip_Builder

@Suite("Timeline follows playback")
struct PlayheadFollowTests {
    private func step(_ from: Double, _ to: Double, at offset: Double = 0) -> Double? {
        PlayheadFollow.offset(from: from, to: to, scale: 50, visible: offset, width: 500)
    }

    @Test("the page turns only when playback crosses the right edge")
    func pages() {
        #expect(step(5, 5.03) == nil)
        #expect(step(9.99, 10.02).map { abs($0 - 461) < 0.01 } == true)
        // The next page: nothing more until its own edge.
        #expect(step(10.02, 10.05, at: 461) == nil)
    }

    @Test("a scrub, a jump back, or a view scrolled elsewhere is left alone")
    func leavesTheUserAlone() {
        #expect(step(9, 12) == nil)
        #expect(step(10.02, 9.9) == nil)
        #expect(step(30, 30.03) == nil)
        #expect(step(2, 2.03, at: 2000) == nil)
    }

    @Test("starting to play shows a playhead that is out of view")
    func start() {
        #expect(PlayheadFollow.start(at: 4, scale: 50, visible: 0, width: 500) == nil)
        #expect(PlayheadFollow.start(at: 40, scale: 50, visible: 0, width: 500) == 1960)
        #expect(PlayheadFollow.start(at: 0, scale: 50, visible: 900, width: 500) == 0)
    }
}
