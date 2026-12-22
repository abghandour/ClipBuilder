import Foundation
import Testing
@testable import Clip_Builder

@Suite("Nano reel")
struct NanoReelTests {
    private let a = NanoClip(start: 0, end: 5), b = NanoClip(start: 10, end: 12), c = NanoClip(start: 20, end: 24)

    @Test func editsUndoAndRedo() {
        var draft = NanoDraft()
        draft.add(a); draft.add(b)
        #expect(draft.duration == 7)
        #expect(draft.number(of: b.id) == 2)
        draft.undo()
        #expect(draft.clips == [a])
        draft.redo()
        #expect(draft.clips == [a, b])
        draft.remove(a.id)
        #expect(!draft.canRedo)
        #expect(draft.clips == [b])
    }

    @Test func unchangedOrUnplayableEditsAddNoUndoStep() {
        var draft = NanoDraft(clips: [a])
        let changed = [draft.add(NanoClip(start: 4, end: 4)), draft.move(a.id, by: 1), draft.trim(a.id, to: 3...3)]
        #expect(changed == [false, false, false])
        #expect(!draft.canUndo)
    }

    @Test func movesAndTrims() {
        var draft = NanoDraft(clips: [a, b, c])
        draft.move(c.id, onto: a.id)
        #expect(draft.clips.map(\.id) == [c.id, a.id, b.id])
        draft.move(c.id, onto: b.id)
        #expect(draft.clips.map(\.id) == [a.id, b.id, c.id])
        draft.trim(b.id, to: 11...11.4)
        #expect(draft.clips[1].range == 11...11.4)
    }

    @Test func planKeepsOrderAndCutsHard() {
        let plan = NanoPlan.plan(clips: [c, a], sceneIDs: [7, 8], name: "Reel", headline: nil)
        #expect(plan.clips.map(\.sceneID) == [7, 8])
        #expect(plan.clips.map(\.start) == [20, 0])
        #expect(plan.transitions == ["cut"])
        #expect(plan.headline == nil)
    }

    @Test func recipeMusicAndHeadlineReachTheRender() {
        let profile = Fixtures.brand()
        let recipe = VideoRecipe(name: "Loud", settings: ["useMusic": .bool(true), "musicTrack": .string("drums"),
                                                          "includeHeadline": .bool(true), "targetDurationSeconds": .number(30)])
        let settings = NanoSettings.plain(profile: profile).applying(recipe, profile: profile)
        #expect(settings.targetSeconds == 30)
        let options = settings.options(profile: profile, conversational: true)
        #expect(options.useMusic)
        #expect(options.musicTrack == "drums")
        #expect(options.includeHeadline)
        #expect(options.recipeID == recipe.id)
        #expect(options.formatPreset == "podcast")
        #expect(options.targetDurationSeconds == nil)
    }

    @Test func plainLookSwitchesNothingOn() {
        let profile = Fixtures.brand()
        let options = NanoSettings.plain(profile: profile).options(profile: profile, conversational: false)
        #expect(!options.useMusic)
        #expect(!options.includeHeadline)
        #expect(!options.includeOutro)
        #expect(!options.addCaptions)
        #expect(!options.critiqueLoop)
    }

    @Test func settingsStayUnderTheirOwnKey() throws {
        let suite = "NanoReelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = NanoSettings()
        settings.set("useMusic", .bool(true))
        settings.remember(profileName: "P", defaults: defaults)
        let keys = defaults.persistentDomain(forName: suite)?.keys.map { $0 } ?? []
        #expect(keys == ["neo.P.settings"])
    }

    @Test func aVideosOwnLengthIsRememberedPerVideoAndLeavesTheRecipe() throws {
        let suite = "NanoReelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func length(_ project: Int64, _ video: Int64) -> Double? {
            NanoSettings.rememberedLength(profileName: "P", projectID: project, videoID: video, defaults: defaults)
        }
        NanoSettings.rememberLength(45, profileName: "P", projectID: 1, videoID: 7, defaults: defaults)
        #expect(length(1, 7) == 45)
        #expect(length(1, 8) == nil)
        #expect(length(2, 7) == nil)

        let nano = NanoModel()
        nano.settings.set("targetDurationSeconds", .number(30))
        #expect(nano.targetSeconds == 30)
        nano.customLength = length(1, 7)
        #expect(nano.targetSeconds == 45)
        #expect(nano.settings.targetSeconds == 30)

        NanoSettings.rememberLength(nil, profileName: "P", projectID: 1, videoID: 7, defaults: defaults)
        #expect(length(1, 7) == nil)
        #expect(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
    }

    @Test func headlineAndOverlaySlotOneAreOneValue() {
        let profile = Fixtures.brand()
        var settings = NanoSettings.plain(profile: profile)
        settings.set("fixedOverlayEnabled", .bool(true))
        settings.set("fixedOverlayTemplate", .string("Lower third"))
        let design = ["NAME", "ROLE"]
        // The design's examples are not a headline.
        settings.setHeadline("NAME", overlayDesign: design)
        #expect(settings.headline(overlayDesign: design) == nil)
        settings.setHeadline("Jane Doe", overlayDesign: design)
        #expect(settings.overlayWords == ["Jane Doe", "ROLE"])
        #expect(settings.headline == nil)
        #expect(settings.headline(overlayDesign: design) == "Jane Doe")
        // Slot 1 edited in the overlay block is the headline too.
        settings.set(OverlayTextFill.textsKey, .string(WizardExpressExtras.joinedTexts(["John", "Coach"])))
        #expect(settings.headline(overlayDesign: design) == "John")
        let options = settings.options(profile: profile, conversational: false)
        #expect(options.fixedOverlayTexts?.first == "John")
    }

    @Test func headlineWithoutOverlayWordsIsTheCardsText() {
        let profile = Fixtures.brand()
        var settings = NanoSettings.plain(profile: profile)
        settings.setHeadline("Big night", overlayDesign: [])
        #expect(settings.headline == "Big night")
        #expect(settings.bool("includeHeadline"))
        #expect(settings.headline(overlayDesign: []) == "Big night")
        // A typed headline never overwrites words the overlay already has.
        settings.set("fixedOverlayTemplate", .string("Lower third"))
        settings.set(OverlayTextFill.textsKey, .string("Kept"))
        #expect(settings.options(profile: profile, conversational: false).fixedOverlayTexts == ["Kept"])
    }
}

