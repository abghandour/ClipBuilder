import Foundation
import Testing
@testable import Clip_Builder

/// docs/Nano-Steps-Plan.md: the step rules, step 1's video filter, step 2's
/// recipe sections and summary, step 3's passage fit and meter.
struct NanoStepsTests {
    private func video(_ id: Int64, _ type: VideoType?, name: String = "clip.mov") -> VideoRecord {
        var video = Fixtures.video(id: id)
        video.videoType = type?.rawValue
        video.filename = name
        return video
    }

    // MARK: Steps

    @Test func continueNeedsWhatEachStepNeeds() {
        var facts = NanoStep.Facts()
        #expect(NanoStep.blocker(at: .video, facts) == "Pick a video")
        facts.hasVideo = true
        #expect(NanoStep.blocker(at: .video, facts) == "Set the video's type first")
        facts.typed = true
        #expect(NanoStep.blocker(at: .video, facts) == nil)
        #expect(NanoStep.blocker(at: .recipe, facts) == "Pick a recipe")
        facts.hasRecipe = true
        #expect(NanoStep.blocker(at: .recipe, facts) == "The video needs a transcript first")
        facts.hasTranscript = true
        #expect(NanoStep.blocker(at: .recipe, facts) == nil)
        #expect(NanoStep.blocker(at: .transcript, facts) == "Keep at least one passage")
        facts.hasPassages = true
        #expect(NanoStep.reachable(facts) == .preview)
    }

    @Test func step3WaitsForTheReelToBeRead() {
        var facts = NanoStep.Facts(hasVideo: true, typed: true, hasTranscript: true, hasRecipe: true, hasPassages: true)
        facts.passagesRead = false
        // Loading does not clamp, but Continue waits.
        #expect(NanoStep.clamped(.preview, facts) == .preview)
        #expect(NanoStep.blocker(at: .transcript, facts) == "Reading the reel…")
        facts.passagesRead = true
        #expect(NanoStep.blocker(at: .transcript, facts) == nil)
    }

    @Test func theStepBarOnlyGoesBack() {
        let facts = NanoStep.Facts(hasVideo: true, typed: true, hasTranscript: true, hasRecipe: true, hasPassages: true)
        #expect(NanoStep.canOpen(.video, from: .transcript, facts))
        #expect(NanoStep.canOpen(.recipe, from: .transcript, facts))
        #expect(!NanoStep.canOpen(.preview, from: .transcript, facts))
    }

    @Test func theStepBarGoesForwardToAStepAlreadyReached() {
        var facts = NanoStep.Facts(hasVideo: true, typed: true, hasTranscript: true, hasRecipe: true, hasPassages: true)
        #expect(NanoStep.canOpen(.preview, from: .video, reached: .preview, facts))
        #expect(NanoStep.canOpen(.transcript, from: .recipe, reached: .preview, facts))
        #expect(!NanoStep.canOpen(.preview, from: .video, reached: .transcript, facts))
        // Reached, but the reel lost its passages since.
        facts.hasPassages = false
        #expect(!NanoStep.canOpen(.preview, from: .video, reached: .preview, facts))
        #expect(NanoStep.canOpen(.transcript, from: .video, reached: .preview, facts))
    }

    @Test func aStepFallsBackWhenWhatItNeedsGoes() {
        let facts = NanoStep.Facts(hasVideo: true, typed: true, hasTranscript: false, hasRecipe: true, hasPassages: true)
        #expect(NanoStep.clamped(.preview, facts) == .recipe)
        #expect(NanoStep.clamped(.video, facts) == .video)
    }

    // MARK: Step 1

    @Test func listsTalkingVideosAndUntypedAndCountsTheRest() {
        let videos = [video(1, .interview), video(2, .fight), video(3, .podcast), video(4, nil),
                      video(5, .fight), video(6, .training), video(7, .talkingHead)]
        let split = NanoVideoFilter.split(videos)
        #expect(split.listed.map(\.id) == [1, 3, 4, 7])
        #expect(split.others.map(\.type) == [.fight, .training])
        #expect(split.others.map(\.count) == [2, 1])
        #expect(NanoVideoFilter.othersLine(split.others)
                == "3 other videos in this project (2 fights, 1 training) are made in Express or Full.")
    }

    @Test func noOtherVideosNoLine() {
        #expect(NanoVideoFilter.othersLine([]) == nil)
        #expect(NanoVideoFilter.othersLine([(type: .fight, count: 1)])
                == "1 other video in this project (1 fight) is made in Express or Full.")
    }

    @Test func searchFiltersByName() {
        let videos = [video(1, .interview, name: "Raoni Remote.mov"), video(2, .podcast, name: "Spinelli Podcast.mov")]
        #expect(NanoVideoFilter.filtered(videos, search: "raoni").map(\.id) == [1])
        #expect(NanoVideoFilter.filtered(videos, search: " ").count == 2)
    }

    // MARK: Step 2

    @Test func offersOnlyRecipesForTheVideosType() {
        let fight = VideoRecipe(name: "Strikes", kind: "Fight", settings: [:])
        let interview = VideoRecipe(name: "Hook", kind: "Interview", settings: [:])
        let talking = VideoRecipe(name: "Talking", kind: VideoRecipes.talkingHeadKind, settings: [:])
        let loose = VideoRecipe(name: "Loose", settings: [:])
        let sections = NanoRecipeFilter.sections([fight, interview, talking, loose], type: .talkingHead)
        #expect(sections.map(\.title) == ["For talking heads"])
        #expect(sections.flatMap(\.recipes).map(\.id) == [talking.id])
        #expect(NanoRecipeFilter.sections([fight, loose], type: .podcast).isEmpty)
        #expect(NanoRecipeFilter.sections([fight, loose], type: nil).flatMap(\.recipes).count == 2)
        // A recipe in use that is not for the type is not kept: the newest that is.
        #expect(NanoRecipeFilter.initial([fight, interview, talking], type: .interview, inUse: fight.id)?.id == interview.id)
        #expect(NanoRecipeFilter.initial([interview, talking], type: .interview, inUse: talking.id)?.id == interview.id)
    }

    @Test func aTwoKindRecipeShowsForEachOfItsTypes() {
        let both = VideoRecipe(name: "Both", kind: "Interview", kinds: ["Interview", "Talking head"], settings: [:])
        #expect(NanoRecipeFilter.offered([both], type: .interview).map(\.id) == [both.id])
        #expect(NanoRecipeFilter.offered([both], type: .talkingHead).map(\.id) == [both.id])
        #expect(NanoRecipeFilter.offered([both], type: .podcast).isEmpty)
    }

    @Test func theVideosTypeDecidesTheWholeClip() {
        let both = VideoRecipe(name: "Both", kind: "Interview", kinds: ["Interview", "Talking head"], settings: [:])
        let interview = VideoRecipe(name: "Hook", kind: "Interview", settings: [:])
        #expect(!NanoRecipeFilter.usesWholeClip(type: .interview, recipe: both))
        #expect(!NanoRecipeFilter.usesWholeClip(type: .podcast, recipe: both))
        #expect(NanoRecipeFilter.usesWholeClip(type: .talkingHead, recipe: interview))
        #expect(NanoRecipeFilter.usesWholeClip(type: .talkingHead, recipe: nil))
        // No type: the recipe's kinds decide.
        #expect(NanoRecipeFilter.usesWholeClip(type: nil, recipe: both))
        #expect(!NanoRecipeFilter.usesWholeClip(type: nil, recipe: interview))
        #expect(!NanoRecipeFilter.usesWholeClip(type: nil, recipe: nil))
    }

    @Test func recipesForOtherTypesAreNamedNotHidden() {
        let podcast = VideoRecipe(name: "YT Videos", kind: "Podcast", settings: [:])
        let fight = VideoRecipe(name: "Fight Promo", kind: "Fight", settings: [:])
        let loose = VideoRecipe(name: "Loose", settings: [:])
        let hidden = NanoRecipeFilter.hidden([podcast, fight, loose], type: .podcast)
        #expect(hidden.map(\.id) == [fight.id, loose.id])
        #expect(NanoRecipeFilter.hiddenLine(hidden) == "2 more recipes are for other video types: Fight Promo (Fight), Loose.")
        #expect(NanoRecipeFilter.hiddenLine(NanoRecipeFilter.hidden([podcast, fight], type: nil)) == nil)
        let many = (1...5).map { VideoRecipe(name: "R\($0)", kind: "Fight", settings: [:]) }
        #expect(NanoRecipeFilter.hiddenLine(many)?.hasSuffix("R3 (Fight) and 2 more.") == true)
    }

    /// Step 2's column: what is on, in few lines, and one line for the rest.
    @Test func theColumnListsOnlyWhatIsOn() {
        let rows: [NanoRecipeSummary.Row] = [
            .init(label: "Layout", value: "16:9, Original framing"), .init(label: "Length", value: "About 58 s"),
            .init(label: "Captions", value: "Kinetic"), .init(label: "Name tags", value: "None"),
            .init(label: "Music", value: "Any track"), .init(label: "Logo", value: "None"),
            .init(label: "End", value: "Outro video"), .init(label: "Languages", value: "Portuguese"), .init(label: "Lip sync", value: "Off"),
        ]
        let column = NanoRecipeSummary.column(rows, languages: ["Portuguese", "English"], ending: "Watch on YouTube")
        #expect(column.rows.map { "\($0.label): \($0.value)" } == [
            "Layout: 16:9, original framing, about 58 s", "Captions: Kinetic", "Sound: Music, any track",
            "Ends with: Watch on YouTube", "Languages: Portuguese and English"])
        #expect(column.rows.last?.note == "Change them in the next step")
        #expect(column.off == "Off: name tags, logo, lip sync")
        #expect(NanoRecipeSummary.column([rows[0]], languages: [], ending: nil).off == nil)
    }

    @Test func summaryListsWhatTheRecipeSets() {
        let settings: [String: JSONSetting] = [
            "addCaptions": .bool(true), "captionStyleID": .string("abc"), "nameTags": .bool(true),
            "targetDurationSeconds": .number(30), "fixedOverlayEnabled": .bool(true),
            "dub": .bool(true), "dubLanguage": .string("es"),
        ]
        let rows = NanoRecipeSummary.rows(settings, captionStyles: ["abc": "Kinetic"], speakers: ["Raoni", "Marcello"],
                                          spokenLanguage: "en")
        let values = Dictionary(uniqueKeysWithValues: rows.map { ($0.label, $0.value) })
        #expect(values["Captions"] == "Kinetic")
        #expect(values["Length"] == "About 30 s")
        #expect(values["Name tags"] == "Raoni, Marcello")
        #expect(values["Music"] == "None")
        #expect(values["Languages"]?.hasSuffix("dub") == true)
        #expect(NanoRecipeSummary.dubLanguages(settings) == ["es"])
        #expect(NanoRecipeSummary.tileLine(settings).hasPrefix("30 s · captions, title, name tags"))
    }

    // MARK: Step 3

    @Test func fitsTheBestPassagesToTheTargetInSpokenOrder() {
        let ranked: [ClosedRange<Double>] = [100...112, 10...25, 50...60, 200...240]
        let picked = NanoPassagePick.fit(ranked, target: 30)
        // 12 + 15 = 27; +10 = 37 is within 30 × 1.25.
        #expect(picked == [10...25, 50...60, 100...112])
    }

    @Test func alwaysKeepsOnePassageEvenWhenItIsLong() {
        #expect(NanoPassagePick.fit([0...90], target: 30) == [0...90])
        #expect(NanoPassagePick.fit([], target: 30).isEmpty)
    }

    @Test func anotherFromThisVideoPrefersNewPassages() {
        let ranked: [ClosedRange<Double>] = [10...25, 50...65, 100...115]
        let picked = NanoPassagePick.fit(ranked, target: 30, avoiding: [10...25])
        #expect(picked == [50...65, 100...115])
    }

    @Test func meterAgainstTheRecipeOrTheWholeClip() {
        // Any length is allowed; the meter says how it compares (user rule 2026-12-16).
        let on = NanoPassagePick.meter(seconds: 31, target: 30, recorded: 600, wholeClip: false)
        #expect(on.fit == .onLength && on.caption == "On the recipe's 0:30")
        #expect(NanoPassagePick.meter(seconds: 29, target: 30, recorded: 600, wholeClip: false).fit == .onLength)
        // Compared as shown, in whole seconds: 0:14 against 0:13 is on length.
        #expect(NanoPassagePick.meter(seconds: 14.4, target: 13, recorded: 600, wholeClip: false).fit == .onLength)
        #expect(NanoPassagePick.meter(seconds: 14.6, target: 13, recorded: 600, wholeClip: false).fit == .long)
        let short = NanoPassagePick.meter(seconds: 25, target: 30, recorded: 600, wholeClip: false)
        #expect(short.short == "5 s short" && on.short.isEmpty)
        #expect(short.fit == .short && short.caption == "5 s shorter than the recipe's 0:30")
        let long = NanoPassagePick.meter(seconds: 40, target: 30, recorded: 600, wholeClip: false)
        #expect(long.fit == .long && long.isOver && long.caption == "10 s longer than the recipe's 0:30")
        // A length picked for the video is the user's, not the recipe's.
        let own = NanoPassagePick.meter(seconds: 40, target: 45, recorded: 600, wholeClip: false, custom: true)
        #expect(own.fit == .short && own.caption == "5 s shorter than your 0:45")
        let whole = NanoPassagePick.meter(seconds: 69, target: nil, recorded: 72, wholeClip: true)
        #expect(whole.caption == "Of 1:12 recorded" && whole.short == "of 1:12")
        #expect(abs(whole.fraction - 69.0 / 72) < 0.001)
        #expect(NanoPassagePick.clock(3850) == "1:04:10")
    }
}
