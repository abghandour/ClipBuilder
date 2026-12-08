import Foundation
import Testing
@testable import Clip_Builder

struct OverlayTextFillTests {
    static func template(_ name: String, _ texts: [String]) throws -> OverlayTemplate {
        let items = texts.map { ##"{"text":"\##($0)","dynamic":true,"fontsize":100,"fontcolor":"#ffffff"}"## }
        let json = #"{"images":[],"texts":[\#(items.joined(separator: ","))]}"#
        return OverlayTemplate(name: name, composition: try JSONDecoder().decode(OverlayComposition.self, from: Data(json.utf8)))
    }

    static func settings(_ template: String?, _ texts: [String]?, on: Bool = true) -> [String: JSONSetting] {
        var result: [String: JSONSetting] = ["fixedOverlayEnabled": .bool(on)]
        if let template { result["fixedOverlayTemplate"] = .string(template) }
        if let texts { result[OverlayTextFill.textsKey] = .string(WizardExpressExtras.joinedTexts(texts)) }
        return result
    }

    @Test func loadKeepsTypedWordsOrInfers() throws {
        let templates = [try Self.template("Name", ["VIRNA", "JANDIROBA"]), try Self.template("Headline", ["BIG NEWS"])]
        // The design's own words before: fill from the footage.
        #expect(OverlayTextFill.plan(before: Self.settings("Name", ["VIRNA", "JANDIROBA"]), after: Self.settings("Name", nil),
                                     recipe: [:], templates: templates)
                == .infer(template: "Name", design: ["VIRNA", "JANDIROBA"], hints: []))
        // Typed words that fit the new design's slots are kept.
        #expect(OverlayTextFill.plan(before: Self.settings("Name", ["KEVIN", "NATIVIDAD"]), after: Self.settings("Name", nil),
                                     recipe: [:], templates: templates) == .keep(["KEVIN", "NATIVIDAD"]))
        // Words left from an overlay that was off belong to other footage.
        #expect(OverlayTextFill.plan(before: Self.settings("Name", ["KEVIN", "NATIVIDAD"], on: false), after: Self.settings("Name", nil),
                                     recipe: [:], templates: templates)
                == .infer(template: "Name", design: ["VIRNA", "JANDIROBA"], hints: []))
        // Typed words that do not fit become hints.
        #expect(OverlayTextFill.plan(before: Self.settings("Headline", ["KEVIN IS BACK"]), after: Self.settings("Name", nil),
                                     recipe: [:], templates: templates)
                == .infer(template: "Name", design: ["VIRNA", "JANDIROBA"], hints: ["KEVIN IS BACK"]))
        // The recipe's own words, an overlay that is off, or no replaceable text: nothing to do.
        #expect(OverlayTextFill.plan(before: [:], after: Self.settings("Name", nil),
                                     recipe: [OverlayTextFill.textsKey: .string("A|B")], templates: templates) == .none)
        #expect(OverlayTextFill.plan(before: [:], after: Self.settings("Name", nil, on: false), recipe: [:], templates: templates) == .none)
        #expect(OverlayTextFill.plan(before: [:], after: Self.settings("Missing", nil), recipe: [:], templates: templates) == .none)
    }

    @Test func parseKeepsSlotsAndRejectsEchoes() {
        let design = ["VIRNA", "JANDIROBA"]
        #expect(OverlayTextFill.parse(#"```json\n{"texts":["KEVIN","NATIVIDAD"]}\n```"#, design: design) == ["KEVIN", "NATIVIDAD"])
        // An empty slot stays empty: never the example's surname.
        #expect(OverlayTextFill.parse(#"{"texts":["KEVIN",""]}"#, design: design) == ["KEVIN", ""])
        // Wrong count, nothing new, or no JSON: unusable.
        #expect(OverlayTextFill.parse(#"{"texts":["KEVIN"]}"#, design: design) == nil)
        #expect(OverlayTextFill.parse(#"{"texts":["",""]}"#, design: design) == nil)
        #expect(OverlayTextFill.parse("no idea", design: design) == nil)
    }

    @Test func overlayWordsAreNotHandChangesUnlessTheRecipeSetsThem() {
        let open = VideoRecipe(id: "a", name: "A", settings: [:])
        let fixed = VideoRecipe(id: "b", name: "B", settings: [OverlayTextFill.textsKey: .string("KEVIN")])
        #expect(RecipeShelf.perRun(OverlayTextFill.textsKey, recipe: open))
        #expect(!RecipeShelf.perRun(OverlayTextFill.textsKey, recipe: fixed))
        #expect(!RecipeShelf.perRun(OverlayTextFill.textsKey, recipe: nil))
        #expect(!RecipeShelf.perRun("useMusic", recipe: open))
    }
}
