import Foundation
import Testing
@testable import Clip_Builder

@Suite("Recipe draft")
struct RecipeDraftTests {
    private func recipe(_ settings: [String: JSONSetting] = ["drawnPauses": .bool(true), "targetDurationSeconds": .number(32)],
                        name: String = "Fight", version: Int = 3, asks: [String]? = nil) -> VideoRecipe {
        VideoRecipe(id: "r", name: name, kind: "Fight", version: version, settings: settings, asks: asks,
                    createdAt: Date(timeIntervalSince1970: 0))
    }

    private func saved(_ original: VideoRecipe, _ latest: VideoRecipe? = nil, replacing: Bool = false,
                       _ edit: (inout RecipeDraft) -> Void) throws -> VideoRecipe {
        var draft = RecipeDraft(original)
        edit(&draft)
        guard case .save(let result) = RecipeEditorEdits.save(original: original, latest: latest ?? original,
                                                              draft: draft, replacing: replacing) else {
            throw Problem.notSaved
        }
        return result
    }

    private enum Problem: Error { case notSaved }

    @Test func openingChangesNothing() {
        var original = recipe(asks: ["targetDurationSeconds"])
        original.settings["captionLanguage"] = .string("en") // retired
        original.description = "  Mine. "
        let draft = RecipeDraft(original)
        #expect(draft.changes(from: original).isEmpty)
        #expect(RecipeEditorEdits.save(original: original, latest: original, draft: draft) == .unchanged)
    }

    @Test func detailsAloneKeepTheVersion() throws {
        let result = try saved(recipe()) { $0.name = " Fight Night "; $0.kinds = ["Fight", "Training"]; $0.description = "Mine." }
        #expect(result.version == 3)
        #expect(result.name == "Fight Night")
        #expect(result.kindList == ["Fight", "Training"])
        #expect(result.description == "Mine.")
        #expect(result.settings == recipe().settings)
    }

    @Test func askingAndLeavingOutMakeAVersion() throws {
        let asked = try saved(recipe()) { $0.choose(.ask, for: "targetDurationSeconds") }
        #expect(asked.version == 4)
        #expect(asked.asks == ["targetDurationSeconds"])
        let left = try saved(recipe(asks: ["targetDurationSeconds"])) { $0.choose(.omit, for: "targetDurationSeconds") }
        #expect(left.settings["targetDurationSeconds"] == nil)
        #expect(left.asks == nil, "a left-out setting is not asked")
        #expect(left.version == 4)
    }

    /// Default (null) is still something the recipe sets, so leaving it out counts.
    @Test func leavingOutADefaultIsAChange() throws {
        let original = recipe(["lookPreset": .null, "drawnPauses": .bool(true)])
        let result = try saved(original) { $0.choose(.omit, for: "lookPreset") }
        #expect(result.settings.keys.sorted() == ["drawnPauses"])
    }

    @Test func setBringsALeftOutValueBack() {
        let original = recipe()
        var draft = RecipeDraft(original)
        draft.choose(.omit, for: "targetDurationSeconds")
        #expect(draft.settings["targetDurationSeconds"] == nil)
        draft.choose(.set, for: "targetDurationSeconds")
        #expect(draft.settings["targetDurationSeconds"] == .number(32))
        #expect(draft.changes(from: original).isEmpty)
    }

    @Test func changingALeftOutSettingPutsItBack() {
        var draft = RecipeDraft(recipe())
        draft.choose(.omit, for: "targetDurationSeconds")
        draft.edit { $0["targetDurationSeconds"] = .number(45) }
        #expect(draft.choice("targetDurationSeconds") == .set)
        #expect(draft.settings["targetDurationSeconds"] == .number(45))
    }

    /// A left-out dub changed in the Audio tab: the old list does not come back over the new language.
    @Test func aLeftOutDubDoesNotUndoANewOne() {
        let fields: [String: JSONSetting] = ["dubLanguage": .string("es"), "dub": .bool(true), "miniDubLanguage": .string("es"),
                                             "dubLanguages": .array([.string("es"), .string("pt")])]
        var draft = RecipeDraft(recipe(fields))
        draft.choose(.omit, for: "dubLanguages")
        #expect(draft.settings.isEmpty, "one row, every key of it")
        let old = WizardPresetBridge.miniSettings(from: draft.settings)
        var new = old
        new.dub = true
        new.dubLanguage = "de"
        new.dubLanguages = ["de"]
        draft.edit { $0 = RecipeEditorEdits.applying(new, over: old, to: $0) }
        #expect(WizardPresetBridge.miniSettings(from: draft.settings).effectiveDubLanguages == ["de"])
        #expect(draft.omitted.isEmpty)
    }

    // MARK: A teammate saved meanwhile

    @Test func aRenameGoesOverANewerVersionWithoutAsking() throws {
        var theirs = recipe(version: 4)
        theirs.settings["drawnPauses"] = .bool(false)
        let result = try saved(recipe(), theirs) { $0.name = "Night" }
        #expect(result.name == "Night" && result.version == 4)
        #expect(result.settings["drawnPauses"] == .bool(false), "theirs")
    }

    @Test func theirRenameStaysUnderMySettings() throws {
        let theirs = recipe(name: "Theirs")
        let result = try saved(recipe(), theirs) { $0.edit { $0["drawnPauses"] = .bool(false) } }
        #expect(result.name == "Theirs" && result.version == 4)
    }

    @Test func twoRenamesAsk() throws {
        let original = recipe(), theirs = recipe(name: "Theirs")
        var draft = RecipeDraft(original)
        draft.name = "Mine"
        #expect(RecipeEditorEdits.save(original: original, latest: theirs, draft: draft) == .conflict(theirs))
        #expect(try saved(original, theirs, replacing: true) { $0.name = "Mine" }.name == "Mine")
        // Both to the same name is no conflict.
        draft.name = "Theirs"
        #expect(RecipeEditorEdits.save(original: original, latest: theirs, draft: draft) != .conflict(theirs))
    }

    @Test func asksMergeWithTheirs() throws {
        let theirs = recipe(version: 4, asks: ["drawnPauses"])
        let result = try saved(recipe(), theirs, replacing: true) { $0.choose(.ask, for: "targetDurationSeconds") }
        #expect(result.asks == ["drawnPauses", "targetDurationSeconds"])
        // One they left out cannot be asked.
        let without = recipe(["drawnPauses": .bool(true)], version: 4)
        #expect(try saved(recipe(), without, replacing: true) { $0.choose(.ask, for: "targetDurationSeconds") }.asks == nil)
    }

    @Test func twoKindsOrDescriptionsAskUnlessTheyAgree() {
        let original = recipe()
        func latest(_ kinds: [String], _ description: String?) -> VideoRecipe {
            var latest = original
            latest.setKinds(kinds)
            latest.description = description
            return latest
        }
        func outcome(_ latest: VideoRecipe, _ edit: (inout RecipeDraft) -> Void) -> RecipeEditorEdits.SaveOutcome {
            var draft = RecipeDraft(original)
            edit(&draft)
            return RecipeEditorEdits.save(original: original, latest: latest, draft: draft)
        }
        let sorted = latest(["Podcast"], nil), written = latest(["Fight"], "Theirs.")
        #expect(outcome(sorted) { $0.kinds = ["Interview"] } == .conflict(sorted))
        #expect(outcome(sorted) { $0.kinds = ["Podcast"] } != .conflict(sorted))
        #expect(outcome(written) { $0.description = "Mine." } == .conflict(written))
        #expect(outcome(written) { $0.description = " Theirs. " } != .conflict(written))
        // Both cleared it: one stored blank, the other nothing.
        var own = original
        own.description = "Old."
        var cleared = own
        cleared.description = ""
        var draft = RecipeDraft(own)
        draft.description = nil
        #expect(RecipeEditorEdits.save(original: own, latest: cleared, draft: draft) != .conflict(cleared))
    }

    /// Theirs stored the dub under more keys: leaving it out takes them all.
    @Test func leavingOutTakesTheirCopiesToo() throws {
        let original = recipe(["dubLanguage": .string("es"), "strikeImpactFreeze": .number(0.3), "drawnPauses": .bool(true)])
        let theirs = recipe(["dubLanguage": .string("es"), "dub": .bool(true), "miniDubLanguage": .string("es"),
                             "dubLanguages": .array([.string("es"), .string("pt")]),
                             WizardPresetBridge.dubLanguagesFromKey: .string(LanguageTarget.fromProject),
                             "strikeImpactFreeze": .number(0.3), "pauseOnContact": .bool(true),
                             "pauseOnContactSeconds": .number(0.3), "drawnPauses": .bool(true)], version: 4)
        let result = try saved(original, theirs, replacing: true) {
            $0.choose(.omit, for: "dubLanguage")
            $0.choose(.omit, for: "strikeImpactFreeze")
        }
        #expect(result.settings == ["drawnPauses": .bool(true)])
        #expect(result.version == 5)
    }

    /// My fixed German over their project's languages is fixed German.
    @Test func myDubGoesOverTheirsWhole() throws {
        let theirs = recipe(["drawnPauses": .bool(true), "dubLanguage": .string("es"), "dub": .bool(true),
                             "miniDubLanguage": .string("es"), "dubLanguages": .array([.string("es"), .string("pt")]),
                             WizardPresetBridge.dubLanguagesFromKey: .string(LanguageTarget.fromProject)], version: 4)
        let original = recipe(["drawnPauses": .bool(true)])
        let old = WizardPresetBridge.miniSettings(from: original.settings)
        var new = old
        new.dub = true
        new.dubLanguage = "de"
        new.dubLanguages = ["de"]
        let result = try saved(original, theirs, replacing: true) { draft in
            draft.edit { $0 = RecipeEditorEdits.applying(new, over: old, to: $0) }
        }
        let mini = WizardPresetBridge.miniSettings(from: result.settings)
        #expect(mini.effectiveDubLanguages == ["de"])
        #expect(!LanguageTarget.followsProject(mini.dubLanguagesFrom))
    }

    /// Changing the list of a dub that follows the project keeps it following.
    @Test func aDubEditKeepsItsProjectChoice() throws {
        let from = WizardPresetBridge.dubLanguagesFromKey
        let original = recipe(["dubLanguage": .string("es"), "dubLanguages": .array([.string("es")]),
                               from: .string(LanguageTarget.fromProject)])
        let result = try saved(original) { draft in draft.edit { $0["dubLanguages"] = .array([.string("es"), .string("pt")]) } }
        #expect(LanguageTarget.followsProject(result.settings[from]?.string))
        #expect(WizardPresetBridge.dubLanguages(result.settings["dubLanguages"]) == ["es", "pt"])
    }

    @Test func myContactPauseGoesOverTheirCopies() throws {
        let theirs = recipe(["strikeImpactFreeze": .number(0.3), "pauseOnContact": .bool(true),
                             "pauseOnContactSeconds": .number(0.3)], version: 4)
        let result = try saved(recipe(["strikeImpactFreeze": .number(0.3)]), theirs, replacing: true) { draft in
            draft.edit { $0["strikeImpactFreeze"] = .number(0.6) }
        }
        #expect(WizardPresetBridge.miniSettings(from: result.settings).pauseOnContactSeconds == 0.6)
    }

    // MARK: Settings that go together

    /// A length set to the whole video cannot be asked; back at a number it is asked again.
    @Test func anAskNeedsAValueThatCanBeAsked() throws {
        let original = recipe(["headlineDuration": .number(3)], asks: ["headlineDuration"])
        var draft = RecipeDraft(original)
        draft.edit { $0["headlineDuration"] = .null }
        #expect(draft.choice("headlineDuration") == .set && draft.asked.isEmpty)
        #expect(RecipeEditorEdits.newRecipe(from: original, draft: draft, in: [original]).asks == nil)
        #expect(try saved(original) { $0.edit { $0["headlineDuration"] = .null } }.asks == nil)
        draft.edit { $0["headlineDuration"] = .number(3) }
        #expect(draft.choice("headlineDuration") == .ask)
        #expect(draft.changes(from: original).isEmpty)
    }

    @Test func switchingOneOnBringsItsLinkedSettingsBack() {
        for group in RecipeDiff.linkedGroups {
            let original = recipe(Dictionary(uniqueKeysWithValues: group.map { ($0, JSONSetting.bool(false)) }))
            var draft = RecipeDraft(original)
            draft.choose(.omit, for: group[0])
            #expect(draft.settings.isEmpty)
            draft.edit { $0[group[0]] = .bool(true) }
            #expect(draft.omitted.isEmpty)
            #expect(draft.settings.count == group.count)
            #expect(draft.changes(from: original).settings == [group[0]])
        }
    }

    /// The controls show the linked settings that came back with a change.
    @Test func theControlsShowWhatCameBack() {
        var draft = RecipeDraft(recipe(["useMusic": .bool(true), "muteSource": .bool(true)]))
        draft.choose(.omit, for: "useMusic")
        let old = WizardPresetBridge.miniSettings(from: draft.settings)
        #expect(!old.music && !old.muteSourceAudio)
        var new = old
        new.music = true
        let shown = draft.apply(new, over: old)
        #expect(draft.settings == ["useMusic": .bool(true), "muteSource": .bool(true)])
        #expect(shown.music && shown.muteSourceAudio)
        // The next change starts from what is shown.
        var off = shown
        off.muteSourceAudio = false
        #expect(draft.apply(off, over: shown) == off)
        #expect(draft.settings["muteSource"] == .bool(false))
    }

    /// An ask with nothing to ask stays off when its setting is changed later.
    @Test func aStaleAskDoesNotTurnOn() throws {
        let original = recipe(["headlineDuration": .null, "drawnPauses": .bool(true)], asks: ["headlineDuration", "targetDurationSeconds"])
        var draft = RecipeDraft(original)
        #expect(draft.changes(from: original).isEmpty)
        let edit: (inout [String: JSONSetting]) -> Void = {
            $0["headlineDuration"] = .number(3)
            $0["targetDurationSeconds"] = .number(30)
        }
        draft.edit(edit)
        #expect(draft.asked.isEmpty)
        #expect(try saved(original) { $0.edit(edit) }.asks == nil)
    }

    /// Switches Express saved as off: left out, on, and off again is nothing to save.
    @Test func anOffSwitchPutBackIsNoChange() {
        let original = recipe(["strikeFlash": .null, "flashOnContact": .bool(false), "strikeSlowMotion": .null,
                               "slowIntoContact": .bool(false), "strikeImpactFreeze": .null, "pauseOnContact": .bool(false),
                               "pauseOnContactSeconds": .number(0.5), "dub": .bool(false), "dubLanguage": .string(""),
                               "miniDubLanguage": .string("es")])
        let switches: [(String, (inout MiniWizardSettings, Bool) -> Void)] = [
            ("strikeImpactFreeze", { $0.pauseOnContact = $1 }), ("dubLanguage", { $0.dub = $1 }),
            ("strikeFlash", { $0.flashOnContact = $1 }), ("strikeSlowMotion", { $0.slowIntoContact = $1 }),
        ]
        for (key, flip) in switches {
            var draft = RecipeDraft(original)
            draft.choose(.omit, for: key)
            var shown = WizardPresetBridge.miniSettings(from: draft.settings)
            for value in [true, false] {
                var next = shown
                flip(&next, value)
                shown = draft.apply(next, over: shown)
            }
            #expect(draft.changes(from: original).isEmpty, "\(key): \(draft.changes(from: original))")
        }
    }

    /// The profile dubs by default and the recipe does not say (or leaves it
    /// out): changing the languages gives the recipe a whole dub.
    @Test(arguments: [false, true], [nil, ["es", "pt"]] as [[String]?])
    func changingAProfilesDubGivesTheRecipeALanguage(leftOut: Bool, profileList: [String]?) {
        var base = MiniWizardSettings()
        base.dub = true
        base.dubLanguage = "es"
        base.dubLanguages = profileList
        let changes: [(inout MiniWizardSettings) -> Void] = [
            { $0.dubLanguages = ["es", "fr"] }, { $0.dubLanguagesFrom = LanguageTarget.fromProject },
        ]
        for change in changes {
            var settings: [String: JSONSetting] = ["drawnPauses": .bool(true)]
            if leftOut { settings["dubLanguage"] = .string("es"); settings["dubLanguages"] = .array([.string("es")]) }
            var draft = RecipeDraft(recipe(settings))
            if leftOut { draft.choose(.omit, for: "dubLanguage") }
            let shown = WizardPresetBridge.miniSettings(from: draft.settings, base: base)
            #expect(shown.dub)
            var next = shown
            change(&next)
            _ = draft.apply(next, over: shown)
            #expect(draft.settings["dubLanguage"] == .string("es"))
            #expect(RecipeSaveRules.dubRowKey(draft.fields) != nil)
            // The same without the profile's default.
            let read = WizardPresetBridge.miniSettings(from: draft.settings)
            #expect(read.dub && read.effectiveDubLanguages == next.effectiveDubLanguages)
            #expect(read.dubLanguagesFrom == next.dubLanguagesFrom)
        }
    }

    /// A Full wizard recipe gets the dub, not Express's copies or an empty source.
    @Test func switchingDubOnAddsOnlyTheDub() {
        let original = recipe(["drawnPauses": .bool(true)])
        var draft = RecipeDraft(original)
        let shown = WizardPresetBridge.miniSettings(from: draft.settings)
        var next = shown
        next.dubLanguages = ["fr"]
        next.dubLanguage = "fr"
        next.dub = true
        _ = draft.apply(next, over: shown)
        #expect(draft.settings.keys.sorted() == ["drawnPauses", "dubLanguage", "dubLanguages"])
        #expect(RecipeEditorEdits.newRecipe(from: original, draft: draft, in: [original]).settings == draft.settings)
        // Off again, as the switch does it: the recipe now says no dub.
        var off = next
        off.dub = false
        _ = draft.apply(off, over: next)
        #expect(draft.changes(from: original).settings == ["dubLanguage"])
    }

    /// The profile dubs by default: switching Dub off in a recipe that did
    /// not say is a change, and is saved.
    @Test func switchingAProfilesDubOffIsSaved() throws {
        var base = MiniWizardSettings()
        base.dub = true
        base.dubLanguage = "es"
        let original = recipe(["drawnPauses": .bool(true)])
        let shown = WizardPresetBridge.miniSettings(from: original.settings, base: base)
        var off = shown
        off.dub = false
        let result = try saved(original) { _ = $0.apply(off, over: shown) }
        #expect(result.settings == ["drawnPauses": .bool(true), "dubLanguage": .string("")])
        #expect(result.version == 4)
        #expect(!WizardPresetBridge.miniSettings(from: result.settings, base: base).dub)
    }

    /// A value picked while a switch was on, then switched off again: still off, nothing to save.
    @Test(arguments: [false, true])
    func aValueAnOffSwitchRemembersIsNoChange(leftOutFirst: Bool) {
        let original = recipe(["strikeImpactFreeze": .null, "pauseOnContact": .bool(false), "pauseOnContactSeconds": .number(0.5),
                               "dub": .bool(false), "dubLanguage": .string(""), "miniDubLanguage": .string("es")])
        // One write at a time, as the controls make them.
        let steps: [(String, [(inout MiniWizardSettings) -> Void])] = [
            ("dubLanguage", [{ $0.dubLanguages = ["fr"] }, { $0.dubLanguage = "fr" }, { $0.dub = true }, { $0.dub = false }]),
            ("strikeImpactFreeze", [{ $0.pauseOnContact = true }, { $0.pauseOnContactSeconds = 0.4 }, { $0.pauseOnContact = false }]),
        ]
        for (key, writes) in steps {
            var draft = RecipeDraft(original)
            if leftOutFirst { draft.choose(.omit, for: key) }
            var shown = WizardPresetBridge.miniSettings(from: draft.settings)
            for (index, write) in writes.enumerated() {
                var next = shown
                write(&next)
                shown = draft.apply(next, over: shown)
                // On, it is a change.
                if index == writes.count - 2 { #expect(draft.changes(from: original).bumpsVersion) }
            }
            #expect(draft.changes(from: original).isEmpty, "\(key): \(draft.changes(from: original))")
        }
    }

    /// Left out, then switched back on as it was: nothing to save.
    @Test func puttingALinkedSettingBackIsNoChange() {
        let original = recipe(["dub": .bool(true), "dubLanguage": .string("es"), "miniDubLanguage": .string("es"),
                               "dubLanguages": .array([.string("es")]), "strikeImpactFreeze": .number(0.3),
                               "pauseOnContact": .bool(true), "pauseOnContactSeconds": .number(0.3)])
        let shown = WizardPresetBridge.miniSettings(from: original.settings)
        for key in ["dubLanguage", "strikeImpactFreeze"] {
            var draft = RecipeDraft(original)
            draft.choose(.omit, for: key)
            let without = WizardPresetBridge.miniSettings(from: draft.settings)
            #expect(!draft.changes(from: original).isEmpty)
            draft.edit { $0 = RecipeEditorEdits.applying(shown, over: without, to: $0) }
            #expect(draft.changes(from: original).isEmpty, "\(key): \(draft.changes(from: original))")
        }
    }

    // MARK: Names, descriptions, new recipes

    @Test func aClearedDescriptionStaysBlankWhileEditing() throws {
        var original = recipe()
        original.description = "Mine."
        var draft = RecipeDraft(original)
        draft.description = ""
        #expect(draft.shownDescription.isEmpty)
        #expect(draft.changes(from: original).description)
        #expect(try saved(original) { $0.description = " " }.description == nil)
        // A recipe that follows its settings: clearing the box saves nothing new.
        draft = RecipeDraft(recipe())
        draft.description = ""
        #expect(draft.shownDescription.isEmpty && draft.changes(from: recipe()).isEmpty)
    }

    /// The user's words are kept when a setting change makes the written sentence match them.
    @Test func ownWordsSurviveAMatchingSentence() throws {
        var original = recipe(["addCaptions": .bool(true), "drawnPauses": .bool(true)])
        var without = original.settings
        without["addCaptions"] = .bool(false)
        original.description = RecipeDescription.sentence(without)
        try #require(RecipeDescription.sentence(original.settings) != original.description)
        let result = try saved(original) { $0.edit { $0["addCaptions"] = .bool(false) } }
        #expect(result.description == original.description)
    }

    @Test func namesAreCheckedOnlyWhenChanged() {
        let original = recipe(), other = VideoRecipe(id: "o", name: "Podcast", settings: [:])
        let twin = VideoRecipe(id: "t", name: "Fight", settings: [:])
        var draft = RecipeDraft(original)
        #expect(draft.nameProblem(original: original, in: [original, other, twin]) == nil)
        draft.name = "podcast"
        #expect(draft.nameProblem(original: original, in: [original, other]) != nil)
        draft.name = "  "
        #expect(draft.nameProblem(original: original, in: [original]) != nil)
    }

    @Test func theWrittenDescriptionFollowsTheSettings() throws {
        var draft = RecipeDraft(recipe())
        #expect(draft.shownDescription == RecipeDescription.sentence(draft.settings))
        draft.description = RecipeDescription.sentence(draft.settings)
        #expect(!draft.changes(from: recipe()).description, "the written sentence is not the user's own")
    }

    @Test func aNewRecipeTakesTheDraft() {
        let original = recipe()
        var draft = RecipeDraft(original)
        draft.choose(.ask, for: "targetDurationSeconds")
        draft.choose(.omit, for: "drawnPauses")
        let copy = RecipeEditorEdits.newRecipe(from: original, draft: draft, in: [original])
        #expect(copy.name == "Fight copy" && copy.version == 1 && copy.id != original.id)
        #expect(copy.settings.keys.sorted() == ["targetDurationSeconds"] && copy.asks == ["targetDurationSeconds"])
        draft.name = "Night"
        #expect(RecipeEditorEdits.newRecipe(from: original, draft: draft, in: [original]).name == "Night")
    }

    @Test func theFooterNamesEachChange() {
        let original = recipe()
        var draft = RecipeDraft(original)
        draft.kinds = []
        draft.choose(.ask, for: "targetDurationSeconds")
        draft.choose(.omit, for: "drawnPauses")
        #expect(draft.changes(from: original).labels(asked: draft.asked) == ["Kinds", "Drawn pauses left out", "Length asked each run"])
    }

    // MARK: Tabs with unsaved changes

    /// A position moved on the picture has no row in a tab; Overlays still shows the change.
    @Test(arguments: ["headlinePosition", "watermarkPosition", "nameTagPlacement", "captionPosition", "fixedOverlayEdits"])
    func movingSomethingMarksOverlays(key: String) {
        let original = recipe()
        var draft = RecipeDraft(original)
        draft.edit { $0[key] = .string("custom:0.5,0.5") }
        let changes = draft.changes(from: original)
        #expect(RecipeEditorRows.changedTabs(changes) == [.overlays])
        #expect(!changes.touchesDetails)
    }

    @Test func detailsAreMarkedForNamesAsksAndLeftOuts() {
        let original = recipe()
        let edits: [(inout RecipeDraft) -> Void] = [
            { $0.name = "Night" }, { $0.kinds = [] }, { $0.description = "Mine." },
            { $0.choose(.ask, for: "targetDurationSeconds") }, { $0.choose(.omit, for: "drawnPauses") },
        ]
        for edit in edits {
            var draft = RecipeDraft(original)
            edit(&draft)
            let changes = draft.changes(from: original)
            #expect(changes.touchesDetails && RecipeEditorRows.changedTabs(changes).isEmpty)
        }
        var draft = RecipeDraft(original)
        draft.edit { $0["targetDurationSeconds"] = .number(45) }
        #expect(RecipeEditorRows.changedTabs(draft.changes(from: original)) == [.package])
        #expect(!draft.changes(from: original).touchesDetails)
    }

    /// Reset clears a position the recipe has, and does not put back one it leaves out.
    @Test func resettingAPositionKeepsALeftOutOne() {
        var draft = RecipeDraft(recipe(["captionPosition": .string("top"), "headlinePosition": .string("custom:0.5,0.2")]))
        draft.choose(.omit, for: "captionPosition")
        draft.edit { fields in
            for key in ["captionPosition", "headlinePosition", "watermarkPosition"] {
                RecipeEditorEdits.put(nil, key, in: &fields)
            }
        }
        #expect(draft.choice("captionPosition") == .omit)
        #expect(draft.settings == ["headlinePosition": .null])
        draft.edit { RecipeEditorEdits.put(.string("bottom"), "captionPosition", in: &$0) }
        #expect(draft.settings["captionPosition"] == .string("bottom"))
    }

    @Test func theDubSourceCanBeSwitchedAndBack() {
        let original = recipe(["dub": .bool(true), "dubLanguage": .string("es"), "dubLanguages": .array([.string("es")])])
        let from = WizardPresetBridge.dubLanguagesFromKey
        var draft = RecipeDraft(original)
        draft.edit { $0[from] = .string(LanguageTarget.fromProject) }
        #expect(draft.changes(from: original).bumpsVersion)
        #expect(LanguageTarget.followsProject(draft.settings[from]?.string))
        draft.edit { $0[from] = nil }
        #expect(draft.changes(from: original).isEmpty, "the fixed list was kept")
    }

    // MARK: Edit links

    @Test func editLinksFollowTheVideo() {
        #expect(RecipeEditorRows.tab("targetDurationSeconds", shown: .init()) == .package)
        #expect(RecipeEditorRows.tab("strikeFlash", shown: .init()) == .overlays)
        #expect(RecipeEditorRows.tab("strikeFlash", shown: .init(strikes: false)) == nil)
        #expect(RecipeEditorRows.tab("critiqueLoop", shown: .init()) == nil, "no tab changes it")
    }

    @Test func withoutAVideoOnlyTheReelsRowsHaveLinks() {
        let shown = RecipeEditorRows.Shown(video: false)
        #expect(RecipeEditorRows.rows.keys.filter { RecipeEditorRows.tab($0, shown: shown) != nil }.sorted()
                == ["includeOutro", "targetDurationSeconds"])
        for key in ["headlineDuration", "fixedOverlayDuration", "avoidCaptions"] {
            #expect(RecipeEditorRows.tab(key, shown: .init()) == .overlays)
            #expect(RecipeEditorRows.tab(key, shown: shown) == nil)
        }
    }

    @Test func aRowOfSeveralSettingsIsLeftOutOnlyWhenAllAre() {
        var draft = RecipeDraft(recipe(["strikeImpactFreeze": .number(0.3), "strikeFlash": .bool(true),
                                        "renderSettings": .object(["quality": .string("balanced")])]))
        draft.choose(.omit, for: "strikeFlash")
        draft.choose(.omit, for: "renderSettings")
        #expect(RecipeEditorRows.marks(draft) == ["Canvas": .leftOut, "Quality": .leftOut])
        draft.choose(.omit, for: "strikeImpactFreeze")
        #expect(RecipeEditorRows.marks(draft)["Pause on contact"] == .leftOut)
    }

    @Test func rowsAreMarkedLeftOutOrAsked() {
        var draft = RecipeDraft(recipe())
        draft.choose(.ask, for: "targetDurationSeconds")
        draft.choose(.omit, for: "drawnPauses")
        #expect(RecipeEditorRows.marks(draft) == ["Length": .asked, "Drawings": .leftOut])
    }
}
