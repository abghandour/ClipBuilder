import Foundation
import Testing
@testable import Clip_Builder

/// Step 3 on a reel never saved: the video's type, not the recipe's kinds,
/// decides whether it starts on the whole clip.
@MainActor
@Suite("Nano whole clip")
struct NanoWholeClipTests {
    /// A store on Nano's step 3 with a 10 s video of `type` and a recipe made for interviews and talking heads.
    private func store(type: VideoType?) -> AppStore {
        var profile = Fixtures.brand(name: "NanoWholeClipTests")
        let recipe = VideoRecipe(id: "both", name: "Both", kind: "Interview", kinds: ["Interview", "Talking head"], settings: [:])
        profile.videoRecipes = [recipe]
        let settings = AppSettings()
        let store = AppStore(settings: settings, profiles: [profile], active: profile,
                             ai: AIService(config: settings.ai), database: nil)
        store.activeProjectID = 7
        var video = Fixtures.video()
        video.videoType = type?.rawValue
        store.nano.videos = [video]
        store.nano.videoID = video.id
        store.nano.contentVideoID = video.id
        store.nano.sourcesProjectID = 7
        store.nano.settings.recipeID = recipe.id
        store.nano.content.rows = [TranscriptRow(id: 1, videoID: video.id, language: "en", isTranslation: false, startTime: 1,
                                                 endTime: 9, text: "Hello there", originalText: nil, wordsJSON: nil,
                                                 provider: nil, model: nil)]
        store.nano.draftKey = .init(generation: store.profileGeneration, projectID: 7, videoID: video.id)
        store.nano.draftIsNew = true
        return store
    }

    @Test(arguments: [VideoType.interview, .podcast])
    func aRecipeForSeveralTypesLeavesTheReelEmpty(type: VideoType) {
        let store = store(type: type)
        #expect(store.nanoRecipe?.id == "both")
        #expect(!store.nanoUsesWholeClip)
        store.nanoSuggestIfNew()
        #expect(store.nano.draft.clips.isEmpty)
        #expect(store.nano.draftIsNew, "nothing was started for the user")
    }

    @Test(arguments: [VideoType.talkingHead, nil])
    func aTalkingHeadStartsOnTheWholeClip(type: VideoType?) {
        let store = store(type: type)
        #expect(store.nanoUsesWholeClip)
        store.nanoSuggestIfNew()
        #expect(store.nano.draft.clips.map(\.range) == [0...10])
        #expect(!store.nano.draftIsNew)
    }
}
