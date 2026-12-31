import Foundation
import Testing
@testable import Clip_Builder

@Suite("Language targets")
struct LanguageTargetTests {
    @Test func dubOffMakesTheOriginalAlone() {
        #expect(LanguageTarget.all(for: WizardOptions()) == [.native])
    }

    @Test func everyDubLanguageFollowsTheOriginal() {
        var options = WizardOptions()
        options.dubLanguage = "es"
        options.dubLanguages = ["es", " ar ", "ES", ""]
        #expect(LanguageTarget.all(for: options) == [.native, .dub("es"), .dub("ar")])
    }

    @Test func anOldSingleDubLanguageStillDubs() {
        var options = WizardOptions()
        options.dubLanguage = "pt-BR"
        #expect(options.effectiveDubLanguages == ["pt-BR"])
        #expect(LanguageTarget.all(for: options) == [.native, .dub("pt-BR")])
        #expect(LanguageTarget.legacy(for: options) == [.dub("pt-BR")])
    }

    @Test func orderedPutsTheOriginalFirstWithoutRepeats() {
        #expect(LanguageTarget.ordered([.dub("ar"), .native, .dub("es"), .dub("ar")]) == [.native, .dub("ar"), .dub("es")])
        #expect(LanguageTarget.ordered([.dub("es")]) == [.dub("es")])
        #expect(LanguageTarget.ordered([]) == [.native])
    }

    @Test func eachTargetsCopyClearsTheListSoItNeverLeaksIntoOneRender() {
        var options = WizardOptions()
        options.dubLanguage = "es"
        options.dubLanguages = ["es", "ar"]
        options.lipSync = true
        let arabic = LanguageTarget.options(options, for: .dub("ar"), runIncludesDub: true)
        #expect(arabic.dubLanguage == "ar")
        #expect(arabic.dubLanguages == nil)
        #expect(arabic.lipSync == true)
        #expect(arabic.effectiveCaptionLanguage == "ar")
        let native = LanguageTarget.options(options, for: .native, runIncludesDub: true)
        #expect(native.dubLanguage == nil)
        #expect(native.dubLanguages == nil)
        #expect(native.lipSync == nil)
        #expect(native.effectiveDubLanguages.isEmpty)
        // The original cuts like its dubs: no filler cuts or holds.
        #expect(native.dubbedRun)
        #expect(!LanguageTarget.options(WizardOptions(), for: .native, runIncludesDub: false).dubbedRun)
    }

    @Test func runIncludesDubIsNeverSaved() throws {
        var options = WizardOptions()
        options.runIncludesDub = true
        let decoded = try JSONDecoder().decode(WizardOptions.self, from: JSONEncoder().encode(options))
        #expect(!decoded.runIncludesDub)
    }

    @Test func outputNamesGetTheLanguageOnlyInARunWithADub() {
        #expect(LanguageTarget.outputBase(name: "reel", language: nil, runIncludesDub: false, seconds: 18) == "reel-18s")
        #expect(LanguageTarget.outputBase(name: "reel", language: "es", runIncludesDub: false, seconds: 18) == "reel-18s")
        #expect(LanguageTarget.outputBase(name: "reel", language: "pt-BR", runIncludesDub: true, seconds: 18) == "reel-pt-18s")
        #expect(LanguageTarget.outputBase(name: "reel", language: "en", runIncludesDub: true, seconds: 9) == "reel-en-9s")
        #expect(LanguageTarget.outputBase(name: "reel", language: nil, runIncludesDub: true, seconds: 9) == "reel-9s")
    }

    @Test func statusLineNamesTheLanguage() {
        #expect(LanguageTarget.statusLine(index: 0, count: 3, target: .native, nativeName: "English")
            == "Generating 1 of 3: English (original)")
        #expect(LanguageTarget.statusLine(index: 1, count: 3, target: .dub("es"), nativeName: "English")
            .hasPrefix("Generating 2 of 3: "))
    }

    @Test func dubSwitchStartsOnTheProjectsLanguagesThenTheProfiles() {
        var project = ProjectLanguages()
        project.dub = ["es", "ar"]
        #expect(LanguageTarget.defaultDubLanguages(project: project, profileDubLanguage: "fr") == ["es", "ar"])
        #expect(LanguageTarget.defaultDubLanguages(project: ProjectLanguages(), profileDubLanguage: "fr") == ["fr"])
        #expect(LanguageTarget.defaultDubLanguages(project: nil, profileDubLanguage: nil) == [DubLanguageChoices.defaultLanguage])
    }

    @Test func oldOptionsJSONWithOneDubLanguageDecodes() throws {
        let json = Data(#"{"dubLanguage":"es","addCaptions":true}"#.utf8)
        let options = try JSONDecoder().decode(WizardOptions.self, from: json)
        #expect(options.dubLanguage == "es")
        #expect(options.dubLanguages == nil)
        #expect(options.effectiveDubLanguages == ["es"])
        let listed = try JSONDecoder().decode(WizardOptions.self, from: Data(#"{"dubLanguage":"es","dubLanguages":["es","ar"]}"#.utf8))
        #expect(listed.effectiveDubLanguages == ["es", "ar"])
        #expect(listed.step2.dubLanguages == ["es", "ar"])
    }

    @Test func expressSettingsKeepTheirListAndReadOldPresets() throws {
        let old = try JSONDecoder().decode(MiniWizardSettings.self, from: Data(#"{"dub":true,"dubLanguage":"fr"}"#.utf8))
        #expect(old.dubLanguages == nil)
        #expect(old.effectiveDubLanguages == ["fr"])
        var settings = MiniWizardSettings()
        settings.dub = true
        settings.dubLanguages = ["es", "ar"]
        let round = try JSONDecoder().decode(MiniWizardSettings.self, from: JSONEncoder().encode(settings))
        #expect(round.dubLanguages == ["es", "ar"])
        let step2 = settings.step2Options(base: WizardStep2Options())
        #expect(step2.dubLanguage == "es")
        #expect(step2.dubLanguages == ["es", "ar"])
        settings.dub = false
        #expect(settings.step2Options(base: WizardStep2Options()).dubLanguages == nil)
    }

    @Test func expressRemembersTheList() throws {
        let suite = "LanguageTargetTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = MiniWizardSettings()
        settings.dub = true
        settings.dubLanguage = "es"
        settings.dubLanguages = ["es", "ar"]
        settings.remember(profileName: "Langs", defaults: defaults)
        #expect(MiniWizardSettings.remembered(profile: Fixtures.brand(name: "Langs"), defaults: defaults).dubLanguages == ["es", "ar"])
    }

    @Test func presetBridgeCarriesTheList() {
        var settings = MiniWizardSettings()
        settings.dub = true
        settings.dubLanguage = "es"
        settings.dubLanguages = ["es", "ar"]
        let fields = WizardPresetBridge.wizardFields(from: settings)
        #expect(WizardPresetBridge.miniSettings(from: fields).dubLanguages == ["es", "ar"])
        // A Full answer that sets only the language drops a stale list.
        let overlaid = WizardPresetBridge.overlaying(["dubLanguage": .string("fr")], on: fields)
        #expect(overlaid["dubLanguages"] == nil)
    }

    @Test func expressDubOffSendsNoList() {
        var settings = MiniWizardSettings()
        settings.dub = false
        settings.dubLanguage = "es"
        settings.dubLanguages = ["es", "ar"]
        let fields = WizardPresetBridge.wizardFields(from: settings)
        #expect(fields["dubLanguages"] == .null)
        #expect(WizardPresetBridge.miniSettings(from: fields).dubLanguages == nil)
        #expect(RecipeOptions.options(fields, profile: BrandProfile(name: "Test")).dubbedRun == false)
    }

    @Test func recipeOptionsDropAListWhenDubIsOff() {
        let profile = BrandProfile(name: "Test")
        let list: JSONSetting = .array([.string("es"), .string("ar")])
        #expect(!RecipeOptions.options(["dubLanguage": .string(""), "dubLanguages": list], profile: profile).dubbedRun)
        #expect(!RecipeOptions.options(["dub": .bool(false), "dubLanguage": .string("es"), "dubLanguages": list],
                                       profile: profile).dubbedRun)
        #expect(RecipeOptions.options(["dubLanguage": .string("es"), "dubLanguages": list],
                                      profile: profile).effectiveDubLanguages == ["es", "ar"])
    }

    /// The list is a Full wizard setting of its own: what the wizard holds
    /// keeps the recipe's list, so a changed list shows as a change.
    @Test func fullWizardComparesTheListOnItsOwn() {
        let recipe: [String: JSONSetting] = ["dubLanguage": .string("es"), "dubLanguages": .array([.string("es"), .string("ar")])]
        let current: [String: JSONSetting] = ["dubLanguage": .string("es"), "dubLanguages": .array([.string("es")])]
        let held = AISettingsPreferences.wizardHeld(recipe, current: current, pasted: false, lipSyncKey: { nil })
        #expect(held["dubLanguages"] == recipe["dubLanguages"])
        #expect(Set(RecipeDiff.choiceGroup("dubLanguage")) == ["dubLanguage", "dub", "miniDubLanguage"])
    }

    @Test func anOlderSingleLanguageRecipeReplacesTheSavedList() throws {
        let name = "LanguageTargetTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let profile = BrandProfile(name: "Test")
        AISettingsPreferences.write(["dubLanguage": .string("es"), "dubLanguages": .array([.string("es"), .string("fr")])],
                                    kind: .wizard, scopes: [.options], profileName: "Test", defaults: defaults, recordSnapshot: false)
        #expect(AISettingsPreferences.wizard(defaults: defaults, profile: profile)["dubLanguages"]
                == .array([.string("es"), .string("fr")]))
        AISettingsPreferences.write(["dubLanguage": .string("fr")], kind: .wizard, scopes: [.options], profileName: "Test",
                                    defaults: defaults, recordSnapshot: false)
        #expect(defaults.string(forKey: WizardDubLanguagesStorage.key) == nil)
        #expect(AISettingsPreferences.wizard(defaults: defaults, profile: profile)["dubLanguages"]?.string == nil)
        // Dub off in the Full wizard leaves the saved list, which is not an answer.
        defaults.set(WizardDubLanguagesStorage.encode(["es", "fr"]), forKey: WizardDubLanguagesStorage.key)
        defaults.set("", forKey: "wizard.dubLanguage")
        let off = AISettingsPreferences.wizard(defaults: defaults, profile: profile)
        #expect(WizardPresetBridge.dubLanguages(off["dubLanguages"]) == nil)
    }

    @Test func revertingTheLanguageBringsTheRecipesList() throws {
        let recipe = VideoRecipe(id: "r", name: "Dub",
                                 settings: ["dubLanguage": .string("es"), "dubLanguages": .array([.string("es"), .string("ar")])])
        let current: [String: JSONSetting] = ["dubLanguage": .string("fr"), "dubLanguages": .array([.string("fr")])]
        let row = RecipeDiff.rows(recipe: recipe, current: current).first { $0.key == "dubLanguage" }
        let reverted = RecipeDiff.reverting(try #require(row), in: current, recipe: recipe)
        #expect(reverted["dubLanguage"] == .string("es"))
        #expect(reverted["dubLanguages"] == recipe.settings["dubLanguages"])
    }

    /// Reverting the list alone, while the live language is not in it,
    /// brings the recipe's language too; otherwise the list reads as stale.
    @Test func revertingTheListBringsALanguageFromIt() throws {
        let recipe = VideoRecipe(id: "r", name: "Dub",
                                 settings: ["dubLanguage": .string("es"), "dubLanguages": .array([.string("es"), .string("ar")])])
        let current: [String: JSONSetting] = ["dubLanguage": .string("fr"), "dubLanguages": .array([.string("fr")])]
        let row = RecipeDiff.rows(recipe: recipe, current: current).first { $0.key == "dubLanguages" }
        let reverted = RecipeDiff.reverting(try #require(row), in: current, recipe: recipe)
        #expect(reverted["dubLanguages"] == recipe.settings["dubLanguages"])
        #expect(reverted["dubLanguage"] == .string("es"))
        #expect(WizardDubLanguagesStorage.resolved(json: WizardDubLanguagesStorage.encode(["es", "ar"]),
                                                   single: reverted["dubLanguage"]?.string ?? "") == ["es", "ar"])

        // The live language already in the list stays.
        let arabic: [String: JSONSetting] = ["dubLanguage": .string("ar"), "dubLanguages": .array([.string("ar")])]
        let listRow = RecipeDiff.rows(recipe: recipe, current: arabic).first { $0.key == "dubLanguages" }
        let kept = RecipeDiff.reverting(try #require(listRow), in: arabic, recipe: recipe)
        #expect(kept["dubLanguage"] == .string("ar"))
        #expect(kept["dubLanguages"] == recipe.settings["dubLanguages"])

        // The recipe's language asked at use: the list's first code.
        var asking = recipe
        asking.asks = ["dubLanguage"]
        let askedRow = RecipeDiff.rows(recipe: asking, current: current).first { $0.key == "dubLanguages" }
        let fallback = RecipeDiff.reverting(try #require(askedRow), in: current, recipe: asking)
        #expect(fallback["dubLanguage"] == .string("es"))
    }

    @Test func overlayWordsInDubsReachEveryWizard() throws {
        // Express: a recipe's choice travels through the bridge to the options.
        let express = WizardPresetBridge.miniSettings(from: ["overlayTextLanguage": .string("original")])
        #expect(express.overlayTextLanguage == "original")
        #expect(WizardPresetBridge.wizardFields(from: express)["overlayTextLanguage"] == .string("original"))
        #expect(express.previewOptions(profile: BrandProfile(name: "Test")).overlayTextLanguage == "original")
        #expect(WizardPresetBridge.miniSettings(from: ["overlayTextLanguage": .null], base: express).overlayTextLanguage == nil)
        // Full wizard and pipeline: read from the key a loaded recipe writes.
        let name = "LanguageTargetTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        AISettingsPreferences.write(["overlayTextLanguage": .string("original")], kind: .wizard, scopes: [.options],
                                    profileName: "Test", defaults: defaults, recordSnapshot: false)
        var options = WizardOptions()
        WizardExpressExtras.apply(to: &options, defaults: defaults)
        #expect(options.overlayTextLanguage == "original")
        #expect(!DubOverlayTranslation.translates(options))
    }

    /// A project or recipe may spell a code "pt-br" or "en_US": the menu
    /// lists it once and its toggle works.
    @Test func dubMenuMatchesCodesHoweverTheyAreWritten() {
        #expect(LanguageTarget.sameCode("pt_br", "pt-BR"))
        #expect(LanguageTarget.sameCode("pt-BR", "pt"), "one version per language")
        #expect(!LanguageTarget.sameCode("pt-BR", "es"))
        let choices = LanguageTarget.menuChoices(project: ["en_US", "fr"], offered: ["pt-BR", "en-US", "es"], selected: ["pt-br"])
        #expect(choices == ["fr", "pt-BR", "en-US", "es"])
        #expect(LanguageTarget.toggling("pt-BR", on: true, in: ["pt-br"]) == ["pt-br"])
        #expect(LanguageTarget.toggling("es", on: true, in: ["pt-br"]) == ["pt-br", "es"])
        #expect(LanguageTarget.toggling("pt-BR", on: false, in: ["pt-br", "es"]) == ["es"])
        #expect(LanguageTarget.toggling("pt-BR", on: false, in: ["pt-br"]) == nil)
    }

    @Test func fullWizardListMustStillIncludeTheLanguage() {
        let json = WizardDubLanguagesStorage.encode(["es", "ar"])
        #expect(WizardDubLanguagesStorage.resolved(json: json, single: "es") == ["es", "ar"])
        #expect(WizardDubLanguagesStorage.resolved(json: json, single: "fr") == ["fr"])
        #expect(WizardDubLanguagesStorage.resolved(json: nil, single: "fr") == ["fr"])
        #expect(WizardDubLanguagesStorage.resolved(json: json, single: "").isEmpty)
    }

    @Test func comparisonsSkipLanguageSiblings() {
        var native = Fixtures.generatedVideo(id: 1)
        native.languageGroupID = "g"
        var spanish = Fixtures.generatedVideo(id: 2)
        spanish.languageGroupID = "g"
        let other = Fixtures.generatedVideo(id: 3)
        #expect(WizardComparisonRules.droppingLanguageSiblings([spanish, native, other]).map(\.id) == [1, 3])
    }

    @Test func eachLanguageSavesItsOwnTimeline() {
        #expect(Database.wizardTimelineSourceRunID(selectionTakeID: 4, batchID: "b", recordID: 9, language: nil) == "take:4")
        #expect(Database.wizardTimelineSourceRunID(selectionTakeID: 4, batchID: "b", recordID: 9, language: "es") == "take:4|lang:es")
        #expect(Database.wizardTimelineSourceRunID(selectionTakeID: nil, batchID: nil, recordID: 9, language: "en") == "video-9|lang:en")
    }

    /// A design slot left blank never blocks Dub Review's Apply; an emptied
    /// slot that has words in the original does, naming its language.
    @Test func blankOverlaySlotsNeverBlockTheReview() {
        let originals = ["BIG FIGHT", " ", "TONIGHT"]
        #expect(DubOverlayTranslation.shownSlots(originals: originals) == [0, 2])
        let fine: [String: [String]] = ["es": ["GRAN PELEA", " ", "ESTA NOCHE"], "ar": ["قتال", "", "الليلة"]]
        #expect(DubOverlayTranslation.languagesMissingText(originals: originals, byLanguage: fine, order: ["es", "ar"]).isEmpty)
        var emptied = fine
        emptied["ar"]?[2] = "  "
        #expect(DubOverlayTranslation.languagesMissingText(originals: originals, byLanguage: emptied, order: ["es", "ar"]) == ["ar"])
        // A short list counts its missing slots as empty.
        #expect(DubOverlayTranslation.languagesMissingText(originals: originals, byLanguage: ["fr": ["X"]], order: []) == ["fr"])
    }

    @Test func overlayTranslationParsesOnlyAFullAnswer() {
        #expect(DubOverlayTranslation.parse(#"{"texts":["HOLA","MUNDO"]}"#, count: 2) == ["HOLA", "MUNDO"])
        #expect(DubOverlayTranslation.parse(#"{"texts":["HOLA"]}"#, count: 2) == nil)
        #expect(DubOverlayTranslation.parse(#"{"texts":["HOLA",""]}"#, count: 2) == nil)
        var options = WizardOptions()
        #expect(DubOverlayTranslation.translates(options))
        options.overlayTextLanguage = "original"
        #expect(!DubOverlayTranslation.translates(options))
        let stored = [DubOverlayTranslation.key(text: "HELLO", language: "es"): "HOLA"]
        #expect(DubOverlayTranslation.remembered(texts: ["HELLO", ""], language: "es", in: stored) == ["HOLA", ""])
        // A name split over two slots is shown whole, even when one half is asked for.
        #expect(DubOverlayTranslation.prompt(texts: ["WHITE"], language: "pt-BR", whole: ["DANA", "", "WHITE"]).contains("read as: DANA / WHITE\n"))
        #expect(!DubOverlayTranslation.prompt(texts: ["HELLO"], language: "es", whole: ["HELLO"]).contains("read as"))
        // Only the slot with no words is asked for: a corrected one stays.
        #expect(DubOverlayTranslation.missingSlots(texts: ["HELLO", "", "WORLD"], language: "es", in: stored) == [2])
        #expect(DubOverlayTranslation.missingSlots(texts: ["HELLO", ""], language: "es", in: stored).isEmpty)
        #expect(DubOverlayTranslation.remembered(texts: ["HELLO"], language: "ar", in: stored) == nil)
        // A blank slot is never sent, and stays blank in the merged result.
        #expect(DubOverlayTranslation.merged(["BIG FIGHT", "", "TONIGHT"], shownIndices: [0, 2],
                                             translations: ["GRAN PELEA", "ESTA NOCHE"]) == ["GRAN PELEA", "", "ESTA NOCHE"])
    }

    @Test func multiLanguageReviewSwitchesWithoutLosingLines() {
        let spanish = DubPreparation.Prepared(document: TimelineDocument(), settings: DubSettings(language: "es"),
                                              lines: [], slots: [:], overlaps: [])
        let arabic = DubPreparation.Prepared(document: TimelineDocument(), settings: DubSettings(language: "ar"),
                                             lines: [], slots: [:], overlaps: [])
        var review = DubReview(languages: [spanish, arabic], target: .beforeRender, profileGeneration: 1)
        #expect(review.language == "es")
        review = review.showing("ar")
        #expect(review.prepared.settings.language == "ar")
        review.prepared.settings.voices = ["a": "voice"]
        #expect(review.preparedFor("ar")?.settings.voices == ["a": "voice"])
        #expect(review.preparedFor("es")?.settings.voices.isEmpty == true)
        #expect(DubReview(prepared: spanish, target: .beforeRender, profileGeneration: 1).isMultiLanguage == false)
    }
}
