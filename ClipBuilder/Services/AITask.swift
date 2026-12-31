import Foundation

/// Every AI task the app dispatches, in one place. The raw value is the key
/// stored in settings (`AIConfig.tasks`, `taskModels`) and stamped into
/// `AIProvenance.task`, so it never changes. Each case names where its
/// prompt is built and what the model answers with, so "what does the
/// critic do" is one lookup here rather than a grep across call sites.
///
/// Routing (default provider, recommended chain, label) stays in
/// `AICatalog`, keyed by `rawValue`; `AITaskRegistryTests` keeps the two in
/// step.
nonisolated enum AITask: String, CaseIterable, Sendable, Codable {
    // MARK: Analysis and library

    /// Tags sampled frames of a source video (visual analysis). Prompt:
    /// `Analyzer` (`callThinningFrames`); JSON of scene tags. Also used by
    /// `InstagramService` to analyze a studied reel into a template.
    case analysis
    /// Finds people in a handful of frames. Prompt: `Analyzer` people pass.
    case people
    /// One-off image or asset analysis with frames attached (asset
    /// browser, image library captions). Prompt inline at the call site.
    case analyze
    /// Trim suggestion: which start/end cut leaves the content and drops
    /// the filler. Prompt: `Analyzer` trim pass; JSON `{start, end, reason}`.
    case trim
    /// Finds duplicate videos from sampled frames. Prompt: `DuplicateFinder`.
    case dedupe
    /// Names a file from its stored metadata. Prompt: `RenameSuggestion` /
    /// File Name Wizard in `AppStore+AITools`.
    case naming
    /// Natural-language search over scenes or owned images. Prompts:
    /// `SceneSearch` (`AppStore+AITools`) and `AppStore+ImageSearch`.
    case search
    /// AI Favorites: judges scenes against the taste rubric. Prompt:
    /// `SceneCurator.prompt`; proposals with reasons.
    case curate
    /// Quote extraction from a transcript. Prompt: `SoundbiteFinder`.
    case soundbites
    /// Nano's Find All Moods: passages for every mood in one call, saved with
    /// the video. Prompt: `SoundbiteFinder.allMoodsPrompt`. One small model
    /// call for all moods picked worse than one per mood; a stronger model
    /// matched them (measured 2026-12-24).
    case moodPassages = "mood_passages"
    /// Picks a cover frame from candidates. Prompt: `CoverFramePicker.prompt`.
    case cover
    /// Content gap report over the whole library. Prompt: `GapReporter`.
    case gap
    /// Instagram report using only the current analytics snapshot. Prompt: ReportAssistant.
    case report
    /// Ask AI on every page (docs/Page-Assistant-Plan.md, Phase 3): ranks the
    /// page's rule suggestions, or reads a typed request as one catalogue
    /// action plus a whitelisted settings patch. Prompt:
    /// `PageAssistantPrompt.build`; JSON parsed by `PageAssistantPrompt`.
    /// Not an AppJob: bounded by a 12 s timeout in `AssistantModel`.
    case assist
    /// Reads text looks (overlay layout, caption style, name tag style and,
    /// from a video, their animations) out of a reference image or clip.
    /// Prompt: `TextLookExtraction.prompt`.
    case overlay
    /// Generates a sticker or frame edit through Nano Banana. Prompt: `ImageGeneration.prompt`.
    case imageGeneration = "image_generation"
    /// Translates transcript or caption text. Prompts: `TranslationBatch`,
    /// `TranscriptTranslator`.
    case translate
    /// Translates what a dub says, a passage at a time, and checks it.
    /// Prompts: `DubPassages.prompt`, `DubClipPhrases.prompt`,
    /// `NanoPassageCheck.prompt`, `NanoDubWords.shortenPrompt` and `lengthenPrompt`.
    case dubTranslation = "dub_translation"

    // MARK: Podcast

    /// Groups a transcript into exchanges. Prompt: `PodcastAnalysisService`.
    case exchanges
    /// Scores exchanges as highlight candidates. Prompt:
    /// `PodcastHighlightFinder`; validated into `HighlightCandidate`.
    case highlights
    /// Likely transcript mishearings only. Prompt: `TranscriptProofreading.prompt`;
    /// JSON suggestions validated against the chunk and current rows by `TranscriptProofreading.parse`.
    case proofread
    /// Short titles for a transcript's topics, once per transcript. Prompt:
    /// `TopicNaming.prompt`; JSON titles by number, read by `TopicNaming.parse`.
    case topicNames = "topic_names"
    /// Chooses camera focus for saved podcast exchanges at render time. Prompt:
    /// `CameraFocusChooser.prompt`; JSON choices with a layout and reason per take.
    /// The same stable key also identifies older Apple Vision framing provenance.
    case framing
    /// Places B-roll cutaways inside a highlight. Prompt:
    /// `PodcastHighlightBRollPlanner`, called from
    /// `PodcastHighlightBRollPlacement`.
    case broll

    // MARK: Reel generation (the Wizard)

    /// Parses a free-text video request into `ParsedWizardRequest`.
    /// Prompt: `WizardEngine.parseRequestPrompt`.
    case parse
    /// Routes a Builder script request to the right handler. Prompt:
    /// `ScriptRequestRouter`.
    case route
    /// Plans the reel: which clips, in what order, with what overlays.
    /// Prompt: `WizardEngine.planPrompt`; JSON validated by
    /// `WizardEngine.validatePlan` into `WizardPlan`. Strongest model first.
    case wizard
    /// Judges the rendered reel from sampled frames. Prompt:
    /// `ReelCritic.prompt`; answers `ReelCritique`. Routed to a different
    /// model than `wizard` so the planner never grades its own work.
    case critique
    /// Writes the Instagram caption for a rendered reel. Prompt:
    /// `WizardEngine.captionPrompt`; also caption fixes in `AppStore`.
    case captions
    /// Proposes alternative openings (a different first clip or opening
    /// text) for a Builder timeline's hook comparison. Prompt:
    /// `HookVariantBuilder.prompt(document:scenes:)`; parsed by
    /// `HookVariantBuilder.parseAlternatives`.
    case hooks
    /// Missing person descriptions in one batch. Prompt: `TagTextWriter.prompt`.
    case tagText = "tag_text"
    /// The words of a loaded recipe's overlay, from the footage on screen.
    /// Prompt: `OverlayTextFill.prompt`; parsed by `OverlayTextFill.parse`.
    /// Not an AppJob: one short call bounded by a 30 s timeout.
    case overlayText = "overlay_text"
    /// Fill with AI on the Fixed Overlay rows (Full, Express, Nano): proposes
    /// the ticked fields (design, texts, timing, position) from the
    /// transcript, recipe and brand for the user to review. Prompt:
    /// `OverlayFormFill.prompt`; parsed by `OverlayFormFill.parse`. Not an
    /// AppJob: one call bounded by a 30 s timeout, cancelled when the panel closes.
    case overlayFill = "overlay_fill"
    /// Writes the outcome card (kicker, headline, subline) that closes an
    /// evidence-linked fight story. Prompt:
    /// `FightStoryBuilder.prompt(claimText:fightLabel:outcome:research:)`;
    /// parsed by `FightStoryBuilder.parseCard`.
    case storyCard = "story_card"
    /// Turns crawled fan chatter into the reel's story. Prompt:
    /// `FightResearchService`.
    case fightResearch = "fight_research"
    /// Web-backed person profile fields. Prompt: `PersonResearch.prompt(for:)`.
    case personResearch = "person_research"
    /// Legacy reels research. No live call site; kept so stored provenance
    /// and settings still resolve.
    case research

    // MARK: Learning and profile

    /// Distills text from evidence: house style from analyzed reels and
    /// lessons from reviews (`WizardEngine.distillHouseStyle`,
    /// `distillLessons`), performance lessons from Instagram insights
    /// (`PerformanceLessons.prompt` in `AppStore+AITools`).
    case distill
    /// General fight scoring rules from corrections. Prompt: FightCorrections.lessonsPrompt.
    case fightLessons = "fight_lessons"
    /// Breaks down sparring or fight footage for viewers: moments with
    /// overlay text, figures that name body parts and a spoken script.
    /// Prompt: `TechniqueAnalysis.prompt(window:fighters:hints:focus:)`;
    /// parsed by `TechniqueAnalysis.parse`. Needs images.
    case technique
    /// Judges candidate fight moments for a highlight reel from stills, the
    /// crowd and commentary signals. Prompt: `FightMoments.prompt`; parsed by
    /// `FightMoments.parse`. Needs images. See docs/Fight-Moments-Plan.md.
    case fightMoments = "fight_moments"
    /// Profile starter: writes a brand's founding rubric. Prompt:
    /// `ProfileStarter`.
    case onboard

    // MARK: Provenance-only tasks (not dispatched through `AIService.call`)

    /// Builder editing through an agent CLI. Runs via `BuilderAgentRun`.
    case builderAgent = "builder_agent"
    /// Apple speech transcription (`AIProvenance.appleSpeech`).
    case transcribe
    /// Apple speech analyzer runs recorded by `AIRunSettings`.
    case transcription

    /// Tasks the user can route in Settings (provider and model pickers).
    /// Order is the Settings order.
    static let configurable: [AITask] = [
        .analysis, .people, .exchanges, .highlights, .proofread, .topicNames, .framing, .broll, .wizard, .critique, .research, .fightResearch, .personResearch,
        .parse, .captions, .hooks, .tagText, .overlayText, .overlayFill, .storyCard, .distill, .fightLessons, .technique, .fightMoments, .overlay, .naming, .curate, .search, .soundbites, .moodPassages, .cover, .dedupe, .trim,
        .gap, .report, .assist, .onboard, .translate, .dubTranslation, .route,
    ]
    // `.imageGeneration` is not routable: it only runs through the Gemini CLI's
    // Nano Banana extension (`AIService.generateImage`).

    /// Human label from the catalog, falling back to the key.
    var label: String { AICatalog.taskLabels[rawValue] ?? rawValue }

    /// A cap on Claude's extended thinking for a task where waiting matters
    /// more than depth; nil keeps the CLI's default (or Fable's maximum).
    /// Soundbites: by default Haiku 4.5 thought 8–10k tokens on a 22-minute
    /// interview (75 s); 2,000 answers in about 16 s and still ranks and sizes
    /// its picks, which thinking off did not (measured 2026-12-17).
    var claudeThinkingBudget: Int? {
        switch self {
        case .soundbites: 2000
        default: nil
        }
    }
}
