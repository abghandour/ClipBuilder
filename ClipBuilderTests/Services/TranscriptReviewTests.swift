import Foundation
import Testing
@testable import Clip_Builder

@Suite("Per-language transcript review: portable hash, states and re-stamping")
struct TranscriptReviewTests {
    private typealias Language = TranscriptReview.Language

    private func row(_ id: Int64, _ start: Double, _ end: Double, _ text: String,
                     _ language: String = "en-US", translation: Bool = false) -> TranscriptRow {
        TranscriptRow(id: id, videoID: 1, language: language, isTranslation: translation, startTime: start, endTime: end,
                      text: text, originalText: nil, wordsJSON: nil, provider: "apple", model: "m")
    }

    @Test("The hash ignores row ids and order and rounds times to whole milliseconds")
    func portableHash() {
        let here = [row(1, 0, 1.5, "Hello"), row(2, 1.5, 3, "there")]
        let teammate = [row(902, 1.5000004, 3.0000001, "there"), row(901, 0, 1.4999996, "Hello")]
        #expect(TranscriptReview.hash(rows: here) == TranscriptReview.hash(rows: teammate))
        #expect(TranscriptReview.hash(rows: here) != TranscriptReview.hash(rows: [row(1, 0, 1.5, "Hello"), row(2, 1.5, 3, "there!")]))
        #expect(TranscriptReview.hash(rows: here) != TranscriptReview.hash(rows: [row(1, 0, 1.501, "Hello"), row(2, 1.5, 3, "there")]))
        #expect(TranscriptReview.hash(rows: here).count == 64)
    }

    @Test("A review counts while the hash matches; a rewrite reads as changed since review")
    func states() {
        let rows = [row(1, 0, 2, "Hola"), row(10, 0, 2, "Hello", "en", translation: true),
                    row(20, 0, 2, "Bonjour", "fr", translation: true)]
        let original = rows.filter { !$0.isTranslation }
        let stamps = [
            TranscriptReview.Stamp(language: Language(code: "es", isTranslation: false),
                                   contentHash: TranscriptReview.hash(rows: original), reviewedAt: 1, reviewedBy: nil),
            TranscriptReview.Stamp(language: Language(code: "en", isTranslation: true),
                                   contentHash: "stale", reviewedAt: 1, reviewedBy: "a@b.c"),
        ]
        let states = TranscriptReview.states(rows: rows, stamps: stamps, requested: ["ar", "fr", ""])
        // The spoken language is keyed by is_translation alone, whatever code the stamp carries.
        #expect(states[Language(code: "en-US", isTranslation: false)] == .reviewed)
        #expect(states[Language(code: "en", isTranslation: true)] == .changedSinceReview)
        #expect(states[Language(code: "fr", isTranslation: true)] == .notReviewed)
        #expect(states[Language(code: "ar", isTranslation: true)] == .missing)
        #expect(states.count == 4)
        #expect(TranscriptReview.state(hash: nil, stamp: stamps[0]) == .missing)
    }

    @Test("A requested code finds the spoken language by base code, translations by short code")
    func resolve() {
        let languages = [Language(code: "en-US", isTranslation: false), Language(code: "en", isTranslation: true),
                         Language(code: "pt-BR", isTranslation: true), Language(code: "es", isTranslation: true)]
        #expect(TranscriptReview.resolve("en", among: languages) == Language(code: "en-US", isTranslation: false))
        #expect(TranscriptReview.resolve("es", among: languages) == Language(code: "es", isTranslation: true))
        #expect(TranscriptReview.resolve("pt", among: languages) == Language(code: "pt-BR", isTranslation: true))
        #expect(TranscriptReview.resolve("ar", among: languages) == nil)
    }

    @Test("Labels: a summary for the Sources sub-line and a title for the Review button")
    func labels() {
        let states: [Language: TranscriptReview.State] = [
            Language(code: "es", isTranslation: true): .notReviewed,
            Language(code: "en-US", isTranslation: false): .reviewed,
            Language(code: "ar", isTranslation: true): .missing,
        ]
        #expect(TranscriptReview.summary(states) == "EN reviewed · AR not translated yet · ES not reviewed")
        #expect(TranscriptReview.menuTitle(states) == "Reviewed 1 of 2")
        #expect(TranscriptReview.menuTitle([Language(code: "en", isTranslation: false): .changedSinceReview]) == "Changed Since Review")
    }

    @Test("Marking, a user's edit re-stamping and an AI rewrite clearing, through the database")
    func storage() async throws {
        let temp = try await TempDatabase()
        let video = try await temp.seedVideo()
        let db = temp.database
        try await db.replaceTranscripts(videoID: video, transcriptionKey: "set-1", language: "en-US", isTranslation: false,
            segments: [TranscriptSegment(start: 0, end: 2, text: "Hello there"), TranscriptSegment(start: 2, end: 4, text: "General")],
            provider: "apple", model: "m")
        try await db.replaceTranscripts(videoID: video, transcriptionKey: "set-1", language: "es", isTranslation: true,
            segments: [TranscriptSegment(start: 0, end: 2, text: "Hola"), TranscriptSegment(start: 2, end: 4, text: "General")],
            provider: "apple", model: "m")
        let spoken = Language(code: "en-US", isTranslation: false), spanish = Language(code: "es", isTranslation: true)
        #expect(try await db.transcriptReviewStates(videoID: video) == [spoken: .notReviewed, spanish: .notReviewed])

        #expect(try await db.markTranscriptReviewed(videoID: video, transcriptionKey: nil, language: spoken, reviewedBy: "me"))
        let markedMissing = try await db.markTranscriptReviewed(videoID: video, transcriptionKey: nil,
                                                                language: Language(code: "fr", isTranslation: true), reviewedBy: nil)
        #expect(!markedMissing)
        #expect(try await db.reviewedTranscriptLanguages(videoID: video, transcriptionKey: nil) == [spoken])

        // The user's own edit: re-stamped because it was reviewed before.
        let rows = try await db.fetchTranscripts(videoID: video)
        let first = try #require(rows.first { !$0.isTranslation })
        try await db.updateTranscriptTexts([(first.id, "Hello there!")])
        #expect(try await db.transcriptReviewStates(videoID: video)[spoken] == .changedSinceReview)
        try await db.restampTranscriptReviews(videoID: video, transcriptionKey: nil, languages: [spoken, spanish], reviewedBy: nil)
        #expect(try await db.transcriptReviewStates(videoID: video) == [spoken: .reviewed, spanish: .notReviewed],
                "an unreviewed language is not stamped by a re-stamp")

        // An AI rewrite of Spanish after its review clears it.
        try await db.markTranscriptReviewed(videoID: video, transcriptionKey: "set-1", language: spanish, reviewedBy: nil)
        try await db.replaceTranscripts(videoID: video, transcriptionKey: "set-1", language: "es", isTranslation: true,
            segments: [TranscriptSegment(start: 0, end: 2, text: "Hola a todos"), TranscriptSegment(start: 2, end: 4, text: "General")],
            provider: "apple", model: "m")
        let states = try await db.transcriptReviewStates(videoIDs: [video], languages: ["ar"])
        #expect(states[video] == [spoken: .reviewed, spanish: .changedSinceReview, Language(code: "ar", isTranslation: true): .missing])

        try await db.unmarkTranscriptReview(videoID: video, transcriptionKey: nil, language: spoken)
        #expect(try await db.transcriptReviewStates(videoID: video)[spoken] == .notReviewed)

        // Deleting the set takes its reviews.
        try await db.deleteTranscriptionSets(videoID: video, key: "set-1")
        let raw = try SQLiteConnection(path: temp.path.path)
        #expect(try raw.query("SELECT 1 FROM transcript_reviews").isEmpty)
    }
}
