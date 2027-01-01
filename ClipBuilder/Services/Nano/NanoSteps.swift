import Foundation

/// Nano's four steps (docs/Nano-Steps-Plan.md): Video › Recipe ›
/// Transcript › Preview. Pure rules: which step can open, which videos and
/// recipes Nano lists, what a recipe sets, and how the AI's passages are
/// fitted to the recipe's length.
nonisolated enum NanoStep: Int, CaseIterable, Comparable, Sendable {
    case video, recipe, transcript, preview

    var title: String {
        switch self {
        case .video: "Video"
        case .recipe: "Recipe"
        case .transcript: "Transcript"
        case .preview: "Preview"
        }
    }

    var number: Int { rawValue + 1 }

    static func < (a: NanoStep, b: NanoStep) -> Bool { a.rawValue < b.rawValue }

    var next: NanoStep? { NanoStep(rawValue: rawValue + 1) }
    var previous: NanoStep? { NanoStep(rawValue: rawValue - 1) }

    /// What a step needs before it can open.
    struct Facts: Equatable, Sendable {
        var hasVideo = false
        /// The video's type is one Nano makes.
        var typed = false
        var hasTranscript = false
        var hasRecipe = false
        var hasPassages = false
        /// The saved reel was read; until then `hasPassages` only guesses.
        var passagesRead = true
    }

    /// The furthest step the facts allow.
    static func reachable(_ facts: Facts) -> NanoStep {
        guard facts.hasVideo, facts.typed else { return .video }
        guard facts.hasRecipe, facts.hasTranscript else { return .recipe }
        guard facts.hasPassages else { return .transcript }
        return .preview
    }

    /// Why Continue is off on `step`; nil when it can go on.
    static func blocker(at step: NanoStep, _ facts: Facts) -> String? {
        switch step {
        case .video:
            if !facts.hasVideo { return "Pick a video" }
            if !facts.typed { return "Set the video's type first" }
        case .recipe:
            if !facts.hasRecipe { return "Pick a recipe" }
            if !facts.hasTranscript { return "The video needs a transcript first" }
        case .transcript:
            if !facts.passagesRead { return "Reading the reel…" }
            if !facts.hasPassages { return "Keep at least one passage" }
        case .preview:
            return nil
        }
        return nil
    }

    /// A step bar item opens a step already reached (`reached`: the furthest
    /// opened since the video or recipe changed) that the facts still allow.
    static func canOpen(_ step: NanoStep, from current: NanoStep, reached: NanoStep = .video, _ facts: Facts) -> Bool {
        step <= max(current, reached) && step <= reachable(facts)
    }

    /// The step to show after the facts changed under it (the video lost its
    /// transcript, the reel lost its clips): the step itself when it still can.
    static func clamped(_ step: NanoStep, _ facts: Facts) -> NanoStep {
        min(step, reachable(facts))
    }
}

/// Step 1: which videos Nano lists.
nonisolated enum NanoVideoFilter {
    /// The types Nano makes reels of.
    static let types: [VideoType] = [.interview, .podcast, .talkingHead]

    static func isNanoType(_ type: VideoType?) -> Bool {
        type.map { types.contains($0) } ?? false
    }

    /// A recipe for any kind of video Nano makes, or for no kind in particular.
    static func takes(_ recipe: VideoRecipe) -> Bool { types.contains { VideoRecipes.pickable(recipe, type: $0) } }

    struct Split: Equatable, Sendable {
        /// Interviews, podcasts, talking heads and videos with no type yet, in the given order.
        var listed: [VideoRecord]
        /// The other types and how many of each, most first.
        var others: [(type: VideoType, count: Int)]

        static func == (a: Split, b: Split) -> Bool {
            a.listed == b.listed && a.others.map(\.type) == b.others.map(\.type) && a.others.map(\.count) == b.others.map(\.count)
        }
    }

    /// A video with no type is listed (with Set Type); every other type is
    /// counted for the "made in Express or Full" line.
    static func split(_ videos: [VideoRecord]) -> Split {
        var listed: [VideoRecord] = []
        var counts: [VideoType: Int] = [:]
        for video in videos {
            if let type = video.type, !types.contains(type) {
                counts[type, default: 0] += 1
            } else {
                listed.append(video)
            }
        }
        let others = counts.map { (type: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.type.rawValue < $1.type.rawValue }
        return Split(listed: listed, others: others)
    }

    /// Downloadable videos first; the rest wait for whoever has them.
    static func away(_ videos: [VideoRecord], search: String) -> [VideoRecord] {
        let shown = filtered(videos, search: search)
        return shown.filter { $0.driveFileID != nil } + shown.filter { $0.driveFileID == nil }
    }

    /// Why a video that is not here cannot be picked.
    static func awayText(_ video: VideoRecord) -> String {
        video.driveFileID != nil ? "On Google Drive. Download it to use it here."
            : "Never uploaded to Google Drive. It is only on the Mac it was added on."
    }

    /// "1 ready on this Mac · 2 on Google Drive · 1 never uploaded"; nil when all are here.
    static func whereLine(here: Int, away: [VideoRecord]) -> String? {
        guard !away.isEmpty else { return nil }
        let drive = away.count { $0.driveFileID != nil }, nowhere = away.count - drive
        return (["\(here) on this Mac"] + (drive > 0 ? ["\(drive) on Google Drive"] : [])
            + (nowhere > 0 ? ["\(nowhere) never uploaded"] : [])).joined(separator: " · ")
    }

    /// "3 other videos in this project (2 fights, 1 training) are made in
    /// Express or Full."; nil when there are none.
    static func othersLine(_ others: [(type: VideoType, count: Int)]) -> String? {
        let total = others.reduce(0) { $0 + $1.count }
        guard total > 0 else { return nil }
        let parts = others.map { "\($0.count) \(noun($0.type, count: $0.count))" }
        let subject = total == 1 ? "1 other video in this project" : "\(total) other videos in this project"
        return "\(subject) (\(parts.joined(separator: ", "))) \(total == 1 ? "is" : "are") made in Express or Full."
    }

    static func noun(_ type: VideoType, count: Int) -> String {
        let one: String = switch type {
        case .fight: "fight"
        case .training: "training"
        case .recap: "fight recap"
        case .screen: "screen recording"
        case .other: "other"
        case .interview: "interview"
        case .podcast: "podcast"
        case .talkingHead: "talking head"
        }
        // "1 training, 2 training": the word has no plural here.
        guard count != 1, type != .training, type != .other else { return one }
        return one + "s"
    }

    /// The search field.
    static func filtered(_ videos: [VideoRecord], search: String) -> [VideoRecord] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return videos.filter { video in
            query.isEmpty || video.filename.localizedCaseInsensitiveContains(query)
        }
    }
}

/// Step 2: which recipes Nano offers, in which sections.
nonisolated enum NanoRecipeFilter {
    struct Section: Equatable, Sendable {
        var title: String
        var recipes: [VideoRecipe]
    }

    /// The recipes for the video's type only, newest change first, in one
    /// section (docs/Recipe-Kinds-Plan.md: picking shows only recipes for
    /// the video's type). A recipe with several kinds shows for each of them.
    /// No type lists every recipe; a type with no recipe gives no section.
    static func sections(_ recipes: [VideoRecipe], type: VideoType?) -> [Section] {
        let list = VideoRecipes.picking(recipes, type: type)
        guard !list.isEmpty else { return [] }
        return [Section(title: type.map(title(for:)) ?? "All recipes", recipes: list)]
    }

    static func title(for type: VideoType) -> String {
        switch type {
        case .interview: "For interviews"
        case .podcast: "For podcasts"
        case .talkingHead: "For talking heads"
        default: "For \(type.label.lowercased())"
        }
    }

    /// Whether a reel is the whole clip instead of picked passages. The
    /// video's type decides: a recipe for several types must not make an
    /// interview a whole-clip reel. The recipe's kinds count only for a
    /// video with no type.
    static func usesWholeClip(type: VideoType?, recipe: VideoRecipe?) -> Bool {
        if let type { return type == .talkingHead }
        return recipe?.matches(kind: VideoRecipes.talkingHeadKind) == true
    }

    /// Every recipe Nano offers, in section order.
    static func offered(_ recipes: [VideoRecipe], type: VideoType?) -> [VideoRecipe] {
        sections(recipes, type: type).flatMap(\.recipes)
    }

    /// The recipes step 2 leaves out because they are made for another
    /// video type, so a missing recipe is explained instead of hidden.
    static func hidden(_ recipes: [VideoRecipe], type: VideoType?) -> [VideoRecipe] {
        let shown = Set(offered(recipes, type: type).map(\.id))
        return VideoRecipes.sorted(recipes.filter { !shown.contains($0.id) })
    }

    /// "1 more recipe is for other video types: Fight Promo (Fight)." Names
    /// up to three, then a count. Nil when nothing is left out.
    static func hiddenLine(_ hidden: [VideoRecipe]) -> String? {
        guard !hidden.isEmpty else { return nil }
        let subject = hidden.count == 1 ? "1 more recipe is" : "\(hidden.count) more recipes are"
        let named = hidden.prefix(3).map { recipe in
            let kinds = recipe.kindList.joined(separator: ", ")
            return kinds.isEmpty ? recipe.name : "\(recipe.name) (\(kinds))"
        }
        let rest = hidden.count > 3 ? " and \(hidden.count - 3) more" : ""
        return "\(subject) for other video types: \(named.joined(separator: ", "))\(rest)."
    }

    /// The recipe step 2 starts on: the one in use when Nano offers it,
    /// else the first for the video's type.
    static func initial(_ recipes: [VideoRecipe], type: VideoType?, inUse: String?) -> VideoRecipe? {
        let offered = offered(recipes, type: type)
        return offered.first { $0.id == inUse } ?? offered.first
    }
}

/// What a recipe sets, as the step 2 inspector and step 4's summary list it.
nonisolated enum NanoRecipeSummary {
    struct Row: Equatable, Sendable, Identifiable {
        var label: String
        var value: String
        /// A quieter second line.
        var note: String? = nil
        var id: String { label }
    }

    /// Step 2's column: only what the recipe turns on, and one line naming
    /// what it leaves off. `languages`: this reel's, by name. `ending`: the
    /// closing clip's name.
    static func column(_ rows: [Row], languages: [String], ending: String?,
                       languagesNote: String? = "Change them in the next step") -> (rows: [Row], off: String?) {
        var shown: [Row] = [], off: [String] = []
        let length = rows.first { $0.label == "Length" }?.value
        for row in rows where row.label != "Length" {
            if row.value == "None" || row.value == "Off" { off.append(row.label.lowercased()); continue }
            switch row.label {
            case "Layout":
                shown.append(Row(label: "Layout", value: [row.value, length].compactMap { $0 }.enumerated().map { index, part in
                    // One sentence: "16:9, original framing, about 58 s".
                    index == 0 ? part.split(separator: ", ").enumerated().map { $0 == 0 ? String($1) : $1.lowercased() }.joined(separator: ", ")
                        : part.prefix(1).lowercased() + part.dropFirst()
                }.joined(separator: ", ")))
            case "Title":
                // The design's name is in the recipe; two lines of it push Languages off.
                shown.append(Row(label: "Title", value: row.value.hasPrefix("AI writes it") ? "AI writes it, you can edit it" : row.value))
            case "Music":
                shown.append(Row(label: "Sound", value: row.value == "Any track" ? "Music, any track" : row.value))
            case "End":
                shown.append(Row(label: "Ends with", value: row.value == "Outro video" ? ending ?? row.value : row.value))
            case "Languages":
                shown.append(Row(label: "Languages",
                                 value: languages.isEmpty ? row.value : languages.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))),
                                 note: languagesNote))
            default: shown.append(row)
            }
        }
        return (shown, off.isEmpty ? nil : "Off: " + off.joined(separator: ", "))
    }

    /// - Parameters:
    ///   - captionStyles: caption style id to its name, from the profile.
    ///   - speakers: the people who speak in the video, for Name tags.
    ///   - projectDubs: the project's dub languages, for a recipe set to Project's languages.
    ///   - lipSyncModel: this Mac's lip sync model; nil leaves the Lip sync row out.
    static func rows(_ settings: [String: JSONSetting], captionStyles: [String: String] = [:],
                     speakers: [String] = [], spokenLanguage: String? = nil, projectDubs: [String] = [],
                     lipSyncModel: LipSync.Model? = nil) -> [Row] {
        var rows: [Row] = []
        let format = RecipeDescription.aspectWord(settings)
        let framing = RecipeDescription.framingWord(settings).map { $0.capitalizedFirstLetter + " framing" }
        rows.append(Row(label: "Layout", value: [format, framing].compactMap { $0 }.joined(separator: ", ")))
        if let seconds = settings["targetDurationSeconds"]?.number, seconds > 0 {
            rows.append(Row(label: "Length", value: "About \(Int(seconds.rounded())) s"))
        } else {
            rows.append(Row(label: "Length", value: "As long as the passages"))
        }
        if settings["addCaptions"]?.bool == true {
            let style = settings["captionStyleID"]?.string.flatMap { captionStyles[$0] }
            rows.append(Row(label: "Captions", value: style ?? "On"))
        } else {
            rows.append(Row(label: "Captions", value: "None"))
        }
        rows.append(Row(label: "Title", value: titleValue(settings)))
        if settings["nameTags"]?.bool == true {
            rows.append(Row(label: "Name tags", value: speakers.isEmpty ? "On" : speakers.joined(separator: ", ")))
        } else {
            rows.append(Row(label: "Name tags", value: "None"))
        }
        if settings["useMusic"]?.bool == true {
            rows.append(Row(label: "Music", value: settings["musicTrack"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "Any track"))
        } else {
            rows.append(Row(label: "Music", value: "None"))
        }
        rows.append(Row(label: "Logo", value: settings["includeWatermark"]?.bool == true ? "On" : "None"))
        if settings["includeOutroBumper"]?.bool == true {
            rows.append(Row(label: "End", value: "Outro video"))
        } else if settings["includeOutro"]?.bool == true {
            rows.append(Row(label: "End", value: "End card"))
        }
        rows.append(Row(label: "Languages", value: languagesValue(settings, spokenLanguage: spokenLanguage, projectDubs: projectDubs)))
        if let lipSyncModel, dubs(settings, spokenLanguage: spokenLanguage, projectDubs: projectDubs) {
            rows.append(Row(label: "Lip sync", value: settings["lipSync"]?.bool == true ? "On, with \(lipSyncModel.label)" : "Off"))
            if settings["dubRoomSound"]?.bool == true { rows.append(Row(label: "Room sound", value: "Kept")) }
            let delivery = [settings["dubContext"]?.bool == true ? "Matches the conversation" : nil,
                            settings["dubExpressive"]?.bool == true ? "Expressive" : nil].compactMap(\.self)
            if !delivery.isEmpty { rows.append(Row(label: "Delivery", value: delivery.joined(separator: ", "))) }
        }
        if let speed = ReelSpeed.valid(settings["reelSpeed"]?.number) { rows.append(Row(label: "Speed", value: ReelSpeed.label(speed))) }
        return rows
    }

    /// Generate makes at least one dub with this recipe (as `languagesValue` says it).
    static func dubs(_ settings: [String: JSONSetting], spokenLanguage: String?, projectDubs: [String]) -> Bool {
        guard RecipeDescription.dubLanguage(settings) != nil, !RecipeDubAll.mutesSource(settings) else { return false }
        if RecipeDescription.followsProject(settings) { return !projectDubs.isEmpty }
        return !LanguageTarget.runDubLanguages(from: nil, fixed: RecipeDescription.dubLanguages(settings), project: ProjectLanguages(),
                                               spoken: spokenLanguage.map { [$0] } ?? []).isEmpty
    }

    static func titleValue(_ settings: [String: JSONSetting]) -> String {
        if settings["fixedOverlayEnabled"]?.bool == true {
            let template = settings["fixedOverlayTemplate"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            return template.map { "AI writes it in \($0), you can edit it" } ?? "AI writes it, you can edit it"
        }
        if settings["includeHeadline"]?.bool == true { return "A headline you can edit" }
        return "None"
    }

    /// "English, Spanish dub"; "Original" when the spoken language is unknown.
    /// A recipe set to Project's languages: "English. Dubs into this
    /// project's languages: Spanish, Portuguese".
    /// What Generate makes: a recipe that mutes its source dubs nothing, and
    /// a fixed list leaves out the spoken language, as the run does.
    static func languagesValue(_ settings: [String: JSONSetting], spokenLanguage: String?, projectDubs: [String] = []) -> String {
        let spoken = spokenLanguage.flatMap { $0.isEmpty ? nil : DubLanguageChoices.languageName($0) } ?? "Original"
        if RecipeDescription.dubLanguage(settings) != nil, RecipeDubAll.mutesSource(settings) {
            return "\(spoken). The source sound is muted, so nothing is dubbed."
        }
        if RecipeDescription.followsProject(settings) {
            return "\(spoken). " + RecipeDescription.projectDubsLine(projectDubs.map(DubLanguageChoices.languageName))
        }
        let fixed = RecipeDescription.dubLanguages(settings)
        let kept = LanguageTarget.runDubLanguages(from: nil, fixed: fixed, project: ProjectLanguages(),
                                                  spoken: spokenLanguage.map { [$0] } ?? [])
        let dubs = kept.map { DubLanguageChoices.languageName($0) + " dub" }
        return ([spoken] + dubs).joined(separator: ", ")
    }

    /// The recipe dubs into these languages.
    static func dubLanguages(_ settings: [String: JSONSetting]) -> [String] {
        LanguageTarget.cleaned(RecipeDescription.dubLanguages(settings))
    }

    /// The tile's second line: "30 s · captions, AI title".
    static func tileLine(_ settings: [String: JSONSetting]) -> String {
        var parts: [String] = []
        if settings["addCaptions"]?.bool == true { parts.append("captions") }
        if settings["fixedOverlayEnabled"]?.bool == true || settings["includeHeadline"]?.bool == true { parts.append("title") }
        if settings["nameTags"]?.bool == true { parts.append("name tags") }
        if settings["useMusic"]?.bool == true { parts.append("music") }
        let dubs = dubLanguages(settings)
        // A muted recipe dubs nothing (`languagesValue`).
        if RecipeDescription.dubLanguage(settings) != nil, RecipeDubAll.mutesSource(settings) {
        } else if RecipeDescription.followsProject(settings) {
            parts.append("project's languages")
        } else if !dubs.isEmpty {
            parts.append(dubs.map { ProjectLanguageResolver.languageCode($0).uppercased() }.joined(separator: " · ") + " dub")
        }
        let length = settings["targetDurationSeconds"]?.number.flatMap { $0 > 0 ? "\(Int($0.rounded())) s" : nil } ?? "Any length"
        return parts.isEmpty ? length : "\(length) · " + parts.joined(separator: ", ")
    }
}

/// Step 3: the AI's passages fitted to the recipe's length.
nonisolated enum NanoPassagePick {
    /// The length a recipe with no target aims for.
    static let defaultTarget = 30.0
    /// The lengths offered for one video in place of the recipe's.
    static let lengths: [Double] = [15, 20, 30, 45, 60, 90, 120, 180]
    /// What a typed length is held to, in seconds.
    static let lengthLimits: ClosedRange<Double> = 5...600
    /// A reel may run this much over its target before a passage is left out.
    static let overrun = 1.25

    /// Sharing words, not only an edge: one passage may start where another ends.
    static func overlap(_ a: ClosedRange<Double>, _ b: ClosedRange<Double>) -> Bool {
        a.lowerBound < b.upperBound && b.lowerBound < a.upperBound
    }

    /// The passages to keep: the AI's ranked suggestions taken best first
    /// while the reel stays within `target × overrun`, always at least one,
    /// then put back in the order they are said. Suggestions overlapping
    /// `avoiding` (the reel just made) go last, so Another from This Video
    /// starts on something new when there is something new.
    static func fit(_ ranked: [ClosedRange<Double>], target: Double?,
                    avoiding: [ClosedRange<Double>] = []) -> [ClosedRange<Double>] {
        let target = (target ?? 0) > 0 ? target! : defaultTarget
        let usable = ranked.filter { $0.upperBound > $0.lowerBound }
        let fresh = usable.filter { range in !avoiding.contains { overlap($0, range) } }
        let used = usable.filter { range in avoiding.contains { overlap($0, range) } }
        var picked: [ClosedRange<Double>] = []
        var total = 0.0
        for range in fresh + used {
            let length = range.upperBound - range.lowerBound
            guard !picked.contains(where: { overlap($0, range) }) else { continue }
            if picked.isEmpty || total + length <= target * overrun {
                picked.append(range)
                total += length
            }
            if total >= target { break }
        }
        return picked.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// The length meter: how full the reel is against the recipe's length.
    /// The reel may be any length; the meter only says how it compares.
    struct Meter: Equatable, Sendable {
        enum Fit: Equatable, Sendable {
            /// No length to compare with (Talking Head, no target).
            case none
            /// More than a second short of the length aimed for.
            case short
            /// Within a second of it.
            case onLength
            /// More than a second over it.
            case long
        }
        var fraction: Double
        var fit: Fit
        var caption: String
        /// "4 s over", beside the bar; empty when there is nothing to say.
        var short = ""
        var isOver: Bool { fit == .long }
    }

    /// Where the target length sits along the bar.
    static let targetFraction = 2.0 / 3

    /// How close counts as the recipe's length.
    static let tolerance = 1.0

    /// `custom`: the target was picked for this video, not set by the recipe.
    static func meter(seconds: Double, target: Double?, recorded: Double, wholeClip: Bool, custom: Bool = false) -> Meter {
        if wholeClip || (target ?? 0) <= 0 {
            let whole = max(recorded, 0.1)
            return Meter(fraction: min(1, seconds / whole), fit: .none,
                         caption: wholeClip ? "Of \(clock(recorded)) recorded" : "No set length · \(clock(recorded)) recorded",
                         short: wholeClip ? "of \(clock(recorded))" : "")
        }
        let target = target!
        // Whole seconds, as the meter shows them: 0:14 against 0:13 is on length.
        let gap = seconds.rounded() - target.rounded()
        let fit: Meter.Fit = abs(gap) <= tolerance ? .onLength : gap < 0 ? .short : .long
        let difference = Int(abs(gap))
        let whose = custom ? "your" : "the recipe's"
        let caption = switch fit {
        case .onLength: "On \(whose) \(clock(target))"
        case .short: "\(difference) s shorter than \(whose) \(clock(target))"
        default: "\(difference) s longer than \(whose) \(clock(target))"
        }
        let short = switch fit {
        case .short: "\(difference) s short"
        case .long: "\(difference) s over"
        default: ""
        }
        return Meter(fraction: min(1, seconds / target * targetFraction), fit: fit, caption: caption, short: short)
    }

    /// "0:33", "1:04:10".
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
