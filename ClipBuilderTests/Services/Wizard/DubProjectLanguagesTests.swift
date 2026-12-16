import Foundation
import Testing
@testable import Clip_Builder

/// docs/Dub-Project-Languages-Plan.md, phases 0 and 1.
@Suite("Dub into the project's languages")
struct DubProjectLanguagesTests {
    // MARK: Phase 0: the profile's list

    @Test func oldFootageJSONDecodesAndTheListWinsOverTheOneLanguage() throws {
        let old = try JSONDecoder().decode(FootageDefaults.self, from: Data(#"{"dub_language":"es"}"#.utf8))
        #expect(old.dubLanguages == nil)
        #expect(old.profileDubLanguages == ["es"])

        var footage = FootageDefaults()
        footage.setDubLanguages(["pt-BR", "es", "pt_BR"])
        #expect(footage.dubLanguages == ["pt-BR", "es"])
        #expect(footage.dubLanguage == "pt-BR")
        let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(footage)) as? [String: Any])
        #expect(encoded["dub_languages"] as? [String] == ["pt-BR", "es"])
        #expect(encoded["dub_language"] as? String == "pt-BR")
        #expect(try JSONDecoder().decode(FootageDefaults.self, from: JSONEncoder().encode(footage)) == footage)

        footage.dubLanguage = "fr"
        #expect(footage.profileDubLanguages == ["pt-BR", "es"])
        footage.setDubLanguages([])
        #expect(footage.dubLanguages == nil && footage.dubLanguage == nil && footage.profileDubLanguages.isEmpty)
    }

    @Test func theResolverFallsBackFromTheProjectToTheProfileList() {
        var profile = Fixtures.brand()
        profile.editing = ProfileEditingDefaults()
        profile.editing?.footage.setDubLanguages(["es", "ar"])
        #expect(ProjectLanguageResolver.resolve(project: nil, profile: profile).dub == ["es", "ar"])
        #expect(ProjectLanguageResolver.resolve(project: ProjectLanguages(dub: ["fr"]), profile: profile).dub == ["fr"])
        #expect(LanguageTarget.defaultDubLanguages(project: ProjectLanguages(), profileDubLanguages: ["es", "ar"]) == ["es", "ar"])
    }

    // MARK: Phase 1: the resolver

    @Test func projectListWithTheSpokenLanguageLeftOut() {
        let project = ProjectLanguages(dub: ["es", "en-US", "pt-BR"])
        #expect(LanguageTarget.runDubLanguages(from: "project", fixed: ["fr"], project: project) == ["es", "en-US", "pt-BR"])
        #expect(LanguageTarget.runDubLanguages(from: "project", fixed: ["fr"], project: project, spoken: ["en"]) == ["es", "pt-BR"])
        #expect(LanguageTarget.runDubLanguages(from: nil, fixed: ["fr"], project: project, spoken: ["en"]) == ["fr"])
        #expect(LanguageTarget.runDubLanguages(from: "project", fixed: ["fr"], project: ProjectLanguages()).isEmpty)
        #expect(LanguageTarget.projectHasNoDubs(from: "project", dubOn: true, project: ProjectLanguages(dub: ["en"]), spoken: ["en-US"]))
    }

    @Test func runOptionsResolveOnlyWhenFollowingTheProject() {
        var options = WizardOptions()
        options.dubLanguage = "fr"
        options.dubLanguages = ["fr"]
        options.lipSync = true
        let project = ProjectLanguages(dub: ["es", "pt"])
        #expect(LanguageTarget.resolvingProjectDubs(options, project: project, spoken: []).effectiveDubLanguages == ["fr"])

        options.dubLanguagesFrom = "project"
        let resolved = LanguageTarget.resolvingProjectDubs(options, project: project, spoken: [])
        #expect(resolved.effectiveDubLanguages == ["es", "pt"])
        #expect(resolved.dubLanguage == "es")
        // Each language's copy never reads the project again.
        #expect(LanguageTarget.options(resolved, for: .dub("pt"), runIncludesDub: true).dubLanguagesFrom == nil)

        let none = LanguageTarget.resolvingProjectDubs(options, project: ProjectLanguages(), spoken: [])
        #expect(none.effectiveDubLanguages.isEmpty && none.lipSync == nil)
        #expect(LanguageTarget.all(for: none) == [.native])

        var express = MiniWizardSettings()
        express.dub = true
        express.dubLanguages = ["fr"]
        express.dubLanguagesFrom = "project"
        #expect(express.resolvingProjectDubs(project: project, spoken: [], mutesSource: false).effectiveDubLanguages == ["es", "pt"])
        #expect(!express.resolvingProjectDubs(project: ProjectLanguages(), spoken: [], mutesSource: false).dub)
    }

    // MARK: Phase 1: bridge, diff, revert, old JSON

    @Test func theBridgeRoundTripsTheSource() {
        var settings = MiniWizardSettings()
        settings.dub = true
        settings.dubLanguage = "es"
        settings.dubLanguages = ["es", "pt"]
        settings.dubLanguagesFrom = "project"
        let fields = WizardPresetBridge.wizardFields(from: settings)
        #expect(fields["dubLanguagesFrom"] == .string("project"))
        #expect(WizardPresetBridge.miniSettings(from: fields).dubLanguagesFrom == "project")

        // A preset naming languages without a source is a fixed list.
        var live = settings
        live = WizardPresetBridge.miniSettings(from: ["dubLanguage": .string("fr")], base: live)
        #expect(live.dubLanguagesFrom == nil)
        let overlaid = WizardPresetBridge.overlaying(["dubLanguage": .string("fr")], on: fields)
        #expect(overlaid["dubLanguagesFrom"] == .null)

        // Dub off sends no source.
        settings.dub = false
        #expect(WizardPresetBridge.wizardFields(from: settings)["dubLanguagesFrom"] == .null)
    }

    @Test func theDiffIgnoresTheSnapshotListWhileFollowingTheProject() {
        let recipe = VideoRecipe(id: "r", name: "Dub", settings: [
            "dubLanguage": .string("es"), "dubLanguages": .array([.string("es")]), "dubLanguagesFrom": .string("project"),
        ])
        let otherProject: [String: JSONSetting] = [
            "dubLanguage": .string("fr"), "dubLanguages": .array([.string("fr"), .string("de")]),
            "dubLanguagesFrom": .string("project"),
        ]
        #expect(RecipeDiff.rows(recipe: recipe, current: otherProject).isEmpty)

        let fixed: [String: JSONSetting] = ["dubLanguage": .string("es"), "dubLanguages": .array([.string("es")])]
        let rows = RecipeDiff.rows(recipe: recipe, current: fixed)
        #expect(rows.map(\.key) == ["dubLanguagesFrom"])
        #expect(rows.first?.label == "Dub languages from")
        #expect(RecipeFields.display(rows.first?.recipe, key: "dubLanguagesFrom") == "Project's languages")

        // An old fixed recipe against a live "project" shows the source as a change.
        let old = VideoRecipe(id: "o", name: "Old", settings: ["dubLanguage": .string("es")])
        #expect(RecipeDiff.rows(recipe: old, current: otherProject.merging(["dubLanguage": .string("es")]) { $1 })
            .contains { $0.key == "dubLanguagesFrom" })
    }

    @Test func revertRestoresBothKeysTogether() throws {
        let recipe = VideoRecipe(id: "r", name: "Dub", settings: [
            "dubLanguage": .string("es"), "dubLanguages": .array([.string("es"), .string("pt")]),
            "dubLanguagesFrom": .string("project"),
        ])
        let current: [String: JSONSetting] = ["dubLanguage": .string("fr"), "dubLanguages": .array([.string("fr")])]
        let row = try #require(RecipeDiff.rows(recipe: recipe, current: current).first { $0.key == "dubLanguagesFrom" })
        let reverted = RecipeDiff.reverting(row, in: current, recipe: recipe)
        #expect(reverted["dubLanguagesFrom"] == .string("project"))
        #expect(reverted["dubLanguages"] == recipe.settings["dubLanguages"])
        #expect(reverted["dubLanguage"] == .string("es"))

        // A fixed recipe's language back clears a live "project".
        let fixedRecipe = VideoRecipe(id: "f", name: "Fixed", settings: ["dubLanguage": .string("es")])
        let following: [String: JSONSetting] = ["dubLanguage": .string(""), "dubLanguagesFrom": .string("project")]
        let languageRow = try #require(RecipeDiff.rows(recipe: fixedRecipe, current: following).first { $0.key == "dubLanguage" })
        #expect(RecipeDiff.reverting(languageRow, in: following, recipe: fixedRecipe)["dubLanguagesFrom"] == .null)
    }

    @Test func optionsWithoutTheKeyDecodeAsAFixedList() throws {
        let old = Data(#"{"dubLanguage":"es","dubLanguages":["es","pt"]}"#.utf8)
        let options = try JSONDecoder().decode(WizardOptions.self, from: old)
        #expect(options.dubLanguagesFrom == nil)
        #expect(options.effectiveDubLanguages == ["es", "pt"])
        let express = try JSONDecoder().decode(MiniWizardSettings.self, from: Data(#"{"dub":true,"dubLanguage":"es"}"#.utf8))
        #expect(express.dubLanguagesFrom == nil)

        // Dub off clears the source with the languages.
        let shaped = RecipeOptions.optionShaped(["dubLanguage": .string(""), "dubLanguagesFrom": .string("project")])
        #expect(shaped["dubLanguagesFrom"] == .null)
        var round = WizardOptions()
        round.dubLanguage = "es"
        round.dubLanguagesFrom = "project"
        #expect(try JSONDecoder().decode(WizardOptions.self, from: JSONEncoder().encode(round)).dubLanguagesFrom == "project")
    }

    // MARK: Review fixes (nano-th review4)

    @Test func aResolvedRunNamesItsLanguagesAndNeverResolvesAgain() {
        var options = WizardOptions()
        options.dubLanguage = "es"
        options.dubLanguagesFrom = "project"
        let checked = LanguageTarget.resolvingProjectDubs(options, project: ProjectLanguages(dub: ["es"]), spoken: [])
        #expect(checked.dubLanguagesFrom == nil)
        // The project gained French while a prompt held the run: what was checked is made.
        let later = LanguageTarget.resolvingProjectDubs(checked, project: ProjectLanguages(dub: ["es", "fr"]), spoken: [])
        #expect(later.effectiveDubLanguages == ["es"])

        var express = MiniWizardSettings()
        express.dub = true
        express.dubLanguages = ["es"]
        express.dubLanguagesFrom = "project"
        let held = express.resolvingProjectDubs(project: ProjectLanguages(dub: ["es"]), spoken: [], mutesSource: false)
        #expect(held.dubLanguagesFrom == nil)
        #expect(held.resolvingProjectDubs(project: ProjectLanguages(dub: ["es", "fr"]), spoken: [], mutesSource: false).effectiveDubLanguages == ["es"])
        // Cleared meanwhile: the checked Spanish still dubs.
        #expect(held.resolvingProjectDubs(project: ProjectLanguages(), spoken: [], mutesSource: false).dub)
    }

    @Test func pickingALanguageWhileFollowingAnEmptyProjectPicksOnlyIt() {
        let start = LanguageTarget.pickerToggleStart(followsProject: true, projectList: [], fixed: ["pt-BR"])
        #expect(LanguageTarget.toggling("es", on: true, in: start) == ["es"])
        let fromProject = LanguageTarget.pickerToggleStart(followsProject: true, projectList: ["fr"], fixed: ["pt-BR"])
        #expect(LanguageTarget.toggling("es", on: true, in: fromProject) == ["fr", "es"])
        let fixed = LanguageTarget.pickerToggleStart(followsProject: false, projectList: ["fr"], fixed: ["pt-BR"])
        #expect(LanguageTarget.toggling("es", on: true, in: fixed) == ["pt-BR", "es"])
    }

    @Test func updateRecipeSwitchingToAFixedListDropsTheSnapshot() throws {
        let recipe = VideoRecipe(id: "r", name: "Dub", settings: [
            "dub": .bool(true), "dubLanguage": .string("es"), "miniDubLanguage": .string("es"),
            "dubLanguages": .array([.string("es"), .string("pt-BR")]), "dubLanguagesFrom": .string("project"),
        ])
        let current: [String: JSONSetting] = ["dub": .bool(true), "dubLanguage": .string("fr"), "miniDubLanguage": .string("fr")]
        let rows = RecipeDiff.rows(recipe: recipe, current: current)
        #expect(rows.map(\.key) == ["dubLanguagesFrom"])
        let updated = RecipeDiff.updating(recipe, rows: rows, current: current)
        #expect(updated.settings["dubLanguagesFrom"] == nil)
        #expect(updated.settings["dubLanguages"] == nil)
        #expect(updated.settings["dubLanguage"] == .string("fr"))
        #expect(updated.settings["miniDubLanguage"] == .string("fr"))
        #expect(RecipeDescription.dubLanguages(updated.settings) == ["fr"])
    }

    @Test func updateRecipeSwitchingToProjectsLanguagesStoresTheSource() {
        let recipe = VideoRecipe(id: "r", name: "Dub", settings: [
            "dubLanguage": .string("es"), "dubLanguages": .array([.string("es"), .string("pt-BR")]),
        ])
        let current: [String: JSONSetting] = [
            "dubLanguage": .string("fr"), "dubLanguages": .array([.string("fr")]), "dubLanguagesFrom": .string("project"),
        ]
        let updated = RecipeDiff.updating(recipe, from: current)
        #expect(updated.settings["dubLanguagesFrom"] == .string("project"))
        #expect(updated.settings["dubLanguages"] == .array([.string("fr")]))
        #expect(updated.settings["dubLanguage"] == .string("fr"))
    }

    @Test func loadingAProjectRecipeCountsALanguageSetByHand() {
        let incoming = VideoRecipe(id: "p", name: "Project", settings: [
            "dubLanguage": .string("es"), "dubLanguagesFrom": .string("project"),
        ])
        let baseline: [String: JSONSetting] = ["dubLanguage": .string("es")]
        let edited = RecipeDiff.loading(incoming, over: ["dubLanguage": .string("fr")], baseline: baseline)
        #expect(edited.byHand.map(\.key) == ["dubLanguagesFrom"])
        let untouched = RecipeDiff.loading(incoming, over: ["dubLanguage": .string("es")], baseline: baseline)
        #expect(untouched.replaced.map(\.key) == ["dubLanguagesFrom"] && untouched.byHand.isEmpty)
    }

    @Test func comparingTwoProjectRecipesIgnoresTheirSnapshots() {
        let left = VideoRecipe(id: "l", name: "L", settings: [
            "dubLanguage": .string("es"), "dubLanguages": .array([.string("es")]), "dubLanguagesFrom": .string("project"),
        ])
        let right = VideoRecipe(id: "r", name: "R", settings: [
            "dubLanguage": .string("fr"), "dubLanguages": .array([.string("fr"), .string("de")]),
            "miniDubLanguage": .string("fr"), "dubLanguagesFrom": .string("project"),
        ])
        #expect(RecipeDiff.comparing(left, right).isEmpty)
        let fixed = VideoRecipe(id: "f", name: "F", settings: ["dubLanguage": .string("fr")])
        #expect(RecipeDiff.comparing(left, fixed).map(\.key) == ["dubLanguagesFrom"])
        let otherFixed = VideoRecipe(id: "g", name: "G", settings: ["dubLanguage": .string("de")])
        #expect(RecipeDiff.comparing(fixed, otherFixed).map(\.key) == ["dubLanguage"])
    }

    @Test func comparingProjectAgainstFixedReadsFixedList() {
        let project = VideoRecipe(id: "p", name: "P", settings: [
            "dubLanguage": .string("es"), "dubLanguagesFrom": .string("project"),
        ])
        let fixed = VideoRecipe(id: "f", name: "F", settings: ["dubLanguage": .string("fr")])
        let rows = RecipeDiff.comparing(project, fixed)
        let row = rows.first { $0.key == "dubLanguagesFrom" }
        #expect(row?.recipe == .string("project"))
        #expect(RecipeFields.display(row?.current, key: "dubLanguagesFrom") == "Fixed list")
        let reversed = RecipeDiff.comparing(fixed, project).first { $0.key == "dubLanguagesFrom" }
        #expect(RecipeFields.display(reversed?.recipe, key: "dubLanguagesFrom") == "Fixed list")
        #expect(RecipeFields.display(reversed?.current, key: "dubLanguagesFrom") == "Project's languages")
    }

    @Test func theSaveSheetKeepsTheDubRowWhole() {
        // Replacing a Project's languages recipe from a fixed run: the source does not come back.
        let run: [String: JSONSetting] = ["dubLanguage": .string("fr"), "useMusic": .bool(true)]
        let recipe: [String: JSONSetting] = [
            "dubLanguage": .string("es"), "dubLanguagesFrom": .string("project"), "musicTrack": .string("song"),
        ]
        let fields = RecipeSaveRules.replacingFields(run: run, recipe: recipe)
        #expect(fields["dubLanguagesFrom"] == nil && fields["dubLanguage"] == .string("fr"))
        #expect(fields["musicTrack"] == .string("song"))
        // A run with no dub keeps the recipe's dub as it is.
        #expect(RecipeSaveRules.replacingFields(run: ["useMusic": .bool(true)], recipe: recipe)["dubLanguagesFrom"] == .string("project"))

        // One row for the language, list, copies and source.
        let dubbing: [String: JSONSetting] = [
            "dub": .bool(true), "dubLanguage": .string("es"), "miniDubLanguage": .string("es"),
            "dubLanguages": .array([.string("es"), .string("pt-BR")]), "dubLanguagesFrom": .string("project"),
            "useMusic": .bool(true),
        ]
        #expect(Set(RecipeSaveRules.listedKeys(dubbing.keys, fields: dubbing)) == ["dubLanguages", "useMusic"])
        #expect(Set(RecipeSaveRules.linkedChoiceKeys("dubLanguages", fields: dubbing))
                == ["dub", "dubLanguage", "miniDubLanguage", "dubLanguages", "dubLanguagesFrom"])
        let off: [String: JSONSetting] = ["dub": .bool(false), "dubLanguages": .null, "dubLanguagesFrom": .null]
        #expect(!RecipeSaveRules.listedKeys(off.keys, fields: off).contains("dubLanguages"))

        // Replacing a recipe that stores one language: the run's list row takes its choice, source too.
        let picked = ["dubLanguages": "omit", "dubLanguage": "set", "dub": "set", "miniDubLanguage": "set",
                      "dubLanguagesFrom": "omit", "useMusic": "set"]
        let synced = RecipeSaveRules.syncingDubChoices(picked, fields: dubbing, recipe: ["dubLanguage": .string("es")])
        #expect(synced["dubLanguages"] == "set" && synced["dubLanguagesFrom"] == "set" && synced["useMusic"] == "set")
    }

    @MainActor @Test func profileAnswersNeverReadAnotherProfilesLiveKeys() throws {
        let suite = "wizard-memory-dub-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = Fixtures.brand()
        // Another profile's live answers.
        defaults.set("es", forKey: "wizard.dubLanguage")
        defaults.set("project", forKey: "wizard.dubLanguagesFrom")
        let fresh = WizardMemory.answers(profile: profile, defaults: defaults)
        #expect((fresh["dubLanguage"]?.string ?? "").isEmpty)
        #expect(fresh["dubLanguagesFrom"]?.string == nil)

        defaults.set(AISettingsJSON.encode(["dubLanguage": JSONSetting.string("fr")]),
                     forKey: WizardPresetStore.answersKey(profileName: profile.profileName))
        #expect(WizardMemory.answers(profile: profile, defaults: defaults)["dubLanguage"] == .string("fr"))

        // Restoring this profile's answers, which do not follow the project,
        // takes the other profile's source off.
        WizardMemory.restore(profileName: profile.profileName, defaults: defaults)
        #expect(defaults.string(forKey: "wizard.dubLanguagesFrom") == nil)
        #expect(defaults.string(forKey: "wizard.dubLanguage") == "fr")
    }

    @Test func descriptionsSayProjectsLanguages() {
        let settings: [String: JSONSetting] = ["dubLanguage": .string("es"), "dubLanguagesFrom": .string("project")]
        #expect(RecipeDescription.chips(settings).contains("Project's languages"))
        #expect(RecipeDescription.sentence(settings).contains("dubbed into the project's languages"))
        #expect(NanoRecipeSummary.languagesValue(settings, spokenLanguage: "en", projectDubs: ["es", "pt"])
            .contains("Dubs into this project's languages: "))
    }
}
