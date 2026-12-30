import Foundation
import Testing
@testable import Clip_Builder

/// The named stills of steps 2 and 4 and Recipes: one per look a reel has.
@Suite("Recipe preview looks")
struct RecipePreviewLooksTests {
    typealias Steps = RecipePreviewSteps
    typealias Looks = RecipePreviewLooks

    private func options(captions: Bool = true, title: Bool = false) -> WizardOptions {
        var options = WizardOptions()
        options.includeWatermark = false
        options.includeHeadline = false
        options.includeOutro = false
        options.addCaptions = captions
        options.useBRoll = false
        options.nameTags = false
        if title { options.fixedOverlayTemplate = "Title" }
        return options
    }

    private func title(_ start: Double, _ end: Double) -> OverlayTemplate {
        var text = TextOverlayItem()
        text.text = "Every strong moment"
        text.startTime = start
        text.endTime = end
        text.unbounded = false
        return OverlayTemplate(name: "Title", composition: OverlayComposition(texts: [text]))
    }

    private func steps(_ options: WizardOptions, length: Double = 30, titleEnds: Double = 3,
                       endCard: Bool = false, intro: Double = 0, outro: Double = 0) -> [Steps.Step] {
        var context = Steps.Context(templates: [title(0, titleEnds)], hasLogo: false, makesEndCard: endCard, firstClip: nil)
        context.intro = intro
        context.outro = outro
        return Steps.steps(options: options, length: length, context: context)
    }

    /// Alice, a two second pause, Alice, Marcello, Alice; 100 s into the video.
    private let speech = Looks.Speech(lines: [
        .init(start: 100, end: 110, speaker: "alice"), .init(start: 112, end: 118, speaker: "alice"),
        .init(start: 118, end: 124, speaker: "marcello"), .init(start: 124, end: 130, speaker: "alice"),
    ], names: ["alice": "Alice", "marcello": "Marcello"])
    private let reel = Looks.Place.passages([100...130])

    @Test func titleThenCaptionsThenAPauseThenTheClosingClip() {
        let looks = Looks.looks(steps: steps(options(title: true), outro: 6), lead: 0, place: reel, speech: speech, changes: .init())
        #expect(looks.map(\.name) == ["Title and captions", "Title gone, captions stay", "No one speaking", "Closing clip"])
        // The pause is the real one, 10 to 12 s into the reel, with no captions drawn.
        #expect(looks[2].time == 11 && !looks[2].shows.contains(.captions))
        // The closing clip plays after the footage.
        #expect(looks[3].time > 30 && looks[3].time < 36)
    }

    @Test func aTitleThatStaysHasNoTitleGone() {
        let looks = Looks.looks(steps: steps(options(title: true), titleEnds: 30), lead: 0, place: reel, speech: speech, changes: .init())
        #expect(looks.map(\.name) == ["Title and captions", "No one speaking"])
        #expect(looks[1].shows == [.title(0)])
    }

    /// The headline card outlives the recipe's title design.
    @Test func aTitleDesignLeavesTheHeadline() {
        var options = options(title: true)
        options.includeHeadline = true
        let looks = Looks.looks(steps: steps(options), lead: 0, place: reel, speech: speech, changes: .init())
        #expect(looks.map(\.name) == ["Title and captions", "Title gone, headline stays", "No one speaking"])
    }

    @Test func speechWithNoPauseHasNoCaptionsOff() {
        let steady = Looks.Speech(lines: [.init(start: 100, end: 115, speaker: "alice"), .init(start: 115.5, end: 130, speaker: "alice")])
        #expect(Looks.looks(steps: steps(options()), lead: 0, place: reel, speech: steady, changes: .init()).map(\.name) == ["Captions"])
        // Nor does a reel with nothing transcribed: that is not silence.
        #expect(Looks.looks(steps: steps(options()), lead: 0, place: reel, speech: .init(), changes: .init()).count == 1)
    }

    @Test func theOtherSpeakerShowsOnlyWhenThePictureChanges() throws {
        func names(_ changes: Looks.Changes, captions: Bool = true) -> [String] {
            Looks.looks(steps: steps(options(captions: captions)), lead: 0, place: reel, speech: speech, changes: changes).map(\.name)
        }
        #expect(names(.init()) == ["Captions", "No one speaking"])
        #expect(names(.init(bySpeaker: true)) == ["Captions", "No one speaking", "Marcello speaking"])
        // Speaker focus moves the picture with captions off too.
        #expect(names(.init(bySpeaker: true), captions: false) == ["Plain picture", "Marcello speaking"])
        let tagged = Looks.looks(steps: steps(options()), lead: 0, place: reel, speech: speech,
                                 changes: .init(bySpeaker: true, nameTags: true))
        let other = try #require(tagged.last)
        #expect(other.shows.contains(.nameTag) && other.time == 21)
    }

    @Test func onlyWhatThePassagesHoldIsShown() {
        // Marcello and the pause are outside these passages.
        let looks = Looks.looks(steps: steps(options(), length: 12), lead: 0, place: .passages([102...109, 125...130]),
                                speech: speech, changes: .init(bySpeaker: true))
        #expect(looks.map(\.name) == ["Captions"])
    }

    @Test func anOpeningClipMovesTheFootageBack() {
        let looks = Looks.looks(steps: steps(options(), intro: 4), lead: 4, place: reel, speech: speech, changes: .init())
        #expect(looks.map(\.name) == ["Opening clip", "Captions", "No one speaking"])
        #expect(looks[0].time < 4 && looks[1].time >= 4)
        #expect(looks[2].time == 15)
    }

    /// Step 2 and Recipes: no passages yet, so the footage comes from the video.
    @Test func aRecipeTakesItsPauseAndSpeakerFromTheVideo() {
        let looks = Looks.looks(steps: steps(options()), lead: 0, place: .video(time: 101, scenes: [90...140]),
                                speech: speech, changes: .init(bySpeaker: true))
        #expect(looks.map(\.name) == ["Captions", "No one speaking", "Marcello speaking"])
        #expect(looks[1].footage == 111 && looks[2].footage == 121)
        // Outside the video's scenes nothing can be drawn.
        let short = Looks.looks(steps: steps(options()), lead: 0, place: .video(time: 101, scenes: [100...109]),
                                speech: speech, changes: .init(bySpeaker: true))
        #expect(short.map(\.name) == ["Captions"])
    }

    @Test func captionsAreNeverDrawnOnASilence() throws {
        // The recipe's own moment falls in the pause.
        let looks = Looks.looks(steps: steps(options()), lead: 0, place: .video(time: 110.5, scenes: [90...140]),
                                speech: speech, changes: .init())
        let first = try #require(looks.first)
        let time = first.footage ?? 110.5 + first.time
        #expect(speech.lines.contains { $0.start <= time && time < $0.end })
    }

    @Test func fiveAtMostAndTheTitleAndTheEndStay() {
        let looks = Looks.looks(steps: steps(options(title: true), titleEnds: 8, endCard: true, intro: 4, outro: 6), lead: 4, place: reel,
                                speech: speech, changes: .init(bySpeaker: true, nameTags: true))
        #expect(looks.count == Looks.maximum)
        #expect(looks.contains { $0.name == "Title gone, captions stay" } && looks.contains { $0.name == "Closing clip" })
        #expect(looks.map(\.time) == looks.map(\.time).sorted())
    }

    /// The render lays the title over the finished cut, opening clip included.
    @Test func aTitleOverTheOpeningClipIsNotOnTheFootage() {
        let looks = Looks.looks(steps: steps(options(title: true), intro: 4), lead: 4, place: reel, speech: speech, changes: .init())
        #expect(looks.map(\.name) == ["Opening clip", "Captions", "No one speaking"])
        #expect(looks[0].shows.contains(.title(0)))
    }

    @Test func aLinesSpeakerIsTheUsersThenTheTurns() {
        func row(_ id: Int64, _ start: Double, _ end: Double, speaker: String? = nil, translation: Bool = false) -> TranscriptRow {
            TranscriptRow(id: id, videoID: 1, language: "pt", isTranslation: translation, startTime: start, endTime: end, text: "words",
                          originalText: nil, wordsJSON: nil, provider: nil, model: nil, speakerKey: speaker)
        }
        let speech = Looks.speech(rows: [row(1, 0, 10), row(2, 10, 20, speaker: "alice"), row(3, 20, 30, speaker: ""), row(4, 0, 30, translation: true)],
                                  turns: [Fixtures.speakerTurn(videoID: 1, start: 0, end: 30, personKey: "marcello")], names: [:])
        #expect(speech.lines.map(\.speaker) == ["marcello", "alice", nil])
    }

    @Test func aRecipeNamesItsClosingClipByItsLibraryPath() {
        let library = [BumperAsset(path: "/b/first.mp4", displayName: "First", placements: [.outro], duration: 3),
                       BumperAsset(path: "/b/watch.mp4", displayName: "Watch", placements: [.outro], duration: 6)]
        var options = options()
        options.includeOutroBumper = true
        func pick(_ settings: [String: JSONSetting]) -> String? {
            RecipeStepPlan.Bumpers(options: options, settings: settings, library: library).outro?.displayName
        }
        #expect(pick(["outroBumperLibraryPath": .string(library[1].libraryPath)]) == "Watch")
        #expect(pick([:]) == "First")
        options.includeOutroBumper = false
        #expect(pick([:]) == nil)
    }
}
