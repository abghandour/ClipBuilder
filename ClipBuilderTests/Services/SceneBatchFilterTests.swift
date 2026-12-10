import Foundation
import Testing
@testable import Clip_Builder

struct SceneBatchFilterTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 24 * 60 * 60) }

    private var runs: [SceneBatchFilter.Run] {
        [
            .init(id: 1, analyzedAt: daysAgo(0.5), videoID: 10, isActive: true),
            .init(id: 2, analyzedAt: daysAgo(2.9), videoID: 10),
            .init(id: 3, analyzedAt: daysAgo(3.1), videoID: 20, isActive: true),
            .init(id: 4, analyzedAt: nil, videoID: 20),
            .init(id: 5, analyzedAt: daysAgo(10), videoID: 30, isActive: true),
        ]
    }

    @Test func recentCoversTheLastThreeDays() {
        let ids = SceneBatchFilter.runIDs(for: [SceneBatchFilter.recent.id], runs: runs, now: now)
        #expect(ids == [1, 2])
    }

    @Test func videoScopeIsThatVideosActiveBatch() {
        let scope = SceneBatchFilter.videoScopeID(20)
        #expect(SceneBatchFilter.videoID(fromScope: scope) == 20)
        #expect(SceneBatchFilter.runIDs(for: [scope], runs: runs, now: now) == [3])
    }

    @Test func scopesAndPickedBatchesCombineAsAUnion() {
        let selection: Set<Int64> = [SceneBatchFilter.videoScopeID(30), 4]
        #expect(SceneBatchFilter.runIDs(for: selection, runs: runs, now: now) == [4, 5])
    }

    @Test func scenesOfVideosWithoutABatchShowByDefault() {
        let key = SceneBatchFilter.key(runID: nil, videoID: 40)
        #expect(SceneBatchFilter.key(runID: 4, videoID: 40) == 4)
        #expect(SceneBatchFilter.batchlessKeys(for: [], videoIDs: [40, 50])
            == [key, SceneBatchFilter.videoScopeID(50)])
        #expect(SceneBatchFilter.batchlessKeys(for: [key], videoIDs: [40, 50]) == [key])
        #expect(SceneBatchFilter.batchlessKeys(for: [SceneBatchFilter.recent.id, 4], videoIDs: [40]).isEmpty)
    }

    @Test func pruningDropsWhatIsGone() {
        let gone = SceneBatchFilter.videoScopeID(99), kept = SceneBatchFilter.videoScopeID(10)
        let selection: Set<Int64> = [SceneBatchFilter.recent.id, 1, 42, gone, kept, -1, -5]
        #expect(SceneBatchFilter.pruned(selection, runIDs: [1], videoIDs: [10])
            == [SceneBatchFilter.recent.id, 1, kept])
    }

    @Test func retiredColumnIDsMatchNothing() {
        // -1 was "All batches", -3…-9 the per-type rows of the old batch column.
        for id: Int64 in [-1, -3, -4, -5, -6, -7, -8, -9] {
            #expect(!SceneBatchFilter.isScope(id))
            #expect(SceneBatchFilter.runIDs(for: [id], runs: runs, now: now).isEmpty)
        }
        #expect(SceneBatchFilter.isScope(SceneBatchFilter.recent.id))
        #expect(SceneBatchFilter.isScope(SceneBatchFilter.videoScopeID(1)))
        #expect(SceneBatchFilter.videoID(fromScope: SceneBatchFilter.videoScopeBase) == nil)
    }
}
