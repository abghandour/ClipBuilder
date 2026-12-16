import Foundation
import Testing
@testable import Clip_Builder

struct SameLanguageDubTakeCleanupTests {
    private func original(_ temp: TempDatabase, videoID: Int64, language: String) async throws {
        try await temp.database.replaceTranscripts(videoID: videoID, transcriptionKey: "k", language: language,
            isTranslation: false, segments: [.init(start: 0, end: 2, text: "One", words: nil),
                                             .init(start: 2, end: 4, text: "Two", words: nil)],
            provider: "apple", model: "m")
    }

    /// A take with its audio file in the profile's dub-takes folder.
    private func take(_ temp: TempDatabase, videoID: Int64, language: String, start: Double,
                      key: String = "k") async throws -> DubTake {
        let source = DubTakeSource(videoID: videoID, transcriptionKey: key, rowStart: start, rowEnd: start + 2,
                                   language: language, text: "Line \(start)")
        let settings = ElevenLabsSettings()
        let id = DubTake.key(videoHash: "hash-\(videoID)", source: source, voice: "elevenlabs:v", settings: settings)
        let take = DubTake(id: id, source: source, speakerKey: "host", text: source.text, voice: "elevenlabs:v",
                           model: settings.model, settingsHash: DubTake.settingsHash(settings), audioFile: id + ".caf",
                           alignment: nil, edited: false)
        try await temp.database.upsertDubTake(take)
        let folder = await temp.database.dubTakesDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: folder.appendingPathComponent(take.audioFile))
        return take
    }

    private func override(_ raw: SQLiteConnection, videoID: Int64, language: String) throws {
        try raw.execute("""
            INSERT INTO dub_speaker_overrides (video_id, transcription_key, row_start, row_end, language, speaker_key, updated_at)
            VALUES (?, 'k', 0, 2, ?, 'guest', 'now')
            """, [.integer(videoID), .text(language)])
    }

    private func audioExists(_ temp: TempDatabase, _ take: DubTake) async -> Bool {
        let folder = await temp.database.dubTakesDirectory
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(take.audioFile).path)
    }

    @Test func removesPortugueseVariantTakesOfAPortugueseVideoAndKeepsEnglish() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        try await original(temp, videoID: id, language: "pt")
        let same = try await take(temp, videoID: id, language: "pt-BR", start: 0)
        let english = try await take(temp, videoID: id, language: "en-US", start: 0)
        let raw = try SQLiteConnection(path: temp.path.path)
        try override(raw, videoID: id, language: "pt-BR")
        try override(raw, videoID: id, language: "en-US")
        try raw.execute("INSERT INTO sync_binding VALUES (1, ?, ?)", [.text(UUID().uuidString), .text(UUID().uuidString)])
        try raw.execute("DELETE FROM sync_outbox")

        let removed = try await temp.database.removeSameLanguageDubTakes()
        #expect(removed == [.init(videoID: id, filename: "fixture.mp4", language: "pt-BR", spoken: "pt",
                                  takes: 1, keptReferenced: 0, speakerOverrides: 1, filesRemoved: 1)])
        #expect(try await temp.database.fetchDubTakes(videoID: id).map(\.id) == [english.id])
        #expect(await !audioExists(temp, same))
        #expect(await audioExists(temp, english))
        #expect(try raw.query("SELECT language FROM dub_speaker_overrides").compactMap { $0["language"]?.stringValue } == ["en-US"])
        // Local to this Mac (review13 #1): no tombstone for the take or the
        // speaker choice, so a teammate's timelines keep theirs.
        #expect(try raw.query("SELECT 1 FROM sync_outbox").isEmpty)
        #expect(try raw.query("SELECT suspended FROM sync_control").first?["suspended"]?.intValue == 0)
        #expect(try await temp.database.removeSameLanguageDubTakes().isEmpty)
    }

    @Test func aTakeASavedTimelineStillPlaysIsKept() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        try await original(temp, videoID: id, language: "en")
        let used = try await take(temp, videoID: id, language: "en-US", start: 0)
        let open = try await take(temp, videoID: id, language: "en-US", start: 2)
        let unused = try await take(temp, videoID: id, language: "EN_gb", start: 4)
        let raw = try SQLiteConnection(path: temp.path.path)
        try override(raw, videoID: id, language: "en-US")
        let project = try await temp.database.createProject(profileName: "Test", name: "Dubbed")
        let clip = Fixtures.timelineClip(sceneID: nil, duration: 4)
        var document = Fixtures.timelineDocument(clips: [clip])
        document.dubLines = [DubLine(clipUID: clip.uid, speakerKey: "host", voice: used.voice, text: used.text,
                                     sourceStart: 0, sourceEnd: 2, start: 0, duration: 2, takeSource: used.source,
                                     takeID: used.id)]
        let json = String(decoding: try JSONEncoder().encode(document), as: UTF8.self)
        _ = try await temp.database.createTimeline(projectID: project, name: "Timeline", documentJSON: json)

        let removed = try await temp.database.removeSameLanguageDubTakes(keepingTakeIDs: [open.id])
        let enUS = try #require(removed.first { $0.language == "en-US" })
        #expect(enUS.takes == 0 && enUS.keptReferenced == 2 && enUS.speakerOverrides == 0)
        let enGB = try #require(removed.first { $0.language == "EN_gb" })
        #expect(enGB.takes == 1 && enGB.filesRemoved == 1)
        #expect(Set(try await temp.database.fetchDubTakes(videoID: id).map(\.id)) == [used.id, open.id])
        #expect(await audioExists(temp, used))
        #expect(await audioExists(temp, open))
        #expect(await !audioExists(temp, unused))
        // The kept takes keep the speaker their review chose.
        #expect(try raw.query("SELECT 1 FROM dub_speaker_overrides").count == 1)
    }

    @Test func anAudioFileAnotherTakeStillNamesStays() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        try await original(temp, videoID: id, language: "pt")
        let same = try await take(temp, videoID: id, language: "pt-BR", start: 0)
        let english = try await take(temp, videoID: id, language: "en", start: 0)
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("UPDATE dub_takes SET audio_file = ? WHERE id = ?", [.text(same.audioFile), .text(english.id)])
        let removed = try await temp.database.removeSameLanguageDubTakes()
        #expect(removed.first?.takes == 1 && removed.first?.filesRemoved == 0)
        #expect(await audioExists(temp, same))
    }
    /// Review 13 #1: a take queued for upload when the pass deletes it
    /// sends nothing, neither the upload nor a tombstone.
    @Test func aWaitingUploadOfARemovedTakeIsDroppedNotSentAsATombstone() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        try await temp.database.bindSync(to: SyncScope(teamID: UUID(), profileID: UUID()))
        try await original(temp, videoID: id, language: "pt")
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("DELETE FROM sync_outbox")
        let same = try await take(temp, videoID: id, language: "pt-BR", start: 0)
        let english = try await take(temp, videoID: id, language: "en", start: 0)
        try override(raw, videoID: id, language: "pt-BR")
        let queued = { (table: String) in
            try raw.query("SELECT 1 FROM sync_outbox WHERE \"table\" = ?", [.text(table)]).count
        }
        #expect(try queued("dub_takes") == 2 && queued("dub_speaker_overrides") == 1)

        let removed = try await temp.database.removeSameLanguageDubTakes()
        #expect(removed.first?.takes == 1 && removed.first?.speakerOverrides == 1)
        let left = try raw.query("SELECT sync_id FROM sync_outbox WHERE \"table\" = 'dub_takes'").compactMap { $0["sync_id"]?.stringValue }
        let englishSyncID = try raw.query("SELECT sync_id FROM dub_takes WHERE id = ?", [.text(english.id)]).first?["sync_id"]?.stringValue
        #expect(left == [englishSyncID].compactMap { $0 })
        #expect(try queued("dub_speaker_overrides") == 0)
        let scope = try #require(try await temp.database.syncScope())
        let pending = try await temp.database.pendingSyncChanges(scope: scope, limit: 10, table: SyncTable.named("dub_takes"))
        #expect(pending.allSatisfy { !SyncMapping.isDeleted($0.wire) })
        #expect(await !audioExists(temp, same))
    }

    /// Review 13 #9: a take of a legacy set with no key ('' in dub_takes)
    /// reads that set's spoken language, not the video's.
    @Test func aTakeOfASetWithNoKeyReadsThatSetsLanguage() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("""
            INSERT INTO transcripts (video_id, language, is_translation, start_time, end_time, text, transcription_key)
            VALUES (?, 'pt', 0, 0, 2, 'Um', NULL)
            """, [.integer(id)])
        try raw.execute("UPDATE videos SET language = 'en' WHERE id = ?", [.integer(id)])
        let same = try await take(temp, videoID: id, language: "pt-BR", start: 0, key: "")
        let removed = try await temp.database.removeSameLanguageDubTakes()
        #expect(removed.map(\.spoken) == ["pt"])
        #expect(removed.first?.takes == 1)
        #expect(await !audioExists(temp, same))
    }

    /// Review 13 #1: a generated video's timeline can be reopened in the
    /// Builder, so the takes it plays stay.
    @Test func aTakeAGeneratedVideosTimelinePlaysIsKept() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        try await original(temp, videoID: id, language: "en")
        let used = try await take(temp, videoID: id, language: "en-US", start: 0)
        let raw = try SQLiteConnection(path: temp.path.path)
        let clip = Fixtures.timelineClip(sceneID: nil, duration: 2)
        var document = Fixtures.timelineDocument(clips: [clip])
        document.dubLines = [DubLine(clipUID: clip.uid, speakerKey: "host", voice: used.voice, text: used.text,
                                     sourceStart: 0, sourceEnd: 2, start: 0, duration: 2, takeSource: used.source,
                                     takeID: used.id)]
        let json = String(decoding: try JSONEncoder().encode(document), as: UTF8.self)
        try raw.execute("INSERT INTO generated_videos (path, timeline_json) VALUES ('/private/tmp/out.mp4', ?)", [.text(json)])
        let removed = try await temp.database.removeSameLanguageDubTakes()
        #expect(removed.first?.takes == 0 && removed.first?.keptReferenced == 1)
        #expect(await audioExists(temp, used))
    }
}
