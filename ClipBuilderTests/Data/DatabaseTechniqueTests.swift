import Foundation
import Testing
@testable import Clip_Builder

struct DatabaseTechniqueTests {
    static func item(_ id: Int, time: Double, line: String = "The jab lands") -> TechniqueReview.Item {
        let mark = TechniqueAnalysis.Mark(kind: .arrow, color: .yellow, on: .init(who: .fighter, part: .leadHand),
                                          to: .init(who: .opponent, part: .chin), say: "Watch the lead hand.")
        let moment = TechniqueAnalysis.Moment(id: id, time: time, fighterKey: "red", fighterName: "Red", side: .left,
                                              title: "Jab", kicker: "JAB", line: line, marks: [mark], summary: nil)
        let figure = Telestration.Figure(kind: .arrow, points: [CGPoint(x: 0.2, y: 0.3), CGPoint(x: 0.6, y: 0.4)],
                                         color: .yellow, width: 6, say: "Watch the lead hand.")
        var drawing = Telestration(time: time, figures: [figure])
        drawing.caption = .init(kicker: "JAB", line: line)
        return TechniqueReview.Item(id: id, moment: moment, drawing: drawing, described: 1)
    }

    static func review(_ video: VideoRecord, range: ClosedRange<Double>? = nil, depth: TechniqueAnalysis.Depth = .brief,
                       focus: String? = nil, items: [TechniqueReview.Item]) -> TechniqueReview {
        TechniqueReview(video: video, aspect: 16.0 / 9, range: range, depth: depth, items: items,
                        provenance: AIProvenance(provider: "claude", model: "claude-sonnet-5-5"),
                        failedWindows: 1, windows: 3, focusKey: focus)
    }

    @Test func aSavedAnalysisComesBackAsTheSameReview() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let video = try #require(try await temp.database.video(id: id))
        let made = Self.review(video, range: 10...20, focus: "red", items: [Self.item(0, time: 12), Self.item(1, time: 18)])
        let record = try await temp.database.saveTechniqueAnalysis(made)
        let fetched = try #require(try await temp.database.fetchTechniqueAnalyses(videoID: id).first)
        #expect(fetched == record)
        let back = fetched.review(video: video)
        #expect(back.items == made.items && back.range == 10...20 && back.depth == .brief && back.focusKey == "red")
        #expect(back.failedWindows == 1 && back.windows == 3 && back.recordID == record.id)
        #expect(back.provenance?.provider == "claude" && back.provenance?.model == "claude-sonnet-5-5")
        #expect(abs(back.aspect - 16.0 / 9) < 0.0001)
    }

    @Test func runningTheSameFootageAgainReplacesInPlace() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let video = try #require(try await temp.database.video(id: id))
        let first = try await temp.database.saveTechniqueAnalysis(Self.review(video, range: 10...20, items: [Self.item(0, time: 12)]))
        let again = try await temp.database.saveTechniqueAnalysis(
            Self.review(video, range: 10.02...20, items: [Self.item(0, time: 15)]))
        #expect(again.id == first.id && again.key == first.key)
        // Another length, another fighter, another segment and the whole video are their own analyses.
        try await temp.database.saveTechniqueAnalysis(Self.review(video, range: 10...20, depth: .detailed, items: [Self.item(0, time: 12)]))
        try await temp.database.saveTechniqueAnalysis(Self.review(video, range: 10...20, focus: "red", items: [Self.item(0, time: 12)]))
        try await temp.database.saveTechniqueAnalysis(Self.review(video, range: 30...40, items: [Self.item(0, time: 32)]))
        try await temp.database.saveTechniqueAnalysis(Self.review(video, items: [Self.item(0, time: 12)]))
        let all = try await temp.database.fetchTechniqueAnalyses(videoID: id)
        #expect(all.count == 5)
        #expect(all.first { $0.id == first.id }?.stored.items.first?.drawing.time == 15)
    }

    @Test func editsAreKeptAndADeletedAnalysisRefusesThem() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let video = try #require(try await temp.database.video(id: id))
        let record = try await temp.database.saveTechniqueAnalysis(Self.review(video, items: [Self.item(0, time: 12)]))
        let edited = [Self.item(0, time: 12, line: "He slips outside")]
        #expect(try await temp.database.updateTechniqueAnalysis(id: record.id, items: edited))
        #expect(try await temp.database.fetchTechniqueAnalysis(id: record.id)?.stored.items == edited)
        #expect(try await temp.database.fetchTechniqueAnalysis(id: record.id)?.stored.windows == 3)
        try await temp.database.deleteTechniqueAnalysis(id: record.id)
        #expect(try await !temp.database.updateTechniqueAnalysis(id: record.id, items: edited))
        #expect(try await temp.database.fetchTechniqueAnalyses(videoID: id).isEmpty)
    }

    @Test func syncColumnsAndUpgradeFromPreviousSchema() async throws {
        let temp = try await TempDatabase()
        let raw = try SQLiteConnection(path: temp.path.path)
        let table = try SyncTable.named("technique_analyses")
        #expect(try raw.columnNames(of: table.name) == Set(table.columns + ["id", "sync_id"]))
        #expect(table.naturalKey == ["video_id", "analysis_key"])
        #expect(table.references == ["video_id": "videos"])
        let drawings = try SyncTable.named("telestrations")
        #expect(try raw.columnNames(of: drawings.name) == Set(drawings.columns + ["id", "sync_id"]))
        #expect(drawings.naturalKey.isEmpty && drawings.references == ["video_id": "videos"])
        try raw.execute("DROP TABLE technique_analyses")
        try raw.execute("PRAGMA user_version = 53")
        let path = temp.path
        let upgraded = try await Task.detached { try Database(path: path) }.value
        #expect(try await upgraded.fetchTechniqueAnalyses(videoID: 1).isEmpty)
        #expect(try raw.columnNames(of: table.name) == Set(table.columns + ["id", "sync_id"]))
        #expect(try raw.query("SELECT name FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'technique_analyses_sync_%'").count == 4)
        #expect(try raw.query("SELECT name FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'telestrations_sync_%'").count == 4)
        #expect(try raw.query("PRAGMA user_version").first?.values.first?.intValue == Database.schemaVersion)
    }

    @Test func drawingsMadeBeforeTheUpgradeAreQueuedForAnAttachedProfile() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        try await temp.database.bindSync(to: scope)
        try await temp.database.saveTelestration(TelestrationRecord(videoID: id, drawing: Self.item(0, time: 12).drawing))
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("DELETE FROM sync_outbox WHERE \"table\" = 'telestrations'")
        try raw.execute("PRAGMA user_version = 54")
        let path = temp.path
        _ = try await Task.detached { try Database(path: path) }.value
        #expect(try raw.query("SELECT 1 FROM sync_outbox WHERE \"table\" = 'telestrations' AND op = 'upsert'").count == 1)
    }
}
