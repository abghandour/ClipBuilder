import Foundation
import SwiftUI
import Testing
@testable import Clip_Builder

@Suite("Sources table columns")
struct SourcesTableColumnsTests {
    /// `sources.table.columns` as the Debug build saved it on 2026-12-15:
    /// every column about 35,000 pt wide, so only File was on screen.
    private let absurd = #"{"perColumnState":[{"base":{"explicit":{"_0":"type"}}},{"visibility":{"automatic":{}},"currentWidth":34673.5},{"base":{"explicit":{"_0":"file"}}},{"visibility":{"automatic":{}},"currentWidth":34804},{"base":{"explicit":{"_0":"status"}}},{"visibility":{"automatic":{}},"currentWidth":35024},{"base":{"explicit":{"_0":"created"}}},{"visibility":{"automatic":{}},"currentWidth":34689},{"base":{"explicit":{"_0":"lang"}}},{"visibility":{"automatic":{}},"currentWidth":34639.5}]}"#

    /// The same key earlier that day: every column at its minimum width.
    private let sane = #"{"perColumnState":[{"base":{"explicit":{"_0":"file"}}},{"currentWidth":200,"visibility":{"automatic":{}}},{"base":{"explicit":{"_0":"lang"}}},{"currentWidth":36,"visibility":{"automatic":{}}},{"base":{"explicit":{"_0":"type"}}},{"currentWidth":70,"visibility":{"automatic":{}}},{"base":{"explicit":{"_0":"created"}}},{"currentWidth":85,"visibility":{"automatic":{}}},{"base":{"explicit":{"_0":"status"}}},{"currentWidth":420,"visibility":{"automatic":{}}}]}"#

    private func decode(_ json: String) throws -> TableColumnCustomization<SourceRow> {
        try JSONDecoder().decode(TableColumnCustomization<SourceRow>.self, from: Data(json.utf8))
    }

    @Test("a layout with 35,000 pt columns is dropped for the default columns")
    func absurdWidthsReset() throws {
        #expect(SourcesTableColumns.hasAbsurdWidth(json: Data(absurd.utf8)))
        let stored = try decode(absurd)
        #expect(stored != TableColumnCustomization<SourceRow>())
        #expect(SourcesTableColumns.sanitized(stored) == TableColumnCustomization<SourceRow>())
    }

    @Test("a normal layout is kept as it is")
    func saneWidthsKept() throws {
        #expect(!SourcesTableColumns.hasAbsurdWidth(json: Data(sane.utf8)))
        let stored = try decode(sane)
        #expect(SourcesTableColumns.sanitized(stored) == stored)
    }

    @Test("the default layout is kept")
    func defaultKept() {
        let empty = TableColumnCustomization<SourceRow>()
        #expect(SourcesTableColumns.sanitized(empty) == empty)
    }

    @Test("one column over the limit, a negative width or unreadable JSON is absurd; the limit itself is not")
    func limits() {
        func json(_ width: String) -> Data {
            Data(#"{"perColumnState":[{"base":{"explicit":{"_0":"file"}}},{"currentWidth":\#(width),"visibility":{"automatic":{}}},{"base":{"explicit":{"_0":"lang"}}},{"currentWidth":40,"visibility":{"automatic":{}}}]}"#.utf8)
        }
        #expect(SourcesTableColumns.hasAbsurdWidth(json: json("4000.5")))
        #expect(SourcesTableColumns.hasAbsurdWidth(json: json("-1")))
        #expect(SourcesTableColumns.hasAbsurdWidth(json: json("\"wide\"")))
        #expect(!SourcesTableColumns.hasAbsurdWidth(json: json("4000")))
        #expect(SourcesTableColumns.hasAbsurdWidth(json: Data("not json".utf8)))
    }
    /// Review 13 #8: the stored layout is checked before any Table reads it.
    @Test("an absurd stored layout is removed from the defaults; a sane one stays")
    func storedLayoutDroppedBeforeTheTable() throws {
        let name = "SourcesTableColumnsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = SourcesTableColumns.defaultsKey
        #expect(!SourcesTableColumns.dropAbsurdStoredLayout(in: defaults))
        defaults.set(Data(sane.utf8), forKey: key)
        #expect(!SourcesTableColumns.dropAbsurdStoredLayout(in: defaults))
        #expect(defaults.data(forKey: key) == Data(sane.utf8))
        defaults.set(Data(absurd.utf8), forKey: key)
        #expect(SourcesTableColumns.dropAbsurdStoredLayout(in: defaults))
        #expect(defaults.object(forKey: key) == nil)
        defaults.set(absurd, forKey: key)
        #expect(SourcesTableColumns.dropAbsurdStoredLayout(in: defaults))
        #expect(defaults.object(forKey: key) == nil)
        defaults.set(12, forKey: key)
        #expect(SourcesTableColumns.dropAbsurdStoredLayout(in: defaults))
    }
}
