import Foundation

/// A recipe's preview as steps through the reel: one still each time an
/// element the recipe adds appears or leaves (docs/Recipe-Preview-Steps-Plan.md).
/// Every window comes from the setting or rule the render uses, so a step
/// shows what the finished reel shows at that time.
nonisolated enum RecipePreviewSteps {
    /// Something a recipe lays over (or splices into) the footage.
    enum Element: Hashable, Sendable, Comparable, CustomStringConvertible {
        /// One item of the fixed overlay's design, by its place in the expanded block (texts, then images).
        case title(Int)
        case headline
        case nameTag
        case captions
        case bRoll
        case pause
        case watermark
        case endCard
        /// The opening and closing bumper clips.
        case intro
        case outro

        /// The order names are listed in a label.
        var rank: Int {
            switch self {
            case .title: 0
            case .headline: 1
            case .nameTag: 2
            case .captions: 3
            case .bRoll: 4
            case .pause: 5
            case .endCard: 6
            case .watermark: 7
            case .intro: 8
            case .outro: 9
            }
        }

        static func < (lhs: Element, rhs: Element) -> Bool {
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if case .title(let a) = lhs, case .title(let b) = rhs { return a < b }
            return false
        }

        var description: String {
            switch self {
            case .title(let index): "title\(index)"
            case .headline: "headline"
            case .nameTag: "nameTag"
            case .captions: "captions"
            case .bRoll: "bRoll"
            case .pause: "pause"
            case .watermark: "watermark"
            case .endCard: "endCard"
            case .intro: "intro"
            case .outro: "outro"
            }
        }

        var isTitle: Bool { if case .title = self { true } else { false } }
    }

    /// Where one element is on screen, on the reel's clock.
    struct Window: Equatable, Sendable {
        var element: Element
        var start: Double
        var end: Double
    }

    struct Step: Equatable, Sendable, Hashable {
        /// Where the step's stretch of the reel starts and ends.
        var start: Double
        var end: Double
        /// The moment drawn: a little inside the stretch, so fades are over.
        var time: Double
        var label: String
        var shows: Set<Element>
        /// What the still is called under it (`RecipePreviewLooks`).
        var name = ""
        /// The source time drawn when it is not the step's own place in the
        /// reel: a pause, or the other person speaking.
        var footage: Double? = nil

        /// Stable text identity for cache keys.
        var key: String {
            String(format: "%.2f|", time) + shows.sorted().map(\.description).joined(separator: ",")
        }
    }

    /// Steps shorter than this are folded into a neighbour.
    static let shortest = 0.4
    static let maximumSteps = 7
    /// The reel's length when the recipe sets none.
    static let defaultLength = 30.0
    /// How far inside its stretch a step is drawn, at most.
    static let settle = 0.6

    /// What the step plan needs beyond the options; a pure value so tests
    /// need no profile on disk.
    struct Context: Sendable {
        var templates: [OverlayTemplate]
        /// The profile has a logo for the corner watermark.
        var hasLogo: Bool
        /// The render would make the branded end card (`WizardEngine.makesOutroCard`).
        var makesEndCard: Bool
        /// Seconds into the reel the first word is spoken.
        var firstWord: Double = 0
        /// The first clip's length; nil is the whole reel (one long take, or
        /// cuts the AI picks). A name tag runs the length of its clip.
        var firstClip: Double? = nil
        /// The headline card has words: false when a reel's title is known to
        /// be empty (Nano with the Title left blank), so the render draws none.
        var hasHeadline = true
        /// Reel times where one clip ends and the next begins (a Nano reel's
        /// passages, a set cadence's cuts); nil when the AI picks the cuts,
        /// read as several clips with the pause in a middle one.
        var cuts: [Double]? = nil
        /// The bumpers' lengths. The render puts them in first, then lays the
        /// overlays over the finished cut, so times count from the opening clip.
        var intro = 0.0
        var outro = 0.0

        init(templates: [OverlayTemplate], hasLogo: Bool, makesEndCard: Bool, firstWord: Double = 0, firstClip: Double? = nil,
             hasHeadline: Bool = true, cuts: [Double]? = nil) {
            self.templates = templates
            self.hasLogo = hasLogo
            self.makesEndCard = makesEndCard
            self.firstWord = firstWord
            self.firstClip = firstClip
            self.hasHeadline = hasHeadline
            self.cuts = cuts
        }

        init(options: WizardOptions, profile: BrandProfile, templates: [OverlayTemplate],
             firstWord: Double = 0, firstClip: Double? = nil, hasHeadline: Bool = true, cuts: [Double]? = nil) {
            self.init(templates: templates, hasLogo: profile.logoURL != nil,
                      makesEndCard: WizardEngine.makesOutroCard(options: options, profile: profile),
                      firstWord: firstWord, firstClip: firstClip, hasHeadline: hasHeadline, cuts: cuts)
        }
    }

    /// The clip a reel time falls in, of how many, given the cuts; nil when
    /// the cuts are not known.
    static func clip(at time: Double, length: Double, cuts: [Double]?) -> (index: Int, count: Int)? {
        guard let cuts else { return nil }
        let inside = Set(cuts.filter { $0 > 0 && $0 < length }).sorted()
        return (inside.filter { $0 <= time }.count, inside.count + 1)
    }

    /// Cuts every `pacing` interval over `length`; nil for automatic
    /// pacing, where the AI picks the cuts.
    static func pacingCuts(_ pacing: EditPacing, length: Double) -> [Double]? {
        pacing.cadence == .automatic ? nil : pacing.markers(until: length)
    }

    /// A recipe's options as its preview reads them. `RecipeOptions.options`
    /// starts from `WizardOptions()`, where the headline and the end card are
    /// on; Express never makes either and Nano only when the recipe says so,
    /// and the Full wizard's headline exists only when the AI writes one. So
    /// a recipe preview shows them only when the recipe itself turns them on.
    static func recipeOptions(_ options: WizardOptions, settings: [String: JSONSetting]) -> WizardOptions {
        var result = options
        result.includeHeadline = settings["includeHeadline"]?.bool == true
        result.includeOutro = settings["includeOutro"]?.bool == true
        return result
    }

    /// Automatic cutaways, as the render adds them (`WizardPodcastBRoll.adding`
    /// behind the engine's gate): never with manual B-roll (a preview knows
    /// no manual cuts, and Nano attaches none), only for formats that take
    /// B-roll, with the switch on and B-roll instructions (VIP focus alone
    /// keeps the VIP on screen and adds no cutaways).
    static func addsAutomaticBRoll(_ options: WizardOptions) -> Bool {
        options.manualBRoll != true
            && (ReelRecipe.recipe(id: options.formatPreset) ?? .custom).capabilities.bRoll
            && options.requestsBRollBreaks
    }

    /// A pause on contact the render can make on `clip` (index, count; nil
    /// is a middle clip of several): a hold asked for, and none of the rules
    /// of `WizardStrikePauses.skipReason` that a preview can know: a dubbed
    /// run, automatic cutaways covering the held frame, a middle bumper, an
    /// intro bumper on the first clip or an outro bumper on the last, and a
    /// recipe transition at a join (a chosen recipe effect is at every join
    /// between clips; a single clip has none).
    /// Drawn pauses follow drawings made on the footage, which a preview cannot know.
    static func makesPause(_ options: WizardOptions, clip: (index: Int, count: Int)? = nil) -> Bool {
        guard WizardStrikePauses.requested(options), !options.dubbedRun, !options.includeMiddleBumper,
              !addsAutomaticBRoll(options) else { return false }
        let isFirst = clip?.index == 0
        let isLast = clip.map { $0.index == $0.count - 1 } ?? false
        if isFirst, options.includeIntroBumper { return false }
        if isLast, options.includeOutroBumper { return false }
        let joins = (clip?.count ?? 2) > 1
        if joins, TransitionRecipes.isRecipe(options.transitionChoice) { return false }
        return true
    }

    /// Where a pause on contact starts on a reel of `length`: the middle,
    /// when the clip there can hold (`makesPause`); else, with the cuts
    /// known, the eligible clip nearest the middle (its middle, or the
    /// reel's middle when that is inside it), as `WizardStrikePauses` judges
    /// each clip on its own. Nil when no clip can hold.
    static func pauseStart(_ options: WizardOptions, length: Double, cuts: [Double]?) -> Double? {
        let middle = length / 2
        guard let cuts else { return makesPause(options) ? middle : nil }
        let inside = Set(cuts.filter { $0 > 0 && $0 < length }).sorted()
        let bounds = [0] + inside + [length]
        let count = inside.count + 1
        var best: Double?
        for index in 0..<count where makesPause(options, clip: (index, count)) {
            let lower = bounds[index], upper = bounds[index + 1]
            // A cut time belongs to the clip it starts (`clip(at:)`).
            let start = middle >= lower && middle < upper ? middle : (lower + upper) / 2
            if best.map({ abs(start - middle) < abs($0 - middle) }) ?? true { best = start }
        }
        return best
    }

    /// Elements a cutaway covers: the render burns the logo, headline, name
    /// tags and captions into the clip under it; only the fixed overlay and a
    /// template watermark (final overlay blocks) stay on top.
    static func hiddenUnderBRoll(watermarkIsLogo: Bool, headlineIsCard: Bool = true) -> Set<Element> {
        var hidden: Set<Element> = [.nameTag, .captions]
        if watermarkIsLogo { hidden.insert(.watermark) }
        // A headline design is a final overlay block too, on top of a cutaway.
        if headlineIsCard { hidden.insert(.headline) }
        return hidden
    }

    /// The length the fixed overlay and a template watermark are placed over:
    /// the render lays them over the whole cut, end card included.
    static func overlayLength(length: Double, makesEndCard: Bool, bumpers: Double = 0) -> Double {
        length + (makesEndCard ? WizardEngine.outroCardSeconds : 0) + bumpers
    }

    /// The same from a planned step list: up to the end of its end card.
    static func overlayLength(steps: [Step], length: Double) -> Double {
        max(length, steps.filter { $0.shows.contains(.endCard) || $0.shows.contains(.outro) }.map(\.end).max() ?? length)
    }

    /// The reel length a recipe's preview walks: its target, else 30 s.
    static func length(options: WizardOptions) -> Double {
        options.targetDurationSeconds.map(Double.init).flatMap { $0 > 0 ? $0 : nil } ?? defaultLength
    }

    /// The fixed overlay block as the render places it over a reel of `length`.
    static func titleBlock(options: WizardOptions, templates: [OverlayTemplate], length: Double) -> OverlayBlockItem? {
        WizardFixedOverlay.block(options: options, templates: templates, totalDuration: length)
    }

    /// Every element's window on the reel's clock. The end card follows the
    /// last clip; everything else sits inside `0..<length`, which an opening
    /// clip moves back by its own length.
    static func windows(options: WizardOptions, length: Double, context: Context) -> [Window] {
        guard length > 0, length.isFinite else { return [] }
        var result: [Window] = []
        // The fixed overlay and a template watermark cover the end card too.
        let overlayLength = overlayLength(length: length, makesEndCard: context.makesEndCard, bumpers: context.intro + context.outro)
        /// A window of the footage itself, on the finished reel's clock.
        func clip(_ element: Element, _ start: Double, _ end: Double) -> Window {
            Window(element: element, start: context.intro + start, end: context.intro + end)
        }
        // Fixed overlay: each item of the design at its own start and end.
        if let block = titleBlock(options: options, templates: context.templates, length: overlayLength) {
            var document = TimelineDocument()
            document.overlayBlocks = [block]
            let expanded = document.expandingOverlayBlocks()
            let items = expanded.textOverlays.map { ($0.startTime, $0.endTime) }
                + expanded.imageOverlays.map { ($0.startTime, $0.endTime) }
            for (index, item) in items.enumerated() where item.1 > item.0 {
                result.append(Window(element: .title(index), start: item.0, end: min(overlayLength, item.1)))
            }
        }
        // The headline card is burned onto every clip, when it has words.
        // A headline design runs over the whole cut from its own start, for its own length.
        if options.includeHeadline, context.hasHeadline {
            if WizardFixedOverlay.headlineTemplate(options: options, templates: context.templates) != nil {
                let start = min(max(0, options.headlineStart ?? 0), overlayLength)
                let end = options.headlineDuration.flatMap { $0 > 0 ? min(overlayLength, start + $0) : nil } ?? overlayLength
                // As the render: a window too short for the block draws nothing.
                if end - start >= WizardFixedOverlay.minimumDuration {
                    result.append(Window(element: .headline, start: start, end: end))
                }
            } else {
                result.append(clip(.headline, 0, length))
            }
        }
        // A name tag runs the length of the clip it labels.
        if options.usesNameTags {
            result.append(clip(.nameTag, 0, min(length, context.firstClip ?? length)))
        }
        if options.addCaptions {
            let first = min(max(0, context.firstWord), length)
            if first < length { result.append(clip(.captions, first, length)) }
        }
        // The first cutaway: no sooner than the planner's lead-in, no longer
        // than its longest cut, inside the first clip.
        if addsAutomaticBRoll(options) {
            let vip = options.requestedFraming.subject == .vipFocus
            let start = vip ? VIPBRollSchedule.lead : PodcastHighlightBRollPlanner.leadIn
            let span = vip ? VIPBRollSchedule.maximum : PodcastHighlightBRollPlanner.longestCut
            let end = min(length, start + span)
            if end > start { result.append(clip(.bRoll, start, end)) }
        }
        // A pause on contact: the hold the recipe asks for, where a strike
        // lands. The strike's place is the footage's; the middle stands in.
        if let hold = options.strikeImpactFreeze,
           let start = pauseStart(options, length: length, cuts: context.cuts) {
            let end = min(length, start + max(hold, shortest))
            if end > start { result.append(clip(.pause, start, end)) }
        }
        if options.includeWatermark {
            // A template watermark is a final overlay over the whole cut; the
            // logo (also the fallback for a missing template) is burned onto each clip.
            if WizardFixedOverlay.watermarkBlock(options: options, templates: context.templates,
                                                 totalDuration: overlayLength) != nil {
                result.append(Window(element: .watermark, start: 0, end: overlayLength))
            } else if context.hasLogo {
                result.append(clip(.watermark, 0, length))
            }
        }
        if context.makesEndCard {
            result.append(clip(.endCard, length, length + WizardEngine.outroCardSeconds))
        }
        if context.intro > 0 { result.append(Window(element: .intro, start: 0, end: context.intro)) }
        if context.outro > 0 { result.append(Window(element: .outro, start: overlayLength - context.outro, end: overlayLength)) }
        return result
    }

    /// The steps for a recipe's options over a reel of `length` seconds.
    static func steps(options: WizardOptions, length: Double, context: Context) -> [Step] {
        let templateWatermark = options.includeWatermark
            && WizardFixedOverlay.watermarkBlock(options: options, templates: context.templates,
                                                 totalDuration: overlayLength(length: length, makesEndCard: context.makesEndCard,
                                                                             bumpers: context.intro + context.outro)) != nil
        let headlineDesigned = WizardFixedOverlay.headlineTemplate(options: options, templates: context.templates) != nil
        return steps(windows: windows(options: options, length: length, context: context), length: context.intro + length,
                     hiddenUnderBRoll: hiddenUnderBRoll(watermarkIsLogo: !templateWatermark, headlineIsCard: !headlineDesigned))
    }

    /// One step per change in what is visible, merged and capped. While
    /// B-roll cuts in, `hiddenUnderBRoll` is not visible (the cutaway covers it).
    static func steps(windows: [Window], length: Double,
                      hiddenUnderBRoll: Set<Element> = hiddenUnderBRoll(watermarkIsLogo: true)) -> [Step] {
        guard length > 0, length.isFinite else { return [] }
        let total = windows.map(\.end).max().map { max($0, length) } ?? length
        let boundaries = Set([0, total] + windows.flatMap { [$0.start, $0.end] })
            .filter { $0 >= 0 && $0 <= total }.sorted()
        func visible(at time: Double) -> Set<Element> {
            let shows = Set(windows.filter { $0.start <= time && time < $0.end }.map(\.element))
            return shows.contains(.bRoll) ? shows.subtracting(hiddenUnderBRoll) : shows
        }
        // Stretches between boundaries, joined where nothing changes. `start`
        // and `end` are the stretch a step stands for; `activeStart` and
        // `activeEnd` where its `shows` really hold, which a merge into a
        // neighbour does not widen, so the drawn moment shows them.
        struct Span {
            var start: Double, end: Double, shows: Set<Element>
            var activeStart: Double, activeEnd: Double
        }
        var spans: [Span] = []
        for (start, end) in zip(boundaries, boundaries.dropFirst()) where end > start {
            let shows = visible(at: (start + end) / 2)
            if let last = spans.last, last.shows == shows {
                spans[spans.count - 1].end = end
                spans[spans.count - 1].activeEnd = end
            } else {
                spans.append(Span(start: start, end: end, shows: shows, activeStart: start, activeEnd: end))
            }
        }
        // A blink is folded into the stretch after it (the last into the one before).
        func joinEqual() {
            var joined: [Span] = []
            for span in spans {
                if let last = joined.last, last.shows == span.shows {
                    joined[joined.count - 1].end = span.end
                    // Two stretches of the same elements: draw in the longer.
                    if span.activeEnd - span.activeStart > last.activeEnd - last.activeStart {
                        joined[joined.count - 1].activeStart = span.activeStart
                        joined[joined.count - 1].activeEnd = span.activeEnd
                    }
                } else {
                    joined.append(span)
                }
            }
            spans = joined
        }
        while spans.count > 1, let index = spans.indices.first(where: { spans[$0].end - spans[$0].start < shortest }) {
            if index + 1 < spans.count {
                spans[index + 1].start = spans[index].start
            } else {
                spans[index - 1].end = spans[index].end
            }
            spans.remove(at: index)
            joinEqual()
        }
        // At most `maximumSteps`: the shortest middle stretches go first; the
        // first and last are always kept.
        while spans.count > maximumSteps {
            let middle = spans.indices.dropFirst().dropLast()
            guard let index = middle.min(by: { (spans[$0].end - spans[$0].start) < (spans[$1].end - spans[$1].start) }) else { break }
            spans[index - 1].end = spans[index].end
            spans.remove(at: index)
            joinEqual()
        }
        var previous: Set<Element> = []
        return spans.enumerated().map { offset, span in
            let label = Self.label(at: span.start, shows: span.shows, before: previous, first: offset == 0,
                                   hiddenUnderBRoll: hiddenUnderBRoll)
            previous = span.shows
            let time = span.activeStart + min(settle, (span.activeEnd - span.activeStart) / 2)
            return Step(start: span.start, end: span.end, time: time, label: label, shows: span.shows)
        }
    }

    /// "0:03 Name tag": what is new at the step, or what left.
    /// `hiddenUnderBRoll`: what a cutaway covers, so what comes back when it
    /// ends is not new.
    static func label(at time: Double, shows: Set<Element>, before: Set<Element>, first: Bool,
                      hiddenUnderBRoll: Set<Element> = hiddenUnderBRoll(watermarkIsLogo: true)) -> String {
        let added = shows.subtracting(before)
        let removed = before.subtracting(shows)
        func names(_ elements: Set<Element>, all: Set<Element>) -> [String] {
            var result: [String] = []
            let titles = elements.filter(\.isTitle).sorted()
            if let firstTitle = titles.first {
                // A later item of the design joining one already on screen.
                if all.contains(where: { $0.isTitle && !elements.contains($0) }),
                   case .title(let index) = firstTitle {
                    result.append("Title, part \(index + 1)")
                } else {
                    result.append("Title")
                }
            }
            for element in elements.filter({ !$0.isTitle }).sorted() {
                result.append(name(element))
            }
            return result
        }
        let stamp = clock(time)
        // Back from a cutaway: what it covered returns, which is the B-roll
        // ending; something new at the same time (an end card, a title) is
        // what the step is for.
        if removed.contains(.bRoll) {
            let fresh = added.subtracting(hiddenUnderBRoll)
            if !fresh.isEmpty {
                return stamp + " " + names(fresh, all: shows).joined(separator: ", ")
            }
            let titleGone = removed.contains(where: \.isTitle) && !shows.contains(where: \.isTitle)
            let others = removed.subtracting([.bRoll]).filter { !$0.isTitle }.sorted().map { name($0) }
            return stamp + " " + (["B-roll"] + (titleGone ? ["Title"] : []) + others).joined(separator: ", ") + " off"
        }
        if !added.isEmpty {
            return stamp + " " + names(added, all: shows).joined(separator: ", ")
        }
        if !removed.isEmpty {
            // A title item leaving while others stay is the title changing.
            let titleGone = removed.contains(where: \.isTitle) && !shows.contains(where: \.isTitle)
            let titleChanged = removed.contains(where: \.isTitle) && shows.contains(where: \.isTitle)
            var parts = removed.filter { !$0.isTitle }.sorted().map { name($0) }
            if titleGone { parts.insert("Title", at: 0) }
            if parts.isEmpty, titleChanged { return stamp + " Title changes" }
            return stamp + " " + parts.joined(separator: ", ") + " off"
        }
        return stamp + (first ? " Start" : "")
    }

    static func name(_ element: Element) -> String {
        switch element {
        case .title: "Title"
        case .headline: "Headline"
        case .nameTag: "Name tag"
        case .captions: "Captions"
        case .bRoll: "B-roll"
        case .pause: "Pause on contact"
        case .watermark: "Logo"
        case .endCard: "End card"
        case .intro: "Opening clip"
        case .outro: "Closing clip"
        }
    }

    /// "0:41": minutes and seconds, the second the stretch starts in.
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// The footage time a step draws: the anchor moment plus the step's
    /// reel time, kept inside the scene.
    static func footageTime(anchor: Double, reelTime: Double, sceneStart: Double, sceneEnd: Double) -> Double {
        let upper = max(sceneStart, sceneEnd - 0.05)
        return min(upper, max(sceneStart, anchor + reelTime))
    }

    /// Where reel time falls in passages played one after another: the
    /// passage's index and the source time. Past the end, the last frame.
    static func passageTime(reelTime: Double, passages: [ClosedRange<Double>]) -> (index: Int, time: Double)? {
        guard !passages.isEmpty else { return nil }
        var cursor = 0.0
        for (index, passage) in passages.enumerated() {
            let length = passage.upperBound - passage.lowerBound
            if reelTime < cursor + length || index == passages.count - 1 {
                let time = passage.lowerBound + min(max(0, reelTime - cursor), max(0, length - 0.05))
                return (index, time)
            }
            cursor += length
        }
        return nil
    }

    /// The order to render steps in: the current one, then outward.
    static func renderOrder(count: Int, current: Int) -> [Int] {
        guard count > 0 else { return [] }
        let current = min(max(0, current), count - 1)
        // Next before previous: stepping forward is the common move.
        var order = [current]
        var distance = 1
        while order.count < count {
            if current + distance < count { order.append(current + distance) }
            if current - distance >= 0 { order.append(current - distance) }
            distance += 1
        }
        return order
    }
}
