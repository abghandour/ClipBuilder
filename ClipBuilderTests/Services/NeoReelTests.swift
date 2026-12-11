import Foundation
import Testing
@testable import Clip_Builder

@Suite("Neo reel")
struct NeoReelTests {
    private let a = NeoClip(start: 0, end: 5), b = NeoClip(start: 10, end: 12), c = NeoClip(start: 20, end: 24)

    @Test func editsUndoAndRedo() {
        var draft = NeoDraft()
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
        var draft = NeoDraft(clips: [a])
        let changed = [draft.add(NeoClip(start: 4, end: 4)), draft.move(a.id, by: 1), draft.trim(a.id, to: 3...3)]
        #expect(changed == [false, false, false])
        #expect(!draft.canUndo)
    }

    @Test func movesAndTrims() {
        var draft = NeoDraft(clips: [a, b, c])
        draft.move(c.id, onto: a.id)
        #expect(draft.clips.map(\.id) == [c.id, a.id, b.id])
        draft.move(c.id, onto: b.id)
        #expect(draft.clips.map(\.id) == [a.id, b.id, c.id])
        draft.trim(b.id, to: 11...11.4)
        #expect(draft.clips[1].range == 11...11.4)
    }

    @Test func planKeepsOrderAndCutsHard() {
        let plan = NeoPlan.plan(clips: [c, a], sceneIDs: [7, 8], name: "Reel", headline: nil)
        #expect(plan.clips.map(\.sceneID) == [7, 8])
        #expect(plan.clips.map(\.start) == [20, 0])
        #expect(plan.transitions == ["cut"])
        #expect(plan.headline == nil)
    }

    @Test func recipeMusicAndHeadlineReachTheRender() {
        let profile = Fixtures.brand()
        let recipe = VideoRecipe(name: "Loud", settings: ["useMusic": .bool(true), "musicTrack": .string("drums"),
                                                          "includeHeadline": .bool(true), "targetDurationSeconds": .number(30)])
        let settings = NeoSettings.plain(profile: profile).applying(recipe, profile: profile)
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
        let options = NeoSettings.plain(profile: profile).options(profile: profile, conversational: false)
        #expect(!options.useMusic)
        #expect(!options.includeHeadline)
        #expect(!options.includeOutro)
        #expect(!options.addCaptions)
        #expect(!options.critiqueLoop)
    }

    @Test func settingsStayUnderTheirOwnKey() throws {
        let suite = "NeoReelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = NeoSettings()
        settings.set("useMusic", .bool(true))
        settings.remember(profileName: "P", defaults: defaults)
        let keys = defaults.persistentDomain(forName: suite)?.keys.map { $0 } ?? []
        #expect(keys == ["neo.P.settings"])
    }
}
