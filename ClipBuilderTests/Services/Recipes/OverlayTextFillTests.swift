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

    @Test func theGuestIsWhoAnInterviewIsAbout() {
        typealias Speaker = OverlayTextFill.Footage.Speaker
        func subject(_ speakers: [Speaker]) -> String? { OverlayTextFill.Footage(title: "x", speakers: speakers).subject }
        // The press asks the questions, even when they talk the most.
        #expect(subject([Speaker(name: "Marcello", role: .press, seconds: 300, videos: 14),
                         Speaker(name: "Alice Pereira", role: .fighter, seconds: 200)]) == "Alice Pereira")
        // Nobody's role is filed: the one heard all over the library is the host.
        #expect(subject([Speaker(name: "Marcello", seconds: 300, videos: 9), Speaker(name: "Ailin", seconds: 200)]) == "Ailin")
        // Two guests who talk about as much: no single subject.
        #expect(subject([Speaker(name: "A", role: .fighter, seconds: 100), Speaker(name: "B", role: .fighter, seconds: 90)]) == nil)
        #expect(subject([Speaker(name: "Marcello", role: .press, seconds: 300)]) == nil)
        #expect(OverlayTextFill.prompt(template: "T", design: ["VIRNA"], hints: [],
            footage: [.init(title: "x", speakers: [Speaker(name: "Ailin", seconds: 1)])]).contains("The person this video is about: Ailin"))
    }

    @Test func wordsAreFilledInUntilTheUserTypes() {
        func key(_ video: Int64) -> OverlayWords.Key {
            .init(profile: "P", template: "Name", design: ["VIRNA", "JANDIROBA"], videoIDs: [video])
        }
        let entries = [OverlayWords.Entry(key: key(1), texts: ["ALICE", "PEREIRA"])]
        #expect(OverlayWords.step(texts: ["VIRNA", "JANDIROBA"], key: key(2), entries: entries) == .infer)
        #expect(OverlayWords.step(texts: [], key: key(2), entries: []) == .infer)
        // Asked before: no second call.
        #expect(OverlayWords.step(texts: ["VIRNA", "JANDIROBA"], key: key(1), entries: entries) == .use(["ALICE", "PEREIRA"]))
        #expect(OverlayWords.step(texts: ["ALICE", "PEREIRA"], key: key(1), entries: entries) == .none)
        // Filled in for another video: wrong here.
        #expect(OverlayWords.step(texts: ["ALICE", "PEREIRA"], key: key(2), entries: entries) == .infer)
        // Typed, or left empty on purpose: kept.
        #expect(OverlayWords.step(texts: ["ALICE", "P."], key: key(2), entries: entries) == .none)
        #expect(OverlayWords.step(texts: ["", ""], key: key(2), entries: entries) == .none)
    }
}
