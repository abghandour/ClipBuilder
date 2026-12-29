import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

@Suite("Recipe editor edits")
struct RecipeEditorEditsTests {
    private let canvas = CGSize(width: 1080, height: 1920)

    private func recipe(_ settings: [String: JSONSetting], version: Int = 3) -> VideoRecipe {
        VideoRecipe(id: "r", name: "Interview", version: version, settings: settings,
                    createdAt: Date(timeIntervalSince1970: 0))
    }

    /// The editor's draft of `original` with its settings as `edited`.
    private func draft(_ original: VideoRecipe, _ edited: [String: JSONSetting]) -> RecipeDraft {
        var draft = RecipeDraft(original)
        draft.edit { $0 = edited }
        return draft
    }

    @Test func expressControlsWriteOnlyWhatTheyChange() {
        let fields: [String: JSONSetting] = ["addCaptions": .bool(true), "targetDurationSeconds": .number(45),
                                             "pacing": .object(["cutRate": .number(2)])]
        let old = WizardPresetBridge.miniSettings(from: fields)
        var new = old
        new.nameTags = true
        let result = RecipeEditorEdits.applying(new, over: old, to: fields)
        #expect(result["nameTags"] == .bool(true))
        // Settings Express has no control for stay as the recipe has them.
        #expect(result["targetDurationSeconds"] == .number(45))
        #expect(result["pacing"] == .object(["cutRate": .number(2)]))
        #expect(RecipeEditorEdits.changedKeys(from: fields, to: result) == ["nameTags"])
    }

    @Test func aQualityChangeKeepsTheRecipesOtherRenderFields() {
        let fields: [String: JSONSetting] = ["renderSettings": .object(["preset": .string("custom"),
                                                                        "customWidth": .number(720), "quality": .string("balanced")])]
        let old = WizardPresetBridge.miniSettings(from: fields)
        var new = old
        new.quality = .compact
        let result = RecipeEditorEdits.applying(new, over: old, to: fields)
        guard case .object(let render)? = result["renderSettings"] else { Issue.record("no render settings"); return }
        #expect(render["quality"] == .string(EncodeQuality.compact.rawValue))
        #expect(render["customWidth"] == .number(720))
    }

    @Test func savingWritesTheEditedKeysAsTheNextVersion() {
        let original = recipe(["addCaptions": .bool(true)])
        let edited: [String: JSONSetting] = ["addCaptions": .bool(true), "headlinePosition": .string("custom:0.5000,0.2000")]
        guard case .save(let saved) = RecipeEditorEdits.save(original: original, latest: original, draft: draft(original, edited)) else {
            Issue.record("expected a save"); return
        }
        #expect(saved.version == 4)
        #expect(saved.settings["headlinePosition"] == .string("custom:0.5000,0.2000"))
        #expect(RecipeEditorEdits.save(original: original, latest: original, draft: draft(original, original.settings)) == .unchanged)
        // A null the recipe never set is no change.
        #expect(RecipeEditorEdits.save(original: original, latest: original,
                                       draft: draft(original, original.settings.merging(["nameTagPlacement": .null]) { $1 })) == .unchanged)
    }

    @Test func aNewerVersionIsAConflictUntilTheChangesGoOnTopOfIt() {
        let original = recipe(["addCaptions": .bool(true), "useMusic": .bool(false)])
        let theirs = recipe(["addCaptions": .bool(true), "useMusic": .bool(true)], version: 4)
        let edited: [String: JSONSetting] = ["addCaptions": .bool(false), "useMusic": .bool(false)]
        #expect(RecipeEditorEdits.save(original: original, latest: theirs, draft: draft(original, edited)) == .conflict(theirs))
        guard case .save(let merged) = RecipeEditorEdits.save(original: original, latest: theirs, draft: draft(original, edited), replacing: true) else {
            Issue.record("expected a save"); return
        }
        #expect(merged.version == 5)
        #expect(merged.settings["addCaptions"] == .bool(false), "mine")
        #expect(merged.settings["useMusic"] == .bool(true), "theirs: I did not change it")
    }

    @Test func spotsKeepAMarginFromTheEdgesTheyTouch() {
        let size = CGSize(width: 200, height: 100)
        let topLeft = RecipeEditorEdits.position(.topLeft, size: size, canvas: canvas)
        #expect(abs(topLeft.x * canvas.width - (54 + 100)) < 0.5)
        #expect(abs(topLeft.y * canvas.height - (54 + 50)) < 0.5)
        let bottom = RecipeEditorEdits.position(.bottom, size: size, canvas: canvas)
        #expect(bottom.x == 0.5)
        #expect(abs(bottom.y * canvas.height - (1920 - 54 - 50)) < 0.5)
        #expect(RecipeEditorEdits.position(.center, size: size, canvas: canvas) == CustomPosition(x: 0.5, y: 0.5))
    }

    @Test func aCaptionDragMovesBothSpeakersUnlessOptionIsHeld() throws {
        let captions = [RecipeEditorEdits.CaptionBox(slot: "speaker1", rect: CGRect(x: 340, y: 1500, width: 400, height: 100)),
                        RecipeEditorEdits.CaptionBox(slot: "speaker2", rect: CGRect(x: 340, y: 300, width: 400, height: 100))]
        let positions = ["speaker1": "bottom", "speaker2": "top"]
        // Speaker 1's caption up by 0.1 of the height: both move up by 0.1.
        let to = CustomPosition(x: 0.5, y: 1550.0 / 1920 - 0.1)
        let both = RecipeEditorEdits.movingCaptions(captions, dragged: 0, to: to, alone: false, canvas: canvas,
                                                    captionPosition: nil, speakerPositions: positions)
        let one = try #require(CustomPosition(both.speakerPositions?["speaker1"]))
        let two = try #require(CustomPosition(both.speakerPositions?["speaker2"]))
        #expect(abs(one.y - to.y) < 0.0001)
        #expect(abs(two.y - (350.0 / 1920 - 0.1)) < 0.0001)
        #expect(both.captionPosition == nil)
        // Option: only the dragged speaker's.
        let alone = RecipeEditorEdits.movingCaptions(captions, dragged: 0, to: to, alone: true, canvas: canvas,
                                                     captionPosition: nil, speakerPositions: positions)
        #expect(alone.speakerPositions?["speaker2"] == "top")
        #expect(CustomPosition(alone.speakerPositions?["speaker1"]) != nil)
    }

    @Test func captionsThatShareTheRunPositionMoveIt() {
        let captions = [RecipeEditorEdits.CaptionBox(slot: "speaker1", rect: CGRect(x: 340, y: 1500, width: 400, height: 100)),
                        RecipeEditorEdits.CaptionBox(slot: "speaker2", rect: CGRect(x: 340, y: 1500, width: 400, height: 100))]
        let to = CustomPosition(x: 0.5, y: 0.5)
        let moved = RecipeEditorEdits.movingCaptions(captions, dragged: 1, to: to, alone: false, canvas: canvas,
                                                     captionPosition: "bottom", speakerPositions: nil)
        #expect(moved.captionPosition == to.string)
        #expect(moved.speakerPositions == nil)
    }

    @Test func aRecipeNameTagSpotWinsOverEachPersonsOwn() throws {
        let area = NameTagPlanner.Area(rect: CGRect(origin: .zero, size: canvas), spans: [.init(start: 0, end: 5, personKey: "ann")])
        let ann = NameTagPlanner.Person(key: "ann", name: "Ann", position: "topTrailing")
        var settings = NameTagPlanner.Settings(canvas: canvas)
        settings.override = CustomPosition(x: 0.5, y: 0.5).string
        let tag = try #require(NameTagPlanner.plan(areas: [area], people: [ann], settings: settings).first)
        #expect(abs(tag.rect.midX - 540) <= 1 && abs(tag.rect.midY - 960) <= 1)
    }

    /// WizardOptions has a hand-written decoder: a new position key that is
    /// encoded but not decoded reaches no render (the logo stayed put).
    @Test func positionsSurviveTheOptionsRoundTrip() throws {
        var options = WizardOptions()
        options.headlinePosition = "custom:0.5,0.1"
        options.watermarkPosition = "custom:0.9,0.9"
        options.nameTagPlacement = "custom:0.2,0.8"
        let back = try JSONDecoder().decode(WizardOptions.self, from: JSONEncoder().encode(options))
        #expect(back.headlinePosition == "custom:0.5,0.1")
        #expect(back.watermarkPosition == "custom:0.9,0.9")
        #expect(back.nameTagPlacement == "custom:0.2,0.8")
    }

    /// Two captions following the run's one position at different heights:
    /// the dragged one lands where it was dropped (not the last one's shift).
    @Test func theDraggedCaptionSetsTheSharedRunPosition() {
        let captions = [RecipeEditorEdits.CaptionBox(slot: "speaker1", rect: CGRect(x: 340, y: 1520, width: 400, height: 100)),
                        RecipeEditorEdits.CaptionBox(slot: "speaker2", rect: CGRect(x: 340, y: 1370, width: 400, height: 200))]
        let to = CustomPosition(x: 0.5, y: 0.5)
        let moved = RecipeEditorEdits.movingCaptions(captions, dragged: 0, to: to, alone: false, canvas: canvas,
                                                     captionPosition: "bottom", speakerPositions: nil)
        #expect(moved.captionPosition == to.string)
    }

    /// Their render entries stay when my edit changed another one.
    @Test func aConflictMergeKeepsTheirOtherRenderEntries() {
        let original = recipe(["renderSettings": .object(["preset": .string("vertical"), "quality": .string("balanced")])])
        let theirs = recipe(["renderSettings": .object(["preset": .string("landscape"), "quality": .string("balanced")])], version: 4)
        let edited: [String: JSONSetting] = ["renderSettings": .object(["preset": .string("vertical"), "quality": .string("compact")])]
        guard case .save(let merged) = RecipeEditorEdits.save(original: original, latest: theirs, draft: draft(original, edited), replacing: true) else {
            Issue.record("expected a save"); return
        }
        #expect(merged.settings["renderSettings"] == .object(["preset": .string("landscape"), "quality": .string("compact")]))
    }

    /// Framing as the Full wizard's object or Express's string, and a zero
    /// length, are no change.
    @Test func sameMeaningIsNoChange() throws {
        let framing = Framing(subject: .original, fit: .blurredFill, blur: 0.8)
        let object: JSONSetting = try JSONDecoder().decode(JSONSetting.self, from: JSONEncoder().encode(framing))
        let original: [String: JSONSetting] = ["framing": object, "fixedOverlayDuration": .null]
        let edited: [String: JSONSetting] = ["framing": .string(framing.joined), "fixedOverlayDuration": .number(0)]
        #expect(RecipeEditorEdits.changedKeys(from: original, to: edited).isEmpty)
    }

    /// Moving the whole overlay writes each item's own placement and clears
    /// the whole-design position, so a later item drag is not re-centred.
    @Test func bakedOverlayEditsMoveEveryItemAndDropThePosition() throws {
        var a = TextOverlayItem(); a.text = "A"; a.xFrac = 0.3; a.yFrac = 0.2; a.wFrac = 0.2; a.hFrac = 0.1
        var b = TextOverlayItem(); b.text = "B"; b.xFrac = 0.7; b.yFrac = 0.3; b.wFrac = 0.2; b.hFrac = 0.1
        let template = OverlayTemplate(name: "Two", composition: OverlayComposition(texts: [a, b]))
        var options = WizardOptions()
        options.fixedOverlayTemplate = "Two"
        let edits = WizardFixedOverlay.bakedEdits(options: options, template: template, moving: CGPoint(x: 0, y: 0.5))
        options.fixedOverlayEdits = edits
        let placed = WizardFixedOverlay.designComposition(options: options, template: template)
        #expect(abs((placed.texts[0].yFrac ?? 0) - 0.7) < 0.001)
        #expect(abs((placed.texts[1].yFrac ?? 0) - 0.8) < 0.001)
        #expect(abs((placed.texts[1].xFrac ?? 0) - 0.7) < 0.001, "only moved down")
        // A legacy whole-design position is built in the same way.
        var legacy = WizardOptions()
        legacy.fixedOverlayTemplate = "Two"
        legacy.fixedOverlayPosition = CustomPosition(x: 0.5, y: 0.5).string
        let before = try #require(WizardFixedOverlay.block(options: legacy, templates: [template], totalDuration: 10))
        legacy.fixedOverlayEdits = WizardFixedOverlay.bakedEdits(options: legacy, template: template)
        legacy.fixedOverlayPosition = nil
        let after = try #require(WizardFixedOverlay.block(options: legacy, templates: [template], totalDuration: 10))
        for index in 0..<2 {
            #expect(abs((before.composition.texts[index].yFrac ?? 0) - (after.composition.texts[index].yFrac ?? 0)) < 0.001)
            #expect(abs((before.composition.texts[index].xFrac ?? 0) - (after.composition.texts[index].xFrac ?? 0)) < 0.001)
        }
    }

    /// A headline design stays on top of a cutaway, as the render keeps it.
    @Test func aHeadlineDesignIsNotHiddenUnderBRoll() {
        #expect(RecipePreviewSteps.hiddenUnderBRoll(watermarkIsLogo: true).contains(.headline))
        #expect(!RecipePreviewSteps.hiddenUnderBRoll(watermarkIsLogo: true, headlineIsCard: false).contains(.headline))
    }

    /// The built-in card is centred where it was dropped on the frame.
    @Test func theBuiltInHeadlineIsCentredOnItsPosition() {
        let layout = BrandRenderer.headlineLayout("Big win", brandName: "PG", position: CustomPosition(x: 0.3, y: 0.4).string)
        #expect(abs(layout.rect.midX - 0.3 * Double(BrandRenderer.width)) < 1)
        #expect(abs(layout.rect.midY - 0.4 * Double(BrandRenderer.height)) < 1)
    }

    @Test func customPositionsReadAsAcrossAndDown() {
        #expect(RecipeFields.display(.string("custom:0.5000,0.2000"), key: "headlinePosition") == "Custom · 50% across, 20% down")
        #expect(RecipeFields.display(.null, key: "headlineDuration") == "Whole video")
    }

    /// The dub picker writes the list, then the first language, then (for the
    /// project's languages) the choice, each on its own: what the controls
    /// show is what the recipe keeps.
    @Test func dubLanguageEditsKeepTheListAndTheProjectChoice() {
        var fields: [String: JSONSetting] = ["dubLanguage": .string("es"), "dub": .bool(true), "miniDubLanguage": .string("es"),
                                             "dubLanguages": .array([.string("es"), .string("pt"), .string("fr")])]
        var mini = WizardPresetBridge.miniSettings(from: fields)
        func step(_ change: (inout MiniWizardSettings) -> Void) {
            var next = mini
            change(&next)
            fields = RecipeEditorEdits.applying(next, over: mini, to: fields)
            mini = next
        }
        step { $0.dubLanguages = ["pt", "fr"] }
        step { $0.dubLanguage = "pt" }
        #expect(WizardPresetBridge.dubLanguages(fields["dubLanguages"]) == ["pt", "fr"])
        step { $0.dubLanguagesFrom = LanguageTarget.fromProject }
        step { $0.dubLanguages = ["de"] }
        step { $0.dubLanguage = "de" }
        #expect(fields[WizardPresetBridge.dubLanguagesFromKey]?.string == LanguageTarget.fromProject)
        #expect(WizardPresetBridge.dubLanguages(fields["dubLanguages"]) == ["de"])
        #expect(WizardPresetBridge.miniSettings(from: fields).dubLanguagesFrom == LanguageTarget.fromProject)
    }

    /// Changing how long a contact pause lasts keeps it switched on.
    @Test func aContactPauseLengthKeepsItsSwitch() {
        var fields: [String: JSONSetting] = ["strikeImpactFreeze": .number(0.3), "pauseOnContact": .bool(true),
                                             "pauseOnContactSeconds": .number(0.3)]
        let old = WizardPresetBridge.miniSettings(from: fields)
        var new = old
        new.pauseOnContactSeconds = 0.5
        fields = RecipeEditorEdits.applying(new, over: old, to: fields)
        #expect(fields["pauseOnContact"] == .bool(true))
        #expect(fields["strikeImpactFreeze"] == .number(0.5))
        #expect(RecipeEditorEdits.changedKeys(from: ["strikeImpactFreeze": .number(0.3), "pauseOnContact": .bool(true),
                                                     "pauseOnContactSeconds": .number(0.3)], to: fields)
                == ["strikeImpactFreeze", "pauseOnContactSeconds"])
    }

    /// A recipe without render settings shows the profile's: changing the
    /// quality keeps the canvas it showed.
    @Test func aQualityChangeWithoutRenderSettingsKeepsTheShownCanvas() {
        var base = MiniWizardSettings()
        base.preset = .landscape1080
        let old = WizardPresetBridge.miniSettings(from: [:], base: base)
        var new = old
        new.quality = .compact
        let result = RecipeEditorEdits.applying(new, over: old, to: [:])
        guard case .object(let render)? = result["renderSettings"] else { Issue.record("no render settings"); return }
        #expect(render["preset"] == .string(RenderPreset.landscape1080.rawValue))
        #expect(render["quality"] == .string(EncodeQuality.compact.rawValue))
    }

    /// A Full-wizard recipe without Express's copies: changing and changing
    /// back leaves no change behind.
    @Test func linkedCopiesTheRecipeNeverHadStayOut() {
        let fields: [String: JSONSetting] = ["strikeImpactFreeze": .number(0.3)]
        let start = WizardPresetBridge.miniSettings(from: fields)
        var longer = start
        longer.pauseOnContactSeconds = 0.5
        let changed = RecipeEditorEdits.applying(longer, over: start, to: fields)
        var back = longer
        back.pauseOnContactSeconds = 0.3
        let reverted = RecipeEditorEdits.applying(back, over: longer, to: changed)
        #expect(RecipeEditorEdits.changedKeys(from: fields, to: reverted).isEmpty)
        #expect(RecipeEditorEdits.changedKeys(from: fields, to: changed) == ["strikeImpactFreeze"])
        #expect(reverted["pauseOnContact"] == nil)
        // Off and on again, too.
        var off = start
        off.pauseOnContact = false
        let toggled = RecipeEditorEdits.applying(start, over: off, to: RecipeEditorEdits.applying(off, over: start, to: fields))
        #expect(RecipeEditorEdits.changedKeys(from: fields, to: toggled).isEmpty)
        // An Express recipe's copies read as the one change they are.
        #expect(RecipeEditorEdits.shownChanges(["strikeImpactFreeze", "pauseOnContactSeconds", "dub"]) == ["strikeImpactFreeze", "dub"])
    }
}
