import Foundation

/// Pure visibility and navigation rules for Express's cards.
nonisolated struct MiniWizardFlow: Sendable {
    enum Card: String, CaseIterable, Sendable {
        case source, footage, broll, settings
    }

    enum FootageKind: String, CaseIterable, Sendable {
        case qa, highlights, transcript, fightMetrics

        var label: String {
            switch self {
            case .qa: "Q&A"
            case .highlights: "Highlights"
            case .transcript: "Transcript"
            case .fightMetrics: "Fight metrics"
            }
        }
    }

    enum Length: String, CaseIterable, Sendable {
        case ten = "10", fifteen = "15", thirty = "30", automatic = "auto"

        var seconds: Int? { Int(rawValue) }
        var label: String { seconds.map { "\($0) s" } ?? "Auto" }
    }

    typealias SettingsTab = WizardSettingsTab

    enum OutputMode: String, CaseIterable, Codable, Sendable {
        case separateVideos, oneReel

        var label: String { self == .oneReel ? "One reel" : "Separate videos" }
    }

    var video: VideoRecord?
    var hasPodcastExchangeScenes = false
    /// The video has an original transcript, so passages can be picked from it.
    var hasTranscript = false
    /// The video has analyzed scenes. Without them only Transcript picks are
    /// offered: Highlights, Q&A and Fight metrics all read scene rows.
    var hasScenes = true
    /// Loaded with the page facts, never queried while drawing rows.
    var hasScoredStrikes = false
    var footageKind: FootageKind = .highlights
    var length: Length = .automatic
    var captionsEnabled = false
    var transcriptLanguage: String?
    var hasFootage = false
    var hasKeptFootage = false
    var requestedCard: Card = .source
    /// The open card the user collapsed by clicking its header; cleared by
    /// the next header click or navigation.
    var collapsedCard: Card?
    var outputMode: OutputMode = .separateVideos

    var isPodcastOrInterview: Bool {
        guard let video else { return false }
        return video.type == .podcast || video.type == .interview || hasPodcastExchangeScenes
    }

    /// Fight and training footage: scored actions to pick from, and audio
    /// choices (mute the source, music) that make no sense for talk.
    var isFightOrTraining: Bool {
        guard let video else { return false }
        return video.type == .fight || video.type == .training
    }

    /// Order: Q&A, Transcript, Fight metrics, Highlights. The kinds that need no AI come first.
    /// A Talking Head clip offers only Transcript: its one pick is the whole
    /// clip, with no question finding or highlight search.
    var footageKinds: [FootageKind] {
        guard hasScenes, video?.type != .talkingHead else { return hasTranscript ? [.transcript] : [] }
        return (isPodcastOrInterview ? [.qa] : []) + (hasTranscript ? [.transcript] : [])
            + (isFightOrTraining ? [.fightMetrics] : []) + [.highlights]
    }
    var showsFootageKind: Bool { footageKinds.count > 1 }
    /// A remembered Q&A or Transcript choice must never apply to footage that cannot offer it.
    var effectiveFootageKind: FootageKind {
        if footageKinds.contains(footageKind) { return footageKind }
        // Highlights is the fallback whenever scenes exist; a source with
        // only a transcript falls back to the one kind it can offer.
        return footageKinds.contains(.highlights) ? .highlights : (footageKinds.first ?? .highlights)
    }
    var showsLength: Bool { effectiveFootageKind == .highlights }
    var lengthOptions: [Length] { Length.allCases }
    var showsCameraFocus: Bool { isPodcastOrInterview }
    var showsAudioOptions: Bool { isFightOrTraining }

    /// Every source can be dubbed; Music and mute retain their own footage rules.
    var settingsTabs: [SettingsTab] { SettingsTab.available(audio: true, voiceOver: true) }
    /// A remembered tab that this footage does not offer opens Picture.
    func effectiveSettingsTab(_ tab: SettingsTab) -> SettingsTab { tab.effective(in: settingsTabs) }
    var showsNameTags: Bool { isPodcastOrInterview }
    var showsStrikeActions: Bool { video?.type == .fight && hasScoredStrikes }

    var showsCaptionLanguage: Bool { captionsEnabled && offersCaptionLanguage }

    /// The transcript is in another language than English, so captions can
    /// be Native or English once they are on (the rough cut sheet's rows
    /// turn captions on themselves).
    var offersCaptionLanguage: Bool {
        guard let transcriptLanguage else { return false }
        let language = transcriptLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !language.isEmpty, language != "und", language != "unknown" else { return false }
        let base = language.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
        return base != "en" && base != "eng" && language != "english"
    }

    /// Whether the card has what it needs; headers open regardless, the
    /// card body explains the missing step when this is false.
    func canExpand(_ card: Card) -> Bool {
        switch card {
        case .source: true
        // Footage is chosen (kind, length, instructions) and generated on its own card.
        case .footage: video != nil
        case .settings: video != nil && hasFootage && hasKeptFootage
        case .broll: isPodcastOrInterview && hasKeptFootage
        }
    }

    /// The user may jump to any card at any time; a card without its inputs
    /// explains what to do first instead of refusing to open.
    var openCard: Card { requestedCard }

    /// What the page shows open: the open card unless the user collapsed it.
    var visibleCard: Card? { collapsedCard == openCard ? nil : openCard }

    func isCollapsed(_ card: Card) -> Bool { card != visibleCard }

    /// A header click: a collapsed card opens; the open card collapses.
    func headerClick(_ card: Card) -> (requested: Card, collapsed: Card?)? {
        if visibleCard == card { return (requestedCard, card) }
        return (card, nil)
    }

    /// The Footage card's count line. A transcript pick can hold several
    /// passages: `count` is picks and `passages` what they hold together.
    static func footageSummary(kind: FootageKind, count: Int, keptCount: Int, passages: Int? = nil) -> String {
        switch kind {
        case .qa: "\(count) exchanges · \(keptCount) kept"
        case .highlights: "\(count) candidates · \(keptCount) kept"
        case .transcript:
            (count == 1 ? "1 selection" : "\(count) selections")
                + (passages.map { " · " + ($0 == 1 ? "1 passage" : "\($0) passages") } ?? " · \(keptCount) kept")
        case .fightMetrics: count == 1 ? "1 pick" : "\(count) picks"
        }
    }

    func outputCount(keptCount: Int) -> Int {
        keptCount > 0 ? 1 : 0
    }

    func generateButtonTitle(keptCount: Int) -> String {
        "Generate"
    }

    func settingsSummary(_ settings: MiniWizardSettings) -> String {
        presentationSummary(settings).joined(separator: " · ")
    }

    /// A short preview of the next render, based on the currently kept items and visible settings.
    /// With `reelCount` (the Express reel across every section) the source
    /// is that many clips, whatever section is open.
    func runSummary(candidates: [MiniWizardCandidate], exchangeCount: Int, settings: MiniWizardSettings,
                    reelCount: Int? = nil) -> String {
        let kept = candidates.filter { $0.kept && !$0.take.plan.clips.isEmpty }
        let qa = effectiveFootageKind == .qa
        let picks = (effectiveFootageKind == .transcript || effectiveFootageKind == .fightMetrics) && kept.isEmpty
        let count = reelCount ?? (qa || picks ? exchangeCount : kept.count)
        guard count > 0 else { return "No kept footage" }
        let output = "One reel"
        let source: String
        if let reelCount {
            source = "\(reelCount) \(reelCount == 1 ? "clip" : "clips")"
        } else if qa {
            source = "\(count) \(count == 1 ? "exchange" : "exchanges")"
        } else if picks {
            let noun = effectiveFootageKind == .transcript ? "selection" : "pick"
            source = "\(count) \(noun)\(count == 1 ? "" : "s")"
        } else if let first = kept.first {
            source = "\(first.selection.name), Take \(first.take.ordinal)"
                + (count > 1 ? " + \(count - 1) more" : "")
        } else {
            return "No kept footage"
        }
        var parts = ["\(output) from \(source)"]
        if !qa { parts.append(length.seconds.map { "\($0) s" } ?? "Auto length") }
        parts += presentationSummary(settings)
        return parts.joined(separator: " · ")
    }

    typealias RunSummary = WizardRunSummary

    func runSummaryCard(candidates: [MiniWizardCandidate], exchangeCount: Int, settings: MiniWizardSettings,
                        profilePlatforms: [SocialPlatform] = SocialPlatform.allCases, brollCount: Int? = nil,
                        reelCount: Int? = nil) -> RunSummary {
        let kept = candidates.filter { $0.kept && !$0.take.plan.clips.isEmpty }
        let qa = effectiveFootageKind == .qa
        // Picks become selections when Settings opens; until then the kept
        // count is the picks themselves.
        let picks = (effectiveFootageKind == .transcript || effectiveFootageKind == .fightMetrics) && kept.isEmpty
        let count = reelCount ?? (qa || picks ? exchangeCount : kept.count)
        guard count > 0 else {
            return RunSummary(headline: "No kept footage", length: nil, sections: [], hasFootage: false)
        }
        let output = "One reel"
        let source = reelCount != nil ? "\(count) \(count == 1 ? "clip" : "clips")"
            : qa ? "\(count) \(count == 1 ? "exchange" : "exchanges")"
            : picks ? "\(count) \(effectiveFootageKind == .transcript ? "selection" : "pick")\(count == 1 ? "" : "s")"
            : "\(kept[0].selection.name), Take \(kept[0].take.ordinal)" + (count > 1 ? " + \(count - 1) more" : "")
        var picture = [settings.quality.label, settings.preset.label]
        picture.append(settings.framing.subject.label(type: video?.type ?? .other))
        if let look = settings.lookName {
            picture.append(EffectCatalog.preset(for: look)?.name ?? look.replacingOccurrences(of: "lut:", with: ""))
        }
        picture.append(WizardPlanRules.transitionChoiceTitle(settings.transition) + " transitions")
        var audio: [String] = []
        if settings.removeFillerWords == true, !settings.dub { audio.append("Filler words cut") }
        if showsAudioOptions {
            audio.append(settings.muteSourceAudio ? "Source muted" : "Source audio")
            if settings.music { audio.append(settings.musicTrackName.map { "Music: \($0)" } ?? "Random music") }
        }
        if settings.dub { audio.append(DubLanguageChoices.summary(settings.effectiveDubLanguages)) }
        if settings.removeFillerWords == true, settings.dub { audio.append(DubLanguageChoices.fillerCutsOffNote) }
        if settings.dub, settings.lipSync { audio.append("Lip sync") }
        if settings.dub, settings.dubRoomSound { audio.append("Room sound") }
        if settings.dub, settings.dubContext { audio.append("Matched to the conversation") }
        if settings.dub, settings.dubExpressive { audio.append("Expressive voices") }
        if let speed = settings.reelSpeed { audio.append("\(ReelSpeed.label(speed)) speed") }
        var overlays: [String] = []
        if showsStrikeActions, settings.actionOverlays == true { overlays.append("Action overlays") }
        if showsStrikeActions, settings.slowIntoContact == true { overlays.append("Slow motion into contact (\(settings.resolvedSlowIntoContactStrength))") }
        if showsStrikeActions, settings.flashOnContact == true { overlays.append("Flash on contact") }
        if showsStrikeActions, settings.pauseOnContact == true { overlays.append("Pause on contact (\(settings.resolvedPauseOnContactSeconds) s)") }
        if settings.safeAreaOnly {
            let selected = settings.safeAreaPlatforms?.compactMap(SocialPlatform.init(rawValue:)) ?? []
            let platforms = selected.isEmpty ? profilePlatforms : selected
            overlays.append("Safe area: " + platforms.map(\.shortLabel).joined(separator: ", "))
        }
        if let name = settings.overlayName { overlays.append("Overlay \(name)") }
        if settings.captions {
            overlays.append(settings.dub ? DubLanguageChoices.captionSummary(settings.effectiveDubLanguages)
                : "Captions")
        }
        if settings.nameTags && showsNameTags { overlays.append("Name tags") }
        if settings.watermark {
            let name = settings.watermarkOverlay?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            overlays.append(name.isEmpty ? "Watermark" : "Watermark \(name)")
        }
        var package: [String] = []
        if settings.introVideo { package.append("Intro video") }
        if settings.outroVideo { package.append("Outro video") }
        let brollCount = brollCount ?? kept.flatMap { $0.take.plan.clips }.reduce(0) { $0 + ($1.brollCuts?.count ?? 0) }
        if isPodcastOrInterview, settings.includesBRoll, brollCount > 0 {
            package.append("B-roll (\(brollCount))")
        }
        var sections = [RunSummary.Section(title: "Picture", items: picture)]
        if !audio.isEmpty { sections.append(.init(title: "Audio", items: audio)) }
        sections.append(.init(title: "Overlays", items: overlays.isEmpty ? ["None"] : overlays))
        sections.append(.init(title: "Package", items: package.isEmpty ? ["None"] : package))
        return RunSummary(headline: "\(output) from \(source)",
                          length: qa ? nil : length.seconds.map { "\($0) s" } ?? "Auto length",
                          sections: sections, hasFootage: true)
    }

    private func presentationSummary(_ settings: MiniWizardSettings) -> [String] {
        var parts = [settings.quality.label, settings.preset.label]
        if settings.captions { parts.append("captions") }
        if showsStrikeActions, settings.actionOverlays == true { parts.append("action overlays") }
        if showsStrikeActions, settings.slowIntoContact == true { parts.append("slow motion into contact (\(settings.resolvedSlowIntoContactStrength))") }
        if showsStrikeActions, settings.flashOnContact == true { parts.append("flash on contact") }
        if showsStrikeActions, settings.pauseOnContact == true { parts.append("pause on contact (\(settings.resolvedPauseOnContactSeconds) s)") }
        if settings.dub { parts.append(DubLanguageChoices.summary(settings.effectiveDubLanguages)) }
        if let name = settings.overlayName { parts.append("overlay \(name)") }
        if settings.introVideo { parts.append("intro video") }
        if settings.outroVideo { parts.append("outro video") }
        if settings.nameTags && showsNameTags { parts.append("name tags") }
        if settings.watermark {
            let name = settings.watermarkOverlay?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            parts.append(name.isEmpty ? "watermark" : "watermark \(name)")
        }
        if showsAudioOptions {
            if settings.muteSourceAudio { parts.append("source muted") }
            if settings.music { parts.append(settings.musicTrackName.map { "music \($0)" } ?? "random music") }
        }
        return parts
    }

    func summary(for card: Card) -> String {
        switch card {
        case .source: video?.filename ?? "Pick a source first"
        case .footage: video == nil ? "Pick a source first" : hasFootage ? "Review footage" : "Choose footage"
        case .broll: hasKeptFootage ? "Select words and pick a scene" : "Keep footage in Footage first."
        case .settings: canExpand(.settings) ? "Ready to generate" : "Choose footage first"
        }
    }
}
