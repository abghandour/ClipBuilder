import CoreGraphics
import Foundation

// MAP (3.7k lines). Top of file: WizardOptions, ParsedWizardRequest,
// WizardPromptHandoff, WizardPlanClip, WizardTextStyle, WizardPlan. Then the
// `WizardEngine` actor, by MARK section:
//   Editorial playbook        the built-in MMA editing rules injected into prompts
//   Request parsing           free text → ParsedWizardRequest (task .parse)
//   Planning phase            planPrompt / legacyPlanPrompt, validatePlan (JSON → WizardPlan),
//                             makePlan with one corrective re-plan; beat snapping at render time
//   Caption phase             captionPrompt (task .captions)
//   Run                       findMoments → proxy/content critique → best take → makeReel
//                             step 2 presentation critique annotates only; no re-planning
//   Run report                the .md written next to each rendered reel
//   House style / Lessons     distillation (task .distill)
//   Builder pre-fill          plan → TimelineDocument for the Builder (shared podcast cuts
//                             in Services/Wizard/WizardPodcastTimeline.swift)
//   Assembly                  accepted plan → finished reel(s), persisted with its take link;
//                             assembleLanguages makes one version per LanguageTarget
//                             (original first, one dub review for every language):
//                             prepareAssembly (the editable document and burn-ins, no encode)
//                             then renderPrepared; editorDocument (Open in Editor) stops after
//                             prepareAssembly. The document records caption, brand, content-box,
//                             camera and music choices so the Builder re-renders the same reel.
// Pure plan post-processing, podcast Q&A cuts and bounded transcript text live
// in Services/Wizard/WizardPlanRules.swift; the critic in Services/ReelCritic.swift; assembly at the end of this file.

nonisolated struct WizardOptions: Codable, Sendable {
    enum CodingKeys: String, CodingKey {
        case dubLanguage, dubLanguages, dubLanguagesFrom, manualBRoll, placedBRoll, lipSync, lipSyncOff, previewLanguage, dubRoomSound, dubContext, dubExpressive, reelSpeed
        case voiceOverBedLevel
        case removeFillerWords, drawnPauses, strikeHighlightStyle
        case strikeStats, strikeHighlights, strikeImpactFreeze, strikeSlowMotion, strikeFlash, strikeUnits, strikeSpeedCallouts, strikeGrapplingCard, strikeRoundCard
        case safeAreaOnly = "safe_area_only"
        case safeAreaPlatforms = "safe_area_platforms"
        case nameTags, nameTagContent, nameTagStyle, nameTagStyleID, nameTagPosition
        case speakerCaptionStyles, aiModels
        case captionPosition, speakerCaptionPositions, captionStyleID, nameTagsOnly, workflow, critiqueTargetScore, critiqueMaxVersions, musicTrack, overlayStyle, overlayAnimation, overlayPlacement
        case highlightFraming, interviewZoom, useBRoll, brollInstructions, highlightMaxSeconds, highlightMaxCount, sourceSceneSelection, sourceSceneIDs, sourceVideoPaths, sourcesRestricted, stackLevel, projectID, renderSettings, pacing, captionLanguage, muteSource, addCaptions, enableTextOverlays, useMusic, aiInstructions, useFightResearch, selectedRunIDs, favoritesOnly, tastePreset, sourcePeople, modelOverride, templateJSON, templateLabel, targetDurationSeconds, framingCamera, podcastFraming, screenCropLayouts, allowedTransitions, pinnedOverlayTemplate, pinnedOverlayText, formatPreset, critiqueLoop, includeWatermark, includeHeadline, includeOutro, includeIntroBumper, includeOutroBumper, includeMiddleBumper, musicFolder
        case fixedOverlayPosition
        case headlinePosition, watermarkPosition, nameTagPlacement
        case headlineOverlayTemplate, headlineStart, headlineDuration
        case framing
        case recipeID, recipeVersion
        case fixedOverlayEdits
        case fixedOverlayAvoidOverlap
        case avoidCaptions, avoidNameTags, avoidOverlays, avoidTitle, avoidStats, avoidToleranceSeconds
        case trimEdges, overlayTextLanguage
        case interviewZoomMoves
        case interviewCuts
        case interviewPunchIn
        case fixedOverlayTemplate, fixedOverlayStart, fixedOverlayDuration, fixedOverlayTexts, introBumperPath, outroBumperPath, watermarkOverlayTemplate, watermarkOpacity, transitionChoice, lookPreset, lookIntensity
    }
    /// Legacy controls remain readable; new snapshots carry only Framing.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(dubLanguage, forKey: .dubLanguage)
        try c.encodeIfPresent(dubLanguages, forKey: .dubLanguages)
        try c.encodeIfPresent(dubLanguagesFrom, forKey: .dubLanguagesFrom)
        try c.encodeIfPresent(lipSync, forKey: .lipSync)
        try c.encodeIfPresent(lipSyncOff, forKey: .lipSyncOff)
        try c.encodeIfPresent(dubRoomSound, forKey: .dubRoomSound)
        try c.encodeIfPresent(reelSpeed, forKey: .reelSpeed)
        try c.encodeIfPresent(dubContext, forKey: .dubContext)
        try c.encodeIfPresent(dubExpressive, forKey: .dubExpressive)
        try c.encodeIfPresent(manualBRoll, forKey: .manualBRoll)
        try c.encodeIfPresent(placedBRoll, forKey: .placedBRoll)
        try c.encodeIfPresent(previewLanguage, forKey: .previewLanguage)
        try c.encodeIfPresent(strikeStats, forKey: .strikeStats)
        try c.encodeIfPresent(drawnPauses, forKey: .drawnPauses)
        try c.encodeIfPresent(removeFillerWords, forKey: .removeFillerWords)
        try c.encodeIfPresent(strikeHighlightStyle, forKey: .strikeHighlightStyle)
        try c.encodeIfPresent(strikeHighlights, forKey: .strikeHighlights)
        try c.encodeIfPresent(strikeImpactFreeze, forKey: .strikeImpactFreeze)
        try c.encodeIfPresent(strikeSlowMotion, forKey: .strikeSlowMotion)
        try c.encodeIfPresent(strikeFlash, forKey: .strikeFlash)
        try c.encodeIfPresent(voiceOverBedLevel, forKey: .voiceOverBedLevel)
        try c.encodeIfPresent(strikeUnits, forKey: .strikeUnits)
        try c.encodeIfPresent(strikeSpeedCallouts, forKey: .strikeSpeedCallouts)
        try c.encodeIfPresent(strikeGrapplingCard, forKey: .strikeGrapplingCard)
        try c.encodeIfPresent(strikeRoundCard, forKey: .strikeRoundCard)
        try c.encodeIfPresent(safeAreaOnly, forKey: .safeAreaOnly)
        try c.encodeIfPresent(safeAreaPlatforms, forKey: .safeAreaPlatforms)
        try c.encodeIfPresent(nameTags, forKey: .nameTags)
        try c.encodeIfPresent(nameTagContent, forKey: .nameTagContent)
        try c.encodeIfPresent(nameTagStyle, forKey: .nameTagStyle)
        try c.encodeIfPresent(nameTagStyleID, forKey: .nameTagStyleID)
        try c.encodeIfPresent(nameTagPosition, forKey: .nameTagPosition)
        try c.encodeIfPresent(captionPosition, forKey: .captionPosition)
        try c.encodeIfPresent(speakerCaptionPositions, forKey: .speakerCaptionPositions)
        try c.encodeIfPresent(speakerCaptionStyles, forKey: .speakerCaptionStyles)
        try c.encodeIfPresent(aiModels, forKey: .aiModels)
        try c.encodeIfPresent(captionStyleID, forKey: .captionStyleID)
        try c.encodeIfPresent(nameTagsOnly, forKey: .nameTagsOnly)
        try c.encodeIfPresent(workflow, forKey: .workflow)
        try c.encodeIfPresent(critiqueTargetScore, forKey: .critiqueTargetScore)
        try c.encodeIfPresent(critiqueMaxVersions, forKey: .critiqueMaxVersions)
        try c.encodeIfPresent(musicTrack, forKey: .musicTrack)
        try c.encodeIfPresent(overlayStyle, forKey: .overlayStyle)
        try c.encodeIfPresent(overlayAnimation, forKey: .overlayAnimation)
        try c.encodeIfPresent(overlayPlacement, forKey: .overlayPlacement)
        try c.encodeIfPresent(useBRoll, forKey: .useBRoll)
        try c.encodeIfPresent(brollInstructions, forKey: .brollInstructions)
        try c.encodeIfPresent(highlightMaxSeconds, forKey: .highlightMaxSeconds)
        try c.encodeIfPresent(highlightMaxCount, forKey: .highlightMaxCount)
        try c.encodeIfPresent(sourceSceneSelection, forKey: .sourceSceneSelection)
        try c.encodeIfPresent(sourceSceneIDs, forKey: .sourceSceneIDs)
        try c.encodeIfPresent(sourceVideoPaths, forKey: .sourceVideoPaths)
        try c.encodeIfPresent(sourcesRestricted, forKey: .sourcesRestricted)
        try c.encodeIfPresent(stackLevel, forKey: .stackLevel)
        try c.encodeIfPresent(projectID, forKey: .projectID)
        try c.encodeIfPresent(renderSettings, forKey: .renderSettings)
        try c.encodeIfPresent(pacing, forKey: .pacing)
        try c.encodeIfPresent(captionLanguage, forKey: .captionLanguage)
        try c.encodeIfPresent(muteSource, forKey: .muteSource)
        try c.encodeIfPresent(addCaptions, forKey: .addCaptions)
        try c.encodeIfPresent(enableTextOverlays, forKey: .enableTextOverlays)
        try c.encodeIfPresent(useMusic, forKey: .useMusic)
        try c.encodeIfPresent(aiInstructions, forKey: .aiInstructions)
        try c.encodeIfPresent(useFightResearch, forKey: .useFightResearch)
        try c.encodeIfPresent(selectedRunIDs, forKey: .selectedRunIDs)
        try c.encodeIfPresent(favoritesOnly, forKey: .favoritesOnly)
        try c.encodeIfPresent(tastePreset, forKey: .tastePreset)
        try c.encodeIfPresent(sourcePeople, forKey: .sourcePeople)
        try c.encodeIfPresent(modelOverride, forKey: .modelOverride)
        try c.encodeIfPresent(templateJSON, forKey: .templateJSON)
        try c.encodeIfPresent(templateLabel, forKey: .templateLabel)
        try c.encodeIfPresent(targetDurationSeconds, forKey: .targetDurationSeconds)
        try c.encodeIfPresent(screenCropLayouts, forKey: .screenCropLayouts)
        try c.encodeIfPresent(allowedTransitions, forKey: .allowedTransitions)
        try c.encodeIfPresent(pinnedOverlayTemplate, forKey: .pinnedOverlayTemplate)
        try c.encodeIfPresent(pinnedOverlayText, forKey: .pinnedOverlayText)
        try c.encodeIfPresent(formatPreset, forKey: .formatPreset)
        try c.encodeIfPresent(critiqueLoop, forKey: .critiqueLoop)
        try c.encodeIfPresent(includeWatermark, forKey: .includeWatermark)
        try c.encodeIfPresent(includeHeadline, forKey: .includeHeadline)
        try c.encodeIfPresent(includeOutro, forKey: .includeOutro)
        try c.encodeIfPresent(includeIntroBumper, forKey: .includeIntroBumper)
        try c.encodeIfPresent(includeOutroBumper, forKey: .includeOutroBumper)
        try c.encodeIfPresent(includeMiddleBumper, forKey: .includeMiddleBumper)
        try c.encodeIfPresent(musicFolder, forKey: .musicFolder)
        try c.encodeIfPresent(fixedOverlayPosition, forKey: .fixedOverlayPosition)
        try c.encodeIfPresent(headlinePosition, forKey: .headlinePosition)
        try c.encodeIfPresent(headlineOverlayTemplate, forKey: .headlineOverlayTemplate)
        try c.encodeIfPresent(headlineStart, forKey: .headlineStart)
        try c.encodeIfPresent(headlineDuration, forKey: .headlineDuration)
        try c.encodeIfPresent(watermarkPosition, forKey: .watermarkPosition)
        try c.encodeIfPresent(nameTagPlacement, forKey: .nameTagPlacement)
        try c.encodeIfPresent(recipeID, forKey: .recipeID)
        try c.encodeIfPresent(recipeVersion, forKey: .recipeVersion)
        try c.encodeIfPresent(requestedFraming, forKey: .framing)
        try c.encodeIfPresent(fixedOverlayEdits, forKey: .fixedOverlayEdits)
        try c.encodeIfPresent(fixedOverlayAvoidOverlap, forKey: .fixedOverlayAvoidOverlap)
        try c.encodeIfPresent(avoidCaptions, forKey: .avoidCaptions)
        try c.encodeIfPresent(avoidNameTags, forKey: .avoidNameTags)
        try c.encodeIfPresent(avoidOverlays, forKey: .avoidOverlays)
        try c.encodeIfPresent(avoidTitle, forKey: .avoidTitle)
        try c.encodeIfPresent(avoidStats, forKey: .avoidStats)
        try c.encodeIfPresent(avoidToleranceSeconds, forKey: .avoidToleranceSeconds)
        try c.encodeIfPresent(trimEdges, forKey: .trimEdges)
        try c.encodeIfPresent(overlayTextLanguage, forKey: .overlayTextLanguage)
        try c.encodeIfPresent(fixedOverlayTemplate, forKey: .fixedOverlayTemplate)
        try c.encodeIfPresent(fixedOverlayStart, forKey: .fixedOverlayStart)
        try c.encodeIfPresent(fixedOverlayDuration, forKey: .fixedOverlayDuration)
        try c.encodeIfPresent(fixedOverlayTexts, forKey: .fixedOverlayTexts)
        try c.encodeIfPresent(introBumperPath, forKey: .introBumperPath)
        try c.encodeIfPresent(outroBumperPath, forKey: .outroBumperPath)
        try c.encodeIfPresent(watermarkOverlayTemplate, forKey: .watermarkOverlayTemplate)
        try c.encodeIfPresent(watermarkOpacity, forKey: .watermarkOpacity)
        try c.encodeIfPresent(transitionChoice, forKey: .transitionChoice)
        try c.encodeIfPresent(lookPreset, forKey: .lookPreset)
        try c.encodeIfPresent(lookIntensity, forKey: .lookIntensity)
    }


    var localHashtags = false
    var sourceSceneSelection = false
    var sourceSceneIDs: Set<Int64> = []
    var sourceVideoPaths: Set<String> = []
    var sourcesRestricted = false
    var stackLevel = "standard"

    /// Project that owns the run and every output it creates.
    var projectID: Int64?
    var renderSettings = RenderSettings()
    var pacing = EditPacing()
    var captionPosition: String?
    var speakerCaptionPositions: [String: String]?
    /// Caption style id per speaker slot ("speaker 1", …), like the positions;
    /// over the profile's per-person styles.
    var speakerCaptionStyles: [String: String]?
    /// The recipe's own AI model per task ("provider|model"), `AITaskRouting`.
    var aiModels: [String: String]?
    var captionStyleID: String?
    var captionLanguage: String?
    var dubLanguage: String?
    /// Every dub language Generate makes (docs/Talking-Head-Plan.md, phase 2):
    /// one render per language plus the original. Nil reads the single
    /// `dubLanguage`. Each language's render gets a copy with this nil and
    /// `dubLanguage` set (`LanguageTarget.options(for:)`).
    var dubLanguages: [String]?
    /// "project": the run dubs into its project's languages, resolved when
    /// Generate starts (`LanguageTarget.resolvingProjectDubs`); `dubLanguages`
    /// is then the snapshot older builds read. Nil is the fixed list.
    var dubLanguagesFrom: String?
    /// The dub languages this run asks for, cleaned and in order.
    var effectiveDubLanguages: [String] {
        LanguageTarget.cleaned(dubLanguages ?? [dubLanguage].compactMap { $0 })
    }
    /// Set on every language's copy when the run renders any dub, so the
    /// original skips filler cuts and pauses like its dubs. A dub's clips may
    /// still end later or earlier, on whole sentences (`DubClipExtension`). Not saved.
    var runIncludesDub = false
    /// This render is a dub, or a language version of a run with one.
    var dubbedRun: Bool {
        runIncludesDub || dubLanguage.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
            || !(dubLanguages.map(LanguageTarget.cleaned) ?? []).isEmpty
    }
    /// Re-time the speakers' mouths to the dub after the render (Sync Labs, paid); nil is off.
    var lipSync: Bool?
    /// Dubs made without it all the same, as `NanoLanguagePick` keys (Nano's
    /// switch for each language); nil is none.
    var lipSyncOff: [String]?
    /// The recording's room is heard under the dubs (`DubRoomSound`, free); nil is off.
    var dubRoomSound: Bool?
    /// The finished reel plays this much faster, dubs included (`ReelSpeed`); nil is normal speed.
    var reelSpeed: Double?
    /// Eleven v4 hears the lines around each one, and is given acting tags
    /// (`DubDelivery`); nil is off.
    var dubContext: Bool?
    var dubExpressive: Bool?
    /// Whether the dub into `language` is lip-synced.
    func lipSyncs(_ language: String?) -> Bool {
        guard lipSync == true, let language else { return false }
        return !(lipSyncOff ?? []).contains(NanoLanguagePick.key(.dub(language)))
    }
    /// Captions are in the language heard in this version (user rule
    /// 2026-12-15): a dub's language, or nil for the original, whose captions
    /// come from the spoken-language transcript. `captionLanguage` is stored
    /// for older settings only and never changes captions.
    var effectiveCaptionLanguage: String? {
        dubLanguage.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
    /// The captions a preview draws: the original reel's, in the language
    /// spoken in the video, never a dub's. Always nil.
    var previewCaptionLanguage: String? { previewLanguage }
    /// A still's captions in this dub language (Nano step 4 shows the first
    /// language picked); never read by a render.
    var previewLanguage: String?
    var workflow: WizardWorkflow?
    var resolvedWorkflow: WizardWorkflow { workflow ?? .automatic }
    var muteSource = false
    var addCaptions = false
    var enableTextOverlays = false
    var strikeStats: Bool?
    var drawnPauses: Bool?
    /// Remove proposed fillers and repeated words from kept footage; nil is off.
    var removeFillerWords: Bool?
    var strikeHighlightStyle: String?
    var strikeHighlights: Bool?
    var strikeImpactFreeze: Double?
    var strikeSlowMotion: String?
    var strikeFlash: Bool?
    /// Express voice over: mix the reel's recordings in, with the reel's own
    /// sound at this level (0...1) under them. Nil: no voice over.
    var voiceOverBedLevel: Double?
    var strikeUnits: String?
    var strikeSpeedCallouts: Bool?
    var strikeGrapplingCard: Bool?
    var strikeRoundCard: Bool?
    var nameTagsOnly: Bool?
    var nameTags: Bool?
    var nameTagContent: String?
    var nameTagStyle: String?
    var nameTagStyleID: String?
    var nameTagPosition: String?
    var safeAreaOnly: Bool?
    var safeAreaPlatforms: [SocialPlatform]?
    var useMusic = true
    /// Restrict render music to one library folder (root-relative,
    /// e.g. "Fights/Intros"; subfolders included). nil = the whole library.
    var musicFolder: String?
    /// Step 2 presentation choices; optional for older settings snapshots.
    var musicTrack: String?
    var overlayStyle: String?
    var overlayAnimation: String?
    var overlayPlacement: String?
    /// Where the fixed overlay design was dragged in the preview
    /// (`custom:x,y`, its bounding-box centre); nil keeps the design's own placement.
    var fixedOverlayPosition: String?
    /// Where a recipe placed the headline card and the logo (brand logo or
    /// template watermark): a `CustomPosition` string, the element's centre;
    /// nil keeps the historical corner.
    var headlinePosition: String?
    var watermarkPosition: String?
    /// The headline card drawn from a saved overlay design: its first
    /// replaceable text gets the headline, the second the brand name. nil
    /// keeps the built-in card. Start and length are seconds into the
    /// finished video; a nil length runs to the end.
    var headlineOverlayTemplate: String?
    var headlineStart: Double?
    var headlineDuration: Double?
    /// A recipe's own spot for every name tag (`CustomPosition`), ahead of
    /// each person's saved tag position; nil leaves placement to the people.
    var nameTagPlacement: String?
    /// The video recipe the run was made from, and its version: output
    /// provenance, counted by "Used for N reels". nil without a recipe.
    var recipeID: String?
    var recipeVersion: Int?
    var aiInstructions = ""
    /// Inject each in-play video's saved fight research (crawled fan
    /// reactions, run from the Analyze page) into planning and captions.
    /// On by default — the research is free story context when it exists.
    var useFightResearch = true
    /// Restrict scene selection to these analyze batches (empty = all).
    var selectedRunIDs: Set<Int64> = []
    /// Only pick from scenes the user or AI selected as favorites.
    var favoritesOnly = false
    /// Which taste steers the plan: nil = the profile's main taste rubric,
    /// "none" = no taste block, "cat:<key>" = that learned category's rubric.
    var tastePreset: String?
    /// Person keys the footage must feature: when set, only scenes tagged
    /// with at least one of these people are eligible (empty = everyone).
    /// Combines with the batch filter above.
    var sourcePeople: [String] = []
    var modelOverride: String?
    /// Structural analysis of a reference reel (ReelTemplate JSON) the plan
    /// should replicate, plus a human-readable label for logs.
    var templateJSON: String?
    var templateLabel: String?
    /// Hard duration the user asked for (e.g. "a 15s video") — overrides the
    /// research/template numbers instead of merely suggesting them.
    var targetDurationSeconds: Int?
    /// Screen-crop layouts may need a live camera because their aspect ratio
    /// differs from the scene's saved 9:16 framing. Ordinary clips always
    /// replay their saved scene path when one exists.
    var framingCamera = "balanced"
    /// Retained old control, read only by `Framing.legacy(from:)`; new runs set `framing`.
    var podcastFraming: PodcastFramingMode = .followSpeaker
    var highlightMaxSeconds: Double? = nil
    var highlightMaxCount: Int? = nil
    var highlightFraming: CropRecipe.Kind? = nil
    /// VIP focus pull-back, 0...1; nil keeps the tight default.
    var interviewZoom: Double? = nil
    /// VIP focus "Zoom in/out for focus"; nil or false pans toward the interviewer.
    var interviewZoomMoves: Bool? = nil
    var interviewCuts: Bool? = nil
    var interviewPunchIn: String? = nil
    var manualBRoll: Bool?
    /// The user placed every cutaway by hand (Nano): they render whatever
    /// `useBRoll` says, which stays off so no planner adds any of its own.
    var placedBRoll: Bool?
    var useBRoll = true
    var brollInstructions = ""
    /// Screen-crop layouts (by name) the planner may use to show several
    /// scenes at once, each area framed by its own tracking camera. Empty =
    /// the feature is off and "screen_crop"/"layout" in a plan are ignored.
    var screenCropLayouts: [String] = []
    /// Allowed render transitions; nil = any. "cut" is always
    /// allowed.
    var allowedTransitions: [String]? = nil

    /// What performs on the connected Instagram account (measured from its
    /// reels) — steers the planner's numbers, the caption's hashtags, and
    /// the critic's engagement forecast. Nil until report data exists.
    var accountBenchmarks: AccountBenchmarks? = nil

    // The AI Wizard form persists these in UserDefaults; the pipeline and
    // the form read them through the same helpers.
    static let useScreenCropsKey = WizardDefaults.useScreenCropsKey
    static let screenCropLayoutsKey = WizardDefaults.screenCropLayoutsKey
    static let limitTransitionsKey = WizardDefaults.limitTransitionsKey
    static let allowedTransitionsKey = WizardDefaults.allowedTransitionsKey

    /// Layouts the form allows: none when the toggle is off; every layout
    /// when it's on but nothing is picked.
    static func screenCropLayoutsFromDefaults() -> [String] {
        WizardDefaults.approvedScreenCropLayouts()
    }

    /// nil = any transition; otherwise the checked names (possibly empty =
    /// hard cuts only).
    static func allowedTransitionsFromDefaults() -> [String]? {
        WizardDefaults.allowedTransitions()
    }
    /// Overlay choices the user named explicitly. The template is forced onto
    /// every planned overlay; the text is guaranteed to appear on one clip.
    var pinnedOverlayTemplate: String?
    var pinnedOverlayText: String?
    /// Reel format recipe: generic types plus MMA-specific editorial recipes.
    var formatPreset = "custom"
    /// Step 1 iterates on content proxies. Step 2 only annotates presentation.
    var critiqueLoop = true
    var critiqueTargetScore: Int = 85
    var critiqueMaxVersions: Int = 3
    /// Brand-kit elements burned into the render (need profile assets).
    var includeWatermark = true
    var includeHeadline = true
    var includeOutro = true
    var includeIntroBumper = false
    var includeOutroBumper = false
    var includeMiddleBumper = false
    /// A saved overlay template laid over the finished video as one block
    /// (Express "Overlay"): starts at `fixedOverlayStart` seconds (0 when
    /// nil) and runs `fixedOverlayDuration` seconds, or to the end when nil.
    var fixedOverlayTemplate: String?
    var fixedOverlayStart: Double?
    var fixedOverlayDuration: Double?
    /// Replacement text for the template's AI-replaceable text items, in
    /// template order; an empty entry keeps the template's own text.
    var fixedOverlayTexts: [String]?
    /// Requested framing; nil migrates the retained old controls when a run is finalized.
    var framing: Framing?
    /// Hand placements of the design's components from the preview (text
    /// boxes and alignments, image positions and widths); nil keeps the design.
    var fixedOverlayEdits: OverlayEdits?
    /// Moves the design up or down clear of captions and other text on
    /// screen at the same time; nil leaves it where it was placed.
    var fixedOverlayAvoidOverlap: Bool?
    /// "Avoid collision and faces" per text element (docs/Text-Avoidance-Plan.md):
    /// the element moves just enough not to cover other text or a face. Nil
    /// is on: every recipe that does not say otherwise avoids.
    var avoidCaptions: Bool?
    var avoidNameTags: Bool?
    var avoidOverlays: Bool?
    var avoidTitle: Bool?
    var avoidStats: Bool?
    /// How long (continuous) text may cover other text or a face before it
    /// moves; nil is `TextAvoidanceOptions.defaultTolerance`.
    var avoidToleranceSeconds: Double?
    /// Talking Head: cut the silence before the first word and after the
    /// last (`TalkingHeadRange.trimmed`); nil leaves the clip whole.
    var trimEdges: Bool?
    /// The fixed overlay's words in a dub: "translate" or "original"; nil translates.
    var overlayTextLanguage: String?
    /// A saved overlay template used as the watermark instead of the brand
    /// logo (faded, no boxes or effects, over the whole video). Only applies
    /// when `includeWatermark` is on.
    var watermarkOverlayTemplate: String?
    /// Watermark strength 0...1; nil = the design's default (logo 0.85,
    /// overlay template 0.4).
    var watermarkOpacity: Double?
    /// Express: the effect at every cut between clips. "random" draws a
    /// different allowed effect at each cut; an effect name repeats it; nil
    /// keeps the planner's cadence (an accent every third boundary).
    var transitionChoice: String?
    /// Express: a Looks-library preset id graded into every clip's footage
    /// (captions, tags and overlays stay clean); nil or "none" = no look.
    var lookPreset: String?
    /// How strongly the look applies, 0.05...1; nil = full strength.
    var lookIntensity: Double?
    /// A chosen bumper (by file path) for the intro / outro slot; nil lets
    /// the planner pick any bumper that allows the placement.
    var introBumperPath: String?
    var outroBumperPath: String?

    mutating func readBumperDefaults(_ defaults: UserDefaults = .standard) {
        includeIntroBumper = defaults.bool(forKey: "wizard.bumperIntro")
        includeOutroBumper = defaults.bool(forKey: "wizard.bumperOutro")
        includeMiddleBumper = defaults.bool(forKey: "wizard.bumperMiddle")
    }
}

/// A plain-language request ("action-packed 15s, fight footage only, use the
/// Sample 1 overlay saying 'Porrada day!'") decomposed into wizard settings.
/// nil/empty fields mean the user didn't specify.
nonisolated struct ParsedWizardRequest: Sendable, Equatable {
    var targetDurationSeconds: Int?
    /// Restrict footage to scenes carrying at least one of these tags
    /// (validated against the profile's tag vocabulary).
    var contentTags: [String] = []
    /// Exact saved overlay-template name (validated against the store).
    var overlayTemplate: String?
    /// Exact text the user wants displayed on screen.
    var overlayText: String?
    var enableTextOverlays: Bool?
    var addCaptions: Bool?
    var useMusic: Bool?
    var highlightFraming: CropRecipe.Kind?
    var useBRoll: Bool?
    /// Exact music-library folder the user asked to pick a song from
    /// (validated against the folders that exist).
    var musicFolder: String?
    /// Everything that maps to no setting — fed to the planner as
    /// highest-priority instructions so no intent is lost.
    var residualInstructions = ""
}

/// A "Generate Video" request handed from the Analyze/Scenes/People screens
/// to the Wizard; `parsed` and `statusMessage` update in place while
/// analysis/parsing runs.
nonisolated struct WizardPromptHandoff: Sendable, Equatable {
    var description: String
    var videoIDs: Set<Int64>
    /// Exact analyze batches to draw from (Scenes/People hand-offs) — takes
    /// precedence over `videoIDs`, which resolves to each video's latest batch.
    var runIDs: Set<Int64> = []
    /// Source-people filter to apply in the Wizard (person keys).
    var personKeys: Set<String> = []
    /// Content tags the displayed scenes were filtered by — ride into the
    /// Wizard's instructions so only matching footage is used.
    var tags: [String] = []
    var parsed: ParsedWizardRequest?
    /// Non-nil while the request is still being prepared.
    var statusMessage: String?
    /// AI interpretation failed — the raw description rides as instructions.
    var parseFailed = false
    /// Idea entry proposes footage only; even an empty proposal must be reviewed.
    var proposesFootage = false
    var proposedSceneIDs: Set<Int64>?
}

nonisolated struct WizardPlanClip: Codable, Sendable {
    var sceneID: Int64
    var start: Double
    var end: Double
    var textOverlay: String?
    var overlayStyle: String?
    var overlayAnimation: String?
    var overlayKicker: String?
    var overlayAccent: String?
    /// Vertical overlay placement from the plan/reference template:
    /// "top" (default), "center", or "bottom".
    var overlayPlacement: String?
    /// "as_written" keeps the overlay text's casing (reference templates
    /// with sentence-case text); default uppercases.
    var overlayCase: String?
    /// The model's stated reason for this pick — kept through validation so
    /// reviews can be correlated with intent.
    var reason: String?
    /// Playback speed: 1 = normal, 0.5–0.75 = slow motion, 1.25–2 =
    /// speed-up. Screen time is (end - start) / speed.
    var speed: Double = 1
    /// Instantly replay this moment in slow motion right after it plays —
    /// expanded into a second slowed clip during validation.
    var replay: Bool = false
    /// Screen Crop reference ("Layout/Area") from the library: only that
    /// area of the frame shows for this clip (the footage is framed INTO
    /// the area by a tracking camera).
    var screenCrop: String? = nil
    /// A multi-scene block: this clip's scene fills `screenCrop`'s area and
    /// `areaClips` fill the layout's other areas, all for this clip's
    /// duration.
    var layout: String? = nil
    var areaClips: [WizardPlanAreaClip] = []
    /// Speaker introductions timed relative to the rendered clip.
    var speakerIntroductions: [TextOverlayItem] = []
    var leftSpeakerName: String? = nil
    var rightSpeakerName: String? = nil
    /// Manual Express cutaways on the source recording clock.
    var brollCuts: [BRollCut]? = nil
    var miniPickID: Int64? = nil
    /// Later piece of a filler cut: suppress another name tag at the join.
    var continuesPrevious: Bool? = nil
}

/// One extra scene inside a layout block, in the named area.
nonisolated struct WizardPlanAreaClip: Codable, Sendable {
    var area: String
    var sceneID: Int64
    var start: Double
    var end: Double
}

/// Hand-tuned text looks selected in step 2. The planner supplies words;
/// the renderer applies the same chosen style throughout the reel.
nonisolated enum WizardTextStyle: String, CaseIterable {
    case impact       // huge condensed type, black outline, hard shadow
    case highlight    // black outline + accent color on *starred* words
    case banner       // bold type on a solid full-width bar
    case minimal      // clean bold type with a soft shadow

    static let animations = ["fade", "slide_up", "pop", "word_reveal"]
    static let placements = ["top", "center", "bottom"]
    static let textCases = ["upper", "as_written"]

    /// Accept only #rgb/#rrggbb(aa)-style accents from the model.
    static func sanitizedAccent(_ accent: String?) -> String? {
        guard let accent = accent?.trimmingCharacters(in: .whitespacesAndNewlines),
              accent.hasPrefix("#"), (4...9).contains(accent.count),
              accent.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return accent
    }

    /// The overlay template for this style: auto-fit box placed per
    /// `placement` (upper third by default); the caller sets text/timing.
    /// `accent` (a #hex from a reference template) overrides the default
    /// yellow on kicker chips, starred words, and tag stripes; `textCase`
    /// "as_written" keeps the text's casing for sentence-case references.
    func overlayItem(text: String, kicker: String? = nil, accent: String? = nil,
                     placement: String? = nil, textCase: String? = nil) -> TextOverlayItem {
        var item = TextOverlayItem()
        item.text = textCase == "as_written" ? text : text.uppercased()
        item.xFrac = 0.5
        switch placement {
        case "center": item.yFrac = 0.5
        case "bottom": item.yFrac = 0.76
        default: item.yFrac = 0.2
        }
        item.wFrac = 0.82
        item.hFrac = 0.12
        item.boxOpacity = 0
        switch self {
        case .impact:
            item.design = "hero"
            item.fontfamily = "Anton"
            item.strokeColor = "black"
            item.strokeWidthEm = 0.05
            item.kicker = kicker
        case .highlight:
            item.design = "hero"
            item.fontfamily = "Anton"
            item.highlightColor = "#FFD400"
            item.strokeColor = "black"
            item.strokeWidthEm = 0.05
            item.kicker = kicker
        case .banner:
            item.design = "tag"
            item.fontfamily = "Archivo Black"
            item.hFrac = 0.06
        case .minimal:
            item.fontfamily = "Helvetica Neue"
            item.bold = true
            item.shadowOpacity = 0.45
        }
        if let accent = Self.sanitizedAccent(accent) {
            item.accentColor = accent
            if item.highlightColor != nil { item.highlightColor = accent }
        }
        return item
    }
}

/// Resolve a plan clip's style name to an overlay composition. A user
/// template (matched by name) applies its saved design: the AI's text goes
/// into every text marked dynamic, everything else — static texts, images,
/// per-item timing, transitions — renders verbatim, so `isTemplate` tells
/// callers to skip per-clip animation/kicker choices. Otherwise the built-in
/// WizardTextStyle renders as a single full-clip text (default impact).
nonisolated func wizardPlanOverlay(for clip: WizardPlanClip, text: String)
    -> (composition: OverlayComposition, isTemplate: Bool) {
    if clip.overlayStyle == "lower-third" {
        return (LowerThirdOverlay.composition(name: text,
                                              role: clip.overlayKicker ?? "Guest"), true)
    }
    if var composition = OverlayTemplateStore.composition(named: clip.overlayStyle) {
        for index in composition.texts.indices {
            composition.texts[index].uid = UUID()
            if composition.texts[index].isDynamic {
                composition.texts[index].text = text
            }
        }
        for index in composition.images.indices {
            composition.images[index].uid = UUID()
        }
        return (composition, true)
    }
    let style = WizardTextStyle(rawValue: clip.overlayStyle ?? "") ?? .impact
    let item = style.overlayItem(text: text, kicker: clip.overlayKicker,
                                 accent: clip.overlayAccent,
                                 placement: clip.overlayPlacement,
                                 textCase: clip.overlayCase)
    return (OverlayComposition(texts: [item]), false)
}

nonisolated struct WizardPlan: Codable, Sendable {
    /// Stable source identity for saved takes; old plans acquire it when their scenes still exist.
    var footage: [WizardFootageReference]?
    /// Applied source-time cuts, retained for captions when history renders this plan again.
    var appliedFillerSpans: [Int64: [ClosedRange<Double>]]?
    var targetDuration: Double
    var rationale: String
    var musicName: String?
    var musicVolume: Int
    var clips: [WizardPlanClip]
    var transitions: [String]
    /// Result headline for the full-video branded lower-third.
    var headline: String?
    /// Typographic intro-card title (compilation format).
    var introTitle: String?
    /// The planner's kebab-case name for the output file ("du-plessis-
    /// strickland-split-decision"); nil falls back to the headline/title.
    var fileName: String?
    /// Validated podcast camera focus; an explicit run option takes precedence.
    var framing: Framing.Subject? = nil
    /// Independent of the planner: retained so later renders credit the camera choice.
    var framingProvenance: AIProvenance? = nil
    /// The provider/model that wrote this plan (after any failover).
    var provenance: AIProvenance? = nil
    /// A dub's own clips by language (`NanoLanguagePick.key`), checked by the
    /// user in Nano: that version plays exactly these. A language not here
    /// plays `clips`, its ends moved to whole sentences.
    var languageClips: [String: [WizardPlanClip]]? = nil

    /// The clips the user checked for a version; nil when none were.
    func ownClips(_ target: LanguageTarget) -> [WizardPlanClip]? {
        target.isDub ? languageClips?[NanoLanguagePick.key(target)] : nil
    }

    /// This plan as `target` plays it.
    func version(_ target: LanguageTarget) -> WizardPlan {
        guard let own = ownClips(target) else { return self }
        var plan = self
        plan.clips = own
        plan.transitions = Array(transitions.prefix(max(0, own.count - 1)))
        return plan
    }

    /// A filesystem-safe slug: lowercase ASCII letters/digits joined by
    /// single hyphens, capped at 60 characters; nil when nothing survives.
    static func slug(_ text: String?) -> String? {
        guard let text else { return nil }
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
        var result = ""
        for character in folded {
            if character.isASCII, character.isLetter || character.isNumber {
                result.append(character)
            } else if result.last != "-" {
                result.append("-")
            }
        }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if result.count > 60 {
            result = String(result.prefix(60))
            if let cut = result.lastIndex(of: "-"), result.distance(from: cut, to: result.endIndex) < 12 {
                result = String(result[..<cut])
            }
        }
        return result.isEmpty ? nil : result
    }

    /// The name the rendered file gets: the planner's own, else one built
    /// from the headline or intro title, else "reel".
    var outputBaseName: String {
        fileName ?? Self.slug(headline) ?? Self.slug(introTitle) ?? "reel"
    }
}

/// Autonomous Reels generator — the Swift port of wizard.py: cached research
/// → AI plan → validation → linear assembly → AI caption.
actor WizardEngine {
    let ai: AIService
    private let render: RenderEngine

    typealias CaptionTranslation = @Sendable (Int64, [TranscriptRow], String, Database) async throws -> Int
    private let translateCaptions: CaptionTranslation?
    private let captionOnDevice: TranscriptTranslator.InstalledTranslation
    /// Every dub language of a run reviewed at once, with the overlay's translated words when new.
    typealias DubReviewer = @Sendable ([DubPreparation.Prepared], DubOverlayTexts?, Int64?, String) async throws -> DubReviewOutcome
    private let reviewDub: DubReviewer?
    private let strikeHighlightContext: @Sendable (Database) async -> WizardStrikeHighlightContext

    init(ai: AIService, render: RenderEngine, translateCaptions: CaptionTranslation? = nil,
         captionOnDevice: @escaping TranscriptTranslator.InstalledTranslation = TranscriptTranslator.translateInstalled,
         reviewDub: DubReviewer? = nil,
         strikeHighlightContext: @escaping @Sendable (Database) async -> WizardStrikeHighlightContext = { _ in .init() }) {
        self.strikeHighlightContext = strikeHighlightContext
        self.reviewDub = reviewDub
        self.translateCaptions = translateCaptions
        self.captionOnDevice = captionOnDevice
        self.ai = ai
        self.render = render
    }

    func findPodcastHighlights(options: WizardOptions, settings: PodcastSettings, database: Database,
                               profile: BrandProfile = BrandProfile(name: "Default"),
                               emit: @escaping @Sendable (String) -> Void, requestText: String = "",
                               interpretRequest: Bool = true,
                               avoidingRanges: [(videoID: Int64, start: Double, end: Double)] = [],
                               progress: @Sendable (String, Double) async -> Void = { _, _ in }) async throws -> PodcastHighlightReviewRequest {
        var options = options
        options.highlightMaxSeconds = PodcastSettings.clampHighlightSeconds(options.highlightMaxSeconds ?? settings.highlightMaxSeconds)
        // The form already shows explicit controls. Its brief is rules, not
        // another hidden settings override; command entry still parses text.
        if interpretRequest {
            options.highlightMaxCount = Self.podcastHighlightMaxCount(in: requestText) ?? options.highlightMaxCount
            let controls = WizardRequestParser.parse(requestText, tags: [], templates: []).request
            if let kind = controls.highlightFraming {
                // Keep the rest of the request (pull back, moves, fit); the
                // parsed shot becomes Speaker focus's shot.
                var framing = options.requestedFraming
                framing.subject = Framing.Subject.legacy(kind)
                framing.speakerShot = Framing.speakerShots.contains(kind) ? kind : nil
                options.framing = framing
            }
            options.useBRoll = controls.useBRoll ?? options.useBRoll
        }
        options.formatPreset = ReelRecipe.podcastHighlights.id
        options = options.neutralized(for: .podcastHighlights)
        let scenes = try await database.fetchScenes(projectID: options.projectID, scope: options.selectedRunIDs.isEmpty && !options.sourceSceneSelection ? .active : .history, includeExcluded: false)
            .filter { !$0.ignored }
        let videos = try await database.fetchVideos(projectID: options.projectID)
        var exchanges = scenes.filter { $0.tags.contains("podcast-exchange") }
        // A podcast recording's sources are recordings: neutralizing cleared
        // runs, people and scene picks, so only chosen recordings restrict.
        if options.sourcesRestricted, !options.sourceVideoPaths.isEmpty {
            exchanges = exchanges.filter { options.sourceVideoPaths.contains($0.videoPath) }
        }
        let ids = Set(exchanges.map(\.videoID))
        var eligible = videos.filter { ids.contains($0.id) }
        if interpretRequest, let fragment = Self.podcastRecordingFragment(in: requestText) {
            eligible = eligible.filter { $0.filename.localizedStandardContains(fragment) }
            guard !eligible.isEmpty else {
                throw AIError.unusableResponse("No analyzed podcast matches ‘\(fragment)’. Available recordings: "
                    + videos.filter { ids.contains($0.id) }.map(\.filename).sorted().joined(separator: ", "))
            }
        }
        guard eligible.count == 1, let video = eligible.first else {
            throw AIError.unusableResponse(eligible.isEmpty
                ? "Choose an analyzed podcast or interview with stored exchanges and a transcript."
                : "Choose a recording for highlights: \(eligible.map(\.filename).sorted().joined(separator: ", ")). Use ‘podcast highlights for <filename>’.")
        }
        exchanges = exchanges.filter { $0.videoID == video.id }
        let rows = try await database.fetchTranscripts(videoID: video.id)
        let segments = rows.filter { !$0.isTranslation }.map { row in
            TranscriptSegment(start: row.startTime, end: row.endTime, text: row.text,
                              words: row.wordsJSON?.data(using: .utf8).flatMap { try? JSONDecoder().decode([TranscriptWord].self, from: $0) })
        }
        guard !segments.isEmpty else { throw AIError.unusableResponse("This podcast needs a transcript before finding highlights.") }
        let turns = try await database.fetchSpeakerTurns(videoID: video.id)
        // Framing pairs feeds and turns from one transcription (FramingTranscription);
        // highlight speakers keep following the active transcription.
        let evidence = try await database.framingEvidence(videoID: video.id)
        let roster = try await database.fetchVideoPeople(videoID: video.id)
        let framingContext = FramingContext(video: evidence?.video ?? video, range: 0...video.duration,
            canvasAspect: options.renderSettings.aspectRatio, roster: roster, turns: evidence?.turns ?? turns,
            hasBRoll: options.requestsBRollBreaks && scenes.contains { $0.videoID != video.id })
        let explicitSubject = options.requestedFraming.subject
        // Candidates still carry a recipe kind; a layout request is the grid kind for them.
        let explicitRecipe: CropRecipe.Kind? = explicitSubject == .auto ? nil
            : explicitSubject == .layout ? .grid
            : FramingPlanner.resolve(framing: options.requestedFraming, context: framingContext).recipe?.kind
        let candidates = try await PodcastHighlightFinder.find(exchanges: exchanges.map {
            PodcastExchange(start: $0.startTime, end: $0.endTime,
                            title: $0.narrative?.components(separatedBy: " — ").first ?? "Podcast exchange",
                            summary: $0.narrative ?? "A complete question-and-answer exchange.",
                            score: $0.score ?? 0, speakerKeys: $0.tags.filter { $0.hasPrefix("person:") }.map { String($0.dropFirst(7)) })
        }, segments: segments, turns: turns, roster: roster, vipKeys: Set(roster.filter(\.isVIP).map(\.key)),
            maxSeconds: options.highlightMaxSeconds ?? settings.highlightMaxSeconds,
            threshold: settings.highlightThreshold, maxCount: options.highlightMaxCount, highlightFraming: explicitRecipe,
            excludedRanges: avoidingRanges.filter { $0.videoID == video.id }.map { (start: $0.start, end: $0.end) },
            instructions: requestText, ai: ai, model: options.modelOverride, log: emit, progress: progress)
        let people = try await database.fetchPeople()
        return PodcastHighlightReviewRequest(video: video, candidates: candidates, scenes: scenes,
                                             segments: segments, turns: turns, roster: roster, people: people, profile: profile, options: options,
                                             roles: AIRunCapture.current?.roles ?? [], highlightThreshold: settings.highlightThreshold)
    }

    nonisolated static let podcastCountPattern = #"(?i)\b(?:top\s+(\d+)|at\s+most\s+(\d+)\s+(?:highlights?|reels)|(\d+)\s+highlights\s+max)\b"#

    nonisolated static func podcastHighlightMaxCount(in request: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: podcastCountPattern),
              let match = regex.firstMatch(in: request, range: NSRange(request.startIndex..., in: request)) else { return nil }
        for index in 1..<match.numberOfRanges {
            if let range = Range(match.range(at: index), in: request), let count = Int(request[range]) { return count }
        }
        return nil
    }

    /// A filename fragment follows "for"; optional duration controls follow a comma or number.
    nonisolated static func podcastRecordingFragment(in request: String) -> String? {
        let request = request.replacingOccurrences(of: WizardRequestParser.cameraPattern, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: WizardRequestParser.noBRollPattern, with: "", options: [.regularExpression, .caseInsensitive])
        let pattern = #"(?i)\bfor\s+(.+?)(?=,|\s+(?:top\s+\d+|at\s+most\s+\d+|\d+\s+highlights\s+max)\b|\s+(?:under\s+)?\d+(?:\.\d+)?\s*(?:seconds?|secs?|s)\b|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: request, range: NSRange(request.startIndex..., in: request)),
              let range = Range(match.range(at: 1), in: request) else { return nil }
        let fragment = request[range].trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return fragment.isEmpty ? nil : fragment
    }

    /// Music library: ~/Documents/ClipBuilder/assets/music (per-user, shared
    /// across profiles — the app-tree equivalent of the repo's assets/music).
    static var musicDirectory: URL {
        AssetKind.music.rootURL
    }

    /// Recursive: the Music section lets users organize tracks into
    /// subfolders. Names are root-relative (extension dropped) so same-named
    /// tracks in different folders stay distinguishable.
    static func availableMusic() -> [(name: String, url: URL)] {
        AssetStore.allFiles(of: .music)
    }

    /// Music under one library folder (subfolders included); nil = all.
    static func availableMusic(inFolder folder: String?) -> [(name: String, url: URL)] {
        AssetStore.allFiles(of: .music, inFolder: folder)
    }

    /// Root-relative names of the music folders that hold at least one track.
    static func musicFolders() -> [String] {
        AssetStore.populatedFolderNames(of: .music)
    }

    /// Tracks grouped by their immediate folder for menus: the root group
    /// first (folder ""), then folders in name order. Track names keep their
    /// root-relative form so a choice round-trips to the catalog.
    static func musicByFolder() -> [(folder: String, tracks: [(name: String, url: URL)])] {
        let grouped = Dictionary(grouping: availableMusic()) { track -> String in
            track.name.split(separator: "/").dropLast().joined(separator: "/")
        }
        return grouped.keys
            .sorted { lhs, rhs in
                if lhs.isEmpty != rhs.isEmpty { return lhs.isEmpty }
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            }
            .map { (folder: $0, tracks: grouped[$0] ?? []) }
    }

    // MARK: - Editorial playbook

    /// Hand-selected combat-sports Reels playbook. This app is specialized for
    /// MMA/grappling content, so a hand-written, versioned playbook replaces
    /// the old AI "research" call: it is more reliable than re-asking a model
    /// for generic best practices, works offline, and never goes stale in a
    /// cache. Keys mirror the old research JSON so downstream plumbing
    /// (duration/cadence extraction, prompt injection) is unchanged.
    static let mmaPlaybook: [String: Any] = [
        "ideal_duration_range": ["min": 8, "max": 30],
        "optimal_duration": 18,
        "aspect_ratio": "9:16",
        "hook_strategy": "The first 1-2 seconds decide everything. Open on the single most violent or "
            + "surprising visual: the knockdown landing, the tap, a flying technique mid-air, or a raw "
            + "crowd/corner reaction. Payoff-first beats build-up-first — show the ending, then earn it.",
        "hook_types": ["finish-first (KO/tap lands in the first second, then rewind to the build-up)",
                       "reaction-first (crowd eruption or corner losing it, then the moment that caused it)",
                       "mid-action (drop the viewer inside an exchange already underway)",
                       "freeze-and-promise (paused frame + bold text promising the payoff)"],
        "pacing_cuts_per_minute": 24,
        "content_structure": ["hook (0-2s)", "context/build (2-40%)", "escalation", "payoff", "reaction/outro"],
        "music_strategy": "High-energy track that matches the action's rhythm; cuts land on beats. Keep "
            + "real fight audio audible under the music — crowd noise and glove impacts sell authenticity.",
        "transition_strategy": "Hard cuts as the backbone; one aggressive action transition (impact_shake, "
            + "zoom_punch, knife_slash) as an accent on the biggest strike; a slow crossfade only into a "
            + "slow-motion replay.",
        "engagement_tips": ["End within a beat of the payoff reaction — dead air after the finish kills replays",
                            "One slow-motion replay of the decisive moment earns saves",
                            "Name fighters in text — searchers and casuals both need it",
                            "Loop-friendly endings (cut just before the hook's moment recurs) lift watch time"],
        "avoid": ["Slow walkout/staredown intros", "More than one replay", "Overlays covering the action",
                  "Passing off training footage as a real fight", "Claiming results the outcomes don't confirm"],
        "opening_types": ["knockdown impact", "submission tap", "flying technique", "crowd eruption"],
        "closing_strategy": "Close on the reaction to the payoff — referee waving it off, corner storming in, "
            + "opponent's face — not on a fade-out. The last frame should make a viewer replay or share.",
    ]

    // MARK: - Request parsing

    /// Reuses scene search on an immutable project snapshot. No recipe or
    /// render settings are selected by this operation.
    func proposeFootage(description: String, scenes: [SceneRecord], people: [PersonRecord],
                        emit: @escaping @Sendable (String) -> Void) async throws -> [Int64] {
        let candidates = Array(scenes.filter { !$0.excluded && !$0.ignored }
            .sorted { $0.id > $1.id }.prefix(SceneFinder.maxCandidates))
        guard !candidates.isEmpty else { return [] }
        emit("Matching footage from \(candidates.count) scenes…")
        let response = try await ai.call(prompt: SceneFinder.prompt(query: description, scenes: candidates, people: people),
                                         task: .search, timeout: 120, log: emit)
        guard AIResponseParser.jsonObject(from: response.text)?["matches"] is [Any] else {
            throw AIError.unusableResponse("Footage search did not return a matches list.")
        }
        return SceneFinder.parse(response.text, validIDs: Set(candidates.map(\.id)))
    }

    private func parseRequestPrompt(description: String, templateNames: [String],
                                    tagVocabulary: [String], musicFolders: [String] = []) -> String {
        let templates = templateNames.isEmpty
            ? "None saved."
            : templateNames.map { "\"\($0)\"" }.joined(separator: ", ")
        let tags = tagVocabulary.isEmpty ? "None." : tagVocabulary.joined(separator: ", ")
        let folders = musicFolders.isEmpty
            ? "None."
            : musicFolders.map { "\"\($0)\"" }.joined(separator: ", ")
        return """
        You are configuring an AI video-generation wizard from a user's plain-language request.

        ## User request
        "\(description)"

        ## Saved overlay templates (the only templates that exist)
        \(templates)

        ## Content tag vocabulary (the only tags that exist)
        \(tags)

        ## Music library folders (the only folders that exist)
        \(folders)

        Return a JSON object with EXACTLY this structure:
        {
          "target_duration_seconds": <int, or null if the user gave no duration>,
          "content_tags": ["<tag from the vocabulary>", ...],
          "overlay_template": "<exact template name from the list, or null>",
          "overlay_text": "<exact text the user wants displayed on the video, or null>",
          "enable_text_overlays": <true|false|null>,
          "add_captions": <true|false|null>,
          "use_music": <true|false|null>,
          "music_folder": "<exact folder name from the list, or null>",
          "residual_instructions": "<every remaining creative requirement, imperative voice; \"\" if none>"
        }

        Rules:
        - null (or [] for content_tags) means the user did not specify it. Never guess or invent defaults.
        - "content_tags": when the user restricts WHAT footage to use (e.g. "fight footage only"), pick EVERY vocabulary tag matching that restriction. Empty when they don't restrict content.
        - "overlay_template": the user may refer to a template loosely (e.g. 'the text overlays "Sample 1"'). Match by meaning but return the EXACT listed name; null when nothing matches.
        - "overlay_text": text the user wants shown ON the video — often a quoted phrase they call a caption, title, or overlay (e.g. 'with the caption "Porrada day!"' → "Porrada day!"). Copy it verbatim; never invent text.
        - "add_captions" is ONLY for burned-in spoken-word transcript subtitles, not overlay text.
        - "music_folder": when the user asks for a song/track/music from a particular folder (e.g. "use a song from folder A", "music from Intros"), return the EXACT listed folder name that matches (nested folders are written "Parent/Child"; a bare child name is fine to match). Set "use_music" to true in that case. null when they name no folder or nothing matches.
        - "enable_text_overlays": true whenever the user asks for any on-screen text, overlay template, or overlay text.
        - "residual_instructions": everything not captured above (style, pacing, mood, hook ideas...). Do NOT repeat anything you already captured in a field.
        - Return ONLY the JSON object.
        """
    }

    /// Turn a free-text "generate a sample video" description into wizard
    /// settings. Template and tag answers are validated against what actually
    /// exists; anything else the model claims is dropped, not trusted.
    func parseRequest(description: String, profile: BrandProfile,
                      emit: @escaping @Sendable (String) -> Void, useLocal: Bool = false,
                      formatPreset: String = "custom") async throws -> ParsedWizardRequest {
        let templateNames = OverlayTemplateStore.list().map(\.name)
        let tagVocabulary = profile.effectiveTags.values.flatMap(\.self).sorted()
        let local = useLocal ? WizardRequestParser.parse(description, tags: tagVocabulary, templates: templateNames,
                                                        formatPreset: formatPreset) : nil
        if let local, local.confident {
            AIRunCapture.current?.append(.local(technique: "structured-request-parser"), prompt: description)
            emit("Wizard request answered by structured parsing")
            return local.request
        }
        emit(useLocal ? "Structured parsing unsure — asking the model" : "Wizard request — asking the model")
        let musicFolders = Self.musicFolders()
        let prompt = parseRequestPrompt(description: description,
                                        templateNames: templateNames,
                                        tagVocabulary: tagVocabulary,
                                        musicFolders: musicFolders)
        let response = try await ai.call(prompt: prompt, task: .parse, timeout: 120, log: emit)
        guard let object = AIResponseParser.jsonObject(from: response.text) else {
            throw AIError.emptyResponse("request parsing (unparseable JSON)")
        }

        var parsed = ParsedWizardRequest()
        if let duration = (object["target_duration_seconds"] as? NSNumber)?.intValue, duration > 0 {
            parsed.targetDurationSeconds = WizardDefaults.clampedCustomDuration(duration)
        }
        let knownTags = Set(tagVocabulary.map { $0.lowercased() })
        parsed.contentTags = (object["content_tags"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { knownTags.contains($0.lowercased()) }
        if let name = object["overlay_template"] as? String,
           let match = templateNames.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            parsed.overlayTemplate = match
        }
        let overlayText = (object["overlay_text"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        parsed.overlayText = overlayText?.isEmpty == false ? overlayText : nil
        parsed.enableTextOverlays = object["enable_text_overlays"] as? Bool
        if parsed.overlayTemplate != nil || parsed.overlayText != nil {
            parsed.enableTextOverlays = true
        }
        parsed.addCaptions = object["add_captions"] as? Bool
        parsed.useMusic = object["use_music"] as? Bool
        if let folder = object["music_folder"] as? String,
           let match = AssetStore.resolveFolderName(folder, of: .music) {
            parsed.musicFolder = match
            parsed.useMusic = true
        }
        parsed.residualInstructions = (object["residual_instructions"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if local != nil { AIRunCapture.current?.annotateLast(technique: "structured-request-parser") }
        if let local { return WizardRequestParser.merge(parsed, local: local.request) }
        let controls = WizardRequestParser.parse(description, tags: [], templates: []).request
        parsed.highlightFraming = controls.highlightFraming
        parsed.useBRoll = controls.useBRoll
        return parsed
    }

    // MARK: - Planning phase

    /// The tags the prompt's RULES key on must survive truncation — sort
    /// highlight/portrait-fit/person tags to the front before capping.
    private func prioritizedTags(_ tags: [String], limit: Int = 10) -> [String] {
        func priority(_ tag: String) -> Int {
            if tag == "highlight" || tag.hasPrefix("highlight:") { return 0 }
            if tag.hasPrefix("portrait-fit:") { return 1 }
            if tag.hasPrefix("person:") { return 2 }
            if tag == "low-quality" { return 3 }
            return 4
        }
        // Stable within each priority band so the analyzer's ordering holds.
        return Array(tags.enumerated()
            .sorted { (priority($0.element), $0.offset) < (priority($1.element), $1.offset) }
            .map(\.element)
            .prefix(limit))
    }

    private func sceneLine(_ scene: SceneRecord, type: VideoType? = nil,
                           note: String? = nil) -> String {
        var line = "#\(scene.id): \(scene.videoFilename) " +
            String(format: "[%.1f-%.1f] %.1fs", scene.startTime, scene.endTime, scene.duration) +
            (type.map { " (\($0.rawValue) video)" } ?? "") +
            " tags:\(prioritizedTags(scene.tags).joined(separator: ","))"
        if scene.wide { line += " WIDE" }
        if let score = scene.score {
            line += String(format: " score:%.1f/10", score)
        }
        if let excitement = scene.excitement, excitement >= 0.35 {
            line += " CROWD-POP"
        }
        if let average = scene.gradeAverage, scene.gradeCount > 0 {
            line += String(format: " grade:%.1f/5", average)
        }
        if scene.favorite { line += " ♥FAVORITE" }
        if let parent = scene.parentSceneID {
            line += " (action within sequence #\(parent))"
        }
        if let note { line += " " + note }
        if let narrative = scene.narrative, !narrative.isEmpty {
            line += "\n    story: " + String(narrative.prefix(220))
        }
        return line
    }

    /// Scenes are tag ranges, so one can sit entirely inside another from the
    /// same video. Spelled out per line because the model follows explicit
    /// pointers far more reliably than interval arithmetic over a long list.
    private func containmentNotes(_ scenes: [SceneRecord]) -> [Int64: String] {
        var notes: [Int64: String] = [:]
        for group in Dictionary(grouping: scenes, by: \.videoID).values {
            for scene in group {
                let contains = group.filter {
                    $0.id != scene.id && $0.startTime >= scene.startTime && $0.endTime <= scene.endTime
                }.map { "#\($0.id)" }
                let within = group.filter {
                    $0.id != scene.id && scene.startTime >= $0.startTime && scene.endTime <= $0.endTime
                }.map { "#\($0.id)" }
                var parts: [String] = []
                if !contains.isEmpty { parts.append("contains:" + contains.prefix(8).joined(separator: ",")) }
                if !within.isEmpty { parts.append("within:" + within.prefix(8).joined(separator: ",")) }
                if !parts.isEmpty { notes[scene.id] = parts.joined(separator: " ") }
            }
        }
        return notes
    }

    /// One review as prompt lines: whole-video verdict, dimension thumbs,
    /// then only the clips the user reacted to.
    private func reviewLines(_ summary: ReviewSummary) -> String {
        var verdictWord = summary.review.verdict > 0 ? "LIKED" : (summary.review.verdict < 0 ? "DISLIKED" : "MIXED")
        if summary.videoDeleted { verdictWord += " (user deleted this reel)" }
        var lines = ["- \(summary.videoFilename): \(verdictWord)"]
        let dimensions = summary.review.dimensions
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value > 0 ? "good" : "bad")" }
        if !dimensions.isEmpty { lines.append("  aspects — " + dimensions.joined(separator: ", ")) }
        for clip in summary.clips where clip.verdict != 0 {
            var line = "  clip \(clip.clipIndex + 1)"
            if let sceneID = clip.sceneID { line += " (scene #\(sceneID))" }
            line += clip.verdict > 0 ? ": good pick" : ": bad — \(clip.reasons.joined(separator: ", "))"
            // The planner's own reason for the pick — so a bad verdict
            // teaches WHICH intent misfired, not just which scene.
            if let reason = summary.clipReasons[clip.clipIndex] {
                line += " (planner's intent was: \"\(String(reason.prefix(140)))\")"
            }
            lines.append(line)
        }
        if !summary.review.note.isEmpty { lines.append("  note: \"\(summary.review.note)\"") }
        return lines.joined(separator: "\n")
    }

    /// Everything the user has taught the wizard, compact: distilled lessons,
    /// structured review signals, A/B choices, and the latest raw notes —
    /// instead of an unbounded dump of every feedback entry ever written.
    /// One approved reel's SHAPE (never its scenes): clip count, screen-time
    /// stats, and the hook's intent, from the stored plan clips.
    private func winnerLine(_ winner: WinningRecipeRecord) -> String {
        var parts = [String(format: "%.1fs", winner.duration)]
        if let data = winner.planClipsJSON?.data(using: .utf8),
           let clips = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
           !clips.isEmpty {
            let screenSeconds = clips.map { clip -> Double in
                let start = (clip["start"] as? NSNumber)?.doubleValue ?? 0
                let end = (clip["end"] as? NSNumber)?.doubleValue ?? 0
                let speed = (clip["speed"] as? NSNumber)?.doubleValue ?? 1
                return max(0, end - start) / max(0.1, speed)
            }
            parts.append("\(clips.count) clips")
            parts.append(String(format: "avg %.1fs/clip", screenSeconds.reduce(0, +) / Double(clips.count)))
            if let hook = clips.first, let reason = hook["reason"] as? String, !reason.isEmpty {
                parts.append("hook: \"\(String(reason.prefix(120)))\"")
            }
        }
        if let stats = winner.stats {
            parts.append(ReelPerformance.label(stats, duration: winner.duration))
        }
        var line = "- \(winner.filename): " + parts.joined(separator: " · ")
        if let rationale = winner.rationale, !rationale.isEmpty {
            line += "\n  strategy: \(String(rationale.prefix(300)))"
        }
        return line
    }

    private func trainingBlock(_ signals: TrainingSignals) -> String {
        var sections: [String] = []

        if !signals.winners.isEmpty {
            sections.append("### Reels This User APPROVED (your strongest signal — replicate the SHAPE and strategy, never the same scenes)\n"
                + signals.winners.map(winnerLine).joined(separator: "\n"))
        }

        let learned = signals.lessons.filter { !$0.pinned }
        if !learned.isEmpty {
            sections.append("### Learned Lessons (distilled from this user's past reviews — apply every one)\n"
                + learned.map { "- \($0.text)\($0.evidence.isEmpty ? "" : " [\($0.evidence)]")" }
                    .joined(separator: "\n"))
        }

        if !signals.reviews.isEmpty {
            sections.append("### Recent Review Signals (newest first)\n"
                + signals.reviews.map(reviewLines).joined(separator: "\n"))
        }

        if !signals.preferences.isEmpty {
            sections.append("### A/B Choices (the user compared variations — replicate what wins)\n"
                + signals.preferences.map(HookVariantBuilder.preferenceLine).joined(separator: "\n"))
        }

        if !signals.publishedPerformance.isEmpty {
            let ranked = signals.publishedPerformance.sorted {
                ReelPerformance.score($0.stats) > ReelPerformance.score($1.stats)
            }
            sections.append("### Published-Reel Performance (normalized by reach; replicate the strongest editorial patterns)\n"
                + ranked.map { record in
                    let rationale = record.rationale.map { " · strategy: \($0)" } ?? ""
                    return "- \(record.filename): \(ReelPerformance.label(record.stats, duration: record.duration))\(rationale)"
                }.joined(separator: "\n"))
        }

        let recentFeedback = signals.feedback.prefix(5)
        if !recentFeedback.isEmpty {
            sections.append("### Recent Feedback Notes\n"
                + recentFeedback.map { entry in
                    let file = entry.videoPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "?"
                    return "- \"\(entry.feedback)\" (on \(file))"
                }.joined(separator: "\n"))
        }

        guard !sections.isEmpty else {
            return "No training signals yet — this is the first generation."
        }
        return sections.joined(separator: "\n\n")
    }

    func planPrompt(profile: BrandProfile,
                            research: [String: Any],
                            scenes: [SceneRecord],
                            musicNames: [String],
                            signals: TrainingSignals,
                            people: [PersonRecord],
                            outcomes: [FightOutcome],
                            fightResearch: [FightResearchRecord] = [],
                            videoTypes: [Int64: VideoType] = [:],
                            topics: [TopicRange] = [],
                            cleanupCuts: [EditProposal] = [],
                            podcastTranscripts: [Int64: String] = [:],
                            editingInsights: EditingPerformanceInsights? = nil,
                            gaze: [Int64: GazeAvoidance.Source] = [:],
                            options: WizardOptions,
                            learnedContributors: [LearnedPreferences]? = nil,
                            localLearning: LearnedPreferences? = nil) -> String {
        let contributors = learnedContributors ?? LearnedLibrary(profile: profile.profileName).documents()
        let local = localLearning ?? (try? LearnedDocumentBuilder.build(profile: profile, lessons: signals.lessons,
            benchmarks: options.accountBenchmarks, now: .distantPast, readFrame: { _ in Data() }).document)
        let merged = local.map { LearnedCache.merged(profile: profile, local: $0, contributors: contributors) } ?? []
        // Preserve the existing local prompt byte for byte; shared context is
        // attributed separately, so AIRunCapture retains its exact origin.
        // The merge has already removed overridden single values and muted authors.
        let shared = LearnedMerge.contributorBlock(merged)
        var visibleSignals = signals
        visibleSignals.lessons.removeAll {
            profile.learnedSharing.dismissedLessons.contains($0.learnedID.isEmpty
                ? LearnedPreferences.stableID($0.text) : $0.learnedID)
        }
        var promptProfile = profile
        var promptOptions = options
        let hasContributors = merged.contains { !$0.local }
        if hasContributors || localLearning != nil, local != nil {
            // The four legacy blocks receive the local portion of the merged
            // document. Remote winners are emitted once, with their origins,
            // after the unchanged prompt. This also removes superseded lessons
            // and applies the shared budget before rendering either portion.
            let own = merged.filter(\.local)
            promptProfile.houseStyle = own.first { $0.item.field == "houseStyle" }?.item.text ?? ""
            promptProfile.learnedHookStyle = own.first { $0.item.field == "hookStyle" }?.item.text ?? ""
            promptProfile.learnedLayoutPreference = own.first { $0.item.field == "layout" }?.item.text ?? ""
            promptProfile.tasteRubric = own.first { $0.item.field == "rubric" }?.item.text ?? ""
            promptProfile.tasteCategories.removeAll { category in
                !own.contains { $0.item.field == "category" && $0.item.id == category.key }
            }
            visibleSignals.lessons = visibleSignals.lessons.compactMap { lesson in
                let id = lesson.learnedID.isEmpty ? LearnedPreferences.stableID(lesson.text) : lesson.learnedID
                guard let line = own.first(where: { $0.item.field == "lesson" && $0.item.id == id }) else { return nil }
                var copy = lesson
                copy.text = line.item.text
                return copy
            }
            if !own.contains(where: { $0.section == .benchmarks && $0.item.field == "summary" }) {
                promptOptions.accountBenchmarks = nil
            }
        }
        var benchmarkText: String?
        var localVocabulary = ""
        if localLearning != nil {
            let own = merged.filter(\.local)
            func attributed(_ field: String) -> String {
                own.filter { $0.item.field == field }.map(\.text).joined(separator: "\n")
            }
            promptProfile.houseStyle = attributed("houseStyle")
            promptProfile.learnedHookStyle = attributed("hookStyle")
            promptProfile.learnedLayoutPreference = attributed("layout")
            promptProfile.tasteRubric = attributed("rubric")
            for index in promptProfile.tasteCategories.indices {
                let key = promptProfile.tasteCategories[index].key
                if let line = own.first(where: { $0.item.field == "category" && $0.item.id == key }) {
                    promptProfile.tasteCategories[index].rubric = line.text
                }
            }
            visibleSignals.lessons = visibleSignals.lessons.map { lesson in
                var copy = lesson
                let id = lesson.learnedID.isEmpty ? LearnedPreferences.stableID(lesson.text) : lesson.learnedID
                if let line = own.first(where: { $0.item.field == "lesson" && $0.item.id == id }) {
                    copy.text = line.text
                    copy.evidence = "" // The attributed line already carries evidence.
                }
                return copy
            }
            benchmarkText = own.filter { $0.section == .benchmarks }.map(\.text).joined(separator: "\n")
            let vocabulary = own.filter { $0.section == .vocabulary }.map(\.text).joined(separator: "\n")
            if !vocabulary.isEmpty { localVocabulary = "\n\n## LEARNED VOCABULARY\n" + vocabulary }
        }
        return legacyPlanPrompt(profile: promptProfile, research: research, scenes: scenes, musicNames: musicNames,
            signals: visibleSignals, people: people, outcomes: outcomes, fightResearch: fightResearch,
            videoTypes: videoTypes, topics: topics, cleanupCuts: cleanupCuts,
            podcastTranscripts: podcastTranscripts, editingInsights: editingInsights, gaze: gaze,
            options: promptOptions, learnedBenchmarks: benchmarkText) + localVocabulary + shared
    }

    func legacyPlanPrompt(profile: BrandProfile,
                            research: [String: Any],
                            scenes: [SceneRecord],
                            musicNames: [String],
                            signals: TrainingSignals,
                            people: [PersonRecord],
                            outcomes: [FightOutcome],
                            fightResearch: [FightResearchRecord] = [],
                            videoTypes: [Int64: VideoType] = [:],
                            topics: [TopicRange] = [],
                            cleanupCuts: [EditProposal] = [],
                            podcastTranscripts: [Int64: String] = [:],
                            editingInsights: EditingPerformanceInsights? = nil,
                            gaze: [Int64: GazeAvoidance.Source] = [:],
                            options: WizardOptions, learnedBenchmarks: String? = nil) -> String {
        // Fight results the analyzer extracted — the ground truth behind
        // "headline" and recap storytelling.
        let namesByKey = Dictionary(uniqueKeysWithValues: people.map { ($0.key, $0.displayName) })
        var outcomesBlock = ""
        if !outcomes.isEmpty {
            let lines = outcomes.map { outcome in
                let winner = outcome.winnerKey.map { namesByKey[$0] ?? $0 } ?? "unknown winner"
                let loser = outcome.loserKey.map { namesByKey[$0] ?? $0 } ?? "unknown opponent"
                return "- \(winner) beat \(loser) by \(outcome.method.uppercased())"
                    + (outcome.event.map { " at \($0)" } ?? "")
            }.joined(separator: "\n")
            outcomesBlock = """

            ## FIGHT OUTCOMES (extracted from the footage — ground truth)
            \(lines)
            Base the "headline" and any result claims ONLY on these. Never invent a result.

            """
        }
        // Recipes: the same catalog entry feeds the Wizard's picker caption
        // and this format contract, so the two never drift apart.
        var presetBlock = ReelRecipe.promptBlock(for: options.formatPreset)
        if options.formatPreset == "podcast" {
            presetBlock += """
            - Return one clip per continuous stretch of the single chosen exchange, the first starting at the exchange's start. Return at most three clips, in source order, with cut transitions.
            - Keep the full question and at least one complete answer sentence even if they run longer than Length. Never return only the question.

            """
            presetBlock += "- You may return an optional top-level \"framing\" field choosing one camera focus raw value:\n"
            for subject in FramingMenu.allowed(type: .podcast) where subject != .auto {
                presetBlock += "  - \(subject.rawValue): \(subject.label(type: .podcast))\n"
            }
            if let target = options.targetDurationSeconds {
                presetBlock += "- Aim for \(target)s containing the full question and the answer's key point. You may jump from the answer's opening to its closing sentences to fit. Completeness takes priority over Length.\n"
            }
        }
        // Learned video types: "cat:<key>" injects that category's rubric as
        // the format contract.
        if options.formatPreset.hasPrefix("cat:") {
            let key = String(options.formatPreset.dropFirst(4))
            if let category = profile.tasteCategories.first(where: { $0.key == key }) {
                presetBlock = """

                ## VIDEO TYPE: \(category.label.uppercased()) (learned from the user's Instagram exemplars)
                This reel must be a \(category.label) video. What a keeper moment looks like for this type:
                \(category.rubric)
                STRONGLY prefer scenes tagged "highlight:\(category.key)" — they matched this type's rubric during analysis. Build the reel's arc from moments of this kind.

                """
            }
        }
        let domain = profile.effectiveDomain
        let brand = profile.brandName

        let range = research["ideal_duration_range"] as? [String: Any]
        var durationMin = (range?["min"] as? NSNumber)?.intValue ?? 15
        var durationMax = (range?["max"] as? NSNumber)?.intValue ?? 30
        var targetDuration = (research["optimal_duration"] as? NSNumber)?.intValue ?? 22
        var cutsPerMinute = (research["pacing_cuts_per_minute"] as? NSNumber)?.intValue ?? 20

        // A reference template overrides the research's generic numbers.
        let template = options.templateJSON.flatMap { AIResponseParser.jsonObject(from: $0) }
        if let template {
            if let duration = (template["duration"] as? NSNumber)?.doubleValue, duration > 0 {
                targetDuration = Int(duration.rounded())
                durationMin = min(durationMin, targetDuration - 3)
                durationMax = max(durationMax, targetDuration + 3)
            }
            if let cadence = (template["cuts_per_minute"] as? NSNumber)?.doubleValue, cadence > 0 {
                cutsPerMinute = Int(cadence.rounded())
            }
        }

        // The account's own measurements outrank the playbook's generic
        // numbers; a reference template and an explicit duration still win.
        var benchmarksBlock = ""
        if let benchmarks = options.accountBenchmarks {
            if template == nil, let min = benchmarks.durationSweetSpotMin, let max = benchmarks.durationSweetSpotMax,
               let target = benchmarks.durationTopMedian, min < max {
                targetDuration = target
                durationMin = min
                durationMax = max
            }
            if template == nil, let cuts = benchmarks.cutsPerMinuteTop, cuts > 0 {
                cutsPerMinute = cuts
            }
            benchmarksBlock = """


            ## THIS ACCOUNT'S BENCHMARKS (measured from its Instagram insights — outranks the generic playbook)
            \(benchmarks.plannerBlock())
            """
        }

        if let learnedBenchmarks {
            benchmarksBlock = learnedBenchmarks.isEmpty ? "" : "\n\n## THIS ACCOUNT'S BENCHMARKS (measured from its Instagram insights — outranks the generic playbook)\n" + learnedBenchmarks
        }

        // Explicit pacing wins over every learned, benchmark, or reference
        // value. Automatic keeps the existing precedence chain unchanged.
        let cadenceDirective: String
        if let cadenceRange = options.pacing.cadence.range, options.formatPreset != "podcast" {
            let average = options.pacing.cadence.averageSeconds ?? 3
            cutsPerMinute = Int((60 / average).rounded())
            cadenceDirective = """


            ## EXPLICIT CUT CADENCE (HARD CONSTRAINT)
            The user chose \(options.pacing.cadence.label.lowercased()) with a \(options.pacing.curve.label.lowercased()) pace curve. This overrides every benchmark, reference template, and learned pacing suggestion. Keep ordinary clip screen times within \(cadenceRange.lowerBound.formatted())–\(cadenceRange.upperBound.formatted()) seconds and shape them across the reel using that curve.
            """
        } else {
            cadenceDirective = ""
        }

        var durationDirective = ""
        if let requested = options.targetDurationSeconds, options.formatPreset != "podcast" {
            targetDuration = requested
            durationMin = max(3, requested - 2)
            durationMax = requested + 2
            durationDirective = "\n\n## REQUIRED DURATION (HARD CONSTRAINT)\nSelect approximately \(requested)s of footage. Set target_duration to that total."
        }

        if options.formatPreset == "podcast", let requested = options.targetDurationSeconds {
            targetDuration = requested
            durationMin = requested
            durationMax = requested
            durationDirective = "\n\n## PODCAST LENGTH\nAim for \(requested)s; keep a complete question and answer even when they exceed this target. Set target_duration to the actual total duration of the selected stretches."
        }

        let editorialResearch = research.filter { !["music_strategy", "transition_strategy"].contains($0.key) }
        let researchJSON = (try? JSONSerialization.data(withJSONObject: editorialResearch, options: [.prettyPrinted, .sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        var userInstructions = ""
        if !options.aiInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            userInstructions = """


            ## USER AI INSTRUCTIONS (HIGHEST PRIORITY — OVERRIDES ALL OTHER GUIDANCE BELOW)
            \(options.aiInstructions)
            These are hard requirements. Follow them even when they conflict with the research, feedback, or rules below.
            """
        }

        var pinnedRules = ""
        let pinned = signals.lessons.filter(\.pinned)
        if !pinned.isEmpty {
            pinnedRules = """


            ## PINNED STYLE RULES (HARD CONSTRAINTS — the user pinned these; NEVER violate them)
            \(pinned.map { "- \($0.text)" }.joined(separator: "\n"))
            """
        }

        var templateBlock = ""
        if let templateJSON = options.templateJSON, let template {
            let label = options.templateLabel.map { " (\($0))" } ?? ""
            // Turn the template's structure phases into an explicit slot
            // contract — the model fills slots instead of eyeballing JSON.
            var slotContract = ""
            if let phases = template["structure"] as? [[String: Any]], !phases.isEmpty {
                let slots = phases.enumerated().map { index, phase -> String in
                    let name = phase["phase"] as? String ?? "phase \(index + 1)"
                    let start = (phase["start"] as? NSNumber)?.doubleValue
                    let end = (phase["end"] as? NSNumber)?.doubleValue
                    let range = (start != nil && end != nil)
                        ? String(format: " %.1f–%.1fs", start!, end!) : ""
                    let description = phase["description"] as? String ?? ""
                    return "- Slot \(index + 1) \"\(name)\"\(range): \(description)"
                }.joined(separator: "\n")
                slotContract = """

                SLOT CONTRACT derived from the template's structure — fill EVERY slot, in order, keeping each slot's share of the total duration within ±30% of the reference:
                \(slots)
                """
            }
            templateBlock = """


            ## REFERENCE TEMPLATE (HIGH PRIORITY — replicate this reel's STRUCTURE)
            The user picked a high-performing reel\(label) as the model for this video. Its structural analysis:
            \(templateJSON)
            \(slotContract)
            Replicate the STRUCTURE, never the content: match its hook type and timing, cut rhythm, pacing curve, phase structure, text overlay usage, and overall duration using the scenes available below. When the template conflicts with the playbook or the key principles, the template wins (user AI instructions still outrank everything).
            """
        }

        // House style: what ALL the reels this user studies have in common —
        // always-on background taste; a specific reference template above
        // overrides it where they conflict.
        var houseStyleBlock = ""
        let houseStyle = profile.houseStyle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !houseStyle.isEmpty {
            houseStyleBlock = """


            ## HOUSE STYLE (distilled from every Instagram reel this user studied, weighted by performance)
            \(houseStyle)
            Follow this house style by default. A REFERENCE TEMPLATE (if present) outranks it; user AI instructions outrank both.
            """
        }
        if profile.useLearnedEditingDefaults {
            houseStyleBlock += """


            ## LEARNED DEFAULTS (measured from this profile's published results)
            Preferred hook: \(profile.learnedHookStyle.isEmpty ? "unspecified" : profile.learnedHookStyle)
            Preferred screen type: \(profile.learnedLayoutPreference.isEmpty ? "unspecified" : profile.learnedLayoutPreference)
            These are visible profile defaults learned from results. Explicit user choices still win.
            """
        }
        if let editingInsights {
            let athletes = editingInsights.athletes.prefix(3).map {
                "- \($0.name): \(Int($0.reach)) reach and \(Int($0.views)) views per appearance"
            }.joined(separator: "\n")
            houseStyleBlock += """


            ## EDITING PERFORMANCE SIGNALS (measured from linked published reels)
            Suggested hook: \(editingInsights.suggestedHook ?? "not enough data")
            Suggested screen type: \(editingInsights.suggestedLayout ?? "not enough data")
            Suggested cadence: \(editingInsights.suggestedCadence.map { "\($0.formatted(.number.precision(.fractionLength(1)))) cuts/min" } ?? "not enough data")
            Highest-return featured athletes:
            \(athletes.isEmpty ? "- not enough linked appearances" : athletes)
            Use these as evidence-based guidance. User instructions and explicit output/cadence choices still win.
            """
        }

        let pinnedOverlayDirective = options.pinnedOverlayText.map {
            "\n- USER REQUIREMENT: one overlay must display exactly this text, verbatim: \"\($0)\"."
        } ?? ""
        let textOverlayInstruction = """
        - Write short editorial text only where it helps explain a hook, payoff, name or CTA (2–6 words).
        - Each text_overlay is {"text": "...", "kicker": "<optional short context label>"} or null.
        - Choose the words now; the render step decides whether and how to display them.\(pinnedOverlayDirective)
        """

        // People roster: lets instructions reference detected people by name
        // ("only include scenes with George") and resolves them to scene tags.
        var subjectsBlock = ""
        if !people.isEmpty {
            subjectsBlock = """


            ## PEOPLE (detected across the footage; the user may reference them by name)
            \(people.map { person in
                let named = person.name.isEmpty ? "unnamed" : "\"\(person.name)\""
                return "- \(named): \(person.descriptor) — scenes featuring them are tagged \"\(person.tag)\""
            }.joined(separator: "\n"))
            When the user's instructions mention a person by name, resolve the name with these tags: "only include scenes with <name>" is a HARD FILTER — pick ONLY scenes carrying that person's tag. "Keep <name> in focus / centered" means prefer scenes tagged with them and frame every choice (crops, split-screens, overlay placement) around that person. Never substitute footage of a different person for a named subject.
            """
        }

        let notes = containmentNotes(scenes)
        let sceneList = scenes.map { scene in
            // Where the person looks away, for recordings whose gaze was measured.
            let away = scene.endTime > scene.startTime
                ? gaze[scene.videoID].flatMap { GazeAvoidance.sceneNote(range: scene.startTime...scene.endTime, source: $0) } : nil
            let sceneNotes = [notes[scene.id], away].compactMap { $0 }
            var line = sceneLine(scene, type: videoTypes[scene.videoID],
                                 note: sceneNotes.isEmpty ? nil : sceneNotes.joined(separator: " "))
            if options.formatPreset == "podcast", let transcript = podcastTranscripts[scene.id], !transcript.isEmpty {
                line += "\n    transcript (source seconds):\n" + transcript
            }
            return line
        }.joined(separator: "\n")
        let topicBlock: String
        if topics.isEmpty || options.formatPreset == "podcast" {
            topicBlock = ""
        } else {
            let lines = topics.map { topic in
                "- \(topic.title) | video \(topic.videoID) | "
                    + String(format: "%.1f–%.1fs", topic.startTime, topic.endTime)
                    + " | \(String(topic.summary.prefix(180)))"
            }.joined(separator: "\n")
            topicBlock = """

            ## PODCAST TOPICS (on-device transcript analysis; source-grounded)
            \(lines)
            For a podcast recipe, choose one range and use only Available Scenes from that same video which overlap its timestamps. Clip start/end values must remain inside the selected topic range.
            """
        }
        let cleanupBlock: String
        if cleanupCuts.isEmpty || options.formatPreset == "podcast" {
            cleanupBlock = ""
        } else {
            cleanupBlock = """

            ## ACCEPTED PODCAST CLEANUP CUTS (hard exclusions)
            \(cleanupCuts.map { cut in
                "- video \(cut.videoID ?? 0) | "
                    + String(format: "%.1f–%.1fs", cut.startTime, cut.endTime)
                    + " | \(cut.reason)"
            }.joined(separator: "\n"))
            Do not include these ranges in a podcast plan. Split a clip around them when needed.
            """
        }

        // Which taste steers this plan: the profile's main rubric by default,
        // a learned category's rubric when the user picked one, or none.
        // Skipped when the same category already rides in as the format
        // contract — its rubric would appear twice. A stale pick (category
        // since deleted) falls back to the profile's rubric.
        let profileTasteBlock = profile.tasteRubric.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : """
        ## Taste Rubric (distilled from reels this user picked as exemplars)
        A keeper moment looks like this — strongly prefer scenes matching these rules, especially for the hook. Scenes tagged "highlight" already matched them during analysis:
        \(profile.tasteRubric)

        """
        let tasteRubricBlock: String
        switch options.tastePreset {
        case "none":
            tasteRubricBlock = ""
        case let preset? where preset == options.formatPreset:
            tasteRubricBlock = ""
        case let preset? where preset.hasPrefix("cat:"):
            let key = String(preset.dropFirst(4))
            if let category = profile.tasteCategories.first(where: { $0.key == key }) {
                tasteRubricBlock = """
                ## Taste Rubric — \(category.label) (picked for this video)
                A keeper moment looks like this — strongly prefer scenes matching these rules, especially for the hook. Scenes tagged "highlight:\(category.key)" already matched them during analysis:
                \(category.rubric)

                """
            } else {
                tasteRubricBlock = profileTasteBlock
            }
        default:
            tasteRubricBlock = profileTasteBlock
        }

        // Saved fight research (crawled fan reactions, run from Analyze and
        // possibly edited by the user): the story the plan should tell.
        var buzzBlock = ""
        if !fightResearch.isEmpty {
            let blocks = fightResearch.compactMap { record -> String? in
                guard let data = try? JSONSerialization.data(withJSONObject: record.summary,
                                                             options: [.prettyPrinted, .sortedKeys]),
                      let json = String(data: data, encoding: .utf8) else { return nil }
                return "### \(record.fightLabel)\(record.event.isEmpty ? "" : " — \(record.event)")\n\(json)"
            }
            if !blocks.isEmpty {
                buzzBlock = """


                ## FIGHT RESEARCH (fan reactions crawled from the web, reviewed by the user)
                \(blocks.joined(separator: "\n\n"))
                Fans are already telling this fight's story — make the reel join that conversation:
                - Build the reel around "story.angle" and unfold it per "story.arc" (when several fights are in play, each clip follows ITS fight's research).
                - Open on the moment the research centers on; "story.hook_line" is a strong hook overlay candidate.
                - Feature the "talking_points" moments prominently — match them to scenes via tags, story lines, and outcomes.
                - Text overlays may riff on "story.overlay_lines" and the fan sentiment, ALWAYS paraphrased in the brand's voice — never verbatim comments, never usernames.
                - When this research conflicts with the generic guidance above, the research wins for narrative choices (structure, hook, overlay copy). Hard facts still come ONLY from FIGHT OUTCOMES below.
                """
            }
        }

        // The layouts the user allowed (Use custom crops): the planner can
        // show several scenes at once, one per area, or mask one clip to a
        // single area.
        let screenCropLayouts = options.screenCropLayouts
            .compactMap { ScreenCropStore.layout(named: $0) }
            .filter { !$0.areas.isEmpty }
        let screenCropBlock = screenCropLayouts.isEmpty ? "" : """
        ## Available Screen Crops (layouts)
        A layout splits the 9:16 frame into named areas; each area gets its OWN scene, and a tracking camera frames that scene's people inside the area (pan + zoom follow the fighters, so the area shape is filled with the action). Use a layout block when simultaneous footage tells the story better — two angles of the same exchange, a reaction next to the action, before/after, two fighters' walkouts side by side. 1-3 blocks per reel at most, at meaningful moments; never on every clip.
        \(screenCropLayouts.map { layout in
            "- layout \"\(layout.name)\" — areas: " + layout.areas.map {
                "\"\($0.name)\" (\($0.summary))"
            }.joined(separator: ", ")
        }.joined(separator: "\n"))
        To use one: on a clip set "layout" to the layout name, "screen_crop" to "<layout>/<area>" for the clip's own scene, and "areas" to one entry per REMAINING area of that layout — every area filled, all playing for this clip's duration (the area scenes are trimmed to it). A "screen_crop" without "layout" masks that single clip to one area (the rest of the frame is black) — use sparingly.

        """

        return """
        You are an expert combat-sports video editor creating an Instagram Reel for \(brand), a \(domain) channel. You know MMA and grappling: what a knockdown, a submission chain, a scramble, and a real crowd pop look like — and you edit like the best fight-highlight accounts. Your ONLY goal: MAXIMIZE ENGAGEMENT (views, likes, shares, saves).
        \(userInstructions)\(pinnedRules)\(durationDirective)\(templateBlock)\(houseStyleBlock)\(benchmarksBlock)\(cadenceDirective)

        ## MMA Reels Playbook (editorial baseline)
        \(researchJSON)\(buzzBlock)

        ## Available Scenes
        \(videoTypes.isEmpty ? "" : "Scenes are annotated with their source video's type (fight, training, interview, talking_head, podcast, screen, recap, other) — match the footage to the reel's intent: fight/recap footage for action reels, interview, talking_head and podcast footage for talking moments, and don't pass off training footage as a real fight.\n")\(sceneList)\(subjectsBlock)\(topicBlock)\(cleanupBlock)

        \(screenCropBlock)
        \(tasteRubricBlock)## Training Signals (CRITICAL — what this user has taught you)
        \(trainingBlock(signals))
        \(outcomesBlock)\(presetBlock)
        ## Instructions
        Create a video plan optimized for maximum Instagram Reel engagement.

        THE TRAINING SIGNALS ABOVE ARE YOUR MOST IMPORTANT INPUT — they are this user's accumulated judgments of your previous work. You MUST:
        - Apply every Learned Lesson; never repeat a mistake a review flagged
        - Never reuse a scene a clip review called a bad pick in a similar position; favor scenes marked good picks
        - In A/B choices, the CHOSEN approach won — build on winning strategies, avoid rejected ones
        - Amplify what reviews rated good; recent signals outrank older ones when they conflict
        - In your "rationale" field, explicitly mention which lessons and review signals shaped your decisions

        KEY PRINCIPLES:
        1. HOOK — First 1-2 seconds must grab attention (most explosive/dramatic moment)
        2. PACING — \(options.formatPreset == "podcast" ? "Keep continuous dialogue in sentence-complete stretches; at most three clips." : "Tight cuts, no dead time. Target ~\(cutsPerMinute) cuts per minute")
        3. ARC — Even a 20-second video needs rising action
        4. ENDING — Strong close that makes viewers replay or share
        5. DURATION — \(options.formatPreset == "podcast" ? "Keep the whole exchange unless Length requires trimming; full question and answer completeness wins over Length." : "Target \(targetDuration)s (within \(durationMin)-\(durationMax)s range)")

        \(options.formatPreset == "podcast" ? "For each clip, specify one continuous sentence-complete stretch of the chosen exchange; the first starts at the exchange's start, at most three, in order." : "For each clip, specify a sub-range within the scene. Keep clips tight (1.5-5s each).")
        Prefer scenes tagged "high-energy" or with action/impact tags from the available list.

        Output a JSON object with EXACTLY this structure:
        {
          "target_duration": <seconds>,
          "rationale": "<brief creative strategy explanation>",
          "headline": "<ALL-CAPS result headline for the branded lower-third, from FIGHT OUTCOMES (e.g. \"MILES JOHNS BEATS GIANNI VAZQUEZ\"), or null when no outcome applies>",
          "intro_title": "<3-6 word ALL-CAPS opening title card (compilation format only), or null>",
          "file_name": "<3-6 word lowercase kebab-case name for the output file saying what the reel IS — the fighters/people or event plus the story angle, e.g. \"du-plessis-strickland-split-decision\" or \"negao-pad-work-highlights\"; letters, digits and hyphens only, no extension>",
          "clips": [
            {
              "scene_id": <id>,
              "start": <start seconds>,
              "end": <end seconds>,
              "speed": <playback speed: 1.0 normal; 0.5-0.75 = slow motion for a big payoff moment; 1.25-2.0 = speed-up for a slow build-up, walkout, or grappling stretch worth keeping but not at full length. Use sparingly — at most 1-2 slowed and 1-2 sped-up clips, everything else 1.0>,
              "replay": <true to instantly replay this moment in slow motion right after it plays — reserve for the single best payoff (knockdown/finish); at most one replay per reel>,
              "screen_crop": <"Layout/Area" from Available Screen Crops when listed and it deliberately fits the clip, else null — most clips are null>,
              "layout": <a layout name from Available Screen Crops to show several scenes at once in this clip's slot, else null>,
              "areas": <when "layout" is set: [{"area": "<remaining area name>", "scene_id": <id>, "start": <seconds>, "end": <seconds>}, ...] covering every other area of the layout; else null>,
              "text_overlay": {"text": "<2-6 word line>", "kicker": "<optional short context label>"} or null,
              "reason": "<why this clip, why this position; say keep start when the opening matters most, or keep end when the ending contains the payoff>"
            }
          ]
        }

        RULES:
        - clip start/end must be within the scene's time range
        - Scenes from the same video OVERLAP in time (see the contains:/within: notes in the scene list). Every second of source footage may appear in the reel AT MOST ONCE: never pick two clips whose video time ranges overlap, even through different scene IDs. Overlapping clips get trimmed or dropped.
        - \(options.formatPreset == "podcast" ? "each clip contains complete sentences; keep the full question and the answer's key point, even when longer than Length" : "each clip duration should be 1.5-5 seconds")
        - total clip duration should approximate target_duration
        - only use scene IDs from the list above
        - "screen_crop" and "layout" must be null unless Available Screen Crops lists them; area names must belong to the chosen layout, and area scenes follow the same no-overlap rule as clips
        - WIDE scenes use their saved 9:16 framing when available; otherwise they are automatically cropped to fill the frame. Never plan around letterboxing.
        - Scenes with "score:X/10" were rated for ENTERTAINMENT (escalation → payoff, boosted by real crowd noise). STRONGLY prefer high-scoring scenes, put the highest-scoring payoff early as the hook, and use the "story:" lines to build a reel with an arc — setup, escalation, payoff — instead of disconnected action.
        - "grade:X/5" is the USER'S OWN vote on that scene: treat ≥4/5 as must-consider footage, and avoid ≤2.5/5 scenes unless nothing else covers a needed story beat.
        - "♥FAVORITE" scenes were selected by the user or AI Favorites — they love these moments. Strongly prefer them, especially for the hook and the payoff.
        - "CROWD-POP" marks scenes where the real crowd audibly erupted — prime hook and payoff material.
        - A scene marked "(action within sequence #N)" is one beat of that sequence. Pick EITHER the whole sequence OR its individual beats — never both, they cover the same footage.
        - A clip's screen time is (end - start) / speed; a replay adds another (end - start) / 0.5 on top. Account for both when hitting target_duration.
        - The finished reel is VERTICAL 9:16. WIDE scenes may carry a portrait-fit tag: "portrait-fit:good" means the people stand close enough together that the vertical crop holds them all; "portrait-fit:poor" means they are spread out and someone WILL be cut out of frame. STRONGLY prefer portrait-fit:good WIDE scenes; pick a portrait-fit:poor one only when nothing else covers the moment.
        - "text_overlay": editorial words only, or null when this clip needs none.
        \(textOverlayInstruction)
        - Return ONLY the JSON object
        """
    }


    /// Parse + validate the AI's plan per wizard.py rules: clamp clips to
    /// scene bounds, drop sub-0.5s clips, drop or trim clips that re-cover
    /// footage an earlier clip already uses. Presentation fields are ignored.
    func validatePlan(_ raw: [String: Any],
                      scenes: [Int64: SceneRecord],
                      musicNames: Set<String>,
                      options: WizardOptions,
                      podcastSentenceEnds: [Int64: [Double]] = [:],
                      podcastSpeakerTurns: [Int64: [SpeakerTurn]] = [:],
                      emit: @Sendable (String) -> Void = { _ in }) -> WizardPlan? {
        var clips: [WizardPlanClip] = []
        var usedRanges: [Int64: [(start: Double, end: Double)]] = [:]
        // Screen-crop layouts the user allowed, matched case-insensitively
        // and stored in their canonical spelling (nothing when the feature
        // is off, so stray plan fields are dropped).
        let allowedLayouts = Dictionary(
            options.screenCropLayouts.compactMap { ScreenCropStore.layout(named: $0) }
                .map { ($0.name.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first })
        let screenCropReferences = Dictionary(
            allowedLayouts.values.flatMap(\.references).map { ($0.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first })
        var clipObjects = raw["clips"] as? [[String: Any]] ?? []
        if options.formatPreset == "podcast" {
            let chosen = clipObjects.first {
                guard let id = ($0["scene_id"] as? NSNumber)?.int64Value,
                      let scene = scenes[id] else { return false }
                return scene.endTime - scene.startTime >= 0.5
            }
            if let chosen, let id = (chosen["scene_id"] as? NSNumber)?.int64Value, let scene = scenes[id] {
                let proposals = clipObjects.filter { ($0["scene_id"] as? NSNumber)?.int64Value == id }
                let ranges = proposals.compactMap { object -> ClosedRange<Double>? in
                    let start = (object["start"] as? NSNumber)?.doubleValue ?? scene.startTime
                    let end = (object["end"] as? NSNumber)?.doubleValue ?? scene.endTime
                    guard start.isFinite, end.isFinite, end > start else { return nil }
                    return start...end
                }
                let result = WizardPlanRules.podcastExchangeCuts(
                    scene: scene.startTime...scene.endTime, sentenceEnds: podcastSentenceEnds[id] ?? [],
                    turns: podcastSpeakerTurns[scene.videoID] ?? [], proposed: ranges,
                    targetSeconds: options.targetDurationSeconds)
                clipObjects = result.cuts.map { range in
                    var object = proposals.first {
                        let start = ($0["start"] as? NSNumber)?.doubleValue ?? scene.startTime
                        let end = ($0["end"] as? NSNumber)?.doubleValue ?? scene.endTime
                        return start < range.upperBound && end > range.lowerBound
                    } ?? chosen
                    object["start"] = range.lowerBound
                    object["end"] = range.upperBound
                    object.removeValue(forKey: "layout")
                    object.removeValue(forKey: "areas")
                    return object
                }
                if result.exceededTarget, let target = options.targetDurationSeconds {
                    let duration = result.cuts.reduce(0.0) { $0 + $1.upperBound - $1.lowerBound }
                    emit(String(format: "Podcast clip: kept the complete question and answer (%.1f s) although Length is %d s.", duration, target))
                }
            } else {
                clipObjects = []
            }
        }
        for clipObject in clipObjects {
            guard let sceneID = (clipObject["scene_id"] as? NSNumber)?.int64Value,
                  let scene = scenes[sceneID] else { continue }
            var start = max(scene.startTime, (clipObject["start"] as? NSNumber)?.doubleValue ?? scene.startTime)
            var end = min(scene.endTime, (clipObject["end"] as? NSNumber)?.doubleValue ?? scene.endTime)
            if end - start < 0.5 {
                start = scene.startTime
                end = min(scene.endTime, start + 3.0)
            }
            guard end - start >= 0.5 else { continue }
            // Scenes overlap (they're tag ranges), so two scene IDs can cover
            // the same footage — dedupe by absolute video time, not scene ID:
            // trim a clip that re-covers accepted footage to its unseen
            // remainder, drop it when too little survives.
            let used = usedRanges[scene.videoID] ?? []
            let overlap = used.reduce(0.0) { $0 + max(0, min(end, $1.end) - max(start, $1.start)) }
            if overlap > 0.5 {
                guard let gap = WizardPlanRules.longestFreeGap(start: start, end: end, used: used),
                      gap.end - gap.start >= 1.5 else { continue }
                (start, end) = gap
            }
            if options.formatPreset != "podcast" {
                start = start.rounded(toPlaces: 2)
                end = end.rounded(toPlaces: 2)
            }
            usedRanges[scene.videoID, default: []].append((start, end))
            // Keep editorial words from either the object or legacy bare-string response.
            let overlayObject = clipObject["text_overlay"] as? [String: Any]
            let overlayText = (overlayObject?["text"] as? String ?? clipObject["text_overlay"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let overlayKicker = (overlayObject?["kicker"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Clamp to the renderer's usable atempo band (0.5–2×), snapping
            // near-normal values to exactly 1.
            var speed = (clipObject["speed"] as? NSNumber)?.doubleValue ?? 1
            speed = abs(speed - 1) < 0.05 ? 1 : min(2, max(0.5, speed))
            let reason = (clipObject["reason"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var screenCrop = (clipObject["screen_crop"] as? String)
                .flatMap { screenCropReferences[$0.trimmingCharacters(in: .whitespaces).lowercased()] }
            // Layout block: the clip's own scene takes `screen_crop`'s area
            // (or the layout's first), the "areas" entries fill the rest.
            var layoutName: String?
            var areaClips: [WizardPlanAreaClip] = []
            if let rawLayout = clipObject["layout"] as? String,
               let layout = allowedLayouts[rawLayout.trimmingCharacters(in: .whitespaces).lowercased()] {
                let prefix = layout.name.lowercased() + "/"
                let ownCrop = screenCrop
                if screenCrop?.lowercased().hasPrefix(prefix) != true { screenCrop = layout.references.first }
                var usedAreas = Set<String>()
                if let own = screenCrop { usedAreas.insert(String(own.dropFirst(prefix.count)).lowercased()) }
                for raw in clipObject["areas"] as? [[String: Any]] ?? [] {
                    guard let areaName = (raw["area"] as? String)?.trimmingCharacters(in: .whitespaces),
                          let areaDef = layout.areas.first(where: { $0.name.caseInsensitiveCompare(areaName) == .orderedSame }),
                          !usedAreas.contains(areaDef.name.lowercased()),
                          let areaSceneID = (raw["scene_id"] as? NSNumber)?.int64Value,
                          let areaScene = scenes[areaSceneID] else { continue }
                    var areaStart = max(areaScene.startTime,
                                        (raw["start"] as? NSNumber)?.doubleValue ?? areaScene.startTime)
                    var areaEnd = min(areaScene.endTime,
                                      (raw["end"] as? NSNumber)?.doubleValue ?? areaScene.endTime)
                    if areaEnd - areaStart < 0.5 {
                        areaStart = areaScene.startTime
                        areaEnd = min(areaScene.endTime, areaStart + (end - start))
                    }
                    guard areaEnd - areaStart >= 0.5 else { continue }
                    // Same footage-once rule as the main clips.
                    let areaUsed = usedRanges[areaScene.videoID] ?? []
                    let areaOverlap = areaUsed.reduce(0.0) { $0 + max(0, min(areaEnd, $1.end) - max(areaStart, $1.start)) }
                    guard areaOverlap <= 0.5 else { continue }
                    usedRanges[areaScene.videoID, default: []].append((areaStart, areaEnd))
                    usedAreas.insert(areaDef.name.lowercased())
                    areaClips.append(WizardPlanAreaClip(area: areaDef.name, sceneID: areaSceneID,
                                                        start: areaStart.rounded(toPlaces: 2),
                                                        end: areaEnd.rounded(toPlaces: 2)))
                }
                layoutName = areaClips.isEmpty ? nil : layout.name
                // A layout with no usable areas falls back to a plain clip; it
                // must not keep the layout's half-frame area as its crop,
                // whether this pass chose it or the model named it.
                if areaClips.isEmpty {
                    screenCrop = ownCrop?.lowercased().hasPrefix(prefix) == true ? nil : ownCrop
                }
            }
            clips.append(WizardPlanClip(sceneID: sceneID,
                                        start: start,
                                        end: end,
                                        textOverlay: overlayText?.isEmpty == false ? overlayText : nil,
                                        overlayKicker: overlayKicker,
                                        reason: reason?.isEmpty == false ? reason : nil,
                                        speed: options.formatPreset == "podcast" ? 1 : speed,
                                        replay: options.formatPreset == "podcast" ? false : (clipObject["replay"] as? Bool ?? false),
                                        screenCrop: options.formatPreset == "podcast" ? nil : screenCrop,
                                        layout: options.formatPreset == "podcast" ? nil : layoutName,
                                        areaClips: options.formatPreset == "podcast" ? [] : areaClips))
        }
        guard !clips.isEmpty else { return nil }

        // Replay directives expand into a second, slowed pass of the same
        // moment — done after the overlap dedupe so the intentional
        // repetition isn't trimmed away. One replay per reel.
        var expanded: [WizardPlanClip] = []
        var replayUsed = false
        for var clip in clips {
            // Only the first replay expands; later ones become plain clips so
            // pacing, beat sync and filler cuts do not treat them as pairs.
            if clip.replay, replayUsed { clip.replay = false }
            expanded.append(clip)
            if clip.replay, !replayUsed {
                replayUsed = true
                var slow = clip
                slow.replay = false
                slow.speed = 0.5
                slow.textOverlay = nil
                slow.overlayKicker = nil
                slow.reason = nil
                expanded.append(slow)
            }
        }
        clips = expanded

        let needed = max(0, clips.count - 1)
        let transitions = Array(repeating: "cut", count: needed)

        func cleanLine(_ value: Any?, maxWords: Int) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return text.split(separator: " ").prefix(maxWords).joined(separator: " ")
        }
        let duration = options.formatPreset == "podcast"
            ? clips.reduce(0.0) { $0 + $1.end - $1.start }
            : (raw["target_duration"] as? NSNumber)?.doubleValue ?? 22
        return WizardPlan(targetDuration: duration,
                          rationale: raw["rationale"] as? String ?? "",
                          musicName: nil,
                          musicVolume: 3,
                          clips: clips,
                          transitions: transitions,
                          headline: cleanLine(raw["headline"], maxWords: 8),
                          introTitle: cleanLine(raw["intro_title"], maxWords: 7),
                          fileName: WizardPlan.slug(raw["file_name"] as? String),
                          framing: options.formatPreset == "podcast"
                            ? (Framing.Subject(rawValue: raw["framing"] as? String ?? "").flatMap { FramingMenu.allowed(type: .podcast).contains($0) && $0 != .auto ? $0 : nil } ?? .speakerFocus) : nil)
    }

    // MARK: - Caption phase

    /// Flag emoji per caption language, for the channel's bilingual format.
    private static let languageFlags: [String: String] = [
        "en": "🇺🇸", "pt": "🇧🇷", "es": "🇪🇸", "fr": "🇫🇷", "de": "🇩🇪",
        "it": "🇮🇹", "ja": "🇯🇵", "ko": "🇰🇷", "ru": "🇷🇺", "ar": "🇸🇦",
    ]

    /// Fan-narrative lines for the caption prompt, from the saved fight
    /// research: the caption should ride the conversation fans are having.
    private func captionResearchLines(_ research: [FightResearchRecord]) -> String {
        let lines = research.compactMap { record -> String? in
            let summary = record.summary
            let story = summary["story"] as? [String: Any]
            let angle = story?["angle"] as? String ?? ""
            let sentiment = summary["sentiment"] as? String ?? ""
            guard !angle.isEmpty || !sentiment.isEmpty else { return nil }
            return "- Fan buzz on \(record.fightLabel): \(sentiment) Story angle: \(angle) — write the caption to join that conversation (paraphrase, no usernames)."
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    func captionPrompt(profile: BrandProfile, plan: WizardPlan,
                               duration: Double, tags: [String],
                               fightResearch: [FightResearchRecord] = [],
                               captionStyleReference: String? = nil,
                               benchmarks: AccountBenchmarks? = nil, localHashtags: Bool = false, people: [PersonRecord] = []) -> String {
        let handle = profile.socials["instagram"]?.handle ?? ""
        let domain = profile.effectiveDomain
        let languages = profile.captionLanguages.isEmpty ? ["en"] : profile.captionLanguages
        let languageRule: String
        if languages.count > 1 {
            let spec = languages.map { code in
                "\(Self.languageFlags[String(code.lowercased().split(separator: "-").first ?? "")] ?? "") \(code)"
            }.joined(separator: ", then ")
            languageRule = "- Write the SAME caption in each of these languages, in this order: \(spec). Start each language block with its flag emoji, separate blocks with a blank line, and put the hashtags ONCE at the very end."
        } else {
            languageRule = "- Format: caption text first, then hashtags on a new line"
        }
        return """
        You are a social media expert for a \(domain) Instagram channel called \(profile.brandName) (\(handle)).

        Generate an Instagram Reel caption + hashtags for a video with these details:
        - Duration: \(String(format: "%.0f", duration))s
        - Creative strategy: \(plan.rationale)
        \(plan.headline.map { "- Result headline shown on the video: \($0) — the caption must tell this result accurately.\n" } ?? "")- Tags/content: \(tags.joined(separator: ", "))
        - Music: \(plan.musicName ?? "none")
        \(captionResearchLines(fightResearch))\(captionStyleReference.map { "- Caption style of the reel the user picked as reference — match its voice and structure: \($0)\n" } ?? "")\(benchmarks?.captionBlock() ?? "")
        Requirements:
        - Caption should be 1-3 punchy lines that drive engagement (likes, comments, saves, shares)
        - Include a hook or question to encourage comments
        \(localHashtags
            ? "- Use these hashtags and add at most three more: " + HashtagCandidates.make(pins: profile.hashtags, tags: tags.filter { !$0.hasPrefix("person:") }, people: people.filter { tags.contains($0.tag) }.map(\.name), limit: 7).joined(separator: " ")
            : "- Add 5-10 relevant hashtags (mix of broad \(domain) hashtags + niche + trending); when measured hashtags are listed above, lead with the ones that fit this reel")
        \(languageRule)
        - Keep it authentic to \(domain) culture
        - Do NOT use emojis excessively (max 2-3 per language block)

        Return ONLY the caption text + hashtags, nothing else.
        """
    }

    // MARK: - Run

    /// Full wizard run. Emits progress lines (same formats as wizard.py's
    /// SSE stream, ending with "DONE:ok"/"DONE:error").
    func run(options: WizardOptions,
             profile: BrandProfile,
             database: Database,
             languages: [LanguageTarget]? = nil,
             emit: @escaping @Sendable (String) -> Void) async {
        let options = options.neutralized(for: ReelRecipe.recipe(id: options.formatPreset) ?? .custom)
        await AIRunCapture.context.withValue(AIRunCapture.current ?? AIRunCapture()) {
        await RenderContext.$settings.withValue(options.renderSettings) {
            do {
                try await runAutomatic(options: options, profile: profile, database: database,
                                       languages: languages, emit: emit)
                emit("DONE:ok")
            } catch is CancellationError {
                emit("Cancelled.")
                emit("DONE:error")
            } catch {
                emit("Error: \(error.userMessage)")
                emit("DONE:error")
            }
        }
        }
    }

    /// Everything the user has taught the wizard, loaded once per run.
    struct TrainingSignals: Sendable {
        var lessons: [WizardLesson] = []
        var reviews: [ReviewSummary] = []
        var preferences: [PreferenceRecord] = []
        var feedback: [FeedbackRecord] = []
        var publishedPerformance: [GeneratedPerformanceRecord] = []
        /// Thumbs-up reels with their plan shapes — positive exemplars.
        var winners: [WinningRecipeRecord] = []
    }

    /// Everything the planning phase needs, loaded once per run.
    private struct PlanningInputs {
        var localLearning: LearnedPreferences? = nil
        var vipNames: [String] = []
        var research: [String: Any]
        var scenes: [SceneRecord]
        var sceneMap: [Int64: SceneRecord]
        var music: [(name: String, url: URL)]
        var signals: TrainingSignals
        /// The People registry — so instructions can reference detected
        /// people by name.
        var people: [PersonRecord] = []
        /// Fight results the analyzer extracted, for headline composition.
        var outcomes: [FightOutcome] = []
        /// Saved fight research for the videos in play (empty = off/none).
        var fightResearch: [FightResearchRecord] = []
        /// Source-video types, so scene lines can say what footage they
        /// come from (fight vs training vs interview…).
        var videoTypes: [Int64: VideoType] = [:]
        /// Transcript-derived ranges available to the podcast short-form recipe.
        var topics: [TopicRange] = []
        /// User-accepted dead-air/filler removals for podcast planning.
        var cleanupCuts: [EditProposal] = []
        /// Word-safe sentence ends for trimming an overlong Q&A scene.
        var podcastSentenceEnds: [Int64: [Double]] = [:]
        var podcastSpeakerTurns: [Int64: [SpeakerTurn]] = [:]
        var podcastTranscripts: [Int64: String] = [:]
        /// Trait/Instagram correlations used for hook, layout, cadence, and subject choices.
        var editingInsights: EditingPerformanceInsights?
        /// Stored gaze measurements of the recordings in play, by video.
        var gaze: [Int64: GazeAvoidance.Source] = [:]
    }

    /// Rank the candidate pool (entertainment score, crowd excitement,
    /// highlight tags, and the user's grades/favorites) and keep
    /// only enough footage to plan from — small pools pass through whole.
    /// Kept scenes return in stable source order; parents of kept sequence
    /// beats ride along so "(action within sequence #N)" notes stay valid.
    nonisolated static func shortlistRank(_ scene: SceneRecord) -> Double {
        var rank = scene.score ?? scene.excitement.map { $0 * 10 } ?? -1
        if scene.tags.contains(where: { $0 == "highlight" || $0.hasPrefix("highlight:") }) { rank += 5 }
        if scene.favorite { rank += 2 }
        if let grade = scene.gradeAverage, scene.gradeCount > 0 { rank += grade - 3 }
        if scene.tags.contains("low-quality") { rank -= 4 }
        return rank
    }

    nonisolated static func shortlistScenes(_ scenes: [SceneRecord], targetSeconds: Int?,
                                 emit: @escaping @Sendable (String) -> Void) -> [SceneRecord] {
        let minimumKept = 40
        guard scenes.count > minimumKept else { return scenes }
        // Enough footage for the model to choose freely: 6× the requested
        // duration, and never less than 3 minutes of source.
        let budget = max(Double((targetSeconds ?? 30) * 6), 180)

        var kept: [SceneRecord] = []
        var keptIDs = Set<Int64>()
        var footage = 0.0
        for scene in scenes.sorted(by: { shortlistRank($0) > shortlistRank($1) }) {
            let mustKeep = scene.favorite
                || (scene.gradeCount > 0 && (scene.gradeAverage ?? 0) >= 4)
            guard footage < budget || kept.count < minimumKept || mustKeep else { continue }
            if keptIDs.insert(scene.id).inserted {
                kept.append(scene)
                footage += scene.duration
            }
        }
        // Sequence parents of kept beats stay resolvable.
        let byID = Dictionary(uniqueKeysWithValues: scenes.map { ($0.id, $0) })
        for scene in kept {
            if let parentID = scene.parentSceneID, !keptIDs.contains(parentID),
               let parent = byID[parentID] {
                keptIDs.insert(parentID)
                kept.append(parent)
            }
        }
        guard kept.count < scenes.count else { return scenes }
        kept.sort {
            ($0.videoFilename, $0.startTime) < ($1.videoFilename, $1.startTime)
        }
        emit("Shortlisted \(kept.count) of \(scenes.count) scenes "
             + "(~\(Int(footage))s of top-ranked footage; favorites and top-graded scenes always kept)")
        return kept
    }

    private func loadTrainingSignals(database: Database) async -> TrainingSignals {
        TrainingSignals(lessons: (try? await database.fetchLessons()) ?? [],
                        reviews: (try? await database.fetchReviewSummaries(limit: 10)) ?? [],
                        preferences: (try? await database.fetchPreferences(limit: 10)) ?? [],
                        feedback: (try? await database.fetchAllFeedback()) ?? [],
                        publishedPerformance: (try? await database.recentGeneratedPerformance()) ?? [],
                        winners: (try? await database.fetchWinningRecipes()) ?? [])
    }

    private func loadPlanningInputs(options: WizardOptions,
                                    profile: BrandProfile,
                                    database: Database,
                                    emit: @escaping @Sendable (String) -> Void) async throws -> PlanningInputs {
        emit("Phase 1: Loading the MMA Reels playbook...")
        let research = Self.mmaPlaybook

        emit("Loading scenes...")
        let people = (try? await database.fetchPeople()) ?? []
        let generated = (try? await database.fetchGeneratedVideos(projectID: options.projectID)) ?? []
        let traits = (try? await database.fetchGeneratedTraits()) ?? [:]
        let editingInsights = PerformanceAnalytics.build(videos: generated, traits: traits,
                                                          people: people, followersGained: 0)
        var scenes = try await database.fetchScenes(projectID: options.projectID,
                                                    scope: options.selectedRunIDs.isEmpty && !options.sourceSceneSelection ? .active : .history,
                                                    includeExcluded: false)
            .filter { !$0.ignored }
        if options.sourcesRestricted {
            scenes = scenes.filter { options.includesCopiedSource($0) }
        }
        if !options.selectedRunIDs.isEmpty {
            let before = scenes.count
            scenes = scenes.filter { scene in
                scene.runID.map { options.selectedRunIDs.contains($0) } ?? false
            }
            emit("Filtered to \(scenes.count) scenes from \(options.selectedRunIDs.count) selected analyze batch(es) (was \(before))")
        }
        scenes = SceneStacks.tops(scenes, level: .from(options.stackLevel))
        if options.favoritesOnly {
            let before = scenes.count
            scenes = scenes.filter(\.favorite)
            emit("Favorite scenes only: \(scenes.count) of \(before) scene(s)")
        }
        if !options.sourcePeople.isEmpty {
            let before = scenes.count
            let requiredTags = Set(options.sourcePeople.map { "person:\($0)" })
            scenes = scenes.filter { scene in scene.tags.contains(where: requiredTags.contains) }
            let names = people.filter { options.sourcePeople.contains($0.key) }.map(\.displayName)
            emit("Filtered to \(scenes.count) scenes featuring \(names.isEmpty ? options.sourcePeople.joined(separator: ", ") : names.joined(separator: ", ")) (was \(before))")
        }
        if options.formatPreset == "podcast" {
            let before = scenes.count
            scenes = Self.podcastScenes(scenes, log: emit)
            emit("Podcast selection: \(scenes.count) of \(before) scene(s)")
        }
        guard !scenes.isEmpty else {
            throw AIError.notConfigured(options.sourcePeople.isEmpty
                ? "No analyzed scenes available. Analyze some videos first."
                : "No scenes feature the selected people within the current source selection.")
        }
        // The user's own downvotes are a hard signal: scenes graded ≤2/5
        // never reach the planner.
        let gradeFiltered = scenes.filter { scene in
            !(scene.gradeCount > 0 && (scene.gradeAverage ?? 5) <= 2)
        }
        if gradeFiltered.count < scenes.count, !gradeFiltered.isEmpty {
            emit("Dropped \(scenes.count - gradeFiltered.count) scene(s) the user graded ≤2/5")
            scenes = gradeFiltered
        }
        var vipTagsByVideo: [Int64: Set<String>] = [:]
        var vipNames = Set<String>()
        for id in Set(scenes.map(\.videoID)) {
            let roster = try await database.fetchVideoPeople(videoID: id).filter(\.isVIP)
            vipTagsByVideo[id] = Set(roster.map { "person:\($0.key)" })
            vipNames.formUnion(roster.map(\.displayName))
        }
        let vipSceneIDs = Set(scenes.filter {
            !(vipTagsByVideo[$0.videoID] ?? []).isDisjoint(with: $0.tags)
        }.map(\.id))
        scenes = HighlightVIPBoost.rankedScenes(scenes, vipSceneIDs: vipSceneIDs)
        // Shortlist: rank by analyzed quality and user signals, cap the
        // candidate pool so the strong scenes aren't diluted by hundreds of
        // filler lines (and the prompt stays fast and cheap).
        let modelConfig = await ai.config
        let models = ReelModelStore(databasePath: database.path,
            reports: database.path.deletingLastPathComponent().appendingPathComponent("on-device-agreement"))
        if let predictor = try? models.predictor(item: .ranker, config: modelConfig, trainer: CreateMLReelModelTrainer()) {
            do {
                var sceneTraits: [Int64: ReelTraits] = [:]
                for scene in scenes {
                    sceneTraits[scene.id] = try await SceneTraitExtractor.traits(for: scene, database: database)
                }
                scenes = try ClipRanker.ranked(scenes, predictor: predictor, traits: sceneTraits)
            } catch is CancellationError { throw CancellationError() }
            catch {
                emit("Clip ranking unavailable: \(error.localizedDescription)")
                scenes = HighlightVIPBoost.rankedScenes(
                    Self.shortlistScenes(scenes, targetSeconds: options.targetDurationSeconds, emit: emit), vipSceneIDs: vipSceneIDs)
            }
        } else {
            scenes = HighlightVIPBoost.rankedScenes(
                Self.shortlistScenes(scenes, targetSeconds: options.targetDurationSeconds, emit: emit), vipSceneIDs: vipSceneIDs)
        }
        if options.templateJSON != nil {
            emit("Using reference template: \(options.templateLabel ?? "Instagram reel")")
        }
        let music: [(name: String, url: URL)] = []
        let signals = await loadTrainingSignals(database: database)
        let named = people.filter { !$0.name.isEmpty }
        if !named.isEmpty {
            emit("People available by name: \(named.map(\.name).joined(separator: ", "))")
        }
        emit("Found \(scenes.count) scenes, \(music.count) music tracks, "
             + "\(signals.lessons.count) lesson(s), \(signals.reviews.count) review(s), "
             + "\(signals.feedback.count) feedback entries")
        // Fight results scoped to the videos actually in play.
        let videoIDs = Set(scenes.map(\.videoID))
        let outcomes = ((try? await database.fetchOutcomes()) ?? [])
            .filter { videoIDs.contains($0.videoID) }
        if !outcomes.isEmpty {
            emit("Fight outcomes available for \(outcomes.count) video(s)")
        }
        var fightResearch: [FightResearchRecord] = []
        if options.useFightResearch {
            fightResearch = ((try? await database.fetchFightResearch()) ?? [])
                .filter { videoIDs.contains($0.videoID) }
            emit(fightResearch.isEmpty
                 ? "Fight research: none saved for the selected footage — run it from Analyze → Fight Research"
                 : "Fight research loaded for \(fightResearch.count) fight(s) — the plan follows the fan narrative")
        }
        var videoTypes: [Int64: VideoType] = [:]
        for video in (try? await database.fetchVideos(projectID: options.projectID)) ?? []
        where videoIDs.contains(video.id) {
            if let type = video.type { videoTypes[video.id] = type }
        }
        var topics: [TopicRange] = []
        var cleanupCuts: [EditProposal] = []
        var podcastSentenceEnds: [Int64: [Double]] = [:]
        var podcastSpeakerTurns: [Int64: [SpeakerTurn]] = [:]
        var podcastTranscripts: [Int64: String] = [:]
        for videoID in videoIDs.sorted() {
            topics += (try? await database.fetchTopicRanges(videoID: videoID)) ?? []
            cleanupCuts += ((try? await database.fetchEditProposals(videoID: videoID)) ?? [])
                .filter { $0.decision == .accepted }
        }
        if options.formatPreset == "podcast" {
            for videoID in videoIDs {
                podcastSpeakerTurns[videoID] = try await database.fetchSpeakerTurns(videoID: videoID)
            }
            // Transcripts and speaker names load once per video, not per scene.
            var podcastSegments: [Int64: [TranscriptSegment]] = [:]
            let speakerNames = Dictionary(people.map { ($0.key, $0.displayName) }, uniquingKeysWith: { first, _ in first })
            for scene in scenes {
                let segments: [TranscriptSegment]
                if let cached = podcastSegments[scene.videoID] {
                    segments = cached
                } else {
                    let rows = (try? await database.fetchTranscripts(videoID: scene.videoID)) ?? []
                    segments = rows.filter { !$0.isTranslation }.map { row in
                        TranscriptSegment(start: row.startTime, end: row.endTime, text: row.text,
                                          words: row.wordsJSON?.data(using: .utf8).flatMap {
                                              try? JSONDecoder().decode([TranscriptWord].self, from: $0)
                                          })
                    }
                    podcastSegments[scene.videoID] = segments
                }
                let turns = podcastSpeakerTurns[scene.videoID] ?? []
                podcastSentenceEnds[scene.id] = Self.podcastTrimPoints(
                    segments: segments, turns: turns, scene: scene)
                podcastTranscripts[scene.id] = WizardPlanRules.podcastTranscriptText(
                    scene: scene.startTime...scene.endTime, segments: segments, turns: turns,
                    speakerNames: speakerNames)
            }
        }
        let home = (try? await database.driveSetting("assetHome")) ?? ""
        let hasContributors = LearnedLibrary(profile: profile.profileName).documents().contains {
            $0.contributor != LearnedPreferences.contributor(profile: profile)
                && !profile.learnedSharing.mutedContributors.contains($0.contributor)
        }
        let localLearning: LearnedPreferences?
        if !home.isEmpty || hasContributors {
            localLearning = try await LearnedDocumentBuilder.build(profile: profile, database: database,
                benchmarks: options.accountBenchmarks, readFrame: { _ in Data() }).document
        } else { localLearning = nil }
        return PlanningInputs(localLearning: localLearning, vipNames: vipNames.sorted(), research: research, scenes: scenes,
                              sceneMap: Dictionary(uniqueKeysWithValues: scenes.map { ($0.id, $0) }),
                              music: music, signals: signals, people: people,
                              outcomes: outcomes, fightResearch: fightResearch,
                              videoTypes: videoTypes, topics: topics,
                              cleanupCuts: cleanupCuts,
                              podcastSentenceEnds: podcastSentenceEnds,
                              podcastSpeakerTurns: podcastSpeakerTurns,
                              podcastTranscripts: podcastTranscripts,
                              editingInsights: editingInsights,
                              gaze: await gazeSources(videoIDs: Set(scenes.map(\.videoID)), database: database, emit: emit))
    }

    /// The stored gaze measurement of each recording that has a current one.
    /// A failure here only means the planner is not told; it never stops a reel.
    private func gazeSources(videoIDs: Set<Int64>, database: Database,
                             emit: @escaping @Sendable (String) -> Void) async -> [Int64: GazeAvoidance.Source] {
        var sources: [Int64: GazeAvoidance.Source] = [:]
        do {
            for videoID in videoIDs.sorted() {
                guard try await database.gazeMeasured(videoID: videoID, meterVersion: GazeMeter.meterVersion),
                      let video = try await database.gazeRecording(videoID: videoID),
                      GazeAnalysis.supports(video) else { continue }
                let spans = try await database.fetchGazeSpans(videoID: videoID)
                guard !spans.isEmpty else { continue }
                sources[videoID] = .init(spans: spans, separateFeeds: GazeAnalysis.usesSeparateFeeds(video))
            }
        } catch {
            emit("Gaze: stored measurement unavailable for planning (\(error.localizedDescription))")
        }
        if !sources.isEmpty { emit("Gaze: avoiding moments where the person looks away, in \(sources.count) measured recording(s)") }
        return sources
    }

    /// Narrow test seam for verifying project boundaries without making an
    /// AI request. The production planner uses this exact input-loading path.
    func planningSceneIDs(options: WizardOptions, profile: BrandProfile,
                          database: Database) async throws -> [Int64] {
        let inputs = try await loadPlanningInputs(
            options: options,
            profile: profile,
            database: database,
            emit: { _ in }
        )
        return inputs.scenes.map(\.id)
    }

    /// Visual definitions of "a keeper moment" for the planner: exemplar
    /// frames from the taste category steering this run (or a spread across
    /// categories), attached to the plan call for multimodal providers.
    func tasteExemplarFrames(profile: BrandProfile, options: WizardOptions,
                             learnedLibrary: LearnedLibrary? = nil) -> [AIFrame] {
        var entries: [(path: String, label: String)] = []
        if let preset = options.tastePreset, preset.hasPrefix("cat:"),
           let category = profile.tasteCategories.first(where: { $0.key == String(preset.dropFirst(4)) }) {
            entries = category.exemplarFrames.suffix(4).map { ($0, "TASTE EXAMPLE (\(category.label))") }
        } else if options.tastePreset != "none" {
            entries = profile.tasteExemplarFrames.prefix(2).map { ($0, "TASTE EXAMPLE") }
            for category in profile.tasteCategories {
                entries += category.exemplarFrames.suffix(1)
                    .map { ($0, "TASTE EXAMPLE (\(category.label))") }
            }
        }
        if options.tastePreset != "none" {
            let library = learnedLibrary ?? LearnedLibrary(profile: profile.profileName)
            if let local = try? LearnedDocumentBuilder.build(profile: profile, now: .distantPast, readFrame: { _ in Data() }).document {
                let merged = LearnedCache.merged(profile: profile, local: local, contributors: library.documents())
                for line in merged where !line.local && line.section == .taste {
                    if let preset = options.tastePreset, preset.hasPrefix("cat:"), line.item.id != String(preset.dropFirst(4)) { continue }
                    for frame in line.item.frames {
                        if let url = try? library.frameURL(frame, contributor: line.origin) {
                            entries.append((url.path, "[\(line.origin)] TASTE EXAMPLE (\(line.item.field))"))
                        }
                    }
                }
            }
        }
        var frames: [AIFrame] = []
        for (index, entry) in entries.prefix(4).enumerated() {
            let url = URL(fileURLWithPath: (entry.path as NSString).expandingTildeInPath)
            if let data = try? Data(contentsOf: url) {
                frames.append(AIFrame(jpeg: data,
                                      label: "\(entry.label) \(index + 1) — hooks and payoffs should look like this"))
            }
        }
        return frames
    }


    /// One prompt → AI call → validated plan, then a deterministic quality
    /// check with at most ONE corrective re-plan (weak hook, low-quality or
    /// badly-fitting footage, template drift). Nil plan when the response is
    /// unusable. Prompt and raw response ride along for the run report.
    private func makePlan(inputs: PlanningInputs, options: WizardOptions, profile: BrandProfile, database: Database,
                          critiqueFeedback: String? = nil,
                          emit: @escaping @Sendable (String) -> Void) async throws
        -> (plan: WizardPlan?, prompt: String, response: String) {
        var prompt = planPrompt(profile: profile, research: inputs.research, scenes: inputs.scenes,
                                musicNames: inputs.music.map(\.name), signals: inputs.signals,
                                people: inputs.people, outcomes: inputs.outcomes,
                                fightResearch: inputs.fightResearch,
                                videoTypes: inputs.videoTypes, topics: inputs.topics,
                                cleanupCuts: inputs.cleanupCuts,
                                podcastTranscripts: inputs.podcastTranscripts,
                                editingInsights: inputs.editingInsights, gaze: inputs.gaze,
                                options: options, localLearning: inputs.localLearning)
        if !inputs.vipNames.isEmpty { prompt += "\nVIP people: " + inputs.vipNames.joined(separator: ", ") }
        if !inputs.gaze.isEmpty, prompt.contains("LOOKS-AWAY ") { prompt += "\n" + GazeAvoidance.rule }
        let sceneVideo = inputs.sceneMap.mapValues(\.videoID)
        func gazeFindings(_ plan: WizardPlan) -> [String] {
            GazeAvoidance.findings(clips: plan.clips.map { ($0.sceneID, $0.start, $0.end) }, sceneVideo: sceneVideo, sources: inputs.gaze)
        }
        let modelConfig = await ai.config
        let models = ReelModelStore(databasePath: database.path,
            reports: database.path.deletingLastPathComponent().appendingPathComponent("on-device-agreement"))
        if (try? models.predictor(item: .outcome, config: modelConfig, trainer: CreateMLReelModelTrainer())) != nil,
           let report = models.report(.outcome) {
            let importance = report.importance.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(6)
            if !importance.isEmpty {
                prompt += "\n[\(report.origin ?? "Local outcome model") v\(report.version)] Measured feature importance (association, not causation): "
                    + importance.map { "\($0.key) \($0.value.formatted(.number.precision(.fractionLength(3))))" }.joined(separator: ", ")
            }
        }
        // A critic reviewed the previous rendered version — its notes become
        // binding instructions for this plan.
        if let critiqueFeedback {
            prompt += critiqueFeedback
        }
        let frames = tasteExemplarFrames(profile: profile, options: options)
        if !frames.isEmpty {
            emit("Attached \(frames.count) taste exemplar frame(s) to the plan call")
        }

        // Every request is kept whole for the AI Lessons page; nothing else
        // stores the full plan prompt. The record is written on every exit,
        // including a thrown first request, so the page never shows a stale run.
        var recorder = LastPlanRecorder(profile: profile.profileName)
        func saveRecord() {
            do { try recorder.save() } catch { emit("Could not save the plan prompt record: \(error.localizedDescription)") }
        }
        func requestPlan(_ prompt: String) async throws -> (plan: WizardPlan?, response: String) {
            let attempt = recorder.begin(prompt: prompt, frames: frames.map(\.label))
            let reply: AIResponse
            do {
                reply = try await ai.call(prompt: prompt, task: .wizard,
                                          frames: frames.isEmpty ? nil : frames,
                                          model: options.modelOverride, timeout: 300, log: emit)
            } catch {
                recorder.failed(attempt, error: error)
                throw error
            }
            recorder.answered(attempt, provider: reply.provenance.provider, model: reply.provenance.model)
            let response = reply.text
            guard let rawPlan = AIResponseParser.jsonObject(from: response) else {
                emit("The planner's response was not valid JSON — raw response:")
                emit("──── response ────\n\(String(response.prefix(2000)))\n──── end response ────")
                return (nil, response)
            }
            var plan = validatePlan(rawPlan, scenes: inputs.sceneMap,
                                    musicNames: Set(inputs.music.map(\.name)), options: options,
                                    podcastSentenceEnds: inputs.podcastSentenceEnds,
                                    podcastSpeakerTurns: inputs.podcastSpeakerTurns, emit: emit)

            plan?.provenance = reply.provenance
            return (plan, response)
        }

        var acceptedAttempt: Int? = 0
        var (plan, response): (WizardPlan?, String)
        do { (plan, response) = try await requestPlan(prompt) } catch {
            recorder.accept(nil)
            saveRecord()
            throw error
        }
        if plan == nil {
            emit("The planner returned JSON, but no usable clips survived validation — raw response:")
            emit("──── response ────\n\(String(response.prefix(2000)))\n──── end response ────")
            emit("This usually means the constraints can't be met by the available scenes — e.g. instructions that filter by tags none of the selected footage carries.")
        }

        // Only content findings can ask the planner for a correction. Text visibility
        // and safe-area settings belong to rendering the accepted selection.
        var selectionOptions = options
        selectionOptions.enableTextOverlays = false
        selectionOptions.addCaptions = false
        // Pre-render quality gate: catch a weak plan BEFORE the render and
        // give the model one shot at fixing exactly what the gate flagged.
        if let validated = plan {
            let report = ReelQualityGate.evaluatePlan(validated, scenes: inputs.sceneMap,
                                                     options: selectionOptions)
            var findings = report.failures + report.warnings
            let templateFindings = WizardPlanRules.templateAdherenceFindings(validated, options: options)
            findings += templateFindings
            let awayFindings = gazeFindings(validated)
            findings += awayFindings
            if !awayFindings.isEmpty { emit("Gaze: \(awayFindings.count) planned clip(s) have the person looking away") }
            if report.verdict != .publishable || !templateFindings.isEmpty || !awayFindings.isEmpty {
                emit("Plan quality check: \(report.logSummary) — asking the planner to fix:")
                findings.forEach { emit("  • \($0)") }
                let retryPrompt = prompt + """


                ## YOUR PREVIOUS PLAN FAILED THE QUALITY CHECK — FIX IT AND RE-PLAN
                Your previous plan (below) was rejected for these reasons:
                \(findings.map { "- \($0)" }.joined(separator: "\n"))
                Previous plan JSON:
                \(response.prefix(4000))

                Produce a corrected COMPLETE plan (same JSON schema as above) that fixes every finding — keep what already worked.
                """
                // Stop during the re-plan must not keep the rejected plan.
                let retry: (plan: WizardPlan?, response: String)?
                do { retry = try await requestPlan(retryPrompt) } catch {
                    if error is CancellationError || Task.isCancelled {
                        // The record shows the stopped attempt, not the last run's.
                        recorder.accept(nil)
                        saveRecord()
                        throw CancellationError()
                    }
                    retry = nil
                }
                if let retry, let retryPlan = retry.plan {
                    let retryReport = ReelQualityGate.evaluatePlan(retryPlan, scenes: inputs.sceneMap,
                                                                  options: selectionOptions)
                    let retryFindings = WizardPlanRules.templateAdherenceFindings(retryPlan, options: options)
                    // Each clip the person looks away through counts against a plan,
                    // but fixing gaze never buys a plan that lost its publishable
                    // verdict or picked up a template finding the first one did not have.
                    let regresses = (report.verdict == .publishable && retryReport.verdict != .publishable)
                        || (templateFindings.isEmpty && !retryFindings.isEmpty)
                    if !regresses,
                       retryReport.score + (retryFindings.isEmpty ? 0 : -10) - 5 * gazeFindings(retryPlan).count
                        >= report.score + (templateFindings.isEmpty ? 0 : -10) - 5 * awayFindings.count {
                        emit("Re-plan accepted: \(retryReport.logSummary)")
                        plan = retryPlan
                        response = retry.response
                        acceptedAttempt = 1
                    } else {
                        emit("Re-plan scored worse (\(retryReport.logSummary)) — keeping the first plan")
                    }
                } else {
                    emit("Re-plan failed to produce a usable plan — keeping the first plan")
                }
            } else {
                emit("Plan quality check: \(report.logSummary)")
            }
        }
        recorder.accept(plan == nil ? nil : acceptedAttempt)
        saveRecord()

        if let validated = plan {
            var editorialOptions = options
            editorialOptions.enableTextOverlays = true
            editorialOptions.pinnedOverlayTemplate = nil
            let words = WizardPlanRules.enforcePinnedOverlays(validated, options: editorialOptions)
            let titled = WizardPlanRules.addAutomaticLowerThirds(words, options: editorialOptions,
                                                 people: inputs.people,
                                                 sceneMap: inputs.sceneMap,
                                                 speakerTurns: inputs.podcastSpeakerTurns)
            if options.formatPreset == "podcast" {
                // Never move a verified sentence or whole-exchange boundary.
                plan = titled
                for index in titled.clips.indices {
                    guard let scene = inputs.sceneMap[titled.clips[index].sceneID] else { continue }
                    let turns = inputs.podcastSpeakerTurns[scene.videoID] ?? []
                    func name(on side: PodcastSpeakerSide) -> String? {
                        guard let key = turns.first(where: { $0.resolvedSide == side && $0.personKey != nil })?.personKey else { return nil }
                        return inputs.people.first(where: { $0.key == key })?.displayName
                    }
                    plan?.clips[index].leftSpeakerName = name(on: .left)
                    plan?.clips[index].rightSpeakerName = name(on: .right)
                }
            } else {
                plan = titled
            }
        }
        // The outcome model scores the finished reel (the critic's trained line),
        // not a throwaway proxy rendered here only to log a prediction.
        return (plan, prompt, response)
    }

    /// Retime the plan's cut boundaries onto the music's detected onsets:
    /// each clip's end nudges (±0.35s) so the cut lands exactly on a beat —
    /// the thing that makes fast-paced edits feel professionally synced.
    /// Replay pairs keep their source range so the slow-motion echo matches
    /// the moment it replays.
    private func snapCutsToBeats(_ plan: WizardPlan, music: [(name: String, url: URL)],
                                 sceneMap: [Int64: SceneRecord],
                                 emit: @escaping @Sendable (String) -> Void) async -> WizardPlan {
        let settings = RenderContext.transitions
        guard settings.beatSnap, plan.clips.count > 1,
              let name = plan.musicName,
              let track = music.first(where: { $0.name == name }) else { return plan }
        let beats = await BeatDetector.shared.onsets(in: track.url)
        guard beats.count >= 4 else {
            emit("Beat sync: no clear beats detected in \(name) — keeping planned cut times")
            return plan
        }

        var plan = plan
        var cursor = 0.0        // summed screen time of the clips so far
        var overlapSum = 0.0    // timeline seconds eaten by transition overlaps
        var snapped = 0
        let tolerance = 0.35
        for index in plan.clips.indices.dropLast() {
            let clip = plan.clips[index]
            cursor += (clip.end - clip.start) / clip.speed
            // Where this cut lands in the finished video.
            let boundary = cursor - overlapSum
            overlapSum += RenderEngine.consumedOverlap(plan.transitions[safe: index] ?? "cut",
                                                       xfadeDuration: settings.xfadeDuration)
            // The slowed echo of a replay pair must keep the source range.
            let next = plan.clips[index + 1]
            let isReplayPair = next.sceneID == clip.sceneID
                && abs(next.start - clip.start) < 0.01 && next.speed < 1
            // A filler-word join is not a cut: trimming it would eat speech.
            guard !isReplayPair, !clip.replay, clip.layout == nil, next.continuesPrevious != true,
                  clip.speakerIntroductions.isEmpty else { continue }

            guard let beat = WizardPlanRules.beatSnapTarget(boundary: boundary, beats: beats,
                                                            tolerance: tolerance) else { continue }
            let delta = beat - boundary
            let newEnd = clip.end + delta * clip.speed
            let sceneEnd = sceneMap[clip.sceneID]?.endTime ?? newEnd
            // Beat snapping only trims the accepted cut, never reveals footage
            // outside it or breaks the 1.5-second source/screen-time floor.
            guard newEnd >= clip.start + max(1.5, 1.5 * clip.speed),
                  newEnd <= clip.end, newEnd <= sceneEnd else { continue }
            plan.clips[index].end = newEnd
            cursor += delta
            snapped += 1
        }
        if snapped > 0 {
            emit("Beat sync: snapped \(snapped)/\(plan.clips.count - 1) cut(s) onto \(name)'s beats")
        }
        return plan
    }



    /// Plan-only entry for the Builder pre-fill path — research → AI plan →
    /// validation, no assembly, no captions.
    func plan(options: WizardOptions,
              profile: BrandProfile,
              database: Database,
              emit: @escaping @Sendable (String) -> Void) async throws
        -> (plan: WizardPlan, sceneMap: [Int64: SceneRecord]) {
        let options = options.neutralized(for: ReelRecipe.recipe(id: options.formatPreset) ?? .custom)
        let inputs = try await loadPlanningInputs(options: options, profile: profile,
                                                  database: database, emit: emit)
        emit("\nPhase 2: Planning the timeline...")
        guard let plan = try await makePlan(inputs: inputs, options: options, profile: profile, database: database,
                                            emit: emit).plan else {
            throw AIError.unusableResponse("Reel planning failed: the AI did not produce a usable plan — its raw response is in the log above. If your instructions filter footage by tags, check that the selected footage actually carries those tags.")
        }
        emit("Plan: \(plan.clips.count) clips, ~\(Int(plan.targetDuration))s, music: \(plan.musicName ?? "none")")
        emit("Strategy: \(plan.rationale)")
        return (plan, inputs.sceneMap)
    }

    private func selectionProjectID(options: WizardOptions, profile: BrandProfile,
                                    database: Database) async throws -> Int64 {
        let projectID: Int64
        if let id = options.projectID { projectID = id }
        else {
            try await database.ensureDefaultProject(profileName: profile.profileName, legacyTimelineJSON: nil)
            guard let id = try await database.homeProjectID(profileName: profile.profileName) else {
                throw WizardSelectionError.missingSelection
            }
            projectID = id
        }
        return projectID
    }

    nonisolated static func candidatesPrompt(count: Int, planningPrompt: String) -> String {
        planningPrompt + """

        ## MINI CANDIDATES — RESPONSE FORMAT OVERRIDE
        Return \(count) alternative plans, each about target_duration (the requested length),
        with no overlapping footage between candidates. These are separate reels, not parts of one reel.
        Footage ranges on the same video must not overlap even when their scene IDs differ.
        Return one top-level JSON object: {"candidates": [{plan}, ...]}.
        Each plan follows the schema above, includes its own headline and a one-line reason in rationale.
        If the footage cannot support \(count) non-overlapping plans, return fewer; never reuse footage to fill the quota.
        """
    }

    /// One planner request for the whole batch; validation never retries the model.
    func findCandidates(count: Int, options: WizardOptions, profile: BrandProfile,
                        database: Database, emit: @escaping @Sendable (String) -> Void) async throws
        -> (miniBatch: String, takes: [WizardSelectionTake]) {
        guard count > 0 else { throw AIError.unusableResponse("Choose at least one candidate.") }
        let options = options.neutralized(for: ReelRecipe.recipe(id: options.formatPreset) ?? .custom)
        let projectID = try await selectionProjectID(options: options, profile: profile, database: database)
        // Each alternative needs its own source pool budget, while the prompt retains
        // the requested per-reel length. Do not shortlist for just one reel.
        var poolOptions = options
        poolOptions.targetDurationSeconds = (options.targetDurationSeconds ?? 30) * count
        let inputs = try await loadPlanningInputs(options: poolOptions, profile: profile, database: database, emit: emit)
        let prompt = Self.candidatesPrompt(count: count, planningPrompt: planPrompt(
            profile: profile, research: inputs.research, scenes: inputs.scenes,
            musicNames: inputs.music.map(\.name), signals: inputs.signals,
            people: inputs.people, outcomes: inputs.outcomes, fightResearch: inputs.fightResearch,
            videoTypes: inputs.videoTypes, topics: inputs.topics, cleanupCuts: inputs.cleanupCuts,
            podcastTranscripts: inputs.podcastTranscripts, editingInsights: inputs.editingInsights,
            gaze: inputs.gaze,
            options: options, localLearning: inputs.localLearning)
            + (inputs.gaze.isEmpty ? "" : "\n" + GazeAvoidance.rule)
            + (inputs.vipNames.isEmpty ? "" : "\nVIP people: " + inputs.vipNames.joined(separator: ", ")))
        let frames = tasteExemplarFrames(profile: profile, options: options)
        var recorder = LastPlanRecorder(profile: profile.profileName)
        let attempt = recorder.begin(prompt: prompt, frames: frames.map(\.label))
        defer {
            do { try recorder.save() }
            catch { emit("Could not save the plan prompt record: \(error.localizedDescription)") }
        }
        emit("Phase 2: Planning \(count) alternative candidates...")
        let reply: AIResponse
        do {
            reply = try await ai.call(prompt: prompt, task: .wizard, frames: frames.isEmpty ? nil : frames,
                                      model: options.modelOverride, timeout: 300, log: emit)
        } catch {
            recorder.failed(attempt, error: error)
            recorder.accept(nil)
            throw error
        }
        recorder.answered(attempt, provider: reply.provenance.provider, model: reply.provenance.model)
        guard let raw = AIResponseParser.jsonObject(from: reply.text),
              let candidates = raw["candidates"] as? [[String: Any]] else {
            recorder.accept(nil)
            throw AIError.unusableResponse("The planner did not return a candidates array.")
        }
        var editorialOptions = options
        editorialOptions.enableTextOverlays = true
        editorialOptions.pinnedOverlayTemplate = nil
        let validated = candidates.compactMap { raw -> WizardPlan? in
            guard var plan = validatePlan(raw, scenes: inputs.sceneMap, musicNames: [], options: options,
                podcastSentenceEnds: inputs.podcastSentenceEnds,
                podcastSpeakerTurns: inputs.podcastSpeakerTurns, emit: emit) else { return nil }
            if let reason = raw["reason"] as? String, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                plan.rationale = reason
            }
            plan.provenance = reply.provenance
            // Same pinned words and automatic introductions as makePlan.
            plan = WizardPlanRules.enforcePinnedOverlays(plan, options: editorialOptions)
            plan = WizardPlanRules.addAutomaticLowerThirds(plan, options: editorialOptions, people: inputs.people,
                                                           sceneMap: inputs.sceneMap,
                                                           speakerTurns: inputs.podcastSpeakerTurns)
            return WizardSelectionRules.snapshot(plan, scenes: inputs.scenes)
        }
        let plans = Array(WizardPlanRules.candidatesWithoutOverlap(validated).prefix(count))
        recorder.accept(plans.isEmpty ? nil : attempt)
        guard !plans.isEmpty else {
            throw AIError.unusableResponse("No usable, non-overlapping candidates were found. Try another length or instructions.")
        }
        emit("Kept \(plans.count) candidates from \(candidates.count) proposals after validation and overlap checks.")
        try Task.checkCancellation()
        let batch = UUID().uuidString
        // One transaction: a failure never leaves part of the batch saved.
        let takes = try await database.recordWizardTakes(projectID: projectID, options: options.step1,
            plans: plans.enumerated().map { ($0.element, "Candidate \($0.offset + 1)") }, miniBatch: batch)
        return (batch, takes)
    }

    /// Convert finder ranges to saved single-cut plans on their containing exchange.
    nonisolated static func miniHighlightPlans(_ candidates: [HighlightCandidate],
                                               videoID: Int64, scenes: [SceneRecord]) -> [WizardPlan] {
        let plans = candidates.compactMap { candidate -> WizardPlan? in
            guard candidate.sourceStart.isFinite, candidate.sourceEnd.isFinite, candidate.duration > 0,
                  let scene = scenes.first(where: {
                      $0.videoID == videoID && $0.tags.contains("podcast-exchange")
                          && $0.startTime <= candidate.sourceStart && $0.endTime >= candidate.sourceEnd
                  }) else { return nil }
            let clip = WizardPlanClip(sceneID: scene.id, start: candidate.sourceStart,
                                      end: candidate.sourceEnd, reason: candidate.reason)
            let plan = WizardPlan(targetDuration: candidate.duration, rationale: candidate.reason,
                musicName: nil, musicVolume: 0, clips: [clip], transitions: [],
                headline: candidate.title, framing: Framing.Subject.legacy(candidate.framing))
            return WizardSelectionRules.snapshot(plan, scenes: [scene])
        }
        return WizardPlanRules.candidatesWithoutOverlap(plans)
    }

    /// Step 1 creates one saved take. Previous takes supply editorial context and
    /// identify the selection; no presentation options are consumed here.
    func findMoments(options: WizardOptions, note: String? = nil,
                     previousTakes: [WizardSelectionTake] = [],
                     avoidingRanges: [(videoID: Int64, start: Double, end: Double)] = [],
                     profile: BrandProfile, database: Database,
                     emit: @escaping @Sendable (String) -> Void) async throws
        -> (plan: WizardPlan, sceneMap: [Int64: SceneRecord], take: WizardSelectionTake) {
        let options = options.neutralized(for: ReelRecipe.recipe(id: options.formatPreset) ?? .custom)
        let projectID = try await selectionProjectID(options: options, profile: profile, database: database)
        let selectionID = previousTakes.first?.selectionID
        guard previousTakes.allSatisfy({ $0.selectionID == selectionID }) else {
            throw WizardSelectionError.wrongSelection
        }
        if let selectionID {
            guard let selection = try await database.wizardSelection(id: selectionID),
                  selection.projectID == projectID else { throw WizardSelectionError.wrongSelection }
        }
        let inputs = try await loadPlanningInputs(options: options, profile: profile,
                                                  database: database, emit: emit)
        var feedback = ""
        if !avoidingRanges.isEmpty {
            feedback += "\n## SOURCE VIDEO IDS FOR AVOID RANGES\n"
            for scene in inputs.scenes {
                feedback += "scene_id \(scene.id): video_id \(scene.videoID), source seconds \(scene.startTime)–\(scene.endTime)\n"
            }
        }
        if !previousTakes.isEmpty {
            feedback += "\n\n## PREVIOUS TAKES\n"
            for take in previousTakes.sorted(by: { $0.ordinal < $1.ordinal }).suffix(5) {
                let cuts = take.plan.clips.map { "#\($0.sceneID) \($0.start)–\($0.end)" }.joined(separator: ", ")
                feedback += "Take \(take.ordinal): \(take.plan.rationale)\nCuts: \(cuts)\n"
            }
        }
        if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            feedback += "\n## USER RULE FOR THIS TAKE (HIGHEST PRIORITY)\n\(note)\n"
        }
        emit("\nPhase 2: Planning the timeline...")
        guard let plan = try await makePlan(inputs: inputs, options: options, profile: profile,
            database: database, critiqueFeedback: feedback.isEmpty ? nil : feedback, emit: emit).plan else {
            throw AIError.unusableResponse("Reel planning failed: the AI did not produce a usable plan — its raw response is in the log above.")
        }
        let snapshot = WizardSelectionRules.snapshot(plan, scenes: inputs.scenes)
        guard avoidingRanges.isEmpty || WizardPlanRules.avoidsRanges(snapshot, ranges: avoidingRanges) else {
            throw AIError.unusableResponse("The new take overlaps another kept candidate. Try a different note or unkeep that candidate.")
        }
        try Task.checkCancellation()
        let take = try await database.recordWizardTake(projectID: projectID, selectionID: selectionID,
                                                       options: options.step1, plan: plan, note: note)
        emit("Saved Take \(take.ordinal): \(plan.clips.count) clips, ~\(Int(plan.targetDuration))s")
        return (plan, inputs.sceneMap, take)
    }

    /// One request for all unresolved podcast takes; saved choices survive later renders.
    func chooseCameraFocus(takes: [WizardSelectionTake], options: WizardOptions,
                           profile: BrandProfile, database: Database,
                           emit: @escaping @Sendable (String) -> Void) async throws -> [WizardSelectionTake] {
        guard options.requestedFraming.subject == .auto,
              (ReelRecipe.recipe(id: options.formatPreset) ?? .custom).capabilities.offersCameraFocus else { return takes }
        try Task.checkCancellation()
        let scenes = try await database.scenesForSavedPlans(takes.map(\.plan), projectID: options.projectID)
        let sceneMap = Dictionary(uniqueKeysWithValues: scenes.map { ($0.id, $0) })
        var result = takes
        var pending: [Int] = []
        for index in result.indices {
            // Read through stale caller snapshots so a saved decision never triggers another call.
            guard let saved = try await database.wizardSelectionTake(id: result[index].id) else {
                throw WizardSelectionError.missingTake
            }
            guard let plan = WizardSelectionRules.resolvedPlan(saved.plan, scenes: scenes) else {
                throw WizardSelectionError.footageChanged
            }
            result[index].plan = plan
            if plan.framing == nil,
               plan.clips.contains(where: { sceneMap[$0.sceneID]?.tags.contains("podcast") == true }) {
                pending.append(index)
            }
        }
        guard !pending.isEmpty else { return result }
        var videos = try await database.fetchVideos(projectID: options.projectID)
        let podcastClips = Dictionary(uniqueKeysWithValues: pending.map { index in
            (result[index].id, result[index].plan.clips.filter { sceneMap[$0.sceneID]?.tags.contains("podcast") == true })
        })
        let videoIDs = Set(podcastClips.values.flatMap { $0.compactMap { sceneMap[$0.sceneID]?.videoID } })
        var turns: [Int64: [SpeakerTurn]] = [:]
        var rosters: [Int64: [VideoPersonRecord]] = [:]
        var rows: [Int64: [TranscriptRow]] = [:]
        var videoFeeds: [Int64: Int] = [:]
        for id in videoIDs.sorted() {
            try Task.checkCancellation()
            // Feeds and turns from one transcription (FramingTranscription).
            if let evidence = try await database.framingEvidence(videoID: id) {
                turns[id] = evidence.turns
                if let index = videos.firstIndex(where: { $0.id == id }) { videos[index] = evidence.video }
            } else {
                turns[id] = try await database.fetchSpeakerTurns(videoID: id)
            }
            let roster = try await database.fetchVideoPeople(videoID: id)
            rosters[id] = roster
            rows[id] = try await database.fetchTranscripts(videoID: id)
            videoFeeds[id] = videos.first(where: { $0.id == id }).map {
                max(1, CropRecipePlanner.tiles(video: $0, roster: roster).count)
            } ?? 1
        }
        let exchanges = pending.map { index in
            var exchange = CameraFocusChooser.exchange(id: result[index].id, clips: podcastClips[result[index].id] ?? [],
                sceneMap: sceneMap, turns: turns, rosters: rosters, rows: rows)
            if let clip = podcastClips[result[index].id]?.first, let scene = sceneMap[clip.sceneID] {
                exchange.type = videos.first { $0.id == scene.videoID }?.type ?? .podcast
            }
            return exchange
        }
        var feeds: [Int64: Int] = [:]
        for index in pending {
            let take = result[index]
            let counts = (podcastClips[take.id] ?? []).compactMap { sceneMap[$0.sceneID] }
                .map { videoFeeds[$0.videoID] ?? 1 }
            // Single-feed sources rule out multi-cell layouts; otherwise the largest
            // recording imposes the grid/rest layout's maximum supported tile count.
            feeds[take.id] = counts.contains(1) ? 1 : (counts.max() ?? 1)
        }
        var text = ""
        var provenance: AIProvenance?
        do {
            emit("Choosing camera focus")
            let reply = try await ai.call(prompt: CameraFocusChooser.prompt(exchanges: exchanges, feeds: feeds, options: options),
                task: .framing, timeout: 90, log: emit)
            text = reply.text
            provenance = reply.provenance
        } catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            emit("Camera focus choice failed: \(error.userMessage) — using speaker rules")
        }
        try Task.checkCancellation()
        let choices = CameraFocusChooser.parse(text, ids: Set(exchanges.map(\.id)), allowed: Framing.Subject.allCases.filter { $0 != .auto })
        for (index, exchange) in zip(pending, exchanges) {
            let allowed = CameraFocusChooser.allowedSubjects(type: exchange.type, hasTurns: !exchange.speakers.isEmpty, hasVIP: !exchange.vipNames.isEmpty)
            let choice = choices[exchange.id].flatMap { allowed.contains($0.kind) ? $0 : nil }
            let kind = choice?.kind ?? CameraFocusChooser.fallback(type: exchange.type, allowed: allowed)
            result[index].plan.framing = kind
            result[index].plan.framingProvenance = choice != nil ? provenance
                : AIProvenance(provider: "local", model: "speaker-count", task: "framing", at: Date(),
                               fellBack: true, technique: "speaker-count")
            try Task.checkCancellation()
            try await database.updateWizardSelectionTakeFraming(id: exchange.id, plan: result[index].plan)
            emit("Camera focus: \(kind.label(type: exchange.type)) — \(choice?.reason ?? "chosen by rule (the model did not answer)")")
        }
        return result
    }

    /// Step 2 always renders the saved plan, independent of the current source filters.
    /// The take is re-read so hand edits made after opening a review are respected.
    /// With `deferFinish`, the reel traits and run report are returned as
    /// work for the caller to run later (Express overlaps it with the next
    /// reel); otherwise they complete before this returns and nil comes back.
    @discardableResult
    func makeReel(take: WizardSelectionTake, options: WizardOptions,
                  profile: BrandProfile, database: Database,
                  batchID: String? = nil, tagTextPrepared: Bool = false, preparedTagFields: [PersonTagField] = [],
                  deferFinish: Bool = false, pauseEligibilityOptions: WizardOptions? = nil,
                  languages: [LanguageTarget]? = nil,
                  emit: @escaping @Sendable (String) -> Void,
                  renderPlan: (@Sendable (WizardPlan, WizardOptions) async throws -> Void)? = nil,
                  renderTake: (@Sendable (WizardSelectionTake, WizardOptions) async throws -> Void)? = nil,
                  editorSink: (@Sendable (TimelineDocument) async throws -> Void)? = nil) async throws -> WizardReelBatch.Finish? {
        try Task.checkCancellation()
        let highlightContext = if let current = WizardStrikeHighlightContext.current { current }
            else { await strikeHighlightContext(database) }
        return try await WizardStrikeHighlightContext.$current.withValue(highlightContext) {
            try await WizardStrikeHighlightSnapshot.$current.withValue(WizardStrikeHighlightSnapshot.current ?? WizardStrikeHighlightSnapshot()) {
                guard let saved = try await database.wizardSelectionTake(id: take.id),
                      let selection = try await database.wizardSelection(id: saved.selectionID) else {
                    throw WizardSelectionError.missingTake
                }
                let eligibilityOptions = pauseEligibilityOptions.map {
                    WizardOptions.merge(step1: selection.step1Options, step2: $0.step2, base: $0)
                }
                var options = WizardOptions.merge(step1: selection.step1Options, step2: options.step2, base: options)
                options.projectID = selection.projectID
                let scenes = try await database.scenesForSavedPlan(saved.plan, projectID: selection.projectID)
                guard let resolvedPlan = WizardSelectionRules.resolvedPlan(saved.plan, scenes: scenes) else {
                    throw AIError.unusableResponse("Footage changed. Find the moments again before rendering this selection.")
                }
                var resolved = saved
                resolved.plan = resolvedPlan
                let focused = try await WizardTiming.measure("camera focus", emit: emit, minimumSeconds: 0.05) {
                    try await chooseCameraFocus(takes: [resolved], options: options,
                                                profile: profile, database: database, emit: emit)
                }
                let plan = focused[0].plan
                if let renderTake {
                    resolved.plan = plan
                    try await renderTake(resolved, options)
                    return nil
                }
                return try await renderSelection(plan, takeID: saved.id, options: options,
                                                 profile: profile, database: database, batchID: batchID,
                                                 tagTextPrepared: tagTextPrepared, preparedTagFields: preparedTagFields,
                                                 deferFinish: deferFinish, pauseEligibilityOptions: eligibilityOptions,
                                                 languages: languages,
                                                 emit: emit, renderPlan: renderPlan, editorSink: editorSink)
            }
        }
    }

    /// Open in Editor: the Builder document Generate would render for this
    /// take — the same re-read, option merge, camera focus, pacing,
    /// transitions, music, overlay style, beat snap and `prepareAssembly` as
    /// `makeReel` — with title/outro cards encoded and nothing else rendered.
    /// An unreviewed dub keeps the prepared lines; the Builder reviews them.
    func editorDocument(take: WizardSelectionTake, options: WizardOptions,
                        profile: BrandProfile, database: Database,
                        batchID: String? = nil, tagTextPrepared: Bool = false,
                        preparedTagFields: [PersonTagField] = [],
                        pauseEligibilityOptions: WizardOptions? = nil,
                        emit: @escaping @Sendable (String) -> Void) async throws -> TimelineDocument {
        let box = WizardEditorDocumentBox()
        try await makeReel(take: take, options: options, profile: profile, database: database,
                           batchID: batchID, tagTextPrepared: tagTextPrepared, preparedTagFields: preparedTagFields,
                           pauseEligibilityOptions: pauseEligibilityOptions,
                           emit: emit, editorSink: { box.set($0) })
        guard let document = box.value else {
            throw AIError.unusableResponse("The take produced no editable timeline.")
        }
        return document
    }

    /// Prepare each source once, before any clips are assembled or extracted in parallel.
    func prepareCaptionTranslations(plan: WizardPlan, options: WizardOptions,
                                    sceneMap: [Int64: SceneRecord], database: Database,
                                    emit: @escaping @Sendable (String) -> Void) async throws {
        guard options.addCaptions, let target = options.effectiveCaptionLanguage, !target.isEmpty else { return }
        var rangesByVideo: [Int64: [(start: Double, end: Double)]] = [:]
        var sources: [SceneRecord] = []
        for clip in plan.clips {
            let cuts = [(sceneID: clip.sceneID, start: clip.start, end: clip.end)]
                + clip.areaClips.map { (sceneID: $0.sceneID, start: $0.start, end: $0.end) }
            for cut in cuts {
                guard let scene = sceneMap[cut.sceneID] else { continue }
                if rangesByVideo[scene.videoID] == nil { sources.append(scene) }
                rangesByVideo[scene.videoID, default: []].append((cut.start, cut.end))
            }
        }
        let languageName = Locale(identifier: "en").localizedString(forLanguageCode: LanguageFamily.base(target)) ?? target
        let ranges = rangesByVideo
        // Each source video is its own model request: a few side by side.
        _ = try await BoundedConcurrency.map(sources, limit: 3) { _, scene in
            try await self.translateSourceCaptions(of: scene, ranges: ranges[scene.videoID] ?? [], target: target,
                                                   languageName: languageName, database: database, emit: emit)
        }
    }

    /// One source video's caption lines in the target language (see prepareCaptionTranslations).
    private func translateSourceCaptions(of scene: SceneRecord, ranges: [(start: Double, end: Double)], target: String,
                                         languageName: String, database: Database,
                                         emit: @escaping @Sendable (String) -> Void) async throws {
        try Task.checkCancellation()
        do {
            let rows = try await database.fetchTranscripts(videoID: scene.videoID)
            let originals = WizardCaptionChoices.rowsNeedingTranslation(
                originals: rows.filter { !$0.isTranslation && !SameLanguageTranslations.isSame(target, spoken: $0.language) },
                translations: rows.translations(into: target),
                ranges: ranges, padding: 1)
            guard !originals.isEmpty else { return }
            emit("Captions: translating \(originals.count) lines of \(scene.videoFilename) to \(languageName)…")
            let count: Int
            if let translateCaptions {
                count = try await translateCaptions(scene.videoID, originals, target, database)
                emit("Captions: translated \(count) of \(originals.count) lines")
            } else {
                count = try await TranscriptTranslator.translateBatched(videoID: scene.videoID, originals: originals,
                    target: target, ai: ai, database: database, onDevice: captionOnDevice,
                    log: { emit($0) }).segments
            }
            try Task.checkCancellation()
            guard count > 0, try await database.hasTranscriptTranslation(videoID: scene.videoID, language: target) else {
                throw AIError.unusableResponse("The translator returned no caption lines.")
            }
            emit("Captions: \(scene.videoFilename) translated \(count) lines")
        } catch {
            if error is CancellationError { throw error }
            try Task.checkCancellation()
            emit("Captions: could not translate \(scene.videoFilename) to \(languageName) (\(error.userMessage)) — using the original language")
        }
    }

    /// The query intentionally falls back for missing intervals. Make that choice
    /// visible, including partial translations, without repeating it for every cut.
    func captionSegments(videoID: Int64, filename: String, start: Double, end: Double,
                         language: String?, database: Database, fallbacks: WizardCaptionFallbackLog,
                         fillerSpans: [ClosedRange<Double>] = [],
                         emit: @escaping @Sendable (String) -> Void) async throws -> [TranscriptSegment] {
        try Task.checkCancellation()
        if let language, !language.isEmpty,
           try await !SameLanguageTranslations.isSame(language, spoken: database.originalTranscriptLanguage(videoID: videoID)),
           try await !database.hasTranscriptTranslation(videoID: videoID, language: language, start: start, end: end) {
            let originals = try await database.transcriptSegments(videoID: videoID, start: start, end: end)
            if !originals.isEmpty, await fallbacks.shouldLog(videoID: videoID, language: language) {
                let name = Locale(identifier: "en").localizedString(forLanguageCode: LanguageFamily.base(language)) ?? language
                emit("Captions: no \(name) translation for \(filename) in this cut — using the original language")
            }
            return FillerCutRules.captions(originals, removing: fillerSpans)
        }
        let segments = try await database.transcriptSegments(videoID: videoID, start: start, end: end, language: language)
        return FillerCutRules.captions(segments, removing: fillerSpans)
    }

    private func renderSelection(_ selection: WizardPlan, takeID: Int64? = nil, options: WizardOptions,
                                 profile: BrandProfile, database: Database,
                                 batchID: String? = nil, tagTextPrepared: Bool = false, preparedTagFields: [PersonTagField] = [],
                                 deferFinish: Bool = false, pauseEligibilityOptions: WizardOptions? = nil,
                                 languages: [LanguageTarget]? = nil,
                                 emit rawEmit: @escaping @Sendable (String) -> Void,
                                 renderPlan: (@Sendable (WizardPlan, WizardOptions) async throws -> Void)? = nil,
                                 editorSink: (@Sendable (TimelineDocument) async throws -> Void)? = nil) async throws -> WizardReelBatch.Finish? {
        var options = options
        // Highlights is a finder recipe. Saved highlight cuts use the podcast renderer,
        // including camera focus, captions, bumpers and branding chosen in step 2.
        if options.formatPreset == ReelRecipe.podcastHighlights.id { options.formatPreset = "podcast" }
        options = options.neutralized(for: ReelRecipe.recipe(id: options.formatPreset) ?? .custom)
        guard !selection.clips.isEmpty else {
            throw AIError.unusableResponse("Accept at least one proposed cut before rendering.")
        }
        // One plan, one render per language (docs/Talking-Head-Plan.md,
        // phase 2b). No targets: the one render this options asks for. The
        // shared preparation below runs with the first target's options.
        let askedTargets = LanguageTarget.ordered(languages ?? LanguageTarget.legacy(for: options))
        let requested = options
        options = LanguageTarget.options(requested, for: askedTargets[0],
                                         runIncludesDub: askedTargets.contains(where: \.isDub))
        let recorder = LogRecorder()
        let emit: @Sendable (String) -> Void = { line in
            recorder.append(line)
            rawEmit(line)
        }
        let editing = profile.editing ?? ProfileEditingDefaults(seedingFrom: SettingsStore.loadSettings())
        return try await FFmpeg.$renderLog.withValue(emit) {
        try await RenderContext.$transitions.withValue(editing.transitions) {
        try await RenderContext.$settings.withValue(options.renderSettings) {
            // Rendering a saved selection must not shortlist or re-filter its sources.
            let scenes = try await database.fetchScenes(ids: SceneReferences.ids(in: selection))
            let sceneMap = Dictionary(uniqueKeysWithValues: scenes.map { ($0.id, $0) })
            let ids = Set(selection.clips.flatMap { [$0.sceneID] + $0.areaClips.map(\.sceneID) })
            if let missing = ids.compactMap({ sceneMap[$0] }).first(where: { !$0.isPresent }) {
                throw AIError.unusableResponse("\(missing.videoFilename): Not on this Mac. Download or import the source file first.")
            }
            guard ids.allSatisfy({ sceneMap[$0] != nil }) else {
                throw AIError.unusableResponse("Footage changed. Find the moments again before rendering this selection.")
            }
            let people = try await database.fetchPeople()
            let videoIDs = Set(ids.compactMap { sceneMap[$0]?.videoID })
            // Never a dub into the language the reel is already spoken in
            // (docs/Dub-All-Recipes-Plan.md): the run's options should have
            // left it out, and this is the last guard before paid voices
            // and lip sync.
            // Read as the run's options were (`ProjectLanguageResolver.spokenLanguage`:
            // the user's choice, the active transcript, detection, the
            // project's one language), and one only when every source agrees.
            // Only the clips heard count: a layout block's other areas are
            // muted (`areaClips`), so their videos' languages are not the
            // reel's and must not make it look mixed.
            var spokenCodes = Set<String>()
            var runLanguages: ProjectLanguages?
            if askedTargets.contains(where: \.isDub) {
                var project: ProjectRecord?
                if let id = options.projectID { project = try await database.fetchProjects().first { $0.id == id } }
                // The editing defaults the store resolves with (`AppStore.resolvedLanguages`).
                var resolving = profile
                resolving.editing = editing
                let languages = ProjectLanguageResolver.resolve(project: project?.languages, profile: resolving)
                runLanguages = languages
                let audibleVideoIDs = Set(selection.clips.compactMap { sceneMap[$0.sceneID]?.videoID })
                spokenCodes = Set(try await database.runSpokenLanguages(videoIDs: audibleVideoIDs.sorted(), project: languages))
            }
            let kept = LanguageTarget.droppingSpoken(askedTargets, spokenCodes: spokenCodes)
            for code in kept.dropped {
                emit("\(DubLanguageChoices.languageName(code)): not dubbed or lip-synced, the reel is already spoken in it")
            }
            var keptTargets = kept.targets
            // Muted source sound leaves no speech to dub: each dub could only
            // fail after its paid preparation. The original renders.
            if requested.muteSource, keptTargets.contains(where: \.isDub) {
                emit("Dub: skipped, this reel mutes the source sound, so there is no speech to dub")
                keptTargets = [.native]
            }
            let targets = keptTargets
            let runIncludesDub = targets.contains(where: \.isDub)
            let targetOptions = targets.map { LanguageTarget.options(requested, for: $0, runIncludesDub: runIncludesDub) }
            options = targetOptions[0]
            let fightResearch = options.useFightResearch
                ? try await database.fetchFightResearch().filter { videoIDs.contains($0.videoID) } : []
            // A rough cut times its pauses from the final reel's options when
            // it has contact pauses or saved drawings that pause it.
            var drawingsBySource: [String: [Telestration]]?
            var pausesRequested = WizardStrikePauses.contactsRequested(options)
            if !pausesRequested, pauseEligibilityOptions != nil, options.drawnPauses != false {
                let found = try await WizardStrikePauses.drawings(plan: selection, sceneMap: sceneMap, database: database)
                drawingsBySource = found
                pausesRequested = found.values.contains { !$0.isEmpty }
            }
            let originalTiming = pausesRequested ? pauseEligibilityOptions : nil
            var timingOptions = WizardStrikePauses.eligibilityOptions(options, original: originalTiming)
            if timingOptions.formatPreset == ReelRecipe.podcastHighlights.id { timingOptions.formatPreset = "podcast" }
            timingOptions = timingOptions.neutralized(for: ReelRecipe.recipe(id: timingOptions.formatPreset) ?? .custom)
            let music = timingOptions.useMusic ? Self.availableMusic(inFolder: timingOptions.musicFolder) : []
            var plan = options.formatPreset == "podcast" ? selection
                : WizardPlanRules.applyPacing(plan: selection, pacing: options.pacing)
            plan.transitions = WizardStrikePauses.renderTransitions(plan: plan, options: timingOptions)
            var roughTransitions = originalTiming != nil
                ? WizardStrikePauses.renderTransitions(plan: plan, options: options) : nil
            let sparesFinal = WizardPlanRules.choosesEffects(timingOptions.transitionChoice) && timingOptions.drawnPauses != false
            let sparesRough = roughTransitions != nil
                && WizardPlanRules.choosesEffects(options.transitionChoice) && options.drawnPauses != false
            if sparesFinal || sparesRough {
                // Random or a mix must not pick an effect that drops a clip's drawing.
                // Each transition list is spared by the options that drew it.
                let drawings: [String: [Telestration]]
                if let drawingsBySource { drawings = drawingsBySource } else {
                    drawings = try await WizardStrikePauses.drawings(plan: plan, sceneMap: sceneMap, database: database)
                }
                let drawn = WizardStrikePauses.drawnClips(plan: plan, sceneMap: sceneMap, drawings: drawings)
                plan.transitions = WizardStrikePauses.sparingDrawings(plan.transitions, drawn: drawn, options: timingOptions)
                roughTransitions = roughTransitions.map {
                    WizardStrikePauses.sparingDrawings($0, drawn: drawn, options: options)
                }
            }
            plan.musicName = nil
            plan.musicVolume = min(5, max(1, profile.defaultMusicVolume ?? 3))
            if timingOptions.useMusic {
                if let chosen = timingOptions.musicTrack, music.contains(where: { $0.name == chosen }) {
                    plan.musicName = chosen
                } else {
                    // Probes are memoized per file, so only a launch's first
                    // reel pays for these; a few at a time, not one by one.
                    let tracks: [(name: String, duration: Double)] = try await BoundedConcurrency.map(music, limit: 4) { _, track in
                        try Task.checkCancellation()
                        return (track.name, await FFmpeg.duration(of: track.url))
                    }
                    try Task.checkCancellation()
                    let duration = plan.clips.reduce(0.0) { $0 + ($1.end - $1.start) / max(0.1, $1.speed) }
                    plan.musicName = WizardPlanRules.musicTrack(folder: timingOptions.musicFolder,
                                                               tracks: tracks, duration: duration)
                }
            }
            plan = WizardPlanRules.overlayStyle(plan: plan, style: options.pinnedOverlayTemplate ?? options.overlayStyle,
                                                overridesLowerThirds: options.pinnedOverlayTemplate != nil)
            for index in plan.clips.indices where plan.clips[index].overlayStyle != "lower-third" {
                plan.clips[index].overlayAnimation = options.overlayAnimation
                    .flatMap { WizardTextStyle.animations.contains($0) ? $0 : nil }
                plan.clips[index].overlayPlacement = options.overlayPlacement
                    .flatMap { WizardTextStyle.placements.contains($0) ? $0 : nil }
            }
            if options.nameTagsOnly == true { plan = WizardPlanRules.nameTagsOnly(plan: plan) }
            plan = WizardNameTags.renderPlan(plan, options: options)
            // Tag text and caption translation read the same plan and wait on
            // separate model calls: they run side by side.
            let preparing = plan
            // Every language's captions, once per caption language, over the
            // clips that version plays.
            var captionLanguages = Set<String>()
            let translating = zip(targets, targetOptions).filter {
                preparing.ownClips($0) != nil || captionLanguages.insert($1.effectiveCaptionLanguage ?? "").inserted
            }
            async let translated: Void = WizardTiming.measure("caption translation", emit: emit, minimumSeconds: 0.05) {
                for (target, languageOptions) in translating {
                    try await self.prepareCaptionTranslations(plan: preparing.version(target), options: languageOptions, sceneMap: sceneMap,
                                                              database: database, emit: emit)
                }
            }
            let tagFields = try await WizardTiming.measure("tag text", emit: emit, minimumSeconds: 0.05) {
                try await prepareTagText(plan: preparing, options: options, profile: profile,
                                         sceneMap: sceneMap, database: database, writeMissing: !tagTextPrepared, emit: emit)
            }
            try await translated
            // Under a dub the original speech is ducked and the lines are timed
            // to the clips, so cutting fillers would only shorten dubbed lines.
            // A rough cut has no dub of its own; it follows the final reel's.
            // Every language of a run with a dub shares the dub's cuts.
            let dubbed = options.dubbedRun || (pauseEligibilityOptions?.dubbedRun ?? false)
            if options.removeFillerWords == true, dubbed {
                emit(targets.count > 1 ? "Filler words: not cut, because this run includes a dub"
                                       : "Filler words: not cut on a dubbed reel")
            }
            if options.removeFillerWords == true, !dubbed {
                // WizardEngine is an actor: transcript decoding and the pure rules
                // stay off MainActor, including podcast/Express selections.
                var spans: [Int64: [ClosedRange<Double>]] = [:]
                for videoID in Set(plan.clips.compactMap { sceneMap[$0.sceneID]?.videoID }).sorted() {
                    try Task.checkCancellation()
                    spans[videoID] = FillerCutRules.spans(rows: try await database.fetchTranscripts(videoID: videoID))
                }
                let split = FillerCutRules.split(plan, spans: spans, sceneVideo: sceneMap.mapValues(\.videoID))
                plan = split.plan
                roughTransitions = roughTransitions.map { split.expandingTransitions($0) }
                emit(split.cutsApplied == 0 ? "Filler words: none found"
                    : String(format: "Filler words: cut %d (−%.1f s)", split.cutsApplied, split.secondsRemoved))
            } else if plan.clips.contains(where: { $0.continuesPrevious == true }) {
                // A recorded plan that was already cut, rendered again with the
                // option off: its joins stay hard cuts.
                plan.transitions = FillerCutRules.cutJoins(plan.transitions, clips: plan.clips)
                roughTransitions = roughTransitions.map { FillerCutRules.cutJoins($0, clips: plan.clips) }
            }
            // Beats snap after filler cuts, which would otherwise shift every
            // later cut off its beat.
            if options.formatPreset != "podcast" {
                plan = await snapCutsToBeats(plan, music: music, sceneMap: sceneMap, emit: emit)
            }
            // Measurement is a recording pass. Rendering only reads its synced
            // spans, and a database failure must not prevent a reel rendering.
            do {
                var gaze: [Int64: [GazeSpanRecord]] = [:]
                var separateFeeds: [Int64: Bool] = [:]
                for videoID in Set(plan.clips.compactMap { sceneMap[$0.sceneID]?.videoID }).sorted() {
                    guard try await database.gazeMeasured(videoID: videoID, meterVersion: GazeMeter.meterVersion),
                          let video = try await database.gazeRecording(videoID: videoID),
                          GazeAnalysis.supports(video) else { continue }
                    gaze[videoID] = try await database.fetchGazeSpans(videoID: videoID)
                    separateFeeds[videoID] = GazeAnalysis.usesSeparateFeeds(video)
                }
                for (index, clip) in plan.clips.enumerated() {
                    guard clip.end > clip.start, let videoID = sceneMap[clip.sceneID]?.videoID,
                          let spans = gaze[videoID] else { continue }
                    let summary = GazeReport.summary(spans, range: clip.start...clip.end,
                                                     separateFeeds: separateFeeds[videoID] ?? false)
                    if let line = summary.line(clipNumber: index + 1) { emit(line) }
                }
            } catch {
                emit("Gaze: stored measurement unavailable (\(error.localizedDescription))")
            }
            let pauseEligibility = WizardStrikePauses.Eligibility(plan: plan, options: timingOptions)
            if let roughTransitions {
                plan.transitions = roughTransitions
                if !options.useMusic { plan.musicName = nil }
            }
            // Exercise the prepared render plan in tests without encoding or calling caption AI.
            if let renderPlan {
                try await renderPlan(plan, options)
                return nil
            }
            var brollCache = WizardPodcastBRoll.Cache()
            var share = LanguageShare()
            // Open in Editor: the document assemble would build and render, cards
            // encoded where it points, and no video. One language: the first.
            if let editorSink {
                emit("Preparing the editable timeline...")
                let scratch = try await render.makeScratchDirectory()
                defer { try? FileManager.default.removeItem(at: scratch) }
                if let first = targets.first { plan = plan.version(first) }
                var prepared = try await prepareLanguage(plan: &plan, name: targets.first?.label ?? "Dub", options: options,
                    profile: profile, database: database, sceneMap: sceneMap, brollCache: &brollCache, batchID: batchID,
                    scratch: scratch, pauseEligibility: pauseEligibility, share: &share, emit: emit)
                do {
                    try await materializeCards(prepared)
                    try await clearOverlayOverlaps(&prepared, voice: nil, options: options, database: database,
                                                   sceneMap: sceneMap, scratch: scratch, emit: emit)
                    Self.removeIfEmpty(prepared.cards)
                    try await editorSink(prepared.document)
                } catch {
                    try? FileManager.default.removeItem(at: prepared.cards)
                    throw error
                }
                return nil
            }
            emit("Phase 3: Assembling the approved cuts...")
            let renders = try await assembleLanguages(plan: plan, music: music, targets: targets,
                targetOptions: targetOptions, runIncludesDub: runIncludesDub, spokenLanguages: runLanguages,
                profile: profile, database: database, sceneMap: sceneMap,
                brollCache: &brollCache, share: &share, batchID: batchID, selectionTakeID: takeID,
                pauseEligibility: pauseEligibility, emit: emit)
            for item in renders {
                if options.requestedFraming.subject == .auto,
                   let provenance = plan.framingProvenance {
                    try await database.recordOutputRole(id: item.result.recordID, role: "Camera focus", provenance: provenance)
                }
                for field in tagFields + preparedTagFields {
                    if let provenance = field.provenance {
                        try await database.recordOutputRole(id: item.result.recordID,
                            role: "Name tag text · \(field.personKey) · \(field.field)", provenance: provenance)
                    }
                }
                // The reel is playable now; traits, the report and the
                // presentation critique only annotate it.
                emit("VIDEO:\(item.result.url.lastPathComponent):\(item.result.duration.formatted(.number.precision(.fractionLength(1))))")
            }
            let lead = renders[0]
            let siblings = Array(renders.dropFirst())
            // Everything after the file exists needs only its own log sink:
            // Express runs it while the next reel renders. The language
            // versions share the first one's traits and critique.
            let finish: WizardReelBatch.Finish = { [self] rawEmit in
                let emit: @Sendable (String) -> Void = { line in
                    recorder.append(line)
                    rawEmit(line)
                }
                try await RenderContext.$transitions.withValue(editing.transitions) {
                try await RenderContext.$settings.withValue(lead.options.renderSettings) {
                    // The critique reads the clips this version really plays.
                    var leadPlan = plan
                    leadPlan.clips = lead.clips
                    try await self.finishReel(result: lead.result, plan: leadPlan, selection: selection, takeID: takeID,
                                              options: lead.options, profile: profile, database: database,
                                              scenes: scenes, sceneMap: sceneMap, music: music, people: people,
                                              fightResearch: fightResearch,
                                              recorder: recorder, emit: emit)
                    try await self.finishLanguageSiblings(siblings, lead: lead.result, plan: plan, selection: selection,
                                                          takeID: takeID, profile: profile, database: database,
                                                          scenes: scenes, sceneMap: sceneMap, music: music, people: people,
                                                          fightResearch: fightResearch, recorder: recorder, emit: emit)
                }
                }
            }
            if deferFinish { return finish }
            try await finish(rawEmit)
            return nil
        }
        }
        }
    }

    /// The Instagram post text for a rendered video, written on demand. The
    /// prompt is rebuilt from the saved take's plan when the video has one
    /// (rationale, headline, music), else from the record's rationale; a
    /// `note` and the previous text turn it into a rewrite. The result is
    /// stored on the record, with its output role and the traits' caption
    /// fields refreshed, and returned.
    func writePostText(video: GeneratedVideoRecord, note: String?, options: WizardOptions,
                       profile: BrandProfile, database: Database,
                       emit: @escaping @Sendable (String) -> Void) async throws -> AIResponse {
        // A dub version's post text is the original's, translated: written
        // once for the reel, then once per language.
        let steering = !(note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        if !steering, video.caption.isEmpty, let code = video.language,
           let lead = try? await database.languageSiblings(of: video).first, lead.id < video.id,
           lead.language?.caseInsensitiveCompare(code) != .orderedSame {
            var original = lead.caption
            if original.isEmpty {
                original = try await writePostText(video: lead, note: nil, options: options, profile: profile,
                                                   database: database, emit: emit).text
            }
            emit("Post text — translating the original's into \(DubLanguageChoices.languageName(code))")
            let response = try await WizardTiming.measure("post text", emit: emit) {
                try await ai.call(prompt: DubOverlayTranslation.postTextPrompt(original, language: code),
                                  task: .translate, timeout: 60, log: emit)
            }
            let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            try await database.updateGeneratedCaption(id: video.id, caption: text,
                                                      provider: response.provider, model: response.model)
            emit("Post text written for \(video.filename)")
            return response
        }
        var plan = WizardPlan(targetDuration: video.duration, rationale: video.rationale ?? "", musicName: nil,
                              musicVolume: 0, clips: [], transitions: [], headline: nil, introTitle: nil, fileName: nil)
        if let takeID = video.selectionTakeID, let take = try? await database.wizardSelectionTake(id: takeID) {
            plan = take.plan
            if plan.rationale.isEmpty, let rationale = video.rationale { plan.rationale = rationale }
        }
        let sceneIDs = SceneReferences.ids(in: plan).union(SceneReferences.ids(in: video.timelineJSON))
        let scenes = sceneIDs.isEmpty ? [] : ((try? await database.fetchScenes(ids: sceneIDs)) ?? [])
        let tags = Array(Set(scenes.flatMap(\.tags))).sorted()
        let people = (try? await database.fetchPeople()) ?? []
        let videoIDs = Set(scenes.map(\.videoID))
        let research = options.useFightResearch && !videoIDs.isEmpty
            ? ((try? await database.fetchFightResearch()) ?? []).filter { videoIDs.contains($0.videoID) } : []
        var prompt = captionPrompt(profile: profile, plan: plan, duration: video.duration, tags: tags,
            fightResearch: research,
            captionStyleReference: options.templateJSON.flatMap { AIResponseParser.jsonObject(from: $0) }?["caption_style"] as? String,
            benchmarks: options.accountBenchmarks, localHashtags: options.localHashtags, people: people)
        let steer = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !video.caption.isEmpty || !steer.isEmpty {
            prompt += "\n\nThis is a rewrite."
            if !video.caption.isEmpty { prompt += " The previous caption was:\n\(video.caption)\n" }
            if !steer.isEmpty { prompt += "The user asks for this change, which outranks everything above: \(steer)\n" }
            prompt += "Write a fresh caption; do not repeat the previous one."
        }
        emit(steer.isEmpty ? "Post text — asking the model" : "Post text — asking the model: \(steer)")
        let response = try await WizardTiming.measure("post text", emit: emit) {
            try await ai.call(prompt: prompt, task: .captions, timeout: 60, log: emit)
        }
        try await database.updateGeneratedCaption(id: video.id, caption: response.text,
                                                  provider: response.provider, model: response.model)
        if options.localHashtags {
            var provenance = response.provenance
            provenance.technique = "hashtag-candidates"
            try await database.recordOutputRole(id: video.id, role: "Captions", provenance: provenance)
        }
        emit("Post text written for \(video.filename)")
        return response
    }

    private func finishReel(result: AssemblyResult, plan: WizardPlan, selection: WizardPlan, takeID: Int64?,
                            options: WizardOptions, profile: BrandProfile, database: Database,
                            scenes: [SceneRecord], sceneMap: [Int64: SceneRecord],
                            music: [(name: String, url: URL)], people: [PersonRecord],
                            fightResearch: [FightResearchRecord],
                            recorder: LogRecorder,
                            emit: @escaping @Sendable (String) -> Void) async throws {
        // The post text is written on demand later (writePostText) and
        // updates the traits' caption fields then; the critique and the
        // critic brief read the traits next.
        await WizardTiming.measure("reel traits", emit: emit) {
            await ReelTraitRecording.record(url: result.url, id: result.recordID, database: database,
                document: result.document, scenes: Array(sceneMap.values), caption: nil, log: emit)
        }

        let inputs = PlanningInputs(research: [:], scenes: scenes, sceneMap: sceneMap, music: music,
                                    signals: .init(), people: people, fightResearch: fightResearch)
        try await WizardTiming.measure("run report", emit: emit) {
            writeRunReport(for: result, profile: profile, options: options, inputs: inputs, plan: plan,
                planPrompt: "Saved selection\(takeID.map { " · take:\($0)" } ?? "")",
                planResponse: String(decoding: try JSONEncoder().encode(selection), as: UTF8.self),
                planAttribution: (plan.provenance?.provider ?? "unknown", plan.provenance?.model),
                caption: nil, logLines: recorder.lines(), sceneMap: sceneMap, emit: emit)
        }
        // Presentation review annotates the output; content scores belong to the take.
        if options.critiqueLoop {
            emit("\nPhase 4: Presentation critique...")
            do {
                let brief = try await CriticBriefContext.loadForRun(database: database, profile: profile,
                    generatedID: result.recordID, ai: ai, emit: emit)
                let critique = try await ReelCritic.critique(video: result.url, duration: result.duration,
                    plan: plan, sceneMap: sceneMap, options: options, profile: profile, attempt: 1,
                    previous: [], ai: ai, emit: emit, database: database, generatedID: result.recordID,
                    brief: brief?.brief, referenceFrames: brief?.frames ?? [], scope: .presentation)
                let json = String(decoding: try JSONEncoder().encode(critique), as: UTF8.self)
                try await database.updateGeneratedCritique(id: result.recordID, critiqueJSON: json)
                emit("Critique: \(critique.score)/100 — \(critique.summary)")
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                emit("Critique failed (\(error.userMessage)) — keeping the rendered reel.")
            }
        }
        emit("Video complete! \(result.url.lastPathComponent)")
    }

    nonisolated static func versionLimit(options: WizardOptions) -> Int {
        options.critiqueLoop ? min(5, max(2, options.critiqueMaxVersions)) : 1
    }

    /// The renderer and judge are injectable at the expensive boundaries so tests
    /// exercise the real take, proxy-path and score persistence without encoding.
    typealias ProxyRenderer = @Sendable (WizardPlan, [Int64: SceneRecord], WizardOptions) async throws -> MultitrackRenderer.RenderResult
    typealias ContentReviewer = @Sendable (URL, Double, WizardSelectionTake, [ReelCritique]) async throws -> ReelCritique

    /// Automatic composes step 1's proxy loop with exactly one step 2 render.
    func runAutomatic(options: WizardOptions, profile: BrandProfile, database: Database,
                      languages: [LanguageTarget]? = nil,
                      emit: @escaping @Sendable (String) -> Void,
                      renderTake: (@Sendable (WizardSelectionTake, WizardOptions) async throws -> Void)? = nil,
                      renderProxy: ProxyRenderer? = nil, reviewContent: ContentReviewer? = nil) async throws {
        let context = await strikeHighlightContext(database)
        try await WizardStrikeHighlightContext.$current.withValue(context) {
            try await WizardStrikeHighlightSnapshot.$current.withValue(WizardStrikeHighlightSnapshot.current ?? WizardStrikeHighlightSnapshot()) {
                let options = options.neutralized(for: ReelRecipe.recipe(id: options.formatPreset) ?? .custom)
                let moments = try await findMoments(options: options, profile: profile, database: database, emit: emit)
                let best = try await iterateTakes(first: moments.take, options: options, profile: profile, database: database,
                    emit: emit, renderProxy: renderProxy, reviewContent: reviewContent)
                try Task.checkCancellation()
                emit("Making the reel from Take \(best.ordinal)...")
                let targets = languages ?? LanguageTarget.all(for: options)
                try await makeReel(take: best, options: options, profile: profile, database: database,
                    batchID: UUID().uuidString, languages: targets, emit: emit, renderTake: renderTake)
                emit(targets.count > 1 ? "\nAll done!" : "\nAll done! Generated 1 video")
            }
        }
    }

    /// Step 1 only: every attempt is a saved take, judged on a small proxy.
    /// A failed later attempt keeps the best completed take; cancellation propagates.
    func iterateTakes(first: WizardSelectionTake, options: WizardOptions,
                      profile: BrandProfile, database: Database,
                      emit: @escaping @Sendable (String) -> Void,
                      renderProxy: ProxyRenderer? = nil, reviewContent: ContentReviewer? = nil) async throws -> WizardSelectionTake {
        let context = if let current = WizardStrikeHighlightContext.current { current }
            else { await strikeHighlightContext(database) }
        return try await WizardStrikeHighlightContext.$current.withValue(context) {
            try await WizardStrikeHighlightSnapshot.$current.withValue(WizardStrikeHighlightSnapshot.current ?? WizardStrikeHighlightSnapshot()) {
                try await iteratePreparedTakes(first: first, options: options, profile: profile, database: database,
                    emit: emit, renderProxy: renderProxy, reviewContent: reviewContent)
            }
        }
    }

    private func iteratePreparedTakes(first: WizardSelectionTake, options: WizardOptions,
                                      profile: BrandProfile, database: Database,
                                      emit: @escaping @Sendable (String) -> Void,
                                      renderProxy: ProxyRenderer?, reviewContent: ContentReviewer?) async throws -> WizardSelectionTake {
        let maxVersions = Self.versionLimit(options: options)
        var take = first
        var best = first
        var critiques: [ReelCritique] = []
        var feedback: String?
        var brief: CriticBriefContext?
        var loadedBrief = false
        try await database.setBestWizardSelectionTake(selectionID: first.selectionID, takeID: first.id)
        guard options.critiqueLoop else { return first }

        for attempt in 1...maxVersions {
            try Task.checkCancellation()
            do {
                if attempt > 1 {
                    emit("\n══════ Take attempt \(attempt) — rebuilding from the content critique ══════")
                    let history = try await database.fetchWizardSelectionTakes(selectionID: first.selectionID)
                    take = try await findMoments(options: options, note: feedback, previousTakes: history,
                        profile: profile, database: database, emit: emit).take
                }
                let scenes = try await database.scenesForSavedPlan(take.plan, projectID: options.projectID)
                guard let plan = WizardSelectionRules.resolvedPlan(take.plan, scenes: scenes) else {
                    throw WizardSelectionError.footageChanged
                }
                let sceneMap = Dictionary(uniqueKeysWithValues: scenes.map { ($0.id, $0) })
                emit("Content critique: rendering proxy for Take \(take.ordinal)...")
                let proxy: MultitrackRenderer.RenderResult
                if let renderProxy {
                    proxy = try await renderProxy(plan, sceneMap, Self.proxyOptions(options))
                } else {
                    proxy = try await self.renderProxy(plan: plan, sceneMap: sceneMap, options: options,
                        profile: profile, database: database, emit: emit).0
                }
                defer { try? FileManager.default.removeItem(at: proxy.url) }
                // preview:true owns a temporary file. Move it into this profile's
                // cache before judging, so a failed judge still leaves a review proxy.
                let directory = Self.takeProxyDirectory(database: database)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let destination = directory.appendingPathComponent("take-\(take.id)-\(UUID().uuidString).mp4")
                try FileManager.default.moveItem(at: proxy.url, to: destination)
                do { try await database.updateWizardSelectionTakeProxy(id: take.id, path: destination.path) }
                catch { try? FileManager.default.removeItem(at: destination); throw error }
                // A re-reviewed take replaces its proxy: remove the superseded
                // file, only inside the proxy cache.
                if let old = take.proxyPath, old != destination.path {
                    let url = URL(fileURLWithPath: old).standardizedFileURL.resolvingSymlinksInPath()
                    if url.deletingLastPathComponent() == directory.standardizedFileURL.resolvingSymlinksInPath() {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                take.proxyPath = destination.path
                try Task.checkCancellation()
                let critique: ReelCritique
                if let reviewContent {
                    critique = try await reviewContent(destination, proxy.duration, take, critiques)
                } else {
                    if !loadedBrief {
                        brief = try await CriticBriefContext.loadForRun(database: database, profile: profile,
                            selectionID: first.selectionID, ai: ai, emit: emit)
                        loadedBrief = true
                    }
                    critique = try await ReelCritic.critique(video: destination, duration: proxy.duration,
                        plan: plan, sceneMap: sceneMap, options: options, profile: profile,
                        attempt: attempt, previous: critiques, ai: ai, emit: emit, database: database,
                        brief: brief?.brief, referenceFrames: brief?.frames ?? [], scope: .content)
                }
                let notes = ([critique.summary] + critique.issues + critique.notes).joined(separator: "\n")
                try await database.updateWizardSelectionTakeCritique(id: take.id, score: critique.score, notes: notes)
                take.criticScore = critique.score
                take.criticNotes = notes
                // First review replaces any stale score on a re-reviewed take;
                // equal fresh scores prefer the newer take, like Outputs ranking.
                if critiques.isEmpty || critique.score >= (best.criticScore ?? -1) { best = take }
                critiques.append(critique)
                try await database.setBestWizardSelectionTake(selectionID: first.selectionID, takeID: best.id)
                emit("Take \(take.ordinal): \(critique.score)/100 — \(critique.summary)")
                critique.issues.forEach { emit("  • issue: \($0)") }
                guard critique.regenerate else {
                    emit("The content critic is satisfied — no further takes.")
                    break
                }
                if attempt == maxVersions {
                    emit("The \(maxVersions)-take cap is reached. Best: Take \(best.ordinal), \(best.criticScore ?? 0)/100.")
                    break
                }
                let planJSON = String(decoding: try JSONEncoder().encode(take.plan), as: UTF8.self)
                feedback = WizardPlanRules.critiqueFeedbackBlock(critique, attempt: attempt, previousPlanJSON: planJSON)
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                emit("Content iteration stopped (\(error.userMessage)) — keeping Take \(best.ordinal).")
                // The first proxy can survive a judge failure without a score.
                if critiques.isEmpty, take.id == best.id { best = take }
                break
            }
        }
        try await database.setBestWizardSelectionTake(selectionID: first.selectionID, takeID: best.id)
        return best
    }

    /// Keep the winning proxy, but retain all take records and their scores.
    func discardOtherTakeProxies(selectionID: Int64, keeping takeID: Int64, database: Database) async throws {
        guard let selection = try await database.wizardSelection(id: selectionID),
              selection.bestTakeID == takeID else { throw WizardSelectionError.wrongSelection }
        let takes = try await database.fetchWizardSelectionTakes(selectionID: selectionID)
        let directory = Self.takeProxyDirectory(database: database).standardizedFileURL.resolvingSymlinksInPath()
        for take in takes where take.id != takeID {
            guard let path = take.proxyPath else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            // Persisted paths must never turn cache cleanup into arbitrary file deletion.
            guard url.deletingLastPathComponent() == directory else { continue }
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try await database.updateWizardSelectionTakeProxy(id: take.id, path: nil)
        }
    }

    nonisolated static func takeProxyDirectory(database: Database) -> URL {
        // Production databases live in data/profiles_db; scratch databases keep
        // their cache beside the fixture instead of touching the user's data.
        let parent = database.path.deletingLastPathComponent()
        let data = parent.lastPathComponent == "profiles_db" ? parent.deletingLastPathComponent() : parent
        return data.appendingPathComponent(".cache/wizard-takes", isDirectory: true)
            .appendingPathComponent(database.path.deletingPathExtension().lastPathComponent, isDirectory: true)
    }

    nonisolated static func proxyOptions(_ options: WizardOptions) -> WizardOptions {
        var proxy = options
        proxy.renderSettings.preset = .custom
        proxy.renderSettings.customWidth = max(240, options.renderSettings.width / 3)
        proxy.renderSettings.customHeight = max(240, options.renderSettings.height / 3)
        proxy.renderSettings.quality = .compact
        proxy.renderSettings.speechPolish = nil
        proxy.addCaptions = false
        proxy.enableTextOverlays = false
        proxy.useMusic = false
        proxy.muteSource = false
        return proxy
    }

    /// Shared with ReelModelScoring: the same timeline and preview renderer,
    /// reduced settings, source audio and no step-2 styling or generated output.
    func renderProxy(plan: WizardPlan, sceneMap: [Int64: SceneRecord], options: WizardOptions,
                             profile: BrandProfile, database: Database,
                             emit: @escaping @Sendable (String) -> Void) async throws -> (MultitrackRenderer.RenderResult, TimelineDocument) {
        let context = if let current = WizardStrikeHighlightContext.current { current }
            else { await strikeHighlightContext(database) }
        let options = Self.proxyOptions(options)
        var content = plan
        content.musicName = nil
        content.transitions = Array(repeating: "cut", count: max(0, content.clips.count - 1))
        for index in content.clips.indices {
            content.clips[index].textOverlay = nil
            content.clips[index].speakerIntroductions = []
        }
        let videos = try await database.fetchVideos(projectID: options.projectID)
        let sourceTypes = Dictionary(uniqueKeysWithValues: videos.compactMap { video in video.type.map { (video.id, $0) } })
        var paths = WizardStrikePauses.contactPaths(plan: plan, cuts: [:], sceneMap: sceneMap,
            sourceTypes: sourceTypes, options: options)
        if options.strikeHighlights == true { paths.formUnion(jobsSourcePaths(content, sceneMap: sceneMap)) }
        let markedStrikes = try await WizardStrikeHighlightContext.$current.withValue(context) {
            try await markPlannedStrikes(cutDocuments: [:], database: database,
                projectID: options.projectID, additionalPaths: paths, emit: emit)
        }
        let strikeHighlightTracks = markedStrikes.tracks
        var document = try await Self.timelineDocument(from: content, sceneMap: sceneMap,
            options: options, database: database, profile: profile,
            strikeHighlightTracks: strikeHighlightTracks, strikeContacts: markedStrikes.contacts,
            pauseEligibilityPlan: plan, log: emit)
        document.textOverlays = []
        for index in document.videoTrack.indices { document.videoTrack[index].captions = "none" }
        let proxy = try await MultitrackRenderer(render: render).render(document: document,
            scenes: Array(sceneMap.values), profile: profile, database: database, preview: true,
            strikeHighlightTracks: strikeHighlightTracks, emit: emit)
        return (proxy, document)
    }

    /// Thread-safe accumulating log — the run's full emit stream, replayed
    /// into the run report.
    private final class LogRecorder: @unchecked Sendable {
        private var storage: [String] = []
        private let lock = NSLock()

        func append(_ line: String) {
            lock.lock()
            storage.append(line)
            lock.unlock()
        }

        func lines() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    // MARK: - Run report

    /// Markdown debug report saved next to the rendered video: profile,
    /// every option, the verbatim planning prompt and model response, the
    /// validated plan with per-clip source details, caption, and the log —
    /// made to be handed to an AI along with "here's what's wrong".
    private func writeRunReport(for result: AssemblyResult,
                                profile: BrandProfile, options: WizardOptions,
                                inputs: PlanningInputs, plan: WizardPlan,
                                planPrompt: String, planResponse: String,
                                planAttribution: (provider: String, model: String?),
                                caption: String?, logLines: [String],
                                sceneMap: [Int64: SceneRecord],
                                emit: @Sendable (String) -> Void) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let formatter = ISO8601DateFormatter()

        func yesNo(_ value: Bool) -> String { value ? "yes" : "no" }

        var clipsTable = "| # | Scene | Source video | Range | Duration | Tags | Overlay |\n|---|---|---|---|---|---|---|\n"
        for (index, clip) in plan.clips.enumerated() {
            let scene = sceneMap[clip.sceneID]
            let overlay = clip.textOverlay.map { "\"\($0)\" (\(clip.overlayStyle ?? "default"), \(clip.overlayAnimation ?? "-"))" } ?? "—"
            clipsTable += "| \(index + 1) | #\(clip.sceneID) | \(scene?.videoFilename ?? "?") | "
                + String(format: "%.1f–%.1fs", clip.start, clip.end)
                + String(format: " | %.1fs | ", clip.end - clip.start)
                + (scene?.tags.prefix(6).joined(separator: ", ") ?? "?")
                + " | \(overlay) |\n"
        }

        let peopleLines = inputs.people.isEmpty ? "None detected yet." :
            inputs.people.map { "- \($0.displayName) (`\($0.tag)`): \($0.descriptor)" }.joined(separator: "\n")

        let report = """
        # Clip Builder — AI Wizard run report

        - **Video:** `\(result.url.lastPathComponent)` (\(String(format: "%.1f", result.duration))s final)
        - **Generated:** \(formatter.string(from: Date())) · Clip Builder \(version) (build \(build))
        - **Profile:** \(profile.profileName) · brand "\(profile.brandName)" · domain "\(profile.effectiveDomain)"
        - **Planning model:** \(planAttribution.provider) / \(planAttribution.model ?? "default")

        ## Issue description

        _Describe what is wrong with this reel here, then hand this whole file to an AI assistant working on the app._

        ## Options

        - Music: \(yesNo(options.useMusic)), mute source: \(yesNo(options.muteSource))
        - Captions: \(yesNo(options.addCaptions)), text overlays: \(yesNo(options.enableTextOverlays))
        - Wide footage: saved scene framing when available; automatic portrait crop otherwise
        - Target duration: \(options.targetDurationSeconds.map { "\($0)s" } ?? "model's choice")
        - Pinned overlay: \(options.pinnedOverlayTemplate ?? "none")\(options.pinnedOverlayText.map { ", text \"\($0)\"" } ?? "")
        - Analyze-batch filter: \(options.selectedRunIDs.isEmpty ? "all batches" : options.selectedRunIDs.sorted().map(String.init).joined(separator: ", "))
        - People filter: \(options.sourcePeople.isEmpty ? "everyone" : options.sourcePeople.joined(separator: ", "))
        - Reference template: \(options.templateLabel ?? "none")
        - Format preset: \(options.formatPreset) · watermark: \(yesNo(options.includeWatermark)), headline: \(yesNo(options.includeHeadline)), outro: \(yesNo(options.includeOutro))
        - AI instructions: \(options.aiInstructions.isEmpty ? "none" : options.aiInstructions)

        ## People registry at run time

        \(peopleLines)

        ## Validated plan

        - Target duration: \(String(format: "%.1f", plan.targetDuration))s planned, \(String(format: "%.1f", result.duration))s rendered
        - Music: \(plan.musicName ?? "none") (volume \(plan.musicVolume))
        - Transitions: \(plan.transitions.joined(separator: ", "))
        - Headline: \(plan.headline ?? "none") · Intro title: \(plan.introTitle ?? "none")
        - Rationale: \(plan.rationale)

        \(clipsTable)
        ## Caption

        \(caption ?? "_caption generation failed_")

        ## Planning prompt (verbatim)

        ~~~~
        \(planPrompt)
        ~~~~

        ## Model response (verbatim)

        ~~~~
        \(planResponse)
        ~~~~

        ## Run log for this video

        ~~~~
        \(logLines.joined(separator: "\n"))
        ~~~~
        """

        let reportURL = result.url.deletingPathExtension().appendingPathExtension("md")
        do {
            try report.write(to: reportURL, atomically: true, encoding: .utf8)
            emit("Run report saved: \(reportURL.lastPathComponent)")
        } catch {
            emit("Could not save the run report: \(error)")
        }
    }

    // MARK: - House style distillation

    /// Distill a house style from EVERY cached reel template analysis,
    /// weighted by each reel's performance stats — the always-on aggregate
    /// the plan prompt injects on every run (a picked reference template
    /// still outranks it). Merge semantics: patterns the new pass still
    /// supports survive, new ones join, contradictions resolve toward the
    /// better-performing reels.
    func distillHouseStyle(database: Database, existing: String,
                           emit: @escaping @Sendable (String) -> Void) async throws -> AIOutcome<String> {
        let templates = try await database.fetchAllIGTemplates()
        guard !templates.isEmpty else {
            throw AIError.notConfigured("No analyzed reels yet — analyze some Instagram reels first (Instagram → open a reel → Analyze Reel), then distill.")
        }
        emit("Distilling house style from \(templates.count) analyzed reel(s)...")
        let entries = templates.prefix(30).map { entry -> String in
            var block = entry.templateJSON
            if let statsJSON = entry.statsJSON, let data = statsJSON.data(using: .utf8),
               let stats = try? JSONDecoder().decode(IGStats.self, from: data) {
                block += "\nPERFORMANCE: \(ReelPerformance.label(stats, duration: 0))"
            }
            return block
        }.joined(separator: "\n\n---\n\n")
        let existingBlock = existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "" : """

            ## CURRENT HOUSE STYLE (merge: keep rules the reels still support, sharpen wording, add what they newly teach, drop only on contradiction)
            \(existing)
            """
        let prompt = """
        You are distilling a combat-sports Instagram channel's HOUSE STYLE from structural analyses of the reels its editor studies. Each block below is one analyzed reel (JSON) — reels with a PERFORMANCE line performed measurably; weight their patterns more heavily.

        ## ANALYZED REELS
        \(entries)
        \(existingBlock)
        Produce the house style as plain text with EXACTLY these five sections, each a header line followed by 2-4 "- " bullets of concrete, checkable rules (no vague advice):
        HOOK: (typical hook types and first-2-second choices)
        DURATION & PACING: (duration band, cuts/min, cut rhythm)
        STRUCTURE: (typical phase arc)
        TEXT & OVERLAYS: (usage, style, casing, placement)
        MUSIC & AUDIO: (music role vs source audio)

        Return ONLY that text — no preamble, no markdown fences, no JSON.
        """
        let response = try await ai.call(prompt: prompt, task: .distill, timeout: 180, log: emit)
        let style = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !style.isEmpty else { throw AIError.emptyResponse("house style distillation") }
        return AIOutcome(value: style, provenance: response.provenance)
    }

    // MARK: - Lessons distillation

    /// Compress everything the user has said about past generations into at
    /// most 10 imperative style rules, replacing the previous machine-learned
    /// set (pinned rules are user-owned and untouched). Returns the new count.
    func distillLessons(database: Database, emit: @escaping @Sendable (String) -> Void) async throws -> Int {
        let learningFingerprint = try await database.learnedFeedbackFingerprint()
        // Wider windows than a generation prompt: distillation is rare and
        // benefits from the full history.
        let reviews = (try? await database.fetchReviewSummaries(limit: 50)) ?? []
        let preferences = (try? await database.fetchPreferences(limit: 50)) ?? []
        let feedback = (try? await database.fetchAllFeedback()) ?? []
        let lessons = (try? await database.fetchLessons()) ?? []
        guard !reviews.isEmpty || !preferences.isEmpty || !feedback.isEmpty else {
            throw AIError.notConfigured("Nothing to distill yet — review a few generated videos first.")
        }

        emit("Distilling lessons from \(reviews.count) review(s), \(preferences.count) A/B choice(s), "
             + "\(feedback.count) feedback note(s)...")
        let current = lessons.filter { !$0.pinned }
        let pinned = lessons.filter(\.pinned)
        let prompt = """
        You are distilling a user's reactions to AI-generated Instagram reels into a compact set of editing rules ("lessons") that all future generations must follow.

        ## Structured Reviews (newest first; verdict per video, per aspect, per clip)
        \(reviews.isEmpty ? "None." : reviews.map(reviewLines).joined(separator: "\n"))

        ## A/B Choices (the user picked one variation over another)
        \(preferences.isEmpty ? "None." : preferences.map(HookVariantBuilder.preferenceLine).joined(separator: "\n"))

        ## Free-Text Feedback (newest first)
        \(feedback.isEmpty ? "None." : feedback.map { "- \"\($0.feedback)\"" }.joined(separator: "\n"))

        ## Current Lessons (your previous output — carry over the ones still supported)
        \(current.isEmpty ? "None." : current.map { "- \($0.text)" }.joined(separator: "\n"))

        ## Pinned Rules (user-authored — do NOT duplicate or contradict these)
        \(pinned.isEmpty ? "None." : pinned.map { "- \($0.text)" }.joined(separator: "\n"))

        Instructions:
        - Produce AT MOST 10 lessons. Each is ONE imperative sentence a video editor can act on (e.g. "Open with the single most explosive moment, never a wide establishing shot").
        - Only state lessons the signals support; prefer patterns that recur. A one-off complaint becomes a lesson only when emphatic.
        - Newer signals outrank older ones when they conflict.
        - "evidence" is a terse justification, e.g. "flagged in 3 reviews" or "won 2 A/B picks".

        Return ONLY JSON: {"lessons": [{"text": "...", "evidence": "..."}]}
        """

        let response = try await ai.call(prompt: prompt, task: .distill, timeout: 180, log: emit)
        guard let object = AIResponseParser.jsonObject(from: response.text),
              let rawLessons = object["lessons"] as? [[String: Any]] else {
            throw AIError.emptyResponse("lesson distillation (unparseable JSON)")
        }
        let distilled = rawLessons.prefix(10).compactMap { raw -> (text: String, evidence: String)? in
            guard let text = (raw["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return (text, (raw["evidence"] as? String) ?? "")
        }
        try await database.replaceLearnedLessons(distilled, provenance: response.provenance)
        if let learningFingerprint {
            try await database.setDriveSetting("learnedDistilledFeedback", value: learningFingerprint)
        }
        LearnedCache.invalidate()
        return distilled.count
    }

    // MARK: - Builder pre-fill

    nonisolated static func podcastTrimPoints(segments: [TranscriptSegment], turns: [SpeakerTurn],
                                              scene: SceneRecord) -> [Double] {
        PodcastExchangeSegmenter.sentenceSegments(segments, turns: turns)
            .filter { $0.end > scene.startTime && $0.end < scene.endTime }
            .map(\.end)
    }

    nonisolated static func podcastScenes(_ scenes: [SceneRecord], log: (String) -> Void) -> [SceneRecord] {
        let podcasts = scenes.filter { $0.tags.contains("podcast") }
        let highlights = podcasts.filter { $0.tags.contains("reel-highlight") }
        if highlights.isEmpty {
            log("No highlighted podcast scenes; falling back to all podcast scenes (\(podcasts.count))")
            return podcasts
        }
        return highlights
    }

    /// Map a validated plan onto a Builder timeline document: sequential clips
    /// on track 0 with planner transitions as transIn, music spanning the
    /// whole timeline, per-clip text overlays. No rendering — the user edits
    /// from here. Framing and extraction share the same source geometry.
    nonisolated static func timelineDocument(from plan: WizardPlan,
                                             sceneMap: [Int64: SceneRecord],
                                             renderSettings: RenderSettings = RenderSettings(),
                                             pacing: EditPacing = EditPacing(),
                                             framing: Framing = Framing(),
                                             podcastCuts: [Int: TimelineDocument] = [:],
                                             videoTypes: [Int64: VideoType] = [:],
                                             pauseTimings: [Int: WizardStrikePauses.Timing] = [:]) -> TimelineDocument {
        var document = TimelineDocument()
        document.renderSettings = renderSettings
        document.pacing = pacing
        var cursor = 0.0
        for (cutIndex, clip) in plan.clips.enumerated() {
            guard let scene = sceneMap[clip.sceneID] else { continue }
            // Screen time — slow motion stretches it beyond the source span.
            let podcastCut = podcastCuts[cutIndex]
            let timing = pauseTimings[cutIndex] ?? WizardStrikePauses.timing(for: clip, contacts: [], seconds: nil)
            let duration = timing.outputDuration
            guard duration > 0 else { continue }

            var timelineClip = TimelineClip()
            timelineClip.sceneID = clip.sceneID
            timelineClip.videoFile = scene.videoPath
            timelineClip.sourceStart = clip.start
            timelineClip.sourceEnd = clip.end
            timelineClip.startTime = cursor
            timelineClip.duration = duration
            timelineClip.speed = clip.speed == 1 ? nil : clip.speed
            timelineClip.sceneFullDuration = (scene.duration * 10).rounded() / 10
            timelineClip.wide = scene.wide
            timelineClip.cropXFrac = scene.cropXFrac
            timelineClip.screenCrop = clip.screenCrop
            let resolved = FramingPlanner.resolve(framing: framing,
                context: FramingContext(scene: scene, range: clip.start...clip.end,
                    canvasAspect: renderSettings.aspectRatio, chosenSubject: plan.framing, type: videoTypes[scene.videoID]))
            WizardOrdinaryTimeline.apply(resolved, scene: scene, to: &timelineClip)
            if cutIndex > 0 {
                let name = plan.transitions[safe: cutIndex - 1] ?? "cut"
                timelineClip.transIn = name == "cut" ? nil : name
            }
            if let podcastCut {
                for var area in podcastCut.videoTrack {
                    area.startTime += cursor
                    // Pieces of one cut on the main track (VIP feed changes)
                    // share the cut's origin, so assembly pairs the cut's one
                    // extracted file with all of them.
                    if area.track == 0, !area.isCutaway {
                        area.originKey = timelineClip.originKey
                        if abs(area.startTime - cursor) < 0.000001 { area.transIn = timelineClip.transIn }
                    }
                    document.videoTrack.append(area)
                }
                for var overlay in podcastCut.textOverlays {
                    overlay.startTime += cursor
                    overlay.endTime += cursor
                    document.textOverlays.append(overlay)
                }
                for var block in podcastCut.cropBlocks {
                    block.startTime += cursor
                    document.cropBlocks.append(block)
                }
                for var overlay in podcastCut.imageOverlays {
                    overlay.startTime += cursor
                    overlay.endTime += cursor
                    document.imageOverlays.append(overlay)
                }
                for var block in podcastCut.overlayBlocks {
                    block.startTime += cursor
                    document.overlayBlocks.append(block)
                }
                document.trackCount = max(document.trackCount, podcastCut.trackCount)
                for track in 1..<max(1, podcastCut.trackCount) { document.trackSequential[track] = false }
            } else if case .composed(let layout, let areas, _) = resolved {
                for (track, area) in layout.areas.enumerated() where track < TimelineDocument.maxTracks {
                    for segment in areas where segment.areaID == area.id {
                        var piece = timelineClip
                        piece.uid = UUID()
                        piece.sceneID = segment.sourcePath == scene.videoURL.path ? scene.id : nil
                        piece.videoFile = segment.sourcePath
                        piece.track = track
                        piece.sourceStart = segment.start
                        piece.sourceEnd = segment.start + segment.duration
                        piece.startTime = cursor + (segment.timelineStart ?? 0) / clip.speed
                        piece.duration = segment.duration / clip.speed
                        piece.precision = .speech
                        piece.muted = track > 0
                        piece.cameraPath = nil
                        piece.cropXFrac = nil
                        piece.centerStage = false
                        piece.areaRegion = segment.region
                        piece.areaFocus = segment.focus
                        if case .static(let window) = segment.framing { piece.areaWindow = window ?? FreeCropRect() }
                        if track == 0 {
                            piece.framingProgramAudio = .init(path: scene.videoURL.path,
                                start: clip.start + (segment.timelineStart ?? 0), visualStart: segment.start)
                        }
                        document.videoTrack.append(piece)
                    }
                    document.trackCount = max(document.trackCount, track + 1)
                    document.trackSequential[track] = false
                }
            } else {
                document.videoTrack.append(timelineClip)
            }
            // A layout block's other areas become muted clips on their own
            // (free-form) tracks, stacked over the same slot.
            if podcastCut == nil, !resolved.isComposed, let layoutName = clip.layout {
                for (slot, areaClip) in clip.areaClips.enumerated() {
                    guard let areaScene = sceneMap[areaClip.sceneID] else { continue }
                    let track = min(TimelineDocument.maxTracks - 1, slot + 1)
                    var extra = TimelineClip()
                    extra.sceneID = areaClip.sceneID
                    extra.videoFile = areaScene.videoPath
                    extra.framingPlan = FramingPlanner.resolve(framing: framing,
                        context: FramingContext(scene: areaScene, range: areaClip.start...areaClip.end,
                            canvasAspect: renderSettings.aspectRatio, chosenSubject: plan.framing))
                    extra.sourceStart = areaClip.start
                    extra.sourceEnd = areaClip.end
                    extra.startTime = cursor
                    extra.duration = duration
                    extra.speed = timelineClip.speed
                    extra.sceneFullDuration = (areaScene.duration * 10).rounded() / 10
                    extra.wide = areaScene.wide
                    extra.cropXFrac = areaScene.cropXFrac
                    extra.track = track
                    extra.muted = true
                    extra.screenCrop = ScreenCropStore.reference(layout: layoutName, area: areaClip.area)
                    document.videoTrack.append(extra)
                    document.trackCount = max(document.trackCount, track + 1)
                    document.trackSequential[track] = false
                }
            }

            if let text = clip.textOverlay, !text.isEmpty {
                let (composition, isTemplate) = wizardPlanOverlay(for: clip, text: text)
                if isTemplate {
                    // A template overlay lands in the Builder as one block —
                    // the same unit the Builder's Overlay menu inserts.
                    var block = OverlayBlockItem()
                    block.name = clip.overlayStyle ?? "Overlay"
                    block.composition = composition
                    block.startTime = cursor
                    block.duration = duration
                    var local = TimelineDocument()
                    block.startTime = 0
                    block.duration = timing.plannedDuration
                    local.overlayBlocks = [block]
                    WizardStrikePauses.mapLayers(in: &local, timing: timing)
                    block = local.overlayBlocks[0]
                    block.startTime += cursor
                    document.overlayBlocks.append(block)
                } else if var overlay = composition.texts.first {
                    overlay.startTime = cursor
                    overlay.endTime = cursor + duration
                    let animation = clip.overlayAnimation ?? "fade"
                    if animation == WordRevealSchedule.animation {
                        // The Builder renders the extraction's progressive
                        // words and holds the full text to the cut's end;
                        // older readers see a fade in.
                        overlay.animation = animation
                        overlay.transIn = "fade"
                        overlay.transOut = "cut"
                    } else {
                        overlay.transIn = animation
                        overlay.transOut = "fade"
                    }
                    document.textOverlays.append(overlay)
                }
            }
            for var introduction in clip.speakerIntroductions {
                introduction.startTime = cursor + timing.outputTime(introduction.startTime)
                introduction.endTime = cursor + timing.outputTime(introduction.endTime)
                document.textOverlays.append(introduction)
            }
            cursor += duration
        }
        if let musicName = plan.musicName, cursor > 0 {
            var sound = SoundItem()
            sound.name = musicName
            sound.volume = min(5, max(1, plan.musicVolume))
            sound.startTime = 0
            sound.duration = pauseTimings.values.contains { !$0.pauses.isEmpty || $0.impactSplit } ? cursor : (cursor * 10).rounded() / 10
            document.soundTrack.append(sound)
        }
        if !document.cropBlocks.isEmpty { document.normalizeCropBlocks() }
        return document
    }

    /// Best-effort Builder document from the legacy flat timeline JSON
    /// (`[{type: music|transition|clip}, ...]`) that wizard renders stored
    /// before documents were persisted. Clips, order, transitions, and music
    /// survive; burned-in overlays and captions were never recorded and
    /// can't be recovered.
    nonisolated static func legacyTimelineDocument(fromFlat json: String,
                                                   scenes: [Int64: SceneRecord]) -> TimelineDocument? {
        guard let data = json.data(using: .utf8),
              let entries = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return nil
        }
        var document = TimelineDocument()
        var cursor = 0.0
        var pendingTransition: String?
        var music: (name: String, volume: Int)?
        for entry in entries {
            switch entry["type"] as? String {
            case "music":
                if let name = entry["name"] as? String, !name.isEmpty {
                    music = (name, (entry["volume"] as? NSNumber)?.intValue ?? 3)
                }
            case "transition":
                pendingTransition = entry["name"] as? String
            case "clip":
                guard let start = (entry["start"] as? NSNumber)?.doubleValue,
                      let end = (entry["end"] as? NSNumber)?.doubleValue, end > start else { continue }
                var clip = TimelineClip()
                clip.sceneID = (entry["id"] as? NSNumber)?.int64Value
                clip.videoFile = entry["video_file"] as? String
                clip.sourceStart = start
                clip.sourceEnd = end
                clip.startTime = cursor
                clip.duration = ((end - start) * 10).rounded() / 10
                if let sceneID = clip.sceneID, let scene = scenes[sceneID] {
                    clip.sceneFullDuration = (scene.duration * 10).rounded() / 10
                    clip.wide = scene.wide
                    clip.cropXFrac = scene.cropXFrac
                    if clip.videoFile?.isEmpty != false { clip.videoFile = scene.videoPath }
                }
                if !document.videoTrack.isEmpty {
                    clip.transIn = pendingTransition ?? "fade"
                }
                pendingTransition = nil
                document.videoTrack.append(clip)
                cursor += clip.duration
            default:
                continue
            }
        }
        guard !document.videoTrack.isEmpty else { return nil }
        if let music, cursor > 0 {
            var sound = SoundItem()
            sound.name = music.name
            sound.volume = min(5, max(1, music.volume))
            sound.startTime = 0
            sound.duration = (cursor * 10).rounded() / 10
            document.soundTrack.append(sound)
        }
        return document
    }

    // MARK: - Assembly

    /// Extracted clips must keep the same resolved joins as concatenate,
    /// including its default fade. Bumper joins keep their own transitions.
    /// Where each planned cut starts on the document's timeline, by its
    /// place in the jobs: the main track's cuts in order, one per origin
    /// (a cut split by a bumper counts once), after the intro card.
    /// The reel-wide overlays (the fixed overlay, an overlay watermark) as
    /// obstacles on each cut's clock, one list per job. Empty when nothing
    /// avoids, or the cuts' places on the reel are not known.
    nonisolated static func reelTextObstacles(_ blocks: [OverlayBlockItem], document: TimelineDocument, jobCount: Int,
                                              introCard: Bool, options: WizardOptions, profile: BrandProfile,
                                              scratch: URL) -> [[TextAvoidance.Obstacle]] {
        guard !blocks.isEmpty, TextAvoidanceOptions.anyAvoids(options) else { return [] }
        let starts = jobTimelineStarts(document: document, jobCount: jobCount, introCard: introCard)
        guard !starts.isEmpty else { return [] }
        let measure = OverlayMeasure(width: RenderEngine.outputWidth, height: RenderEngine.outputHeight,
                                     textStyles: profile.textStyles ?? [], scratch: scratch)
        let boxes = measure.boxes(of: blocks, within: 0...Double.greatestFiniteMagnitude)
        return starts.map { start in
            boxes.map { TextAvoidance.Obstacle(rect: $0.rect, start: $0.start - start, end: $0.end - start) }
                .filter { $0.end > 0 }
        }
    }

    nonisolated static func jobTimelineStarts(document: TimelineDocument, jobCount: Int, introCard: Bool) -> [Double] {
        let main = document.videoTrack.filter { $0.track == 0 && !$0.isCutaway && !$0.bumper }
            .sorted { $0.startTime < $1.startTime }
        var starts: [Double] = []
        var lastOrigin: String?
        for clip in main where clip.originKey != lastOrigin {
            starts.append(clip.startTime)
            lastOrigin = clip.originKey
        }
        let cuts = Array(starts.dropFirst(introCard ? 1 : 0).prefix(jobCount))
        return cuts.count == jobCount ? cuts : []
    }

    nonisolated static func preparedDocument(from document: TimelineDocument, clipURLs: [URL],
                                             transitions: [String]) -> TimelineDocument {
        var prepared = TimelineDocument()
        prepared.renderSettings = document.renderSettings
        prepared.dub = document.dub
        prepared.dubLines = document.dubLines
        let ordered = document.videoTrack.filter { $0.track == 0 && !$0.isCutaway }
            .sorted { $0.startTime < $1.startTime }
        // Consecutive pieces of one cut (a podcast cut's VIP feed changes) share
        // an origin and one extracted file: merge them into one placement.
        var main: [TimelineClip] = []
        for clip in ordered {
            if let last = main.last, !clip.bumper, !last.bumper, last.originKey == clip.originKey,
               abs(last.startTime + last.duration - clip.startTime) < 0.01 {
                main[main.count - 1].duration += clip.duration
                main[main.count - 1].sourceEnd = (main[main.count - 1].sourceEnd ?? 0) + clip.duration
                main[main.count - 1].transOut = clip.transOut
            } else {
                main.append(clip)
            }
        }
        var sourceIndex = 0
        // A cut split by a bumper keeps playing its one extracted file from
        // where the piece before the bumper stopped.
        var lastOrigin: String?
        var consumed: Double = 0
        for (index, clip) in main.enumerated() {
            if clip.bumper {
                prepared.videoTrack.append(clip)
                continue
            }
            let continues = clip.originKey == lastOrigin && sourceIndex > 0
            let fileIndex = continues ? sourceIndex - 1 : sourceIndex
            guard fileIndex < clipURLs.count else { continue }
            let offset = continues ? consumed : 0
            var normalized = TimelineClip()
            normalized.videoFile = clipURLs[fileIndex].path
            normalized.sourceStart = offset
            normalized.sourceEnd = offset + clip.duration
            normalized.duration = clip.duration
            normalized.startTime = clip.startTime
            // Joins between cuts only: a later piece of the same file (left
            // unmerged by a gap) gets no inter-cut transition from its sibling.
            let nextContinues = main[safe: index + 1].map { !$0.bumper && $0.originKey == clip.originKey } ?? false
            normalized.transIn = !continues && fileIndex > 0 && main[safe: index - 1]?.bumper != true
                ? (transitions[safe: fileIndex - 1] ?? "fade") : clip.transIn
            normalized.transOut = !nextContinues && fileIndex + 1 < clipURLs.count && main[safe: index + 1]?.bumper != true
                ? (transitions[safe: fileIndex] ?? "fade") : clip.transOut
            normalized.captions = "none"
            normalized.originKey = clip.originKey
            // The extracted movie contains the pauses already, but its final
            // assembly must still use planned durations rather than AAC tails.
            normalized.strikeImpactsFrozen = clip.strikeImpactsFrozen
            normalized.timedAssembly = clip.timedAssembly
            prepared.videoTrack.append(normalized)
            consumed = offset + clip.duration
            lastOrigin = clip.originKey
            if !continues { sourceIndex += 1 }
        }
        // Cutaways render in this pass with the whole frame, as before content
        // windows were recorded on the editable document.
        prepared.videoTrack += document.videoTrack.filter(\.isCutaway).map { clip in
            var clip = clip
            clip.contentWindow = nil
            return clip
        }
        // Main files already contain their marks; bumpers and cutaways never
        // get them. Only the editable document keeps the original switches.
        for index in prepared.videoTrack.indices { prepared.videoTrack[index].strikeHighlights = nil }
        return prepared
    }

    /// The reviewed dub lines each cut speaks, by the cut's position in the
    /// reel. A cut owns its main-lane pieces (one origin; a podcast cut's
    /// feed changes play other files under it) and, within its window, any
    /// other lane or cutaway. Matching by file instead gives a feed file no
    /// lines and gives a replayed range both plays' lines. Nil when the main
    /// lane does not hold exactly `cutCount` cuts.
    nonisolated static func dubLinesByCut(document: TimelineDocument, cutCount: Int) -> [[DubLine]]? {
        let main = document.videoTrack.filter {
            $0.track == 0 && !$0.isCutaway && !$0.bumper && !isWizardCard($0.videoFile ?? "")
        }.sorted { $0.startTime < $1.startTime }
        var runs: [(origin: String, window: Range<Double>)] = []
        for clip in main {
            let end = clip.startTime + clip.duration
            if let last = runs.last, last.origin == clip.originKey {
                runs[runs.count - 1].window = last.window.lowerBound..<max(last.window.upperBound, end)
            } else {
                runs.append((clip.originKey, clip.startTime..<max(clip.startTime, end)))
            }
        }
        guard runs.count == cutCount else { return nil }
        let owners = Dictionary(document.videoTrack.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        var result = Array(repeating: [DubLine](), count: cutCount)
        for line in document.dubLines ?? [] {
            guard let owner = owners[line.clipUID], !owner.muted, !owner.bumper else { continue }
            let position: Int?
            if owner.track == 0, !owner.isCutaway {
                position = runs.firstIndex { $0.origin == owner.originKey }
            } else {
                position = runs.firstIndex { $0.window.contains(owner.startTime + 0.001) }
            }
            if let position { result[position].append(line) }
        }
        return result
    }

    private struct AssemblyResult {
        var url: URL
        var duration: Double
        var recordID: Int64
        /// The rendered timeline, kept for the reel-trait pass that runs after the file exists.
        var document: TimelineDocument
    }

    /// How long the branded end card runs after the last clip.
    nonisolated static let outroCardSeconds = 2.5

    /// The end card is made only when it has a logo or a handle to show.
    nonisolated static func makesOutroCard(options: WizardOptions, profile: BrandProfile) -> Bool {
        options.includeOutro && (profile.logoURL != nil || !(profile.socials["instagram"]?.handle ?? "").isEmpty)
    }

    /// The Wizard's retained title/outro cards (and its brand layers) live
    /// under this folder; the Builder renderer keeps brand layers off them.
    nonisolated static var wizardCardsRoot: URL {
        SettingsStore.cacheDirectory.appendingPathComponent("wizard-cards", isDirectory: true)
    }

    nonisolated static func isWizardCard(_ path: String) -> Bool {
        path.hasPrefix(wizardCardsRoot.path + "/")
    }

    /// Tests only: receives the document `prepareAssembly` built inside
    /// `assemble`, before any encode; throwing stops the render there.
    @TaskLocal static var preparedDocumentProbe: (@Sendable (TimelineDocument) async throws -> Void)?
    @TaskLocal static var preparedCutsProbe: (@Sendable ([Int: TimelineDocument]) async throws -> Void)?

    /// Everything `assemble` decides before it encodes: the editable
    /// document (what the Builder opens and `timeline_json` stores), the
    /// per-cut extraction documents, and the burn-ins the extraction adds.
    private nonisolated struct PreparedAssembly {
        var plan: WizardPlan
        var recordedPlanJSON: String?
        /// The profile with the run's caption style applied.
        var profile: BrandProfile
        var captionStyle: CaptionStyle
        var people: [PersonRecord]
        var tagText: [String: String]
        var document: TimelineDocument
        var cutDocuments: [Int: TimelineDocument]
        var pauseTimings: [Int: WizardStrikePauses.Timing]
        var pauseJoins: WizardStrikePauses.Joins
        var strikeHighlightTracks: [String: [StrikeHighlightRules.Track]]
        var podcastCuts: [Int: TimelineDocument]
        var brandOverlays: [URL]
        var batchWatermark: [RenderEngine.ClipOverlay]
        var clipWatermark: [RenderEngine.ClipOverlay]
        var jobs: [(index: Int, clip: WizardPlanClip, scene: SceneRecord)]
        var contentBoxes: [Int: RenderEngine.ContentBox]
        var captionOrdinals: [String: Int]
        var cards: URL
        var introCard: URL?
        var outroCard: URL?
        var pendingCards: [(png: URL, output: URL, duration: Double)]
        var retainedCards: [(source: URL, destination: URL)]
        var bumperLog: [String]
        var cutaways: [TimelineClip]
        var finalOverlayBlocks: [OverlayBlockItem]
        /// The Express overlay among `finalOverlayBlocks`, when there is one.
        var fixedOverlayID: UUID?
        /// The dub as prepared (unreviewed unless `reviewsDub`), for the
        /// multi-language review before any version renders.
        var dubPrepared: DubPreparation.Prepared?
        /// The options the fixed overlay was built from, so a reviewed
        /// translation can rebuild it in place.
        var fixedOverlayOptions: WizardOptions
        var totalDuration: Double
    }

    /// What the language versions of one reel share inside `prepareAssembly`:
    /// the overlay words resolved once, the content boxes and the marked strikes.
    private struct LanguageShare {
        var overlayTextsResolved = false
        var contentBoxes: [Int: RenderEngine.ContentBox]?
        var markedStrikes: (paths: Set<String>, result: MarkedStrikes)?
    }

    /// Which language a render is, for its record and file name. `groupID`
    /// is set only in a run with a dub.
    nonisolated struct LanguageOutput: Sendable {
        var code: String? = nil
        var groupID: String? = nil
    }

    /// One rendered language version of a reel.
    private struct LanguageRender {
        var target: LanguageTarget
        var options: WizardOptions
        var result: AssemblyResult
        /// The clips this version plays: a dub's may differ from the plan's.
        var clips: [WizardPlanClip]
    }

    /// A language version prepared and waiting for its render.
    private struct PreparedLanguage {
        var target: LanguageTarget
        var options: WizardOptions
        var assembly: PreparedAssembly
        var scratch: URL
        var clips: [WizardPlanClip]

        func discard() {
            try? FileManager.default.removeItem(at: assembly.cards)
            try? FileManager.default.removeItem(at: scratch)
        }
    }

    /// The assembly of every language from one plan: the overlay words
    /// resolved once and translated per dub, each version prepared (B-roll,
    /// content boxes and strike marks shared), one dub review for every dub
    /// language, then the renders, the original first. With several
    /// languages a failed one is logged and the rest continue; Stop keeps
    /// what has rendered.
    private func assembleLanguages(plan: WizardPlan,
                                   music: [(name: String, url: URL)],
                                   targets: [LanguageTarget],
                                   targetOptions: [WizardOptions],
                                   runIncludesDub: Bool,
                                   spokenLanguages: ProjectLanguages? = nil,
                                   profile: BrandProfile,
                                   database: Database,
                                   sceneMap: [Int64: SceneRecord],
                                   brollCache: inout WizardPodcastBRoll.Cache,
                                   share: inout LanguageShare,
                                   batchID: String? = nil, selectionTakeID: Int64? = nil,
                                   pauseEligibility: WizardStrikePauses.Eligibility? = nil,
                                   emit: @escaping @Sendable (String) -> Void) async throws -> [LanguageRender] {
        let renderStarted = ContinuousClock.now
        emit("Wizard render start")
        defer {
            emit("Wizard render end; duration=\(renderStarted.duration(to: .now))")
            emit(WizardTiming.line("render", renderStarted.duration(to: .now)))
        }
        let several = targets.count > 1
        let groupID = runIncludesDub ? UUID().uuidString : nil
        let nativeCode = runIncludesDub && targets.contains(.native)
            ? await nativeLanguageCode(plan: plan, sceneMap: sceneMap, database: database, languages: spokenLanguages) : nil
        func name(_ target: LanguageTarget) -> String {
            target.dubLanguage.map(DubLanguageChoices.languageName)
                ?? nativeCode.map { "\(DubLanguageChoices.languageName($0)) (original)" } ?? "Original"
        }

        // The overlay's words: resolved once from the footage, then each dub's translation.
        var overlayWords: [LanguageTarget: [String]] = [:]
        var overlayReview: DubOverlayTexts?
        let base = targetOptions[0]
        if base.fixedOverlayTemplate != nil {
            let spoken = plan.clips.reduce(into: [Int64: [ClosedRange<Double>]]()) { spoken, clip in
                guard let scene = sceneMap[clip.sceneID], clip.end > clip.start else { return }
                spoken[scene.videoID, default: []].append(clip.start...clip.end)
            }
            let resolved = await OverlayWords.rendered(options: base, profile: profile.profileName, sources: spoken,
                                                       templates: OverlayTemplateStore.list(), database: database, ai: ai)
            if let resolved { emit("Overlay words from the footage: \(resolved.joined(separator: " / "))") }
            let words = resolved ?? base.fixedOverlayTexts ?? []
            share.overlayTextsResolved = true
            var fresh: [String: [String]] = [:]
            let translates = DubOverlayTranslation.translates(base)
                && words.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            for target in targets {
                guard let code = target.dubLanguage, translates else { overlayWords[target] = words; continue }
                let file = DubOverlayTranslation.file(database: database.path)
                let stored = DubOverlayTranslation.load(file)
                let known = DubOverlayTranslation.remembered(texts: words, language: code, in: stored) != nil
                let missing = DubOverlayTranslation.missingSlots(texts: words, language: code, in: stored)
                let sequence = DubOverlayTranslation.nextSequence()
                let translated = try await DubOverlayTranslation.translate(words, language: code, database: database.path,
                                                                           ai: ai, log: emit)
                overlayWords[target] = translated
                if !known, translated != words {
                    if plan.ownClips(target) == nil { fresh[code] = translated } else {
                        // Nano has no Dub Review to keep them: its title field shows them.
                        // Words typed there, saved yet or not, stay.
                        let entries = missing.filter { slot in translated.indices.contains(slot) && translated[slot] != words[slot] }.map {
                            DubOverlayTranslation.Entry(original: words[$0], language: code, text: translated[$0], sequence: sequence)
                        }
                        await DubOverlayTranslation.rememberLater(entries, file: file, filling: true)
                    }
                }
            }
            if !fresh.isEmpty { overlayReview = DubOverlayTexts(originals: words, byLanguage: fresh) }
        }

        // Every version is prepared before any renders, so one review covers every dub.
        var prepared: [PreparedLanguage] = []
        var failures: [Error] = []
        func discardAll() { prepared.forEach { $0.discard() } }
        for (index, target) in targets.enumerated() {
            do { try Task.checkCancellation() } catch { discardAll(); throw error }
            var languageOptions = targetOptions[index]
            if let words = overlayWords[target], !words.isEmpty { languageOptions.fixedOverlayTexts = words }
            if several { emit("Preparing \(name(target))…") }
            // The headline card in a dub says it in the dub's language: the
            // words the user reviewed in Nano's Title section, else translated
            // once. The file keeps the original's name.
            var languagePlan = plan.version(target)
            if let code = target.dubLanguage, languageOptions.includeHeadline, DubOverlayTranslation.translates(base),
               let headline = plan.headline, !headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let file = DubOverlayTranslation.file(database: database.path)
                let known = DubOverlayTranslation.remembered(texts: [headline], language: code, in: DubOverlayTranslation.load(file)) != nil
                let sequence = DubOverlayTranslation.nextSequence()
                let translated: [String]
                do {
                    translated = try await DubOverlayTranslation.translate([headline], language: code, database: database.path,
                                                                           ai: ai, log: emit)
                } catch { discardAll(); throw error }
                if let words = translated.first, words != headline {
                    languagePlan.fileName = plan.outputBaseName
                    languagePlan.headline = words
                    // Kept, so making the reel again says the same title and
                    // Nano's Title section shows it.
                    // One typed there meanwhile, saved yet or not, stays.
                    if !known {
                        await DubOverlayTranslation.rememberLater([.init(original: headline, language: code, text: words, sequence: sequence)],
                                                                  file: file, filling: true)
                    }
                }
            }
            let scratch: URL
            do { scratch = try await render.makeScratchDirectory() } catch { discardAll(); throw error }
            let assembly: PreparedAssembly
            do {
                assembly = try await prepareLanguage(plan: &languagePlan, name: name(target), options: languageOptions,
                    profile: profile, database: database, sceneMap: sceneMap, brollCache: &brollCache, batchID: batchID,
                    scratch: scratch, pauseEligibility: pauseEligibility, share: &share, emit: emit)
            } catch {
                try? FileManager.default.removeItem(at: scratch)
                if !several || error is CancellationError || Task.isCancelled { discardAll(); throw error }
                emit("\(name(target)): could not be prepared (\(error.userMessage)). The other languages continue.")
                failures.append(error)
                continue
            }
            let item = PreparedLanguage(target: target, options: languageOptions, assembly: assembly, scratch: scratch,
                                        clips: languagePlan.clips)
            do {
                if let probe = Self.preparedDocumentProbe { try await probe(assembly.document) }
                if let probe = Self.preparedCutsProbe { try await probe(assembly.cutDocuments) }
            } catch {
                item.discard()
                discardAll()
                throw error
            }
            prepared.append(item)
        }

        // One review for every dub language, before anything renders. Not for
        // Nano's: its step 4 is where they are heard, and Generate means go.
        let dubs = prepared.filter { $0.target.isDub && plan.ownClips($0.target) == nil }.compactMap(\.assembly.dubPrepared)
        if !dubs.isEmpty {
            guard let reviewDub else {
                discardAll()
                throw ScriptError.invalid("Review the dubbed lines in Clip Builder before rendering.")
            }
            emit(dubs.count > 1 ? "Review the dubbed lines of \(dubs.count) languages before rendering"
                                : "Review dubbed lines before rendering")
            let outcome: DubReviewOutcome
            do {
                outcome = try await reviewDub(dubs, overlayReview, targetOptions[0].projectID, profile.profileName)
                try Task.checkCancellation()
            } catch {
                discardAll()
                throw error
            }
            for index in prepared.indices {
                guard let code = prepared[index].target.dubLanguage, let reviewed = outcome.prepared(code) else { continue }
                prepared[index].assembly.document.dub = reviewed.settings
                prepared[index].assembly.document.dubLines = reviewed.lines
                if let words = outcome.overlay?.byLanguage[code], words != overlayWords[prepared[index].target] {
                    Self.replaceFixedOverlayTexts(&prepared[index].assembly, texts: words)
                    prepared[index].options.fixedOverlayTexts = words
                }
            }
        }

        // The renders, the original first.
        var renders: [LanguageRender] = []
        var pending = prepared
        for item in prepared {
            pending.removeFirst()
            let position = targets.firstIndex(of: item.target) ?? 0
            // Never another language's speech, and nothing paid for it.
            if let code = item.target.dubLanguage,
               let problem = DubVersionCheck.problem(item.assembly.document, language: code, passages: plan.ownClips(item.target)) {
                item.discard()
                let error = AIError.unusableResponse("\(problem). It was not made, and nothing was sent for lip sync.")
                emit("\(name(item.target)): stopped. \(error.userMessage)")
                guard several else { throw error }
                failures.append(error)
                continue
            }
            if several { emit(LanguageTarget.statusLine(index: position, count: targets.count, target: item.target,
                                                        nativeName: nativeCode.map(DubLanguageChoices.languageName))) }
            do {
                defer { try? FileManager.default.removeItem(at: item.scratch) }
                let result = try await renderPrepared(item.assembly, music: music, options: item.options, database: database,
                    sceneMap: sceneMap, batchID: batchID, selectionTakeID: selectionTakeID, scratch: item.scratch,
                    language: LanguageOutput(code: groupID == nil ? nil : (item.target.dubLanguage ?? nativeCode), groupID: groupID),
                    emit: emit)
                renders.append(LanguageRender(target: item.target, options: item.options, result: result, clips: item.clips))
            } catch {
                if !several || error is CancellationError || Task.isCancelled {
                    pending.forEach { $0.discard() }
                    if !renders.isEmpty { emit("Stopped. \(renders.count) of \(targets.count) languages were made and kept.") }
                    throw error
                }
                emit("\(name(item.target)): the render failed (\(error.userMessage)). The other languages continue.")
                failures.append(error)
            }
        }
        guard !renders.isEmpty else {
            throw failures.last ?? AIError.unusableResponse("No language version could be made.")
        }
        if several, renders.count < targets.count {
            emit("Made \(renders.count) of \(targets.count) languages.")
        }
        return renders
    }

    /// One language version prepared. A dub first moves its clips' ends to
    /// whole sentences (`DubClipExtension`); when its last line still
    /// outlasts the reel, the quiet after the last clip is added and it is
    /// prepared once more (its voices are already on disk).
    private func prepareLanguage(plan: inout WizardPlan, name: String, options: WizardOptions, profile: BrandProfile,
                                 database: Database, sceneMap: [Int64: SceneRecord],
                                 brollCache: inout WizardPodcastBRoll.Cache, batchID: String?, scratch: URL,
                                 pauseEligibility: WizardStrikePauses.Eligibility?, share: inout LanguageShare,
                                 emit: @escaping @Sendable (String) -> Void) async throws -> PreparedAssembly {
        func prepare(_ plan: WizardPlan) async throws -> PreparedAssembly {
            // The pause plan times every clip, so it plays the same clips.
            var eligibility = pauseEligibility
            if eligibility?.plan.clips.count == plan.clips.count || plan.languageClips != nil {
                eligibility?.plan.clips = plan.clips
                let joins = eligibility?.plan.transitions ?? []
                eligibility?.plan.transitions = Array(joins.prefix(max(0, plan.clips.count - 1)))
            }
            return try await prepareAssembly(plan: plan, options: options, profile: profile, database: database,
                sceneMap: sceneMap, brollCache: &brollCache, batchID: batchID, scratch: scratch, reviewsDub: false,
                pauseEligibility: eligibility, share: &share, emit: emit)
        }
        guard let language = options.dubLanguage, !language.isEmpty else { return try await prepare(plan) }
        // Passages the user checked play as they are.
        if plan.ownClips(.dub(language)) != nil {
            share.contentBoxes = nil
            defer { share.contentBoxes = nil }
            return try await prepare(plan)
        }
        let sceneVideo = sceneMap.mapValues(\.videoID)
        var originals: [Int64: [TranscriptRow]] = [:]
        for videoID in Set(plan.clips.compactMap { sceneVideo[$0.sceneID] }) {
            // A video already spoken in this language keeps its own speech and cuts.
            let rows = try await database.fetchTranscripts(videoID: videoID).filter { !$0.isTranslation }
            if let spoken = rows.first?.language, !SameLanguageTranslations.isSame(language, spoken: spoken) { originals[videoID] = rows }
        }
        let whole = DubClipExtension.wholeSentences(plan, sceneVideo: sceneVideo, originals: originals)
        var added = whole.seconds, changed = whole.clips > 0
        if changed {
            plan = whole.plan
            share.contentBoxes = nil
            emit(DubClipExtension.message(whole, language: name))
            // Captions of the added words; the dub's own lines are ensured with its voices.
            try await prepareCaptionTranslations(plan: plan, options: options, sceneMap: sceneMap, database: database, emit: emit)
        }
        var assembly = try await prepare(plan)
        let ends = assembly.dubPrepared?.lines.map { $0.start + $0.duration }.max() ?? 0
        if ends > assembly.totalDuration + 0.1 {
            let lengths = Dictionary(try await database.fetchVideos().map { ($0.id, $0.duration) }, uniquingKeysWith: { first, _ in first })
            let room = DubClipExtension.room(ends - assembly.totalDuration + 0.1, after: plan, sceneVideo: sceneVideo,
                                             originals: originals, videoSeconds: lengths)
            if room.clips > 0 {
                emit("\(name): \(room.seconds.formatted(.number.precision(.fractionLength(1)))) s added for the last line")
                try? FileManager.default.removeItem(at: assembly.cards)
                plan = room.plan
                added += room.seconds
                changed = true
                assembly = try await prepare(plan)
            }
        }
        if changed {
            assembly.dubPrepared?.addedSeconds = added
            // The next language detects the bars over its own clips.
            share.contentBoxes = nil
        }
        return assembly
    }

    /// The spoken language of the reel's first source that has one, short
    /// form ("en"), else "original". With the
    /// run's `languages` it is read as the dub guard reads it
    /// (`Database.runSpokenLanguages`: the user's choice first, then the
    /// active transcript, detection, the project's one language), so the
    /// original is tagged with the language the run left out of its dubs.
    private func nativeLanguageCode(plan: WizardPlan, sceneMap: [Int64: SceneRecord], database: Database,
                                    languages: ProjectLanguages?) async -> String {
        var seen = Set<Int64>()
        for clip in plan.clips {
            guard let videoID = sceneMap[clip.sceneID]?.videoID, seen.insert(videoID).inserted else { continue }
            let language: String?
            if let languages {
                language = (try? await database.runSpokenLanguages(videoIDs: [videoID], project: languages))?.first
            } else {
                language = try? await database.originalTranscriptLanguage(videoID: videoID)
            }
            if let language, !language.isEmpty {
                return ProjectLanguageResolver.languageCode(language)
            }
        }
        return "original"
    }

    /// The fixed overlay rebuilt with reviewed words, in the render and the
    /// editable document, keeping its place among the layers.
    private static func replaceFixedOverlayTexts(_ prepared: inout PreparedAssembly, texts: [String]) {
        guard let id = prepared.fixedOverlayID else { return }
        var options = prepared.fixedOverlayOptions
        options.fixedOverlayTexts = texts
        guard var block = WizardFixedOverlay.block(options: options, templates: OverlayTemplateStore.list(),
                                                   totalDuration: prepared.totalDuration) else { return }
        block.uid = id
        prepared.finalOverlayBlocks = prepared.finalOverlayBlocks.map { $0.uid == id ? block : $0 }
        prepared.document.overlayBlocks = prepared.document.overlayBlocks.map { $0.uid == id ? block : $0 }
        prepared.fixedOverlayOptions = options
    }

    /// The other language versions after the first finished: its critique
    /// and reel traits copied, and each version's own run report.
    private func finishLanguageSiblings(_ siblings: [LanguageRender], lead: AssemblyResult, plan: WizardPlan,
                                        selection: WizardPlan, takeID: Int64?, profile: BrandProfile, database: Database,
                                        scenes: [SceneRecord], sceneMap: [Int64: SceneRecord],
                                        music: [(name: String, url: URL)], people: [PersonRecord],
                                        fightResearch: [FightResearchRecord], recorder: LogRecorder,
                                        emit: @escaping @Sendable (String) -> Void) async throws {
        guard !siblings.isEmpty else { return }
        try await database.copyLanguageAnnotations(from: lead.recordID, to: siblings.map(\.result.recordID))
        let inputs = PlanningInputs(research: [:], scenes: scenes, sceneMap: sceneMap, music: music,
                                    signals: .init(), people: people, fightResearch: fightResearch)
        for sibling in siblings {
            try Task.checkCancellation()
            var siblingPlan = plan
            siblingPlan.clips = sibling.clips
            writeRunReport(for: sibling.result, profile: profile, options: sibling.options, inputs: inputs, plan: siblingPlan,
                planPrompt: "Saved selection\(takeID.map { " · take:\($0)" } ?? "") · \(sibling.target.label)",
                planResponse: String(decoding: try JSONEncoder().encode(selection), as: UTF8.self),
                planAttribution: (plan.provenance?.provider ?? "unknown", plan.provenance?.model),
                caption: nil, logLines: recorder.lines(), sceneMap: sceneMap, emit: emit)
            emit("Video complete! \(sibling.result.url.lastPathComponent)")
        }
    }

    /// A run with no brand layers or cards leaves its card folder empty.
    nonisolated static func removeIfEmpty(_ folder: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: folder.path), items.isEmpty else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// The first half of `assemble`: brand layers, per-cut documents, the
    /// editable document with name tags, captions, cards, bumpers, B-roll,
    /// overlay blocks and dub, and the analysis the extraction needs
    /// (caption speaker order, content boxes). Nothing here encodes video
    /// except B-roll planning and dub preparation, which the document needs.
    /// `reviewsDub` false (Open in Editor) keeps the prepared dub unreviewed.
    private func prepareAssembly(plan: WizardPlan,
                                 options: WizardOptions,
                                 profile: BrandProfile,
                                 database: Database,
                                 sceneMap: [Int64: SceneRecord],
                                 brollCache: inout WizardPodcastBRoll.Cache,
                                 batchID: String?, scratch: URL, reviewsDub: Bool,
                                 pauseEligibility: WizardStrikePauses.Eligibility? = nil,
                                 share: inout LanguageShare,
                                 emit: @escaping @Sendable (String) -> Void) async throws -> PreparedAssembly {
        // Highlight history re-renders this plan (renderPlan reapplies there).
        let recordedPlanJSON = (try? JSONEncoder().encode(plan)).map { String(decoding: $0, as: UTF8.self) }
        var plan = WizardNameTags.renderPlan(plan, options: options)

        var introCard: URL?
        var outroCard: URL?
        var pendingCards: [(png: URL, output: URL, duration: Double)] = []
        var retainedCards: [(source: URL, destination: URL)] = []
        // Brand cards and brand layers must outlive scratch cleanup so Builder can reopen them.
        let cards = Self.wizardCardsRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: cards, withIntermediateDirectories: true)
        // A failed or stopped preparation leaves nothing that points at its cards.
        var handedOff = false
        defer { if !handedOff { try? FileManager.default.removeItem(at: cards) } }

        // Brand-kit layers burned onto EVERY clip: the corner watermark and
        // the full-video result headline. Rendered once, reused per clip.
        let accent = profile.accentColor.isEmpty ? BrandRenderer.defaultAccent : profile.accentColor
        var brandOverlays: [URL] = []
        var brandLayers: [BrandLayerItem] = []
        // A chosen overlay watermark that no longer exists falls back to the logo
        // (the Express picker shows "Brand logo" in that case).
        let watermarkOverlayAvailable = options.watermarkOverlayTemplate
            .flatMap { OverlayTemplateStore.composition(named: $0) }.map { !$0.isEmpty } ?? false
        if options.includeWatermark, !watermarkOverlayAvailable,
           let logoURL = profile.logoURL,
           let png = BrandRenderer.watermark(logoURL: logoURL, to: cards,
                                             opacity: options.watermarkOpacity ?? BrandRenderer.logoWatermarkOpacity,
                                             position: options.watermarkPosition) {
            brandOverlays.append(png)
            brandLayers.append(BrandLayerItem(path: png.path, kind: BrandLayerItem.watermark))
        }
        // A headline design is an overlay block, laid over the finished video below.
        let headlineDesigned = WizardFixedOverlay.headlineTemplate(options: options, templates: OverlayTemplateStore.list()) != nil
        if options.includeHeadline, !headlineDesigned, let headline = plan.headline,
           let png = BrandRenderer.headline(headline, brandName: profile.brandName,
                                            accent: accent, to: cards, position: options.headlinePosition) {
            brandOverlays.append(png)
            brandLayers.append(BrandLayerItem(path: png.path, kind: BrandLayerItem.headline))
            emit("Headline: \(headline)")
        }

        // Prepare one document per cut, then render them concurrently. Recipe
        // layouts, ordinary footage, captions and overlays share the compositor.
        let profile = profile.withCaptionStyle(id: options.captionStyleID)
        let captionStyle = profile.captions
        let people = options.usesNameTags ? try await database.fetchPeople() : []
        let tagText = options.usesNameTags
            ? try await database.tagText(field: profile.tagStyle(id: options.nameTagStyleID).description.field) : [:]
        var preparedPodcastCuts = try await WizardTiming.measure("podcast layouts", emit: emit, minimumSeconds: 0.05) {
            try await WizardPodcastTimeline.cutDocuments(plan: plan, sceneMap: sceneMap,
                options: options, database: database, profile: profile, captionStyle: captionStyle, log: emit)
        }
        let sourceVideos = try await database.fetchVideos(projectID: options.projectID)
        let sourceTypes = Dictionary(uniqueKeysWithValues: sourceVideos.compactMap { video in video.type.map { (video.id, $0) } })
        var framingRosters: [Int64: [VideoPersonRecord]] = [:]
        // One framing context for every ordinary cut, with or without reviewed
        // B-roll: video, roster and feeds drive focus frames and VIP framing.
        func ordinaryFraming(_ clip: WizardPlanClip, scene: SceneRecord) async throws -> FramingPlan? {
            var context = FramingContext(scene: scene, range: clip.start...clip.end,
                canvasAspect: options.renderSettings.aspectRatio, chosenSubject: plan.framing, type: sourceTypes[scene.videoID])
            if let video = sourceVideos.first(where: { $0.id == scene.videoID }) { context.video = video }
            // VIP framing (VIP focus, or Center Stage on VIPs only) reads the
            // starred people from the roster; without it, it tracks everyone.
            if options.requestedFraming.focusFrame != nil || options.requestedFraming.subject == .vipFocus
                || options.requestedFraming.people == .vips {
                if framingRosters[scene.videoID] == nil {
                    framingRosters[scene.videoID] = try await database.fetchVideoPeople(videoID: scene.videoID)
                }
                context.roster = framingRosters[scene.videoID] ?? []
                context.feeds = CropRecipePlanner.tiles(video: context.video, roster: context.roster, range: context.range)
            }
            if let warning = FramingPlanner.warning(framing: options.requestedFraming, context: context) { emit(warning) }
            return FramingPlanner.resolve(framing: options.requestedFraming, context: context)
        }
        // Ordinary cuts given reviewed B-roll here, built on the source clock;
        // their name tags are planned after retiming, on screen time.
        var manualOrdinaryCuts: Set<Int> = []
        if options.requestedFraming.subject != .layout, options.manualBRoll == true, plan.clips.contains(where: { !($0.brollCuts ?? []).isEmpty }) {
            let ids = Set(plan.clips.flatMap { ($0.brollCuts ?? []).map(\.sceneID) }).subtracting([0])
            let brollScenes = try await database.fetchScenes(ids: ids)
            var brollVideos: [VideoRecord] = []
            for id in Set(plan.clips.flatMap { ($0.brollCuts ?? []).compactMap(\.videoID) }) {
                if let video = try await database.video(id: id) { brollVideos.append(video) }
            }
            // Only clips with reviewed cutaways are wrapped: the rest keep the
            // ordinary path below, with its full framing context.
            for (index, clip) in plan.clips.enumerated() where !(clip.brollCuts ?? []).isEmpty {
                if preparedPodcastCuts[index]?.videoTrack.contains(where: { $0.framingPlan?.isComposed == true }) == true { continue }
                let original: TimelineDocument
                if let podcastCut = preparedPodcastCuts[index] {
                    original = podcastCut
                } else {
                    guard let scene = sceneMap[clip.sceneID] else { continue }
                    // Speed 1: the cut is retimed once below. Text overlays and
                    // introductions are burned per clip by `renderPlannedClip`
                    // (and only when enabled), so the cut document never carries them.
                    var sourceClock = clip
                    sourceClock.speed = 1
                    original = WizardOrdinaryTimeline.cutDocument(clip: sourceClock, sceneMap: sceneMap,
                        settings: options.renderSettings, pacing: options.pacing,
                        framingPlan: try await ordinaryFraming(clip, scene: scene))
                    manualOrdinaryCuts.insert(index)
                }
                preparedPodcastCuts[index] = MiniBRollTimeline.adding(to: original, clip: clip,
                    scenes: brollScenes, videos: brollVideos, enabled: options.useBRoll || options.placedBRoll == true)
            }
        }
        var podcastCuts = preparedPodcastCuts.reduce(into: [Int: TimelineDocument]()) { result, entry in
            result[entry.key] = WizardOrdinaryTimeline.retimed(entry.value, speed: plan.clips[entry.key].speed)
        }
        if options.usesNameTags, !manualOrdinaryCuts.isEmpty {
            let aspects = await TextOverlayRenderer.tagImageAspects(profile.tagStyle(id: options.nameTagStyleID))
            for index in manualOrdinaryCuts {
                let clip = plan.clips[index]
                guard let scene = sceneMap[clip.sceneID], clip.speed > 0 else { continue }
                podcastCuts[index]?.textOverlays += WizardNameTags.ordinary(clip: clip, scene: scene,
                    duration: (clip.end - clip.start) / clip.speed, people: people, tagText: tagText,
                    options: options, captionStyle: captionStyle, profile: profile, imageAspects: aspects)
            }
        }
        var preparedCuts = podcastCuts
        for (index, clip) in plan.clips.enumerated() where preparedCuts[index] == nil {
            guard let scene = sceneMap[clip.sceneID] else { continue }
            let resolved = try await ordinaryFraming(clip, scene: scene)
            preparedCuts[index] = WizardOrdinaryTimeline.cutDocument(clip: clip, sceneMap: sceneMap,
                settings: options.renderSettings, pacing: options.pacing, framingPlan: resolved)
        }
        let highlightSourceTypes = Dictionary(sourceVideos.compactMap { video in
            video.type.map { (video.url.path, $0) }
        }, uniquingKeysWith: { first, _ in first })
        for index in Array(preparedCuts.keys) {
            guard var cut = preparedCuts[index] else { continue }
            WizardStrikeHighlights.apply(to: &cut, enabled: options.strikeHighlights, style: options.strikeHighlightStyle, sourceTypes: highlightSourceTypes)
            preparedCuts[index] = cut
        }
        // Reject known-ineligible pause cuts before marking any source. Action
        // overlays independently contribute their flagged cut-document paths.
        let eligibilityPlan = pauseEligibility?.plan ?? plan
        let eligibilityOptions = pauseEligibility?.options ?? options
        let pausePaths = WizardStrikePauses.contactPaths(plan: eligibilityPlan, cuts: preparedCuts,
            sceneMap: sceneMap, sourceTypes: sourceTypes, options: eligibilityOptions)
        // The language versions of one reel mark the same sources once.
        let markedStrikes: MarkedStrikes
        if let cached = share.markedStrikes, cached.paths == pausePaths {
            markedStrikes = cached.result
        } else {
            markedStrikes = try await markPlannedStrikes(cutDocuments: preparedCuts, database: database,
                projectID: options.projectID, additionalPaths: pausePaths, emit: emit)
            share.markedStrikes = (pausePaths, markedStrikes)
        }
        let strikeHighlightTracks = markedStrikes.tracks
        let drawings: [String: [Telestration]] = if eligibilityOptions.drawnPauses == false { [:] } else {
            try await WizardStrikePauses.drawings(plan: eligibilityPlan, sceneMap: sceneMap, database: database)
        }
        // Resolve only real card joins: missing brand assets (or a failed
        // raster) must not produce a fictitious transition replacement log.
        let introPNG = if options.formatPreset == "compilation", let title = plan.introTitle {
            BrandRenderer.titleCard(title, brandName: profile.brandName, accent: accent,
                logoURL: profile.logoURL, to: scratch)
        } else { nil as URL? }
        let outroPNG = if Self.makesOutroCard(options: options, profile: profile) {
            BrandRenderer.outroCard(profile: profile, to: scratch)
        } else { nil as URL? }
        var joinPlan = plan
        if introPNG == nil { joinPlan.introTitle = nil }
        var joinOptions = options
        joinOptions.includeOutro = outroPNG != nil
        let paused = WizardStrikePauses.prepare(plan: eligibilityPlan, cuts: preparedCuts, sceneMap: sceneMap,
            sourceTypes: sourceTypes, contacts: markedStrikes.contacts, drawings: drawings, options: eligibilityOptions,
            xfadeDuration: RenderContext.transitions.xfadeDuration,
            presentation: .init(plan: joinPlan, options: joinOptions))
        plan.transitions = paused.joins.transitions
        await logPauseSkips(paused.messages, emit: emit)
        // Save and render exactly the same per-cut source ranges and plans.
        let cutDocuments = paused.cuts
        let overlayTemplates = OverlayTemplateStore.list()
        var batchWatermark: [RenderEngine.ClipOverlay] = []
        if ExpressBatchWatermark.canFold(options: options, plan: plan,
                                        hasPodcastDocument: podcastCuts[0] != nil, batchID: batchID) {
            if let block = WizardFixedOverlay.watermarkBlock(options: options, templates: overlayTemplates, totalDuration: 1) {
                batchWatermark = ExpressBatchWatermark.rasterize(block, settings: options.renderSettings, scratch: scratch, textStyles: profile.textStyles ?? [], log: emit)
            }
        }
        // The logo is already below the clip's captions. A template watermark
        // was a final layer, so it must remain above them in the folded pass.
        let clipWatermark = watermarkOverlayAvailable ? batchWatermark : []
        let jobs: [(index: Int, clip: WizardPlanClip, scene: SceneRecord)] =
            plan.clips.enumerated().compactMap { index, clip in
                sceneMap[clip.sceneID].map { (index, clip, $0) }
            }
        var editPlan = plan
        if !options.enableTextOverlays {
            for index in editPlan.clips.indices {
                editPlan.clips[index].textOverlay = nil
                editPlan.clips[index].speakerIntroductions = []
            }
        }
        var document = Self.timelineDocument(from: editPlan, sceneMap: sceneMap,
            renderSettings: options.renderSettings, pacing: options.pacing, framing: options.requestedFraming,
            podcastCuts: cutDocuments, videoTypes: sourceTypes, pauseTimings: paused.timings)
            .keepingOverlaysClearOfPlatformChrome()
        // Screen recordings and reposts bake black bars into the pixels: each
        // cut's extraction crops to the detected content box. Detect it once
        // here so the editable document carries the same window per clip.
        let contentBoxes: [Int: RenderEngine.ContentBox]
        if let cached = share.contentBoxes {
            contentBoxes = cached
        } else {
            contentBoxes = try await WizardTiming.measure("content boxes", emit: emit, minimumSeconds: 0.05) {
                try await Self.detectContentBoxes(jobs: jobs, render: render)
            }
            share.contentBoxes = contentBoxes
        }
        document.appliedFillerSpans = plan.appliedFillerSpans
        Self.applyContentWindows(contentBoxes, plan: editPlan, sceneMap: sceneMap, pauseTimings: paused.timings, to: &document)
        // Neither the profile nor the run chose: spoken recipes and
        // podcast/interview sources get Speech Polish, fight reels never do.
        // The saved document carries the choice so a Builder re-render matches.
        if document.renderSettings.speechPolish == nil {
            let types = plan.clips.map { clip in sceneMap[clip.sceneID].flatMap { sourceTypes[$0.videoID] } }
            document.renderSettings.speechPolish = SpeechPolish.wizardDefault(recipeID: options.formatPreset,
                                                                             sourceTypes: types)
        }
        if let look = Self.lookEffect(for: options) {
            // The clips are graded at extraction; the editable document keeps
            // the look on its tracks so Builder shows it and re-renders it.
            for index in document.trackSettings.indices { document.trackSettings[index].effect = look }
            emit("Look: \(EffectCatalog.preset(for: look.preset)?.name ?? look.preset)")
        } else if let name = options.lookPreset, !name.isEmpty, name != "none" {
            emit("Look '\(name)' skipped: not available in the local ffmpeg")
        }
        let tagImageAspects = await TextOverlayRenderer.tagImageAspects(profile.tagStyle(id: options.nameTagStyleID))
        var tagCursor = 0.0
        for (index, clip) in editPlan.clips.enumerated() {
            guard let scene = sceneMap[clip.sceneID] else { continue }
            let timing = paused.timings[index] ?? WizardStrikePauses.timing(for: clip, contacts: [], seconds: nil)
            let duration = timing.outputDuration
            if podcastCuts[index] == nil {
                for var item in WizardNameTags.ordinary(clip: clip, scene: scene, duration: timing.plannedDuration, people: people, tagText: tagText,
                                                       options: options, captionStyle: captionStyle, profile: profile,
                                                       imageAspects: tagImageAspects) {
                    item.startTime = tagCursor + timing.outputTime(item.startTime)
                    item.endTime = tagCursor + timing.outputTime(item.endTime)
                    document.textOverlays.append(item)
                }
            }
            tagCursor += duration
        }
        for index in document.videoTrack.indices {
            document.videoTrack[index].muted = options.muteSource || document.videoTrack[index].muted
            document.videoTrack[index].captions = options.addCaptions && !document.videoTrack[index].isCutaway && document.videoTrack[index].track == 0
                ? (options.captionPositionOverride ?? captionStyle.position) : "none"
        }
        func retainCard(_ url: URL, duration: Double, at time: Double, transition: String?) throws {
            let retained = cards.appendingPathComponent(url.lastPathComponent)
            retainedCards.append((url, retained))
            var clip = TimelineClip()
            clip.videoFile = retained.path
            clip.sourceStart = 0
            clip.sourceEnd = duration
            clip.duration = duration
            clip.startTime = time
            clip.captions = "none"
            clip.transIn = transition
            document.videoTrack.append(clip)
        }

        // Brand cards: typographic intro for compilations, branded outro for
        // everything (given brand assets to draw with).
        if let title = plan.introTitle, let png = introPNG {
            let card = scratch.appendingPathComponent("intro_card.mp4")
            pendingCards.append((png, card, 2.0))
            introCard = card
            BumperPlanner.insertGap(in: &document, at: 0, duration: 2)
            if let first = document.videoTrack.indices.min(by: { document.videoTrack[$0].startTime < document.videoTrack[$1].startTime }) {
                document.videoTrack[first].transIn = paused.joins.incoming
            }
            try retainCard(card, duration: 2, at: 0, transition: nil)
            emit("Intro card: \(title)")
        }
        if let png = outroPNG {
            let card = scratch.appendingPathComponent("outro_card.mp4")
            pendingCards.append((png, card, Self.outroCardSeconds))
            outroCard = card
            try retainCard(card, duration: Self.outroCardSeconds,
                at: document.videoTrack.map { $0.startTime + $0.duration }.max() ?? 0, transition: paused.joins.outgoing)
            emit("Branded outro card appended")
        }

        let bumpers = try await database.bumpers()
        let bumperLog = BumperPlanner.apply(to: &document, bumpers: bumpers, options: options)
        bumperLog.forEach(emit)
        var brollOptions = options
        if brollOptions.requestedFraming.subject == .auto, let subject = plan.framing {
            brollOptions.framing = options.requestedFraming
            brollOptions.framing?.subject = subject
        }
        // B-roll only when it is really set (instructions): VIP focus alone
        // keeps the VIP on screen and takes no cutaways (WizardPodcastBRoll.adding).
        if options.manualBRoll == true {
            // Manual cutaways already live in each extraction document, below
            // captions/name tags. Never invoke Full Wizard's planner here.
        } else if options.requestsBRollBreaks {
            document = try await WizardTiming.measure("b-roll", emit: emit) {
                try await WizardPodcastBRoll.adding(to: document, options: brollOptions, database: database,
                                                    ai: ai, cache: &brollCache, log: emit)
            }
        } else if !options.useBRoll, (ReelRecipe.recipe(id: options.formatPreset) ?? .custom).capabilities.bRoll {
            emit("B-roll off")
        }
        WizardStrikeHighlights.apply(to: &document, enabled: options.strikeHighlights, style: options.strikeHighlightStyle, sourceTypes: highlightSourceTypes)
        // Cutaways already inside a cut's extraction (B-roll over a layout with
        // no B-roll area) sit under its captions there; the final pass must
        // not draw them again on top.
        let baked = Self.bakedCutaways(in: cutDocuments)
        let cutaways = document.videoTrack.filter { $0.isCutaway && !baked.contains($0.originKey) }
        // The Express "Overlay": one template block over the whole cut, placed
        // after bumpers so its start counts from the finished video's start.
        // Planned per-clip overlays are already burned into the clips; only
        // this block rides the final compositor pass.
        let totalDuration = document.videoTrack.map { $0.startTime + $0.duration }.max() ?? 0
        var finalOverlayBlocks: [OverlayBlockItem] = []
        var fixedOverlayID: UUID?
        var foldedWatermarkID: UUID?
        var overlayOptions = options
        // A language run resolves the words once, before its versions (and a
        // dub's copy already carries its translation).
        if options.fixedOverlayTemplate != nil, !share.overlayTextsResolved {
            let spoken = plan.clips.reduce(into: [Int64: [ClosedRange<Double>]]()) { spoken, clip in
                guard let scene = sceneMap[clip.sceneID], clip.end > clip.start else { return }
                spoken[scene.videoID, default: []].append(clip.start...clip.end)
            }
            if let words = await OverlayWords.rendered(options: options, profile: profile.profileName, sources: spoken,
                                                       templates: overlayTemplates, database: database, ai: ai) {
                overlayOptions.fixedOverlayTexts = words
                emit("Overlay words from the footage: \(words.joined(separator: " / "))")
            }
        }
        if let fixedOverlay = WizardFixedOverlay.block(options: overlayOptions, templates: overlayTemplates,
                                                       totalDuration: totalDuration) {
            finalOverlayBlocks.append(fixedOverlay)
            fixedOverlayID = fixedOverlay.uid
            emit("Overlay '\(fixedOverlay.name)' at \(String(format: "%.1f", fixedOverlay.startTime))s for \(String(format: "%.1f", fixedOverlay.duration))s")
        } else if let name = options.fixedOverlayTemplate, !name.isEmpty {
            emit("Overlay '\(name)' skipped: template missing or empty")
        }
        // An overlay template as the watermark replaces the brand logo.
        if let watermark = WizardFixedOverlay.watermarkBlock(options: options, templates: overlayTemplates,
                                                             totalDuration: totalDuration) {
            finalOverlayBlocks.append(watermark)
            if !batchWatermark.isEmpty { foldedWatermarkID = watermark.uid }
            emit("Watermark overlay '\(watermark.name)'")
        } else if options.includeWatermark, let name = options.watermarkOverlayTemplate, !name.isEmpty {
            emit("Watermark overlay '\(name)' skipped: template missing or empty")
        }
        if headlineDesigned, let headline = plan.headline,
           let block = WizardFixedOverlay.headlineBlock(options: options, templates: overlayTemplates, headline: headline,
                                                        brandName: profile.brandName, totalDuration: totalDuration) {
            finalOverlayBlocks.append(block)
            emit("Headline '\(headline)' in design '\(block.name)'")
        }
        // Retain the exact original layer order in the editable document.
        document.overlayBlocks += finalOverlayBlocks
        finalOverlayBlocks.removeAll { $0.uid == foldedWatermarkID }
        if !batchWatermark.isEmpty { emit("Watermark folded into clip segment") }
        var dubPrepared: DubPreparation.Prepared?
        if let language = options.dubLanguage, !language.isEmpty {
            if reviewsDub, reviewDub == nil {
                throw ScriptError.invalid("Review the dubbed lines in Clip Builder before rendering.")
            }
            var speechDocument = document
            // Generated title/outro cards have no source transcript.
            for index in speechDocument.videoTrack.indices {
                if speechDocument.videoTrack[index].videoFile?.hasPrefix(cards.path + "/") == true {
                    speechDocument.videoTrack[index].bumper = true
                }
            }
            let engine = profile.editing?.footage.dubEngine.flatMap(DubVoiceEngine.init(rawValue:))
            let settings = DubSettings(language: language, voices: profile.editing?.dubVoices ?? [:],
                                       engine: engine == .mac ? nil : engine, roomSound: options.dubRoomSound,
                                       context: options.dubContext, expressive: options.dubExpressive)
            emit(engine == .siri ? "Preparing dub with Siri voices…" : "Preparing dub…")
            let prepared = try await DubPreparation.prepare(document: speechDocument, scenes: Array(sceneMap.values),
                settings: settings, database: database, ai: ai, words: profile.dubWords ?? [], speech: .forEngine(settings.engine),
                onDevice: captionOnDevice, log: emit)
            dubPrepared = prepared
            if reviewsDub, let reviewDub {
                emit("Review dubbed lines before rendering")
                let outcome = try await reviewDub([prepared], nil, options.projectID, profile.profileName)
                let reviewed = outcome.prepared(language) ?? outcome.languages.first ?? prepared
                try Task.checkCancellation()
                document.dub = reviewed.settings
                document.dubLines = reviewed.lines
                dubPrepared = reviewed
            } else {
                // Open in Editor: the Builder reviews the dub before its render.
                document.dub = prepared.settings
                document.dubLines = prepared.lines
            }
        }

        var captionEvidence = CaptionSpeakerEvidence()
        if options.addCaptions, options.speakerCaptionPositions?.isEmpty == false || options.speakerCaptionStyles?.isEmpty == false {
            let sourceScenes = try await database.fetchScenes(projectID: options.projectID,
                scope: options.selectedRunIDs.isEmpty && !options.sourceSceneSelection ? .active : .history,
                includeExcluded: false)
            let sourceIDs = CaptionSpeakerOrder.sourceVideoIDs(scenes: sourceScenes, options: options)
            let videoIDs = Set(sourceIDs).union(sceneMap.values.map(\.videoID)).sorted()
            captionEvidence = await CaptionSpeakerEvidence.load(database: database, videoIDs: videoIDs)
            try Task.checkCancellation()
        }
        let captionOrdinals = CaptionSpeakerOrder.ordinals(turns: captionEvidence.turns,
            rows: captionEvidence.rows, roster: captionEvidence.rosterKeys)

        // What the extraction burns in outside the document, recorded on it
        // so the Builder re-renders the same reel (nil = Builder defaults).
        // Every cutaway baked into its cut sits under the brand there.
        Self.recordWizardRenderChoices(options: options, plan: plan, captionOrdinals: captionOrdinals,
                                       brandLayers: brandLayers,
                                       cutawaysUnderBrand: !baked.isEmpty && cutaways.isEmpty, to: &document)

        handedOff = true
        return PreparedAssembly(plan: plan, recordedPlanJSON: recordedPlanJSON, profile: profile,
                                captionStyle: captionStyle, people: people, tagText: tagText,
                                document: document, cutDocuments: cutDocuments, pauseTimings: paused.timings,
                                pauseJoins: paused.joins,
                                strikeHighlightTracks: strikeHighlightTracks, podcastCuts: podcastCuts,
                                brandOverlays: brandOverlays, batchWatermark: batchWatermark,
                                clipWatermark: clipWatermark, jobs: jobs, contentBoxes: contentBoxes,
                                captionOrdinals: captionOrdinals, cards: cards,
                                introCard: introCard, outroCard: outroCard,
                                pendingCards: pendingCards, retainedCards: retainedCards,
                                bumperLog: bumperLog, cutaways: cutaways, finalOverlayBlocks: finalOverlayBlocks,
                                fixedOverlayID: fixedOverlayID, dubPrepared: dubPrepared,
                                fixedOverlayOptions: overlayOptions, totalDuration: totalDuration)
    }

    /// Encode the title/outro cards and copy them where the document points.
    private func materializeCards(_ prepared: PreparedAssembly) async throws {
        for card in prepared.pendingCards {
            try Task.checkCancellation()
            try await BrandRenderer.cardClip(png: card.png, duration: card.duration, output: card.output)
        }
        for card in prepared.retainedCards {
            try FileManager.default.copyItem(at: card.source, to: card.destination)
        }
    }

    /// One content box per planned cut (nil entries: no bars found).
    private nonisolated static func detectContentBoxes(jobs: [(index: Int, clip: WizardPlanClip, scene: SceneRecord)],
                                                       render: RenderEngine) async throws -> [Int: RenderEngine.ContentBox] {
        let boxes = try await BoundedConcurrency.map(jobs.map { ($0.index, $0.clip, $0.scene) }, limit: FFmpeg.jobLimit) { _, job in
            try Task.checkCancellation()
            let box = await render.detectContentBox(source: job.2.videoURL, start: job.1.start,
                                                    duration: job.1.end - job.1.start)
            return (job.0, box)
        }
        return boxes.reduce(into: [:]) { result, entry in
            if let box = entry.1 { result[entry.0] = box }
        }
    }

    /// Give every clip of a cut the cut's content window, exactly as the
    /// extraction keys it: by the cut's source file, bumpers excluded.
    /// Runs on the document straight from `timelineDocument`, whose cuts
    /// sit back to back from 0 on the plan's clock.
    nonisolated static func applyContentWindows(_ boxes: [Int: RenderEngine.ContentBox], plan: WizardPlan,
                                                sceneMap: [Int64: SceneRecord], pauseTimings: [Int: WizardStrikePauses.Timing] = [:],
                                                to document: inout TimelineDocument) {
        guard !boxes.isEmpty else { return }
        var cursor = 0.0
        for (index, clip) in plan.clips.enumerated() {
            guard let scene = sceneMap[clip.sceneID] else { continue }
            let duration = (pauseTimings[index] ?? WizardStrikePauses.timing(for: clip, contacts: [], seconds: nil)).outputDuration
            guard duration > 0 else { continue }
            defer { cursor += duration }
            guard let box = boxes[index] else { continue }
            let window = FreeCropRect(xFrac: box.x, yFrac: box.y, wFrac: box.w, hFrac: box.h)
            let source = scene.videoURL.path
            for item in document.videoTrack.indices {
                let piece = document.videoTrack[item]
                guard !piece.bumper, piece.startTime >= cursor - 0.000001, piece.startTime < cursor + duration - 0.000001 else { continue }
                let path = piece.sceneID.flatMap { sceneMap[$0]?.videoPath } ?? piece.videoFile
                guard let path, URL(fileURLWithPath: path).path == source else { continue }
                document.videoTrack[item].contentWindow = window
            }
        }
    }

    /// The caption style, language, placement and speaker positions the
    /// extraction burns in, the brand layers, the Center Stage default and
    /// the music mix, written onto the editable document.
    nonisolated static func recordWizardRenderChoices(options: WizardOptions, plan: WizardPlan,
                                                      captionOrdinals: [String: Int], brandLayers: [BrandLayerItem],
                                                      cutawaysUnderBrand: Bool = false,
                                                      to document: inout TimelineDocument) {
        document.captionStyleID = options.captionStyleID
        document.captionLanguage = options.effectiveCaptionLanguage ?? ""
        document.captionPosition = options.captionPositionOverride ?? "auto"
        document.captionSafeAreaOnly = options.safeAreaOnly == true
        document.captionSafeAreaPlatforms = options.safeAreaOnly == true ? options.resolvedSafeAreaPlatforms : nil
        var speakerPositions: [String: String] = [:]
        if options.addCaptions, let slots = options.speakerCaptionPositions, !slots.isEmpty {
            for person in captionOrdinals.keys {
                let position = CaptionSpeakerOrder.position(forPerson: person, ordinals: captionOrdinals,
                                                            positions: slots, runPosition: "")
                if !position.isEmpty { speakerPositions[person] = position }
            }
        }
        document.speakerCaptionPositions = speakerPositions.isEmpty ? nil : speakerPositions
        document.speakerCaptionStyles = options.addCaptions
            ? CaptionSpeakerOrder.styles(slots: options.speakerCaptionStyles, ordinals: captionOrdinals) : nil
        document.brandLayers = brandLayers.isEmpty ? nil : brandLayers
        // Express burns brand over its extraction, which holds the manual
        // cutaways; the full Wizard's cutaways cover the branded cut later,
        // unless they were all baked into the cuts (B-roll over Split).
        document.brandLayerStage = brandLayers.isEmpty || options.manualBRoll == true || cutawaysUnderBrand
            ? nil : TimelineDocument.brandUnderCutaways
        // Each cut's extraction falls back to "balanced" (its first clip's
        // framing camera when that names one; clips that name one use it).
        document.framingCamera = "balanced"
        document.musicMix = document.soundTrack.isEmpty ? nil : TimelineDocument.wizardMusicMix
        document.reelSpeed = ReelSpeed.valid(options.reelSpeed).map { ReelSpeed(speed: $0) }
    }

    private func jobsSourcePaths(_ plan: WizardPlan, sceneMap: [Int64: SceneRecord]) -> [String] {
        plan.clips.flatMap { [$0.sceneID] + $0.areaClips.map(\.sceneID) }
            .compactMap { sceneMap[$0]?.videoPath }
    }

    private func logPauseSkips(_ messages: [String], emit: @escaping @Sendable (String) -> Void) async {
        for message in messages {
            if let snapshot = WizardStrikeHighlightSnapshot.current {
                if await snapshot.shouldLogPauseSkip(message) { emit(message) }
            } else { emit(message) }
        }
    }

    /// Mark and snapshot each source under its claim, before any cut extracts.
    private func markPlannedStrikes(cutDocuments: [Int: TimelineDocument], database: Database,
                                    projectID: Int64?, additionalPaths: Set<String> = [],
                                    emit: @escaping @Sendable (String) -> Void) async throws -> MarkedStrikes {
        try Task.checkCancellation()
        let paths = WizardStrikeHighlights.sourcePaths(in: Array(cutDocuments.values)).union(additionalPaths)
        guard !paths.isEmpty else { return MarkedStrikes() }
        // Even unavailable/unknown paths have a snapshot: extraction must not
        // fall back to repeated database reads for these paths.
        var tracksByPath = Dictionary(uniqueKeysWithValues: paths.map { ($0, [StrikeHighlightRules.Track]()) })
        let videos: [VideoRecord]
        do {
            videos = try await database.fetchVideos(projectID: projectID)
        } catch {
            try Task.checkCancellation()
            emit("Strike highlights: could not load sources; continuing without marking — \(error.localizedDescription)")
            return MarkedStrikes(tracks: tracksByPath)
        }
        let context = WizardStrikeHighlightContext.current ?? .init()
        let snapshot = WizardStrikeHighlightSnapshot.current ?? WizardStrikeHighlightSnapshot()
        let sources = WizardStrikeHighlights.sources(for: paths, videos: videos)
        let marked = try await BoundedConcurrency.map(sources, limit: 2) { _, video in
            try Task.checkCancellation()
            guard video.isLocal else {
                emit("\(video.filename): not on this Mac; skipping strike marking")
                return (video.url.path, [StrikeHighlightRules.Track](), [Double]())
            }
            do {
                let result = try await StrikeHighlightMarker.mark(video: video, database: database,
                    isCurrent: context.isCurrent, didSave: context.didSave,
                    marking: { await context.marking(video.id, $0) }, snapshot: snapshot,
                    finder: WizardStrikeHighlights.finder, log: emit)
                return (video.url.path, result.tracks, result.contacts)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                emit("\(video.filename): strike marking failed; continuing — \(error.localizedDescription)")
                return (video.url.path, [StrikeHighlightRules.Track](), [Double]())
            }
        }
        var contactsByPath: [String: [Double]] = [:]
        for (path, tracks, contacts) in marked {
            tracksByPath[path] = tracks
            contactsByPath[path] = contacts
        }
        try Task.checkCancellation()
        return MarkedStrikes(tracks: tracksByPath, contacts: contactsByPath)
    }

    /// What marking hands a render: the drawable tracks per source path, and
    /// the impact times Pause on contact needs (drawable tracks drop them).
    struct MarkedStrikes: Sendable {
        var tracks: [String: [StrikeHighlightRules.Track]] = [:]
        var contacts: [String: [Double]] = [:]
    }

    /// The second half of `assemble`: cards, per-cut extraction with the
    /// burn-ins, join or compositor pass, music, Speech Polish, the quality
    /// gate, and the Library record carrying the prepared document.
    private func renderPrepared(_ unsettled: PreparedAssembly,
                                music: [(name: String, url: URL)],
                                options: WizardOptions,
                                database: Database,
                                sceneMap: [Int64: SceneRecord],
                                batchID: String?, selectionTakeID: Int64?, scratch: URL,
                                language: LanguageOutput = LanguageOutput(),
                                emit: @escaping @Sendable (String) -> Void) async throws -> AssemblyResult {
        var prepared = unsettled
        // The cards stay once the generated video that points at them is
        // recorded, even if saving its traits fails afterwards; until then a
        // failure or Stop takes them away.
        var cardsRecorded = false
        defer {
            if cardsRecorded { Self.removeIfEmpty(unsettled.cards) }
            else { try? FileManager.default.removeItem(at: unsettled.cards) }
        }
        // Even generated title/outro videos wait for the approved dub review.
        try await materializeCards(prepared)
        // Opened in Timelines, a version made without lip sync stays without it.
        if options.lipSync != true, prepared.document.dub?.enabled == true { prepared.document.dub?.lipSync = false }
        // Lip sync paid for before short lines were paced is not bought again for the pacing alone.
        if options.lipSync == true, prepared.document.dub?.enabled == true,
           prepared.document.dubLines?.contains(where: { $0.pacing?.made != nil }) == true {
            let sourcePath = { (clip: TimelineClip) in clip.videoFile ?? clip.sceneID.flatMap { sceneMap[$0]?.videoPath } }
            let places = await LipSyncFaces.places(paths: Set(prepared.document.videoTrack.compactMap(sourcePath)), database: database)
            prepared.document.dubLines = LipSyncTakes.keepingPaid(prepared.document, places: places,
                model: LipSyncService.chosenModel(), in: LipSyncTakes.all(),
                fingerprint: { try? SourceIdentityCache.shared.fingerprint(of: URL(fileURLWithPath: $0)) }, sourcePath: sourcePath)
        }
        // Express voice over: where each recording sits, and its caption lines per cut.
        let voice = await voiceOverPlan(prepared, options: options, database: database, emit: emit)
        // Every caption's words and times are known now, so the overlay can be moved clear of them.
        try await clearOverlayOverlaps(&prepared, voice: voice, options: options, database: database,
                                       sceneMap: sceneMap, scratch: scratch, emit: emit)
        let plan = prepared.plan
        let profile = prepared.profile
        var document = prepared.document
        let cutDocuments = prepared.cutDocuments
        let podcastCuts = prepared.podcastCuts
        let jobs = prepared.jobs
        let cutaways = prepared.cutaways
        let finalOverlayBlocks = prepared.finalOverlayBlocks
        let people = prepared.people
        let tagText = prepared.tagText
        let captionStyle = prepared.captionStyle
        let captionOrdinals = prepared.captionOrdinals
        let contentBoxes = prepared.contentBoxes
        let clipWatermark = prepared.clipWatermark
        let brandOverlayFiles = prepared.brandOverlays
        let clipCount = plan.clips.count
        // "Move each phrase" keeps captions clear of the placed overlays
        // (a title): their bands on each cut's own clock, as the Builder
        // plans them from this document.
        let phraseBands = CaptionPhraseLayout.bands(of: document)
        let jobStarts = phraseBands.isEmpty ? [] : Self.jobTimelineStarts(document: document, jobCount: jobs.count,
                                                                          introCard: prepared.introCard != nil)
        // Avoid text and faces: the reel-wide overlays are already placed, so
        // each cut's text keeps clear of them, on the cut's own clock.
        let reelText = Self.reelTextObstacles(finalOverlayBlocks, document: document, jobCount: jobs.count,
                                              introCard: prepared.introCard != nil, options: options,
                                              profile: profile, scratch: scratch)
        let captionFallbacks = WizardCaptionFallbackLog()
        var clipURLs: [URL] = []
        var clipTransitions: [String] = []

        let strikeHighlightTracks = prepared.strikeHighlightTracks
        // Dubbed clips caption the spoken lines, timed to the synthesized speech.
        let dubClips = Dictionary(uniqueKeysWithValues: document.videoTrack.map { ($0.uid, $0) })
        let linesByCut = Self.dubLinesByCut(document: document, cutCount: jobs.count)
        let dubLinesByJob: [Int: [DubLine]] = Dictionary(uniqueKeysWithValues: jobs.enumerated().map { position, job in
            if let linesByCut { return (job.index, linesByCut[position]) }
            // The main lane does not line up with the cuts: match by file as before.
            return (job.index, (document.dubLines ?? []).filter { line in
                guard let owner = dubClips[line.clipUID] else { return false }
                return owner.videoFile == job.scene.videoPath && !owner.muted
            })
        })
        let dubClocks = options.addCaptions
            ? await DubCaptionTiming.clocks(lines: document.dubLines ?? [], database: database) : [:]
        // Lip sync: each dubbed stretch of raw source gets a take before any
        // clip is cut, cropped or captioned, so the extraction reads the
        // synced picture and every later edit of the reel reuses it.
        var lipSyncTakes: [LipSyncTakes.Substitute] = []
        var lipSyncReport: LipSyncReport?
        if options.lipSync == true, document.dub?.enabled == true {
            let sourcePath = { (clip: TimelineClip) in clip.videoFile ?? clip.sceneID.flatMap { sceneMap[$0]?.videoPath } }
            let places = await LipSyncFaces.places(paths: Set(document.videoTrack.compactMap(sourcePath)), database: database)
            let requests = LipSyncTakes.requests(document: document, places: places, sourcePath: sourcePath)
            if requests.isEmpty {
                emit("Lip sync: no dubbed speech to sync in this reel")
                lipSyncReport = LipSyncReport(clips: 0, synced: 0, reason: LipSyncReport.nothingToSync, remedy: .nothing)
            } else {
                // Paid and remote: a failure keeps the reel, without lip sync where it failed.
                do {
                    let made = try await WizardTiming.measure("lip sync", emit: emit) {
                        try await LipSyncService().takes(for: requests, model: LipSyncService.chosenModel(),
                                                         scratch: scratch, sharing: .drive(database), log: emit)
                    }
                    lipSyncTakes = made.takes
                    lipSyncReport = LipSyncReport(clips: requests.count, synced: made.takes.count, reason: made.problem,
                                                  remedy: made.remedy)
                    emit("Lip sync: \(lipSyncTakes.count) of \(requests.count) clips use lip-synced picture")
                } catch is CancellationError {
                    throw CancellationError()
                } catch let declined as PaidAgain.Declined {
                    throw declined
                } catch {
                    try Task.checkCancellation()
                    emit("Lip sync skipped, the reel is made without it: \(error.localizedDescription)")
                    lipSyncReport = LipSyncReport(clips: requests.count, synced: 0, reason: error.localizedDescription,
                                                  remedy: LipSyncReport.remedy(for: error))
                }
            }
        }
        // Review flags: every framing fallback the extraction and compositor renders hit.
        let framingFallbacks = RenderFramingFallbackCollector()
        // What the reel ends up without, whichever step lost it.
        let losses = RenderLosses()
        let extracted = try await RenderLosses.$current.withValue(losses) { try await LipSyncTakes.$current.withValue(lipSyncTakes) {
          try await RenderFramingFallbackCollector.$current.withValue(framingFallbacks) {
            try await WizardTiming.measure("extract clips", emit: emit) {
                try await BoundedConcurrency.map(jobs, limit: FFmpeg.jobLimit) { position, job in
                    guard let cutDocument = cutDocuments[job.index] else {
                        throw AIError.unusableResponse("The planned clip has no render document.")
                    }
                    return try await self.renderPlannedClip(job.clip, index: job.index, of: clipCount,
                                                      scene: job.scene, sceneMap: sceneMap, options: options, cutDocument: cutDocument,
                                                      timing: prepared.pauseTimings[job.index] ?? WizardStrikePauses.timing(for: job.clip, contacts: [], seconds: nil),
                                                      contentBox: contentBoxes[job.index],
                                                      dubLines: dubLinesByJob[job.index] ?? [], dubClocks: dubClocks,
                                                      voiceCaptions: voice?.captions[job.index] ?? [],
                                                      fillerSpans: FillerCutRules.skipped(plan.appliedFillerSpans?[job.scene.videoID] ?? [],
                                                          playing: job.clip.start...max(job.clip.start, job.clip.end)),
                                                      captionStyle: captionStyle, captionFallbacks: captionFallbacks, captionOrdinals: captionOrdinals,
                                                      phraseBands: jobStarts.indices.contains(position)
                                                          ? phraseBands.map { $0.shifted(by: -jobStarts[position]) } : [],
                                                      brandOverlays: brandOverlayFiles, topOverlays: clipWatermark,
                                                      plannedNameTags: podcastCuts[job.index]?.textOverlays.filter { $0.design == "nameTag" }, nameTagPeople: people, tagText: tagText, profile: profile,
                                                      database: database, scratch: scratch,
                                                      strikeHighlightTracks: strikeHighlightTracks,
                                                      reelText: reelText[safe: position] ?? [], emit: emit)
                }
            }
          }
        } }

        for url in extracted {
            if clipURLs.count > clipTransitions.count && !clipURLs.isEmpty {
                // Boundary after a previous clip: planner transition if
                // available, else hard fade.
                clipTransitions.append(plan.transitions[safe: clipURLs.count - 1] ?? "fade")
            }
            clipURLs.append(url)
        }

        guard !clipURLs.isEmpty else {
            throw AIError.notConfigured("No clips could be extracted for this plan")
        }

        if let introCard = prepared.introCard {
            clipURLs.insert(introCard, at: 0)
            clipTransitions.insert(prepared.pauseJoins.incoming, at: 0)
        }
        if let outroCard = prepared.outroCard {
            clipTransitions.append(prepared.pauseJoins.outgoing)
            clipURLs.append(outroCard)
        }
        emit("Assembling \(clipURLs.count) segments...")
        let assembled = scratch.appendingPathComponent("assembled.mp4")
        // Timeline seconds to seconds of the joined reel, for the voice-over mix.
        var reelClock = RenderClock.identity
        if !prepared.bumperLog.isEmpty || !cutaways.isEmpty || !finalOverlayBlocks.isEmpty || document.dub?.enabled == true {
            // Ordinary clips already contain their captions/branding/layouts.
            // Bumpers, cutaways and the whole-video overlays are added here, using the
            // same exclusive compositor as Builder. The editable document retains originals.
            var compositorDocument = Self.preparedDocument(from: document, clipURLs: clipURLs, transitions: clipTransitions)
            // Speech Polish runs once on the final file, after music.
            compositorDocument.renderSettings.speechPolish = nil
            let baked = Self.bakedCutaways(in: prepared.cutDocuments)
            compositorDocument.videoTrack.removeAll { $0.isCutaway && (options.manualBRoll == true || baked.contains($0.originKey)) }
            // These blocks carry exactPlacement, so the compositor keeps them
            // where the Overlays editor shows them, in this pass and in Builder.
            if !finalOverlayBlocks.isEmpty { compositorDocument.overlayBlocks = finalOverlayBlocks }
            let brollScenes = cutaways.isEmpty ? [] : try await database.fetchScenes(projectID: options.projectID, scope: options.selectedRunIDs.isEmpty && !options.sourceSceneSelection ? .active : .history, includeExcluded: false)
            try await WizardTiming.measure("compositor", emit: emit) {
                // The normalized clips are already output-format files: the
                // compositor copies them as segments instead of encoding again.
                let result = try await RenderLosses.$current.withValue(losses) { try await RenderFramingFallbackCollector.$current.withValue(framingFallbacks) {
                    try await MultitrackRenderer(render: render).render(document: compositorDocument, scenes: brollScenes,
                        profile: profile, database: database, preview: true,
                        prerenderedSources: Set(clipURLs.map(\.path)), emit: emit)
                } }
                defer { try? FileManager.default.removeItem(at: result.url) }
                try FileManager.default.copyItemReplacing(at: result.url, to: assembled)
                reelClock = result.clock ?? .identity
            }
        } else {
            try await WizardTiming.measure("join clips", emit: emit) {
                let timed = prepared.pauseTimings.values.contains { !$0.pauses.isEmpty || $0.impactSplit }
                let durations = timed ? Self.preparedDocument(from: document, clipURLs: clipURLs,
                    transitions: clipTransitions).videoTrack.filter { !$0.isCutaway }.map(\.duration) : nil
                let joinOverlaps = JoinOverlaps()
                try await render.concatenate(clips: clipURLs, transitions: clipTransitions.map { Optional($0) },
                                             output: assembled, clipDurations: durations, overlaps: joinOverlaps)
                if voice != nil || document.reelSpeed != nil {
                    let clockClips = Self.preparedDocument(from: document, clipURLs: clipURLs,
                        transitions: clipTransitions).videoTrack.filter { !$0.isCutaway }.sorted { $0.startTime < $1.startTime }
                    reelClock = RenderClock(segmentStarts: clockClips.map(\.startTime),
                        segmentEnds: clockClips.map { $0.startTime + $0.duration }, joins: joinOverlaps)
                }
            }
        }
        if let voice, let level = options.voiceOverBedLevel, !voice.placed.isEmpty {
            emit("Adding voice over (\(voice.placed.count) recording\(voice.placed.count == 1 ? "" : "s"))...")
            try await WizardTiming.measure("voice over", emit: emit) {
                let voiced = scratch.appendingPathComponent("voiced.mp4")
                try await VoiceOverMixer.mix(video: assembled, lines: voice.placed.map {
                    VoiceOverMixer.Line(url: database.voiceTakeURL($0.take), start: reelClock.map($0.start),
                                        duration: $0.take.duration,
                                        bed: TelestrationVoice.isGenerated($0.take) ? 0 : nil)
                }, level: level, output: voiced)
                try FileManager.default.copyItemReplacing(at: voiced, to: assembled)
                try? FileManager.default.removeItem(at: voiced)
            }
        }

        // A little faster, when asked: everything said and shown is in place,
        // and the music comes after, at its own tempo.
        if let speed = document.reelSpeed?.speed {
            let pieces = ReelSpeed.pieces(document: document, speed: speed, clock: reelClock, duration: await FFmpeg.duration(of: assembled))
            emit("Speeding the reel up to \(ReelSpeed.label(speed))...")
            try await WizardTiming.measure("speed", emit: emit) {
                let faster = scratch.appendingPathComponent("faster.mp4")
                try await ReelSpeed.render(assembled, pieces: pieces, output: faster)
                try FileManager.default.copyItemReplacing(at: faster, to: assembled)
                try? FileManager.default.removeItem(at: faster)
            }
            document.reelSpeed?.pieces = pieces
            emit(String(format: "Speed: %.1fs is now %.1fs", pieces.last?.end ?? 0, ReelSpeed.seconds(pieces)))
        }

        let outputURL = try outputFile(profile: profile, plan: plan, duration: await FFmpeg.duration(of: assembled),
                                       language: language.code, runIncludesDub: language.groupID != nil)
        // Until the generated video is recorded, a failed or stopped finish
        // must not leave an unlisted file in the output folder.
        var recorded = false
        defer { if !recorded { try? FileManager.default.removeItem(at: outputURL) } }
        if let musicName = plan.musicName,
           let track = music.first(where: { $0.name == musicName }) {
            emit("Adding music (\(musicName))...")
            try await WizardTiming.measure("music", emit: emit) {
                try await render.overlayMusic(video: assembled, music: track.url, output: outputURL,
                                              volume: plan.musicVolume)
            }
        } else {
            if let musicName = plan.musicName {
                losses.note(.music)
                emit("Music '\(musicName)' is not in the music library; the reel is made without it")
            }
            try FileManager.default.copyItemReplacing(at: assembled, to: outputURL)
        }
        if let polish = document.renderSettings.speechPolish, polish.enabled {
            emit("Speech polish (\(polish.strength.label.lowercased()))…")
            try await WizardTiming.measure("speech polish", emit: emit) {
                try await SpeechPolish.applyInPlace(outputURL, settings: polish)
            }
        }

        var (finalDuration, quality) = await WizardTiming.measure("quality gate", emit: emit) {
            let finalDuration = await FFmpeg.duration(of: outputURL)
            return (finalDuration, ReelQualityGate.evaluate(plan: plan, scenes: sceneMap, output: outputURL,
                                                            duration: finalDuration, options: options))
        }
        quality.lipSync = lipSyncReport
        quality.missing = losses.missing
        if let missing = ReelPart.warning(losses.missing ?? []) { emit(missing) }
        emit("Checked: \(quality.logSummary)")
        for warning in quality.warnings { emit("Quality warning: \(warning)") }
        for failure in quality.failures { emit("Quality failure: \(failure)") }
        let reviewFlags = await Self.reviewFlags(document: document, sceneMap: sceneMap, quality: quality,
            fallbacks: framingFallbacks.all, database: database)
        if !reviewFlags.isEmpty { emit("Review flags: \(reviewFlags.count) moment(s) to check in the Builder") }

        // Persist the Builder-editable document for this render — clips with
        // their source ranges and transitions, overlay items with timing,
        // and the music block — so "Open in Builder" can load any wizard
        // video for editing. (Replaces the legacy flat Python format.)
        let timelineJSON = (try? JSONEncoder().encode(document))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        // The planner that actually answered — not a prediction of the
        // dispatcher's first choice.
        let attribution = (provider: plan.provenance?.provider, model: plan.provenance?.model)
        let qualityJSON = (try? JSONEncoder().encode(quality))
            .flatMap { String(data: $0, encoding: .utf8) }
        // The plan's clips with the model's per-clip reasons: reviews show
        // them, and review signals quote them back ("planner's intent was…").
        let planClips: [[String: Any]] = plan.clips.enumerated().map { index, clip in
            var entry: [String: Any] = ["clip_index": index,
                                        "scene_id": clip.sceneID,
                                        "start": clip.start.rounded(toPlaces: 2),
                                        "end": clip.end.rounded(toPlaces: 2),
                                        "speed": clip.speed]
            if let reason = clip.reason { entry["reason"] = reason }
            return entry
        }
        let planClipsJSON = (try? JSONSerialization.data(withJSONObject: planClips))
            .flatMap { String(data: $0, encoding: .utf8) }
        let saveStarted = ContinuousClock.now
        let recordID = try await database.insertGeneratedVideo(path: outputURL.path,
                                                               duration: finalDuration.rounded(toPlaces: 1),
                                                               timelineJSON: timelineJSON,
                                                               wizardProvider: attribution.provider,
                                                               wizardModel: attribution.model,
                                                               projectID: options.projectID, selectionTakeID: selectionTakeID,
                                                               rationale: plan.rationale, batchID: batchID,
                                                               qualityJSON: qualityJSON,
                                                               planClipsJSON: planClipsJSON,
                                                               settings: WizardRunSettings(options: options, stackLevel: options.stackLevel, sourceProfile: profile.profileName,
                                                                   sourceVideoPaths: Array(Set(plan.clips.compactMap { sceneMap[$0.sceneID]?.videoPath })).sorted(),
                                                                   sourceSceneIDs: plan.clips.map(\.sceneID), modelPrompts: AIRunCapture.current?.prompts ?? [:]),
                                                               roles: (plan.provenance.map { [AIRole(role: "Plan", provenance: $0)] } ?? [])
                                                                   + (AIRunCapture.current?.roles.filter { $0.provenance.task == "broll" || $0.provenance.task == "translate" || $0.provenance.task == "dub_translation" } ?? []),
                                                               reviewFlagsJSON: ReviewFlagBuilder.encode(reviewFlags),
                                                               planJSON: prepared.recordedPlanJSON,
                                                               language: language.code, languageGroupID: language.groupID)
        recorded = true
        cardsRecorded = true
        try await database.saveGeneratedTraits(videoID: recordID,
                                               traits: .derive(document: document,
                                                               scenes: Array(sceneMap.values),
                                                               plan: plan))
        emit(WizardTiming.line("save record", saveStarted.duration(to: .now)))
        // Reel traits (detectors over the finished file) belong to finishReel:
        // they are not needed until the critique, and Express overlaps them
        // with the next render.
        return AssemblyResult(url: outputURL, duration: finalDuration, recordID: recordID, document: document)
    }

    /// The moments of a finished reel worth a second look: speaker turns
    /// under its clips, framing fallbacks, and the quality gate's notes.
    private static func reviewFlags(document: TimelineDocument, sceneMap: [Int64: SceneRecord],
                                    quality: ReelQualityReport, fallbacks: [RenderFramingFallback],
                                    database: Database) async -> [ReviewFlag] {
        let paths = Set(document.videoTrack.compactMap(\.videoFile))
        let videoIDs = Set(sceneMap.values.filter { paths.contains($0.videoPath) }.map(\.videoID))
            .union(document.videoTrack.compactMap { $0.sceneID.flatMap { sceneMap[$0]?.videoID } })
        var turns: [SpeakerTurn] = []
        for videoID in videoIDs.sorted() {
            turns += (try? await database.fetchSpeakerTurns(videoID: videoID)) ?? []
        }
        return ReviewFlagBuilder.flags(document: document, scenes: sceneMap, turns: turns, quality: quality,
                                       renderFallbacks: ReviewFlagBuilder.anchored(fallbacks, in: document))
    }

    /// The look the options ask for, when the local ffmpeg can render it.
    nonisolated static func lookEffect(for options: WizardOptions) -> EffectSpec? {
        guard let name = options.lookPreset?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name != "none", EffectCatalog.isAvailable(name) else { return nil }
        return EffectSpec(preset: name, intensity: min(1, max(0.05, options.lookIntensity ?? 1)))
    }

    /// All footage reaches the segment cache through its prepared document.
    /// Burn-ins use output time; the document retains the original source clock.
    /// The recordings placed on this reel and their caption lines per job.
    private nonisolated struct VoiceOverPlan {
        var placed: [VoiceOverPlacement.Placed] = []
        /// Caption lines by job index, on each cut's own output clock.
        var captions: [Int: [TranscriptSegment]] = [:]
        /// Where each job's cut starts on the timeline.
        var starts: [Int: Double] = [:]
    }

    /// Express's "Avoid overlaps": moves the overlay just far enough up or
    /// down to clear the captions, name tags and other overlays that are on
    /// screen while it is, in the render and in the editable document.
    private func clearOverlayOverlaps(_ prepared: inout PreparedAssembly, voice: VoiceOverPlan?, options: WizardOptions,
                                      database: Database, sceneMap: [Int64: SceneRecord], scratch: URL,
                                      emit: @escaping @Sendable (String) -> Void) async throws {
        // The overlay's "Avoid text and faces" switch alone: the retired
        // "Avoid overlaps" flag older settings still hold cannot keep it on.
        guard TextAvoidanceOptions.avoids(.overlays, options),
              let id = prepared.fixedOverlayID,
              let index = prepared.finalOverlayBlocks.firstIndex(where: { $0.uid == id }) else { return }
        let block = prepared.finalOverlayBlocks[index]
        let window = block.startTime...max(block.startTime, block.endTime)
        let measure = OverlayMeasure(width: RenderEngine.outputWidth, height: RenderEngine.outputHeight,
                                     textStyles: prepared.profile.textStyles ?? [], scratch: scratch)
        let design = measure.boxes(of: [block], within: window)
        guard !design.isEmpty else { return }

        // Captions, word by word, on the timeline's clock.
        var obstacles: [OverlayAvoidance.Box] = []
        if options.addCaptions {
            let planned = try await MultitrackRenderer(render: render).wizardCaptions(
                document: prepared.document, scenes: Array(sceneMap.values), profile: prepared.profile,
                database: database, emit: { _ in })
            var overlays = planned.overlays
            // The render plans voice-over pages against the same bands.
            let phraseBands = CaptionPhraseLayout.bands(of: prepared.document)
            for (job, lines) in voice?.captions ?? [:] {
                guard let start = voice?.starts[job] else { continue }
                let position = options.captionPositionOverride ?? "auto"
                let pages = CaptionOverlayPlan.pages(segments: lines, renderers: planned.renderers, sourceStart: 0, speed: 1,
                    duration: lines.map(\.end).max() ?? 0, position: position,
                    language: options.effectiveCaptionLanguage ?? "")
                overlays += try CaptionOverlayPlan.plan(pages: pages, style: planned.renderers.base.style,
                                                        styles: planned.renderers.styles,
                                                        bands: phraseBands.map { $0.shifted(by: -start) }).overlays.map {
                    var overlay = $0
                    overlay.start += start
                    overlay.end += start
                    return overlay
                }
            }
            obstacles += await measure.boxes(of: overlays, renderers: planned.renderers, within: window)
        }
        // Name tags, headlines and stats already have their places on the document.
        let finalIDs = Set(prepared.finalOverlayBlocks.map(\.uid))
        var rest = prepared.document
        rest.overlayBlocks.removeAll { finalIDs.contains($0.uid) || $0.uid == id }
        obstacles += measure.boxes(of: rest, within: window)
        // Brand artwork never moves the overlay, but it is not moved onto it either.
        let others = prepared.finalOverlayBlocks.filter { $0.uid != id }
        let brand = measure.boxes(of: others, within: window)
            + prepared.brandOverlays.compactMap { measure.box(of: $0, window: window) }
        try Task.checkCancellation()

        switch OverlayAvoidance.resolve(design: design, obstacles: obstacles, brand: brand,
                                        frame: measure.frame(safeArea: options.resolvedSafeArea)) {
        case .clear: return
        case .blocked:
            emit("Overlay '\(block.name)' overlaps other text and there is no free space to move it to")
        case .move(let dy):
            let moved = WizardFixedOverlay.moved(block.composition, dx: 0, dy: Double(dy) / Double(measure.height))
            prepared.finalOverlayBlocks[index].composition = moved
            if let saved = prepared.document.overlayBlocks.firstIndex(where: { $0.uid == id }) {
                prepared.document.overlayBlocks[saved].composition = moved
            }
            emit("Overlay '\(block.name)' moved \(dy < 0 ? "up" : "down") \(Int((abs(dy) / CGFloat(measure.height) * 100).rounded()))% to clear other text")
        }
    }

    /// Express voice over (docs/Express-Voice-Over-Plan.md): the project's
    /// recordings whose footage is in this reel. Nil when the run has none.
    private func voiceOverPlan(_ prepared: PreparedAssembly, options: WizardOptions, database: Database,
                               emit: @escaping @Sendable (String) -> Void) async -> VoiceOverPlan? {
        guard options.voiceOverBedLevel != nil, let projectID = options.projectID, !prepared.jobs.isEmpty else { return nil }
        let videoIDs = Array(Set(prepared.jobs.map(\.scene.videoID))).sorted()
        guard var takes = try? await database.fetchVoiceTakes(projectID: projectID, videoIDs: videoIDs),
              !takes.isEmpty else { return nil }
        // The cuts' places on the timeline: the same slots and joins the assembly uses.
        let cards = (prepared.introCard != nil ? 1 : 0) + (prepared.outroCard != nil ? 1 : 0)
        let placeholders = (0..<(prepared.jobs.count + cards)).map { URL(fileURLWithPath: "/voice-slot-\($0)") }
        var joins = (0..<max(0, prepared.jobs.count - 1)).map { prepared.plan.transitions[safe: $0] ?? "fade" }
        if prepared.introCard != nil { joins.insert(prepared.pauseJoins.incoming, at: 0) }
        if prepared.outroCard != nil { joins.append(prepared.pauseJoins.outgoing) }
        var joinedDocument = Self.preparedDocument(from: prepared.document, clipURLs: placeholders, transitions: joins)
        let baked = Self.bakedCutaways(in: prepared.cutDocuments)
        joinedDocument.videoTrack.removeAll { $0.isCutaway && (options.manualBRoll == true || baked.contains($0.originKey)) }
        // Captions are burned into each cut before the join, so the clock the
        // join will produce is worked out here, from the renderer's own
        // segments and joins. B-roll resolves through its scenes, as it does there.
        let brollScenes = joinedDocument.videoTrack.contains(where: \.isCutaway)
            ? ((try? await database.fetchScenes(projectID: options.projectID,
                scope: options.selectedRunIDs.isEmpty && !options.sourceSceneSelection ? .active : .history,
                includeExcluded: false)) ?? [])
            : []
        // Only bumpers are real files here; one missing at either end is left
        // out of the reel, and the slots below are where the cuts then sit.
        let placeholderPaths = Set(placeholders.map(\.path))
        let joinedReel = WizardPreviewClips.assembly(of: joinedDocument, scenes: brollScenes,
            xfadeDuration: RenderContext.transitions.xfadeDuration,
            exists: { placeholderPaths.contains($0) || FileManager.default.fileExists(atPath: $0) })
        let main = joinedReel.document.videoTrack.filter { !$0.isCutaway }.sorted { $0.startTime < $1.startTime }
        // A cut's slot is found by its file, not by position: a cut that plays
        // as several pieces (split by a bumper) must not shift later cuts.
        let pieces = Dictionary(grouping: main.filter { !$0.bumper }, by: { $0.videoFile ?? "" })
        let offset = prepared.introCard != nil ? 1 : 0
        var cuts: [(job: Int, cut: VoiceOverPlacement.Cut)] = []
        for (position, job) in prepared.jobs.enumerated() {
            guard let path = placeholders[safe: position + offset]?.path,
                  let own = pieces[path], let slot = own.first else { continue }
            let timing = prepared.pauseTimings[job.index]
                ?? WizardStrikePauses.timing(for: job.clip, contacts: [], seconds: nil)
            let played = own.reduce(0) { $0 + $1.duration }
            cuts.append((job.index, VoiceOverPlacement.Cut(videoID: job.scene.videoID, sourceStart: job.clip.start,
                sourceEnd: job.clip.end, speed: job.clip.speed, reelStart: slot.startTime,
                reelDuration: played > 0 ? played : timing.outputDuration, pauses: timing.pauses, stretches: timing.stretches)))
        }
        // Placement reads only each take's source time and length, so the
        // recordings over other footage are dropped before any download or
        // translation is spent on them.
        let total = takes.count
        let overReel = Set(VoiceOverPlacement.place(takes, in: cuts.map(\.cut)).map(\.take.id))
        guard !overReel.isEmpty else {
            emit("Voice over: none of the \(total) recording\(total == 1 ? "" : "s") sits over footage in this reel")
            return nil
        }
        if overReel.count < total {
            emit("Voice over: \(total - overReel.count) recording(s) left out; their footage is not in this reel")
        }
        takes = takes.filter { overReel.contains($0.id) }
        // A teammate's recordings: their audio comes from the team's Drive folder.
        let fetched = await VoiceTakeDrive.shared.fetchMissing(takes, database: database)
        if fetched > 0 { emit("Fetched \(fetched) shared voice recording\(fetched == 1 ? "" : "s")") }
        let audible = takes.filter { FileManager.default.fileExists(atPath: database.voiceTakeURL($0).path) }
        let silent = takes.count - audible.count
        if silent > 0 { emit("\(silent) voice recording\(silent == 1 ? " has" : "s have") no audio on this Mac and will be left out") }
        // Left out for real: a take with no audio must not be translated,
        // placed, hide the footage's captions or burn captions of its own.
        takes = audible
        guard !takes.isEmpty else { return nil }
        if options.addCaptions, let target = options.effectiveCaptionLanguage, !target.isEmpty {
            takes = await VoiceOverTranscriber.translateMissing(takes, target: target, ai: ai, database: database, log: emit)
        }
        var plan = VoiceOverPlan(placed: VoiceOverPlacement.place(takes, in: cuts.map(\.cut)))
        guard !plan.placed.isEmpty else { return nil }
        plan.starts = Dictionary(cuts.map { ($0.job, $0.cut.reelStart) }, uniquingKeysWith: { first, _ in first })
        if options.addCaptions {
            // On the joined reel's clock, where a crossfade has pulled the later
            // cuts earlier: the words stay under the voice across the join.
            let reelCuts = VoiceOverPlacement.joined(cuts.map(\.cut), clock: joinedReel.clock)
            // The places chosen above, not a second choice: sound and words stay together.
            let onReel = VoiceOverPlacement.moved(plan.placed, onto: reelCuts)
            for (entry, cut) in zip(cuts, reelCuts) {
                let lines = VoiceOverPlacement.captions(for: cut, placed: onReel,
                                                        language: options.effectiveCaptionLanguage)
                if !lines.isEmpty { plan.captions[entry.job] = lines }
            }
        }
        return plan
    }

    private func renderPlannedClip(_ clip: WizardPlanClip, index: Int, of total: Int,
                                    scene: SceneRecord, sceneMap: [Int64: SceneRecord] = [:],
                                    options: WizardOptions, cutDocument: TimelineDocument, timing: WizardStrikePauses.Timing,
                                    contentBox: RenderEngine.ContentBox?, dubLines: [DubLine] = [],
                                    dubClocks: [UUID: [TranscriptWord]] = [:],
                                    voiceCaptions: [TranscriptSegment] = [],
                                    fillerSpans: [ClosedRange<Double>] = [],
                                    captionStyle: CaptionStyle, captionFallbacks: WizardCaptionFallbackLog,
                                    captionOrdinals: [String: Int] = [:],
                                    phraseBands: [CaptionPhraseLayout.Band] = [],
                                    brandOverlays: [URL] = [], topOverlays: [RenderEngine.ClipOverlay] = [],
                                    plannedNameTags: [TextOverlayItem]? = nil, nameTagPeople: [PersonRecord] = [], tagText: [String: String], profile: BrandProfile,
                                    database: Database, scratch: URL,
                                    strikeHighlightTracks: [String: [StrikeHighlightRules.Track]] = [:],
                                    reelText: [TextAvoidance.Obstacle] = [],
                                    emit: @escaping @Sendable (String) -> Void) async throws -> URL {
        let lookEffect = Self.lookEffect(for: options)
        // Keep pagination and timed artwork on the planned screen clock,
        // then map every window once. Extraction uses timing.outputDuration;
        // the cut document owns the original source ranges and held frames.
        let duration = timing.plannedDuration
        // Screen recordings and reposts bake black bars into the pixels, so
        // the file's aspect lies about the footage. Crop to the detected
        // content box and treat the CONTENT's aspect as the wide signal —
        // otherwise a landscape fight inside a portrait recording letterboxes
        // no matter what the user asks for. Document rendering retains the
        // original source clock and intersects its windows with this box.
        // `prepareAssembly` detected it (the editable document records it).
        let mode = contentBox == nil ? "" : "bars removed"
        emit("Extracting clip \(index + 1)/\(total) " +
             String(format: "[%.1fs +%.1fs]", clip.start, timing.outputDuration) +
             " from \(scene.videoFilename)\(mode.isEmpty ? "" : " (\(mode))")")

        // Brand layers (watermark, headline) ride every clip start-to-end.
        var outputClockOverlays: [RenderEngine.ClipOverlay] = []
        var overlays: [RenderEngine.ClipOverlay] = brandOverlays.map {
            RenderEngine.ClipOverlay(png: $0, x: 0, y: 0, start: 0, end: duration)
        }
        // What each picture is, for Avoid text and faces (one role per
        // overlay, in step with `overlays` and `outputClockOverlays`).
        var outputClockRoles: [ClipTextPlacement.Role] = []
        var nextGroup = 0
        func group() -> Int { nextGroup += 1; return nextGroup }
        // The headline is the title; the watermark stays where the brand put it.
        var roles: [ClipTextPlacement.Role] = brandOverlays.map {
            $0.lastPathComponent.hasPrefix(BrandRenderer.headlineName) ? .init(kind: .title, group: group()) : .fixed
        }
        // Planned tags (podcast pieces) already skip a person introduced in an
        // earlier piece, and keep someone who first speaks after a filler
        // cut; `ordinary` applies `WizardNameTags.shows` itself.
        if options.usesNameTags {
            let renderer = TextOverlayRenderer(videoWidth: RenderEngine.outputWidth,
                                               videoHeight: RenderEngine.outputHeight, textStyles: profile.textStyles ?? [])
            let imageAspects = await TextOverlayRenderer.tagImageAspects(profile.tagStyle(id: options.nameTagStyleID))
            let tags = plannedNameTags
                ?? WizardNameTags.ordinary(clip: clip, scene: scene, duration: duration, people: nameTagPeople, tagText: tagText,
                                          options: options, captionStyle: captionStyle, profile: profile,
                                          imageAspects: imageAspects)
            for item in tags {
                let png = try renderer.render(item, to: scratch)
                overlays.append(RenderEngine.ClipOverlay(png: png, x: 0, y: 0, start: item.startTime, end: item.endTime))
                roles.append(.init(kind: .nameTags, group: group()))
            }
        }
        if options.enableTextOverlays && !options.usesNameTags {
            let renderer = TextOverlayRenderer(videoWidth: RenderEngine.outputWidth,
                                               videoHeight: RenderEngine.outputHeight, textStyles: profile.textStyles ?? [])
            for introduction in clip.speakerIntroductions {
                guard let png = try? renderer.render(introduction, to: scratch) else { continue }
                overlays.append(RenderEngine.ClipOverlay(png: png, x: 0, y: 0,
                                                         start: introduction.startTime,
                                                         end: introduction.endTime))
                roles.append(.init(kind: .nameTags, group: group()))
            }
        }
        if options.addCaptions {
            // Transcript times are in source-video time; shift into clip time.
            let renderer = CaptionRenderer(videoWidth: RenderEngine.outputWidth,
                                           videoHeight: RenderEngine.outputHeight,
                                           style: captionStyle.applyingSharedStyle(profile.textStyles ?? []), safeArea: options.resolvedSafeArea,
                                           safeAreaOnly: options.safeAreaOnly == true)
            let renderers = CaptionRendererSet(base: renderer,
                speakerStyles: profile.speakerCaptionStyles(runStyleID: options.captionStyleID,
                    overrides: CaptionSpeakerOrder.styles(slots: options.speakerCaptionStyles, ordinals: captionOrdinals)))
            let captionSpeed = clip.speed
            let dubbed = DubPlanning.captionSegments(lines: dubLines, sourceStart: clip.start, sourceEnd: clip.end,
                                                    speed: captionSpeed, words: dubClocks)
            let sourceSegments: [TranscriptSegment]
            if !dubbed.isEmpty {
                sourceSegments = dubbed
            } else { do {
                sourceSegments = try await captionSegments(videoID: scene.videoID, filename: scene.videoFilename,
                    start: clip.start, end: clip.end, language: options.effectiveCaptionLanguage,
                    database: database, fallbacks: captionFallbacks, fillerSpans: fillerSpans, emit: emit)
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                RenderLosses.note(.captions)
                emit("Captions: could not read \(scene.videoFilename) (\(error)) — skipping captions")
                sourceSegments = []
            } }
            // Where a voice-over line plays, it replaces the footage's own caption.
            let captionSource = VoiceOverPlacement.footage(sourceSegments, hiddenBy: voiceCaptions,
                clipStart: clip.start, speed: captionSpeed, timing: timing)
            // Missing speaker evidence falls back to the run style.
            let needsSpeakers = captionStyle.resolvedSpeakerColors || renderers.usesSpeakers
                || options.speakerCaptionPositions?.isEmpty == false
            let evidence = needsSpeakers
                ? await CaptionSpeakerEvidence.load(database: database, videoID: scene.videoID)
                : CaptionSpeakerEvidence()
            try Task.checkCancellation()
            let pages = CaptionOverlayPlan.pages(segments: captionSource, renderers: renderers,
                sourceStart: clip.start, speed: captionSpeed, duration: duration,
                position: options.captionPositionOverride ?? "auto", language: options.effectiveCaptionLanguage ?? "",
                speakerTurns: evidence.turns, speakerRows: evidence.rows, speakerPositions: { person in
                    CaptionSpeakerOrder.position(forPerson: person, ordinals: captionOrdinals,
                        positions: options.speakerCaptionPositions, runPosition: options.captionPositionOverride ?? "auto")
                })
            let captionPlan = try CaptionOverlayPlan.plan(pages: pages, style: captionStyle, styles: renderers.styles,
                                                          bands: phraseBands)
            if captionPlan.usedRevealFallback { emit("Captions: input limit reached; simplified word reveal or motion for this clip") }
            if captionPlan.usedPageFallback { emit("Captions: over 400 inputs; using static page overlays for this clip") }
            let cache = CaptionPNGCache(renderers: renderers, directory: scratch)
            for overlay in captionPlan.overlays {
                // One caption that fails to rasterize is skipped, and the reel says so.
                guard let rendered = try? await cache.rendered(overlay.raster) else {
                    try Task.checkCancellation()
                    RenderLosses.note(.captions)
                    continue
                }
                let (x, y) = cache.renderer(styleID: overlay.raster.styleID)
                    .position(for: rendered, positionOverride: overlay.position)
                overlays.append(RenderEngine.ClipOverlay(png: rendered.pngURL, x: x, y: y,
                                                         start: overlay.start, end: overlay.end))
                roles.append(.init(kind: .captions))
            }
            if !voiceCaptions.isEmpty {
                // Voice-over lines are already on this cut's output clock. They are
                // paged apart from the footage's, so a pause on contact never
                // squeezes the words spoken during the hold.
                let voicePages = CaptionOverlayPlan.pages(segments: voiceCaptions, renderers: renderers,
                    sourceStart: 0, speed: 1, duration: timing.outputDuration,
                    position: options.captionPositionOverride ?? "auto", language: options.effectiveCaptionLanguage ?? "",
                    speakerTurns: [], speakerRows: [], speakerPositions: { _ in options.captionPositionOverride ?? "auto" })
                // Same bands as the footage's pages: a phrase-layout style keeps
                // voice-over lines off the fixed overlay too.
                let voicePlan = try CaptionOverlayPlan.plan(pages: voicePages, style: captionStyle, styles: renderers.styles,
                                                            bands: phraseBands)
                for overlay in voicePlan.overlays {
                    guard let rendered = try? await cache.rendered(overlay.raster) else {
                        try Task.checkCancellation()
                        continue
                    }
                    let (x, y) = cache.renderer(styleID: overlay.raster.styleID)
                        .position(for: rendered, positionOverride: overlay.position)
                    outputClockOverlays.append(RenderEngine.ClipOverlay(png: rendered.pngURL, x: x, y: y,
                                                                        start: overlay.start, end: overlay.end))
                    outputClockRoles.append(.init(kind: .captions))
                }
            }
        }
        if let overlayText = clip.textOverlay, options.enableTextOverlays {
            // Punchy text overlay — styled preset or user template
            // composition (full-frame PNGs, so x/y are 0).
            let (composition, isTemplate) = wizardPlanOverlay(for: clip, text: overlayText)
            // The overlay's pictures move as one.
            let overlayRole = ClipTextPlacement.Role(kind: .overlays, group: group())
            let renderer = TextOverlayRenderer(videoWidth: RenderEngine.outputWidth,
                                               videoHeight: RenderEngine.outputHeight, textStyles: profile.textStyles ?? [])
            if isTemplate {
                // Template items keep their own windows within the clip;
                // enable windows can't animate here, so they hard-cut.
                let imageRenderer = ImageOverlayRenderer(videoWidth: RenderEngine.outputWidth,
                                                         videoHeight: RenderEngine.outputHeight)
                for item in composition.images {
                    let end = item.unbounded ? duration : min(item.endTime, duration)
                    guard end > item.startTime,
                          let png = try? imageRenderer.render(item, to: scratch) else { continue }
                    overlays.append(RenderEngine.ClipOverlay(png: png, x: 0, y: 0,
                                                             start: item.startTime, end: end))
                    roles.append(overlayRole)
                }
                for item in composition.texts {
                    let end = item.unbounded ? duration : min(item.endTime, duration)
                    guard end > item.startTime,
                          let png = try? renderer.render(item, to: scratch) else { continue }
                    // A single full-length item can use the animated path.
                    if item.startTime == 0, end >= duration - 0.05 {
                        let animation = ["fade", "pop", "slide_up", "slide_left", "slide_right"]
                            .contains(item.transIn)
                            ? item.transIn : "fade"
                        overlays.append(RenderEngine.ClipOverlay(png: png, x: 0, y: 0,
                                                                 start: nil, end: nil,
                                                                 animation: animation))
                        roles.append(overlayRole)
                    } else {
                        overlays.append(RenderEngine.ClipOverlay(png: png, x: 0, y: 0,
                                                                 start: item.startTime, end: end))
                        roles.append(overlayRole)
                    }
                }
            } else if let item = composition.texts.first {
                let animation = clip.overlayAnimation ?? "fade"
                let wordCount = TextOverlayRenderer.wordCount(item.text)
                if animation == WordRevealSchedule.animation, wordCount > 1 {
                    // One progressive PNG per word, hard-cut on staggered
                    // windows; the full-text PNG holds from the last reveal
                    // to the end.
                    for step in WordRevealSchedule.steps(duration: timing.outputDuration, wordCount: wordCount) {
                        guard let png = try? renderer.render(item, to: scratch,
                                                             visibleWords: step.visibleWords) else { continue }
                        outputClockOverlays.append(RenderEngine.ClipOverlay(png: png, x: 0, y: 0,
                                                                            start: step.start, end: step.end))
                        outputClockRoles.append(overlayRole)
                    }
                } else if let png = try? renderer.render(item, to: scratch) {
                    overlays.append(RenderEngine.ClipOverlay(
                        png: png, x: 0, y: 0, start: nil, end: nil,
                        animation: animation == "word_reveal" ? "fade" : animation))
                    roles.append(overlayRole)
                }
            }
        }

        overlays += topOverlays
        roles += Array(repeating: .fixed, count: topOverlays.count)
        if !timing.pauses.isEmpty || !timing.stretches.isEmpty {
            for index in overlays.indices {
                overlays[index].start = overlays[index].start.map { timing.outputTime($0) }
                overlays[index].end = overlays[index].end.map { timing.outputTime($0) }
            }
        }
        overlays += outputClockOverlays
        roles += outputClockRoles
        let moving = Set(TextAvoidanceOptions.Kind.allCases.filter { TextAvoidanceOptions.avoids($0, options) })
        let measure = OverlayMeasure(width: RenderEngine.outputWidth, height: RenderEngine.outputHeight,
                                     textStyles: profile.textStyles ?? [], scratch: scratch)
        let placement = moving.isEmpty ? nil : ClipTextPlacement.Request(
            roles: roles, moving: moving, tolerance: TextAvoidanceOptions.tolerance(options),
            frame: measure.frame(safeArea: options.resolvedSafeArea), drawn: reelText)
        let output = scratch.appendingPathComponent("clip_\(index).mp4")
        let sources = sceneMap.merging([scene.id: scene]) { _, current in current }
        try await ExpressPodcastRenderer.extract(document: cutDocument, scenes: Array(sources.values),
            profile: profile, database: database, render: render, camera: cutDocument.videoTrack.first?.framingPlan?.camera ?? "balanced",
            overlays: overlays, look: lookEffect, mute: options.muteSource,
            clipNumber: index + 1, duration: timing.outputDuration, output: output,
            contentSource: scene.videoURL, contentBox: contentBox,
            strikeHighlightTracks: strikeHighlightTracks, placement: placement, emit: emit)
        return output
    }

    /// Output naming per wizard.py: <output>/<YYYY-MM-DD>/wiz-<dur>-<n>.mp4.
    private func outputFile(profile: BrandProfile, plan: WizardPlan, duration: Double,
                            language: String? = nil, runIncludesDub: Bool = false) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let directory = profile.outputFolderURL.appendingPathComponent(formatter.string(from: Date()),
                                                                       isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // "<what-it-is>-<duration>s.mp4", e.g. du-plessis-strickland-split-
        // decision-18s.mp4 — the planner names the reel as part of the plan;
        // a second render of the same name gets -2, -3, … (the .md run
        // report sits next to the mp4 under the same base name).
        let totalDuration = Int(duration.rounded())
        let base = LanguageTarget.outputBase(name: plan.outputBaseName, language: language,
                                             runIncludesDub: runIncludesDub, seconds: totalDuration)
        var url = directory.appendingPathComponent("\(base).mp4")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(base)-\(counter).mp4")
            counter += 1
        }
        return url
    }
}

nonisolated private final class WizardEditorDocumentBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: TimelineDocument?
    var value: TimelineDocument? { lock.withLock { stored } }
    func set(_ document: TimelineDocument) { lock.withLock { stored = document } }
}
