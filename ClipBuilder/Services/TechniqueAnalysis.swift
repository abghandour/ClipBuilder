import CoreGraphics
import Foundation

/// The prompt, parser and placement rules of the `.technique` AI task: a
/// breakdown of sparring or fight footage for viewers of a reel.
///
/// The model reads stamped stills of a window and answers moments: a time,
/// the fighter, what to say, and figures that name body parts. It never
/// gives coordinates. `place` puts each figure on the body joints read from
/// the frame at that moment, so a figure whose joints were not found is left
/// out instead of being drawn in the wrong place.
///
/// Pure; no database, network or Vision. See docs/Technique-Analysis-Plan.md.
nonisolated enum TechniqueAnalysis {
    typealias Range = FightSampling.Range

    nonisolated struct Fighter: Equatable, Sendable {
        var key: String
        var name: String
        /// Kit and look, as the people pass described them.
        var descriptor: String = ""
    }

    /// A scored event inside the window, given to the model as a hint.
    nonisolated struct Hint: Equatable, Sendable {
        var time: Double
        var fighter: String
        var action: String
    }

    nonisolated enum Scope: Equatable, Sendable {
        case segment(ClosedRange<Double>)
        case wholeVideo
    }

    /// How much is said at each pause, which decides how long it lasts.
    nonisolated enum Depth: String, CaseIterable, Sendable {
        case brief, standard, detailed

        static let key = "techniqueCommentaryDepth"

        var label: String {
            switch self {
            case .brief: "Short"
            case .standard: "Medium"
            case .detailed: "Long"
            }
        }
        /// Words in the sentence spoken with one figure.
        var sayWords: Int {
            switch self {
            case .brief: 8
            case .standard: 12
            case .detailed: 22
            }
        }
        var figures: Int {
            switch self {
            case .brief: 2
            case .standard: 3
            case .detailed: 4
            }
        }
        /// Whether a closing sentence follows the last figure.
        var summary: Bool { self == .detailed }
        /// A full pause at this depth, for the picker: every figure with its
        /// sentence, the summary, and the stay.
        var typicalPause: Double {
            let sentence = max(TelestrationScript.minimumSpoken, Double(sayWords) / TelestrationScript.wordsPerSecond)
            let spoken = Double(figures) * (sentence + TelestrationScript.gap) + (summary ? sentence : 0)
            return spoken + TelestrationScript.minimumStay
        }
        var help: String {
            "\(label): up to \(figures) figures, \(sayWords) words each"
                + (summary ? ", and a closing sentence" : "") + ". A pause of about \(Int(typicalPause.rounded())) s."
        }
    }

    /// True for the small, fast models that answer this task with general
    /// advice instead of a breakdown.
    static func isSmallModel(_ model: String?) -> Bool {
        guard let model = model?.lowercased() else { return false }
        return ["haiku", "flash", "mini", "luna", "lite"].contains { model.contains($0) }
    }

    nonisolated enum Side: String, Codable, Sendable { case left, right }
    nonisolated enum Who: String, Codable, Sendable { case fighter, opponent }

    /// Body parts a figure can point at. Lead and rear are told apart by
    /// which hand or foot is nearer the other fighter.
    nonisolated enum Part: String, CaseIterable, Codable, Sendable {
        case head, chin, neck, chest, hips
        case leadHand = "lead_hand", rearHand = "rear_hand"
        case leadElbow = "lead_elbow", rearElbow = "rear_elbow"
        case leadShoulder = "lead_shoulder", rearShoulder = "rear_shoulder"
        case leadKnee = "lead_knee", rearKnee = "rear_knee"
        case leadFoot = "lead_foot", rearFoot = "rear_foot"
    }

    nonisolated struct Anchor: Hashable, Codable, Sendable {
        var who: Who
        var part: Part
    }

    /// One figure as the model described it.
    nonisolated struct Mark: Equatable, Codable, Sendable {
        var kind: Telestration.Figure.Kind
        var color: Telestration.Figure.Color
        var on: Anchor
        /// Where an arrow or line ends.
        var to: Anchor?
        var say: String?
    }

    nonisolated struct Moment: Equatable, Codable, Sendable, Identifiable {
        var id: Int
        var time: Double
        var fighterKey: String
        var fighterName: String
        /// The side of the frame the fighter is on at this moment.
        var side: Side?
        var title: String
        var kicker: String?
        var line: String?
        var marks: [Mark]
        var summary: String?
        /// Where the clip around the moment starts (the setup) and ends
        /// (after the result). Nil on analyses saved before clips existed.
        var clipStart: Double? = nil
        var clipEnd: Double? = nil

        /// The clip a viewer sees: the setup, the pause at `time`, then what
        /// happened. Always holds the moment with footage on both sides
        /// where the video has any.
        func clip(duration: Double) -> ClosedRange<Double> {
            let whole = duration > 0 ? duration : .greatestFiniteMagnitude
            let start = TechniqueAnalysis.setup(clipStart, before: time)
            let end = min(whole, TechniqueAnalysis.result(clipEnd, after: time))
            return start...max(start, max(min(whole, time), end))
        }
    }

    /// Seconds of setup before the pause, and of result after it, when the
    /// model names none; and the least and most it may name.
    static let clipLead = 3.0, clipTail = 2.5
    static let minimumLead = 1.0, maximumLead = 6.0
    static let minimumTail = 0.75, maximumTail = 6.0

    static func setup(_ start: Double?, before time: Double) -> Double {
        guard let start, start.isFinite else { return max(0, time - clipLead) }
        return max(0, min(time - minimumLead, max(time - maximumLead, start)))
    }

    static func result(_ end: Double?, after time: Double) -> Double {
        guard let end, end.isFinite else { return time + clipTail }
        return max(time + minimumTail, min(time + maximumTail, end))
    }

    static let kinds: [Telestration.Figure.Kind] = [.arrow, .line, .oval, .rectangle, .cross]
    static let maximumMomentsPerWindow = 6
    /// Two moments closer than this would stack their pauses.
    static let minimumSpacing = 4.0
    static let kickerWords = 3, lineWords = 14, titleWords = 8
    /// A time this far outside the window is a misread stamp, not a moment.
    static let windowSlack = 0.5
    /// Seconds kept before and after a scored event in whole-video mode.
    /// Wide enough to show the setup of a mistake and what came of it.
    static let eventLead = 3.0, eventTail = 2.5
    /// Events closer than this are analysed as one stretch.
    static let eventMerge = 1.0
    /// A video with no scored events is analysed end to end only up to here.
    static let unscoredLimit = 120.0

    // MARK: Windows

    /// The footage to analyse, cut into calls. A segment is taken as it is.
    /// The whole video means the scored events' surroundings, so a long file
    /// costs a call per exchange; without events, a short file is read end
    /// to end and a long one gives nothing.
    static func windows(scope: Scope, eventTimes: [(time: Double, end: Double?)], duration: Double) -> [Range] {
        let whole = duration > 0 ? duration : .greatestFiniteMagnitude
        switch scope {
        case .segment(let range):
            return FightSampling.windows([(max(0, range.lowerBound), min(whole, range.upperBound))])
        case .wholeVideo:
            let ranges = eventTimes.filter { $0.time.isFinite }.map { event -> Range in
                (max(0, event.time - eventLead), min(whole, max(event.time, event.end ?? event.time) + eventTail))
            }.sorted { $0.start < $1.start }
            guard !ranges.isEmpty else {
                return duration > 0 && duration <= unscoredLimit ? FightSampling.windows([(0, duration)]) : []
            }
            var merged: [Range] = []
            for range in ranges {
                if let last = merged.last, range.start <= last.end + eventMerge {
                    merged[merged.count - 1].end = max(last.end, range.end)
                } else { merged.append(range) }
            }
            return FightSampling.windows(merged)
        }
    }

    // MARK: Prompt

    static func prompt(window: Range, fighters: [Fighter], hints: [Hint], focus: Fighter? = nil,
                       depth: Depth = .brief) -> String {
        let roster = fighters.isEmpty ? "- (not identified: describe each fighter by what they wear)"
            : fighters.map { "- \($0.name)" + ($0.descriptor.isEmpty ? "" : ": \($0.descriptor)") }.joined(separator: "\n")
        let scored = hints.isEmpty ? "" : "\nAlready scored in this stretch (hints, they may be wrong):\n"
            + hints.map { "- \(FightSampling.stamp($0.time)) \($0.fighter): \($0.action)" }.joined(separator: "\n") + "\n"
        let about = focus.map { "Only comment on \($0.name)'s technique; the other fighter is the opponent.\n" } ?? ""
        return """
        You are a striking and grappling analyst breaking down footage for viewers of a short social video. \
        The stills are consecutive frames from \(FightSampling.stamp(window.start)) to \(FightSampling.stamp(window.end)) \
        of a sparring or fight video. Every still carries its timestamp in its top left corner, and each image label \
        lists them in order.

        Fighters:
        \(roster)
        \(scored)\(about)
        Find mistakes that got punished: a fighter does something wrong and the opponent makes them pay for it \
        within the next few seconds. A hand that drops and the punch that comes through the gap, a chin left high \
        on the way out and the counter that finds it, feet square and the kick that takes the base, reaching and \
        the takedown under it. Both halves must be visible in the stills: the mistake, and the opponent using it. \
        A clean strike with no visible error behind it is not a moment. A mistake nobody uses is not a moment. \
        Fighters standing in their stance, moving at range or resetting is not a moment. At most \
        \(maximumMomentsPerWindow) moments, at least \(Int(minimumSpacing)) seconds apart, and usually one or none. \
        Answer an empty list when no mistake is punished.

        Each moment becomes a short clip: it plays from the setup, pauses on the mistake while the commentary \
        points it out, then plays on so the viewer sees what the opponent did with it.

        Rules:
        - Describe only what is visible in the stills. Never guess intent, injuries or what happens off frame.
        - No general advice. Every sentence names a fighter and the body part or movement the viewer is looking at \
        ("Ulberg's lead hand is down by his hip"), never a rule of thumb ("good footwork controls distance").
        - Before you answer "side", find the fighter by the kit listed above in that one still. Fighters circle \
        and swap sides, so check every moment on its own.
        - Write for a viewer who does not train: plain words, and explain any term in the same sentence.
        - "at_time" is the timestamp stamped on the still where the mistake is plain to see and the opponent's \
        answer has not landed yet. The picture pauses there, so never pick the still of the impact itself.
        - "setup_time" is the timestamp of the still where the sequence that leads to the mistake begins, between \
        \(Int(minimumLead)) and \(Int(maximumLead)) seconds before "at_time". "result_time" is the timestamp of the still \
        where the opponent's answer has landed and its effect shows, at most \(Int(maximumTail)) seconds after "at_time".
        - "fighter" is the name of the fighter who makes the mistake, exactly as listed; the other one is the \
        opponent who punishes it. "side" is the side of the frame the fighter is on in the "at_time" still: \
        "left" or "right".
        - The commentary is said during the pause, before the viewer has seen the result: say what is wrong and \
        what it leaves open, in the present tense. Do not narrate the result as if it had been shown.
        - "kicker": at most \(kickerWords) words, shown in capitals over the picture. "line": one complete \
        sentence of at most \(lineWords - 2) words, shown under it.
        - "figures": one to \(depth.figures), drawn one after another on the paused picture. The first marks the \
        mistake on the fighter; the last shows what it leaves open, usually an arrow from the opponent's hand, \
        foot or shoulder to the target. Each has "kind" (\(kinds.map(\.rawValue).joined(separator: ", "))), "color" \
        (\(Telestration.Figure.Color.allCases.map(\.rawValue).joined(separator: ", "))), and "on": who and which body \
        part, written "fighter.part" or "opponent.part" with those two words as they are, never a name: "fighter" \
        is the one named in this moment's "fighter" and "opponent" is the other one. An arrow or line also needs "to", written the same way, \
        where it ends. Never give coordinates.
        - Body parts: \(Part.allCases.map(\.rawValue).joined(separator: ", ")). Lead is the side nearer the opponent.
        - "say": the sentence a commentator speaks while that figure is drawn, at most \(depth.sayWords) words, \
        about exactly what the figure points at. \(depth.summary
            ? "\"summary\": one closing sentence, at most \(depth.sayWords) words, spoken after the last figure."
            : "Leave \"summary\" out: the pause must stay short.")
        - "title": at most \(titleWords) words naming the moment for a list.

        Answer with JSON only:
        {"moments":[{"at_time":12.25,"setup_time":9.5,"result_time":13.75,"fighter":"<name>","side":"left",\
        "title":"...","kicker":"...","line":"...",\
        "figures":[{"kind":"oval","color":"yellow","on":"opponent.lead_hand","say":"..."},\
        {"kind":"arrow","color":"red","on":"fighter.lead_hand","to":"opponent.chin","say":"..."}],"summary":"..."}]}
        """
    }

    // MARK: Parser

    /// The moments in a response, in time order. Lenient: a moment or figure
    /// that cannot be read is left out, text is cut to its limit, and times
    /// are snapped to a still that was actually shown.
    static func parse(_ raw: String, window: Range, fighters: [Fighter], stills: [Double] = [],
                      depth: Depth = .detailed) -> [Moment] {
        guard let object = AIResponseParser.jsonObject(from: raw),
              let items = object["moments"] as? [[String: Any]] else { return [] }
        var moments: [Moment] = []
        for item in items {
            guard var time = number(item["at_time"]), time.isFinite,
                  time >= window.start - windowSlack, time <= window.end + windowSlack else { continue }
            time = min(window.end, max(window.start, time))
            if let nearest = stills.min(by: { abs($0 - time) < abs($1 - time) }) { time = nearest }
            let named = text(item["fighter"], words: 6) ?? ""
            let fighter = match(named, in: fighters)
            let marks = ((item["figures"] as? [[String: Any]]) ?? []).compactMap {
                mark($0, words: depth.sayWords, fighter: fighter, fighters: fighters)
            }
                .prefix(depth.figures)
            let line = text(item["line"], words: lineWords)
            // A moment with nothing to point at is general talk, not a breakdown.
            guard !marks.isEmpty else { continue }
            moments.append(Moment(id: 0, time: time, fighterKey: fighter?.key ?? "", fighterName: fighter?.name ?? named,
                                  side: (item["side"] as? String).flatMap { Side(rawValue: $0.lowercased()) },
                                  title: text(item["title"], words: titleWords) ?? line ?? "Moment",
                                  kicker: text(item["kicker"], words: kickerWords)?.uppercased(),
                                  line: line, marks: Array(marks),
                                  summary: depth.summary ? text(item["summary"], words: depth.sayWords) : nil,
                                  clipStart: setup(number(item["setup_time"]), before: time),
                                  clipEnd: result(number(item["result_time"]), after: time)))
        }
        var kept: [Moment] = []
        for moment in moments.sorted(by: { $0.time < $1.time }) where kept.count < maximumMomentsPerWindow {
            if let last = kept.last, moment.time - last.time < minimumSpacing { continue }
            kept.append(moment)
        }
        return kept.enumerated().map { index, moment in
            var numbered = moment
            numbered.id = index
            return numbered
        }
    }

    /// The moments of every window as one list in time order, renumbered,
    /// without one that follows another too closely across a window edge.
    static func merged(_ windows: [[Moment]]) -> [Moment] {
        var kept: [Moment] = []
        for moment in windows.flatMap({ $0 }).sorted(by: { $0.time < $1.time }) {
            if let last = kept.last, moment.time - last.time < minimumSpacing { continue }
            var numbered = moment
            numbered.id = kept.count
            kept.append(numbered)
        }
        return kept
    }

    private static func mark(_ item: [String: Any], words: Int, fighter: Fighter?, fighters: [Fighter]) -> Mark? {
        func anchor(_ value: Any?) -> Anchor? { self.anchor(value, fighter: fighter, fighters: fighters) }
        guard let on = anchor(item["on"]) else { return nil }
        var kind = (item["kind"] as? String).flatMap { Telestration.Figure.Kind(rawValue: $0.lowercased()) } ?? .oval
        if !kinds.contains(kind) { kind = .oval }
        var to = anchor(item["to"])
        if kind == .arrow || kind == .line {
            // An arrow with nowhere to go still marks the spot.
            if to == nil || to == on { kind = .oval }
        }
        if kind != .arrow && kind != .line { to = nil }
        let color = (item["color"] as? String).flatMap { Telestration.Figure.Color(rawValue: $0.lowercased()) } ?? .yellow
        return Mark(kind: kind, color: color, on: on, to: to, say: text(item["say"], words: words))
    }

    /// "opponent.lead_hand", "fighter lead hand", a bare part (the
    /// fighter's), or a fighter's name in place of the role, which small
    /// models write: the moment's own fighter is "fighter", anyone else on
    /// the roster "opponent".
    private static func anchor(_ value: Any?, fighter: Fighter? = nil, fighters: [Fighter] = []) -> Anchor? {
        guard let string = (value as? String)?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
              !string.isEmpty else { return nil }
        var who = Who.fighter, rest = string
        var prefixes = [(Who.opponent, Who.opponent.rawValue), (.fighter, Who.fighter.rawValue)]
        for person in fighters.sorted(by: { $0.name.count > $1.name.count }) {
            let role: Who = person.key == fighter?.key ? .fighter : .opponent
            let name = person.name.lowercased()
            // The whole name, however its words are joined, then any one word of it.
            let words = name.split(separator: " ").map(String.init)
            for spelling in [name, words.joined(separator: "_"), words.joined(separator: "-"), words.joined()]
                + words.sorted(by: { $0.count > $1.count }) where spelling.count >= 3 {
                prefixes.append((role, spelling))
            }
        }
        for (candidate, prefix) in prefixes where rest.hasPrefix(prefix) {
            who = candidate
            rest = String(rest.dropFirst(prefix.count))
            break
        }
        if rest.hasPrefix("'s") { rest = String(rest.dropFirst(2)) }
        let name = rest.trimmingCharacters(in: CharacterSet(charactersIn: ".:_- "))
            .replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
        return Part(rawValue: name).map { Anchor(who: who, part: $0) }
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        guard let string = value as? String else { return nil }
        return Double(string.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.-").inverted))
    }

    /// Trimmed, single-line text cut to a number of words; nil when empty.
    private static func text(_ value: Any?, words limit: Int) -> String? {
        guard let string = value as? String else { return nil }
        let words = string.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        guard !words.isEmpty else { return nil }
        return words.prefix(limit).joined(separator: " ")
    }

    private static func match(_ name: String, in fighters: [Fighter]) -> Fighter? {
        let wanted = name.lowercased()
        guard !wanted.isEmpty else { return nil }
        if let exact = fighters.first(where: { $0.name.lowercased() == wanted || $0.key.lowercased() == wanted }) {
            return exact
        }
        let partial = fighters.filter { $0.name.lowercased().contains(wanted) || wanted.contains($0.name.lowercased()) }
        return partial.count == 1 ? partial[0] : nil
    }

    // MARK: Placement

    /// A box round a body part is this share of the fighter's height tall.
    static let boxRadius: CGFloat = 0.09
    static let headRadius: CGFloat = 0.11
    /// An arrow shorter than this share of the frame says nothing.
    static let minimumArrow: CGFloat = 0.03

    /// The moment's figures placed on the skeletons read from its frame, in
    /// order, without the ones whose joints were not found. Empty when the
    /// two fighters could not be told apart. `aspect` is width over height.
    static func place(_ moment: Moment, poses: [StrikeHighlightRules.Pose], aspect: CGFloat) -> [Telestration.Figure] {
        guard let side = moment.side, aspect.isFinite, aspect > 0 else { return [] }
        var pair = StrikeHighlightRules.contenders(poses).filter { $0.height > 0 }
        if pair.count > 2 { pair = Array(pair.sorted { $0.height > $1.height }.prefix(2)) }
        guard pair.count == 2 else { return [] }
        pair.sort { $0.centerX < $1.centerX }
        let fighter = side == .left ? pair[0] : pair[1], opponent = side == .left ? pair[1] : pair[0]

        func point(_ anchor: Anchor) -> (point: CGPoint, height: CGFloat)? {
            let (pose, other) = anchor.who == .fighter ? (fighter, opponent) : (opponent, fighter)
            return joint(anchor.part, of: pose, facing: other).map { ($0, pose.height) }
        }
        return moment.marks.compactMap { mark -> Telestration.Figure? in
            guard let start = point(mark.on) else { return nil }
            if mark.kind == .arrow || mark.kind == .line {
                guard let to = mark.to, let end = point(to),
                      hypot((end.point.x - start.point.x) * aspect, end.point.y - start.point.y) >= minimumArrow
                else { return nil }
                return Telestration.Figure(kind: mark.kind, points: [start.point, end.point], color: mark.color, say: mark.say)
            }
            let radius = (mark.on.part == .head ? headRadius : boxRadius) * start.height
            let reach = CGSize(width: radius / aspect, height: radius)
            return Telestration.Figure(kind: mark.kind,
                                       points: [CGPoint(x: start.point.x - reach.width, y: start.point.y - reach.height),
                                                CGPoint(x: start.point.x + reach.width, y: start.point.y + reach.height)],
                                       color: mark.color, say: mark.say)
        }
    }

    private static func joint(_ part: Part, of pose: StrikeHighlightRules.Pose,
                              facing other: StrikeHighlightRules.Pose) -> CGPoint? {
        typealias Joint = StrikeHighlightRules.Joint
        func middle(_ a: Joint, _ b: Joint) -> CGPoint? {
            guard let first = pose.joints[a], let second = pose.joints[b] else { return nil }
            return CGPoint(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
        }
        // Lead is the one nearer the other fighter. With only one of the two
        // seen there is no telling which it is, so nothing is drawn.
        func pair(_ left: Joint, _ right: Joint, lead: Bool) -> CGPoint? {
            guard let first = pose.joints[left], let second = pose.joints[right] else { return nil }
            let firstIsLead = abs(first.x - other.centerX) <= abs(second.x - other.centerX)
            return firstIsLead == lead ? first : second
        }
        switch part {
        case .head: return pose.joints[.nose]
        case .chin: return middle(.nose, .neck) ?? pose.joints[.nose]
        case .neck: return pose.joints[.neck]
        case .chest: return middle(.neck, .root)
        case .hips: return pose.joints[.root] ?? middle(.leftHip, .rightHip)
        case .leadHand: return pair(.leftWrist, .rightWrist, lead: true)
        case .rearHand: return pair(.leftWrist, .rightWrist, lead: false)
        case .leadElbow: return pair(.leftElbow, .rightElbow, lead: true)
        case .rearElbow: return pair(.leftElbow, .rightElbow, lead: false)
        case .leadShoulder: return pair(.leftShoulder, .rightShoulder, lead: true)
        case .rearShoulder: return pair(.leftShoulder, .rightShoulder, lead: false)
        case .leadKnee: return pair(.leftKnee, .rightKnee, lead: true)
        case .rearKnee: return pair(.leftKnee, .rightKnee, lead: false)
        case .leadFoot: return pair(.leftAnkle, .rightAnkle, lead: true)
        case .rearFoot: return pair(.leftAnkle, .rightAnkle, lead: false)
        }
    }

    // MARK: Pointing

    /// One body part the model is asked to find in the moment's still.
    nonisolated struct Target: Equatable, Sendable {
        var anchor: Anchor
        /// "Ulberg's lead hand".
        var name: String
    }

    /// Where the model found a body part: the centre, and how big a circle
    /// encloses it, as a share of the frame height.
    nonisolated struct Spot: Equatable, Sendable {
        var point: CGPoint
        var radius: CGFloat
    }

    static let minimumSpot: CGFloat = 0.03, maximumSpot: CGFloat = 0.14, defaultSpot: CGFloat = 0.06

    /// What the pointing prompts call the moment's fighter and the other one.
    static func name(_ who: Who, in moment: Moment, fighters: [Fighter]) -> String {
        switch who {
        case .fighter: return moment.fighterName.isEmpty ? "the fighter" : moment.fighterName
        case .opponent:
            let others = fighters.filter { $0.name != moment.fighterName }
            return others.count == 1 ? others[0].name : "the other fighter"
        }
    }

    /// The distinct body parts a moment's figures point at, in order.
    static func targets(for moment: Moment, fighters: [Fighter]) -> [Target] {
        var seen: Set<Anchor> = [], targets: [Target] = []
        for anchor in moment.marks.flatMap({ [$0.on] + [$0.to].compactMap { $0 } }) where seen.insert(anchor).inserted {
            let who = name(anchor.who, in: moment, fighters: fighters)
            let part = anchor.part.rawValue.replacingOccurrences(of: "_", with: " ")
            targets.append(Target(anchor: anchor, name: "\(who)'s \(part)"))
        }
        return targets
    }

    /// Asks where each target is in one still that carries a percentage
    /// ruler along its top and left edges and a faint grid every 10%.
    static func pointPrompt(moment: Moment, targets: [Target], fighters: [Fighter]) -> String {
        let roster = fighters.map { "- \($0.name)" + ($0.descriptor.isEmpty ? "" : ": \($0.descriptor)") }.joined(separator: "\n")
        let list = targets.enumerated().map { "\($0.offset + 1). \($0.element.name)" }.joined(separator: "\n")
        return """
        This is one still from a fight video. A ruler runs along the top edge (x, 0 at the left to 100 at the right) \
        and the left edge (y, 0 at the top to 100 at the bottom), with a faint grid line every 10.

        Fighters:
        \(roster)

        What is happening: \(moment.title). \(moment.line ?? "")
        Lead means the hand, knee or foot nearer the other fighter; rear is the far one. A hand is the glove; a foot \
        is the foot itself; the chin is the jaw.

        Find each of these in the still and give the centre of it as x and y on the rulers, to the nearest whole \
        number, and r, the radius in y units of a circle that just encloses it:
        \(list)

        Set "visible" to false when the part is hidden or out of frame; never guess a hidden part.
        Answer with JSON only: {"points":[{"n":1,"x":42,"y":37,"r":5,"visible":true}]}
        """
    }

    /// The spots in a pointing answer, by target. A hidden or unreadable
    /// target is absent.
    /// The list under `key` in a pointing answer. A model that corrects
    /// itself writes a second object after the first; the last one that
    /// reads is the answer it settled on.
    private static func answer(_ raw: String, key: String) -> [[String: Any]]? {
        if let items = AIResponseParser.jsonObject(from: raw)?[key] as? [[String: Any]] { return items }
        guard let end = raw.lastIndex(of: "}") else { return nil }
        var search = raw[...end]
        while let start = search.lastIndex(of: "{") {
            if let data = String(raw[start...end]).data(using: .utf8),
               let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let items = object[key] as? [[String: Any]] { return items }
            search = raw[..<start]
        }
        return nil
    }

    /// With `crops`, a target's answer is read on the rulers of the close-up
    /// around its fighter and mapped back to the whole frame.
    static func parseSpots(_ raw: String, targets: [Target], crops: [Who: CGRect] = [:]) -> [Anchor: Spot] {
        guard let items = answer(raw, key: "points") else { return [:] }
        var spots: [Anchor: Spot] = [:]
        for item in items {
            guard let n = number(item["n"]).map({ Int($0) }), targets.indices.contains(n - 1),
                  (item["visible"] as? Bool) != false,
                  let x = number(item["x"]), let y = number(item["y"]),
                  (0...100).contains(x), (0...100).contains(y) else { continue }
            let anchor = targets[n - 1].anchor
            let crop = crops[anchor.who] ?? CGRect(x: 0, y: 0, width: 1, height: 1)
            let radius = number(item["r"]).map { CGFloat($0) / 100 * crop.height } ?? defaultSpot
            spots[anchor] = Spot(point: CGPoint(x: crop.minX + x / 100 * crop.width, y: crop.minY + y / 100 * crop.height),
                                 radius: min(maximumSpot, max(minimumSpot, radius)))
        }
        return spots
    }

    // MARK: Zoomed pointing
    //
    // A glove is a few pixels of a wide shot, and a model asked to read its
    // position off the whole frame lands in the crowd often enough to
    // matter. So the fighters are found first, as boxes, and the parts are
    // then pointed at on a close-up of each fighter with its own ruler.

    /// A fighter's box is at least this much of the frame, each way.
    static let minimumBox = CGSize(width: 0.03, height: 0.08)
    /// Margin kept around a fighter's box in the close-up, as a share of
    /// the box's longer side.
    static let zoomMargin: CGFloat = 0.15

    /// Asks for the box around each of the two fighters on the ruled still.
    static func boxPrompt(moment: Moment, fighters: [Fighter]) -> String {
        let roster = fighters.map { "- \($0.name)" + ($0.descriptor.isEmpty ? "" : ": \($0.descriptor)") }.joined(separator: "\n")
        func side(_ who: Who) -> String {
            guard let side = moment.side else { return "" }
            let left = (side == .left) == (who == .fighter)
            return " (the one on the \(left ? "left" : "right") of the two)"
        }
        return """
        This is one still from a fight video. A ruler runs along the top edge (x, 0 at the left to 100 at the right) \
        and the left edge (y, 0 at the top to 100 at the bottom), with a faint grid line every 10.
        \(roster.isEmpty ? "" : "\nFighters:\n\(roster)\n")
        What is happening: \(moment.title). \(moment.line ?? "")
        The referee, corner staff, camera crew and the crowd are not fighters.

        Give the box around the whole body of each of these, from the top of the head to the lower foot, wide \
        enough to hold outstretched arms and legs:
        1. \(name(.fighter, in: moment, fighters: fighters))\(side(.fighter))
        2. \(name(.opponent, in: moment, fighters: fighters))\(side(.opponent))

        x0 and y0 are the box's top left corner and x1 and y1 its bottom right, on the rulers, as whole numbers. \
        Set "visible" to false for a fighter who is not in the still.
        Answer with JSON only: {"fighters":[{"n":1,"x0":40,"y0":12,"x1":58,"y1":90,"visible":true}]}
        """
    }

    /// The fighters' boxes in a `boxPrompt` answer, in 0...1 of the frame.
    /// A missing, hidden or speck-sized box is absent.
    static func parseBoxes(_ raw: String) -> [Who: CGRect] {
        guard let items = answer(raw, key: "fighters") else { return [:] }
        var boxes: [Who: CGRect] = [:]
        for item in items {
            guard let n = number(item["n"]).map({ Int($0) }), (1...2).contains(n),
                  (item["visible"] as? Bool) != false,
                  let x0 = number(item["x0"]), let y0 = number(item["y0"]),
                  let x1 = number(item["x1"]), let y1 = number(item["y1"]) else { continue }
            func unit(_ value: Double) -> CGFloat { CGFloat(min(100, max(0, value)) / 100) }
            // Corners given the other way round are still the same box.
            let box = CGRect(x: min(unit(x0), unit(x1)), y: min(unit(y0), unit(y1)),
                             width: abs(unit(x1) - unit(x0)), height: abs(unit(y1) - unit(y0)))
            guard box.width >= minimumBox.width, box.height >= minimumBox.height else { continue }
            boxes[n == 1 ? .fighter : .opponent] = box
        }
        return boxes
    }

    /// The part of the frame a fighter's close-up shows: the box with a
    /// margin, inside the frame. `aspect` is the frame's width over height.
    static func zoom(_ box: CGRect, aspect: CGFloat) -> CGRect {
        let margin = max(box.width * aspect, box.height) * zoomMargin
        return box.insetBy(dx: -margin / aspect, dy: -margin).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// Asks where each target is, on the close-up around its fighter.
    /// `pictures` are the fighters the attached close-ups are around, in order.
    static func zoomPrompt(moment: Moment, targets: [Target], fighters: [Fighter], pictures: [Who]) -> String {
        func described(_ who: Who) -> String {
            let name = name(who, in: moment, fighters: fighters)
            let kit = fighters.first { $0.name == name }?.descriptor ?? ""
            return kit.isEmpty ? name : "\(name) (\(kit))"
        }
        let around = pictures.enumerated().map { "Picture \($0.offset + 1) is around \(described($0.element))." }
            .joined(separator: " ")
        let list = targets.enumerated().compactMap { index, target -> String? in
            guard let picture = pictures.firstIndex(of: target.anchor.who) else { return nil }
            return "\(index + 1). \(target.name), in picture \(picture + 1)"
        }.joined(separator: "\n")
        return """
        These are close-ups cut from one still of a fight video, each around one fighter. \(around)
        Each close-up has its own ruler: x along its top edge (0 at the left to 100 at the right) and y down its \
        left edge (0 at the top to 100 at the bottom), with a faint grid line every 10.
        Part of the other fighter, the referee or the crowd may show in a close-up. Only ever mark the fighter the \
        close-up is around.

        What is happening: \(moment.title). \(moment.line ?? "")
        Lead means the hand, knee or foot nearer the other fighter; rear is the far one. A hand is the glove; a foot \
        is the foot itself; the chin is the jaw.

        Find each of these and give the centre of it as x and y on the rulers of the picture named, to the nearest \
        whole number, and r, the radius in y units of a circle that just encloses it:
        \(list)

        Set "visible" to false when the part is hidden or out of the picture; never guess a hidden part.
        Answer with JSON only: {"points":[{"n":1,"x":42,"y":37,"r":5,"visible":true}]}
        """
    }

    /// The moment's figures on the spots the model pointed at, without the
    /// ones whose body part it could not see. `aspect` is width over height.
    static func place(_ moment: Moment, spots: [Anchor: Spot], aspect: CGFloat) -> [Telestration.Figure] {
        guard aspect.isFinite, aspect > 0 else { return [] }
        return moment.marks.compactMap { mark -> Telestration.Figure? in
            guard let start = spots[mark.on] else { return nil }
            if mark.kind == .arrow || mark.kind == .line {
                guard let to = mark.to, let end = spots[to] else { return nil }
                let reach = hypot((end.point.x - start.point.x) * aspect, end.point.y - start.point.y)
                guard reach >= minimumArrow else { return nil }
                // An arrow stops at the edge of what it points at.
                let short = mark.kind == .arrow ? min(end.radius * 0.6, reach / 3) / reach : 0
                let tip = CGPoint(x: end.point.x - (end.point.x - start.point.x) * short,
                                  y: end.point.y - (end.point.y - start.point.y) * short)
                return Telestration.Figure(kind: mark.kind, points: [start.point, tip], color: mark.color, say: mark.say)
            }
            let reach = CGSize(width: start.radius / aspect, height: start.radius)
            return Telestration.Figure(kind: mark.kind,
                                       points: [CGPoint(x: start.point.x - reach.width, y: start.point.y - reach.height),
                                                CGPoint(x: start.point.x + reach.width, y: start.point.y + reach.height)],
                                       color: mark.color, say: mark.say)
        }
    }

    // MARK: Tracked fighters
    //
    // With the fighter model on, the fighters at a moment are known without
    // asking: their boxes give the close-ups (no box call), and a pointed
    // spot near one of the named part's joints is moved onto it.

    /// Which tracked fighter is the moment's fighter and which the opponent:
    /// by person key when the tracker knows them, else by the side the model
    /// gave. `seen` is left to right. Empty unless exactly two are seen.
    static func who(seen: [(key: String?, person: FighterPose.Person)], moment: Moment) -> [Who: FighterPose.Person] {
        guard seen.count == 2 else { return [:] }
        if let index = seen.firstIndex(where: { $0.key != nil && $0.key == moment.fighterKey }),
           seen[1 - index].key != moment.fighterKey {
            return [.fighter: seen[index].person, .opponent: seen[1 - index].person]
        }
        guard let side = moment.side else { return [:] }
        let fighter = side == .left ? 0 : 1
        return [.fighter: seen[fighter].person, .opponent: seen[1 - fighter].person]
    }

    /// A spot is moved onto the named part's joint when one is this near
    /// (share of the frame height), or within one and a half spot radii.
    static let snapReach: CGFloat = 0.05

    /// The spots, each moved onto the nearest joint of its body part on the
    /// tracked fighter's skeleton when one is close enough. A part with a
    /// left and a right joint takes whichever is nearer the spot, so the
    /// model's choice of lead or rear stands.
    static func snapped(_ spots: [Anchor: Spot], poses: [Who: StrikeHighlightRules.Pose], aspect: CGFloat) -> [Anchor: Spot] {
        guard aspect.isFinite, aspect > 0 else { return spots }
        var result = spots
        for (anchor, spot) in spots {
            guard let pose = poses[anchor.who] else { continue }
            let candidates = joints(for: anchor.part, of: pose)
            guard let nearest = candidates.min(by: {
                hypot(($0.x - spot.point.x) * aspect, $0.y - spot.point.y) < hypot(($1.x - spot.point.x) * aspect, $1.y - spot.point.y)
            }) else { continue }
            let distance = hypot((nearest.x - spot.point.x) * aspect, nearest.y - spot.point.y)
            if distance <= max(snapReach, spot.radius * 1.5) {
                result[anchor] = Spot(point: nearest, radius: spot.radius)
            }
        }
        return result
    }

    /// Where a body part can be on a skeleton: both sides for a paired part.
    static func joints(for part: Part, of pose: StrikeHighlightRules.Pose) -> [CGPoint] {
        typealias Joint = StrikeHighlightRules.Joint
        func middle(_ a: Joint, _ b: Joint) -> CGPoint? {
            guard let first = pose.joints[a], let second = pose.joints[b] else { return nil }
            return CGPoint(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
        }
        func both(_ left: Joint, _ right: Joint) -> [CGPoint] { [pose.joints[left], pose.joints[right]].compactMap { $0 } }
        switch part {
        case .head: return [pose.joints[.nose]].compactMap { $0 }
        case .chin: return [middle(.nose, .neck) ?? pose.joints[.nose]].compactMap { $0 }
        case .neck: return [pose.joints[.neck]].compactMap { $0 }
        case .chest: return [middle(.neck, .root)].compactMap { $0 }
        case .hips: return [pose.joints[.root] ?? middle(.leftHip, .rightHip)].compactMap { $0 }
        case .leadHand, .rearHand: return both(.leftWrist, .rightWrist)
        case .leadElbow, .rearElbow: return both(.leftElbow, .rightElbow)
        case .leadShoulder, .rearShoulder: return both(.leftShoulder, .rightShoulder)
        case .leadKnee, .rearKnee: return both(.leftKnee, .rightKnee)
        case .leadFoot, .rearFoot: return both(.leftAnkle, .rightAnkle)
        }
    }

    /// The drawing a moment becomes: its placed figures, the overlay text
    /// and the script, paced so each figure starts with its sentence.
    static func drawing(for moment: Moment, figures: [Telestration.Figure]) -> Telestration {
        TelestrationScript.paced(Telestration(time: moment.time, figures: figures,
                                              caption: Telestration.Caption(kicker: moment.kicker, line: moment.line),
                                              summary: moment.summary))
    }
}
