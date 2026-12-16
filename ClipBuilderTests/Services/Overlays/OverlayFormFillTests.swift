import Foundation
import Testing
@testable import Clip_Builder

struct OverlayFormFillTests {
    static func template(_ name: String, _ texts: [String], hint: String? = nil) throws -> OverlayTemplate {
        let items = texts.map { text in
            let hintJSON = hint.map { #","hint":"\#($0)""# } ?? ""
            return ##"{"text":"\##(text)","dynamic":true,"fontsize":100,"fontcolor":"#ffffff"\##(hintJSON)}"##
        }
        let json = #"{"images":[],"texts":[\#(items.joined(separator: ","))]}"#
        return OverlayTemplate(name: name, composition: try JSONDecoder().decode(OverlayComposition.self, from: Data(json.utf8)))
    }

    static func templates() throws -> [OverlayTemplate] {
        [try template("Talking Head Title", ["O'MALLEY'S ENVY"], hint: "a 3–7 word all-caps hook"),
         try template("Name Card", ["VIRNA", "JANDIROBA"])]
    }

    static func context(transcript: String = "He said the fight is worth two hundred million.") -> OverlayFormFill.Context {
        var context = OverlayFormFill.Context()
        context.videoTitles = ["IMG_5774"]
        context.transcript = transcript
        context.brandName = "Fight Desk"
        return context
    }

    @Test func onlyTickedFieldsAreSent() throws {
        let templates = try Self.templates()
        let state = OverlayFormState(enabled: true, template: "Talking Head Title", texts: [""])
        let fields = OverlayFieldCatalog.fields(state, templates: templates)
        let ticked = fields.filter { [OverlayFieldCatalog.textKey(0), OverlayFieldCatalog.durationKey].contains($0.key) }
        #expect(ticked.count == 2)
        let prompt = OverlayFormFill.prompt(fields: ticked, current: OverlayFieldCatalog.values(state, templates: templates),
                                            context: Self.context(), userPrompt: "under 5 words")
        #expect(prompt.contains("\"fixedOverlayText1\""))
        #expect(prompt.contains("\"fixedOverlayDuration\""))
        #expect(!prompt.contains("\"fixedOverlayStart\""))
        #expect(!prompt.contains("\"fixedOverlayPosition\""))
        #expect(!prompt.contains("\"fixedOverlayEnabled\""))
        #expect(prompt.contains("a 3–7 word all-caps hook"))
        #expect(prompt.contains("under 5 words"))
        #expect(prompt.contains("two hundred million"))
        // Fields the model was not asked for never come back, even when it sends them.
        let reply = #"{"fields":{"fixedOverlayText1":{"value":"$200M ENVY","reason":"hook"},"fixedOverlayStart":{"value":2}}}"#
        let parsed = try #require(OverlayFormFill.parse(reply, fields: ticked))
        #expect(Set(parsed.keys) == [OverlayFieldCatalog.textKey(0), OverlayFieldCatalog.durationKey])
        #expect(parsed[OverlayFieldCatalog.textKey(0)]?.value == "$200M ENVY")
        #expect(parsed[OverlayFieldCatalog.durationKey]?.value == nil)
    }

    @Test func emptyAndDefaultFieldsStartTicked() throws {
        let templates = try Self.templates()
        let state = OverlayFormState(enabled: true, template: "Name Card", texts: ["KEVIN", "JANDIROBA"], start: 1.5)
        let ticked = Set(OverlayFieldCatalog.fields(state, templates: templates).filter(\.startsTicked).map(\.key))
        #expect(!ticked.contains(OverlayFieldCatalog.textKey(0)))      // typed
        #expect(ticked.contains(OverlayFieldCatalog.textKey(1)))       // still the example
        #expect(!ticked.contains(OverlayFieldCatalog.startKey))        // set
        #expect(ticked.contains(OverlayFieldCatalog.durationKey))      // whole video
        #expect(!ticked.contains(OverlayFieldCatalog.templateKey))     // chosen
    }

    @Test func outOfRangeAndWrongTypesAreRejected() throws {
        let templates = try Self.templates()
        let fields = OverlayFieldCatalog.fields(OverlayFormState(), templates: templates)
        let reply = """
        {"fields":{
          "fixedOverlayEnabled":{"value":"maybe","reason":"x"},
          "fixedOverlayStart":{"value":-3,"reason":"x"},
          "fixedOverlayDuration":{"value":"3.5s","reason":"short"},
          "fixedOverlayPosition":{"value":"sideways","reason":"x"},
          "fixedOverlayText1":{"value":12,"reason":"x"}
        }}
        """
        let parsed = try #require(OverlayFormFill.parse(reply, fields: fields))
        #expect(parsed[OverlayFieldCatalog.enabledKey]?.value == nil)
        #expect(parsed[OverlayFieldCatalog.startKey]?.value == nil)
        #expect(parsed[OverlayFieldCatalog.durationKey]?.value == "3.5")
        #expect(parsed[OverlayFieldCatalog.durationKey]?.reason == "short")
        #expect(parsed[OverlayFieldCatalog.positionKey]?.value == nil)
        #expect(parsed[OverlayFieldCatalog.textKey(0)]?.value == nil)
        #expect(parsed[OverlayFieldCatalog.templateKey]?.value == nil)
        let later = try #require(OverlayFormFill.parse(#"{"fields":{"fixedOverlayStart":{"value":900},"fixedOverlayEnabled":{"value":true}}}"#,
                                                       fields: fields))
        #expect(later[OverlayFieldCatalog.startKey]?.value == nil)
        #expect(later[OverlayFieldCatalog.enabledKey]?.value == "true")
        #expect(OverlayFormFill.parse("no json here", fields: fields) == nil)
    }

    @Test func textIsCapped() throws {
        let templates = try Self.templates()
        let fields = OverlayFieldCatalog.fields(OverlayFormState(template: "Talking Head Title"), templates: templates)
        let long = String(repeating: "WORD ", count: 60)
        let parsed = try #require(OverlayFormFill.parse(#"{"fields":{"fixedOverlayText1":{"value":"\#(long)"}}}"#, fields: fields))
        let value = try #require(parsed[OverlayFieldCatalog.textKey(0)]?.value)
        #expect(value.count <= OverlayFieldCatalog.textLimit)
        let lines = try #require(OverlayFormFill.parse(#"{"fields":{"fixedOverlayText1":{"value":"TOP\\nBOTTOM"}}}"#, fields: fields))
        #expect(lines[OverlayFieldCatalog.textKey(0)]?.value == "TOP\nBOTTOM")
    }

    @Test func templateMustExist() throws {
        let templates = try Self.templates()
        let fields = OverlayFieldCatalog.fields(OverlayFormState(), templates: templates)
        let made = try #require(OverlayFormFill.parse(#"{"fields":{"fixedOverlayTemplate":{"value":"Fancy Lower Third"}}}"#, fields: fields))
        #expect(made[OverlayFieldCatalog.templateKey]?.value == nil)
        let cased = try #require(OverlayFormFill.parse(#"{"fields":{"fixedOverlayTemplate":{"value":"talking head title"}}}"#, fields: fields))
        #expect(cased[OverlayFieldCatalog.templateKey]?.value == "Talking Head Title")
    }

    @Test func promptOnlyWorksWithoutATranscript() throws {
        let templates = try Self.templates()
        let fields = OverlayFieldCatalog.fields(OverlayFormState(), templates: templates)
        let context = Self.context(transcript: "")
        #expect(!context.hasTranscript)
        #expect(context.usesLine == "No transcript. Using your prompt and brand.")
        #expect(!OverlayFormFill.canPropose(ticked: [OverlayFieldCatalog.textKey(0)], context: context, userPrompt: "  "))
        #expect(OverlayFormFill.canPropose(ticked: [OverlayFieldCatalog.textKey(0)], context: context, userPrompt: "a title about patience"))
        #expect(!OverlayFormFill.canPropose(ticked: [], context: context, userPrompt: "a title about patience"))
        let prompt = OverlayFormFill.prompt(fields: Array(fields.prefix(3)), current: [:], context: context,
                                            userPrompt: "a title about patience")
        #expect(prompt.contains("There is no transcript"))
        #expect(prompt.contains("a title about patience"))
        #expect(!prompt.contains("What is said"))
    }

    @Test func applyingTurnsTheOverlayOnAndKeepsTextsWithTheirDesign() throws {
        let templates = try Self.templates()
        let off = OverlayFormState(enabled: false, template: nil, texts: [], edits: "{}")
        let applied = OverlayFieldCatalog.applying([OverlayFieldCatalog.templateKey: "Name Card",
                                                    OverlayFieldCatalog.textKey(0): "KEVIN"], to: off, templates: templates)
        #expect(applied.enabled)
        #expect(applied.template == "Name Card")
        #expect(applied.texts == ["KEVIN", "JANDIROBA"])
        #expect(applied.edits.isEmpty)
        // Per-clip fields alone leave the fixed overlay off.
        var full = off
        full.clipStyle = ""
        let styled = OverlayFieldCatalog.applying([OverlayFieldCatalog.clipStyleKey: "banner"], to: full, templates: templates)
        #expect(!styled.enabled && styled.clipStyle == "banner")
        // Whole video and named positions.
        let timed = OverlayFieldCatalog.applying([OverlayFieldCatalog.durationKey: "0", OverlayFieldCatalog.positionKey: "lower"],
                                                 to: OverlayFormState(enabled: true, template: "Name Card", texts: ["A", "B"], duration: 4),
                                                 templates: templates)
        #expect(timed.duration == nil)
        #expect(OverlayFieldCatalog.positionValue(timed.position) == "lower")
        #expect(timed.texts == ["A", "B"])
    }

    /// The model switches a one-slot design to a two-slot one: both slots
    /// are read and reviewed as the new design's, and a slot repeating the
    /// old words still counts as a change.
    @Test func aNewDesignBringsItsOwnTextSlots() throws {
        let templates = try Self.templates()
        let state = OverlayFormState(enabled: true, template: "Talking Head Title", texts: ["VIRNA"])
        let current = OverlayFieldCatalog.values(state, templates: templates)
        let asked = OverlayFieldCatalog.fields(state, templates: templates)
            .filter { [OverlayFieldCatalog.templateKey, OverlayFieldCatalog.textKey(0)].contains($0.key) }
        let parseFields = OverlayFieldCatalog.parseFields(asked: asked, templates: templates)
        #expect(parseFields.map(\.key) == [OverlayFieldCatalog.templateKey, OverlayFieldCatalog.textKey(0), OverlayFieldCatalog.textKey(1)])
        let reply = #"{"fields":{"fixedOverlayTemplate":{"value":"Name Card"},"fixedOverlayText1":{"value":"VIRNA"},"fixedOverlayText2":{"value":"DIAS"}}}"#
        let parsed = try #require(OverlayFormFill.parse(reply, fields: parseFields))
        #expect(parsed[OverlayFieldCatalog.textKey(1)]?.value == "DIAS")

        let design = try #require(OverlayFieldCatalog.newDesign(template: parsed[OverlayFieldCatalog.templateKey]?.value,
                                                                state: state, templates: templates))
        #expect(design.name == "Name Card")
        let rows = OverlayFieldCatalog.reviewFields(asked: asked, newDesign: design, state: state, templates: templates,
                                                    showsClipStyle: false)
        #expect(rows.map(\.key) == [OverlayFieldCatalog.templateKey, OverlayFieldCatalog.textKey(0), OverlayFieldCatalog.textKey(1)])
        #expect(OverlayFieldCatalog.changes(OverlayFieldCatalog.textKey(0), proposal: "VIRNA", current: current, newDesign: true))
        #expect(!OverlayFieldCatalog.changes(OverlayFieldCatalog.textKey(0), proposal: "VIRNA", current: current, newDesign: false))
        #expect(!OverlayFieldCatalog.changes(OverlayFieldCatalog.textKey(0), proposal: nil, current: current, newDesign: true))
        let values = Dictionary(uniqueKeysWithValues: rows.compactMap { row in parsed[row.key]?.value.map { (row.key, $0) } })
        #expect(OverlayFieldCatalog.applying(values, to: state, templates: templates).texts == ["VIRNA", "DIAS"])

        // The same design, or the design unticked: the asked rows as they were.
        #expect(OverlayFieldCatalog.newDesign(template: "talking head title", state: state, templates: templates) == nil)
        #expect(OverlayFieldCatalog.reviewFields(asked: asked, newDesign: nil, state: state, templates: templates,
                                                 showsClipStyle: false).map(\.key) == asked.map(\.key))
        // Words alone are read for the design in use only.
        let wordsOnly = asked.filter { $0.key != OverlayFieldCatalog.templateKey }
        #expect(OverlayFieldCatalog.parseFields(asked: wordsOnly, templates: templates).map(\.key) == [OverlayFieldCatalog.textKey(0)])
    }

    /// A design with no words switched to one with slots: there were no text
    /// rows to tick, yet the new design's words are asked, read and reviewed.
    @Test func aDesignWithoutWordsSwitchingBringsTheNewSlots() throws {
        let templates = [try Self.template("Logo", [])] + (try Self.templates())
        let state = OverlayFormState(enabled: true, template: "Logo", texts: [])
        #expect(OverlayFieldCatalog.designHasNoSlots(state, templates: templates))
        let asked = OverlayFieldCatalog.fields(state, templates: templates).filter { $0.key == OverlayFieldCatalog.templateKey }
        #expect(asked.count == 1)
        let parseFields = OverlayFieldCatalog.parseFields(asked: asked, templates: templates, state: state)
        #expect(parseFields.map(\.key) == [OverlayFieldCatalog.templateKey, OverlayFieldCatalog.textKey(0), OverlayFieldCatalog.textKey(1)])
        // Without the form's state, the design alone is read as before.
        #expect(OverlayFieldCatalog.parseFields(asked: asked, templates: templates).map(\.key) == [OverlayFieldCatalog.templateKey])

        var context = Self.context()
        context.designs = OverlayFieldCatalog.designs(templates)
        context.currentDesign = "Logo"
        let current = OverlayFieldCatalog.values(state, templates: templates)
        let prompt = OverlayFormFill.prompt(fields: asked, current: current, context: context, userPrompt: "")
        #expect(prompt.contains("\"fixedOverlayText1\", \"fixedOverlayText2\""))

        let reply = #"{"fields":{"fixedOverlayTemplate":{"value":"Name Card"},"fixedOverlayText1":{"value":"VIRNA"},"fixedOverlayText2":{"value":"DIAS"}}}"#
        let parsed = try #require(OverlayFormFill.parse(reply, fields: parseFields))
        let design = try #require(OverlayFieldCatalog.newDesign(template: parsed[OverlayFieldCatalog.templateKey]?.value,
                                                                state: state, templates: templates))
        let rows = OverlayFieldCatalog.reviewFields(asked: asked, newDesign: design, state: state, templates: templates,
                                                    showsClipStyle: false)
        #expect(rows.map(\.key) == [OverlayFieldCatalog.templateKey, OverlayFieldCatalog.textKey(0), OverlayFieldCatalog.textKey(1)])
        #expect(OverlayFieldCatalog.changes(OverlayFieldCatalog.textKey(1), proposal: "DIAS", current: current, newDesign: true))
        let values = Dictionary(uniqueKeysWithValues: rows.compactMap { row in parsed[row.key]?.value.map { (row.key, $0) } })
        #expect(OverlayFieldCatalog.applying(values, to: state, templates: templates).texts == ["VIRNA", "DIAS"])
        // The design unticked: no text rows.
        #expect(OverlayFieldCatalog.reviewFields(asked: asked, newDesign: nil, state: state, templates: templates,
                                                 showsClipStyle: false).map(\.key) == [OverlayFieldCatalog.templateKey])
    }

    @Test func excerptIsCappedAndKeepsTheStart() {
        let words = (1...6000).map { "w\($0)" }.joined(separator: " ")
        let excerpt = OverlayFormFill.excerpt([.init(title: "A", text: words)])
        let count = excerpt.split(whereSeparator: \.isWhitespace).filter { $0 != "…" }.count
        #expect(count <= OverlayFormFill.wordLimit)
        #expect(excerpt.hasPrefix("w1 w2 w3"))
        #expect(excerpt.contains("…"))
        let shared = OverlayFormFill.excerpt([.init(title: "Short", text: "only a few words"), .init(title: "Long", text: words)])
        #expect(shared.contains("[Short] only a few words"))
        #expect(shared.split(whereSeparator: \.isWhitespace).filter { $0 != "…" && !$0.hasPrefix("[") }.count <= OverlayFormFill.wordLimit)
    }
}
