import Foundation

/// One dub review: a language, or several reviewed together before a
/// multi-language Generate (docs/Talking-Head-Plan.md, phase 2b). `prepared`
/// is the language on screen; the sheet switches `language` and every other
/// language keeps its own lines, voices and settings in `languages`.
nonisolated struct DubReview: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case builder(timelineID: Int64?, revision: Int)
        case render(UUID)
        /// Reviewed ahead of Generate: saving remembers the voices and the
        /// reworded lines for the render to come, and changes nothing else.
        case beforeRender
    }
    /// Every language under review, in render order. Never empty.
    var languages: [DubPreparation.Prepared]
    /// The language on screen (its `settings.language`).
    var language: String
    var target: Target
    var profileGeneration: Int
    var initialLineID: UUID? = nil
    /// The fixed overlay's words, original and per dub language, when the reel has one.
    var overlay: DubOverlayTexts? = nil

    init(prepared: DubPreparation.Prepared, target: Target, profileGeneration: Int, initialLineID: UUID? = nil) {
        self.init(languages: [prepared], target: target, profileGeneration: profileGeneration, initialLineID: initialLineID)
    }

    init(languages: [DubPreparation.Prepared], target: Target, profileGeneration: Int,
         initialLineID: UUID? = nil, overlay: DubOverlayTexts? = nil) {
        precondition(!languages.isEmpty, "A dub review needs a language")
        self.languages = languages
        self.language = languages[0].settings.language
        self.target = target
        self.profileGeneration = profileGeneration
        self.initialLineID = initialLineID
        self.overlay = overlay
    }

    private var index: Int { languages.firstIndex { $0.settings.language == language } ?? 0 }

    /// The language on screen.
    var prepared: DubPreparation.Prepared {
        get { languages[index] }
        set { languages[index] = newValue }
    }

    var languageCodes: [String] { languages.map(\.settings.language) }

    var isMultiLanguage: Bool { languages.count > 1 }

    func preparedFor(_ code: String) -> DubPreparation.Prepared? {
        languages.first { $0.settings.language == code }
    }

    /// This review with `code` on screen.
    func showing(_ code: String) -> DubReview {
        var copy = self
        if languages.contains(where: { $0.settings.language == code }) { copy.language = code }
        return copy
    }

    /// One language's prepared lines put back, the rest unchanged.
    mutating func replace(_ prepared: DubPreparation.Prepared) {
        if let at = languages.firstIndex(where: { $0.settings.language == prepared.settings.language }) {
            languages[at] = prepared
        }
    }
}

/// The fixed overlay's words in each dub: the original texts and, per dub
/// language, what the reel shows. Reviewed and edited with the dub lines.
nonisolated struct DubOverlayTexts: Equatable, Sendable {
    var originals: [String]
    var byLanguage: [String: [String]]
}

/// What a finished review hands back to the render: every language's
/// reviewed lines, and the overlay words as the review left them.
nonisolated struct DubReviewOutcome: Sendable {
    var languages: [DubPreparation.Prepared]
    var overlay: DubOverlayTexts?

    func prepared(_ code: String) -> DubPreparation.Prepared? {
        languages.first { $0.settings.language == code }
    }
}
