import Foundation

nonisolated extension WizardOptions {
    private enum LegacyKeys: String, CodingKey { case curatedOnly, reviewProposedCuts }

    static func normalizeFavoriteSettings<Value>(_ settings: [String: Value], prefix: String = "") -> [String: Value] {
        var result = settings
        let old = result.removeValue(forKey: prefix + LegacyKeys.curatedOnly.rawValue)
        if result[prefix + "favoritesOnly"] == nil { result[prefix + "favoritesOnly"] = old }
        return result
    }

    static func normalizeSettings(_ settings: [String: JSONSetting]) -> [String: JSONSetting] {
        var result = normalizeFavoriteSettings(settings)
        if let legacy = result.removeValue(forKey: "reviewProposedCuts"), result["workflow"]?.string == nil {
            result["workflow"] = .string((legacy == .bool(true) ? WizardWorkflow.reviewMoments : .automatic).rawValue)
        }
        return result
    }

    init(from decoder: Decoder) throws {
        self = WizardOptions()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sourceSceneSelection = try values.decodeIfPresent(Bool.self, forKey: .sourceSceneSelection) ?? sourceSceneSelection
        sourceSceneIDs = try values.decodeIfPresent(Set<Int64>.self, forKey: .sourceSceneIDs) ?? sourceSceneIDs
        sourceVideoPaths = try values.decodeIfPresent(Set<String>.self, forKey: .sourceVideoPaths) ?? sourceVideoPaths
        sourcesRestricted = try values.decodeIfPresent(Bool.self, forKey: .sourcesRestricted) ?? sourcesRestricted
        stackLevel = try values.decodeIfPresent(String.self, forKey: .stackLevel) ?? stackLevel
        projectID = try values.decodeIfPresent(Int64.self, forKey: .projectID)
        renderSettings = try values.decodeIfPresent(RenderSettings.self, forKey: .renderSettings) ?? renderSettings
        pacing = try values.decodeIfPresent(EditPacing.self, forKey: .pacing) ?? pacing
        captionPosition = try values.decodeIfPresent(String.self, forKey: .captionPosition)
        speakerCaptionPositions = try values.decodeIfPresent([String: String].self, forKey: .speakerCaptionPositions)
        speakerCaptionStyles = try? values.decodeIfPresent([String: String].self, forKey: .speakerCaptionStyles)
        aiModels = try? values.decodeIfPresent([String: String].self, forKey: .aiModels)
        captionStyleID = try values.decodeIfPresent(String.self, forKey: .captionStyleID)
        captionLanguage = try values.decodeIfPresent(String.self, forKey: .captionLanguage)
        dubLanguage = try values.decodeIfPresent(String.self, forKey: .dubLanguage)
        dubLanguages = try? values.decodeIfPresent([String].self, forKey: .dubLanguages)
        dubLanguagesFrom = try? values.decodeIfPresent(String.self, forKey: .dubLanguagesFrom)
        lipSync = try values.decodeIfPresent(Bool.self, forKey: .lipSync)
        lipSyncOff = try values.decodeIfPresent([String].self, forKey: .lipSyncOff)
        dubRoomSound = try values.decodeIfPresent(Bool.self, forKey: .dubRoomSound)
        reelSpeed = try values.decodeIfPresent(Double.self, forKey: .reelSpeed)
        dubContext = try values.decodeIfPresent(Bool.self, forKey: .dubContext)
        dubExpressive = try values.decodeIfPresent(Bool.self, forKey: .dubExpressive)
        workflow = try values.decodeIfPresent(WizardWorkflow.self, forKey: .workflow)
        muteSource = try values.decodeIfPresent(Bool.self, forKey: .muteSource) ?? muteSource
        addCaptions = try values.decodeIfPresent(Bool.self, forKey: .addCaptions) ?? addCaptions
        strikeStats = try values.decodeIfPresent(Bool.self, forKey: .strikeStats)
        drawnPauses = try values.decodeIfPresent(Bool.self, forKey: .drawnPauses)
        removeFillerWords = try values.decodeIfPresent(Bool.self, forKey: .removeFillerWords)
        strikeHighlightStyle = try values.decodeIfPresent(String.self, forKey: .strikeHighlightStyle)
        strikeHighlights = try values.decodeIfPresent(Bool.self, forKey: .strikeHighlights)
        strikeImpactFreeze = try values.decodeIfPresent(Double.self, forKey: .strikeImpactFreeze)
        strikeSlowMotion = try values.decodeIfPresent(String.self, forKey: .strikeSlowMotion)
        strikeFlash = try values.decodeIfPresent(Bool.self, forKey: .strikeFlash)
        voiceOverBedLevel = try values.decodeIfPresent(Double.self, forKey: .voiceOverBedLevel)
        strikeUnits = try values.decodeIfPresent(String.self, forKey: .strikeUnits)
        strikeSpeedCallouts = try values.decodeIfPresent(Bool.self, forKey: .strikeSpeedCallouts)
        strikeGrapplingCard = try values.decodeIfPresent(Bool.self, forKey: .strikeGrapplingCard)
        strikeRoundCard = try values.decodeIfPresent(Bool.self, forKey: .strikeRoundCard)
        nameTags = try values.decodeIfPresent(Bool.self, forKey: .nameTags)
        nameTagContent = try values.decodeIfPresent(String.self, forKey: .nameTagContent)
        nameTagStyle = try values.decodeIfPresent(String.self, forKey: .nameTagStyle)
        nameTagStyleID = try values.decodeIfPresent(String.self, forKey: .nameTagStyleID)
        safeAreaOnly = try values.decodeIfPresent(Bool.self, forKey: .safeAreaOnly)
        safeAreaPlatforms = try values.decodeIfPresent([SocialPlatform].self, forKey: .safeAreaPlatforms)
        nameTagPosition = try values.decodeIfPresent(String.self, forKey: .nameTagPosition)
        nameTagsOnly = try values.decodeIfPresent(Bool.self, forKey: .nameTagsOnly)
        enableTextOverlays = try values.decodeIfPresent(Bool.self, forKey: .enableTextOverlays) ?? enableTextOverlays
        useMusic = try values.decodeIfPresent(Bool.self, forKey: .useMusic) ?? useMusic
        aiInstructions = try values.decodeIfPresent(String.self, forKey: .aiInstructions) ?? aiInstructions
        useFightResearch = try values.decodeIfPresent(Bool.self, forKey: .useFightResearch) ?? useFightResearch
        selectedRunIDs = try values.decodeIfPresent(Set<Int64>.self, forKey: .selectedRunIDs) ?? selectedRunIDs
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        if workflow == nil, try legacy.decodeIfPresent(Bool.self, forKey: .reviewProposedCuts) == true {
            workflow = .reviewMoments
        }
        favoritesOnly = try values.decodeIfPresent(Bool.self, forKey: .favoritesOnly)
            ?? legacy.decodeIfPresent(Bool.self, forKey: .curatedOnly) ?? favoritesOnly
        tastePreset = try values.decodeIfPresent(String.self, forKey: .tastePreset)
        sourcePeople = try values.decodeIfPresent([String].self, forKey: .sourcePeople) ?? sourcePeople
        modelOverride = try values.decodeIfPresent(String.self, forKey: .modelOverride)
        templateJSON = try values.decodeIfPresent(String.self, forKey: .templateJSON)
        templateLabel = try values.decodeIfPresent(String.self, forKey: .templateLabel)
        targetDurationSeconds = try values.decodeIfPresent(Int.self, forKey: .targetDurationSeconds)
        framingCamera = try values.decodeIfPresent(String.self, forKey: .framingCamera) ?? framingCamera
        highlightFraming = try values.decodeIfPresent(String.self, forKey: .highlightFraming).flatMap(CropRecipe.Kind.init(rawValue:))
        interviewZoom = try values.decodeIfPresent(Double.self, forKey: .interviewZoom).map { min(1, max(0, $0)) }
        interviewZoomMoves = try values.decodeIfPresent(Bool.self, forKey: .interviewZoomMoves)
        interviewCuts = try values.decodeIfPresent(Bool.self, forKey: .interviewCuts)
        interviewPunchIn = try values.decodeIfPresent(String.self, forKey: .interviewPunchIn)
        useBRoll = try values.decodeIfPresent(Bool.self, forKey: .useBRoll) ?? useBRoll
        brollInstructions = try values.decodeIfPresent(String.self, forKey: .brollInstructions) ?? brollInstructions
        highlightMaxCount = try values.decodeIfPresent(Int.self, forKey: .highlightMaxCount)
        highlightMaxSeconds = try values.decodeIfPresent(Double.self, forKey: .highlightMaxSeconds).map(PodcastSettings.clampHighlightSeconds)
        podcastFraming = try values.decodeIfPresent(PodcastFramingMode.self, forKey: .podcastFraming) ?? podcastFraming
        if podcastFraming == .splitZoom {
            highlightFraming = .grid
            podcastFraming = .followSpeaker
        }
        screenCropLayouts = try values.decodeIfPresent([String].self, forKey: .screenCropLayouts) ?? screenCropLayouts
        allowedTransitions = try values.decodeIfPresent([String].self, forKey: .allowedTransitions)
        pinnedOverlayTemplate = try values.decodeIfPresent(String.self, forKey: .pinnedOverlayTemplate)
        pinnedOverlayText = try values.decodeIfPresent(String.self, forKey: .pinnedOverlayText)
        formatPreset = try values.decodeIfPresent(String.self, forKey: .formatPreset) ?? formatPreset
        critiqueLoop = try values.decodeIfPresent(Bool.self, forKey: .critiqueLoop) ?? critiqueLoop
        critiqueTargetScore = try values.decodeIfPresent(Int.self, forKey: .critiqueTargetScore) ?? critiqueTargetScore
        critiqueMaxVersions = try values.decodeIfPresent(Int.self, forKey: .critiqueMaxVersions) ?? critiqueMaxVersions
        includeWatermark = try values.decodeIfPresent(Bool.self, forKey: .includeWatermark) ?? includeWatermark
        includeHeadline = try values.decodeIfPresent(Bool.self, forKey: .includeHeadline) ?? includeHeadline
        includeOutro = try values.decodeIfPresent(Bool.self, forKey: .includeOutro) ?? includeOutro
        includeIntroBumper = try values.decodeIfPresent(Bool.self, forKey: .includeIntroBumper) ?? includeIntroBumper
        includeOutroBumper = try values.decodeIfPresent(Bool.self, forKey: .includeOutroBumper) ?? includeOutroBumper
        includeMiddleBumper = try values.decodeIfPresent(Bool.self, forKey: .includeMiddleBumper) ?? includeMiddleBumper
        musicFolder = try values.decodeIfPresent(String.self, forKey: .musicFolder)
        // Encoded since music tracks were added but never read back: a
        // recipe's or a saved run's track was dropped.
        musicTrack = try values.decodeIfPresent(String.self, forKey: .musicTrack)
        // Also encoded but never read back: a reopened or pasted run lost its
        // overlay look and reviewed B-roll.
        overlayStyle = try values.decodeIfPresent(String.self, forKey: .overlayStyle)
        overlayAnimation = try values.decodeIfPresent(String.self, forKey: .overlayAnimation)
        overlayPlacement = try values.decodeIfPresent(String.self, forKey: .overlayPlacement)
        manualBRoll = try values.decodeIfPresent(Bool.self, forKey: .manualBRoll)
        placedBRoll = try values.decodeIfPresent(Bool.self, forKey: .placedBRoll)
        previewLanguage = try values.decodeIfPresent(String.self, forKey: .previewLanguage)
        fixedOverlayTemplate = try values.decodeIfPresent(String.self, forKey: .fixedOverlayTemplate)
        fixedOverlayStart = try values.decodeIfPresent(Double.self, forKey: .fixedOverlayStart)
        fixedOverlayDuration = try values.decodeIfPresent(Double.self, forKey: .fixedOverlayDuration)
        fixedOverlayTexts = try values.decodeIfPresent([String].self, forKey: .fixedOverlayTexts)
        fixedOverlayPosition = try values.decodeIfPresent(String.self, forKey: .fixedOverlayPosition)
        headlinePosition = try? values.decodeIfPresent(String.self, forKey: .headlinePosition)
        headlineOverlayTemplate = try? values.decodeIfPresent(String.self, forKey: .headlineOverlayTemplate)
        headlineStart = try? values.decodeIfPresent(Double.self, forKey: .headlineStart)
        headlineDuration = try? values.decodeIfPresent(Double.self, forKey: .headlineDuration)
        watermarkPosition = try? values.decodeIfPresent(String.self, forKey: .watermarkPosition)
        nameTagPlacement = try? values.decodeIfPresent(String.self, forKey: .nameTagPlacement)
        recipeID = try? values.decodeIfPresent(String.self, forKey: .recipeID)
        recipeVersion = try? values.decodeIfPresent(Int.self, forKey: .recipeVersion)
        if let stored = try? values.decodeIfPresent(String.self, forKey: .framing) {
            framing = Framing.split(stored)
        } else {
            framing = try values.decodeIfPresent(Framing.self, forKey: .framing)
        }
        fixedOverlayEdits = try values.decodeIfPresent(OverlayEdits.self, forKey: .fixedOverlayEdits)
        fixedOverlayAvoidOverlap = try values.decodeIfPresent(Bool.self, forKey: .fixedOverlayAvoidOverlap)
        avoidCaptions = try? values.decodeIfPresent(Bool.self, forKey: .avoidCaptions)
        avoidNameTags = try? values.decodeIfPresent(Bool.self, forKey: .avoidNameTags)
        avoidOverlays = try? values.decodeIfPresent(Bool.self, forKey: .avoidOverlays)
        avoidTitle = try? values.decodeIfPresent(Bool.self, forKey: .avoidTitle)
        avoidStats = try? values.decodeIfPresent(Bool.self, forKey: .avoidStats)
        avoidToleranceSeconds = try? values.decodeIfPresent(Double.self, forKey: .avoidToleranceSeconds)
        trimEdges = try? values.decodeIfPresent(Bool.self, forKey: .trimEdges)
        overlayTextLanguage = try? values.decodeIfPresent(String.self, forKey: .overlayTextLanguage)
        introBumperPath = try values.decodeIfPresent(String.self, forKey: .introBumperPath)
        outroBumperPath = try values.decodeIfPresent(String.self, forKey: .outroBumperPath)
        watermarkOverlayTemplate = try values.decodeIfPresent(String.self, forKey: .watermarkOverlayTemplate)
        watermarkOpacity = try values.decodeIfPresent(Double.self, forKey: .watermarkOpacity)
        transitionChoice = try values.decodeIfPresent(String.self, forKey: .transitionChoice)
        lookPreset = try values.decodeIfPresent(String.self, forKey: .lookPreset)
        lookIntensity = try values.decodeIfPresent(Double.self, forKey: .lookIntensity)
    }
}
