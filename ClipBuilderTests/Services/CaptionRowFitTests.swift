import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

struct CaptionRowFitTests {
    @Test func aRowThatFitsKeepsItsSize() {
        let row = CaptionRowFit.row(0..<2, widths: [300, 200], small: [0], space: 10, available: 800)
        #expect(row.scales == [1, 1])
        #expect(row.width == 510)
    }

    @Test func smallWordsShrinkFirstThenTheWholeRow() {
        let small = CaptionRowFit.row(0..<2, widths: [200, 700], small: [0], space: 0, available: 860)
        #expect(abs(small.scales[0] - 0.8) < 0.001)
        #expect(small.scales[1] == 1)
        #expect(abs(small.width - 860) < 0.001)
        let all = CaptionRowFit.row(0..<2, widths: [200, 1000], small: [0], space: 0, available: 860)
        #expect(all.scales[1] < 1)
        #expect(abs(all.scales[0] / all.scales[1] - CaptionRowFit.smallWord) < 0.001)
        #expect(abs(all.widths.reduce(0, +) - 860) < 0.001)
        // Beside an enlarged word nothing else is small.
        let enlarged = CaptionRowFit.row(0..<2, widths: [200, 1000], small: [0], large: [1], space: 0, available: 860)
        #expect(enlarged.scales[0] == enlarged.scales[1])
    }

    @Test func rowsBreakWhenTheyWouldShrinkTooFarOrAtAClause() {
        let rows = CaptionRowFit.rows(widths: [400, 400, 400], small: [], space: 0, available: 800)
        #expect(rows.map(\.words) == [0..<2, 2..<3])
        // Small words do not let a row run on.
        let tiny = CaptionRowFit.rows(widths: [400, 400, 400], small: [0, 1], space: 0, available: 800)
        #expect(tiny.map(\.words) == [0..<2, 2..<3])
        let clause = CaptionRowFit.rows(widths: [100, 100], small: [], space: 0, available: 800, breaks: [0])
        #expect(clause.map(\.words) == [0..<1, 1..<2])
        #expect(CaptionRowFit.rows(widths: [], small: [], space: 0, available: 800).isEmpty)
    }

    @Test func aPageStaysUpThroughAPause() {
        func page(_ start: Double, _ end: Double) -> CaptionOverlayPlan.Page {
            .init(caption: CaptionPage(text: "word", start: start, end: end), position: "bottom")
        }
        let held = CaptionOverlayPlan.held([page(0, 1), page(1.5, 2), page(9, 10)]) { _ in 1.5 }
        #expect(held.map(\.caption.end) == [1.5, 3.5, 11.5])
        #expect(CaptionOverlayPlan.held([page(0, 1), page(1.5, 2)]) { _ in 0 }.map(\.caption.end) == [1, 2])
    }

    @Test func aCopyOfPGPreferredSavedByAnOlderAppGetsItsSettingsBack() throws {
        let preset = try #require(CaptionPresets.styles.first { $0.name == "PG Preferred" }).style
        func decode(_ edit: (inout [String: Any]) -> Void) throws -> CaptionStyle {
            var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(preset)) as? [String: Any])
            edit(&object)
            return try JSONDecoder().decode(CaptionStyle.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let lost = ["reveal_layout", "highlight_hold", "line_breaks", "line_spacing", "word_spacing", "color_space", "row_fit",
                    "page_hold", "animation_minimum_word_duration"]
        let restored = try decode { object in
            for key in lost { object[key] = nil }
            object["position"] = "top"
        }
        #expect(restored.resolvedFixedReveal && restored.resolvedHighlightHold)
        #expect(restored.lineSpacing == preset.lineSpacing && restored.wordSpacing == preset.wordSpacing)
        #expect(restored.resolvedRowFit == 0.8 && restored.resolvedPageHold == 1.5)
        #expect(restored.position == "top")
        // A style the user made their own is left alone.
        let own = try decode { object in
            for key in lost { object[key] = nil }
            object["font"] = "Georgia"
        }
        #expect(own.lineSpacing == nil && own.rowFit == nil)
        let off = try decode { $0["row_fit"] = 0.0; $0["page_hold"] = 0.0 }
        #expect(off.resolvedRowFit == nil && off.resolvedPageHold == 0)
    }
}
