import Foundation

/// A rough cut is the kept reel rendered small and plain so framing and
/// focus can be checked in motion before the final render: a third of the
/// canvas, Compact quality, hard cuts and source audio. Contact pauses stay;
/// strike marks are off unless the sheet's Overlays rows enable them.
/// See docs/Rough-Cut-Plan.md.
nonisolated enum WizardRoughCut {
    /// The canvas shrinks by this factor on each side.
    static let scale = 3
    static let minimumSide = 240

    /// What a rough cut leaves out, for the review sheet and the buttons.
    static let leftOut = "captions, name tags, overlays, watermark, cards, bumpers, music, dub, speech polish, looks, B-roll and transitions"
    /// The same once the sheet's Overlays tab puts the overlay layers back.
    static let leftOutWithOverlays = "cards, bumpers, music, dub, speech polish, looks, B-roll and transitions"
    static func leftOut(overlays: Bool) -> String { overlays ? leftOutWithOverlays : leftOut }

    /// Everything except framing and contact pauses turned off, before the document is
    /// built, so the engine also skips the AI work those layers need. The
    /// effect and transition the user added in the review sheet (none by
    /// default) are the one exception, and with `extras.overlays` the
    /// sheet's Overlays tab puts captions, name tags, safe area, watermark
    /// and the overlay design back through Express's own mapping.
    static func options(_ options: WizardOptions, extras: RoughCutExtras = RoughCutExtras()) -> WizardOptions {
        var rough = options
        let width = options.renderSettings.width
        let height = options.renderSettings.height
        // One factor for both sides: the crop geometry must match Generate's.
        var factor = 1.0 / Double(scale)
        let shortest = Double(min(width, height))
        if shortest * factor < Double(minimumSide) { factor = min(1, Double(minimumSide) / shortest) }
        rough.renderSettings.preset = .custom
        rough.renderSettings.customWidth = even(Int((Double(width) * factor).rounded()))
        rough.renderSettings.customHeight = even(Int((Double(height) * factor).rounded()))
        rough.renderSettings.quality = .compact
        rough.renderSettings.speechPolish = nil
        rough.addCaptions = false
        rough.enableTextOverlays = false
        rough.nameTags = false
        rough.nameTagsOnly = nil
        rough.useMusic = false
        rough.musicTrack = nil
        rough.muteSource = false
        rough.dubLanguage = nil
        rough.dubLanguages = nil
        rough.includeWatermark = false
        rough.includeHeadline = false
        rough.includeOutro = false
        rough.includeIntroBumper = false
        rough.includeOutroBumper = false
        rough.includeMiddleBumper = false
        rough.introBumperPath = nil
        rough.outroBumperPath = nil
        rough.watermarkOverlayTemplate = nil
        rough.fixedOverlayTemplate = nil
        rough.pinnedOverlayTemplate = nil
        rough.pinnedOverlayText = nil
        rough.strikeStats = false
        // Keep the pause clock without drawing marks. Contact acquisition is
        // independent of this flag; Express's shared rows may override both.
        rough.strikeHighlights = false
        rough.strikeImpactFreeze = options.strikeImpactFreeze
        rough.strikeSlowMotion = options.strikeSlowMotion
        rough.strikeFlash = options.strikeFlash
        rough.strikeSpeedCallouts = false
        rough.strikeGrapplingCard = false
        rough.strikeRoundCard = false
        rough.lookPreset = extras.look
        rough.lookIntensity = extras.look == nil ? nil : options.lookIntensity
        rough.useBRoll = false
        rough.transitionChoice = extras.transition
        // Random draws from the page's allowed set; a named effect needs
        // only itself; none keeps every boundary a hard cut.
        rough.allowedTransitions = extras.transition == nil ? ["cut"]
            : extras.transition == WizardPlanRules.randomTransitionChoice ? options.allowedTransitions
            : WizardPlanRules.transitionMixes[extras.transition!] ?? [extras.transition!]
        if let overlays = extras.overlays {
            // The same round trip Express's previewOptions takes.
            var step2 = rough.step2
            var settings = overlays.settings
            if !overlays.showsStrikeActions {
                settings.actionOverlays = false
                settings.pauseOnContact = false
                settings.slowIntoContact = nil
                settings.flashOnContact = nil
            }
            settings.applyOverlayOptions(to: &step2)
            rough = WizardOptions.merge(step1: rough.step1, step2: step2, base: rough)
            // The rough cut plays the source audio with no dub, so its
            // captions are in the spoken language (captions always match
            // the audio heard), even for a run that dubs.
            rough.captionLanguage = nil
        }
        return rough
    }

    /// Final-reel inputs for pause eligibility, separate from presentation.
    /// Editing the shared rows changes the switch/length and dub policy too.
    static func pauseEligibilityOptions(_ options: WizardOptions, extras: RoughCutExtras,
                                        oneReel: Bool) -> WizardOptions {
        var final = options
        if let overlays = extras.overlays {
            final.drawnPauses = overlays.settings.drawnPauses
            final.removeFillerWords = overlays.settings.removeFillerWords
            final.strikeHighlightStyle = overlays.settings.strikeHighlightStyle
            final.strikeImpactFreeze = overlays.showsStrikeActions && overlays.settings.resolvedPauseOnContact
                ? overlays.settings.resolvedPauseOnContactSeconds : nil
            final.strikeSlowMotion = overlays.showsStrikeActions && overlays.settings.resolvedSlowIntoContact
                ? overlays.settings.resolvedSlowIntoContactStrength : nil
            final.strikeFlash = overlays.showsStrikeActions && overlays.settings.resolvedFlashOnContact ? true : nil
            final.dubLanguage = overlays.settings.dub ? overlays.settings.effectiveDubLanguages.first : nil
            final.dubLanguages = overlays.settings.dub ? overlays.settings.effectiveDubLanguages : nil
        }
        if let transition = extras.transition {
            final.transitionChoice = transition
            final.allowedTransitions = transition == WizardPlanRules.randomTransitionChoice
                ? options.allowedTransitions : WizardPlanRules.transitionMixes[transition] ?? [transition]
        } else if oneReel, final.transitionChoice == nil {
            final.allowedTransitions = ["cut"]
        }
        return final
    }

    /// The engine's generated cards, by file name (WizardEngine retains them
    /// under these names); a compilation's intro card is added whatever the
    /// options say.
    static let cardFileNames: Set<String> = ["intro_card.mp4", "outro_card.mp4"]

    /// What the engine adds regardless of options, removed from the built
    /// document: overlay items and blocks, brand layers, sound, dub, clip
    /// effects, transitions, cutaways and generated cards; every clip's
    /// captions off. Removing a leading card closes the gap it left on
    /// every lane. A
    /// chosen effect or transition stays on the clips, and with
    /// `extras.overlays` so do the overlay items, blocks, brand layers and
    /// captions the options asked for.
    static func strip(_ document: TimelineDocument, extras: RoughCutExtras = RoughCutExtras()) -> TimelineDocument {
        var rough = document
        if extras.overlays == nil {
            rough.textOverlays = []
            rough.imageOverlays = []
            rough.overlayBlocks = []
            rough.brandLayers = nil
        }
        rough.soundTrack = []
        rough.dub = nil
        rough.dubLines = nil
        rough.renderSettings.speechPolish = nil
        rough.videoTrack.removeAll { clip in
            clip.isCutaway || clip.videoFile.map { cardFileNames.contains(URL(fileURLWithPath: $0).lastPathComponent) } == true
        }
        for index in rough.videoTrack.indices {
            if extras.overlays == nil { rough.videoTrack[index].captions = "none" }
            if extras.look == nil { rough.videoTrack[index].effect = nil }
            if extras.transition == nil {
                rough.videoTrack[index].transIn = nil
                rough.videoTrack[index].transOut = nil
            }
        }
        // Every lane moves back with the footage: crop blocks and the kept
        // overlays were timed against the reel with its leading card.
        if let first = rough.videoTrack.map(\.startTime).min(), first > 0 {
            BumperPlanner.removeGap(in: &rough, at: 0, duration: first)
        }
        if let maxSeconds = extras.maxSeconds {
            rough.videoTrack = limited(rough.videoTrack, to: maxSeconds + previewHeadroom)
        }
        return rough
    }

    /// The first `seconds` of a rendered rough cut, re-encoded so the cut
    /// lands on the exact frame (the file is small; a stream copy would stop
    /// at a keyframe).
    static func cut(_ source: URL, to seconds: Double, into destination: URL) async throws {
        try? FileManager.default.removeItem(at: destination)
        let video = FFmpeg.hasVideoToolbox
            ? ["-c:v", "h264_videotoolbox", "-b:v", "4M", "-allow_sw", "1"]
            : ["-c:v", "libx264", "-preset", "veryfast", "-crf", "23"]
        _ = try await FFmpeg.run(["-hide_banner", "-y", "-i", source.path, "-t", String(format: "%.3f", seconds)]
                                 + video + FFmpeg.audioEncodeArgs
                                 + ["-pix_fmt", "yuv420p", "-movflags", "+faststart", destination.path],
                                 purpose: "quick preview")
    }

    /// Seconds a quick preview renders past its length before the file is
    /// cut, so joins that overlap (transitions) still fill it.
    static let previewHeadroom = 2.0
    static let minimumPreviewPiece = 0.5

    /// Clips that start before `seconds`; the one running past it ends there
    /// when it is a plain piece of source (no speed change, hold, pause,
    /// slow-motion group or drawing), else it plays whole.
    static func limited(_ clips: [TimelineClip], to seconds: Double) -> [TimelineClip] {
        guard clips.contains(where: { $0.startTime < seconds }) else { return clips }
        let first = clips.map(\.startTime).min() ?? 0
        // A sliver at the edge (shorter than a transition) is left out; the
        // headroom past the preview's length already covers it.
        return clips.filter { $0.startTime < seconds && ($0.startTime == first || seconds - $0.startTime >= minimumPreviewPiece) }.map { clip in
            var clip = clip
            let end = clip.startTime + clip.duration
            guard end > seconds, clip.speed == nil || clip.speed == 1, clip.hold != true, clip.pauseGroup == nil,
                  clip.slowGroup == nil, clip.telestration == nil, clip.timedAssembly != true,
                  let sourceStart = clip.sourceStart, clip.sourceEnd != nil else { return clip }
            clip.duration = seconds - clip.startTime
            clip.sourceEnd = sourceStart + clip.duration
            return clip
        }
    }

    /// A take's preview clips inside the first `seconds` of its cut.
    static func limited(_ clips: [WizardPreviewClip], to seconds: Double) -> [WizardPreviewClip] {
        clips.compactMap { clip in
            guard let start = clip.outputStart else { return clip }
            guard start < seconds else { return nil }
            var clip = clip
            if let duration = clip.outputDuration, start + duration > seconds {
                let kept = seconds - start
                // The source span shrinks with the output span, so a moment in
                // the cut maps to the footage that actually plays there.
                if duration > 0 { clip.end = clip.start + (clip.end - clip.start) * kept / duration }
                clip.outputDuration = kept
            }
            return clip
        }
    }

    private static func even(_ value: Int) -> Int {
        let clamped = max(minimumSide, value)
        return clamped.isMultiple(of: 2) ? clamped : clamped + 1
    }
}

/// What a rough cut may carry beyond framing: an Effect preset and a
/// transition at every cut, both none unless the review sheet chose them,
/// and Express's Overlays tab choices (nil for the full wizard's plain cut).
nonisolated struct RoughCutExtras: Equatable, Hashable, Sendable {
    /// `EffectCatalog` preset id; nil is none.
    var look: String? = nil
    /// A `TransitionCatalog` name, `WizardPlanRules.randomTransitionChoice`, or nil for hard cuts.
    var transition: String? = nil
    /// The sheet's Overlays tab: Express's settings copy, started from the
    /// page's own. Nil keeps every overlay layer off.
    var overlays: RoughCutOverlays? = nil
    /// A recipe's quick preview: only the opening seconds are kept. Clips
    /// starting later are dropped before the render, and the file is cut to
    /// the length after it. Nil keeps the whole reel.
    var maxSeconds: Double? = nil
}

/// The Overlays tab of the rough cut sheet: the settings the rows bind to
/// and the page facts that decide which rows show.
nonisolated struct RoughCutOverlays: Equatable, Hashable, Sendable {
    var settings: MiniWizardSettings
    /// Podcast and interview footage: the Name tags rows.
    var showsNameTags = false
    /// A non-English transcript: the Native / English row once captions are on.
    var showsCaptionLanguage = false
    /// Fight footage with at least one scored strike event.
    var showsStrikeActions = false
}

/// One rendered rough cut, kept in the cache until the next one.
nonisolated struct RoughCut: Equatable, Sendable, Identifiable {
    /// The rendered file; nil until Play renders it (Preview opens the
    /// sheet with the cuts prepared but not rendered).
    var url: URL?
    var name: String
    var duration: Double
    /// The take it was cut from: its `previewClips` carry this id.
    var takeID: Int64? = nil
    /// Where filler cuts land in this cut, for the marks under its scrubber.
    var fillerCuts: [FillerCutRules.Marker] = []
    var id: String { url?.path ?? "unrendered-\(takeID.map(String.init) ?? name)" }
    var isRendered: Bool { url != nil }

    /// The length an unrendered cut will have: the end of its last preview clip.
    static func plannedDuration(of clips: [WizardPreviewClip]) -> Double {
        clips.map { ($0.outputStart ?? 0) + ($0.outputDuration ?? $0.duration) }.max() ?? 0
    }
}

/// A finished rough cut job: the cuts to play, the framing they were cut
/// with (editable in the sheet) and where Apply and Generate go.
nonisolated struct RoughCutReview: Equatable, Sendable {
    var projectID: Int64
    var cuts: [RoughCut]
    /// The assistant namespace of the page that asked ("express" or "full"),
    /// so the sheet's Apply and Generate reach that page's own controls.
    var namespace: String
    /// The stored request the sheet re-runs with edited framing.
    var requestID: UUID
    /// The framing the cuts were made with; the sheet's controls start here.
    var framing: Framing
    /// What the framing rows need: the footage type, the recordings and the canvas shape.
    var sourceType: VideoType
    var videoIDs: [Int64]
    var canvasAspect: Double
    /// The effect and transition the cuts were made with.
    var extras: RoughCutExtras = RoughCutExtras()
    /// The takes' footage (ids `take-<takeID>-<index>`), for the still the
    /// sheet draws over a cut once its settings have changed.
    var previewClips: [WizardPreviewClip] = []
    var strikeRevision: Int? = nil
    var drawingRevision: Int? = nil
    /// Played where it was asked for (Nano's preview), not in the review sheet.
    var inline: Bool? = nil

    /// False while the sheet shows prepared cuts that Play has yet to render.
    var isRendered: Bool { cuts.allSatisfy(\.isRendered) }

    /// Failed takes are absent from the results; positions do not survive a rerun.
    func cut(forTake takeID: Int64) -> RoughCut? {
        cuts.first { $0.takeID == takeID }
    }
}

/// Everything a rough cut job was started with, kept on the store so the
/// review sheet can run it again with different framing, effect or
/// transition. The takes, page and other options stay as they were.
struct RoughCutRequest {
    var projectID: Int64
    var options: WizardOptions
    var oneReel: Bool
    var cameraFocus: Bool
    var gatherTakes: @Sendable (Database) async throws -> [WizardSelectionTake]
    var combine: @Sendable (Database, [WizardSelectionTake]) async throws -> WizardSelectionTake
    var namespace: String
    /// Each take's stripped rough-cut timeline by `WizardRoughCut.documentKey`:
    /// Play after Preview, or a Regenerate that changes nothing the timeline
    /// depends on, renders it without building it again.
    var documents: [String: TimelineDocument] = [:]
}

extension WizardRoughCut {
    /// What a take's rough-cut timeline depends on: the take's plan, the
    /// options it is built and timed with, its prepared name-tag text, the
    /// profile (brand kit, text styles, editing defaults), the sheet's extras
    /// and `footage` (scenes, transcripts, people, strike marks, drawings and
    /// the music the cuts may snap to). Nil when the timeline draws random
    /// transitions, so each run draws them again, and when its captions are
    /// translated: a translation that failed falls back to the original
    /// language, and a retry must ask again.
    static func documentKey(take: WizardSelectionTake, options: WizardOptions, eligibility: WizardOptions,
                            tagFields: [PersonTagField], profile: BrandProfile, extras: RoughCutExtras,
                            footage: String) -> String? {
        let random = WizardPlanRules.randomTransitionChoice
        guard options.transitionChoice != random, eligibility.transitionChoice != random,
              extras.transition != random else { return nil }
        if options.addCaptions, !(options.effectiveCaptionLanguage ?? "").isEmpty { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let tags = tagFields.map { [$0.personKey, $0.field, $0.value] }.sorted { $0.lexicographicallyPrecedes($1) }
        var overlaysText: String?
        if let overlays = extras.overlays {
            // Fails closed: settings that cannot be encoded never share a key.
            guard let settings = try? encoder.encode(overlays.settings) else { return nil }
            overlaysText = String(decoding: settings, as: UTF8.self)
                + "|\(overlays.showsNameTags)|\(overlays.showsCaptionLanguage)|\(overlays.showsStrikeActions)"
        }
        let sheet: [String: String?] = [
            "look": extras.look, "transition": extras.transition,
            "maxSeconds": extras.maxSeconds.map { String($0) }, "overlays": overlaysText,
        ]
        guard let plan = try? encoder.encode(take.plan), let built = try? encoder.encode(options),
              let timed = try? encoder.encode(eligibility), let brand = try? encoder.encode(profile),
              let tagText = try? encoder.encode(tags), let extrasText = try? encoder.encode(sheet) else { return nil }
        return ([String(take.id), footage] + [plan, built, timed, brand, tagText, extrasText]
            .map { String(decoding: $0, as: UTF8.self) }).joined(separator: "\u{1F}")
    }
}

extension WizardRoughCut {
    /// The music a rough cut's cuts may snap to, as a key part: the pinned
    /// track when the folder holds it (as the render picks it), otherwise
    /// every track under the folder (nil = the whole library), each by its
    /// library path, resolved path, file number, size and date, so a replaced,
    /// renamed or relinked track is noticed. Empty when the reel has no music;
    /// a track that cannot be read makes the key unique, so nothing is reused.
    @concurrent
    static func musicFingerprint(useMusic: Bool, folder: String?, track: String?) async -> String {
        guard useMusic else { return "" }
        var music = WizardEngine.availableMusic(inFolder: folder)
        if let track, let pinned = music.first(where: { $0.name == track }) { music = [pinned] }
        var entries: [[String]] = []
        for item in music {
            let url = item.url.resolvingSymlinksInPath().standardizedFileURL
            guard FileManager.default.isReadableFile(atPath: url.path),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  (attributes[.type] as? FileAttributeType) == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.uint64Value,
                  let modified = attributes[.modificationDate] as? Date else { return UUID().uuidString }
            entries.append([item.name, item.url.standardizedFileURL.path, url.path,
                            String((attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0),
                            String(size), String(modified.timeIntervalSinceReferenceDate)])
        }
        entries.sort { $0.lexicographicallyPrecedes($1) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode([[track ?? ""]] + entries)).map { String(decoding: $0, as: UTF8.self) } ?? UUID().uuidString
    }
}
