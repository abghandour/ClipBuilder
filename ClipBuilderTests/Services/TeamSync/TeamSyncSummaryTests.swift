import Foundation
import Testing
@testable import Clip_Builder

struct TeamSyncSummaryTests {
    @Test("A cycle that moved nothing writes no log line")
    func quietCycle() {
        #expect(TeamSyncSummary.line(sent: 0, changedTables: [String](), pending: 0) == nil)
    }

    @Test("The closing line counts what was sent and names what arrived")
    func closingLine() {
        #expect(TeamSyncSummary.line(sent: 1, changedTables: [String](), pending: 0) == "Sent 1 change")
        #expect(TeamSyncSummary.line(sent: 3, changedTables: ["qa_picks", "scenes", "videos"], pending: 0)
            == "Sent 3 changes · received footage and picks")
        #expect(TeamSyncSummary.line(sent: 0, changedTables: ["people"], pending: 2)
            == "Received people · 2 changes still waiting")
    }

    @Test("Every synced table has a plain area name and none says the table name")
    func areas() {
        for table in SyncTable.all {
            let area = TeamSyncSummary.area(table.name)
            #expect(!area.contains("_"), "\(table.name) -> \(area)")
        }
        #expect(TeamSyncSummary.area("qa_picks") == "picks")
        #expect(TeamSyncSummary.area("ig_media") == "Instagram")
        #expect(TeamSyncSummary.areas(["videos", "scenes", "transcripts"]) == ["footage"])
    }

    @Test("Many areas are shortened to two names and a count")
    func manyAreas() {
        let line = TeamSyncSummary.line(sent: 0,
                                        changedTables: ["profile_documents", "wizard_lessons", "people", "videos", "qa_picks"],
                                        pending: 0)
        #expect(line == "Received profile settings, AI lessons and 3 more")
    }
}
