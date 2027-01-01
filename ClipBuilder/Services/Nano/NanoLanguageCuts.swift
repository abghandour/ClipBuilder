import Foundation

/// The user's choice for one passage in one dub language
/// (docs/Nano-Languages-Plan.md). A passage without one follows the original.
nonisolated struct NanoPassageEdit: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case custom, original, leftOut }
    var kind: Kind
    /// A custom passage's own ends.
    var start: Double?
    var end: Double?
    /// The original's ends when this was chosen: a custom passage says so
    /// when the original moved since.
    var originalStart: Double
    var originalEnd: Double

    static func custom(_ range: ClosedRange<Double>, of original: NanoClip) -> Self {
        Self(kind: .custom, start: range.lowerBound, end: range.upperBound,
             originalStart: original.start, originalEnd: original.end)
    }

    static func choice(_ kind: Kind, of original: NanoClip) -> Self {
        Self(kind: kind, originalStart: original.start, originalEnd: original.end)
    }

    var range: ClosedRange<Double>? {
        guard kind == .custom, let start, let end, start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
        return start...end
    }
}

/// What a reel's languages hold besides the original's passages: saved in
/// neo_reels.languages_json.
nonisolated struct NanoReelLanguages: Codable, Equatable, Sendable {
    /// Dub languages the user added to those of the recipe.
    var added: [String] = []
    /// By `NanoLanguagePick` key, then passage id.
    var edits: NanoLanguageEdits = [:]
    /// Lip sync switched on or off for this reel, by `NanoLanguagePick` key;
    /// a dub that is missing follows the recipe.
    var lipSync: [String: Bool]?
    /// Room sound kept or not under this reel's dubs; nil follows the recipe.
    var roomSound: Bool?
    /// How this reel's dubs are said; nil follows the recipe.
    var delivery: DubDeliveryChoice?
    /// How fast this reel plays, 1 for normal; nil follows the recipe.
    var speed: Double?
    /// The title typed for this reel; an overlay's words are kept by `OverlayWords`.
    var headline: String?
    var isEmpty: Bool { added.isEmpty && edits.allSatisfy { $0.value.isEmpty } && (lipSync ?? [:]).isEmpty && roomSound == nil
        && delivery?.isEmpty != false && speed == nil && headline == nil }
}

typealias NanoLanguageEdits = [String: [UUID: NanoPassageEdit]]

/// One passage as a language version plays it.
nonisolated struct NanoLanguagePassage: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        /// The original's passage.
        case same
        /// Its ends moved to whole sentences by themselves.
        case suggested
        /// Its ends moved by the user.
        case custom
        /// The user went back to the original's ends over a suggestion.
        case matched
        case leftOut
    }
    var clip: NanoClip
    var original: NanoClip
    var state: State
    /// The original moved after the user set this passage's ends.
    var originalChanged = false
    var id: UUID { original.id }

    /// Seconds this language adds to the passage (negative: takes away).
    var difference: Double { state == .leftOut ? 0 : clip.duration - original.duration }
}

/// Every dub's passages, worked out from the original's. Pure.
nonisolated enum NanoLanguageCuts {
    /// The original's passages as `edits`' language plays them, in reel
    /// order, left-out ones included.
    static func passages(_ clips: [NanoClip], edits: [UUID: NanoPassageEdit]?,
                         speech: DubClipExtension.Speech) -> [NanoLanguagePassage] {
        let edits = edits ?? [:]
        let kept = clips.filter { edits[$0.id]?.kind != .leftOut }
        // Suggestions see the ends the user set, so they never play the same words twice.
        var own = kept, settled = Set<Int>()
        for (index, clip) in kept.enumerated() {
            guard let edit = edits[clip.id] else { continue }
            if let range = edit.range {
                own[index].start = range.lowerBound
                own[index].end = range.upperBound
            }
            settled.insert(index)
        }
        let plan = NanoPlan.plan(clips: own, sceneIDs: own.map { _ in 0 }, name: "", headline: nil)
        let whole = DubClipExtension.wholeSentences(plan, sceneVideo: [0: 0], speech: [0: speech], keeping: settled).plan
        let ends = Dictionary(uniqueKeysWithValues: zip(own.map(\.id), whole.clips.map { ($0.start, $0.end) }))
        return clips.map { original in
            let edit = edits[original.id]
            guard edit?.kind != .leftOut, let (start, end) = ends[original.id] else {
                return NanoLanguagePassage(clip: original, original: original, state: .leftOut)
            }
            var clip = original
            clip.start = start
            clip.end = end
            clip = NanoBRollRules.reconciled([clip])[0]
            let state: NanoLanguagePassage.State
            switch edit?.kind {
            case .custom: state = edit?.range == nil ? .same : .custom
            case .original: state = .matched
            default: state = clip.range == original.range ? .same : .suggested
            }
            let moved = edit.map { abs($0.originalStart - original.start) > 0.001 || abs($0.originalEnd - original.end) > 0.001 } ?? false
            return NanoLanguagePassage(clip: clip, original: original, state: state, originalChanged: state == .custom && moved)
        }
    }

    /// What the version plays.
    static func clips(_ passages: [NanoLanguagePassage]) -> [NanoClip] {
        passages.filter { $0.state != .leftOut }.map(\.clip)
    }

    /// The edits left when these passages remain.
    static func pruned(_ edits: NanoLanguageEdits, to clips: [NanoClip]) -> NanoLanguageEdits {
        let ids = Set(clips.map(\.id))
        return edits.mapValues { $0.filter { ids.contains($0.key) } }.filter { !$0.value.isEmpty }
    }

    /// Whether a passage starts or ends inside a sentence, as heard in the original's words.
    static func cutSentence(_ range: ClosedRange<Double>, speech: DubClipExtension.Speech) -> (start: Bool, end: Bool) {
        (speech.cutsSentence(at: range.lowerBound, in: range), speech.cutsSentence(at: range.upperBound, in: range))
    }
}
