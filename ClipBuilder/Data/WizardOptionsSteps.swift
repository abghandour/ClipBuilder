import Foundation

/// Saved answers for step 1; absent fields retain the current app defaults.
nonisolated struct WizardStep1Options: Codable, Sendable {
    var sourceSceneSelection: Bool?
    var sourceSceneIDs: Set<Int64>?
    var sourceVideoPaths: Set<String>?
    var sourcesRestricted: Bool?
    var selectedRunIDs: Set<Int64>?
    var favoritesOnly: Bool?
    var sourcePeople: [String]?
    var stackLevel: String?
    var projectID: Int64?
    var formatPreset: String?
    var targetDurationSeconds: Int?
    var highlightMaxSeconds: Double?
    var highlightMaxCount: Int?
    var aiInstructions: String?
    var pinnedOverlayText: String?
    var tastePreset: String?
    var useFightResearch: Bool?
    var screenCropLayouts: [String]?
    var critiqueLoop: Bool?
    var critiqueTargetScore: Int?
    var critiqueMaxVersions: Int?
    var modelOverride: String?
    var templateJSON: String?
    var templateLabel: String?
    var workflow: WizardWorkflow?
}

/// Saved answers for step 2; absent fields retain the current app defaults.
nonisolated struct WizardStep2Options: Codable, Sendable {
    var renderSettings: RenderSettings?
    var pacing: EditPacing?
    var useMusic: Bool?
    var muteSource: Bool?
    var musicFolder: String?
    var musicTrack: String?
    var addCaptions: Bool?
    var enableTextOverlays: Bool?
    var strikeStats: Bool?
    var drawnPauses: Bool?
    var removeFillerWords: Bool?
    var strikeHighlightStyle: String?
    var strikeHighlights: Bool?
    var strikeImpactFreeze: Double?
    var strikeSlowMotion: String?
    var strikeFlash: Bool?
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
    var captionPosition: String?
    var speakerCaptionPositions: [String: String]?
    var speakerCaptionStyles: [String: String]?
    var aiModels: [String: String]?
    var captionStyleID: String?
    var captionLanguage: String?
    var dubLanguage: String?
    var dubLanguages: [String]?
    var dubLanguagesFrom: String?
    var lipSync: Bool?
    var lipSyncOff: [String]?
    var dubRoomSound: Bool?
    var reelSpeed: Double?
    var dubContext: Bool?
    var dubExpressive: Bool?
    var pinnedOverlayTemplate: String?
    var overlayStyle: String?
    var overlayAnimation: String?
    var overlayPlacement: String?
    var allowedTransitions: [String]?
    var highlightFraming: CropRecipe.Kind?
    var interviewZoom: Double?
    var interviewZoomMoves: Bool?
    var interviewCuts: Bool?
    var interviewPunchIn: String?
    var podcastFraming: PodcastFramingMode?
    var framingCamera: String?
    var useBRoll: Bool?
    var brollInstructions: String?
    var includeIntroBumper: Bool?
    var includeOutroBumper: Bool?
    var includeMiddleBumper: Bool?
    var includeWatermark: Bool?
    var includeHeadline: Bool?
    var includeOutro: Bool?
    var localHashtags: Bool?
    var fixedOverlayTemplate: String?
    var fixedOverlayStart: Double?
    var fixedOverlayDuration: Double?
    var fixedOverlayTexts: [String]?
    var fixedOverlayPosition: String?
    var headlinePosition: String?
    var watermarkPosition: String?
    var nameTagPlacement: String?
    var headlineOverlayTemplate: String?
    var headlineStart: Double?
    var headlineDuration: Double?
    var framing: Framing?
    var fixedOverlayEdits: OverlayEdits?
    var fixedOverlayAvoidOverlap: Bool?
    var avoidCaptions: Bool?
    var avoidNameTags: Bool?
    var avoidOverlays: Bool?
    var avoidTitle: Bool?
    var avoidStats: Bool?
    var avoidToleranceSeconds: Double?
    var trimEdges: Bool?
    var overlayTextLanguage: String?
    var introBumperPath: String?
    var outroBumperPath: String?
    var watermarkOverlayTemplate: String?
    var watermarkOpacity: Double?
    var transitionChoice: String?
    var lookPreset: String?
    var lookIntensity: Double?
    enum CodingKeys: String, CodingKey {
        case renderSettings
        case pacing
        case useMusic
        case muteSource
        case musicFolder
        case musicTrack
        case addCaptions
        case enableTextOverlays
        case strikeStats
        case removeFillerWords, drawnPauses, strikeHighlightStyle
        case strikeHighlights
        case strikeImpactFreeze
        case strikeSlowMotion, strikeFlash
        case voiceOverBedLevel
        case strikeUnits
        case strikeSpeedCallouts
        case strikeGrapplingCard
        case strikeRoundCard
        case nameTagsOnly
        case nameTags
        case nameTagContent
        case nameTagStyle
        case nameTagStyleID
        case nameTagPosition
        case safeAreaOnly = "safe_area_only"
        case safeAreaPlatforms = "safe_area_platforms"
        case captionPosition
        case speakerCaptionPositions
        case speakerCaptionStyles, aiModels
        case captionStyleID
        case captionLanguage
        case dubLanguage
        case dubLanguages
        case dubLanguagesFrom
        case lipSync, lipSyncOff, dubRoomSound, dubContext, dubExpressive, reelSpeed
        case pinnedOverlayTemplate
        case overlayStyle
        case overlayAnimation
        case overlayPlacement
        case allowedTransitions
        case highlightFraming
        case interviewZoom
        case interviewZoomMoves
        case interviewCuts
        case interviewPunchIn
        case podcastFraming
        case framingCamera
        case useBRoll
        case brollInstructions
        case includeIntroBumper
        case includeOutroBumper
        case includeMiddleBumper
        case includeWatermark
        case includeHeadline
        case includeOutro
        case localHashtags
        case fixedOverlayTemplate
        case fixedOverlayStart
        case fixedOverlayDuration
        case fixedOverlayTexts
        case fixedOverlayPosition
        case headlinePosition, watermarkPosition, nameTagPlacement
        case headlineOverlayTemplate, headlineStart, headlineDuration
        case framing
        case fixedOverlayEdits
        case fixedOverlayAvoidOverlap
        case avoidCaptions, avoidNameTags, avoidOverlays, avoidTitle, avoidStats, avoidToleranceSeconds
        case trimEdges, overlayTextLanguage
        case introBumperPath
        case outroBumperPath
        case watermarkOverlayTemplate
        case watermarkOpacity
        case transitionChoice
        case lookPreset
        case lookIntensity
    }
    /// Legacy controls remain readable; new snapshots carry only Framing.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(renderSettings, forKey: .renderSettings)
        try c.encodeIfPresent(pacing, forKey: .pacing)
        try c.encodeIfPresent(useMusic, forKey: .useMusic)
        try c.encodeIfPresent(muteSource, forKey: .muteSource)
        try c.encodeIfPresent(musicFolder, forKey: .musicFolder)
        try c.encodeIfPresent(musicTrack, forKey: .musicTrack)
        try c.encodeIfPresent(addCaptions, forKey: .addCaptions)
        try c.encodeIfPresent(enableTextOverlays, forKey: .enableTextOverlays)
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
        try c.encodeIfPresent(nameTagsOnly, forKey: .nameTagsOnly)
        try c.encodeIfPresent(nameTags, forKey: .nameTags)
        try c.encodeIfPresent(nameTagContent, forKey: .nameTagContent)
        try c.encodeIfPresent(nameTagStyle, forKey: .nameTagStyle)
        try c.encodeIfPresent(nameTagStyleID, forKey: .nameTagStyleID)
        try c.encodeIfPresent(nameTagPosition, forKey: .nameTagPosition)
        try c.encodeIfPresent(safeAreaOnly, forKey: .safeAreaOnly)
        try c.encodeIfPresent(safeAreaPlatforms, forKey: .safeAreaPlatforms)
        try c.encodeIfPresent(captionPosition, forKey: .captionPosition)
        try c.encodeIfPresent(speakerCaptionPositions, forKey: .speakerCaptionPositions)
        try c.encodeIfPresent(speakerCaptionStyles, forKey: .speakerCaptionStyles)
        try c.encodeIfPresent(aiModels, forKey: .aiModels)
        try c.encodeIfPresent(captionStyleID, forKey: .captionStyleID)
        try c.encodeIfPresent(captionLanguage, forKey: .captionLanguage)
        try c.encodeIfPresent(dubLanguage, forKey: .dubLanguage)
        try c.encodeIfPresent(dubLanguages, forKey: .dubLanguages)
        try c.encodeIfPresent(dubLanguagesFrom, forKey: .dubLanguagesFrom)
        try c.encodeIfPresent(lipSync, forKey: .lipSync)
        try c.encodeIfPresent(lipSyncOff, forKey: .lipSyncOff)
        try c.encodeIfPresent(dubRoomSound, forKey: .dubRoomSound)
        try c.encodeIfPresent(reelSpeed, forKey: .reelSpeed)
        try c.encodeIfPresent(dubContext, forKey: .dubContext)
        try c.encodeIfPresent(dubExpressive, forKey: .dubExpressive)
        try c.encodeIfPresent(pinnedOverlayTemplate, forKey: .pinnedOverlayTemplate)
        try c.encodeIfPresent(overlayStyle, forKey: .overlayStyle)
        try c.encodeIfPresent(overlayAnimation, forKey: .overlayAnimation)
        try c.encodeIfPresent(overlayPlacement, forKey: .overlayPlacement)
        try c.encodeIfPresent(allowedTransitions, forKey: .allowedTransitions)
        try c.encodeIfPresent(useBRoll, forKey: .useBRoll)
        try c.encodeIfPresent(brollInstructions, forKey: .brollInstructions)
        try c.encodeIfPresent(includeIntroBumper, forKey: .includeIntroBumper)
        try c.encodeIfPresent(includeOutroBumper, forKey: .includeOutroBumper)
        try c.encodeIfPresent(includeMiddleBumper, forKey: .includeMiddleBumper)
        try c.encodeIfPresent(includeWatermark, forKey: .includeWatermark)
        try c.encodeIfPresent(includeHeadline, forKey: .includeHeadline)
        try c.encodeIfPresent(includeOutro, forKey: .includeOutro)
        try c.encodeIfPresent(localHashtags, forKey: .localHashtags)
        try c.encodeIfPresent(fixedOverlayTemplate, forKey: .fixedOverlayTemplate)
        try c.encodeIfPresent(fixedOverlayStart, forKey: .fixedOverlayStart)
        try c.encodeIfPresent(fixedOverlayDuration, forKey: .fixedOverlayDuration)
        try c.encodeIfPresent(fixedOverlayTexts, forKey: .fixedOverlayTexts)
        try c.encodeIfPresent(fixedOverlayPosition, forKey: .fixedOverlayPosition)
        try c.encodeIfPresent(headlinePosition, forKey: .headlinePosition)
        try c.encodeIfPresent(headlineOverlayTemplate, forKey: .headlineOverlayTemplate)
        try c.encodeIfPresent(headlineStart, forKey: .headlineStart)
        try c.encodeIfPresent(headlineDuration, forKey: .headlineDuration)
        try c.encodeIfPresent(watermarkPosition, forKey: .watermarkPosition)
        try c.encodeIfPresent(nameTagPlacement, forKey: .nameTagPlacement)
        try c.encodeIfPresent(framing ?? WizardOptions.merge(step1: WizardStep1Options(), step2: self).requestedFraming, forKey: .framing)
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
        try c.encodeIfPresent(introBumperPath, forKey: .introBumperPath)
        try c.encodeIfPresent(outroBumperPath, forKey: .outroBumperPath)
        try c.encodeIfPresent(watermarkOverlayTemplate, forKey: .watermarkOverlayTemplate)
        try c.encodeIfPresent(watermarkOpacity, forKey: .watermarkOpacity)
        try c.encodeIfPresent(transitionChoice, forKey: .transitionChoice)
        try c.encodeIfPresent(lookPreset, forKey: .lookPreset)
        try c.encodeIfPresent(lookIntensity, forKey: .lookIntensity)
    }


}

nonisolated extension WizardOptions {
    var step1: WizardStep1Options {
        var result = WizardStep1Options()
        result.sourceSceneSelection = sourceSceneSelection
        result.sourceSceneIDs = sourceSceneIDs
        result.sourceVideoPaths = sourceVideoPaths
        result.sourcesRestricted = sourcesRestricted
        result.selectedRunIDs = selectedRunIDs
        result.favoritesOnly = favoritesOnly
        result.sourcePeople = sourcePeople
        result.stackLevel = stackLevel
        result.projectID = projectID
        result.formatPreset = formatPreset
        result.targetDurationSeconds = targetDurationSeconds
        result.highlightMaxSeconds = highlightMaxSeconds
        result.highlightMaxCount = highlightMaxCount
        result.aiInstructions = aiInstructions
        result.pinnedOverlayText = pinnedOverlayText
        result.tastePreset = tastePreset
        result.useFightResearch = useFightResearch
        result.screenCropLayouts = screenCropLayouts
        result.critiqueLoop = critiqueLoop
        result.critiqueTargetScore = critiqueTargetScore
        result.critiqueMaxVersions = critiqueMaxVersions
        result.modelOverride = modelOverride
        result.templateJSON = templateJSON
        result.templateLabel = templateLabel
        result.workflow = workflow
        return result
    }

    var step2: WizardStep2Options {
        var result = WizardStep2Options()
        result.renderSettings = renderSettings
        result.pacing = pacing
        result.useMusic = useMusic
        result.muteSource = muteSource
        result.musicFolder = musicFolder
        result.musicTrack = musicTrack
        result.addCaptions = addCaptions
        result.enableTextOverlays = enableTextOverlays
        result.strikeStats = strikeStats
        result.drawnPauses = drawnPauses
        result.removeFillerWords = removeFillerWords
        result.strikeHighlightStyle = strikeHighlightStyle
        result.strikeHighlights = strikeHighlights
        result.strikeImpactFreeze = strikeImpactFreeze
        result.strikeSlowMotion = strikeSlowMotion
        result.strikeFlash = strikeFlash
        result.voiceOverBedLevel = voiceOverBedLevel
        result.strikeUnits = strikeUnits
        result.strikeSpeedCallouts = strikeSpeedCallouts
        result.strikeGrapplingCard = strikeGrapplingCard
        result.strikeRoundCard = strikeRoundCard
        result.nameTagsOnly = nameTagsOnly
        result.nameTags = nameTags
        result.nameTagContent = nameTagContent
        result.nameTagStyle = nameTagStyle
        result.nameTagStyleID = nameTagStyleID
        result.nameTagPosition = nameTagPosition
        result.safeAreaOnly = safeAreaOnly
        result.safeAreaPlatforms = safeAreaPlatforms
        result.captionPosition = captionPosition
        result.speakerCaptionPositions = speakerCaptionPositions
        result.speakerCaptionStyles = speakerCaptionStyles
        result.aiModels = aiModels
        result.captionStyleID = captionStyleID
        result.captionLanguage = captionLanguage
        result.dubLanguage = dubLanguage
        result.dubLanguages = dubLanguages
        result.dubLanguagesFrom = dubLanguagesFrom
        result.lipSync = lipSync
        result.lipSyncOff = lipSyncOff
        result.dubRoomSound = dubRoomSound
        result.reelSpeed = reelSpeed
        result.dubContext = dubContext
        result.dubExpressive = dubExpressive
        result.pinnedOverlayTemplate = pinnedOverlayTemplate
        result.overlayStyle = overlayStyle
        result.overlayAnimation = overlayAnimation
        result.overlayPlacement = overlayPlacement
        result.allowedTransitions = allowedTransitions
        result.highlightFraming = highlightFraming
        result.interviewZoom = interviewZoom
        result.interviewZoomMoves = interviewZoomMoves
        result.interviewCuts = interviewCuts
        result.interviewPunchIn = interviewPunchIn
        result.podcastFraming = podcastFraming
        result.framingCamera = framingCamera
        result.useBRoll = useBRoll
        result.brollInstructions = brollInstructions
        result.includeIntroBumper = includeIntroBumper
        result.includeOutroBumper = includeOutroBumper
        result.includeMiddleBumper = includeMiddleBumper
        result.includeWatermark = includeWatermark
        result.includeHeadline = includeHeadline
        result.includeOutro = includeOutro
        result.localHashtags = localHashtags
        result.fixedOverlayTemplate = fixedOverlayTemplate
        result.fixedOverlayStart = fixedOverlayStart
        result.fixedOverlayDuration = fixedOverlayDuration
        result.fixedOverlayTexts = fixedOverlayTexts
        result.fixedOverlayPosition = fixedOverlayPosition
        result.headlinePosition = headlinePosition
        result.headlineOverlayTemplate = headlineOverlayTemplate
        result.headlineStart = headlineStart
        result.headlineDuration = headlineDuration
        result.watermarkPosition = watermarkPosition
        result.nameTagPlacement = nameTagPlacement
        result.framing = framing
        result.fixedOverlayEdits = fixedOverlayEdits
        result.fixedOverlayAvoidOverlap = fixedOverlayAvoidOverlap
        result.avoidCaptions = avoidCaptions
        result.avoidNameTags = avoidNameTags
        result.avoidOverlays = avoidOverlays
        result.avoidTitle = avoidTitle
        result.avoidStats = avoidStats
        result.avoidToleranceSeconds = avoidToleranceSeconds
        result.trimEdges = trimEdges
        result.overlayTextLanguage = overlayTextLanguage
        result.introBumperPath = introBumperPath
        result.outroBumperPath = outroBumperPath
        result.watermarkOverlayTemplate = watermarkOverlayTemplate
        result.watermarkOpacity = watermarkOpacity
        result.transitionChoice = transitionChoice
        result.lookPreset = lookPreset
        result.lookIntensity = lookIntensity
        return result
    }

    /// Merge both steps without losing fields when changing only the look.
    /// Runtime account benchmarks remain on the caller-provided base.
    static func merge(step1: WizardStep1Options, step2: WizardStep2Options,
                      base: WizardOptions = WizardOptions()) -> WizardOptions {
        var result = base
        result.sourceSceneSelection = step1.sourceSceneSelection ?? base.sourceSceneSelection
        result.sourceSceneIDs = step1.sourceSceneIDs ?? base.sourceSceneIDs
        result.sourceVideoPaths = step1.sourceVideoPaths ?? base.sourceVideoPaths
        result.sourcesRestricted = step1.sourcesRestricted ?? base.sourcesRestricted
        result.selectedRunIDs = step1.selectedRunIDs ?? base.selectedRunIDs
        result.favoritesOnly = step1.favoritesOnly ?? base.favoritesOnly
        result.sourcePeople = step1.sourcePeople ?? base.sourcePeople
        result.stackLevel = step1.stackLevel ?? base.stackLevel
        result.projectID = step1.projectID
        result.formatPreset = step1.formatPreset ?? base.formatPreset
        result.targetDurationSeconds = step1.targetDurationSeconds
        result.highlightMaxSeconds = step1.highlightMaxSeconds
        result.highlightMaxCount = step1.highlightMaxCount
        result.aiInstructions = step1.aiInstructions ?? base.aiInstructions
        result.pinnedOverlayText = step1.pinnedOverlayText
        result.tastePreset = step1.tastePreset
        result.useFightResearch = step1.useFightResearch ?? base.useFightResearch
        result.screenCropLayouts = step1.screenCropLayouts ?? base.screenCropLayouts
        result.critiqueLoop = step1.critiqueLoop ?? base.critiqueLoop
        result.critiqueTargetScore = step1.critiqueTargetScore ?? base.critiqueTargetScore
        result.critiqueMaxVersions = step1.critiqueMaxVersions ?? base.critiqueMaxVersions
        result.modelOverride = step1.modelOverride
        result.templateJSON = step1.templateJSON
        result.templateLabel = step1.templateLabel
        result.workflow = step1.workflow
        result.renderSettings = step2.renderSettings ?? base.renderSettings
        result.pacing = step2.pacing ?? base.pacing
        result.useMusic = step2.useMusic ?? base.useMusic
        result.muteSource = step2.muteSource ?? base.muteSource
        result.musicFolder = step2.musicFolder
        result.musicTrack = step2.musicTrack
        result.addCaptions = step2.addCaptions ?? base.addCaptions
        result.enableTextOverlays = step2.enableTextOverlays ?? base.enableTextOverlays
        result.strikeStats = step2.strikeStats
        result.drawnPauses = step2.drawnPauses
        result.removeFillerWords = step2.removeFillerWords
        result.strikeHighlightStyle = step2.strikeHighlightStyle
        result.strikeHighlights = step2.strikeHighlights
        result.strikeImpactFreeze = step2.strikeImpactFreeze
        result.strikeSlowMotion = step2.strikeSlowMotion
        result.strikeFlash = step2.strikeFlash
        result.voiceOverBedLevel = step2.voiceOverBedLevel
        result.strikeUnits = step2.strikeUnits
        result.strikeSpeedCallouts = step2.strikeSpeedCallouts
        result.strikeGrapplingCard = step2.strikeGrapplingCard
        result.strikeRoundCard = step2.strikeRoundCard
        result.nameTagsOnly = step2.nameTagsOnly
        result.nameTags = step2.nameTags
        result.nameTagContent = step2.nameTagContent
        result.nameTagStyle = step2.nameTagStyle
        result.nameTagStyleID = step2.nameTagStyleID
        result.nameTagPosition = step2.nameTagPosition
        result.safeAreaOnly = step2.safeAreaOnly
        result.safeAreaPlatforms = step2.safeAreaPlatforms
        result.captionPosition = step2.captionPosition
        result.speakerCaptionPositions = step2.speakerCaptionPositions
        result.speakerCaptionStyles = step2.speakerCaptionStyles
        result.aiModels = step2.aiModels
        result.captionStyleID = step2.captionStyleID
        result.captionLanguage = step2.captionLanguage
        result.dubLanguage = step2.dubLanguage
        result.dubLanguages = step2.dubLanguages
        result.dubLanguagesFrom = step2.dubLanguagesFrom
        result.lipSync = step2.lipSync
        result.lipSyncOff = step2.lipSyncOff
        result.dubRoomSound = step2.dubRoomSound
        result.reelSpeed = step2.reelSpeed
        result.dubContext = step2.dubContext
        result.dubExpressive = step2.dubExpressive
        result.pinnedOverlayTemplate = step2.pinnedOverlayTemplate
        result.overlayStyle = step2.overlayStyle
        result.overlayAnimation = step2.overlayAnimation
        result.overlayPlacement = step2.overlayPlacement
        result.allowedTransitions = step2.allowedTransitions
        result.highlightFraming = step2.highlightFraming
        result.interviewZoom = step2.interviewZoom ?? base.interviewZoom
        result.interviewZoomMoves = step2.interviewZoomMoves ?? base.interviewZoomMoves
        result.interviewCuts = step2.interviewCuts ?? base.interviewCuts
        result.interviewPunchIn = step2.interviewPunchIn ?? base.interviewPunchIn
        result.podcastFraming = step2.podcastFraming ?? base.podcastFraming
        result.framingCamera = step2.framingCamera ?? base.framingCamera
        result.useBRoll = step2.useBRoll ?? base.useBRoll
        result.brollInstructions = step2.brollInstructions ?? base.brollInstructions
        result.includeIntroBumper = step2.includeIntroBumper ?? base.includeIntroBumper
        result.includeOutroBumper = step2.includeOutroBumper ?? base.includeOutroBumper
        result.includeMiddleBumper = step2.includeMiddleBumper ?? base.includeMiddleBumper
        result.includeWatermark = step2.includeWatermark ?? base.includeWatermark
        result.includeHeadline = step2.includeHeadline ?? base.includeHeadline
        result.includeOutro = step2.includeOutro ?? base.includeOutro
        result.localHashtags = step2.localHashtags ?? base.localHashtags
        result.fixedOverlayTemplate = step2.fixedOverlayTemplate
        result.fixedOverlayStart = step2.fixedOverlayStart
        result.fixedOverlayDuration = step2.fixedOverlayDuration
        result.fixedOverlayTexts = step2.fixedOverlayTexts
        result.fixedOverlayPosition = step2.fixedOverlayPosition
        result.headlinePosition = step2.headlinePosition
        result.headlineOverlayTemplate = step2.headlineOverlayTemplate
        result.headlineStart = step2.headlineStart
        result.headlineDuration = step2.headlineDuration
        result.watermarkPosition = step2.watermarkPosition
        result.nameTagPlacement = step2.nameTagPlacement
        result.framing = step2.framing ?? base.framing
        result.fixedOverlayEdits = step2.fixedOverlayEdits
        result.fixedOverlayAvoidOverlap = step2.fixedOverlayAvoidOverlap
        result.avoidCaptions = step2.avoidCaptions
        result.avoidNameTags = step2.avoidNameTags
        result.avoidOverlays = step2.avoidOverlays
        result.avoidTitle = step2.avoidTitle
        result.avoidStats = step2.avoidStats
        result.avoidToleranceSeconds = step2.avoidToleranceSeconds
        result.trimEdges = step2.trimEdges
        result.overlayTextLanguage = step2.overlayTextLanguage
        result.introBumperPath = step2.introBumperPath
        result.outroBumperPath = step2.outroBumperPath
        result.watermarkOverlayTemplate = step2.watermarkOverlayTemplate
        result.watermarkOpacity = step2.watermarkOpacity
        result.transitionChoice = step2.transitionChoice
        result.lookPreset = step2.lookPreset
        result.lookIntensity = step2.lookIntensity
        return result
    }
}
