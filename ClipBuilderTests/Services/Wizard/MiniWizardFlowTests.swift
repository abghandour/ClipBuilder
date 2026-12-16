import Foundation
import Testing
@testable import Clip_Builder

@Suite("Mini Wizard flow")
struct MiniWizardFlowTests {
    @Test("Strike rows need a fight and scored strikes", arguments: VideoType.allCases)
    func strikeRows(type: VideoType) {
        var video = Fixtures.video()
        video.videoType = type.rawValue
        var settings = MiniWizardSettings()
        settings.actionOverlays = true
        settings.pauseOnContact = true
        for scored in [false, true] {
            let flow = MiniWizardFlow(video: video, hasScoredStrikes: scored)
            let visible = type == .fight && scored
            #expect(flow.showsStrikeActions == visible)
            let effective = settings.effective(for: flow, introAvailable: false, outroAvailable: false)
            #expect(effective.actionOverlays == visible && effective.pauseOnContact == visible)
            #expect(effective.step2Options(base: .init()).strikeImpactFreeze == (visible ? StrikeHighlightRules.impactHold : nil))
        }
    }

    @Test("Podcasts offer Q&A, fights and training offer Fight metrics", arguments: VideoType.allCases)
    func footageChoices(type: VideoType) {
        var video = Fixtures.video()
        video.videoType = type.rawValue
        let podcast = type == .podcast || type == .interview
        let fight = type == .fight || type == .training
        let flow = MiniWizardFlow(video: video)
        #expect(flow.isPodcastOrInterview == podcast)
        #expect(flow.isFightOrTraining == fight)
        #expect(flow.showsAudioOptions == fight)
        #expect(flow.showsFootageKind == (podcast || fight))
        // A Talking Head clip offers only Transcript, and nothing before it has one.
        #expect(flow.footageKinds == (type == .talkingHead ? [] : podcast ? [.qa, .highlights]
                                      : fight ? [.fightMetrics, .highlights] : [.highlights]))
    }

    @Test("A Talking Head clip offers Transcript only, even with scenes or exchanges")
    func talkingHeadTranscriptOnly() {
        var video = Fixtures.video()
        video.videoType = VideoType.talkingHead.rawValue
        for exchanges in [false, true] {
            let flow = MiniWizardFlow(video: video, hasPodcastExchangeScenes: exchanges, hasTranscript: true,
                                      hasScenes: true, footageKind: .highlights)
            #expect(flow.footageKinds == [.transcript])
            #expect(flow.effectiveFootageKind == .transcript)
            #expect(!flow.showsFootageKind && !flow.showsLength)
        }
    }

    @Test("A transcribed source without scenes offers Transcript picks only", arguments: VideoType.allCases)
    func transcriptOnlySource(type: VideoType) {
        var video = Fixtures.video()
        video.videoType = type.rawValue
        let flow = MiniWizardFlow(video: video, hasTranscript: true, hasScenes: false, footageKind: .highlights)
        #expect(flow.footageKinds == [.transcript])
        #expect(flow.effectiveFootageKind == .transcript)
        #expect(!flow.showsFootageKind && !flow.showsLength)
        let nothing = MiniWizardFlow(video: video, hasTranscript: false, hasScenes: false)
        #expect(nothing.footageKinds.isEmpty && nothing.effectiveFootageKind == .highlights)
    }

    @Test("Podcast exchanges enable podcast questions regardless of declared type", arguments: VideoType.allCases)
    func podcastExchangeFallback(type: VideoType) {
        var video = Fixtures.video()
        video.videoType = type.rawValue
        let flow = MiniWizardFlow(video: video, hasPodcastExchangeScenes: true, footageKind: .qa)
        let fight = type == .fight || type == .training
        #expect(flow.showsCameraFocus)
        #expect(flow.showsNameTags)
        // Talking Head offers no Q&A (see talkingHeadTranscriptOnly).
        guard type != .talkingHead else { return }
        #expect(flow.footageKinds == (fight ? [.qa, .fightMetrics, .highlights] : [.qa, .highlights]))
        #expect(flow.showsFootageKind)
        #expect(!flow.showsLength)
        #expect(flow.showsCameraFocus)
        #expect(flow.showsNameTags)
    }

    @Test("Settings tabs: Audio offers dubbing for every footage type", arguments: VideoType.allCases)
    func settingsTabs(type: VideoType) {
        var video = Fixtures.video()
        video.videoType = type.rawValue
        let flow = MiniWizardFlow(video: video)
        #expect(flow.settingsTabs == [.picture, .audio, .overlays, .package, .voiceOver])
        #expect(flow.effectiveSettingsTab(.audio) == .audio)
        #expect(flow.effectiveSettingsTab(.package) == .package)
        #expect(MiniWizardFlow().settingsTabs == [.picture, .audio, .overlays, .package, .voiceOver])
    }

    @Test("Unknown types use highlights unless exchanges exist")
    func unknownType() {
        let video = Fixtures.video()
        #expect(video.type == nil)
        let ordinary = MiniWizardFlow(video: video, footageKind: .qa)
        #expect(ordinary.footageKinds == [.highlights])
        #expect(!ordinary.showsFootageKind)
        #expect(ordinary.effectiveFootageKind == .highlights)
        #expect(ordinary.showsLength)
        #expect(MiniWizardFlow(video: video, hasPodcastExchangeScenes: true).showsFootageKind)
        let empty = MiniWizardFlow(hasPodcastExchangeScenes: true)
        #expect(!empty.showsFootageKind)
        #expect(!empty.showsCameraFocus)
        #expect(!empty.showsNameTags)
    }

    @Test("Length and podcast settings follow the effective footage kind", arguments: VideoType.allCases)
    func footageQuestions(type: VideoType) {
        var video = Fixtures.video()
        video.videoType = type.rawValue
        let podcast = type == .podcast || type == .interview
        let fight = type == .fight || type == .training
        for kind in MiniWizardFlow.FootageKind.allCases {
            let flow = MiniWizardFlow(video: video, footageKind: kind)
            // Without a transcript, Transcript falls back like Q&A does without exchanges.
            let expected: MiniWizardFlow.FootageKind = switch kind {
            case .qa: podcast ? .qa : .highlights
            case .fightMetrics: fight ? .fightMetrics : .highlights
            default: .highlights
            }
            #expect(flow.effectiveFootageKind == expected)
            #expect(flow.showsLength == (expected == .highlights))
            #expect(flow.showsCameraFocus == podcast)
            #expect(flow.showsNameTags == podcast)
        }
    }

    @Test("A transcript offers Transcript picks for any video type", arguments: VideoType.allCases)
    func transcriptChoice(type: VideoType) {
        var video = Fixtures.video()
        video.videoType = type.rawValue
        let podcast = type == .podcast || type == .interview
        let fight = type == .fight || type == .training
        let flow = MiniWizardFlow(video: video, hasTranscript: true, footageKind: .transcript)
        #expect(flow.effectiveFootageKind == .transcript)
        #expect(!flow.showsLength)
        if type == .talkingHead {
            #expect(flow.footageKinds == [.transcript])
        } else {
            #expect(flow.footageKinds == (podcast ? [.qa, .transcript, .highlights]
                                          : fight ? [.transcript, .fightMetrics, .highlights] : [.transcript, .highlights]))
            #expect(flow.showsFootageKind)
            #expect(flow.footageKinds.last == .highlights, "Highlights sits after Q&A and Transcript")
        }
        #expect(MiniWizardFlow(video: video, hasTranscript: false, footageKind: .transcript).effectiveFootageKind == .highlights)
        #expect(MiniWizardFlow.footageSummary(kind: .transcript, count: 3, keptCount: 2) == "3 selections · 2 kept")
        // Picks and the passages they hold are counted apart.
        #expect(MiniWizardFlow.footageSummary(kind: .transcript, count: 18, keptCount: 5, passages: 22) == "18 selections · 22 passages")
        #expect(MiniWizardFlow.footageSummary(kind: .transcript, count: 1, keptCount: 1, passages: 1) == "1 selection · 1 passage")
    }

    @Test("Lengths are 10, 15, 30 seconds or Auto")
    func lengths() {
        let flow = MiniWizardFlow()
        #expect(flow.lengthOptions == [.ten, .fifteen, .thirty, .automatic])
        #expect(flow.lengthOptions.map(\.seconds) == [10, 15, 30, nil])
        #expect(flow.lengthOptions.map(\.label) == ["10 s", "15 s", "30 s", "Auto"])
        #expect(flow.length == .automatic)
        #expect(MiniWizardFlow.Length(rawValue: "30") == .thirty)
        #expect(MiniWizardFlow.Length(rawValue: "auto") == .automatic)
    }

    @Test("Caption language needs captions and a known non-English transcript")
    func captionLanguage() {
        let hidden: [String?] = [nil, "", "  ", "und", "unknown", "en", "EN", " en ", "en-US", "en_GB", "eng", "English"]
        for language in hidden {
            #expect(!MiniWizardFlow(captionsEnabled: true, transcriptLanguage: language).showsCaptionLanguage)
        }
        for language in ["pt", "pt-BR", "es", "ar", "Portuguese"] {
            #expect(MiniWizardFlow(captionsEnabled: true, transcriptLanguage: language).showsCaptionLanguage)
            #expect(!MiniWizardFlow(captionsEnabled: false, transcriptLanguage: language).showsCaptionLanguage)
        }
        #expect(!MiniWizardFlow(captionsEnabled: false, transcriptLanguage: "en").showsCaptionLanguage)
    }

    @Test("Initial and source-only states keep later cards collapsed")
    func sourceCard() {
        for video in [nil, Fixtures.video()] {
            let flow = MiniWizardFlow(video: video)
            #expect(flow.openCard == .source)
            #expect(!flow.isCollapsed(.source))
            #expect(flow.isCollapsed(.footage))
            #expect(flow.isCollapsed(.settings))
            #expect(flow.canExpand(.source))
            #expect(flow.canExpand(.footage) == (video != nil))
            #expect(!flow.canExpand(.settings))
            // Headers still open: the body explains the missing step.
            #expect(flow.headerClick(.settings)?.requested == .settings)
            #expect(flow.summary(for: .footage) == (video == nil ? "Pick a source first" : "Choose footage"))
            #expect(flow.summary(for: .settings) == "Choose footage first")
            #expect(flow.summary(for: .source) == (video?.filename ?? "Pick a source first"))
        }
    }

    @Test("Cards report readiness; the requested card is always the open one")
    func cardPrerequisites() {
        for hasSource in [false, true] {
            for hasFootage in [false, true] {
                for hasKeptFootage in [false, true] {
                    for requested in MiniWizardFlow.Card.allCases {
                        let flow = MiniWizardFlow(video: hasSource ? Fixtures.video() : nil,
                                                  hasFootage: hasFootage, hasKeptFootage: hasKeptFootage,
                                                  requestedCard: requested)
                        let canConfigure = hasSource && hasFootage && hasKeptFootage
                        let expected = requested
                        #expect(flow.canExpand(.footage) == hasSource)
                        #expect(flow.canExpand(.settings) == canConfigure)
                        #expect(flow.openCard == expected)
                        for card in MiniWizardFlow.Card.allCases {
                            #expect(flow.isCollapsed(card) == (card != expected))
                        }
                    }
                }
            }
        }
    }

    @Test("A header click collapses the open card and reopens or switches cards")
    func headerClickTogglesTheVisibleCard() {
        var flow = MiniWizardFlow(video: Fixtures.video(), hasFootage: true, hasKeptFootage: true,
                                  requestedCard: .settings)
        #expect(flow.visibleCard == .settings)
        // Clicking the open header collapses it; nothing else opens.
        let collapse = flow.headerClick(.settings)
        #expect(collapse?.collapsed == .settings && collapse?.requested == .settings)
        flow.collapsedCard = collapse?.collapsed
        #expect(flow.visibleCard == nil)
        #expect(MiniWizardFlow.Card.allCases.allSatisfy { flow.isCollapsed($0) })
        // Clicking it again reopens it.
        let reopen = flow.headerClick(.settings)
        #expect(reopen?.requested == .settings && reopen?.collapsed == nil)
        flow.collapsedCard = reopen?.collapsed
        #expect(flow.visibleCard == .settings)
        // Clicking another expandable header opens that one instead.
        let other = flow.headerClick(.source)
        #expect(other?.requested == .source && other?.collapsed == nil)
        flow.requestedCard = other!.requested
        flow.collapsedCard = other?.collapsed
        #expect(flow.visibleCard == .source)
        #expect(flow.isCollapsed(.settings))
        // A stale collapse of a different card does not hide the open one.
        flow.collapsedCard = .footage
        #expect(flow.visibleCard == .source)
        // Headers behind a prerequisite still open; the card explains what is missing.
        flow.hasKeptFootage = false
        #expect(flow.headerClick(.settings)?.requested == .settings)
    }

    @Test("Any card can reopen; losing inputs changes readiness, not the open card")
    func revisitAndInvalidate() {
        var flow = MiniWizardFlow(video: Fixtures.video(), hasFootage: true, hasKeptFootage: true,
                                  requestedCard: .settings)
        #expect(flow.openCard == .settings)
        #expect(flow.summary(for: .footage) == "Review footage")
        #expect(flow.summary(for: .settings) == "Ready to generate")
        flow.requestedCard = .source
        #expect(flow.openCard == .source)
        #expect(flow.isCollapsed(.footage))
        #expect(flow.isCollapsed(.settings))
        flow.requestedCard = .footage
        #expect(flow.openCard == .footage)
        flow.requestedCard = .settings
        flow.hasKeptFootage = false
        #expect(flow.openCard == .settings && !flow.canExpand(.settings))
        flow.hasFootage = false
        #expect(flow.openCard == .settings)
        #expect(flow.summary(for: .footage) == "Choose footage")
        flow.hasFootage = true
        flow.hasKeptFootage = true
        flow.video = nil
        #expect(flow.openCard == .settings && !flow.canExpand(.footage))
    }

    @Test("Output modes preserve separate videos and one reel")
    func outputModes() {
        #expect(MiniWizardFlow.OutputMode.allCases == [.separateVideos, .oneReel])
        #expect(MiniWizardFlow().outputMode == .separateVideos)
        #expect(MiniWizardFlow(outputMode: .oneReel).outputMode == .oneReel)
        #expect(MiniWizardFlow.OutputMode(rawValue: "separateVideos") == .separateVideos)
        #expect(MiniWizardFlow.OutputMode(rawValue: "oneReel") == .oneReel)
    }
}

extension MiniWizardFlowTests {
    @Test func footageSummaryUsesExchangesForQAAndCandidatesForHighlights() {
        #expect(MiniWizardFlow.footageSummary(kind: .qa, count: 4, keptCount: 3) == "4 exchanges · 3 kept")
        #expect(MiniWizardFlow.footageSummary(kind: .qa, count: 0, keptCount: 0) == "0 exchanges · 0 kept")
        #expect(MiniWizardFlow.footageSummary(kind: .highlights, count: 3, keptCount: 2) == "3 candidates · 2 kept")
        var run = MiniWizardRun(projectID: 1, video: Fixtures.video(), footageKind: .qa, length: .automatic,
            batchID: "qa", candidates: [], options: WizardOptions(),
            qa: MiniWizardQA(sections: [], rows: [], labels: [:], turns: [], kept: [999]))
        #expect(run.hasFootage && run.keptCount == 0 && run.summary == "0 exchanges · 0 kept")
        var scene = Fixtures.scene()
        scene.tags = ["q&a"]
        run.qa?.sections = TranscriptQASections.sections(scenes: [scene], rows: [], labels: [:])
        run.qa?.kept = [scene.id, 999]
        #expect(run.summary == "1 exchanges · 1 kept")
    }
}

extension MiniWizardFlowTests {
    @Test func generateTitleAndSettingsSummary() {
        let separate = MiniWizardFlow(outputMode: .separateVideos)
        #expect(separate.generateButtonTitle(keptCount: 1) == "Generate")
        #expect(separate.generateButtonTitle(keptCount: 3) == "Generate")
        #expect(MiniWizardFlow(outputMode: .oneReel).generateButtonTitle(keptCount: 3) == "Generate")
        #expect(separate.outputCount(keptCount: 3) == 1)
        #expect(MiniWizardFlow(outputMode: .oneReel).outputCount(keptCount: 3) == 1)
        #expect(MiniWizardFlow(outputMode: .oneReel).outputCount(keptCount: 0) == 0)
        var settings = MiniWizardSettings()
        settings.captions = true
        #expect(separate.settingsSummary(settings) == "Balanced · 9:16 · 1080p · captions · watermark")
        settings.outputMode = .oneReel
        settings.captions = false
        settings.watermark = false
        settings.preset = .landscape4K
        settings.quality = .archival
        #expect(separate.settingsSummary(settings) == "High · 16:9 · 4K")
    }
}

extension MiniWizardFlowTests {
    @Test func runSummaryUsesKeptTakeNamesOutputModeLengthAndPresentation() {
        func candidate(_ id: Int64, name: String, ordinal: Int, kept: Bool = true) -> MiniWizardCandidate {
            let selection = WizardSelectionRecord(id: id, projectID: 1, name: name, recipe: "custom",
                                                   step1Options: WizardStep1Options())
            let take = WizardSelectionTake(id: id, selectionID: id, ordinal: ordinal,
                                           plan: Fixtures.plan(), sceneIDs: [1])
            return MiniWizardCandidate(selection: selection, take: take, kept: kept)
        }
        let candidates = [candidate(1, name: "Not kept", ordinal: 1, kept: false),
            candidate(2, name: "Guard pass that ended it", ordinal: 2),
            candidate(3, name: "Second", ordinal: 1), candidate(4, name: "Third", ordinal: 1)]
        var settings = MiniWizardSettings()
        settings.captions = true
        let flow = MiniWizardFlow(video: Fixtures.video(), length: .fifteen)
        #expect(flow.runSummary(candidates: candidates, exchangeCount: 0, settings: settings)
            == "One reel from Guard pass that ended it, Take 2 + 2 more · 15 s · Balanced · 9:16 · 1080p · captions · watermark")
        let single = [candidates[1]]
        #expect(flow.runSummary(candidates: single, exchangeCount: 0, settings: settings).hasPrefix("One reel from Guard pass that ended it, Take 2 · 15 s"))
        settings.outputMode = .oneReel
        #expect(flow.runSummary(candidates: candidates, exchangeCount: 0, settings: settings).hasPrefix("One reel from Guard pass that ended it, Take 2 + 2 more"))
        #expect(flow.runSummary(candidates: [candidates[0]], exchangeCount: 0, settings: settings) == "No kept footage")
        #expect(MiniWizardFlow(video: Fixtures.video()).runSummary(candidates: single, exchangeCount: 0, settings: settings).contains("Auto length"))

        // The card form groups the same facts by tab.
        settings.music = true
        settings.muteSourceAudio = true
        let card = flow.runSummaryCard(candidates: candidates, exchangeCount: 0, settings: settings)
        #expect(card.headline == "One reel from Guard pass that ended it, Take 2 + 2 more" && card.length == "15 s" && card.hasFootage)
        #expect(card.sections.map(\.title) == ["Picture", "Overlays", "Package"], "no Audio row for an untyped video")
        #expect(card.sections[0].items == ["Balanced", "9:16 · 1080p", "Auto", "Random transitions"])
        #expect(card.sections[1].items == ["Captions", "Watermark"])
        #expect(card.sections[2].items == ["None"], "an empty Package says so, like Overlays")
        var fight = Fixtures.video()
        fight.videoType = VideoType.fight.rawValue
        let fightCard = MiniWizardFlow(video: fight, length: .fifteen).runSummaryCard(candidates: candidates, exchangeCount: 0, settings: settings)
        #expect(fightCard.sections.map(\.title) == ["Picture", "Audio", "Overlays", "Package"])
        #expect(fightCard.sections[1].items == ["Source muted", "Random music"])
        settings.captions = false
        settings.watermark = false
        #expect(flow.runSummaryCard(candidates: candidates, exchangeCount: 0, settings: settings).sections[1].items == ["None"])
        let none = flow.runSummaryCard(candidates: [candidates[0]], exchangeCount: 0, settings: settings)
        #expect(none.headline == "No kept footage" && !none.hasFootage && none.sections.isEmpty)
        // Picks not yet written as selections (fresh launch) still count.
        var fightVideo = Fixtures.video()
        fightVideo.videoType = VideoType.fight.rawValue
        let picks = MiniWizardFlow(video: fightVideo, footageKind: .fightMetrics)
        #expect(picks.runSummaryCard(candidates: [], exchangeCount: 2, settings: settings).headline == "One reel from 2 picks")
        #expect(picks.runSummary(candidates: [], exchangeCount: 1, settings: settings).hasPrefix("One reel from 1 pick"))
        #expect(MiniWizardFlow(video: fightVideo, footageKind: .fightMetrics).runSummaryCard(candidates: [], exchangeCount: 0, settings: settings).hasFootage == false)
    }

    @Test func runSummaryUsesWholeExchangeCountsAndOmitsDisabledPresentation() {
        let flow = MiniWizardFlow(video: Fixtures.video(), hasPodcastExchangeScenes: true, footageKind: .qa)
        var settings = MiniWizardSettings()
        settings.outputMode = .oneReel
        settings.quality = .archival
        settings.preset = .landscape1080
        settings.watermark = false
        #expect(flow.runSummary(candidates: [], exchangeCount: 4, settings: settings)
            == "One reel from 4 exchanges · High · 16:9 · 1080p")
        settings.outputMode = .separateVideos
        settings.introVideo = true
        settings.outroVideo = true
        settings.nameTags = true
        #expect(flow.runSummary(candidates: [], exchangeCount: 1, settings: settings)
            == "One reel from 1 exchange · High · 16:9 · 1080p · intro video · outro video · name tags")
        #expect(flow.runSummary(candidates: [], exchangeCount: 4, settings: settings).hasPrefix("One reel from 4 exchanges"))
        #expect(flow.runSummary(candidates: [], exchangeCount: 0, settings: settings) == "No kept footage")
    }
}


extension MiniWizardFlowTests {
    @Test func tagStyleSurvivesEffectivePodcastSettings() {
        var settings = MiniWizardSettings()
        settings.nameTags = true
        settings.nameTagStyleID = UUID().uuidString
        let podcast = MiniWizardFlow(video: Fixtures.video(), hasPodcastExchangeScenes: true)
        let effective = settings.effective(for: podcast, introAvailable: false, outroAvailable: false)
        #expect(effective.nameTagStyleID == settings.nameTagStyleID)
        #expect(effective.step2Options(base: WizardStep2Options()).nameTagStyleID == settings.nameTagStyleID)
    }
}

extension MiniWizardFlowTests {
    @Test func conversationalAudioSummaryIncludesLocalizedDubChip() {
        var video = Fixtures.video(); video.videoType = VideoType.podcast.rawValue
        let flow = MiniWizardFlow(video: video, hasTranscript: true, footageKind: .transcript)
        var settings = MiniWizardSettings(); settings.dub = true; settings.dubLanguage = "pt-BR"
        let summary = flow.runSummaryCard(candidates: [], exchangeCount: 1, settings: settings)
        let chip = "\(Locale.current.localizedString(forLanguageCode: "pt") ?? "pt-BR") dub"
        #expect(summary.sections.first { $0.title == "Audio" }?.items == [chip])
        #expect(flow.settingsSummary(settings).contains(chip))
    }
}
