import Foundation

/// The split Generate button's words (docs/Talking-Head-Plan.md, 2c): the
/// main part makes every language, the menu one language, each item with
/// its transcript review state. Pure; the view reads the states off the
/// main actor (`AppStore.transcriptReviewState`).
nonisolated enum GenerateLanguageMenu {
    struct Item: Equatable, Sendable, Identifiable {
        var target: LanguageTarget
        var title: String
        var systemImage: String
        var state: TranscriptReview.State?
        var id: String {
            switch target {
            case .native: "native"
            case .dub(let code): "dub:" + code.lowercased()
            }
        }
    }

    typealias States = [Int64: [TranscriptReview.Language: TranscriptReview.State]]

    /// "Generate · 3 languages", or "Generate 6 Videos · 3 languages" when
    /// a batch makes several reels. `base` names other verbs ("Generate
    /// Next", "Make Talking Head").
    static func mainTitle(base: String = "Generate", reelCount: Int, languageCount: Int) -> String {
        let languages = "\(languageCount) language\(languageCount == 1 ? "" : "s")"
        return reelCount > 1 ? "\(base) \(reelCount) Videos · \(languages)" : "\(base) · \(languages)"
    }

    /// The targets a dub-on Generate makes: the original, then each dub.
    static func targets(dubLanguages: [String], includesOriginal: Bool = true) -> [LanguageTarget] {
        LanguageTarget.ordered((includesOriginal ? [.native] : []) + LanguageTarget.cleaned(dubLanguages).map { .dub($0) })
    }

    /// One video's state of `target`: the spoken language for the original
    /// (and for a dub into the spoken language), else the translation.
    static func state(of target: LanguageTarget,
                      in states: [TranscriptReview.Language: TranscriptReview.State]) -> TranscriptReview.State {
        switch target {
        case .native:
            return states.first { !$0.key.isTranslation }?.value ?? .missing
        case .dub(let code):
            guard let resolved = TranscriptReview.resolve(code, among: states.keys) else { return .missing }
            return states[resolved] ?? .missing
        }
    }

    /// The least ready state across videos: missing, then changed since
    /// review, then not reviewed; reviewed only when every video is.
    static func worst(_ states: [TranscriptReview.State]) -> TranscriptReview.State? {
        states.max { rank($0) < rank($1) }
    }

    private static func rank(_ state: TranscriptReview.State) -> Int {
        switch state {
        case .reviewed: 0
        case .notReviewed: 1
        case .changedSinceReview: 2
        case .missing: 3
        }
    }

    /// The spoken language's name when every video speaks the same one.
    static func spokenName(videoIDs: [Int64], states: States) -> String? {
        let codes = Set(videoIDs.compactMap { id in
            states[id]?.keys.first { !$0.isTranslation }.map { ProjectLanguageResolver.languageCode($0.code).lowercased() }
        })
        guard codes.count == 1, let code = codes.first, !code.isEmpty else { return nil }
        return DubLanguageChoices.languageName(code)
    }

    static func phrase(_ state: TranscriptReview.State, original: Bool) -> String {
        switch state {
        case .reviewed: "reviewed"
        case .changedSinceReview: "changed since review"
        case .notReviewed: "not reviewed"
        case .missing: original ? "not transcribed yet" : "not translated yet"
        }
    }

    /// One item per language. "English (original)" with a seal when
    /// reviewed; "Spanish — not reviewed"; "Arabic — not translated yet";
    /// with several videos, "Spanish — not reviewed in 2 of 5 videos".
    /// `states` nil (not read yet) shows the names alone.
    /// A language in `made` says it is generated already as the reel is now.
    static func items(dubLanguages: [String], includesOriginal: Bool = true, videoIDs: [Int64], states: States?,
                      made: Set<LanguageTarget> = []) -> [Item] {
        let spoken = states.flatMap { spokenName(videoIDs: videoIDs, states: $0) }
        return targets(dubLanguages: dubLanguages, includesOriginal: includesOriginal).map { target in
            let original = !target.isDub
            let name = original ? (spoken.map { "\($0) (original)" } ?? "Original") : target.label
            let isMade = made.contains(target)
            guard let states, !videoIDs.isEmpty else {
                return Item(target: target, title: isMade ? "\(name) — already generated" : name,
                            systemImage: isMade ? "film" : original ? "waveform" : "globe", state: nil)
            }
            let each = videoIDs.map { state(of: target, in: states[$0] ?? [:]) }
            let state = worst(each) ?? .missing
            if isMade {
                return Item(target: target, title: "\(name) — already generated" + (state == .reviewed ? "" : ", \(phrase(state, original: original))"),
                            systemImage: "film", state: state)
            }
            guard state != .reviewed else {
                return Item(target: target, title: name, systemImage: "checkmark.seal.fill", state: state)
            }
            var title = "\(name) — \(phrase(state, original: original))"
            if videoIDs.count > 1 {
                let open = each.count { $0 != .reviewed }
                title += " in \(open) of \(videoIDs.count) videos"
            }
            return Item(target: target, title: title,
                        systemImage: state == .missing ? "plus.circle" : "exclamationmark.circle", state: state)
        }
    }
}
