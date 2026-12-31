import Foundation
import Testing
@testable import Clip_Builder

struct SyncDubTakeTests {
    private func seed(_ temp: TempDatabase, videoID: Int64) async throws -> DubTake {
        let source = DubTakeSource(videoID: videoID, transcriptionKey: "shared-transcript", rowStart: 0,
            rowEnd: 4, language: "en", text: "Shared speech")
        let settings = ElevenLabsSettings()
        let key = DubTake.key(videoHash: "shared-video", source: source, voice: "elevenlabs:clone", settings: settings)
        let take = DubTake(id: key, source: source, speakerKey: "host", text: source.text, voice: "elevenlabs:clone",
            model: settings.model, settingsHash: DubTake.settingsHash(settings), audioFile: key + ".caf",
            alignment: nil, edited: true, driveFileID: "shared-caf")
        try await temp.database.upsertDubTake(take)
        let line = DubLine(clipUID: UUID(), speakerKey: "guest", voice: take.voice, text: take.text,
            sourceStart: 0, sourceEnd: 4, start: 0, duration: 4, takeSource: source,
            takeID: take.id, plannedText: take.text, plannedSpeaker: "host")
        try await temp.database.rememberDubReview([line])
        return take
    }

    @Test func projectionsFollowTranscriptsAndHaveValidColumnsAndReferences() async throws {
        let temp = try await TempDatabase()
        let raw = try SQLiteConnection(path: temp.path.path)
        let names = SyncTable.all.map(\.name)
        let transcripts = try #require(names.firstIndex(of: "transcripts"))
        #expect(Array(names[(transcripts + 1)...(transcripts + 2)]) == ["dub_takes", "dub_speaker_overrides"])
        for name in ["dub_takes", "dub_speaker_overrides"] {
            let table = try SyncTable.named(name)
            #expect(table.references == ["video_id": "videos"])
            #expect(table.integers.contains("video_id"))
            #expect(table.reals == ["row_start", "row_end"])
            #expect(try raw.columnNames(of: name).isSuperset(of: Set(table.columns + ["sync_id"])))
        }
        #expect(try SyncTable.named("dub_takes").naturalKey == ["id"])
        #expect(try SyncTable.named("dub_speaker_overrides").naturalKey ==
            ["video_id", "transcription_key", "row_start", "row_end", "language"])
    }

    @Test func twoMacsConvergeAndVideoRemovalPropagatesTakeAndSpeakerTombstones() async throws {
        let first = try await TempDatabase(), second = try await TempDatabase()
        let a = try await first.seedVideo()
        _ = try await second.seedVideo()
        let b = try await second.seedVideo()
        let rawA = try SQLiteConnection(path: first.path.path), rawB = try SQLiteConnection(path: second.path.path)
        try rawA.execute("UPDATE videos SET hash = 'shared-video' WHERE id = ?", [.integer(a)])
        try rawB.execute("UPDATE videos SET hash = 'shared-video' WHERE id = ?", [.integer(b)])
        let takeA = try await seed(first, videoID: a), takeB = try await seed(second, videoID: b)
        #expect(a != b && takeA.id == takeB.id)
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        try await first.database.bindSync(to: scope)
        try await second.database.bindSync(to: scope)
        try await first.database.canonicalizeSyncIdentities(scope: scope)
        try await second.database.canonicalizeSyncIdentities(scope: scope)
        let folder = await second.database.dubTakesDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = folder.appendingPathComponent(takeB.audioFile)
        try Data("paid audio".utf8).write(to: audio)
        for name in ["dub_takes", "dub_speaker_overrides"] {
            let table = try SyncTable.named(name)
            let aa = try await first.database.pendingSyncChanges(scope: scope, limit: 10, table: table)
            let bb = try await second.database.pendingSyncChanges(scope: scope, limit: 10, table: table)
            let left = try #require(aa.first), right = try #require(bb.first)
            #expect(left.syncID == right.syncID)
            #expect(left.wire["video_id"] == right.wire["video_id"])
            if name == "dub_takes" {
                #expect(left.wire["id"]?.string == takeA.id)
                #expect(left.wire["drive_file_id"]?.string == "shared-caf")
            }
            try await first.database.acknowledgeSyncChanges(aa)
            try await second.database.acknowledgeSyncChanges(bb)
            _ = try await second.database.applySyncRows([left.wire], scope: scope, table: table, advanceCursor: false)
        }
        try await first.database.deleteVideos([a])
        for name in ["dub_takes", "dub_speaker_overrides"] {
            let table = try SyncTable.named(name)
            let changes = try await first.database.pendingSyncChanges(scope: scope, limit: 10, table: table)
            let deleted = try #require(changes.first)
            #expect(SyncMapping.isDeleted(deleted.wire))
            _ = try await second.database.applySyncRows([deleted.wire], scope: scope, table: table, advanceCursor: false)
        }
        #expect(try await second.database.fetchDubTakes(videoID: b).isEmpty)
        #expect(try await second.database.dubSpeakerOverride(takeB.source) == nil)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    @Test func version48AddsDriveColumnAndSeedsExistingBoundTakes() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        _ = try await seed(temp, videoID: id)
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        try await temp.database.bindSync(to: scope)
        let raw = try SQLiteConnection(path: temp.path.path)
        for table in ["dub_takes", "dub_speaker_overrides"] {
            for suffix in ["identity", "insert", "update", "delete"] {
                try raw.execute("DROP TRIGGER \(table)_sync_\(suffix)")
            }
            try raw.execute("DROP INDEX \(table)_sync_id")
            try raw.execute("ALTER TABLE \(table) DROP COLUMN sync_id")
            try raw.execute("DELETE FROM sync_outbox WHERE \"table\" = ?", [.text(table)])
            try raw.execute("DELETE FROM sync_seed_progress WHERE \"table\" = ?", [.text(table)])
        }
        try raw.execute("ALTER TABLE dub_takes DROP COLUMN drive_file_id")
        try raw.execute("PRAGMA user_version = 48")
        let path = temp.path
        let upgraded = try await Task.detached { try Database(path: path) }.value
        #expect(try raw.query("PRAGMA user_version").first?["user_version"]?.intValue == Database.schemaVersion)
        #expect(try raw.columnNames(of: "dub_takes").contains("drive_file_id"))
        #expect(try await upgraded.fetchDubTakes(videoID: id).count == 1)
        for name in ["dub_takes", "dub_speaker_overrides"] {
            #expect(try !raw.query("SELECT 1 FROM sync_seed_progress WHERE \"table\" = ?", [.text(name)]).isEmpty)
        }
        try await upgraded.bindSync(to: scope)
        for name in ["dub_takes", "dub_speaker_overrides"] {
            let changes = try await upgraded.pendingSyncChanges(scope: scope, limit: 10, table: SyncTable.named(name))
            #expect(changes.count == 1)
        }
    }
    /// A take with its audio in `temp`'s dub-takes folder; `audioFile`
    /// shares another take's file.
    private func localTake(_ temp: TempDatabase, videoID: Int64, language: String, start: Double,
                           audioFile: String? = nil) async throws -> DubTake {
        let source = DubTakeSource(videoID: videoID, transcriptionKey: "k", rowStart: start, rowEnd: start + 2,
                                   language: language, text: "Line \(start)")
        let settings = ElevenLabsSettings()
        let id = DubTake.key(videoHash: "shared-video", source: source, voice: "elevenlabs:v", settings: settings)
        let take = DubTake(id: id, source: source, speakerKey: "host", text: source.text, voice: "elevenlabs:v",
                           model: settings.model, settingsHash: DubTake.settingsHash(settings),
                           audioFile: audioFile ?? id + ".caf", alignment: nil, edited: false)
        try await temp.database.upsertDubTake(take)
        try await writeAudio(temp, take.audioFile)
        return take
    }

    private func writeAudio(_ temp: TempDatabase, _ file: String) async throws {
        let folder = await temp.database.dubTakesDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(file)
        if !FileManager.default.fileExists(atPath: url.path) { try Data("paid audio".utf8).write(to: url) }
    }

    private func audioExists(_ temp: TempDatabase, _ file: String) async -> Bool {
        let folder = await temp.database.dubTakesDirectory
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path)
    }

    private func takeIDs(_ temp: TempDatabase) throws -> Set<String> {
        Set(try SQLiteConnection(path: temp.path.path).query("SELECT id FROM dub_takes").compactMap { $0["id"]?.stringValue })
    }

    /// Review 13 #1, two Macs through SyncEngine. Mac A's same-language
    /// pass removes its own copies only; Mac B, whose saved timeline plays
    /// one of them, keeps every row and file. A delete that does reach B
    /// (an older build's) removes the rows, and an audio file goes once no
    /// row left names it.
    @Test func sameLanguageTakeCleanupStaysOnItsMacAndATombstoneRemovesUnnamedAudio() async throws {
        let a = try await TempDatabase(), b = try await TempDatabase(), c = try await TempDatabase()
        let server = StubSyncServer(), scope = SyncScope(teamID: UUID(), profileID: UUID())
        func sync(_ mac: TempDatabase) async throws {
            try await SyncEngine(database: mac.database, client: server.client(), scope: scope).sync()
        }
        let videoA = try await a.seedVideo()
        try await a.database.replaceTranscripts(videoID: videoA, transcriptionKey: "k", language: "pt", isTranslation: false,
            segments: [.init(start: 0, end: 2, text: "Um", words: nil), .init(start: 2, end: 4, text: "Dois", words: nil),
                       .init(start: 4, end: 6, text: "Três", words: nil)], provider: "apple", model: "m")
        try await sync(a)
        try await sync(b)
        let rawB = try SQLiteConnection(path: b.path.path)
        let videoB = try #require(try rawB.query("SELECT id FROM videos").first?["id"]?.intValue)

        // B dubbed into pt-BR before 2026-12-15 and saved a timeline with T.
        let used = try await localTake(b, videoID: videoB, language: "pt-BR", start: 0)
        let shared = try await localTake(b, videoID: videoB, language: "pt-BR", start: 2)
        let alone = try await localTake(b, videoID: videoB, language: "pt-BR", start: 4)
        let english = try await localTake(b, videoID: videoB, language: "en", start: 2, audioFile: shared.audioFile)
        let project = try await b.database.createProject(profileName: "Test", name: "Dubbed")
        let clip = Fixtures.timelineClip(sceneID: nil, duration: 2)
        var document = Fixtures.timelineDocument(clips: [clip])
        document.dubLines = [DubLine(clipUID: clip.uid, speakerKey: "host", voice: used.voice, text: used.text,
                                     sourceStart: 0, sourceEnd: 2, start: 0, duration: 2, takeSource: used.source, takeID: used.id)]
        _ = try await b.database.createTimeline(projectID: project, name: "Dubbed",
                                                documentJSON: String(decoding: try JSONEncoder().encode(document), as: UTF8.self))
        try await sync(b)
        try await sync(a)
        let all: Set<String> = [used.id, shared.id, alone.id, english.id]
        #expect(try takeIDs(a) == all)
        for take in [used, shared, alone] { try await writeAudio(a, take.audioFile) }

        // A has no timeline with them: its pass removes its copies only.
        let removed = try await a.database.removeSameLanguageDubTakes()
        #expect(removed.map(\.takes) == [3])
        #expect(try takeIDs(a) == [english.id])
        let rawA = try SQLiteConnection(path: a.path.path)
        #expect(try rawA.query("SELECT 1 FROM sync_outbox WHERE \"table\" LIKE 'dub_%'").isEmpty)
        try await sync(a)
        try await sync(b)
        #expect(await server.allRows(table: "dub_takes").allSatisfy { !SyncMapping.isDeleted($0) })
        #expect(try takeIDs(b) == all)
        for take in [used, shared, alone] { #expect(await audioExists(b, take.audioFile)) }

        // A Mac that sends the deletes (a build without this fix).
        try await sync(c)
        let rawC = try SQLiteConnection(path: c.path.path)
        try rawC.execute("DELETE FROM dub_takes WHERE id IN (?, ?, ?)", [.text(used.id), .text(shared.id), .text(alone.id)])
        try await sync(c)
        try await sync(b)
        // No exception for a take B's saved timeline plays (user decision 2026-12-16).
        #expect(try takeIDs(b) == [english.id])
        #expect(await !audioExists(b, used.audioFile))
        #expect(await audioExists(b, shared.audioFile), "another take on B still names it")
        #expect(await !audioExists(b, alone.audioFile))

        // Review14 #1: a teammate re-records a line in place (same id and
        // file name, new wording). B's old bytes go, so the new audio is
        // fetched instead of playing the old one under the new timing.
        try rawC.execute("UPDATE dub_takes SET text = 'New wording', alignment_json = NULL WHERE id = ?", [.text(english.id)])
        try await sync(c)
        try await sync(b)
        #expect(try SQLiteConnection(path: b.path.path).query("SELECT text FROM dub_takes WHERE id = ?",
                                                               [.text(english.id)]).first?["text"]?.stringValue == "New wording")
        #expect(await !audioExists(b, english.audioFile))
        // The voice B had keeps a copy of its own: going back to its words is free.
        let kept = try await b.database.fetchDubTakeVersions(videoID: videoB)
        #expect(kept.map(\.text) == [english.text] && kept.map(\.id) == [english.id])
        #expect(await audioExists(b, try #require(kept.first?.audioFile)))
        // The take deleted by a teammate takes its copies along.
        try rawC.execute("DELETE FROM dub_takes WHERE id = ?", [.text(english.id)])
        try await sync(c)
        try await sync(b)
        #expect(try await b.database.fetchDubTakeVersions(videoID: videoB).isEmpty)
        #expect(await !audioExists(b, try #require(kept.first?.audioFile)))
    }
}
