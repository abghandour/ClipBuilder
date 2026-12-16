import Foundation
import Testing
@testable import Clip_Builder

/// docs/Dub-All-Recipes-Plan.md.
@Suite("Every recipe dubs and lip-syncs")
struct RecipeDubAllTests {
    static let date = Date(timeIntervalSince1970: 1_800_000_000)
    static let later = Date(timeIntervalSince1970: 1_800_100_000)

    private func dubsAll(_ settings: [String: JSONSetting]) -> Bool {
        settings["dub"] == .bool(true)
            && settings["dubLanguagesFrom"] == .string("project")
            && settings["lipSync"] == .bool(true)
            && !(settings["dubLanguage"]?.string ?? "").isEmpty
    }

    // MARK: Migration

    @Test func theMigrationSetsTheThreeSettingsAndMovesTheVersionOnce() {
        let plain = VideoRecipe(id: "a", name: "Plain", version: 3,
                                settings: ["addCaptions": .bool(true), "dubLanguage": .string("")], createdAt: Self.date)
        let first = RecipeDubAll.migrated([plain], snapshot: ["es", "ar"], now: Self.later)
        let recipe = first.recipes[0]
        #expect(first.changed == ["a"])
        #expect(dubsAll(recipe.settings))
        #expect(recipe.settings["dubLanguage"] == .string("es"))
        #expect(recipe.settings["miniDubLanguage"] == .string("es"))
        #expect(recipe.settings["dubLanguages"] == .array([.string("es"), .string("ar")]))
        #expect(recipe.settings["addCaptions"] == .bool(true))
        #expect(recipe.version == 4)
        #expect(recipe.updatedAt == Self.later)
        // Again: nothing changes.
        let second = RecipeDubAll.migrated(first.recipes, snapshot: ["fr"], now: Date())
        #expect(second.changed.isEmpty)
        #expect(second.recipes == first.recipes)
    }

    @Test func askedOrLeftOutDubFieldsBecomeSet() {
        let asked = VideoRecipe(id: "b", name: "Asked", settings: ["dubLanguage": .string("pt-BR")],
                                asks: ["dubLanguage", "dub", "lipSync", "targetDurationSeconds"], createdAt: Self.date)
        let migrated = RecipeDubAll.migrated(asked, snapshot: ["es"], now: Self.later)
        #expect(migrated.asks == ["targetDurationSeconds"])
        #expect(dubsAll(migrated.settings))
        // A language the recipe already names stays as the snapshot.
        #expect(migrated.settings["dubLanguages"] == .array([.string("pt-BR")]))

        // Left out: no dub key at all.
        let leftOut = VideoRecipe(id: "c", name: "Left out", settings: [:], createdAt: Self.date)
        let set = RecipeDubAll.migrated(leftOut, snapshot: [], now: Self.later)
        #expect(dubsAll(set.settings))
        #expect(set.settings["dubLanguage"] == .string(DubLanguageChoices.defaultLanguage))

        // Already all set but asked: still migrated, so it is set.
        var askedButSet = set
        askedButSet.asks = ["lipSync"]
        #expect(!RecipeDubAll.isApplied(askedButSet.settings, asks: askedButSet.asks))
        #expect(RecipeDubAll.migrated(askedButSet, snapshot: [], now: Self.later).asks == [])
    }

    @Test func aMigratedRecipeRunsAsAProjectDubWithLipSync() {
        let recipe = RecipeDubAll.migrated(VideoRecipe(id: "d", name: "D", settings: [:], createdAt: Self.date),
                                           snapshot: ["es"], now: Self.later)
        let options = RecipeOptions.options(recipe.settings, profile: Fixtures.brand())
        #expect(options.dubLanguagesFrom == "project")
        #expect(options.lipSync == true)
        #expect(options.effectiveDubLanguages == ["es"])
        let mini = WizardPresetBridge.miniSettings(from: recipe.settings)
        #expect(mini.dub && mini.lipSync)
        #expect(mini.dubLanguagesFrom == "project")
    }

    @Test func aRecipeThatMutesItsSourceIsLeftWithoutADub() {
        let hype = VideoRecipe(id: "m", name: "Music only", version: 2,
                               settings: ["muteSource": .bool(true), "useMusic": .bool(true)], createdAt: Self.date)
        let result = RecipeDubAll.migrated([hype], snapshot: ["es"], now: Self.later)
        #expect(result.changed.isEmpty)
        #expect(result.recipes == [hype])
    }

    @Test func aTeamPassTouchesOnlyRecipesAtTheTeamsVersion() {
        let same = VideoRecipe(id: "same", name: "Same", version: 2, settings: [:], createdAt: Self.date)
        let editedHere = VideoRecipe(id: "edited", name: "Edited here", version: 4, settings: [:], createdAt: Self.date)
        let notTheTeams = VideoRecipe(id: "local", name: "Not the team's", version: 1, settings: [:], createdAt: Self.date)
        let result = RecipeDubAll.migrated([same, editedHere, notTheTeams], snapshot: ["es"], now: Self.later,
                                           teamVersions: ["same": 2, "edited": 3, "gone": 1])
        #expect(result.changed == ["same"])
        #expect(result.recipes[1] == editedHere)
        #expect(result.recipes[2] == notTheTeams)
        // A profile outside a team: every recipe.
        #expect(RecipeDubAll.migrated([same, editedHere, notTheTeams], snapshot: ["es"], now: Self.later).changed.count == 3)
    }

    @Test func aTeamPassWaitsForTheTeamsEditingDefaults() {
        #expect(!RecipeDubAll.teamPassMayRun(blocked: true, hasEditing: true, teamHasEditing: true))
        // The team has editing defaults this Mac has not taken: the engine would be set on this Mac's.
        #expect(!RecipeDubAll.teamPassMayRun(blocked: false, hasEditing: false, teamHasEditing: true))
        #expect(RecipeDubAll.teamPassMayRun(blocked: false, hasEditing: true, teamHasEditing: true))
        // Nobody has any yet: these seed them.
        #expect(RecipeDubAll.teamPassMayRun(blocked: false, hasEditing: false, teamHasEditing: false))
    }

    // MARK: Starters

    @Test func everyStarterDubsIntoTheProjectsLanguagesWithLipSync() {
        for name in RecipeStarters.names {
            let recipe = RecipeStarters.recipe(named: name)
            // A music-only starter mutes the speech: nothing to dub.
            if recipe.map({ RecipeDubAll.mutesSource($0.settings) }) == true {
                #expect(recipe?.settings["dub"] != .bool(true), "\(name)")
                #expect(recipe?.settings["lipSync"] != .bool(true), "\(name)")
                continue
            }
            #expect(recipe.map { dubsAll($0.settings) } == true, "\(name)")
            #expect(recipe.map { RecipeDubAll.isApplied($0.settings, asks: $0.asks) } == true, "\(name)")
        }
        #expect(RecipeStarters.recipe(named: "Fighter Hype").map { RecipeDubAll.mutesSource($0.settings) } == true)
        let added = RecipeStarters.recipe(named: "Quote Card", dubSnapshot: ["ar", "es"])
        #expect(added?.settings["dubLanguages"] == .array([.string("ar"), .string("es")]))
        // A starter naming its own language keeps it as the snapshot.
        #expect(RecipeStarters.recipe(named: "Dubbed to English", dubSnapshot: ["ar"])?.settings["dubLanguage"] == .string("en-US"))
    }

    // MARK: Run rules

    @Test func theSpokenLanguageIsNeitherDubbedNorLipSynced() {
        var options = WizardOptions()
        options.dubLanguage = "es"
        options.dubLanguages = ["es"]
        options.dubLanguagesFrom = "project"
        options.lipSync = true
        let project = ProjectLanguages(spoken: ["en"], dub: ["en-US", "es", "pt-BR"])
        let resolved = LanguageTarget.resolvingProjectDubs(options, project: project, spoken: ["en"])
        #expect(resolved.effectiveDubLanguages == ["es", "pt-BR"])
        let targets = LanguageTarget.all(for: resolved)
        #expect(targets == [.native, .dub("es"), .dub("pt-BR")])
        // The original renders without lip sync; each dub with it.
        #expect(LanguageTarget.options(resolved, for: .native, runIncludesDub: true).lipSync == nil)
        #expect(LanguageTarget.options(resolved, for: .dub("es"), runIncludesDub: true).lipSync == true)

        // Only the spoken language listed: the original only, no lip sync.
        let alone = LanguageTarget.resolvingProjectDubs(options, project: ProjectLanguages(dub: ["en"]), spoken: ["en-US"])
        #expect(alone.effectiveDubLanguages.isEmpty)
        #expect(alone.lipSync == nil)
        #expect(LanguageTarget.all(for: alone) == [.native])
    }

    private func video(_ id: Int64, language: String?, source: VideoLanguage.Source?) -> VideoRecord {
        var video = Fixtures.video(id: id)
        video.language = language
        video.languageSource = source?.rawValue
        return video
    }

    @Test func theSpokenLanguageIsKnownFromEverySource() {
        let two = ProjectLanguages(spoken: ["en-US", "pt-BR"], dub: ["en-US", "pt-BR", "es-ES"])
        // Transcribed or detected, not only chosen by the user.
        for source in [VideoLanguage.Source.user, .transcript, .detected] {
            let spoken = LanguageTarget.runSpokenLanguages(videos: [video(1, language: "pt_BR", source: source)], project: two)
            #expect(spoken == ["pt-BR"], "\(source)")
            #expect(LanguageTarget.runDubLanguages(from: "project", fixed: [], project: two, spoken: spoken) == ["en-US", "es-ES"])
        }
        // Nothing on the video: the active transcript's language.
        let bare = video(2, language: nil, source: nil)
        #expect(LanguageTarget.runSpokenLanguages(videos: [bare], project: two, transcriptLanguages: [2: "en-US"]) == ["en-US"])
        // An Auto profile (no spoken list) with a transcribed English video.
        let auto = ProjectLanguages(dub: ["en-US", "es-ES"])
        let english = video(3, language: "en-US", source: .transcript)
        let spoken = LanguageTarget.runSpokenLanguages(videos: [english], project: auto)
        #expect(LanguageTarget.runDubLanguages(from: "project", fixed: [], project: auto, spoken: spoken) == ["es-ES"])
        // The user's choice wins over a transcript in another language.
        #expect(ProjectLanguageResolver.spokenLanguage(for: video(4, language: "es-ES", source: .user), languages: two,
                                                       transcriptLanguage: "en-US") == "es-ES")
        // Unknown everywhere and several spoken languages: nothing is left out.
        #expect(LanguageTarget.runSpokenLanguages(videos: [bare], project: two).isEmpty)
        // Several videos in one language; in two languages, nothing.
        let pt = [video(5, language: "pt-BR", source: .transcript), video(6, language: "pt-PT", source: .detected)]
        #expect(LanguageTarget.runSpokenLanguages(videos: pt, project: two) == ["pt"])
        #expect(LanguageTarget.runSpokenLanguages(videos: [pt[0], english], project: two).isEmpty)
    }

    @Test func aTranscribedVideosLanguageIsNeitherDubbedNorLipSynced() {
        var options = WizardOptions()
        options.dubLanguage = "en-US"
        options.dubLanguages = ["en-US"]
        options.dubLanguagesFrom = "project"
        options.lipSync = true
        let project = ProjectLanguages(spoken: ["en-US", "pt-BR"], dub: ["en-US", "pt-BR", "es-ES"])
        let spoken = LanguageTarget.runSpokenLanguages(videos: [video(1, language: "pt-BR", source: .transcript)], project: project)
        let resolved = LanguageTarget.resolvingProjectDubs(options, project: project, spoken: spoken)
        #expect(LanguageTarget.all(for: resolved) == [.native, .dub("en-US"), .dub("es-ES")])
        #expect(LanguageTarget.options(resolved, for: .native, runIncludesDub: true).lipSync == nil)
    }

    @Test func theEngineNeverDubsIntoTheReelsOwnLanguage() {
        let targets: [LanguageTarget] = [.native, .dub("pt-BR"), .dub("es")]
        let kept = LanguageTarget.droppingSpoken(targets, spokenCodes: ["pt-BR"])
        #expect(kept.targets == [.native, .dub("es")])
        #expect(kept.dropped == ["pt-BR"])
        // Only that dub asked for: the original renders, without lip sync.
        let alone = LanguageTarget.droppingSpoken([.dub("pt-PT")], spokenCodes: ["pt"])
        #expect(alone.targets == [.native])
        var options = WizardOptions()
        options.lipSync = true
        #expect(LanguageTarget.options(options, for: alone.targets[0], runIncludesDub: false).lipSync == nil)
        // Sources in two languages, or none known: nothing is dropped.
        #expect(LanguageTarget.droppingSpoken(targets, spokenCodes: ["pt-BR", "en"]).targets == targets)
        #expect(LanguageTarget.droppingSpoken(targets, spokenCodes: []).targets == targets)
    }

    // MARK: App defaults

    @Test func elevenV4OnlyWhenTheAccountOffersIt() {
        let current = "eleven_multilingual_v2"
        #expect(DubDefaults.elevenLabsModel(current: current, account: .models(["eleven_v4", current])).model == "eleven_v4")
        #expect(DubDefaults.elevenLabsModel(current: current, account: .models(nil)).model == "eleven_v4")
        let lacking = DubDefaults.elevenLabsModel(current: current, account: .models([current]))
        #expect(lacking.model == current && lacking.reason != nil)
        #expect(lacking.settled)
        let noKey = DubDefaults.elevenLabsModel(current: current, account: .noKey)
        #expect(noKey.model == current && noKey.reason != nil)
        #expect(!noKey.settled)
    }

    @Test func anUnreadableAccountIsAskedAgainLater() {
        let current = "eleven_multilingual_v2"
        // Offline, a server error, a rejected key: nothing is chosen or stamped.
        let errors: [Error] = [URLError(.notConnectedToInternet), ElevenLabsError.http(503), ElevenLabsError.tooManyRequests,
                               ElevenLabsError.keyRejected("Invalid API key")]
        for error in errors {
            let account = DubDefaults.account(after: error)
            guard case .unavailable = account else { Issue.record("\(error) read as known"); continue }
            let choice = DubDefaults.elevenLabsModel(current: current, account: account)
            #expect(choice.model == current && !choice.settled)
            #expect(DubDefaults.modelToSave(choice: choice, startedFrom: current, now: current) == nil)
        }
        // A key without the models permission: known, every model offered.
        let restricted = DubDefaults.account(after: ElevenLabsError.keyRejected("The API key is missing the permission models_read"))
        #expect(restricted == .models(nil))
    }

    @Test func aModelPickedWhileTheCheckWaitedStays() {
        let choice = DubDefaults.elevenLabsModel(current: "eleven_multilingual_v2", account: .models(["eleven_v4"]))
        #expect(DubDefaults.modelToSave(choice: choice, startedFrom: "eleven_multilingual_v2", now: "eleven_multilingual_v2") == "eleven_v4")
        #expect(DubDefaults.modelToSave(choice: choice, startedFrom: "eleven_multilingual_v2", now: "eleven_flash_v2_5") == nil)
    }

    @Test func oldSettingsDecodeWithoutTheDefaultsVersion() throws {
        let old = try JSONDecoder().decode(AIConfig.self, from: Data(#"{"tasks":{}}"#.utf8))
        #expect(old.dubDefaultsVersion == nil)
        #expect(old.elevenLabsDefaultsVersion == nil)
        var config = AIConfig()
        config.dubDefaultsVersion = 1
        config.elevenLabsDefaultsVersion = 1
        let decoded = try JSONDecoder().decode(AIConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.dubDefaultsVersion == 1)
        #expect(decoded.elevenLabsDefaultsVersion == 1)
    }

    // MARK: Team Sync

    @Test func theFlagRidesTheProfileDocumentAndOnlyMovesUp() throws {
        #expect(TeamProfileDocument.keys.contains("recipe_dubs_version"))
        var profile = Fixtures.brand()
        profile.recipeDubsVersion = 1
        let json = try TeamProfileDocument.encode(profile)
        let received = try TeamProfileDocument.applying(json, to: Fixtures.brand())
        #expect(received.recipeDubsVersion == 1)
        // Old profile JSON decodes with no pass.
        let old = try JSONDecoder().decode(BrandProfile.self, from: Data(#"{"profile_name":"Old"}"#.utf8))
        #expect(old.recipeDubsVersion == nil)
        // A team document without the pass is taken as it is: its recipes
        // have not had it, so it runs again on them after the sync
        // (Profile sync rule), never stamped onto them from here.
        let without = try TeamProfileDocument.encode(Fixtures.brand())
        let mine = try TeamProfileDocument.encode(profile)
        #expect(try TeamProfileDocument.adopting(without, into: profile, baseline: mine).profile.recipeDubsVersion == nil)
        #expect(try TeamProfileDocument.applying(without, to: profile).recipeDubsVersion == nil)
        // The team's copy unchanged since this Mac last saw it: the pass
        // run here is this Mac's unsent change, kept for the upload.
        #expect(try TeamProfileDocument.adopting(without, into: profile, baseline: without).profile.recipeDubsVersion == 1)
        // A profile without it (an older build's) takes the team's, as a
        // key it never had, not as an edit.
        let team = try TeamProfileDocument.encode(profile)
        let lowered = try TeamProfileDocument.adopting(team, into: Fixtures.brand(), baseline: team).profile
        #expect(lowered.recipeDubsVersion == 1)
    }

    @Test func aTeammatesNewerDocumentIsTakenWhole() throws {
        var base = Fixtures.brand()
        base.houseStyle = "Old style"
        base.tagline = "Old tagline"
        base.videoRecipes = [VideoRecipe(id: "r", name: "R", version: 1, settings: [:], createdAt: Self.date)]
        // A teammate: a new house style and the recipe edited twice.
        var theirs = base
        theirs.houseStyle = "Team style"
        theirs.videoRecipes = [VideoRecipe(id: "r", name: "R", version: 3, settings: ["dub": .bool(false)], createdAt: Self.date)]
        // This Mac: a new tagline and the recipe edited once.
        var mine = base
        mine.tagline = "My tagline"
        mine.videoRecipes = [VideoRecipe(id: "r", name: "R", version: 2, settings: ["dub": .bool(true)], createdAt: Self.date)]
        let adopted = try TeamProfileDocument.adopting(TeamProfileDocument.encode(theirs), into: mine,
                                                       baseline: TeamProfileDocument.encode(base))
        // Both changed: the teammate's document, whole (Profile sync rule).
        #expect(adopted.replacedLocalEdits)
        let result = adopted.profile
        #expect(result.houseStyle == "Team style")
        #expect(result.tagline == "Old tagline")
        #expect(result.videoRecipes?.first?.version == 3)
        #expect(result.videoRecipes?.first?.settings["dub"] == .bool(false))
    }

    // MARK: Review 9

    @Test func aKeyWithoutTheModelsPermissionAnsweringForbiddenIsKnown() {
        // ElevenLabs answers 403 as a bad request with the same wording.
        let forbidden = DubDefaults.account(after: ElevenLabsError.badRequest("The API key is missing the permission models_read"))
        #expect(forbidden == .models(nil))
        guard case .unavailable = DubDefaults.account(after: ElevenLabsError.badRequest("Invalid text or voice")) else {
            Issue.record("an unrelated bad request read as known")
            return
        }
    }

    @Test func aTeamWithoutRecipesYetPassesEveryRecipe() {
        // `recipeDubsState().teamRecipeVersions` is nil when the team's
        // document has no recipes (synced before 1.173): every recipe.
        let one = VideoRecipe(id: "one", name: "One", version: 1, settings: [:], createdAt: Self.date)
        let two = VideoRecipe(id: "two", name: "Two", version: 1, settings: [:], createdAt: Self.date)
        #expect(RecipeDubAll.migrated([one, two], snapshot: ["es"], now: Self.later, teamVersions: nil).changed == ["one", "two"])
        // An empty map (the team has recipes, none of these) touches none.
        #expect(RecipeDubAll.migrated([one, two], snapshot: ["es"], now: Self.later, teamVersions: [:]).changed.isEmpty)
    }

    @Test func theActiveTranscriptBeatsTheVideosStaleLanguage() {
        let two = ProjectLanguages(spoken: ["en-US", "pt-BR"], dub: ["en-US", "pt-BR"])
        // Stamped from a Portuguese set; the English set is active again.
        let stale = video(1, language: "pt-BR", source: .transcript)
        #expect(ProjectLanguageResolver.spokenLanguage(for: stale, languages: two, transcriptLanguage: "en-US") == "en-US")
        // Detection with no transcript yet still counts.
        let detected = video(2, language: "pt-BR", source: .detected)
        #expect(ProjectLanguageResolver.spokenLanguage(for: detected, languages: two) == "pt-BR")
        // The user's choice beats the transcript; nothing known: the project's one language.
        let chosen = video(3, language: "pt-BR", source: .user)
        #expect(ProjectLanguageResolver.spokenLanguage(for: chosen, languages: two, transcriptLanguage: "en-US") == "pt-BR")
        #expect(ProjectLanguageResolver.spokenLanguage(for: video(4, language: nil, source: nil),
                                                       languages: ProjectLanguages(spoken: ["es-ES"])) == "es-ES")
        // A reel with an untranscribed clip in another language: none is left out.
        let mixed = LanguageTarget.runSpokenLanguages(videos: [video(5, language: nil, source: nil), detected],
                                                      project: two, transcriptLanguages: [5: "en-US"])
        #expect(mixed.isEmpty)
    }

    @Test func aFixedListLosesTheSpokenLanguageBeforeTheRun() {
        var options = WizardOptions()
        options.dubLanguage = "en-US"
        options.dubLanguages = ["en-US", "es-ES"]
        options.lipSync = true
        let resolved = LanguageTarget.resolvingProjectDubs(options, project: ProjectLanguages(), spoken: ["en"])
        #expect(resolved.effectiveDubLanguages == ["es-ES"])
        #expect(LanguageTarget.all(for: resolved) == [.native, .dub("es-ES")])
        // Only the spoken language: the original, no lip sync.
        options.dubLanguages = ["en-US"]
        let alone = LanguageTarget.resolvingProjectDubs(options, project: ProjectLanguages(), spoken: ["en-GB"])
        #expect(alone.effectiveDubLanguages.isEmpty)
        #expect(alone.lipSync == nil)
        // Nothing to leave out: unchanged.
        options.dubLanguages = ["es-ES"]
        options.dubLanguage = "es-ES"
        let kept = LanguageTarget.resolvingProjectDubs(options, project: ProjectLanguages(), spoken: ["en"])
        #expect(kept.effectiveDubLanguages == ["es-ES"])
        #expect(kept.lipSync == true)
    }

    @Test func aRunThatMutesItsSourceHasNoDubs() {
        var options = WizardOptions()
        options.dubLanguage = "es-ES"
        options.dubLanguages = ["es-ES"]
        options.lipSync = true
        options.muteSource = true
        let resolved = LanguageTarget.resolvingProjectDubs(options, project: ProjectLanguages(), spoken: [])
        #expect(LanguageTarget.all(for: resolved) == [.native])
        var express = MiniWizardSettings()
        express.dub = true
        express.dubLanguages = ["es-ES"]
        express.muteSourceAudio = true
        #expect(!express.resolvingProjectDubs(project: ProjectLanguages(), spoken: [], mutesSource: true).dub)
        // Express drops the spoken language from a fixed list too.
        express.muteSourceAudio = false
        express.dubLanguages = ["en-US", "es-ES"]
        #expect(express.resolvingProjectDubs(project: ProjectLanguages(), spoken: ["en"], mutesSource: false).effectiveDubLanguages == ["es-ES"])
        express.dubLanguages = ["en-US"]
        #expect(!express.resolvingProjectDubs(project: ProjectLanguages(), spoken: ["en"], mutesSource: false).dub)
    }

    // MARK: Review 10

    /// A remembered mute on footage that hides the toggle (a podcast after a
    /// fight) plays its sound, so its dubs stay; on a fight it mutes.
    @Test func aHiddenMuteKeepsExpressDubs() {
        var settings = MiniWizardSettings()
        settings.dub = true
        settings.dubLanguagesFrom = LanguageTarget.fromProject
        settings.muteSourceAudio = true
        var podcast = Fixtures.video()
        podcast.videoType = VideoType.podcast.rawValue
        var fight = Fixtures.video()
        fight.videoType = VideoType.fight.rawValue
        let project = ProjectLanguages(dub: ["es-ES", "pt-BR"])
        let talk = MiniWizardFlow(video: podcast)
        #expect(!settings.mutesSource(for: talk))
        let kept = settings.resolvingProjectDubs(project: project, spoken: ["en"], mutesSource: settings.mutesSource(for: talk))
            .effective(for: talk, introAvailable: false, outroAvailable: false)
        #expect(kept.dub && kept.effectiveDubLanguages == ["es-ES", "pt-BR"])
        #expect(!kept.muteSourceAudio)
        let ring = MiniWizardFlow(video: fight)
        #expect(settings.mutesSource(for: ring))
        #expect(!settings.resolvingProjectDubs(project: project, spoken: ["en"], mutesSource: settings.mutesSource(for: ring)).dub)
    }

    /// Nano step 2 says what the run makes: no spoken language in a fixed
    /// list, nothing dubbed with the source muted.
    @Test func nanoLanguagesRowMatchesTheRun() {
        let fixed: [String: JSONSetting] = ["dub": .bool(true), "dubLanguage": .string("en-US"),
                                            "dubLanguages": .array([.string("en-US"), .string("es-ES")])]
        let value = NanoRecipeSummary.languagesValue(fixed, spokenLanguage: "en-GB")
        #expect(value.contains("Spanish dub"))
        #expect(!value.contains("English dub"))
        var muted = fixed
        muted["muteSource"] = .bool(true)
        #expect(NanoRecipeSummary.languagesValue(muted, spokenLanguage: "en-GB").contains("nothing is dubbed"))
    }

    /// Deleting the transcript a video's language was stamped from takes
    /// the stamp with it; a remaining set's language replaces it, and the
    /// user's choice stays.
    @Test func deletingATranscriptSetClearsItsLanguageStamp() async throws {
        let temp = try await TempDatabase()
        let video = try await temp.seedVideo()
        let db = temp.database
        try await db.replaceTranscripts(videoID: video, transcriptionKey: "set-1", language: "pt-BR", isTranslation: false,
            segments: [TranscriptSegment(start: 0, end: 2, text: "Olá")], provider: "apple", model: "m")
        #expect(try await db.video(id: video)?.language == "pt-BR")
        try await db.deleteTranscriptionSets(videoID: video, key: "set-1")
        let cleared = try #require(try await db.video(id: video))
        #expect(cleared.language == nil && cleared.languageSource == nil)
        #expect(try await db.runSpokenLanguages(videoIDs: [video], project: ProjectLanguages(spoken: ["en-US", "pt-BR"])).isEmpty)

        try await db.replaceTranscripts(videoID: video, transcriptionKey: "set-1", language: "pt-BR", isTranslation: false,
            segments: [TranscriptSegment(start: 0, end: 2, text: "Olá")], provider: "apple", model: "m")
        try await db.setVideoLanguage(id: video, language: "en-US", source: .user)
        try await db.deleteTranscriptionSets(videoID: video, key: nil)
        #expect(try await db.video(id: video)?.language == "en-US")
    }
}
