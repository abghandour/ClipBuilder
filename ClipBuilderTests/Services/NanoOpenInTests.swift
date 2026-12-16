import Foundation
import Testing
@testable import Clip_Builder

@Suite("Nano Open In")
struct NanoOpenInTests {
    private let profile = Fixtures.brand()

    private var dubbingRecipe: VideoRecipe {
        VideoRecipe(name: "Talk", settings: [
            "addCaptions": .bool(true),
            "nameTags": .bool(true),
            "useMusic": .bool(true),
            "musicTrack": .string("drums"),
            "dubLanguage": .string("es"),
            "dubLanguages": .array([.string("es"), .string("fr")]),
            "dub": .bool(true),
            "lipSync": .bool(true),
            "renderSettings": JSONSetting.dictionaryValue({ var r = RenderSettings(); r.preset = .square1080; return r }()),
        ])
    }

    private func request(_ settings: NanoSettings, clips: [NanoClip], headline: String?, design: [String] = []) -> NanoOpenIn.Request {
        NanoOpenIn.Request(target: .express, profileName: profile.profileName, projectID: 1, videoID: 2,
                           videoPath: "/v.mov", videoName: "v.mov", recipeID: settings.recipeID, settings: settings,
                           passages: NanoOpenIn.passages(clips), title: headline ?? "First words",
                           headline: headline, overlayDesign: design)
    }

    @Test func recipeFieldsReachExpress() {
        let nano = NanoSettings.plain(profile: profile).applying(dubbingRecipe, profile: profile)
        let express = NanoOpenIn.expressSettings(nano, base: MiniWizardSettings.defaults(profile: profile))
        #expect(express.captions)
        #expect(express.nameTags)
        #expect(express.music)
        #expect(express.musicTrack == "drums")
        #expect(express.preset == .square1080)
    }

    @Test func dubAndLipSyncSurviveInExpress() {
        let nano = NanoSettings.plain(profile: profile).applying(dubbingRecipe, profile: profile)
        let express = NanoOpenIn.expressSettings(nano, base: MiniWizardSettings.defaults(profile: profile))
        #expect(express.dub)
        #expect(express.lipSync)
        #expect(express.dubLanguages == ["es", "fr"])
        #expect(express.dubLanguagesFrom == nil)
    }

    @Test func projectLanguagesSurviveInExpress() {
        var recipe = dubbingRecipe
        recipe.settings[WizardPresetBridge.dubLanguagesFromKey] = .string(LanguageTarget.fromProject)
        let nano = NanoSettings.plain(profile: profile).applying(recipe, profile: profile)
        let express = NanoOpenIn.expressSettings(nano, base: MiniWizardSettings.defaults(profile: profile))
        #expect(express.dub)
        #expect(express.lipSync)
        #expect(LanguageTarget.followsProject(express.dubLanguagesFrom))
    }

    @Test func passagesKeepOrderAndRanges() {
        let clips = [NanoClip(start: 40, end: 44.5), NanoClip(start: 3, end: 9.25), NanoClip(start: 5, end: 5), NanoClip(start: 20, end: 21)]
        #expect(NanoOpenIn.passages(clips) == [40...44.5, 3...9.25, 20...21])
    }

    @Test func picksMatchOnlyTheSameKeptListInOrder() {
        func pick(_ id: Int64, _ start: Double, _ end: Double, kept: Bool = true) -> TranscriptPick {
            TranscriptPick(id: id, videoID: 2, position: Int(id), start: start, end: end, originalStart: start,
                           originalEnd: end, sceneID: nil, kept: kept)
        }
        let passages: [ClosedRange<Double>] = [10...12, 1...3]
        #expect(NanoOpenIn.picksMatch([pick(1, 10, 12), pick(2, 1, 3)], passages: passages))
        #expect(!NanoOpenIn.picksMatch([pick(1, 1, 3), pick(2, 10, 12)], passages: passages))
        #expect(!NanoOpenIn.picksMatch([pick(1, 10, 12), pick(2, 1, 3), pick(3, 5, 6, kept: false)], passages: passages))
        // A linked unit would be unlinked by the load: never a match (review-open-in #6).
        var linked = [pick(1, 10, 12), pick(2, 1, 3)]
        linked[0].groupKey = "u"; linked[1].groupKey = "u"
        #expect(!NanoOpenIn.picksMatch(linked, passages: passages))
        #expect(NanoOpenIn.expressConflict(handChanges: 0, picks: [pick(1, 10, 12), pick(2, 1, 3)], otherReelItems: 0,
                                           passages: passages, videoName: "v") == nil)
        #expect(NanoOpenIn.expressConflict(handChanges: 0, picks: [], otherReelItems: 0, passages: passages, videoName: "v") == nil)
        #expect(NanoOpenIn.expressConflict(handChanges: 2, picks: [], otherReelItems: 0, passages: passages, videoName: "v") != nil)
        #expect(NanoOpenIn.expressConflict(handChanges: 0, picks: [pick(1, 1, 3)], otherReelItems: 0, passages: passages, videoName: "v") != nil)
    }

    @Test func titleInTheOverlayReachesExpress() {
        var nano = NanoSettings.plain(profile: profile).applying(dubbingRecipe, profile: profile)
        nano.set("fixedOverlayEnabled", .bool(true))
        nano.setHeadline("Why we train", overlayDesign: ["HOOK", "sub"])
        let express = NanoOpenIn.expressSettings(nano, base: MiniWizardSettings.defaults(profile: profile))
        #expect(express.overlayTexts.first == "Why we train")
        #expect(NanoOpenIn.expressCarriesTitle(request(nano, clips: [], headline: "Why we train", design: ["HOOK", "sub"])))
    }

    @Test func headlineCardTitleIsNotCarriedToExpress() {
        var nano = NanoSettings.plain(profile: profile)
        nano.setHeadline("Why we train", overlayDesign: [])
        #expect(!NanoOpenIn.expressCarriesTitle(request(nano, clips: [], headline: "Why we train")))
        #expect(NanoOpenIn.expressCarriesTitle(request(nano, clips: [], headline: nil)))
    }

    @Test func fullTakesRecipeTitleAndHeadline() {
        var nano = NanoSettings.plain(profile: profile).applying(dubbingRecipe, profile: profile)
        nano.setHeadline("Why we train", overlayDesign: [])
        let defaults: [String: JSONSetting] = ["addCaptions": .bool(false), "includeHeadline": .bool(false), "aiInstructions": .string("")]
        let fields = NanoOpenIn.fullFields(recipe: dubbingRecipe, nano: nano, defaults: defaults)
        #expect(fields["addCaptions"] == .bool(true))
        #expect(fields["useMusic"] == .bool(true))
        #expect(fields["includeHeadline"] == .bool(true))
        #expect(fields["dubLanguages"] == .array([.string("es"), .string("fr")]))
        #expect(fields["lipSync"] == .bool(true))
        // Keys the recipe does not set keep the wizard's defaults.
        #expect(fields["aiInstructions"] == .string(""))
        let req = request(nano, clips: [NanoClip(start: 1, end: 2)], headline: "Why we train")
        #expect(NanoOpenIn.fullSelectionName(req) == "Why we train")
        #expect(NanoOpenIn.fullPlanHeadline(req) == "Why we train")
        let untitled = request(NanoSettings.plain(profile: profile), clips: [NanoClip(start: 1, end: 2)], headline: nil)
        #expect(NanoOpenIn.fullSelectionName(untitled) == "First words")
        #expect(NanoOpenIn.fullPlanHeadline(untitled) == nil)
    }

    /// review-open-in #2 and #8: an overlay that carries the title keeps it
    /// off the headline card; Nano's "no headline" never switches off the
    /// recipe's; Watch Rough Cut's framing comes along.
    @Test func fullKeepsRecipeHeadlineAndFraming() {
        var recipe = dubbingRecipe
        recipe.settings["includeHeadline"] = .bool(true)
        var nano = NanoSettings.plain(profile: profile).applying(recipe, profile: profile)
        nano.fields["includeHeadline"] = .bool(false)
        nano.fields["framing"] = .string("tight")
        let laid = NanoOpenIn.fullRecipe(recipe, nano: nano)
        #expect(laid.settings["includeHeadline"] == .bool(true))
        #expect(laid.settings["framing"] == .string("tight"))
        // Nano's plain Automatic framing never replaces the recipe's (review16 #8).
        var plain = nano
        plain.fields["framing"] = .string("{}")
        recipe.settings["framing"] = .string("{\"podcast\":\"speaker\"}")
        #expect(NanoOpenIn.fullRecipe(recipe, nano: plain).settings["framing"] == .string("{\"podcast\":\"speaker\"}"))
        let overlaid = request(nano, clips: [NanoClip(start: 1, end: 2)], headline: "Why we train", design: ["Why we train"])
        #expect(NanoOpenIn.fullPlanHeadline(overlaid) == nil)
    }

    @Test func fullPlanKeepsPassagesInOrder() {
        let clips = [NanoClip(start: 30, end: 33), NanoClip(start: 2, end: 6)]
        let plan = NanoPlan.plan(clips: clips, sceneIDs: [5, 6], name: "Reel", headline: "Why we train")
        #expect(plan.clips.map(\.start) == [30, 2])
        #expect(plan.clips.map(\.end) == [33, 6])
        #expect(plan.headline == "Why we train")
    }
}
