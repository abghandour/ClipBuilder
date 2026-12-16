import Foundation
import Testing
@testable import Clip_Builder

@Suite("Recipe preview steps")
struct RecipePreviewStepsTests {
    typealias Steps = RecipePreviewSteps

    /// Nothing on but what a test turns on.
    private func options() -> WizardOptions {
        var options = WizardOptions()
        options.includeWatermark = false
        options.includeHeadline = false
        options.includeOutro = false
        options.addCaptions = false
        options.useBRoll = false
        options.nameTags = false
        return options
    }

    private func title(_ items: [(Double, Double)]) -> OverlayTemplate {
        OverlayTemplate(name: "Title", composition: OverlayComposition(texts: items.map { start, end in
            var text = TextOverlayItem()
            text.text = "Every strong moment"
            text.startTime = start
            text.endTime = end
            text.unbounded = false
            return text
        }))
    }

    private func context(_ templates: [OverlayTemplate] = [], logo: Bool = false, endCard: Bool = false,
                         firstClip: Double? = nil) -> Steps.Context {
        Steps.Context(templates: templates, hasLogo: logo, makesEndCard: endCard, firstClip: firstClip)
    }

    @Test("A title-only recipe gives the title, then the title off")
    func titleOnly() {
        var options = options()
        options.fixedOverlayTemplate = "Title"
        let steps = Steps.steps(options: options, length: 30, context: context([title([(0, 3)])]))
        #expect(steps.map(\.label) == ["0:00 Title", "0:03 Title off"])
        #expect(steps[0].shows == [.title(0)] && steps[1].shows.isEmpty)
        // Each still is drawn inside its stretch, past the fade.
        #expect(steps.allSatisfy { $0.start < $0.time && $0.time < $0.end })
    }

    @Test("A name tag and staggered title items each get their own step")
    func nameTagAndStaggeredTitle() {
        var options = options()
        options.fixedOverlayTemplate = "Title"
        options.nameTags = true
        let steps = Steps.steps(options: options, length: 30,
                                context: context([title([(0, 4), (1.5, 4)])], firstClip: 6))
        #expect(steps.map(\.label) == ["0:00 Title, Name tag", "0:01 Title, part 2", "0:04 Title off", "0:06 Name tag off"])
        #expect(steps.map(\.shows) == [[.title(0), .nameTag], [.title(0), .title(1), .nameTag], [.nameTag], []])
    }

    @Test("A step shorter than 0.4 s is merged into its neighbour")
    func shortStepsMerge() {
        let windows = [Steps.Window(element: .title(0), start: 0, end: 5),
                       Steps.Window(element: .nameTag, start: 5, end: 5.2)]
        let steps = Steps.steps(windows: windows, length: 30)
        #expect(steps.count == 2)
        #expect(steps.allSatisfy { $0.end - $0.start >= Steps.shortest })
        #expect(steps.map(\.label) == ["0:00 Title", "0:05 Title off"])
        #expect(!steps.contains { $0.shows.contains(.nameTag) })
    }

    @Test("At most seven steps, keeping the first and the last")
    func capKeepsEnds() {
        let windows = (0..<10).map { Steps.Window(element: .title($0), start: Double($0) * 2, end: Double($0) * 2 + 1) }
        let all = Steps.steps(windows: Array(windows.prefix(3)), length: 30)
        #expect(all.count == 6)
        let steps = Steps.steps(windows: windows, length: 30)
        #expect(steps.count == Steps.maximumSteps)
        #expect(steps.first?.start == 0 && steps.first?.shows == [.title(0)])
        #expect(steps.last?.end == 30 && steps.last?.shows.isEmpty == true)
        // The steps still tile the reel with no gap.
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0.end == $1.start })
    }

    @Test("An end card is the last step, after the reel, on its own")
    func endCardIsLast() {
        var options = options()
        options.includeWatermark = true
        options.addCaptions = true
        let steps = Steps.steps(options: options, length: 30, context: context(logo: true, endCard: true))
        let last = steps.last
        #expect(last?.shows == [.endCard])
        #expect(last?.start == 30 && last?.end == 30 + WizardEngine.outroCardSeconds)
        #expect(last?.label == "0:30 End card")
        #expect(steps.first?.shows == [.captions, .watermark])
    }

    @Test("B-roll steps follow the render's gate: automatic cutaways only, in formats that take them")
    func bRollFollowsTheRender() {
        var options = options()
        options.brollInstructions = "city shots"
        let off = Steps.steps(options: options, length: 30, context: context())
        #expect(!off.contains { $0.shows.contains(.bRoll) })
        options.useBRoll = true
        let on = Steps.steps(options: options, length: 30, context: context())
        let broll = on.first { $0.shows.contains(.bRoll) }
        #expect(broll?.start == PodcastHighlightBRollPlanner.leadIn)
        #expect(broll?.end == PodcastHighlightBRollPlanner.leadIn + PodcastHighlightBRollPlanner.longestCut)
        #expect(broll?.label == "0:02 B-roll")
        // Manual B-roll (Nano): no cuts are known, the engine adds none.
        var manual = options
        manual.manualBRoll = true
        #expect(!Steps.steps(options: manual, length: 30, context: context()).contains { $0.shows.contains(.bRoll) })
        // A fight format takes no B-roll, VIP focus or not.
        var fight = options
        fight.formatPreset = "mma-finish"
        #expect(!Steps.addsAutomaticBRoll(fight))
    }

    @Test("A cutaway covers the logo, captions and name tag; a template watermark and the title stay")
    func bRollCoversBurnedInElements() {
        let windows = [Steps.Window(element: .captions, start: 0, end: 30),
                       Steps.Window(element: .watermark, start: 0, end: 30),
                       Steps.Window(element: .title(0), start: 0, end: 30),
                       Steps.Window(element: .bRoll, start: 2, end: 8)]
        let logo = Steps.steps(windows: windows, length: 30)
        #expect(logo.map(\.shows) == [[.captions, .watermark, .title(0)], [.bRoll, .title(0)], [.captions, .watermark, .title(0)]])
        #expect(logo.map(\.label) == ["0:00 Title, Captions, Logo", "0:02 B-roll", "0:08 B-roll off"])
        let template = Steps.steps(windows: windows, length: 30, hiddenUnderBRoll: Steps.hiddenUnderBRoll(watermarkIsLogo: false))
        #expect(template[1].shows == [.bRoll, .title(0), .watermark])
    }

    @Test("A merged or capped step is drawn where its own elements show")
    func mergedStepTimeStaysInItsElements() {
        // A blink before the title is folded into it: drawn inside the title.
        let blink = Steps.steps(windows: [Steps.Window(element: .title(0), start: 0.38, end: 0.75)], length: 30)
        let title = blink.first { $0.shows == [.title(0)] }
        #expect(title?.start == 0)
        #expect((title?.time ?? 0) >= 0.38 && (title?.time ?? 1) < 0.75)
        // A dropped middle stretch widens its neighbour, not where it is drawn.
        let windows = (0..<10).map { Steps.Window(element: .title($0), start: Double($0) * 2, end: Double($0) * 2 + 1) }
        for step in Steps.steps(windows: windows, length: 30) {
            let shown = windows.filter { step.shows.contains($0.element) }
            #expect(shown.allSatisfy { $0.start <= step.time && step.time < $0.end })
        }
    }

    @Test("A recipe preview shows the headline and end card only when the recipe turns them on")
    func recipeOptionsHeadlineAndEndCard() {
        let plain = Steps.recipeOptions(WizardOptions(), settings: [:])
        #expect(!plain.includeHeadline && !plain.includeOutro)
        let on = Steps.recipeOptions(WizardOptions(), settings: ["includeHeadline": .bool(true), "includeOutro": .bool(true)])
        #expect(on.includeHeadline && on.includeOutro)
        // A reel whose title is empty draws no headline.
        var options = options()
        options.includeHeadline = true
        let empty = Steps.Context(templates: [], hasLogo: false, makesEndCard: false, hasHeadline: false)
        #expect(!Steps.windows(options: options, length: 30, context: empty).contains { $0.element == .headline })
        #expect(Steps.windows(options: options, length: 30, context: context()).contains { $0.element == .headline })
    }

    @Test("Pauses: a hold the render keeps, labelled as the still says")
    func pauseRules() {
        var options = options()
        options.strikeImpactFreeze = 1
        let steps = Steps.steps(options: options, length: 30, context: context())
        #expect(steps.contains { $0.shows.contains(.pause) && $0.label == "0:15 Pause on contact" })
        var dubbed = options
        dubbed.dubLanguage = "es"
        #expect(!Steps.makesPause(dubbed))
        var bumper = options
        bumper.includeMiddleBumper = true
        #expect(!Steps.makesPause(bumper))
        // Drawn pauses alone follow drawings on the footage: no step.
        var drawn = self.options()
        drawn.drawnPauses = true
        #expect(!Steps.makesPause(drawn))
    }

    @Test("Pauses skip as the render does: recipe transitions between clips, bumpers on the first and last clip")
    func pauseTransitionAndBumperRules() {
        var options = options()
        options.strikeImpactFreeze = 1
        // A chosen recipe effect sits at every join: no clip of several keeps its pause.
        var recipe = options
        recipe.transitionChoice = TransitionRecipes.names[0]
        #expect(!Steps.makesPause(recipe))
        #expect(!Steps.makesPause(recipe, clip: (1, 3)))
        // One clip has no join.
        #expect(Steps.makesPause(recipe, clip: (0, 1)))
        var plainCut = options
        plainCut.transitionChoice = "fade"
        #expect(Steps.makesPause(plainCut))
        // An intro bumper skips the first clip, an outro bumper the last; one clip is both.
        var intro = options
        intro.includeIntroBumper = true
        #expect(!Steps.makesPause(intro, clip: (0, 1)))
        #expect(!Steps.makesPause(intro, clip: (0, 3)))
        #expect(Steps.makesPause(intro, clip: (1, 3)))
        #expect(Steps.makesPause(intro))
        var outro = options
        outro.includeOutroBumper = true
        #expect(!Steps.makesPause(outro, clip: (0, 1)))
        #expect(!Steps.makesPause(outro, clip: (2, 3)))
        #expect(Steps.makesPause(outro, clip: (0, 3)))
        // The planned steps read which clip the middle falls in.
        let single = Steps.Context(templates: [], hasLogo: false, makesEndCard: false, cuts: [])
        #expect(!Steps.steps(options: intro, length: 30, context: single).contains { $0.shows.contains(.pause) })
        let three = Steps.Context(templates: [], hasLogo: false, makesEndCard: false, cuts: [10, 20])
        #expect(Steps.steps(options: intro, length: 30, context: three).contains { $0.shows.contains(.pause) })
        #expect(Steps.clip(at: 15, length: 30, cuts: [10, 20])?.index == 1)
        #expect(Steps.clip(at: 15, length: 30, cuts: [10, 20])?.count == 3)
        #expect(Steps.clip(at: 15, length: 30, cuts: nil) == nil)
        #expect(Steps.pacingCuts(EditPacing(), length: 30) == nil)
    }

    @Test("A pause goes to the eligible clip nearest the middle, as WizardStrikePauses judges each clip")
    func pauseNearestEligibleClip() {
        var options = options()
        options.strikeImpactFreeze = 1
        // Two equal clips, outro bumper: the middle is the last clip's start, the first clip can hold.
        var outro = options
        outro.includeOutroBumper = true
        #expect(Steps.pauseStart(outro, length: 20, cuts: [10]) == 5)
        let twoEqual = Steps.Context(templates: [], hasLogo: false, makesEndCard: false, cuts: [10])
        let window = Steps.windows(options: outro, length: 20, context: twoEqual).first { $0.element == .pause }
        #expect(window?.start == 5)
        // 15 s + 10 s with an intro bumper: the middle is in the first clip; the second holds.
        var intro = options
        intro.includeIntroBumper = true
        #expect(Steps.pauseStart(intro, length: 25, cuts: [15]) == 20)
        // The middle's clip is eligible: the middle itself.
        #expect(Steps.pauseStart(intro, length: 30, cuts: [10, 20]) == 15)
        #expect(Steps.pauseStart(options, length: 30, cuts: nil) == 15)
        // One clip with a bumper, or a recipe transition at every join: none.
        #expect(Steps.pauseStart(intro, length: 30, cuts: []) == nil)
        var recipe = options
        recipe.transitionChoice = TransitionRecipes.names[0]
        #expect(Steps.pauseStart(recipe, length: 30, cuts: [10, 20]) == nil)
        #expect(Steps.pauseStart(recipe, length: 30, cuts: []) == 15)
    }

    @Test("B-roll ending under something new names the new thing; a title leaving with it is named")
    func bRollBoundaryLabels() {
        // A short reel's end card starts as the cutaway ends.
        let endCard = Steps.steps(windows: [Steps.Window(element: .captions, start: 0, end: 6),
                                            Steps.Window(element: .bRoll, start: 2, end: 6),
                                            Steps.Window(element: .endCard, start: 6, end: 9)], length: 6)
        #expect(endCard.map(\.label) == ["0:00 Captions", "0:02 B-roll", "0:06 End card"])
        // A title starting as the cutaway ends.
        let titleStarts = Steps.steps(windows: [Steps.Window(element: .captions, start: 0, end: 30),
                                                Steps.Window(element: .bRoll, start: 2, end: 8),
                                                Steps.Window(element: .title(0), start: 8, end: 20)], length: 30)
        #expect(titleStarts.map(\.label).contains("0:08 Title"))
        // A title ending with the cutaway.
        let titleEnds = Steps.steps(windows: [Steps.Window(element: .captions, start: 0, end: 30),
                                              Steps.Window(element: .title(0), start: 0, end: 8),
                                              Steps.Window(element: .bRoll, start: 2, end: 8)], length: 30)
        #expect(titleEnds.map(\.label).contains("0:08 B-roll, Title off"))
    }

    @Test("The fixed overlay runs over the end card, as the render lays it over the whole cut")
    func titleOverEndCard() {
        var options = options()
        options.fixedOverlayTemplate = "Title"
        options.fixedOverlayDuration = 0
        let steps = Steps.steps(options: options, length: 30,
                                context: context([title([(0, 1000)])], logo: true, endCard: true))
        let last = steps.last
        #expect(last?.shows.contains(.endCard) == true)
        #expect(Steps.overlayLength(steps: steps, length: 30) == 30 + WizardEngine.outroCardSeconds)
        #expect(Steps.overlayLength(length: 30, makesEndCard: false) == 30)
    }

    @Test("Reel time walks passages in order and stays inside the last")
    func passageTime() {
        let passages: [ClosedRange<Double>] = [10...14, 50...56]
        #expect(Steps.passageTime(reelTime: 1, passages: passages)?.index == 0)
        #expect(Steps.passageTime(reelTime: 1, passages: passages)?.time == 11)
        #expect(Steps.passageTime(reelTime: 5, passages: passages)?.index == 1)
        #expect(Steps.passageTime(reelTime: 5, passages: passages)?.time == 51)
        let past = Steps.passageTime(reelTime: 40, passages: passages)
        #expect(past?.index == 1 && (past?.time ?? 99) < 56)
        #expect(Steps.footageTime(anchor: 20, reelTime: 12, sceneStart: 18, sceneEnd: 25) < 25)
        #expect(Steps.footageTime(anchor: 20, reelTime: 2, sceneStart: 18, sceneEnd: 25) == 22)
    }

    @Test("Renders go current step first, then next, then previous, outward")
    func renderOrder() {
        #expect(Steps.renderOrder(count: 5, current: 2) == [2, 3, 1, 4, 0])
        #expect(Steps.renderOrder(count: 3, current: 0) == [0, 1, 2])
        #expect(Steps.renderOrder(count: 0, current: 0).isEmpty)
    }
}
