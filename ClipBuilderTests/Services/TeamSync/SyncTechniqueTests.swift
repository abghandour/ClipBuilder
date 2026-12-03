import Foundation
import Testing
@testable import Clip_Builder

struct SyncTechniqueTests {
    @Test func anAnalysisItsEditsAndItsRemovalReachATeammate() async throws {
        let first = try await TempDatabase(), second = try await TempDatabase()
        let a = try await first.seedVideo()
        _ = try await second.seedVideo()
        let b = try await second.seedVideo()
        try SQLiteConnection(path: first.path.path).execute("UPDATE videos SET hash = 'technique-video' WHERE id = ?", [.integer(a)])
        try SQLiteConnection(path: second.path.path).execute("UPDATE videos SET hash = 'technique-video' WHERE id = ?", [.integer(b)])
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        try await first.database.bindSync(to: scope)
        try await second.database.bindSync(to: scope)
        try await first.database.canonicalizeSyncIdentities(scope: scope)
        try await second.database.canonicalizeSyncIdentities(scope: scope)
        let table = try SyncTable.named("technique_analyses")
        let video = try #require(try await first.database.video(id: a))
        let items = [DatabaseTechniqueTests.item(0, time: 12), DatabaseTechniqueTests.item(1, time: 18)]
        let record = try await first.database.saveTechniqueAnalysis(
            DatabaseTechniqueTests.review(video, range: 10...20, focus: "red", items: items))

        func deliver() async throws {
            let changes = try await first.database.pendingSyncChanges(scope: scope, limit: 50, table: table)
            #expect(!changes.isEmpty)
            try await first.database.acknowledgeSyncChanges(changes)
            _ = try await second.database.applySyncRows(changes.map(\.wire), scope: scope, table: table, advanceCursor: false)
        }
        try await deliver()
        var arrived = try await second.database.fetchTechniqueAnalyses(videoID: b)
        #expect(arrived.count == 1)
        #expect(arrived.first?.key == record.key && arrived.first?.stored == record.stored)
        #expect(arrived.first?.range == 10...20 && arrived.first?.depth == .brief && arrived.first?.focusKey == "red")
        #expect(arrived.first?.model == "claude-sonnet-5-5")

        let edited = [DatabaseTechniqueTests.item(0, time: 12, line: "He slips outside")]
        try await first.database.updateTechniqueAnalysis(id: record.id, items: edited)
        try await deliver()
        arrived = try await second.database.fetchTechniqueAnalyses(videoID: b)
        #expect(arrived.count == 1 && arrived.first?.stored.items == edited)

        try await first.database.deleteTechniqueAnalysis(id: record.id)
        try await deliver()
        #expect(try await second.database.fetchTechniqueAnalyses(videoID: b).isEmpty)
        #expect(try await second.database.pendingSyncChanges(scope: scope, limit: 50, table: table).isEmpty)
    }

    @Test func aDrawingItsEditAndItsRemovalReachATeammate() async throws {
        let first = try await TempDatabase(), second = try await TempDatabase()
        let a = try await first.seedVideo()
        _ = try await second.seedVideo()
        let b = try await second.seedVideo()
        try SQLiteConnection(path: first.path.path).execute("UPDATE videos SET hash = 'drawing-video' WHERE id = ?", [.integer(a)])
        try SQLiteConnection(path: second.path.path).execute("UPDATE videos SET hash = 'drawing-video' WHERE id = ?", [.integer(b)])
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        try await first.database.bindSync(to: scope)
        try await second.database.bindSync(to: scope)
        try await first.database.canonicalizeSyncIdentities(scope: scope)
        try await second.database.canonicalizeSyncIdentities(scope: scope)
        let table = try SyncTable.named("telestrations")
        func deliver() async throws {
            let changes = try await first.database.pendingSyncChanges(scope: scope, limit: 50, table: table)
            #expect(!changes.isEmpty)
            try await first.database.acknowledgeSyncChanges(changes)
            _ = try await second.database.applySyncRows(changes.map(\.wire), scope: scope, table: table, advanceCursor: false)
        }
        var record = try await first.database.saveTelestration(
            TelestrationRecord(videoID: a, drawing: DatabaseTechniqueTests.item(0, time: 12).drawing))
        // A drawing the teammate made at the same moment is theirs and stays.
        try await second.database.saveTelestration(
            TelestrationRecord(videoID: b, drawing: DatabaseTechniqueTests.item(1, time: 12).drawing))
        try await deliver()
        var arrived = try await second.database.fetchTelestrations(videoID: b)
        #expect(arrived.count == 2 && arrived.contains { $0.drawing == record.drawing })

        record.drawing = DatabaseTechniqueTests.item(0, time: 14, line: "He slips outside").drawing
        try await first.database.saveTelestration(record)
        try await deliver()
        arrived = try await second.database.fetchTelestrations(videoID: b)
        #expect(arrived.count == 2 && arrived.contains { $0.drawing == record.drawing && $0.drawing.time == 14 })

        try await first.database.deleteTelestration(id: record.id)
        try await deliver()
        arrived = try await second.database.fetchTelestrations(videoID: b)
        #expect(arrived.count == 1 && arrived.first?.drawing.time == 12)
    }

    @Test func aVoiceTakeItsDriveFileAndItsRemovalReachATeammate() async throws {
        let first = try await TempDatabase(), second = try await TempDatabase()
        let a = try await first.seedVideo()
        _ = try await second.seedVideo()
        let b = try await second.seedVideo()
        let firstRaw = try SQLiteConnection(path: first.path.path), secondRaw = try SQLiteConnection(path: second.path.path)
        try await first.database.ensureDefaultProject(profileName: "Brand", legacyTimelineJSON: nil)
        try await second.database.ensureDefaultProject(profileName: "Brand", legacyTimelineJSON: nil)
        try firstRaw.execute("UPDATE videos SET hash = 'voice-video' WHERE id = ?", [.integer(a)])
        try secondRaw.execute("UPDATE videos SET hash = 'voice-video' WHERE id = ?", [.integer(b)])
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        try await first.database.bindSync(to: scope)
        try await second.database.bindSync(to: scope)
        try await first.database.canonicalizeSyncIdentities(scope: scope)
        try await second.database.canonicalizeSyncIdentities(scope: scope)
        let homeA = try #require(try firstRaw.query("SELECT id FROM projects WHERE is_home = 1").first?["id"]?.intValue)
        let homeB = try #require(try secondRaw.query("SELECT id FROM projects WHERE is_home = 1").first?["id"]?.intValue)
        let table = try SyncTable.named("voice_takes")
        #expect(try firstRaw.columnNames(of: table.name) == Set(table.columns + ["sync_id"]))
        func deliver() async throws {
            let changes = try await first.database.pendingSyncChanges(scope: scope, limit: 50, table: table)
            #expect(!changes.isEmpty)
            try await first.database.acknowledgeSyncChanges(changes)
            _ = try await second.database.applySyncRows(changes.map(\.wire), scope: scope, table: table, advanceCursor: false)
        }
        let drawing = DatabaseTechniqueTests.item(0, time: 12).drawing
        let plan = TelestrationVoice.plan(drawing, spoken: [.init(file: "said.caf", duration: 2)], projectID: homeA,
                                          videoID: a, language: "en")
        let take = try #require(plan.takes.first)
        try await first.database.saveVoiceTake(take)
        try await deliver()
        var arrived = try await second.database.fetchVoiceTakes(projectID: homeB, videoIDs: [b])
        #expect(arrived.count == 1)
        #expect(arrived.first?.id == take.id && arrived.first?.file == "said.caf" && arrived.first?.text == take.text)
        #expect(arrived.first?.holdOffset == take.holdOffset && arrived.first?.words == take.words && arrived.first?.state == .done)
        #expect(arrived.first.map { TelestrationVoice.belongs($0, videoID: b, time: 12) } == true)

        // The audio's Drive file follows once the upload has finished, and a
        // stale copy of the row saved afterwards does not clear it.
        try await first.database.setVoiceTakeDriveFile("drive-1", id: take.id, audioFile: "said.caf")
        try await first.database.saveVoiceTake(take)
        #expect(try await first.database.fetchVoiceTake(id: take.id)?.driveFileID == "drive-1")
        try await deliver()
        arrived = try await second.database.fetchVoiceTakes(projectID: homeB, videoIDs: [b])
        #expect(arrived.count == 1 && arrived.first?.driveFileID == "drive-1")

        #expect(try await first.database.deleteVoiceTake(id: take.id))
        try await deliver()
        #expect(try await second.database.fetchVoiceTakes(projectID: homeB, videoIDs: [b]).isEmpty)
    }

    @Test func onlyANameInsideTheTakesFolderIsFetched() {
        #expect(VoiceTakeDrive.isLeaf("3f2a.caf"))
        #expect(!VoiceTakeDrive.isLeaf("../3f2a.caf") && !VoiceTakeDrive.isLeaf("a/b.caf"))
        #expect(!VoiceTakeDrive.isLeaf("") && !VoiceTakeDrive.isLeaf("..") && !VoiceTakeDrive.isLeaf(".hidden"))
    }
}
