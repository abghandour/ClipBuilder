import Foundation
import CoreGraphics

nonisolated enum WizardPodcastTimeline {
    static func cutDocuments(plan: WizardPlan, sceneMap: [Int64: SceneRecord], options: WizardOptions,
                             database: Database, profile: BrandProfile = BrandProfile(name: "Default"),
                             captionStyle: CaptionStyle = CaptionStyle(),
                             log: @escaping @Sendable (String) -> Void) async throws -> [Int: TimelineDocument] {
        let recipe = ReelRecipe.recipe(id: options.formatPreset) ?? .custom
        guard options.requestedFraming.subject != .original,
              recipe.capabilities.podcastFraming || options.requestedFraming.subject == .layout else { return [:] }
        var videos = try await database.fetchVideos(projectID: options.projectID)
        let ids = Set(plan.clips.compactMap { sceneMap[$0.sceneID] }
            .map(\.videoID))
        var turns: [Int64: [SpeakerTurn]] = [:]
        var rosters: [Int64: [VideoPersonRecord]] = [:]
        var sentenceEnds: [Int64: [Double]] = [:]
        for id in ids {
            // Feeds and turns from one transcription, so focus follows the
            // person its feeds were measured against.
            if let evidence = try await database.framingEvidence(videoID: id) {
                turns[id] = evidence.turns
                if let index = videos.firstIndex(where: { $0.id == id }) { videos[index] = evidence.video }
            } else {
                turns[id] = try await database.fetchSpeakerTurns(videoID: id)
            }
            rosters[id] = try await database.fetchVideoPeople(videoID: id)
            if options.requestedFraming.vipSentences == true {
                sentenceEnds[id] = VIPFocusPlanning.sentenceEnds(rows: try await database.fetchTranscripts(videoID: id))
            }
        }
        // VIP focus frames from face positions seen in the clip itself.
        let subject = options.requestedFraming.subject == .auto ? plan.framing ?? .speakerFocus : options.requestedFraming.subject
        if subject == .speakerFocus {
            for id in ids.sorted() {
                guard let video = videos.first(where: { $0.id == id }), let roster = rosters[id] else { continue }
                let clips = plan.clips.filter { sceneMap[$0.sceneID]?.videoID == id && $0.end > $0.start }
                guard let start = clips.map(\.start).min(), let end = clips.map(\.end).max() else { continue }
                rosters[id] = await InterviewFaceSampling.refinedRoster(video: video, roster: roster, range: start...end,
                    turns: turns[id] ?? [], punchIn: .talker,
                    cuts: options.requestedFraming.moves == .cuts, log: log)
            }
        }
        let people = options.usesNameTags ? try await database.fetchPeople() : []
        let tagText = options.usesNameTags
            ? try await database.tagText(field: profile.tagStyle(id: options.nameTagStyleID).description.field) : [:]
        let imageAspects = await TextOverlayRenderer.tagImageAspects(profile.tagStyle(id: options.nameTagStyleID))
        var layoutScenes: [SceneRecord] = []
        if options.requestedFraming.subject == .layout, options.useBRoll || options.placedBRoll == true {
            // Placed B-roll may be any scene the B-roll sheet offers (excluded
            // ones too), or a whole video, read through its stand-in scene.
            layoutScenes = try await database.fetchScenes(projectID: options.projectID, scope: .active,
                                                          includeExcluded: options.placedBRoll == true)
            let wholeVideos = Set(plan.clips.flatMap { ($0.brollCuts ?? []).filter { $0.sceneID == 0 }.compactMap(\.videoID) })
            for id in wholeVideos.sorted() {
                if let video = try await database.video(id: id), let standIn = RecipeSnapshotScenes.standIn(for: video) {
                    layoutScenes.append(standIn)
                }
            }
        }
        return await cutDocuments(plan: plan, sceneMap: sceneMap, options: options,
            videos: videos, turns: turns, rosters: rosters, sentenceEnds: sentenceEnds, layouts: ScreenCropStore.all(), brollScenes: layoutScenes, people: people, tagText: tagText,
            captionStyle: captionStyle, profile: profile, imageAspects: imageAspects, log: log)
    }

    static func cutDocuments(plan: WizardPlan, sceneMap: [Int64: SceneRecord], options: WizardOptions,
                             videos: [VideoRecord], turns: [Int64: [SpeakerTurn]],
                             rosters: [Int64: [VideoPersonRecord]] = [:], sentenceEnds: [Int64: [Double]] = [:],
                             layouts: [ScreenCropLayout], brollScenes: [SceneRecord] = [],
                             people: [PersonRecord] = [], tagText: [String: String] = [:], captionStyle: CaptionStyle = CaptionStyle(),
                             profile: BrandProfile = BrandProfile(name: "Default"), imageAspects: [UUID: CGFloat] = [:],
                             log: (String) -> Void = { _ in }) -> [Int: TimelineDocument] {
        let recipe = ReelRecipe.recipe(id: options.formatPreset) ?? .custom
        guard options.requestedFraming.subject != .original,
              recipe.capabilities.podcastFraming || options.requestedFraming.subject == .layout else { return [:] }
        let subject = options.requestedFraming.subject == .auto ? plan.framing ?? .speakerFocus : options.requestedFraming.subject
        let highlightSourceTypes = Dictionary(videos.compactMap { video in
            video.type.map { (video.url.path, $0) }
        }, uniquingKeysWith: { first, _ in first })
        var result: [Int: TimelineDocument] = [:]
        /// Name tag texts already shown in the pieces of the clip being continued.
        var introduced: Set<String> = []
        for (index, clip) in plan.clips.enumerated() {
            guard let scene = sceneMap[clip.sceneID], clip.end > clip.start else { continue }
            guard let video = videos.first(where: { $0.id == scene.videoID }) else {
                log("Camera focus \(subject.label(type: .podcast)) could not be applied: source video unavailable — following speaker")
                continue
            }
            guard video.type != .fight,
                  subject == .layout || (recipe.capabilities.podcastFraming && scene.tags.contains("podcast")) else { continue }
            let allScenes = brollScenes + Array(sceneMap.values)
            var cuts: [PodcastHighlightBRollPlanner.Cut] = []
            // B-roll placed by hand (Nano) is kept under a layout too; only
            // the app's own picks need B-roll switched on.
            if subject == .layout, options.useBRoll || options.placedBRoll == true {
                if let stored = clip.brollCuts {
                    cuts = stored.compactMap { cut in
                        // A whole video's stand-in scene has the video's id, negated.
                        let sceneID = cut.sceneID == 0 ? cut.videoID.map { -$0 } ?? 0 : cut.sceneID
                        guard let scene = allScenes.first(where: { $0.id == sceneID }) else { return nil }
                        let lower = max(clip.start, cut.start), upper = min(clip.end, cut.end)
                        guard upper > lower else { return nil }
                        return .init(source: .scene(scene.id), sourceStart: scene.startTime + cut.sceneOffset + lower - cut.start,
                            start: lower - clip.start, duration: upper - lower, reason: cut.reason)
                    }
                } else if options.useBRoll {
                    let candidate = HighlightCandidate(sourceStart: clip.start, sourceEnd: clip.end,
                        title: "Layout", reason: "", score: 0, kind: .whole, speakerKeys: [])
                    let sources = PodcastHighlightBRollPlanner.sources(videoID: video.id, range: clip.start...clip.end,
                        turns: turns[video.id] ?? [], roster: rosters[video.id] ?? [], scenes: allScenes, segments: [], people: people)
                    cuts = PodcastHighlightBRollPlanner.plan(candidate: candidate, sources: sources,
                        turns: turns[video.id] ?? [], segments: [], tiles: CropRecipePlanner.tiles(video: video, roster: rosters[video.id] ?? []),
                        scenes: allScenes, threshold: 7, instructions: options.brollInstructions)
                }
            }
            var document = PodcastRecipeTimeline.build(subject: subject, video: video, range: clip.start...clip.end,
                sourceScene: scene, turns: turns[video.id] ?? [], roster: rosters[video.id] ?? [],
                sentenceEnds: sentenceEnds[video.id] ?? [], layouts: layouts, settings: options.renderSettings, options: options,
                // Same B-roll answer as the preview (WizardPreviewFraming), so VIP focus picks the same camera:
                // manual B-roll counts only when this clip really has cutaways.
                hasBRoll: options.requestsBRollBreaks(manualCuts: clip.brollCuts?.isEmpty == false), sources: videos, brollCuts: cuts, scenes: allScenes, people: people, tagText: tagText,
                captionStyle: captionStyle, profile: profile, imageAspects: imageAspects, log: log)
            if !options.usesNameTags {
                document.textOverlays.removeAll { $0.design == "nameTag" }
            } else {
                // A piece after a filler cut does not introduce the same person
                // again; someone who first speaks in it still gets their tag.
                if clip.continuesPrevious != true { introduced = [] }
                document.textOverlays.removeAll { $0.design == "nameTag" && introduced.contains($0.text) }
                introduced.formUnion(document.textOverlays.filter { $0.design == "nameTag" }.map(\.text))
            }
            // The transient Builder may append a Full Screen tail to its
            // cropping row. A cut owns only its chosen layout and exact span.
            document.cropBlocks = document.cropBlocks.prefix(1).map { block in
                var block = block
                block.startTime = 0
                block.duration = clip.end - clip.start
                return block
            }
            for track in document.videoTrack.indices {
                document.videoTrack[track].captions = options.addCaptions && document.videoTrack[track].track == 0
                    ? (options.captionPositionOverride ?? captionStyle.position) : "none"
            }
            WizardStrikeHighlights.apply(to: &document, enabled: options.strikeHighlights, style: options.strikeHighlightStyle, sourceTypes: highlightSourceTypes)
            result[index] = document
        }
        return result
    }
}

extension WizardEngine {
    /// Review, Builder pre-fill and proxy scoring use the same cut documents as assembly.
    nonisolated static func timelineDocument(from plan: WizardPlan, sceneMap: [Int64: SceneRecord],
                                             options: WizardOptions, database: Database,
                                             profile: BrandProfile = BrandProfile(name: "Default"),
                                             strikeHighlightTracks: [String: [StrikeHighlightRules.Track]] = [:],
                                             strikeContacts: [String: [Double]] = [:],
                                             pauseEligibilityPlan: WizardPlan? = nil,
                                             log: @escaping @Sendable (String) -> Void) async throws -> TimelineDocument {
        let sourceCuts = try await WizardPodcastTimeline.cutDocuments(plan: plan, sceneMap: sceneMap,
            options: options, database: database, profile: profile,
            captionStyle: profile.renderCaptionStyle(id: options.captionStyleID), log: log)
        var cuts = sourceCuts.reduce(into: [Int: TimelineDocument]()) { result, entry in
            result[entry.key] = WizardOrdinaryTimeline.retimed(entry.value, speed: plan.clips[entry.key].speed)
        }
        let videos = try await database.fetchVideos(projectID: options.projectID)
        let videoTypes = Dictionary(uniqueKeysWithValues: videos.compactMap { video in video.type.map { (video.id, $0) } })
        let drawings: [String: [Telestration]] = if options.drawnPauses == false { [:] } else {
            try await WizardStrikePauses.drawings(plan: pauseEligibilityPlan ?? plan, sceneMap: sceneMap, database: database)
        }
        if WizardStrikePauses.contactsRequested(options) || drawings.values.contains(where: { !$0.isEmpty }) {
            for (index, clip) in plan.clips.enumerated() where cuts[index] == nil {
                var single = plan
                single.clips = [clip]
                single.clips[0].textOverlay = nil
                single.clips[0].speakerIntroductions = []
                single.transitions = []
                cuts[index] = timelineDocument(from: single, sceneMap: sceneMap, renderSettings: options.renderSettings,
                    pacing: options.pacing, framing: options.requestedFraming, videoTypes: videoTypes)
            }
        }
        // This content document has no generated cards. Preserve original
        // eligibility, but resolve only joins that it actually presents.
        var presentationPlan = plan
        presentationPlan.introTitle = nil
        var presentationOptions = options
        presentationOptions.includeOutro = false
        let paused = WizardStrikePauses.prepare(plan: pauseEligibilityPlan ?? plan, cuts: cuts, sceneMap: sceneMap,
            sourceTypes: videoTypes, contacts: strikeContacts, drawings: drawings, options: options,
            xfadeDuration: RenderContext.transitions.xfadeDuration,
            presentation: .init(plan: presentationPlan, options: presentationOptions))
        for message in paused.messages {
            if let snapshot = WizardStrikeHighlightSnapshot.current {
                if await snapshot.shouldLogPauseSkip(message) { log(message) }
            } else { log(message) }
        }
        var resolvedPlan = plan
        resolvedPlan.transitions = paused.joins.transitions
        var document = timelineDocument(from: WizardNameTags.renderPlan(resolvedPlan, options: options),
            sceneMap: sceneMap, renderSettings: options.renderSettings,
            pacing: options.pacing, framing: options.requestedFraming, podcastCuts: paused.cuts, videoTypes: videoTypes,
            pauseTimings: paused.timings)
        let people = options.usesNameTags ? try await database.fetchPeople() : []
        let tagText = options.usesNameTags
            ? try await database.tagText(field: profile.tagStyle(id: options.nameTagStyleID).description.field) : [:]
        let imageAspects = await TextOverlayRenderer.tagImageAspects(profile.tagStyle(id: options.nameTagStyleID))
        var cursor = 0.0
        for (index, clip) in plan.clips.enumerated() {
            guard let scene = sceneMap[clip.sceneID] else { continue }
            let timing = paused.timings[index] ?? WizardStrikePauses.timing(for: clip, contacts: [], seconds: nil)
            let duration = timing.outputDuration
            if sourceCuts[index] == nil {
                for var item in WizardNameTags.ordinary(clip: clip, scene: scene, duration: timing.plannedDuration, people: people, tagText: tagText,
                                                       options: options, captionStyle: profile.renderCaptionStyle(id: options.captionStyleID),
                                                       profile: profile, imageAspects: imageAspects) {
                    item.startTime = cursor + timing.outputTime(item.startTime)
                    item.endTime = cursor + timing.outputTime(item.endTime)
                    document.textOverlays.append(item)
                }
            }
            cursor += duration
        }
        for index in document.videoTrack.indices {
            document.videoTrack[index].captions = options.addCaptions && document.videoTrack[index].track == 0
                ? (options.captionPositionOverride ?? profile.renderCaptionStyle(id: options.captionStyleID).position) : "none"
        }
        let highlightSourceTypes = Dictionary(videos.compactMap { video in
            video.type.map { (video.url.path, $0) }
        }, uniquingKeysWith: { first, _ in first })
        WizardStrikeHighlights.apply(to: &document, enabled: options.strikeHighlights, style: options.strikeHighlightStyle, sourceTypes: highlightSourceTypes)
        return document
    }
}
