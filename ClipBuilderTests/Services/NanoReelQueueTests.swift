import Foundation
import Testing
@testable import Clip_Builder

@Suite("Nano waiting reels")
struct NanoReelQueueTests {
    private func reel(_ project: Int64, retryOf: Int64? = nil, held: Bool = false) -> NanoReelRequest {
        NanoReelRequest(projectID: project, video: Fixtures.video(), clips: [], settings: NanoSettings(), title: "Reel",
                        retryOf: retryOf, held: held)
    }

    @Test func onlyTheOpenProjectsReelsThatAreNotHeldStart() {
        let queue = [reel(2), reel(1, held: true), reel(1)]
        #expect(NanoReelQueue.next(queue, projectID: 1) == 2)
        #expect(NanoReelQueue.next(queue, projectID: 2) == 0)
        #expect(NanoReelQueue.next(queue, projectID: 3) == nil)
        #expect(!NanoReelQueue.isWaiting([reel(1, held: true)], projectID: 1))
        #expect(!NanoReelQueue.isWaiting([], projectID: 1))
    }

    @Test func aStopHoldsItsOwnProjectUntilTheUserLetsGo() {
        let stopped = NanoReelQueue.holding([reel(1), reel(2), reel(1)], projectID: 1, true)
        #expect(stopped.map(\.held) == [true, false, true])
        // Work in the other project never starts them.
        #expect(NanoReelQueue.next(stopped, projectID: 1) == nil && NanoReelQueue.next(stopped, projectID: 2) == 1)
        #expect(NanoReelQueue.holding(stopped, projectID: 1, false).allSatisfy { !$0.held })
    }

    @Test func aHeldRetryOffersTryAgain() {
        #expect(NanoReelQueue.isRetrying(7, running: reel(1, retryOf: 7), queue: []))
        #expect(NanoReelQueue.isRetrying(7, running: nil, queue: [reel(1, retryOf: 7)]))
        #expect(!NanoReelQueue.isRetrying(7, running: reel(2), queue: [reel(1, retryOf: 7, held: true)]))
        #expect(!NanoReelQueue.isRetrying(7, running: reel(1), queue: [reel(1, retryOf: 8)]))
    }
}
