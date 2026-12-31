import Foundation
import Testing
@testable import Clip_Builder

@Suite("Video recipes")
struct VideoRecipeTests {
    static let date = Date(timeIntervalSince1970: 1_800_000_000)

    static func recipe(_ name: String = "Fight Impact", id: String = "r1", settings: [String: JSONSetting] = [:],
                       asks: [String]? = nil) -> VideoRecipe {
        VideoRecipe(id: id, name: name, settings: settings, asks: asks, createdAt: date)
    }

    // MARK: Migration

    @Test("Presets migrate with ids from their names; a Full preset wins over Express of the same name")
    func migration() {
        var mini = MiniWizardSettings()
        mini.captions = true
        mini.music = true
        let express = [MiniWizardPreset(name: " Podcast ", savedAt: Self.date, settings: mini),
                       MiniWizardPreset(name: "Quick", savedAt: Self.date, settings: mini)]
        let wizard = [WizardPreset(name: "podcast", savedAt: Self.date.addingTimeInterval(-10),
                                   settings: ["formatPreset": .string("interview"), "useMusic": .bool(false),
                                              "projectID": .number(4)])]
        let recipes = RecipeMigration.recipes(express: express, wizard: wizard)
        #expect(recipes.map(\.id) == ["preset-podcast", "preset-quick"])
        let podcast = recipes[0]
        #expect(podcast.name == "podcast")
        #expect(podcast.settings["useMusic"] == .bool(false))
        // Express-only answers the Full preset lacks are kept.
        #expect(podcast.settings["addCaptions"] == .bool(true))
        #expect(podcast.settings["projectID"] == nil)
        #expect(podcast.kind == "Interview")
        #expect(podcast.createdAt == Self.date.addingTimeInterval(-10))
        // Two Macs migrating the same presets agree on ids.
        #expect(RecipeMigration.recipes(express: express, wizard: wizard).map(\.id) == recipes.map(\.id))
    }

    @Test("Recipe fields keep the AI instructions that presets drop, and never run fields")
    func recipeFields() {
        let fields = VideoRecipes.recipeFields(["aiInstructions": .string("Open on the knockdown"), "projectID": .number(1),
                                                "recipeID": .string("x"), "captionStyleID": .null, "lookPreset": .null,
                                                "addCaptions": .bool(true), "musicFolder": .null])
        #expect(fields["aiInstructions"] == .string("Open on the knockdown"))
        #expect(fields["projectID"] == nil && fields["recipeID"] == nil)
        #expect(fields["captionStyleID"] == .null)
        #expect(fields["musicFolder"] == nil)
        #expect(VideoRecipes.recipeFields(["aiInstructions": .string("  ")])["aiInstructions"] == nil)
        #expect(WizardPresetStore.presetFields(["aiInstructions": .string("x")])["aiInstructions"] == nil)
    }

    // MARK: Starters

    @Test("Starters follow the content domain and have fixed ids")
    func starters() {
        #expect(RecipeStarters.recipes(contentDomain: "MMA").map(\.name)
                == ["Fight Analysis", "Fight Highlights", "Podcast · Rotating Talker", "Podcast · Split Screen"])
        #expect(RecipeStarters.recipes(contentDomain: "Podcast interviews").map(\.name)
                == ["Podcast · Rotating Talker", "Podcast · Split Screen", "Quote Card"])
        #expect(RecipeStarters.recipes(contentDomain: "").map(\.name) == ["Podcast · Rotating Talker", "Quote Card"])
        #expect(RecipeStarters.id("Podcast · Split Screen") == "starter-podcast-split-screen")
        #expect(RecipeStarters.names.allSatisfy { RecipeStarters.recipe(named: $0) != nil })
        #expect(Set(RecipeStarters.names.map(RecipeStarters.id)).count == RecipeStarters.names.count)
        #expect(RecipeStarters.menuSections.flatMap(\.names).count == RecipeStarters.names.count)
        #expect(abs((RecipeStarters.recipe(named: "Landscape YouTube Clip")?.aspect ?? 0) - 16.0 / 9.0) < 0.01)
        // A newer set adds only what is missing; a deleted starter stays out of `missing` only by version.
        let have = [RecipeStarters.recipe(named: "Fight Highlights")!]
        #expect(RecipeStarters.missing(contentDomain: "MMA", in: have).map(\.name)
                == ["Fight Analysis", "Podcast · Rotating Talker", "Podcast · Split Screen"])
        let quote = RecipeStarters.recipe(named: "Quote Card")
        #expect(quote?.id == "starter-quote-card")
        #expect(abs((quote?.aspect ?? 0) - 1) < 0.001)
        #expect(RecipeStarters.recipes(contentDomain: "BJJ").allSatisfy { $0.asks == ["targetDurationSeconds"] })
        #expect(RecipeDescription.chips(RecipeStarters.recipe(named: "Podcast · Rotating Talker")!.settings).contains("Speaker-focus"))
        #expect(RecipeDescription.chips(RecipeStarters.recipe(named: "Podcast · Split Screen")!.settings).contains("Split-screen"))
        // Framing stored as text matches the same framing read back as an object.
        let split = RecipeStarters.recipe(named: "Podcast · Split Screen")!
        let live = ["framing": JSONSetting.dictionaryValue(Framing(subject: .layout, layout: "Split"))]
        #expect(!RecipeDiff.rows(recipe: split, current: live).contains { $0.key == "framing" })
    }

    // MARK: Diff

    @Test("Changes list only settings the recipe sets, not asked ones, split per render field")
    func diffRows() {
        let recipe = Self.recipe(settings: [
            "addCaptions": .bool(true), "useMusic": .bool(true), "targetDurationSeconds": .number(30),
            "renderSettings": JSONSetting.dictionaryValue(RenderSettings(preset: .portrait1080)),
            "captionStyleID": .null,
        ], asks: ["targetDurationSeconds"])
        var current: [String: JSONSetting] = [
            "addCaptions": .bool(true), "useMusic": .bool(false), "targetDurationSeconds": .number(45),
            "renderSettings": JSONSetting.dictionaryValue(RenderSettings(preset: .square1080)),
            "lookPreset": .string("film"),
        ]
        let rows = RecipeDiff.rows(recipe: recipe, current: current)
        #expect(Set(rows.map(\.key)) == ["useMusic", "renderSettings.preset"])
        #expect(rows.first?.tab == .picture)
        let music = rows.first { $0.key == "useMusic" }!
        #expect(RecipeFields.display(music.recipe, key: music.key) == "On")
        #expect(RecipeFields.display(music.current, key: music.key) == "Off")
        current = RecipeDiff.reverting(music, in: current)
        #expect(current["useMusic"] == .bool(true))
        let reverted = RecipeDiff.revertingAll(recipe: recipe, in: current)
        #expect(RecipeDiff.rows(recipe: recipe, current: reverted).isEmpty)
        #expect(reverted["targetDurationSeconds"] == .number(45))
    }

    @Test("A recipe saved at Normal speed puts a faster one back, and shows it as a change")
    func normalSpeedIsAnAnswer() {
        let saved = VideoRecipes.recipeFields(["reelSpeed": .null, "useMusic": .bool(true)])
        #expect(saved["reelSpeed"] == .null)
        let recipe = Self.recipe(settings: saved)
        let current: [String: JSONSetting] = ["reelSpeed": .number(1.2), "useMusic": .bool(true)]
        let rows = RecipeDiff.rows(recipe: recipe, current: current)
        #expect(rows.map(\.key) == ["reelSpeed"])
        #expect(RecipeFields.display(rows.first?.recipe, key: "reelSpeed") == "Normal")
        #expect(RecipeFields.display(rows.first?.current, key: "reelSpeed") == "1.2×")
        #expect(VideoRecipes.applied(recipe, over: current)["reelSpeed"] == .null)
        // Older recipes do not name a speed: at Normal nothing has changed.
        #expect(RecipeDiff.rows(recipe: recipe, current: ["useMusic": .bool(true)]).isEmpty)
    }

    @Test("Loading a recipe flags only the replaced settings that were set by hand")
    func loadingByHand() {
        let incoming = Self.recipe(settings: [
            "useMusic": .bool(true), "addCaptions": .bool(false), "lookPreset": .string("film"),
            "targetDurationSeconds": .number(30),
        ], asks: ["targetDurationSeconds"])
        // Music was switched off by hand; captions are still the default.
        let baseline: [String: JSONSetting] = ["useMusic": .bool(true), "addCaptions": .bool(true)]
        let current: [String: JSONSetting] = [
            "useMusic": .bool(false), "addCaptions": .bool(true), "targetDurationSeconds": .number(45),
        ]
        let load = RecipeDiff.loading(incoming, over: current, baseline: baseline)
        #expect(Set(load.replaced.map(\.key)) == ["useMusic", "addCaptions", "lookPreset"])
        #expect(load.byHand.map(\.key) == ["useMusic"])
        // Without a baseline nothing is known to be a default.
        #expect(RecipeDiff.loading(incoming, over: current, baseline: nil).byHand.count == 3)
        // Settings that already match are neither replaced nor flagged.
        let matching = VideoRecipes.applied(incoming, over: current)
        #expect(RecipeDiff.loading(incoming, over: matching, baseline: baseline).replaced.isEmpty)
    }

    @Test("Update Recipe takes the changed values and bumps the version")
    func update() {
        let recipe = Self.recipe(settings: ["useMusic": .bool(true), "addCaptions": .bool(true)])
        let updated = RecipeDiff.updating(recipe, from: ["useMusic": .bool(false), "addCaptions": .bool(true)], now: Self.date)
        #expect(updated.version == 2)
        #expect(updated.settings["useMusic"] == .bool(false))
        #expect(updated.updatedAt == Self.date)
        #expect(RecipeDiff.rows(recipe: updated, current: ["useMusic": .bool(false), "addCaptions": .bool(true)]).isEmpty)
    }

    @Test("Applying keeps the asked value when the run already has one")
    func applying() {
        let recipe = Self.recipe(settings: ["useMusic": .bool(true), "targetDurationSeconds": .number(30)],
                                 asks: ["targetDurationSeconds"])
        let applied = VideoRecipes.applied(recipe, over: ["useMusic": .bool(false), "targetDurationSeconds": .number(60), "x": .bool(true)])
        #expect(applied == ["useMusic": .bool(true), "targetDurationSeconds": .number(60), "x": .bool(true)])
        #expect(VideoRecipes.applied(recipe, over: [:])["targetDurationSeconds"] == .number(30))
    }

    // MARK: Description and chips

    @Test("A recipe with no description gets a sentence and chips from its settings")
    func description() {
        let settings: [String: JSONSetting] = [
            "renderSettings": JSONSetting.dictionaryValue(RenderSettings(preset: .portrait1080)),
            "podcastFraming": .string(PodcastFramingMode.splitZoom.rawValue), "addCaptions": .bool(true),
            "nameTags": .bool(true), "useMusic": .bool(true), "targetDurationSeconds": .number(30),
            "includeOutroBumper": .bool(true),
        ]
        #expect(RecipeDescription.sentence(settings)
            == "A 9:16 reel with split-screen framing, word captions and name tags, over music, 30 s long, ending on the outro video.")
        #expect(RecipeDescription.chips(settings) == ["9:16", "Split-screen", "Captions", "Name tags", "Music", "30 s"])
        var recipe = Self.recipe(settings: settings)
        #expect(recipe.shownDescription.hasPrefix("A 9:16 reel"))
        recipe.description = "Ours."
        #expect(recipe.shownDescription == "Ours.")
        #expect(RecipeDescription.sentence([:]) == "A 9:16 reel.")
    }

    // MARK: Moments

    @Test("Moments pick a hook, a spoken moment and the recipe's signature")
    func moments() {
        let candidates: [RecipeMoments.Candidate] = [
            .init(videoID: 1, start: 0, end: 10, favorite: true, score: 5),
            .init(videoID: 1, start: 10, end: 20, score: 9, hasWords: true),
            .init(videoID: 2, start: 0, end: 8, score: 1, strikeTime: 3.5),
            .init(videoID: 2, start: 8, end: 16, score: 2, speakers: 2),
        ]
        let fight = RecipeMoments.moments(for: ["strikeHighlights": .bool(true)], from: candidates)
        #expect(fight.map(\.role) == ["hook", "words", "signature"])
        #expect(fight[0].videoID == 1 && fight[0].time == 1)
        #expect(fight[1].time == 15)
        #expect(fight[2].videoID == 2 && fight[2].time == 3.5)
        let interview = RecipeMoments.moments(for: ["nameTags": .bool(true)], from: candidates)
        #expect(interview[2].time == 12)
        #expect(RecipeMoments.moments(for: [:], from: []).isEmpty)
        // A single scene still gives every role.
        #expect(RecipeMoments.moments(for: [:], from: [candidates[0]]).count == 3)
        #expect(RecipeMoments.moments(for: [:], from: candidates, seed: 1).first?.time != fight.first?.time)
    }

    // MARK: Options and snapshot keys

    @Test("Snapshot options lay the recipe over the profile and skip a stale field")
    func options() {
        var profile = BrandProfile(name: "Test")
        profile.defaultRenderSettings = RenderSettings(preset: .landscape1080)
        let options = RecipeOptions.options(["addCaptions": .bool(true), "captionStyleID": .string("pg"),
                                             "useMusic": .string("not a bool")], profile: profile)
        #expect(options.addCaptions == true)
        #expect(options.captionStyleID == "pg")
        #expect(options.renderSettings.preset == .landscape1080)
        let square = RecipeOptions.options(["renderSettings": JSONSetting.dictionaryValue(RenderSettings(preset: .square1080))], profile: profile)
        #expect(square.renderSettings.preset == .square1080)
    }

    @Test("Snapshot keys are stable and change with the version, moment and file")
    func snapshotKeys() {
        let recipe = Self.recipe(settings: ["b": .bool(true), "a": .number(1)])
        let moment = RecipeMoment(videoID: 1, time: 2, role: "hook")
        func attributes(size: Int, modified: Double) -> (URL) -> [FileAttributeKey: Any]? {
            { _ in [.size: NSNumber(value: size), .modificationDate: Date(timeIntervalSince1970: modified)] }
        }
        let key = RecipeSnapshotKey.make(recipe: recipe, moment: moment, path: "/a.mov", attributes: attributes(size: 10, modified: 5))
        #expect(key == RecipeSnapshotKey.make(recipe: recipe, moment: moment, path: "/a.mov", attributes: attributes(size: 10, modified: 5)))
        var bumped = recipe
        bumped.version = 2
        #expect(key != RecipeSnapshotKey.make(recipe: bumped, moment: moment, path: "/a.mov", attributes: attributes(size: 10, modified: 5)))
        #expect(key != RecipeSnapshotKey.make(recipe: recipe, moment: moment, path: "/a.mov", attributes: attributes(size: 11, modified: 5)))
        #expect(key != RecipeSnapshotKey.make(recipe: recipe, moment: RecipeMoment(videoID: 1, time: 2, role: "words"),
                                              path: "/a.mov", attributes: attributes(size: 10, modified: 5)))
        #expect(RecipeSnapshotKey.stableHash("abc") == "e71fa2190541574b")
    }

    // MARK: Lists and sync

    @Test("Duplicates get a free name and a new id")
    func duplicate() {
        let recipes = [Self.recipe("Fight Impact"), Self.recipe("Fight Impact copy", id: "r2")]
        let copy = VideoRecipes.duplicate(recipes[0], in: recipes)
        #expect(copy.name == "Fight Impact copy 2")
        #expect(copy.id != "r1" && copy.version == 1)
    }

    @Test("Profile JSON round-trips recipes, and older JSON decodes without them")
    func profileRoundTrip() throws {
        var profile = BrandProfile(name: "Shared")
        #expect(profile.videoRecipes == nil)
        profile.videoRecipes = [Self.recipe(settings: ["useMusic": .bool(true)], asks: ["useMusic"])]
        profile.startersVersion = 2
        let decoded = try JSONDecoder().decode(BrandProfile.self, from: JSONEncoder().encode(profile))
        #expect(decoded.videoRecipes == profile.videoRecipes)
        #expect(decoded.startersVersion == 2)
        let document = try TeamProfileDocument.encode(profile)
        #expect(document.contains("\"video_recipes\"") && document.contains("\"starters_version\""))
    }

    @Test("Team adoption never merges recipes: a teammate's newer list replaces a local rename whole")
    func teamMerge() throws {
        var original = BrandProfile(name: "Shared")
        original.videoRecipes = [Self.recipe("Fight Impact", id: "a"), Self.recipe("Interview", id: "b")]
        let baseline = try TeamProfileDocument.encode(original)
        var remote = original
        remote.videoRecipes?.append(Self.recipe("Training", id: "c"))
        remote.startersVersion = 2
        var local = original
        local.videoRecipes?[0].name = "Knockouts"
        local.videoRecipes?[0].version = 2
        local.videoRecipes?.removeAll { $0.id == "b" }
        let adopted = try TeamProfileDocument.adopting(TeamProfileDocument.encode(remote), into: local, baseline: baseline)
        #expect(adopted.replacedLocalEdits)
        let merged = adopted.profile
        let names = merged.videoRecipes?.map(\.name)
        #expect(names == ["Fight Impact", "Interview", "Training"])
        #expect(merged.videoRecipes?.first?.version == 1)
        #expect(merged.startersVersion == 2)
    }

    @Test("Captions written to the wizard's text mode read back as captions")
    func textModeRoundTrip() throws {
        let name = "VideoRecipeTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let profile = BrandProfile(name: "Test")
        AISettingsPreferences.write(["addCaptions": .bool(true), "enableTextOverlays": .bool(false)], kind: .wizard,
                                    scopes: [.options], profileName: "Test", defaults: defaults, recordSnapshot: false)
        let read = AISettingsPreferences.wizard(defaults: defaults, profile: profile)
        #expect(read["addCaptions"] == .bool(true))
        #expect(read["enableTextOverlays"] == .bool(false))
    }

    @Test("A Full recipe applied in Express is not undone by Express's own copies")
    func expressMirrors() throws {
        let recipe = try #require(RecipeStarters.recipe(named: "Fight Highlights"))
        let current = WizardPresetBridge.wizardFields(from: MiniWizardSettings())
        let applied = VideoRecipes.applied(recipe, over: current)
        let express = WizardPresetBridge.miniSettings(from: applied, base: MiniWizardSettings())
        #expect(express.pauseOnContact == true)
        #expect(express.flashOnContact == true)
        let shown = WizardPresetBridge.wizardFields(from: express)
        #expect(RecipeDiff.rows(recipe: recipe, current: shown).filter { $0.key == "strikeImpactFreeze" || $0.key == "strikeFlash" }.isEmpty)
    }

    @Test("Comparing two recipes lists what either one sets")
    func symmetricCompare() throws {
        let fight = try #require(RecipeStarters.recipe(named: "Fight Highlights"))
        let quote = try #require(RecipeStarters.recipe(named: "Quote Card"))
        let keys = Set(RecipeDiff.comparing(quote, fight).map(\.key))
        #expect(keys.contains("strikeHighlights"))
        #expect(keys.contains("targetDurationSeconds"))
        #expect(keys.contains("captionPosition"))
        #expect(RecipeDiff.same(.null, .string("")))
        #expect(RecipeDiff.same(.string(""), nil))
    }

    @Test("Posters decode framing, overlay switch and texts from the stored shapes")
    func optionShapes() throws {
        let split = try #require(RecipeStarters.recipe(named: "Podcast · Split Screen"))
        let options = RecipeOptions.options(split.settings, profile: BrandProfile(name: "Test"))
        #expect(options.framing?.subject == .layout)
        let off = RecipeOptions.options(["fixedOverlayEnabled": .bool(false), "fixedOverlayTemplate": .string("Banner")],
                                        profile: BrandProfile(name: "Test"))
        #expect(off.fixedOverlayTemplate == nil)
        let texts = RecipeOptions.options(["fixedOverlayTemplate": .string("Banner"),
                                           "fixedOverlayTextsJoined": .string(WizardExpressExtras.joinedTexts(["One", "Two"]))],
                                          profile: BrandProfile(name: "Test"))
        #expect(texts.fixedOverlayTexts == ["One", "Two"])
    }

    @Test("An Automatic length is kept as an answer and survives re-applying")
    func automaticLength() throws {
        let recipe = try #require(RecipeStarters.recipe(named: "Podcast · Rotating Talker"))
        let current = VideoRecipes.recipeFields(["targetDurationSeconds": .null, "addCaptions": .bool(true)])
        #expect(current["targetDurationSeconds"] == .null)
        #expect(VideoRecipes.applied(recipe, over: current)["targetDurationSeconds"] == .null)
        #expect(RecipeFields.askable("targetDurationSeconds", .null))
        #expect(!RecipeFields.askable("framing", .string("{}")))
        #expect(!RecipeFields.askable("renderSettings", .object([:])))
    }

    @Test("Writing without caption keys leaves the text mode alone")
    func textModeUntouched() throws {
        let name = "VideoRecipeTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("automatic", forKey: WizardDefaults.textModeKey)
        AISettingsPreferences.write(["useMusic": .bool(true)], kind: .wizard, scopes: [.options],
                                    profileName: "Test", defaults: defaults, recordSnapshot: false)
        #expect(defaults.string(forKey: WizardDefaults.textModeKey) == "automatic")
    }

    @Test("Reverting a Full key keeps the Express copies the recipe stores")
    func revertKeepsCopies() throws {
        var saved = MiniWizardSettings()
        saved.dub = false
        saved.dubLanguage = "pt-BR"
        let recipe = VideoRecipe(name: "Dubless", settings: VideoRecipes.recipeFields(WizardPresetBridge.wizardFields(from: saved)))
        var live = saved
        live.dub = true
        let current = WizardPresetBridge.wizardFields(from: live)
        let reverted = RecipeDiff.revertingAll(recipe: recipe, in: current)
        let express = WizardPresetBridge.miniSettings(from: reverted, base: live)
        #expect(express.dub == false)
        #expect(express.dubLanguage == "pt-BR")
        #expect(RecipeDiff.rows(recipe: recipe, current: WizardPresetBridge.wizardFields(from: express)).isEmpty)
    }

    @Test("Automatic on-screen text reads back without caption keys")
    func automaticTextMode() throws {
        let name = "VideoRecipeTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("automatic", forKey: WizardDefaults.textModeKey)
        let read = AISettingsPreferences.wizard(defaults: defaults, profile: BrandProfile(name: "Test"))
        #expect(read["addCaptions"] == .null)
        #expect(read["enableTextOverlays"] == .null)
        // Remembered and restored, Automatic stays Automatic.
        defaults.set("captions", forKey: WizardDefaults.textModeKey)
        AISettingsPreferences.write(VideoRecipes.recipeFields(read), kind: .wizard, scopes: [.options],
                                    profileName: "Test", defaults: defaults, recordSnapshot: false)
        #expect(defaults.string(forKey: WizardDefaults.textModeKey) == "automatic")
        let recipe = VideoRecipe(name: "Plain", settings: ["addCaptions": .bool(false), "enableTextOverlays": .bool(false)])
        AISettingsPreferences.write(VideoRecipes.applied(recipe, over: read), kind: .wizard, scopes: [.options],
                                    profileName: "Test", defaults: defaults, recordSnapshot: false)
        #expect(defaults.string(forKey: WizardDefaults.textModeKey) == "none")
    }

    @Test("Reverting slow motion clears an Express copy the recipe does not store")
    func revertPartialCopies() throws {
        var saved = MiniWizardSettings()
        saved.slowIntoContact = true
        let recipe = VideoRecipe(name: "Slow", settings: VideoRecipes.recipeFields(WizardPresetBridge.wizardFields(from: saved)))
        #expect(recipe.settings["slowIntoContactStrength"] == nil)
        var live = saved
        live.slowIntoContactStrength = "strong"
        let reverted = RecipeDiff.revertingAll(recipe: recipe, in: WizardPresetBridge.wizardFields(from: live))
        let express = WizardPresetBridge.miniSettings(from: reverted, base: live)
        #expect(RecipeDiff.rows(recipe: recipe, current: WizardPresetBridge.wizardFields(from: express)).isEmpty)
    }

    @Test("An overlay-off recipe clears a pasted overlay template")
    func overlayOffClears() {
        let shaped = RecipeOptions.optionShaped(["fixedOverlayEnabled": .bool(false), "fixedOverlayTextsJoined": .null])
        #expect(shaped["fixedOverlayTemplate"] == .null)
        #expect(shaped["fixedOverlayTexts"] == .null)
    }

    @Test("Captions and headlines update and revert as one text mode")
    func linkedTextMode() throws {
        let name = "VideoRecipeTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let profile = BrandProfile(name: "Test")
        func write(_ fields: [String: JSONSetting]) {
            AISettingsPreferences.write(VideoRecipes.recipeFields(fields), kind: .wizard, scopes: [.options],
                                        profileName: "Test", defaults: defaults, recordSnapshot: false)
        }
        func read() -> [String: JSONSetting] { VideoRecipes.recipeFields(AISettingsPreferences.wizard(defaults: defaults, profile: profile)) }
        // Fight Impact updated while on Automatic, then applied over Captions.
        let fight = try #require(RecipeStarters.recipe(named: "Fight Highlights"))
        defaults.set("automatic", forKey: WizardDefaults.textModeKey)
        let v2 = RecipeDiff.updating(fight, from: read())
        #expect(v2.settings["addCaptions"] == .null)
        defaults.set("captions", forKey: WizardDefaults.textModeKey)
        write(VideoRecipes.applied(v2, over: read()))
        #expect(defaults.string(forKey: WizardDefaults.textModeKey) == "automatic")
        // A recipe saved on Automatic: one row's Revert restores Automatic.
        let auto = VideoRecipe(name: "Auto", settings: ["addCaptions": .null, "enableTextOverlays": .null])
        defaults.set("none", forKey: WizardDefaults.textModeKey)
        for key in ["addCaptions", "enableTextOverlays"] {
            defaults.set("both", forKey: WizardDefaults.textModeKey)
            let row = try #require(RecipeDiff.rows(recipe: auto, current: read()).first { $0.key == key })
            write(RecipeDiff.reverting(row, in: read(), recipe: auto))
            #expect(defaults.string(forKey: WizardDefaults.textModeKey) == "automatic")
        }
        // Headlines left on over Automatic: a null caption beside it reads as off.
        defaults.set("automatic", forKey: WizardDefaults.textModeKey)
        write(VideoRecipes.applied(VideoRecipe(name: "Heads", settings: ["enableTextOverlays": .bool(true)]), over: read()))
        #expect(defaults.string(forKey: WizardDefaults.textModeKey) == "headlines")
        #expect(!RecipeFields.askable("addCaptions", .bool(true)))
        // An Express recipe applied while on Automatic turns captions on.
        defaults.set("automatic", forKey: WizardDefaults.textModeKey)
        let express = VideoRecipe(name: "Express", settings: ["addCaptions": .bool(true)])
        write(VideoRecipes.applied(express, over: read()))
        #expect(defaults.string(forKey: WizardDefaults.textModeKey) == "captions")
    }

    @Test("One control's keys are grouped, and none of them can be asked alone")
    func choiceGroups() {
        #expect(Set(RecipeDiff.choiceGroup("includeHeadline")) == ["includeWatermark", "includeHeadline", "includeOutro"])
        #expect(Set(RecipeDiff.choiceGroup("dub")) == ["dubLanguage", "dub", "miniDubLanguage"])
        #expect(Set(RecipeDiff.choiceGroup("muteSource")) == ["useMusic", "muteSource"])
        #expect(!RecipeFields.askable("useMusic", .bool(true)))
        #expect(!RecipeFields.askable("pauseOnContact", .bool(true)))
        #expect(RecipeFields.askable("nameTags", .bool(true)))
    }

    @Test("Update Recipe with an emptied brief stops setting one")
    func emptiedBrief() {
        let recipe = VideoRecipe(name: "Brief", settings: ["aiInstructions": .string("Open on the knockdown")])
        let updated = RecipeDiff.updating(recipe, from: ["aiInstructions": .string("")])
        #expect(updated.settings["aiInstructions"] == nil)
        #expect(VideoRecipes.applied(updated, over: ["aiInstructions": .string("Focus on takedowns")])["aiInstructions"] == .string("Focus on takedowns"))
    }

    @Test("The Full wizard compares what it can hold")
    func fullHeld() {
        let current: [String: JSONSetting] = ["allowedTransitions": .null]
        let held = AISettingsPreferences.wizardHeld(
            ["dub": .bool(true), "pauseOnContact": .bool(true), "allowedTransitions": .array([.string("crossfade")]),
             "lipSync": .bool(true), "includeWatermark": .bool(false), "includeHeadline": .bool(true), "includeOutro": .bool(true),
             "useMusic": .bool(false), "muteSource": .bool(true), "addCaptions": .bool(true)],
            current: current, pasted: false, lipSyncKey: { false })
        #expect(held["dub"] == nil)
        #expect(held["pauseOnContact"] == nil)
        #expect(held["allowedTransitions"] == .null)
        #expect(held["lipSync"] == .bool(false))
        #expect(held["includeHeadline"] == .bool(false))
        #expect(held["includeOutro"] == .bool(false))
        #expect(held["muteSource"] == .bool(false))
        #expect(held["enableTextOverlays"] == .bool(false))
        let recipe = VideoRecipe(name: "Express", settings: ["dub": .bool(false), "addCaptions": .bool(true)])
        var view = recipe
        let after = AISettingsPreferences.wizardHeld(VideoRecipes.applied(recipe, over: ["addCaptions": .bool(true)]),
                                                     current: ["addCaptions": .bool(true)], pasted: false, lipSyncKey: { nil })
        for key in view.settings.keys { view.settings[key] = after[key] ?? .null }
        #expect(RecipeDiff.rows(recipe: view, current: ["addCaptions": .bool(true), "enableTextOverlays": .bool(false)]).isEmpty)
    }

    @Test("Updating keeps the recipe's other render fields and brings a custom size")
    func updateRenderPatch() throws {
        var render = RenderSettings()
        render.quality = .archival
        let recipe = VideoRecipe(name: "R", settings: ["renderSettings": JSONSetting.dictionaryValue(render)])
        let live: [String: JSONSetting] = ["renderSettings": .object(["preset": .string("custom"), "quality": .string("archival"),
                                                                      "customWidth": .number(1200), "customHeight": .number(1500)])]
        let rows = RecipeDiff.rows(recipe: recipe, current: live)
        #expect(rows.map(\.key) == ["renderSettings.preset"])
        let updated = RecipeDiff.updating(recipe, rows: rows, current: live)
        guard case .object(let object)? = updated.settings["renderSettings"] else { Issue.record("no render settings"); return }
        #expect(object["preset"] == .string("custom"))
        #expect(object["customWidth"] == .number(1200))
        #expect(object["customHeight"] == .number(1500))
        #expect(object["quality"] == .string("archival"))
    }

    @Test("A Full update of a mirrored answer drops the recipe's stale Express copies")
    func fullUpdateDropsCopies() {
        let recipe = VideoRecipe(name: "Dub", settings: ["dubLanguage": .string("es"), "dub": .bool(true), "miniDubLanguage": .string("es")])
        let live: [String: JSONSetting] = ["dubLanguage": .string("pt-BR")]
        let updated = RecipeDiff.updating(recipe, rows: RecipeDiff.rows(recipe: recipe, current: live).filter { $0.key == "dubLanguage" }, current: live)
        #expect(updated.settings["dubLanguage"] == .string("pt-BR"))
        #expect(updated.settings["dub"] == nil)
        #expect(updated.settings["miniDubLanguage"] == nil)
    }

    @Test("Round 9: the starter set never moves down in a team merge")
    func startersVersionMonotonic() throws {
        var local = BrandProfile(name: "Shared")
        local.videoRecipes = [Self.recipe("Fight Impact", id: "a")]
        local.startersVersion = 2
        let baseline = try TeamProfileDocument.encode(local)
        var remote = local
        remote.startersVersion = 1
        remote.tagline = "New tagline"
        let merged = try TeamProfileDocument.adopting(TeamProfileDocument.encode(remote), into: local, baseline: baseline).profile
        #expect(merged.startersVersion == 2)
        #expect(merged.tagline == "New tagline")
    }

    @Test("Round 9: bumper library choices sync; machine paths do not")
    func libraryPathsSync() {
        #expect(!SyncMapping.isLocalField("introBumperLibraryPath"))
        #expect(!SyncMapping.isLocalField("outroBumperLibraryPath"))
        #expect(SyncMapping.isLocalField("introBumperPath"))
        #expect(SyncMapping.isLocalField("logoPath"))
    }

    @Test("Round 9: one row per control, and reverting a copy puts its whole group back")
    func mirrorRowsAndRevert() {
        let recipe = VideoRecipe(name: "Dub", settings: ["dub": .bool(false), "dubLanguage": .string(""), "miniDubLanguage": .null])
        let live: [String: JSONSetting] = ["dub": .bool(true), "dubLanguage": .string("es"), "miniDubLanguage": .string("es")]
        let rows = RecipeDiff.rows(recipe: recipe, current: live)
        #expect(rows.filter { $0.label == "Dub language" }.count == 1)
        #expect(rows.contains { $0.key == "dub" })
        let dubRow = try! #require(rows.first { $0.key == "dub" })
        let reverted = RecipeDiff.reverting(dubRow, in: live, recipe: recipe)
        #expect(reverted["dub"] == .bool(false))
        #expect(reverted["dubLanguage"] == .string(""))
        #expect(RecipeDiff.rows(recipe: recipe, current: reverted).isEmpty)
    }

    @Test("Round 9: a custom size is compared and comes back on revert")
    func customSizeCompared() throws {
        let recipe = VideoRecipe(name: "R", settings: ["renderSettings": .object([
            "preset": .string("custom"), "customWidth": .number(1200), "customHeight": .number(1500), "quality": .string("balanced")])])
        let live: [String: JSONSetting] = ["renderSettings": .object([
            "preset": .string("custom"), "customWidth": .number(1400), "customHeight": .number(1800), "quality": .string("balanced")])]
        let rows = RecipeDiff.rows(recipe: recipe, current: live)
        #expect(Set(rows.map(\.key)) == ["renderSettings.customWidth", "renderSettings.customHeight"])
        let other: [String: JSONSetting] = ["renderSettings": .object([
            "preset": .string("portrait1080"), "customWidth": .number(800), "customHeight": .number(800), "quality": .string("balanced")])]
        let presetRow = try #require(RecipeDiff.rows(recipe: recipe, current: other).first { $0.key == "renderSettings.preset" })
        guard case .object(let back)? = RecipeDiff.reverting(presetRow, in: other, recipe: recipe)["renderSettings"] else {
            Issue.record("no render settings"); return
        }
        #expect(back["preset"] == .string("custom") && back["customWidth"] == .number(1200) && back["customHeight"] == .number(1500))
    }

    @Test("Round 9: the Full wizard's Whole video overlay (0) reads as whole video everywhere")
    func overlayWholeVideo() {
        #expect(RecipeOptions.optionShaped(["fixedOverlayDuration": .number(0)])["fixedOverlayDuration"] == .null)
        let settings = WizardPresetBridge.miniSettings(from: ["fixedOverlayDuration": .number(0)], base: MiniWizardSettings())
        #expect(settings.overlayDuration == nil)
    }

    @Test("Round 9: recipes never carry allowed transitions")
    func noAllowedTransitions() {
        #expect(VideoRecipes.recipeFields(["allowedTransitions": .array([.string("fade")]), "useMusic": .bool(true)]).keys.sorted() == ["useMusic"])
    }

    @Test("Round 10: leaving Custom shows one Format row, not the custom size")
    func leavingCustomOneRow() {
        let recipe = VideoRecipe(name: "R", settings: ["renderSettings": .object([
            "preset": .string("custom"), "customWidth": .number(1200), "customHeight": .number(1500), "quality": .string("balanced")])])
        let live: [String: JSONSetting] = ["renderSettings": .object(["preset": .string("portrait1080"), "quality": .string("balanced")])]
        #expect(RecipeDiff.rows(recipe: recipe, current: live).map(\.key) == ["renderSettings.preset"])
    }

    @Test("Round 10: Whole video overlay reads as such")
    func wholeVideoDisplay() {
        #expect(RecipeFields.display(.null, key: "fixedOverlayDuration") == "Whole video")
        #expect(RecipeFields.display(.number(0), key: "fixedOverlayDuration") == "Whole video")
        #expect(VideoRecipes.recipeFields(["fixedOverlayDuration": .null])["fixedOverlayDuration"] == .null)
    }

    @Test("A stored id shows as its name, never as the id; a custom caption spot reads as percentages")
    func idsShowAsNames() {
        let id = "6C1B0E52-8E3A-4F1A-9C2D-1B2C3D4E5F60"
        #expect(RecipeFields.display(.string(id), key: "captionStyleID", names: ["captionStyleID=\(id)": "Bold Yellow"]) == "Bold Yellow")
        #expect(RecipeFields.display(.string(id.lowercased()), key: "captionStyleID", names: ["captionStyleID=\(id)": "Bold Yellow"]) == "Bold Yellow")
        #expect(RecipeFields.display(.string(id), key: "captionStyleID") == "Style not in this profile")
        #expect(RecipeFields.display(.string("custom:0.5,0.93"), key: "captionPosition") == "Custom · 50% across, 93% down")
    }

    @Test("Round 11: an old app's document without recipes keeps the local ones")
    func mergeKeepsRecipesFromOldClient() throws {
        var local = BrandProfile(name: "Shared")
        local.videoRecipes = [Self.recipe("Fight Impact", id: "a")]
        local.startersVersion = 2
        let baseline = try TeamProfileDocument.encode(local)
        var fields = try #require(JSONSerialization.jsonObject(with: Data(baseline.utf8)) as? [String: Any])
        fields["video_recipes"] = nil
        fields["starters_version"] = nil
        fields["tagline"] = "From an old app"
        let old = try #require(String(data: JSONSerialization.data(withJSONObject: fields), encoding: .utf8))
        let merged = try TeamProfileDocument.adopting(old, into: local, baseline: baseline).profile
        #expect(merged.videoRecipes?.map(\.id) == ["a"])
        #expect(merged.startersVersion == 2)
    }

    @Test("Round 11: no length is stored one way")
    func zeroLengthsAreNull() {
        let fields = VideoRecipes.recipeFields(["fixedOverlayDuration": .number(0), "targetDurationSeconds": .number(0)])
        #expect(fields["fixedOverlayDuration"] == .null)
        #expect(fields["targetDurationSeconds"] == .null)
        #expect(RecipeFields.display(.null, key: "targetDurationSeconds") == "Automatic")
    }

    @Test("Round 11: starters turn off what other starters turn on")
    func startersBaseline() throws {
        let quote = try #require(RecipeStarters.recipe(named: "Quote Card"))
        // Every starter dubs now (docs/Dub-All-Recipes-Plan.md), into the
        // project's languages; the default language is the older builds' snapshot.
        #expect(quote.settings["dubLanguage"] == .string(DubLanguageChoices.defaultLanguage))
        #expect(quote.settings["includeIntroBumper"] == .bool(false))
        #expect(quote.settings["strikeHighlights"] == .bool(false))
        #expect(quote.settings["framing"] != nil)
        let dub = try #require(RecipeStarters.recipe(named: "Dubbed to English"))
        #expect(dub.settings["dubLanguage"] != .string(""))
    }

    @Test("Round 11: framing goes back as joined text")
    func framingStoredShape() throws {
        let joined = JSONSetting.string(Framing().joined)
        let flat = try #require(RecipeFields.flattened(["framing": joined])["framing"])
        #expect(RecipeFields.storedShape("framing", flat) == joined)
    }

    @Test("Round 12: starters' cleared keys survive what the wizard writes")
    func baselineNullsKept() {
        let fields = VideoRecipes.recipeFields(RecipeStarters.baseline)
        for key in ["strikeImpactFreeze", "strikeSlowMotion", "captionPosition"] {
            #expect(fields[key] == .null, "\(key)")
        }
    }

    /// Review 12 #7: the retired caption language is never saved into a
    /// recipe or a preset, whatever an older build left in the settings.
    @Test func retiredCaptionLanguageIsNeverSaved() {
        let settings: [String: JSONSetting] = ["captionLanguage": .string("en"), "addCaptions": .bool(true)]
        #expect(VideoRecipes.recipeFields(settings)["captionLanguage"] == nil)
        #expect(VideoRecipes.recipeFields(["captionLanguage": .null])["captionLanguage"] == nil)
        #expect(WizardPresetStore.presetFields(settings)["captionLanguage"] == nil)
        #expect(VideoRecipes.recipeFields(settings)["addCaptions"] == .bool(true))
        #expect(AISettingsPreferences.wizardKeys["captionLanguage"] == nil)
    }

    /// Review 13 #7: dropping the retired key is not a new version, in the
    /// sheet's confirmation and in its save alike; a copy never carries it.
    @Test func droppingARetiredKeyIsNotANewVersionAndCopiesLeaveItOut() {
        let older = VideoRecipe(id: "old", name: "Older", version: 4,
                                settings: ["captionLanguage": .string("en"), "addCaptions": .bool(true)],
                                asks: ["captionLanguage", "addCaptions"])
        var edited = older
        edited.settings = ["addCaptions": .bool(true)]
        edited.asks = ["addCaptions"]
        #expect(!VideoRecipes.bumpsVersion(from: older, to: edited))
        edited.settings["addCaptions"] = .bool(false)
        #expect(VideoRecipes.bumpsVersion(from: older, to: edited))
        edited.settings["addCaptions"] = .bool(true)
        edited.asks = nil
        #expect(VideoRecipes.bumpsVersion(from: older, to: edited))

        let copy = VideoRecipes.duplicate(older, in: [older])
        #expect(copy.settings == ["addCaptions": .bool(true)])
        #expect(copy.asks == ["addCaptions"])
        #expect(copy.version == 1)
        let onlyRetired = VideoRecipe(id: "r", name: "Retired", settings: ["captionLanguage": .null], asks: ["captionLanguage"])
        #expect(VideoRecipes.duplicate(onlyRetired, in: [onlyRetired]).asks == nil)
    }

    @Test("Round 12: a recipe saved with 0 lengths compares as unset")
    func legacyZeroLengthsCompare() {
        let flat = RecipeFields.flattened(["fixedOverlayDuration": .number(0), "targetDurationSeconds": .number(0)])
        #expect(flat["fixedOverlayDuration"] == .null)
        #expect(flat["targetDurationSeconds"] == .null)
        let recipe = VideoRecipe(id: "z", name: "Zero", settings: ["fixedOverlayDuration": .number(0)])
        #expect(RecipeDiff.rows(recipe: recipe, current: ["fixedOverlayDuration": .null]).isEmpty)
    }

    @Test("Round 12: synced recipes decode the way the seed check reads them")
    func syncedRecipesRoundTrip() throws {
        var profile = BrandProfile(name: "Shared")
        profile.videoRecipes = [Self.recipe("Fight Impact", id: "a")]
        let document = try TeamProfileDocument.encode(profile)
        let fields = try JSONDecoder().decode(SyncMapping.WireRow.self, from: Data(document.utf8))
        let recipes = try #require(fields["video_recipes"])
        let decoded = try JSONDecoder().decode([VideoRecipe].self, from: JSONEncoder().encode(recipes))
        #expect(decoded.map(\.id) == ["a"])
        #expect(abs(decoded[0].createdAt.timeIntervalSince(profile.videoRecipes![0].createdAt)) < 1)
    }

    @Test("A rename or new description draws the same; settings, version or moments do not")
    func drawsLike() {
        let base = Self.recipe(settings: ["addCaptions": .bool(true)])
        var renamed = base
        renamed.name = "Another"
        renamed.description = "Words"
        renamed.setKinds(["Fight", "Training"])
        renamed.updatedAt = Self.date
        #expect(base.drawsLike(renamed))
        var bumped = base
        bumped.version += 1
        #expect(!base.drawsLike(bumped))
        var edited = base
        edited.settings["addCaptions"] = .bool(false)
        #expect(!base.drawsLike(edited))
        var moved = base
        moved.moments = [RecipeMoment(time: 3, role: "hook")]
        #expect(!base.drawsLike(moved))
    }
}
