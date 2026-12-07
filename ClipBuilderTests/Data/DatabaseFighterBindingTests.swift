import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

struct DatabaseFighterBindingTests {
    @Test func fixesAreSavedOldestFirstAndResetPerVideo() async throws {
        let temp = try await TempDatabase()
        let a = try await temp.seedVideo(), b = try await temp.seedVideo()
        try await temp.database.saveFighterBindings(videoID: a, fixes: [
            FighterTracks.Fix(time: 20, point: CGPoint(x: 0.3, y: 0.5), key: "red"),
            FighterTracks.Fix(time: 12.5, point: CGPoint(x: 0.7, y: 0.4), key: "blue"),
        ])
        try await temp.database.saveFighterBindings(videoID: b, fixes: [
            FighterTracks.Fix(time: 1, point: CGPoint(x: 0.5, y: 0.5), key: "red"),
        ])
        let saved = try await temp.database.fetchFighterBindings(videoID: a)
        // Saved together, so in the order given; a later save comes after
        // even at an earlier moment, and wins when applied.
        #expect(saved.map(\.time) == [20, 12.5])
        #expect(saved.last?.fix == FighterTracks.Fix(time: 12.5, point: CGPoint(x: 0.7, y: 0.4), key: "blue"))
        try await Task.sleep(for: .milliseconds(5))
        try await temp.database.saveFighterBindings(videoID: a, fixes: [
            FighterTracks.Fix(time: 1, point: CGPoint(x: 0.5, y: 0.5), key: "red"),
        ])
        #expect(try await temp.database.fetchFighterBindings(videoID: a).map(\.time) == [20, 12.5, 1])
        #expect(Set(saved.map(\.key)).count == 2)
        try await temp.database.deleteFighterBindings(videoID: a)
        #expect(try await temp.database.fetchFighterBindings(videoID: a).isEmpty)
        #expect(try await temp.database.fetchFighterBindings(videoID: b).count == 1)
    }

    @Test func aFixAndItsRemovalReachATeammate() async throws {
        let first = try await TempDatabase(), second = try await TempDatabase()
        let a = try await first.seedVideo()
        _ = try await second.seedVideo()
        let b = try await second.seedVideo()
        try SQLiteConnection(path: first.path.path).execute("UPDATE videos SET hash = 'fixed-video' WHERE id = ?", [.integer(a)])
        try SQLiteConnection(path: second.path.path).execute("UPDATE videos SET hash = 'fixed-video' WHERE id = ?", [.integer(b)])
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        try await first.database.bindSync(to: scope)
        try await second.database.bindSync(to: scope)
        try await first.database.canonicalizeSyncIdentities(scope: scope)
        try await second.database.canonicalizeSyncIdentities(scope: scope)
        let table = try SyncTable.named("fighter_bindings")

        func deliver() async throws {
            let changes = try await first.database.pendingSyncChanges(scope: scope, limit: 50, table: table)
            #expect(!changes.isEmpty)
            try await first.database.acknowledgeSyncChanges(changes)
            _ = try await second.database.applySyncRows(changes.map(\.wire), scope: scope, table: table, advanceCursor: false)
        }
        try await first.database.saveFighterBindings(videoID: a, fixes: [
            FighterTracks.Fix(time: 31.2, point: CGPoint(x: 0.25, y: 0.6), key: "ulberg"),
        ])
        try await deliver()
        let arrived = try await second.database.fetchFighterBindings(videoID: b)
        #expect(arrived.map(\.fix) == [FighterTracks.Fix(time: 31.2, point: CGPoint(x: 0.25, y: 0.6), key: "ulberg")])

        try await first.database.deleteFighterBindings(videoID: a)
        try await deliver()
        #expect(try await second.database.fetchFighterBindings(videoID: b).isEmpty)
    }

    @Test func fixesFollowAMergedReassignedOrDeletedPerson() async throws {
        let temp = try await TempDatabase()
        let video = try await temp.seedVideo()
        let kept = try await temp.database.createPerson(name: "Kept")
        let duplicate = try await temp.database.createPerson(name: "Duplicate")
        let other = try await temp.database.createPerson(name: "Other")
        try await temp.database.saveFighterBindings(videoID: video, fixes: [
            FighterTracks.Fix(time: 1, point: CGPoint(x: 0.3, y: 0.5), key: duplicate.key),
            FighterTracks.Fix(time: 1, point: CGPoint(x: 0.7, y: 0.5), key: other.key),
        ])
        let snapshot = try await temp.database.mergePeople(sources: [duplicate], into: kept, renamingTo: nil)
        #expect(try await temp.database.fetchFighterBindings(videoID: video).map(\.personKey) == [kept.key, other.key])
        try await temp.database.restorePeopleMerge(snapshot)
        #expect(try await temp.database.fetchFighterBindings(videoID: video).map(\.personKey) == [duplicate.key, other.key])
        try await temp.database.reassignPerson(videoID: video, from: duplicate, to: kept)
        #expect(try await temp.database.fetchFighterBindings(videoID: video).map(\.personKey) == [kept.key, other.key])
        try await temp.database.deletePerson(other)
        #expect(try await temp.database.fetchFighterBindings(videoID: video).map(\.personKey) == [kept.key])
    }
}
