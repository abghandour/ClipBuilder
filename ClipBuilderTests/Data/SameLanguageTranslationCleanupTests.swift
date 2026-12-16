import Foundation
import Testing
@testable import Clip_Builder

struct SameLanguageTranslationCleanupTests {
    private func original(_ temp: TempDatabase, videoID: Int64, language: String) async throws {
        try await temp.database.replaceTranscripts(videoID: videoID, transcriptionKey: "k", language: language,
            isTranslation: false, segments: [.init(start: 0, end: 2, text: "One", words: nil),
                                             .init(start: 2, end: 4, text: "Two", words: nil)],
            provider: "apple", model: "m")
    }

    private func translation(_ temp: TempDatabase, videoID: Int64, language: String) async throws {
        try await temp.database.replaceTranscripts(videoID: videoID, transcriptionKey: "k", language: language,
            isTranslation: true, segments: [.init(start: 0, end: 2, text: "\(language) one", words: nil),
                                            .init(start: 2, end: 4, text: "\(language) two", words: nil)],
            provider: "ai", model: "m")
    }

    /// What an older build wrote: the writers now refuse it.
    private func leftover(_ raw: SQLiteConnection, videoID: Int64, language: String) throws {
        for start in [0.0, 2.0] {
            try raw.execute("""
                INSERT INTO transcripts (video_id, language, is_translation, start_time, end_time, text, transcription_key)
                VALUES (?, ?, 1, ?, ?, 'same', 'k')
                """, [.integer(videoID), .text(language), .real(start), .real(start + 2)])
        }
    }

    private func review(_ raw: SQLiteConnection, videoID: Int64, language: String) throws {
        try raw.execute("""
            INSERT INTO transcript_reviews (video_id, transcription_key, language, is_translation, content_hash, reviewed_at)
            VALUES (?, 'k', ?, 1, 'h', 1)
            """, [.integer(videoID), .text(language)])
    }

    private func translationLanguages(_ raw: SQLiteConnection, videoID: Int64) throws -> [String] {
        try raw.query("SELECT DISTINCT language FROM transcripts WHERE video_id = ? AND is_translation = 1 ORDER BY language",
                      [.integer(videoID)]).compactMap { $0["language"]?.stringValue }
    }

    @Test func removesPortugueseVariantOfPortugueseSetAndKeepsEnglish() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        try await original(temp, videoID: id, language: "pt")
        try await translation(temp, videoID: id, language: "en")
        let raw = try SQLiteConnection(path: temp.path.path)
        try leftover(raw, videoID: id, language: "pt-BR")
        try review(raw, videoID: id, language: "pt-BR")
        try review(raw, videoID: id, language: "en")

        // Hidden from every reader before the pass runs.
        let shown = try await temp.database.fetchTranscripts(videoID: id)
        #expect(Set(shown.filter(\.isTranslation).map(\.language)) == ["en"])
        #expect(try await !temp.database.hasTranscriptTranslation(videoID: id, language: "pt-BR"))
        #expect(try await temp.database.transcriptSegments(videoID: id, start: 0, end: 4, language: "pt-BR").map(\.text) == ["One", "Two"])
        let states = try await temp.database.transcriptReviewStates(videoID: id)
        #expect(Set(states.keys) == [.init(code: "pt", isTranslation: false), .init(code: "en", isTranslation: true)])

        // A team library: deletes go out as tombstones.
        try raw.execute("INSERT INTO sync_binding VALUES (1, ?, ?)", [.text(UUID().uuidString), .text(UUID().uuidString)])
        try raw.execute("DELETE FROM sync_outbox")
        let removed = try await temp.database.removeSameLanguageTranslations()
        #expect(removed.count == 1)
        #expect(removed.first?.language == "pt-BR" && removed.first?.spoken == "pt")
        #expect(removed.first?.rows == 2 && removed.first?.reviews == 1)
        #expect(removed.first?.filename == "fixture.mp4")

        #expect(try translationLanguages(raw, videoID: id) == ["en"])
        #expect(try raw.query("SELECT language FROM transcript_reviews WHERE video_id = ?", [.integer(id)])
                    .compactMap { $0["language"]?.stringValue } == ["en"])
        let outbox = try raw.query("SELECT \"table\", op FROM sync_outbox")
        #expect(outbox.count { $0["table"]?.stringValue == "transcripts" && $0["op"]?.stringValue == "delete" } == 2)
        #expect(outbox.count { $0["table"]?.stringValue == "transcript_reviews" && $0["op"]?.stringValue == "delete" } == 1)
        #expect(outbox.count == 3)

        // A second run finds nothing.
        #expect(try await temp.database.removeSameLanguageTranslations().isEmpty)
    }

    @Test func removesAmericanEnglishOfEnglishSet() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        try await original(temp, videoID: id, language: "en")
        try await translation(temp, videoID: id, language: "es")
        let raw = try SQLiteConnection(path: temp.path.path)
        try leftover(raw, videoID: id, language: "en-US")
        let removed = try await temp.database.removeSameLanguageTranslations()
        #expect(removed.map(\.language) == ["en-US"])
        #expect(try translationLanguages(raw, videoID: id) == ["es"])
    }

    @Test func writersRefuseTranslationsIntoTheSpokenLanguage() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        try await original(temp, videoID: id, language: "pt")
        try await translation(temp, videoID: id, language: "pt-BR")
        let originals = try await temp.database.fetchTranscripts(videoID: id)
        try await temp.database.storeDubTranslations(videoID: id, transcriptionKey: "k", originals: originals,
            target: "PT-br", answered: Dictionary(uniqueKeysWithValues: originals.map { ($0.id, "dub") }),
            provider: "ai", model: "m")
        try await translation(temp, videoID: id, language: "en")
        let raw = try SQLiteConnection(path: temp.path.path)
        #expect(try translationLanguages(raw, videoID: id) == ["en"])
    }
    /// Review 13 #3, two Macs through SyncEngine. Both Macs hold the same
    /// leftover pt-BR review of a pt set. B's was pushed under the shared
    /// identity; A's was made since A's last sync and still has a random
    /// one. A's pass gives it the shared identity before deleting it, so
    /// the tombstone removes B's copy too instead of naming a row nobody has.
    @Test func anUnpushedReviewIsDeletedUnderItsSharedIdentity() async throws {
        let a = try await TempDatabase(), b = try await TempDatabase()
        let server = StubSyncServer(), scope = SyncScope(teamID: UUID(), profileID: UUID())
        func sync(_ mac: TempDatabase) async throws {
            try await SyncEngine(database: mac.database, client: server.client(), scope: scope).sync()
        }
        let videoA = try await a.seedVideo()
        try await original(a, videoID: videoA, language: "pt")
        try await sync(a)
        try await sync(b)
        let rawA = try SQLiteConnection(path: a.path.path), rawB = try SQLiteConnection(path: b.path.path)
        let videoB = try #require(try rawB.query("SELECT id FROM videos").first?["id"]?.intValue)
        try review(rawB, videoID: videoB, language: "pt-BR")
        try await sync(b)
        let shared = try #require(await server.allRows(table: "transcript_reviews").first?["sync_id"]?.string)
        #expect(Array(shared)[14] == "5")

        try review(rawA, videoID: videoA, language: "pt-BR")
        let random = try #require(try rawA.query("SELECT sync_id FROM transcript_reviews").first?["sync_id"]?.stringValue)
        #expect(random != shared)
        let removed = try await a.database.removeSameLanguageTranslations()
        #expect(removed.first?.reviews == 1)
        let tombstones = try rawA.query("SELECT sync_id FROM sync_outbox WHERE \"table\" = 'transcript_reviews' AND op = 'delete'")
            .compactMap { $0["sync_id"]?.stringValue }
        #expect(tombstones == [shared])

        try await sync(a)
        try await sync(b)
        #expect(await server.allRows(table: "transcript_reviews").allSatisfy(SyncMapping.isDeleted))
        #expect(await server.allRows(table: "transcript_reviews").count == 1)
        #expect(try rawB.query("SELECT 1 FROM transcript_reviews").isEmpty)
    }
}
