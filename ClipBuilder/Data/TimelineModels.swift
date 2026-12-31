import Foundation

/// Multi-track builder timeline document — the Swift port of the Python
/// builder's timeline JSON (clip_builder.py buildTimeline()). CodingKeys and
/// null-handling match the JavaScript serializer exactly so timelines round-
/// trip between this app and the Python app's generated_videos.timeline_json.

nonisolated struct TimelineDocument: Codable, Sendable, Equatable {
    var renderSettings = RenderSettings()
    var pacing = EditPacing()
    var dub: DubSettings?
    var dubLines: [DubLine]?
    var slowMotion: TimelineSlowState?
    var videoTrack: [TimelineClip] = []
    var soundTrack: [SoundItem] = []
    var textOverlays: [TextOverlayItem] = []
    var imageOverlays: [ImageOverlayItem] = []
    var overlayBlocks: [OverlayBlockItem] = []
    /// The cropping row: which Screen Crop layout is on screen when. Blocks
    /// tile the timeline gap-free (see `normalizingCropBlocks`); an empty
    /// list means a document that predates the row and renders the legacy
    /// per-clip `screenCrop` way.
    var cropBlocks: [CropBlockItem] = []
    var trackSettings: [TrackSettings] = TimelineDocument.defaultTrackSettings
    /// Visible video tracks. Derived from the cropping row (one track per
    /// area of the largest layout) whenever the row exists; kept in the
    /// JSON for older readers.
    var trackCount: Int = 1                       // 1...maxTracks visible video tracks
    var trackSequential: [Bool] = Array(repeating: true, count: TimelineDocument.maxTracks)

    // Wizard settings the Wizard used to burn in outside the document. All
    // nil in Builder-made documents, which render exactly as before; the
    // Wizard writes them so its saved timeline re-renders the same reel
    // (docs/Open-In-Editor-Plan.md).
    /// The run's named caption style (`BrandProfile.captionStyles` id).
    var captionStyleID: String?
    /// The caption language; "" means the original language explicitly,
    /// nil falls back to the profile's first caption language.
    var captionLanguage: String?
    /// Applied Wizard filler cuts on each source video, before caption paging.
    var appliedFillerSpans: [Int64: [ClosedRange<Double>]]?
    /// The run's caption placement: "auto" or a position override. Set by
    /// the Wizard, it switches the Builder to the Wizard's caption placement.
    var captionPosition: String?
    /// Captions kept inside the safe area (the Wizard's Safe area only).
    var captionSafeAreaOnly: Bool?
    /// The platforms that safe area clears, when it differs from the render settings'.
    var captionSafeAreaPlatforms: [SocialPlatform]?
    /// Caption position per person key, resolved from the run's speaker slots.
    var speakerCaptionPositions: [String: String]?
    /// Caption style id per person key, resolved from the run's speaker
    /// slots; over the profile's per-person styles.
    var speakerCaptionStyles: [String: String]?
    /// Full-frame brand PNGs (logo watermark, headline) over every footage clip.
    var brandLayers: [BrandLayerItem]?
    /// Where brand layers composite in each segment: `brandUnderCutaways`
    /// (the full Wizard brands each cut, then lays B-roll over it) or nil,
    /// over all footage including manual cutaways (Express burns them into
    /// the extraction, which already holds its cutaways). Always below
    /// captions, name tags and overlays.
    var brandLayerStage: String?
    /// The Center Stage camera for clips whose framing names none.
    var framingCamera: String?
    /// "wizard": music mixed like the Wizard (fixed gain, 2 s fade, no
    /// ducking, no bumper cut); nil uses the Builder's music track.
    var musicMix: String?
    /// The finished reel plays faster; nil is normal speed. Every time in
    /// this document stays at normal speed (`ReelSpeed`).
    var reelSpeed: ReelSpeed?

    /// The Wizard's music mix value for `musicMix`.
    static let wizardMusicMix = "wizard"
    /// The full Wizard's `brandLayerStage`: brand above main footage, below cutaways.
    static let brandUnderCutaways = "under_cutaways"

    /// Video tracks the timeline can show — enough for a screen-crop
    /// layout with one clip per area (the Python app only knows three).
    static let maxTracks = 6

    static let defaultTrackSettings: [TrackSettings] = [
        TrackSettings(defaultPosition: "top"),
        TrackSettings(defaultPosition: "center"),
        TrackSettings(defaultPosition: "bottom"),
        TrackSettings(defaultPosition: "top"),
        TrackSettings(defaultPosition: "center"),
        TrackSettings(defaultPosition: "bottom"),
    ]

    var isEmpty: Bool {
        videoTrack.isEmpty && soundTrack.isEmpty && textOverlays.isEmpty
            && imageOverlays.isEmpty && overlayBlocks.isEmpty
    }

    /// Effective looks on footage the export will draw. Explicit None and
    /// zero intensity opt out; bumpers, empty clips, and clips on a track
    /// with no area under the crop block at their start do not count.
    nonisolated var hasAnyEffect: Bool {
        videoTrack.contains { clip in
            guard !clip.bumper, clip.duration > 0 else { return false }
            if let block = cropBlock(at: clip.startTime),
               !clip.coverAllAreas, clip.track >= block.layout.areaCount { return false }
            let areaEffect = trackSettings.indices.contains(clip.track)
                ? trackSettings[clip.track].effect : nil
            guard let effect = clip.effect ?? areaEffect else { return false }
            return effect.preset != "none" && effect.intensity > 0
        }
    }

    enum CodingKeys: String, CodingKey {
        case renderSettings = "render_settings"
        case pacing, dub
        case dubLines = "dub_lines"
        case slowMotion = "slow_motion"
        case videoTrack = "video_track"
        case soundTrack = "sound_track"
        case textOverlays = "text_overlays"
        case imageOverlays = "image_overlays"
        case overlayBlocks = "overlay_blocks"
        case cropBlocks = "crop_blocks"
        case trackSettings = "track_settings"
        case trackCount = "track_count"
        case trackSequential = "track_sequential"
        case captionStyleID = "caption_style_id"
        case captionLanguage = "caption_language"
        case appliedFillerSpans = "applied_filler_spans"
        case captionPosition = "caption_position"
        case captionSafeAreaOnly = "caption_safe_area_only"
        case captionSafeAreaPlatforms = "caption_safe_area_platforms"
        case speakerCaptionPositions = "speaker_caption_positions"
        case speakerCaptionStyles = "speaker_caption_styles"
        case brandLayers = "brand_layers"
        case brandLayerStage = "brand_layer_stage"
        case framingCamera = "framing_camera"
        case musicMix = "music_mix"
        case reelSpeed = "reel_speed"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        renderSettings = try container.decodeIfPresent(RenderSettings.self, forKey: .renderSettings)
            ?? RenderSettings()
        pacing = try container.decodeIfPresent(EditPacing.self, forKey: .pacing) ?? EditPacing()
        dub = try container.decodeIfPresent(DubSettings.self, forKey: .dub)
        dubLines = try container.decodeIfPresent([DubLine].self, forKey: .dubLines)
        slowMotion = try container.decodeIfPresent(TimelineSlowState.self, forKey: .slowMotion)
        videoTrack = try container.decodeIfPresent([TimelineClip].self, forKey: .videoTrack) ?? []
        soundTrack = try container.decodeIfPresent([SoundItem].self, forKey: .soundTrack) ?? []
        textOverlays = try container.decodeIfPresent([TextOverlayItem].self, forKey: .textOverlays) ?? []
        imageOverlays = try container.decodeIfPresent([ImageOverlayItem].self, forKey: .imageOverlays) ?? []
        overlayBlocks = try container.decodeIfPresent([OverlayBlockItem].self, forKey: .overlayBlocks) ?? []
        cropBlocks = try container.decodeIfPresent([CropBlockItem].self, forKey: .cropBlocks) ?? []
        var settings = try container.decodeIfPresent([TrackSettings].self, forKey: .trackSettings) ?? []
        // Always keep exactly maxTracks entries with the UI's positional defaults.
        let defaults = Self.defaultTrackSettings
        for index in 0..<Self.maxTracks where index >= settings.count {
            settings.append(defaults[index])
        }
        for index in 0..<Self.maxTracks where settings[index].defaultPosition.isEmpty {
            settings[index].defaultPosition = defaults[index].defaultPosition
        }
        trackSettings = Array(settings.prefix(Self.maxTracks))
        trackCount = min(Self.maxTracks, max(1, try container.decodeIfPresent(Int.self, forKey: .trackCount) ?? 1))
        var sequential = try container.decodeIfPresent([Bool].self, forKey: .trackSequential)
            ?? Array(repeating: true, count: Self.maxTracks)
        while sequential.count < Self.maxTracks { sequential.append(true) }
        trackSequential = Array(sequential.prefix(Self.maxTracks))
        captionStyleID = try container.decodeIfPresent(String.self, forKey: .captionStyleID)
        captionLanguage = try container.decodeIfPresent(String.self, forKey: .captionLanguage)
        appliedFillerSpans = try container.decodeIfPresent([Int64: [ClosedRange<Double>]].self, forKey: .appliedFillerSpans)
        captionPosition = try container.decodeIfPresent(String.self, forKey: .captionPosition)
        captionSafeAreaOnly = try container.decodeIfPresent(Bool.self, forKey: .captionSafeAreaOnly)
        captionSafeAreaPlatforms = try container.decodeIfPresent([SocialPlatform].self, forKey: .captionSafeAreaPlatforms)
        speakerCaptionPositions = try container.decodeIfPresent([String: String].self, forKey: .speakerCaptionPositions)
        speakerCaptionStyles = try? container.decodeIfPresent([String: String].self, forKey: .speakerCaptionStyles)
        brandLayers = try container.decodeIfPresent([BrandLayerItem].self, forKey: .brandLayers)
        brandLayerStage = try container.decodeIfPresent(String.self, forKey: .brandLayerStage)
        framingCamera = try container.decodeIfPresent(String.self, forKey: .framingCamera)
        musicMix = try container.decodeIfPresent(String.self, forKey: .musicMix)
        reelSpeed = try container.decodeIfPresent(ReelSpeed.self, forKey: .reelSpeed)
        slowMotion?.lanes?.restoreIDs()
        slowMotion?.appliedLanes?.restoreIDs()
        if let lanes = slowMotion?.appliedLanes { lanes.restoreIDs(in: &self) }
    }

    /// Flatten overlay blocks into concrete text/image items (for rendering
    /// and any consumer that predates blocks). Each block's items shift to
    /// the block's start and clamp to its window; unbounded items span it.
    func expandingOverlayBlocks() -> TimelineDocument {
        guard !overlayBlocks.isEmpty else { return self }
        var document = self
        for block in overlayBlocks {
            for template in block.composition.texts {
                var item = template
                item.uid = Self.expandedOverlayID(block: block.uid, item: template.uid)
                let relStart = min(template.startTime, block.duration)
                let relEnd = template.unbounded ? block.duration : min(template.endTime, block.duration)
                guard relEnd > relStart else { continue }
                item.startTime = block.startTime + relStart
                item.endTime = block.startTime + relEnd
                item.unbounded = false
                item.keepsPlacement = item.keepsPlacement || block.exactPlacement
                document.textOverlays.append(item)
            }
            for template in block.composition.images {
                var item = template
                item.uid = Self.expandedOverlayID(block: block.uid, item: template.uid)
                let relStart = min(template.startTime, block.duration)
                let relEnd = template.unbounded ? block.duration : min(template.endTime, block.duration)
                guard relEnd > relStart else { continue }
                item.startTime = block.startTime + relStart
                item.endTime = block.startTime + relEnd
                item.unbounded = false
                item.keepsPlacement = item.keepsPlacement || block.exactPlacement
                document.imageOverlays.append(item)
            }
        }
        document.overlayBlocks = []
        return document
    }

    /// Identity of an item expanded out of an overlay block: the same block
    /// and template item always give the same id, so repeated expansion (a
    /// preview body pass) keeps SwiftUI identity stable instead of minting
    /// fresh UUIDs. Distinct from both inputs and from other blocks' items.
    static func expandedOverlayID(block: UUID, item: UUID) -> UUID {
        let a = block.uuid, b = item.uuid
        return UUID(uuid: (a.0 ^ b.0, a.1 ^ b.1, a.2 ^ b.2, a.3 ^ b.3,
                           a.4 ^ b.4, a.5 ^ b.5, a.6 ^ b.6, a.7 ^ b.7,
                           a.8 ^ b.8, a.9 ^ b.9, a.10 ^ b.10, a.11 ^ b.11,
                           a.12 ^ b.12, a.13 ^ b.13, a.14 ^ b.14, a.15 ^ b.15 ^ 0x5A))
    }

    // MARK: - Cropping row

    /// Where the video content ends — the cropping row always covers at
    /// least this far.
    var contentEnd: Double {
        let clipEnd = videoTrack.map { $0.startTime + $0.duration }.max() ?? 0
        let soundEnd = soundTrack.map { $0.startTime + $0.duration }.max() ?? 0
        let textEnd = textOverlays.map(\.endTime).max() ?? 0
        let imageEnd = imageOverlays.map(\.endTime).max() ?? 0
        let blockEnd = overlayBlocks.map(\.endTime).max() ?? 0
        return max(clipEnd, soundEnd, textEnd, imageEnd, blockEnd)
    }

    /// The cropping row's block at a time (nil only for legacy documents
    /// without a row).
    func cropBlock(at time: Double) -> CropBlockItem? {
        cropBlocks.first { $0.startTime <= time + 0.001 && time < $0.endTime - 0.001 }
            ?? cropBlocks.last.flatMap { time >= $0.endTime - 0.001 ? $0 : nil }
    }

    /// One track per area of the largest layout on the row — plus any
    /// higher track that still holds clips, so stranded clips stay visible
    /// (flagged) instead of vanishing until they are moved or deleted.
    var derivedTrackCount: Int {
        let widest = cropBlocks.map { $0.layout.areaCount }.max() ?? 1
        let occupied = (videoTrack.map(\.track).max() ?? -1) + 1
        return min(Self.maxTracks, max(1, widest, occupied))
    }

    /// Whether `track` has an area to show at `time`. Track 0 always has
    /// one (a single-area layout is the full frame).
    func hasArea(track: Int, at time: Double) -> Bool {
        guard let block = cropBlock(at: time) else { return true }
        return track < block.layout.areaCount
    }

    /// Time ranges owned by bumpers. A bumper is the highest-priority item
    /// on the timeline: while it plays nothing else is rendered or heard.
    var bumperSpans: [Range<Double>] {
        videoTrack.filter(\.bumper)
            .map { $0.startTime..<($0.startTime + max(0, $0.duration)) }
            .filter { !$0.isEmpty }
            .sorted { $0.lowerBound < $1.lowerBound }
    }

    /// The parts of `clip` a bumper covers; empty when it plays in full.
    func bumperCoverage(of clip: TimelineClip) -> [Range<Double>] {
        guard !clip.bumper else { return [] }
        let start = clip.startTime, end = clip.startTime + clip.duration
        return bumperSpans.compactMap { span in
            // Check the intersection before forming a range: a clip that lies
            // entirely before or after the bumper would give an inverted one.
            let lower = max(start, span.lowerBound), upper = min(end, span.upperBound)
            return upper - lower > 0.001 ? lower..<upper : nil
        }
    }

    /// Whether a bumper hides any part of the clip.
    func isCoveredByBumper(_ clip: TimelineClip) -> Bool {
        !bumperCoverage(of: clip).isEmpty
    }

    /// `range` with every span cut out, in order. Pieces shorter than
    /// `minimum` are dropped.
    static func subtracting(_ spans: [Range<Double>], from range: Range<Double>,
                            minimum: Double = 0.01) -> [Range<Double>] {
        var pieces = [range]
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            pieces = pieces.flatMap { piece -> [Range<Double>] in
                guard piece.lowerBound < span.upperBound, piece.upperBound > span.lowerBound else { return [piece] }
                var out: [Range<Double>] = []
                if piece.lowerBound < span.lowerBound { out.append(piece.lowerBound..<span.lowerBound) }
                if piece.upperBound > span.upperBound { out.append(span.upperBound..<piece.upperBound) }
                return out
            }
        }
        return pieces.filter { $0.upperBound - $0.lowerBound >= minimum }
    }

    /// Where a clip's footage comes from, in that video's own seconds. The
    /// document cannot say on its own: a scene clip names its video only
    /// through the scene record (and an untrimmed one takes its start from
    /// the scene), a file clip only through its path.
    struct CutSource: Sendable, Equatable {
        var videoID: Int64
        var sourceStart: Double
    }

    /// The document with every source range in `ranges` (seconds of video
    /// `videoID`) cut out of the main clips that play that video. A clip
    /// becomes the pieces `subtracting` leaves, laid end to end from the
    /// clip's start; later main clips on the same track move up by what was
    /// removed. Pieces shorter than `minimumPiece` seconds on screen are
    /// dropped. `resolve` maps a clip to its video and resolved source start
    /// (nil = not a clip this can cut).
    ///
    /// The cut track is the lowest track whose main clips lose time (track 0
    /// for ordinary timelines). Its removed stretches, in timeline seconds,
    /// define the ripple `TimelineCutMap` applies to everything else timed in
    /// the document: bumpers, B-roll, clips on other tracks, text and image
    /// overlays, overlay blocks, crop blocks, music and dub lines. An item
    /// that overlaps a removed stretch is trimmed by the overlap; one left
    /// shorter than `minimumPiece` is dropped.
    func applyingCuts(_ ranges: [ClosedRange<Double>], videoID: Int64, minimumPiece: Double = 0.1,
                      resolve: (TimelineClip) -> CutSource?) -> TimelineDocument {
        let spans = ranges.filter { $0.lowerBound.isFinite && $0.upperBound.isFinite && $0.upperBound > $0.lowerBound }
            .map { $0.lowerBound..<$0.upperBound }
        guard !spans.isEmpty else { return self }
        // Each main clip's replacement on the cut track (its pieces, in
        // place), and the timeline stretches the cut removed.
        var replacements: [UUID: [TimelineClip]] = [:]
        var removed: [Range<Double>] = []
        var cutTrack: Int?
        for track in 0..<Self.maxTracks {
            var trackReplacements: [UUID: [TimelineClip]] = [:]
            var trackRemoved: [Range<Double>] = []
            for clip in videoTrack.filter({ !$0.bumper && $0.hold != true && $0.role == .main && $0.track == track }) {
                let speed = clip.effectiveSpeed
                guard let source = resolve(clip), source.videoID == videoID,
                      source.sourceStart.isFinite, speed.isFinite, speed > 0, clip.duration > 0 else { continue }
                let whole = source.sourceStart..<(source.sourceStart + clip.sourceSpan)
                let pieces = Self.subtracting(spans, from: whole, minimum: minimumPiece * speed)
                if pieces.count == 1, let only = pieces.first,
                   abs(only.lowerBound - whole.lowerBound) < 1e-6, abs(only.upperBound - whole.upperBound) < 1e-6 {
                    continue
                }
                // The kept pieces at their original timeline positions; the
                // rest of the clip's stretch is removed.
                let kept = pieces.map { piece in
                    (clip.startTime + (piece.lowerBound - whole.lowerBound) / speed)
                        ..< (clip.startTime + (piece.upperBound - whole.lowerBound) / speed)
                }
                trackRemoved += Self.subtracting(kept, from: clip.startTime..<(clip.startTime + clip.duration),
                                                 minimum: 1e-9)
                var parts: [TimelineClip] = []
                for (index, piece) in pieces.enumerated() {
                    var part = clip
                    if index > 0 { part.uid = UUID() }
                    part.sourceStart = piece.lowerBound
                    part.sourceEnd = piece.upperBound
                    part.duration = (piece.upperBound - piece.lowerBound) / speed
                    // Original position; the cut map lays the pieces end to end.
                    part.startTime = kept[index].lowerBound
                    if index > 0 { part.transIn = nil; part.fadeIn = 0 }
                    if index < pieces.count - 1 { part.transOut = nil; part.fadeOut = 0 }
                    // A camera path counts from the clip's source start.
                    if let path = clip.cameraPath, path.count >= 2 {
                        let sliced = CenterStageService.slice(path, from: piece.lowerBound - source.sourceStart,
                                                              duration: piece.upperBound - piece.lowerBound)
                        part.cameraPath = sliced.count >= 2 ? sliced : nil
                    }
                    parts.append(part)
                }
                trackReplacements[clip.uid] = parts
            }
            if !trackRemoved.isEmpty {
                replacements = trackReplacements
                removed = trackRemoved
                cutTrack = track
                break
            }
        }
        guard let cutTrack else { return self }
        let map = TimelineCutMap(removed: removed)
        var document = self
        document.videoTrack = videoTrack.flatMap { clip -> [TimelineClip] in
            if let parts = replacements[clip.uid] {
                return parts.map { part in
                    var moved = part
                    moved.startTime = map.time(part.startTime)
                    return moved
                }
            }
            if clip.track == cutTrack, !clip.bumper, clip.role == .main {
                var moved = clip
                moved.startTime = map.time(clip.startTime)
                return [moved]
            }
            return map.clip(clip, minimumPiece: minimumPiece, baseSource: { resolve($0)?.sourceStart }).map { [$0] } ?? []
        }
        document.soundTrack = soundTrack.compactMap { item in
            let start = map.time(item.startTime), end = map.time(item.startTime + item.duration)
            guard end - start >= minimumPiece else { return nil }
            var moved = item
            // Trimmed from the front: the song continues where it was.
            moved.sourceOffset += map.headTrim(from: item.startTime, to: item.startTime + item.duration)
            moved.startTime = start
            moved.duration = end - start
            return moved
        }
        document.textOverlays = textOverlays.compactMap { item in
            let start = map.time(item.startTime), end = map.time(item.endTime)
            guard end - start >= minimumPiece else { return nil }
            var moved = item
            moved.startTime = start
            moved.endTime = end
            return moved
        }
        document.imageOverlays = imageOverlays.compactMap { item in
            let start = map.time(item.startTime), end = map.time(item.endTime)
            guard end - start >= minimumPiece else { return nil }
            var moved = item
            moved.startTime = start
            moved.endTime = end
            return moved
        }
        document.overlayBlocks = overlayBlocks.compactMap { item in
            let start = map.time(item.startTime), end = map.time(item.endTime)
            guard end - start >= minimumPiece else { return nil }
            var moved = item
            moved.startTime = start
            moved.duration = end - start
            return moved
        }
        document.cropBlocks = cropBlocks.compactMap { item in
            let start = map.time(item.startTime), end = map.time(item.endTime)
            guard end - start >= minimumPiece else { return nil }
            var moved = item
            moved.startTime = start
            moved.duration = end - start
            return moved
        }
        if let lines = dubLines {
            // A line moves with its footage and stays owned by the piece it
            // now starts in; a line whose speech was cut goes with it.
            let freezes = DubFreezes.intervals(in: self)
            let surviving = Dictionary(document.videoTrack.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
            document.dubLines = lines.compactMap { line in
                let start = map.time(line.start)
                if map.isRemoved(line.start), map.time(line.start + line.timelineDuration(freezes: freezes)) - start < minimumPiece { return nil }
                var moved = line
                moved.start = start
                if let parts = replacements[line.clipUID] {
                    guard let owner = parts.last(where: { map.time($0.startTime) <= start + 1e-9 }) ?? parts.first
                    else { return nil }
                    moved.clipUID = owner.uid
                } else if surviving[line.clipUID] == nil, videoTrack.contains(where: { $0.uid == line.clipUID }) {
                    return nil
                }
                return moved
            }
        }
        return document
    }

    /// How many of `ranges` overlap the source of some main clip of video
    /// `videoID` (cuts `applyingCuts` would act on).
    func cutCount(_ ranges: [ClosedRange<Double>], videoID: Int64,
                  resolve: (TimelineClip) -> CutSource?) -> Int {
        let windows: [Range<Double>] = videoTrack.compactMap { clip in
            guard !clip.bumper, clip.role == .main, let source = resolve(clip), source.videoID == videoID,
                  clip.sourceSpan > 0 else { return nil }
            return source.sourceStart..<(source.sourceStart + clip.sourceSpan)
        }
        return ranges.count { range in
            windows.contains { $0.lowerBound < range.upperBound && range.lowerBound < $0.upperBound }
        }
    }

    /// Whether some part of the clip falls where its track has no area —
    /// that stretch is not rendered.
    func isOrphaned(_ clip: TimelineClip) -> Bool {
        if clip.bumper { return false }
        // A cover-all cutaway needs no area: it fills the canvas.
        if clip.isCutaway, clip.coverAllAreas { return false }
        guard !cropBlocks.isEmpty, clip.track > 0 else { return false }
        return cropBlocks.contains { block in
            block.startTime < clip.startTime + clip.duration - 0.001
                && clip.startTime < block.endTime - 0.001
                && clip.track >= block.layout.areaCount
        }
    }

    /// The ordinary footage on a track, in timeline order (no cutaways,
    /// no bumpers — bumpers live on the cropping row).
    func mainClips(inTrack track: Int) -> [TimelineClip] {
        videoTrack.filter { !$0.bumper && $0.role == .main && $0.track == track }
            .sorted { $0.startTime < $1.startTime }
    }

    /// The cutaways riding above a track, in timeline order.
    func cutaways(inTrack track: Int) -> [TimelineClip] {
        videoTrack.filter { $0.isCutaway && $0.track == track }
            .sorted { $0.startTime < $1.startTime }
    }

    /// Re-tile the cropping row: blocks sorted, overlaps resolved in favor
    /// of `winner` (else the later-starting block), gaps filled with Full
    /// Screen, adjacent Full Screen blocks merged, and the tail stretched
    /// (or a Full Screen filler appended) so the row always reaches the end
    /// of the content. Also refreshes the derived track count.
    mutating func normalizeCropBlocks(winner: UUID? = nil, minimumEnd: Double = 0) {
        let minimumBlock = 0.5
        var ordered = cropBlocks
            .filter { $0.duration >= minimumBlock - 0.001 }
            .map { block -> CropBlockItem in
                var block = block
                block.startTime = max(0, block.startTime)
                return block
            }
            .sorted { $0.startTime < $1.startTime }
        // Resolve overlaps: the winner keeps its full extent, everything it
        // covers is cut back (or dropped); otherwise later blocks win over
        // earlier ones, which matches "the block you just placed is on top".
        if let winner, let winning = ordered.first(where: { $0.uid == winner }) {
            var resolved: [CropBlockItem] = []
            for block in ordered where block.uid != winner {
                var piece = block
                if piece.endTime <= winning.startTime + 0.001 || piece.startTime >= winning.endTime - 0.001 {
                    resolved.append(piece)
                    continue
                }
                // Left remainder.
                if piece.startTime < winning.startTime - 0.001 {
                    var left = piece
                    left.duration = winning.startTime - piece.startTime
                    resolved.append(left)
                }
                // Right remainder.
                if piece.endTime > winning.endTime + 0.001 {
                    piece.uid = piece.startTime < winning.startTime - 0.001 ? UUID() : piece.uid
                    piece.duration = piece.endTime - winning.endTime
                    piece.startTime = winning.endTime
                    resolved.append(piece)
                }
            }
            resolved.append(winning)
            ordered = resolved.sorted { $0.startTime < $1.startTime }
        }
        var tiled: [CropBlockItem] = []
        var cursor = 0.0
        for var block in ordered {
            if block.startTime < cursor - 0.001 {
                // Later block wins: cut the earlier one back to this start.
                if var previous = tiled.popLast() {
                    previous.duration = block.startTime - previous.startTime
                    if previous.duration >= minimumBlock - 0.001 { tiled.append(previous) }
                }
            } else if block.startTime > cursor + 0.001 {
                tiled.append(CropBlockItem(layout: .fullScreen, startTime: cursor,
                                           duration: block.startTime - cursor))
            }
            block.duration = max(minimumBlock, block.duration)
            tiled.append(block)
            cursor = block.endTime
        }
        let end = max(minimumEnd, contentEnd, CropBlockItem.defaultDuration)
        if let last = tiled.last {
            if last.endTime < end - 0.001 {
                if last.layout == .fullScreen {
                    tiled[tiled.count - 1].duration = end - last.startTime
                } else {
                    tiled.append(CropBlockItem(layout: .fullScreen, startTime: last.endTime,
                                               duration: end - last.endTime))
                }
            }
        } else {
            tiled = [CropBlockItem(layout: .fullScreen, startTime: 0, duration: end)]
        }
        // Merge runs of Full Screen so the row reads as one stretch.
        var merged: [CropBlockItem] = []
        for block in tiled {
            if let previous = merged.last, previous.layout == .fullScreen, block.layout == .fullScreen {
                merged[merged.count - 1].duration = block.endTime - previous.startTime
            } else {
                merged.append(block)
            }
        }
        for index in merged.indices {
            merged[index].startTime = (merged[index].startTime * 1000).rounded() / 1000
            merged[index].duration = (merged[index].duration * 1000).rounded() / 1000
        }
        cropBlocks = merged
        trackCount = derivedTrackCount
    }

    /// Give a document that predates the cropping row one: clips carrying a
    /// "Layout/Area" reference (the AI Wizard's layout blocks, the old
    /// Apply Layout command) become crop blocks spanning their time, and
    /// each such clip moves to the track its area occupies. Full Screen
    /// fills the rest. Documents that already have a row are untouched.
    mutating func migrateLegacyScreenCrops() {
        guard cropBlocks.isEmpty else { return }
        var blocks: [CropBlockItem] = []
        for index in videoTrack.indices {
            guard let reference = videoTrack[index].screenCrop,
                  let match = CropLayoutRef.resolve(reference: reference) else { continue }
            let (layout, areaIndex) = match
            let clip = videoTrack[index]
            videoTrack[index].track = min(Self.maxTracks - 1, areaIndex)
            videoTrack[index].screenCrop = nil
            if let existing = blocks.firstIndex(where: {
                $0.layout == layout && $0.startTime < clip.startTime + clip.duration + 0.001
                    && clip.startTime < $0.endTime + 0.001
            }) {
                let start = min(blocks[existing].startTime, clip.startTime)
                let end = max(blocks[existing].endTime, clip.startTime + clip.duration)
                blocks[existing].startTime = start
                blocks[existing].duration = end - start
            } else {
                blocks.append(CropBlockItem(layout: layout, startTime: clip.startTime, duration: clip.duration))
            }
        }
        cropBlocks = blocks
        normalizeCropBlocks()
    }
}

/// One stretch of the cropping row: the Screen Crop layout on screen for
/// that time. Areas map to video tracks in reading order (left-to-right,
/// then top-to-bottom), so Track I shows the first area, Track II the
/// second, and so on.
/// What a bumper does to the rest of the timeline. Either way the bumper
/// itself is exclusive while it plays; the difference is whether the
/// timeline waits for it or keeps running underneath.
nonisolated enum BumperMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// The timeline keeps running; whatever falls under the bumper is hidden.
    case overlap
    /// The timeline pauses: everything from the bumper's start is pushed
    /// later by its length and resumes after it.
    case pause

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overlap: "Overlap everything"
        case .pause: "Pause everything"
        }
    }

    var summary: String {
        switch self {
        case .overlap: "The timeline keeps running underneath. Whatever falls under the bumper is not shown or heard."
        case .pause: "The timeline waits. Everything after the bumper's start moves later by its length and resumes when it ends."
        }
    }

    var badge: String {
        switch self {
        case .overlap: "covers everything"
        case .pause: "pauses everything"
        }
    }
}

/// What a clip is for: ordinary footage on a track, or a cutaway (B-roll)
/// that replaces the picture of one area while the clip underneath keeps
/// playing and keeps its sound.
nonisolated enum ClipRole: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Ordinary footage: it packs, it is pushed, it owns its track's area.
    case main
    /// B-roll bound to time: never packed, never an obstacle, muted by
    /// default, drawn over the main clips of its track.
    case cutaway

    var id: String { rawValue }

    var title: String {
        switch self {
        case .main: "Main clip"
        case .cutaway: "B-roll"
        }
    }
}

/// What a cutaway does with its own sound. Ducking the underlying audio is
/// a later phase.
nonisolated enum CutawayAudio: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Silent: only the clip underneath is heard.
    case muted
    /// Mixed in on top of the underlying clip's sound.
    case mixed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .muted: "Muted"
        case .mixed: "Mixed in"
        }
    }
}

nonisolated struct CropBlockItem: Codable, Sendable, Equatable, Identifiable {
    /// SwiftUI identity only — never encoded.
    var uid = UUID()

    var layout: CropLayoutRef = .fullScreen
    var startTime: Double = 0
    var duration: Double = CropBlockItem.defaultDuration

    static let defaultDuration = 5.0

    var endTime: Double { startTime + duration }
    var id: UUID { uid }

    enum CodingKeys: String, CodingKey {
        case layout, duration
        case startTime = "start_time"
    }

    init(layout: CropLayoutRef, startTime: Double, duration: Double) {
        self.layout = layout
        self.startTime = startTime
        self.duration = duration
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        layout = CropLayoutRef(name: try container.decodeIfPresent(String.self, forKey: .layout) ?? "")
        startTime = max(0, try container.decodeIfPresent(Double.self, forKey: .startTime) ?? 0)
        duration = max(0.5, try container.decodeIfPresent(Double.self, forKey: .duration) ?? Self.defaultDuration)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(layout.name, forKey: .layout)
        try container.encode(startTime, forKey: .startTime)
        try container.encode(duration, forKey: .duration)
    }

    static func == (lhs: CropBlockItem, rhs: CropBlockItem) -> Bool {
        lhs.uid == rhs.uid && lhs.layout == rhs.layout
            && lhs.startTime == rhs.startTime && lhs.duration == rhs.duration
    }
}

/// A Screen Crop layout by name, resolved against the resources on demand
/// so a document never snapshots geometry. Full Screen is the one layout
/// that is not a resource: a single area covering the whole frame, which
/// renders the legacy unmasked way.
nonisolated struct CropLayoutRef: Sendable, Hashable {
    var name: String

    static let fullScreenName = "Full Screen"
    static let fullScreen = CropLayoutRef(name: fullScreenName)

    var isFullScreen: Bool {
        name.isEmpty || name.caseInsensitiveCompare(Self.fullScreenName) == .orderedSame
    }

    static func == (lhs: CropLayoutRef, rhs: CropLayoutRef) -> Bool {
        if lhs.isFullScreen || rhs.isFullScreen { return lhs.isFullScreen == rhs.isFullScreen }
        return lhs.name.caseInsensitiveCompare(rhs.name) == .orderedSame
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(isFullScreen ? Self.fullScreenName.lowercased() : name.lowercased())
    }

    /// The resource layout, or nil when it was deleted (a missing layout
    /// behaves like Full Screen so the timeline still renders).
    var resolved: ScreenCropLayout? {
        if isFullScreen { return nil }
        if let layouts = ScriptLayoutScope.layouts {
            return layouts.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        return ScreenCropStore.layout(named: name)
    }

    /// Areas in track order: left-to-right, then top-to-bottom.
    var orderedAreas: [ScreenCropArea] {
        resolved?.areasInTrackOrder ?? []
    }

    var areaCount: Int {
        isFullScreen ? 1 : max(1, orderedAreas.count)
    }

    var displayName: String {
        isFullScreen ? Self.fullScreenName : name
    }

    var isMissing: Bool { !isFullScreen && resolved == nil }

    /// The area a track shows under this layout; nil for a track without
    /// one, and nil for Full Screen (which is "no mask").
    func area(forTrack track: Int) -> ScreenCropArea? {
        orderedAreas[safe: track]
    }

    /// "Layout/Area" for a track, the reference the renderer masks with.
    func reference(forTrack track: Int) -> String? {
        guard let layout = resolved, let area = area(forTrack: track) else { return nil }
        return ScreenCropStore.reference(layout: layout.name, area: area.name)
    }

    /// Resolve a legacy "Layout/Area" clip reference to (layout, track index).
    static func resolve(reference: String) -> (CropLayoutRef, Int)? {
        let parts = reference.split(separator: "/", maxSplits: 1).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let layoutName = parts.first, let layout = ScreenCropStore.layout(named: layoutName) else {
            return nil
        }
        let ordered = layout.areasInTrackOrder
        if parts.count == 2,
           let index = ordered.firstIndex(where: { $0.name.caseInsensitiveCompare(parts[1]) == .orderedSame }) {
            return (CropLayoutRef(name: layout.name), index)
        }
        return ordered.count == 1 ? (CropLayoutRef(name: layout.name), 0) : nil
    }
}

nonisolated extension ScreenCropLayout {
    /// Areas in reading order — rows by their top edge (a 6% tolerance so
    /// slightly uneven hand-drawn splits still share a row), then left to
    /// right within a row. This is the order tracks map to areas.
    var areasInTrackOrder: [ScreenCropArea] {
        // Role layouts preserve authoring order: PiP's corner must draw last.
        if areas.contains(where: { $0.role != nil }) { return areas }
        return areas.sorted { lhs, rhs in
            let a = lhs.bounds, b = rhs.bounds
            if abs(a.y - b.y) > 0.06 { return a.y < b.y }
            if abs(a.x - b.x) > 0.001 { return a.x < b.x }
            return a.y < b.y
        }
    }
}

/// An overlay template placed on the timeline as one unit: a snapshot of the
/// template's composition (later template edits don't affect placed blocks),
/// positioned and trimmed as a single block. Internal items keep their
/// timing relative to the block start.
nonisolated struct OverlayBlockItem: Codable, Sendable, Equatable, Identifiable {
    /// SwiftUI identity only — never encoded.
    var uid = UUID()

    var name: String = "Overlay"
    var startTime: Double = 0
    var duration: Double = 3
    var composition = OverlayComposition()
    /// Placed by hand: its items render exactly where designed and are never
    /// nudged clear of platform chrome (Express overlay and watermark).
    var exactPlacement: Bool = false

    var endTime: Double { startTime + duration }
    var id: UUID { uid }

    enum CodingKeys: String, CodingKey {
        case name, duration, composition
        case startTime = "start_time"
        case exactPlacement = "exact_placement"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Overlay"
        startTime = try container.decodeIfPresent(Double.self, forKey: .startTime) ?? 0
        duration = max(0.5, try container.decodeIfPresent(Double.self, forKey: .duration) ?? 3)
        composition = try container.decodeIfPresent(OverlayComposition.self, forKey: .composition)
            ?? OverlayComposition()
        exactPlacement = try container.decodeIfPresent(Bool.self, forKey: .exactPlacement) ?? false
    }
}

/// Nil on a clip inherits the track look; preset "none" explicitly opts out.
nonisolated struct EffectSpec: Codable, Sendable, Equatable {
    var preset: String
    var params: [String: Double] = [:]
    var intensity: Double = 1

    enum CodingKeys: String, CodingKey { case preset, params, intensity }

    init(preset: String = "none", params: [String: Double] = [:], intensity: Double = 1) {
        self.preset = preset
        self.params = params
        self.intensity = intensity
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = try c.decodeIfPresent(String.self, forKey: .preset) ?? "none"
        params = try c.decodeIfPresent([String: Double].self, forKey: .params) ?? [:]
        intensity = try c.decodeIfPresent(Double.self, forKey: .intensity) ?? 1
    }
}

/// One clip on a video track. Identity: a scene id when untrimmed, or a raw
/// video_file/start/end triple — the same dual form the web serializer emits
/// (a trimmed scene clip loses its id so the Python side renders the trim).
nonisolated struct TimelineClip: Codable, Sendable, Equatable, Identifiable {
    /// Grouped holds persist their identity so their pause owner survives reload.
    var uid = UUID()

    var bumper: Bool = false
    /// Snapshot survives deletion or renaming in Resources.
    var bumperName: String?
    /// How the bumper treats the rest of the timeline (bumpers only).
    var bumperMode: BumperMode = .overlap
    /// Main footage or a cutaway (B-roll). Absent in older documents.
    var role: ClipRole = .main
    /// Persist precise packing semantics across Apply, reload and duplication.
    var precision: TimelinePrecision = .ordinary
    /// Cutaways only: cover the whole canvas instead of the track's area.
    var coverAllAreas: Bool = false
    /// Cutaways only: whether the cutaway's own sound joins the mix.
    var cutawayAudio: CutawayAudio = .muted
    /// Cutaways only: dissolve in/out in seconds (0 = a hard cut).
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    /// Stable identity of the clip this one came from, saved with the
    /// document (`uid` is regenerated on every load). Pieces produced by a
    /// gap or crop split share it, so the renderer's draw order and the
    /// preview's ranking never change when a clip is split. A duplicate
    /// gets a new one.
    var originKey: String = UUID().uuidString
    var sceneID: Int64?
    var videoFile: String?
    var sourceStart: Double?      // trim start within the source file
    var sourceEnd: Double?        // trim end within the source file
    var startTime: Double = 0     // position on the timeline
    var duration: Double = 0      // trimmed length shown on the timeline
    var track: Int = 0
    var wide: Bool = false
    /// Kept for the JSON format; the Builder no longer edits it. Overlapping
    /// clips on one track stack by start time instead.
    var stackOrder: Int = 0
    var volume: Int = 5           // 1-5
    var muted: Bool = false
    var position: String?         // "top" | "center" | "bottom" | nil (layer default)
    var transIn: String?
    var transOut: String?
    var effect: EffectSpec?
    var cropXFrac: Double?
    var freeCrops: [FreeCrop]?
    /// A Screen Crop reference ("Layout/Area"): only that area of the 9:16
    /// frame stays visible for this clip (the rest is transparent, so lower
    /// layers show through). Nil = unmasked.
    var screenCrop: String?
    /// The exact part of the source (fractions of the frame) that fills
    /// this clip's crop area, chosen by hand in the inspector. Nil lets the
    /// tracking camera frame the area. Always the area's aspect ratio.
    var areaWindow: FreeCropRect?
    /// An opt-in source crop for cover-all reaction cutaways. Independent of
    /// area framing, which cover-all deliberately discards for ordinary B-roll.
    var cutawaySourceWindow: FreeCropRect?
    /// The part of the source (fractions of the frame) the tracking camera
    /// may show in this clip's crop area: one feed of a multi-feed
    /// recording. Nil lets it see the whole frame. Ignored with a window
    /// or a camera path.
    var areaRegion: FreeCropRect?
    /// Known face center in source-frame fractions, used if feed tracking fails.
    var areaFocus: AreaFocus?
    var captions: String = "inherit"   // inherit | none | top | middle | bottom
    /// Wide clips only: reframe with the Center Stage tracking camera
    /// instead of a static crop.
    var centerStage: Bool = false
    /// Wide main clips only: an explicit camera path (normalized crop
    /// rectangles over seconds from the clip's source start) that replaces
    /// the tracked or analyzed one; written by scripts and the Wizard.
    var cameraPath: [CameraPathKeyframe]?
    /// Who wrote the camera path: "wizard" for a script or Wizard run, nil
    /// for the inspector.
    var cameraPathSource: String?
    /// Resolved picture retained independently of future framing choices.
    var framingPlan: FramingPlan?
    /// The picture the user asked for in the Builder inspector, with the same
    /// controls as Express. `framingPlan` is its resolution; Wizard-made
    /// clips carry a plan and no request until the inspector sets one.
    var framingRequest: Clip_Builder.Framing?   // the request struct, not `TimelineClip.Framing`
    var framingProgramAudio: FramingProgramAudio?
    /// Where an evidence-linked story clip came from (a transcript pick, a
    /// fight sequence). Nil for every other clip.
    var provenance: StoryProvenance?
    /// The footage's content box in the source (normalized), with burned-in
    /// bars cropped away. Set by the Wizard, which detects it per cut; nil
    /// renders the whole frame as before.
    var contentWindow: FreeCropRect?

    /// How a wide main clip in Full Screen is framed.
    enum Framing: String, CaseIterable, Sendable {
        case fixed, tracking, custom
        var label: String {
            switch self {
            case .fixed: "Static"
            case .tracking: "Tracking"
            case .custom: "Custom"
            }
        }
    }
    var framing: Framing {
        if let cameraPath, cameraPath.count >= 2 { return .custom }
        return centerStage ? .tracking : .fixed
    }
    /// How a clip in a crop area is framed: a hand-placed window, the
    /// tracking camera, or keyframes.
    var areaFraming: Framing {
        if let cameraPath, cameraPath.count >= 2 { return .custom }
        return areaWindow == nil ? .tracking : .fixed
    }
    /// Playback speed (nil = 1×). 0.5 = slow motion; `duration` is screen
    /// time, so the source span consumed is duration × speed.
    var speed: Double?
    /// Draw saved strike highlights on this clip when rendered. nil = off.
    var strikeHighlights: Bool?
    /// nil/outline keeps the green outline; solid fills an HD contour in red.
    var strikeHighlightStyle: String?
    /// This piece already belongs to a Freeze on Impacts edit, including a capped tail.
    var strikeImpactsFrozen: Bool?
    /// Animation on this held source frame; absent in older documents.
    var telestration: Telestration?
    /// One source frame, held for `duration` seconds of screen time.
    /// White flash at the first frame, clearing over this many screen seconds.
    var flashIn: Double?
    /// A reel cut split for slow motion or a flash: assembled on the planned clock.
    var timedAssembly: Bool?
    var hold: Bool?
    /// Builder pause identity: the uid of the owner's hold, nil for legacy holds.
    var pauseGroup: UUID?
    /// Every picture slowed for one contact shares this identity.
    var slowGroup: UUID?
    /// Original identity across automatic slow/flash splits, including normal-speed pieces.
    var slowLineage: UUID?
    /// True for a user cut, false for an automatic split; nil in older documents.
    var stayCut: Bool?

    /// Full duration of the referenced scene — editor state used to decide
    /// whether the clip is trimmed. Never encoded; refilled on hydration.
    var sceneFullDuration: Double?

    mutating func enforceBumperRules() {
        guard bumper else { return }
        // Bumpers live on the cropping row; the track index is meaningless
        // but stays 0 so older code paths never index past the track count.
        track = 0
        sceneID = nil
        wide = false
        centerStage = false
        captions = "none"
        freeCrops = nil
        screenCrop = nil
        areaWindow = nil
        areaRegion = nil
        areaFocus = nil
        cropXFrac = nil
        position = nil
        // A bumper is never a cutaway: it owns the canvas outright.
        role = .main
        coverAllAreas = false
        cutawayAudio = .muted
    }

    var isCutaway: Bool { !bumper && role == .cutaway }

    /// Keep the cutaway invariants: a bumper wins over the role, a cutaway
    /// stays inside its area with no captions and no Center Stage, and its
    /// mute flag follows `cutawayAudio`. Cover-all cutaways drop every
    /// framing choice — the renderer scales them to fill the canvas.
    mutating func enforceCutawayRules() {
        enforceBumperRules()
        guard isCutaway else {
            coverAllAreas = false
            fadeIn = 0
            fadeOut = 0
            return
        }
        // Only clamp once the duration is known: a full-scene clip decodes
        // with duration 0 and gets it from hydration, and clamping here
        // would zero the dissolves before that happens.
        if duration > 0.001 {
            fadeIn = max(0, min(fadeIn, duration / 2))
            fadeOut = max(0, min(fadeOut, duration / 2))
        } else {
            fadeIn = max(0, fadeIn)
            fadeOut = max(0, fadeOut)
        }
        centerStage = false
        cameraPath = nil
        cameraPathSource = nil
        captions = "none"
        freeCrops = nil
        muted = cutawayAudio == .muted
        if coverAllAreas {
            screenCrop = nil
            areaWindow = nil
            areaRegion = nil
            areaFocus = nil
            wide = false
            position = nil
        }
    }

    var effectiveSpeed: Double { hold == true ? 1 : speed ?? 1 }

    /// Source seconds this clip consumes (screen duration × speed).
    var sourceSpan: Double { hold == true ? 0 : duration * effectiveSpeed }

    var isTrimmedScene: Bool {
        guard sceneID != nil, let full = sceneFullDuration else { return false }
        return abs(sourceSpan - full) > 0.05
    }

    static let captionChoices = ["inherit", "none", "top", "middle", "bottom"]

    enum CodingKeys: String, CodingKey {
        case type
        case sceneID = "id"
        case videoFile = "video_file"
        case sourceStart = "start"
        case sourceEnd = "end"
        case startTime = "start_time"
        case bumper, bumperName
        case bumperMode = "bumper_mode"
        case role, precision
        case coverAllAreas = "cover_all"
        case originKey = "origin"
        case fadeIn = "fade_in"
        case fadeOut = "fade_out"
        case cutawayAudio = "cutaway_audio"
        case track, wide, muted, position, volume, captions, duration
        case stackOrder = "stack_order"
        case transIn = "trans_in"
        case transOut = "trans_out"
        case effect
        case cropXFrac = "crop_x_frac"
        case freeCrops = "free_crops"
        case screenCrop = "screen_crop"
        case areaWindow = "area_window"
        case cutawaySourceWindow = "cutaway_source_window"
        case areaRegion = "area_region"
        case areaFocus = "area_focus"
        case centerStage = "center_stage"
        case cameraPath = "camera_path"
        case cameraPathSource = "camera_path_source"
        case framingPlan = "framing_plan"
        case framingRequest = "framing_request"
        case framingProgramAudio = "framing_program_audio"
        case speed
        case strikeHighlightStyle = "strike_highlight_style"
        case strikeHighlights = "strike_highlights"
        case strikeImpactsFrozen = "strike_impacts_frozen"
        case telestration
        case hold
        case flashIn = "flash_in"
        case timedAssembly = "timed_assembly"
        case pauseGroup = "pause_group"
        case slowGroup = "slow_group"
        case slowLineage = "slow_lineage"
        case stayCut = "stay_cut"
        case uid
        case provenance
        case contentWindow = "content_window"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bumper = try container.decodeIfPresent(Bool.self, forKey: .bumper) ?? false
        bumperName = try container.decodeIfPresent(String.self, forKey: .bumperName)
        bumperMode = try container.decodeIfPresent(BumperMode.self, forKey: .bumperMode) ?? .overlap
        // Absent keys mean an ordinary main clip: documents written before
        // B-roll existed decode unchanged.
        role = try container.decodeIfPresent(ClipRole.self, forKey: .role) ?? .main
        precision = try container.decodeIfPresent(TimelinePrecision.self, forKey: .precision) ?? .ordinary
        coverAllAreas = try container.decodeIfPresent(Bool.self, forKey: .coverAllAreas) ?? false
        cutawayAudio = try container.decodeIfPresent(CutawayAudio.self, forKey: .cutawayAudio) ?? .muted
        fadeIn = max(0, try container.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0)
        fadeOut = max(0, try container.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0)
        let storedOrigin = try container.decodeIfPresent(String.self, forKey: .originKey) ?? ""
        originKey = storedOrigin.isEmpty ? UUID().uuidString : storedOrigin
        sceneID = try container.decodeIfPresent(Int64.self, forKey: .sceneID)
        videoFile = try container.decodeIfPresent(String.self, forKey: .videoFile)
        sourceStart = try container.decodeIfPresent(Double.self, forKey: .sourceStart)
        sourceEnd = try container.decodeIfPresent(Double.self, forKey: .sourceEnd)
        startTime = try container.decodeIfPresent(Double.self, forKey: .startTime) ?? 0
        track = max(0, try container.decodeIfPresent(Int.self, forKey: .track) ?? 0)
        wide = try container.decodeIfPresent(Bool.self, forKey: .wide) ?? false
        stackOrder = try container.decodeIfPresent(Int.self, forKey: .stackOrder) ?? 0
        volume = try container.decodeIfPresent(Int.self, forKey: .volume) ?? 5
        muted = try container.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        position = try container.decodeIfPresent(String.self, forKey: .position)
        transIn = try container.decodeIfPresent(String.self, forKey: .transIn)
        transOut = try container.decodeIfPresent(String.self, forKey: .transOut)
        effect = try container.decodeIfPresent(EffectSpec.self, forKey: .effect)
        cropXFrac = try container.decodeIfPresent(Double.self, forKey: .cropXFrac)
        freeCrops = try container.decodeIfPresent([FreeCrop].self, forKey: .freeCrops)
        screenCrop = try container.decodeIfPresent(String.self, forKey: .screenCrop)
        areaWindow = try container.decodeIfPresent(FreeCropRect.self, forKey: .areaWindow)
        cutawaySourceWindow = try container.decodeIfPresent(FreeCropRect.self, forKey: .cutawaySourceWindow)
        areaRegion = try container.decodeIfPresent(FreeCropRect.self, forKey: .areaRegion)
        areaFocus = try container.decodeIfPresent(AreaFocus.self, forKey: .areaFocus)
        framingProgramAudio = try container.decodeIfPresent(FramingProgramAudio.self, forKey: .framingProgramAudio)
        framingPlan = try container.decodeIfPresent(FramingPlan.self, forKey: .framingPlan)
        framingRequest = try container.decodeIfPresent(Clip_Builder.Framing.self, forKey: .framingRequest)
        centerStage = try container.decodeIfPresent(Bool.self, forKey: .centerStage) ?? false
        if let path = try container.decodeIfPresent([CameraPathKeyframe].self, forKey: .cameraPath), path.count >= 2 {
            cameraPath = path
            cameraPathSource = try container.decodeIfPresent(String.self, forKey: .cameraPathSource)
        }
        speed = try container.decodeIfPresent(Double.self, forKey: .speed)
        strikeHighlightStyle = try container.decodeIfPresent(String.self, forKey: .strikeHighlightStyle)
        strikeHighlights = try container.decodeIfPresent(Bool.self, forKey: .strikeHighlights)
        strikeImpactsFrozen = try container.decodeIfPresent(Bool.self, forKey: .strikeImpactsFrozen)
        telestration = try container.decodeIfPresent(Telestration.self, forKey: .telestration)
        flashIn = try container.decodeIfPresent(Double.self, forKey: .flashIn)
        timedAssembly = try container.decodeIfPresent(Bool.self, forKey: .timedAssembly)
        hold = try container.decodeIfPresent(Bool.self, forKey: .hold)
        pauseGroup = try container.decodeIfPresent(UUID.self, forKey: .pauseGroup)
        slowGroup = try container.decodeIfPresent(UUID.self, forKey: .slowGroup)
        slowLineage = try container.decodeIfPresent(UUID.self, forKey: .slowLineage)
        stayCut = try container.decodeIfPresent(Bool.self, forKey: .stayCut)
        if pauseGroup != nil || slowGroup != nil || slowLineage != nil { uid = try container.decodeIfPresent(UUID.self, forKey: .uid) ?? uid }
        if hold == true { sourceEnd = sourceStart; speed = nil }
        provenance = try container.decodeIfPresent(StoryProvenance.self, forKey: .provenance)
        contentWindow = try container.decodeIfPresent(FreeCropRect.self, forKey: .contentWindow)
        captions = Self.decodeCaptions(container, key: .captions, fallback: "inherit",
                                       valid: Self.captionChoices)
        // The web serializer never writes duration for scene clips; hydration
        // fills it in from the scene. video_file clips carry it implicitly.
        if let explicit = try container.decodeIfPresent(Double.self, forKey: .duration) {
            duration = explicit
        } else if hold != true, let start = sourceStart, let end = sourceEnd {
            // source_end is in SOURCE seconds; screen time is the span
            // divided by the playback speed (a 0.5× clip shows 4 s of
            // screen for 2 s of source).
            duration = max(0, end - start) / max(0.01, speed ?? 1)
        }
        enforceCutawayRules()
    }

    /// Old saves use booleans for captions (true→bottom, false→none) —
    /// migrate exactly like _generate_multitrack does.
    static func decodeCaptions(_ container: KeyedDecodingContainer<CodingKeys>,
                               key: CodingKeys, fallback: String, valid: [String]) -> String {
        if let flag = try? container.decode(Bool.self, forKey: key) {
            return flag ? "bottom" : "none"
        }
        if let value = try? container.decode(String.self, forKey: key), valid.contains(value) {
            return value
        }
        return fallback
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(bumper, forKey: .bumper)
        try container.encodeIfPresent(bumperName, forKey: .bumperName)
        if bumper { try container.encode(bumperMode, forKey: .bumperMode) }
        if role != .main { try container.encode(role, forKey: .role) }
        if precision == .speech { try container.encode(precision, forKey: .precision) }
        try container.encode(originKey, forKey: .originKey)
        if isCutaway {
            try container.encode(coverAllAreas, forKey: .coverAllAreas)
            try container.encode(cutawayAudio, forKey: .cutawayAudio)
            if fadeIn > 0 { try container.encode(fadeIn, forKey: .fadeIn) }
            if fadeOut > 0 { try container.encode(fadeOut, forKey: .fadeOut) }
        }
        try container.encode("clip", forKey: .type)
        try container.encode(startTime, forKey: .startTime)
        try container.encode(track, forKey: .track)
        try container.encode(wide, forKey: .wide)
        try container.encode(stackOrder, forKey: .stackOrder)
        try container.encode(volume, forKey: .volume)
        try container.encode(muted, forKey: .muted)
        try encodeOrNull(position, in: &container, forKey: .position)
        try encodeOrNull(transIn, in: &container, forKey: .transIn)
        try encodeOrNull(transOut, in: &container, forKey: .transOut)
        try container.encodeIfPresent(effect, forKey: .effect)
        try encodeOrNull(cropXFrac, in: &container, forKey: .cropXFrac)
        if let freeCrops, !freeCrops.isEmpty {
            try container.encode(freeCrops, forKey: .freeCrops)
        } else {
            try container.encodeNil(forKey: .freeCrops)
        }
        try encodeOrNull(screenCrop, in: &container, forKey: .screenCrop)
        if let areaWindow { try container.encode(areaWindow, forKey: .areaWindow) }
        try container.encodeIfPresent(cutawaySourceWindow, forKey: .cutawaySourceWindow)
        if let areaRegion { try container.encode(areaRegion, forKey: .areaRegion) }
        try container.encodeIfPresent(areaFocus, forKey: .areaFocus)
        try container.encodeIfPresent(framingProgramAudio, forKey: .framingProgramAudio)
        try container.encodeIfPresent(framingPlan, forKey: .framingPlan)
        try container.encodeIfPresent(framingRequest, forKey: .framingRequest)
        try container.encode(captions, forKey: .captions)
        try container.encode(centerStage, forKey: .centerStage)
        if let cameraPath, cameraPath.count >= 2 {
            try container.encode(cameraPath, forKey: .cameraPath)
            try container.encodeIfPresent(cameraPathSource, forKey: .cameraPathSource)
        }
        try encodeOrNull(hold == true ? nil : speed, in: &container, forKey: .speed)
        try container.encodeIfPresent(strikeHighlightStyle, forKey: .strikeHighlightStyle)
        if strikeHighlights == true { try container.encode(true, forKey: .strikeHighlights) }
        if strikeImpactsFrozen == true { try container.encode(true, forKey: .strikeImpactsFrozen) }
        try container.encodeIfPresent(flashIn, forKey: .flashIn)
        if timedAssembly == true { try container.encode(true, forKey: .timedAssembly) }
        try container.encodeIfPresent(telestration, forKey: .telestration)
        try container.encodeIfPresent(pauseGroup, forKey: .pauseGroup)
        try container.encodeIfPresent(slowGroup, forKey: .slowGroup)
        try container.encodeIfPresent(slowLineage, forKey: .slowLineage)
        try container.encodeIfPresent(stayCut, forKey: .stayCut)
        if pauseGroup != nil || slowGroup != nil || slowLineage != nil { try container.encode(uid, forKey: .uid) }
        if hold == true {
            try container.encode(true, forKey: .hold)
            try container.encode(duration, forKey: .duration)
            try container.encodeIfPresent(sourceStart, forKey: .sourceStart)
            try container.encodeIfPresent(sourceStart, forKey: .sourceEnd)
        }
        try container.encodeIfPresent(provenance, forKey: .provenance)
        try container.encodeIfPresent(contentWindow, forKey: .contentWindow)
        if let sceneID, !isTrimmedScene {
            try container.encode(sceneID, forKey: .sceneID)
        } else if let videoFile, let sourceStart {
            // Trimmed / raw-file clips: identify by file + trimmed extent
            // (in SOURCE seconds — slow motion stretches only screen time),
            // matching the web serializer's video_file fallback.
            try container.encode(videoFile, forKey: .videoFile)
            try container.encode(sourceStart, forKey: .sourceStart)
            try container.encode(sourceStart + sourceSpan, forKey: .sourceEnd)
            // Screen duration explicitly, so a speed-changed clip survives
            // the save/load round trip exactly.
            try container.encode(duration, forKey: .duration)
        } else if let sceneID {
            try container.encode(sceneID, forKey: .sceneID)
        }
        if slowLineage != nil {
            // Persist the actual edited extent, even on an untrimmed scene.
            // Remove must survive saving without consulting stale snapshots.
            try container.encodeIfPresent(sceneID, forKey: .sceneID)
            try container.encodeIfPresent(videoFile, forKey: .videoFile)
            try container.encodeIfPresent(sourceStart, forKey: .sourceStart)
            try container.encodeIfPresent(sourceEnd, forKey: .sourceEnd)
            try container.encode(duration, forKey: .duration)
            if fadeIn > 0 { try container.encode(fadeIn, forKey: .fadeIn) }
            if fadeOut > 0 { try container.encode(fadeOut, forKey: .fadeOut) }
        }
    }

    static func == (lhs: TimelineClip, rhs: TimelineClip) -> Bool {
        lhs.uid == rhs.uid && lhs.bumper == rhs.bumper && lhs.bumperName == rhs.bumperName && lhs.bumperMode == rhs.bumperMode && lhs.sceneID == rhs.sceneID && lhs.videoFile == rhs.videoFile
            && lhs.role == rhs.role && lhs.precision == rhs.precision && lhs.coverAllAreas == rhs.coverAllAreas
            && lhs.cutawayAudio == rhs.cutawayAudio && lhs.originKey == rhs.originKey
            && lhs.fadeIn == rhs.fadeIn && lhs.fadeOut == rhs.fadeOut
            && lhs.sourceStart == rhs.sourceStart && lhs.startTime == rhs.startTime
            && lhs.duration == rhs.duration && lhs.track == rhs.track && lhs.wide == rhs.wide
            && lhs.stackOrder == rhs.stackOrder && lhs.volume == rhs.volume && lhs.muted == rhs.muted
            && lhs.position == rhs.position && lhs.transIn == rhs.transIn && lhs.transOut == rhs.transOut
            && lhs.centerStage == rhs.centerStage && lhs.speed == rhs.speed
            && lhs.strikeHighlightStyle == rhs.strikeHighlightStyle
            && lhs.strikeHighlights == rhs.strikeHighlights && lhs.hold == rhs.hold
            && lhs.flashIn == rhs.flashIn
            && lhs.timedAssembly == rhs.timedAssembly
            && lhs.pauseGroup == rhs.pauseGroup
            && lhs.slowGroup == rhs.slowGroup
            && lhs.slowLineage == rhs.slowLineage
            && lhs.stayCut == rhs.stayCut
            && lhs.strikeImpactsFrozen == rhs.strikeImpactsFrozen
            && lhs.telestration == rhs.telestration
            && lhs.effect == rhs.effect && lhs.cropXFrac == rhs.cropXFrac && lhs.freeCrops == rhs.freeCrops && lhs.captions == rhs.captions
            && lhs.screenCrop == rhs.screenCrop && lhs.areaWindow == rhs.areaWindow && lhs.areaRegion == rhs.areaRegion
            && lhs.areaFocus == rhs.areaFocus && lhs.framingPlan == rhs.framingPlan
            && lhs.framingRequest == rhs.framingRequest
            && lhs.framingProgramAudio == rhs.framingProgramAudio
            && lhs.cutawaySourceWindow == rhs.cutawaySourceWindow
            && lhs.provenance == rhs.provenance
    }

    var id: UUID { uid }
}

private nonisolated func encodeOrNull<T: Encodable, K: CodingKey>(
    _ value: T?, in container: inout KeyedEncodingContainer<K>, forKey key: K) throws {
    if let value {
        try container.encode(value, forKey: key)
    } else {
        try container.encodeNil(forKey: key)
    }
}

/// Per-layer settings (three entries, one per video track).
nonisolated struct TrackSettings: Codable, Sendable, Equatable {
    var muted: Bool = false
    var label: String?
    var defaultPosition: String = "top"     // wide-clip slot when the clip has no override
    var captions: String = "none"           // none | top | middle | bottom
    var effect: EffectSpec?
    var defaultCropXFrac: Double?

    static let captionChoices = ["none", "top", "middle", "bottom"]

    enum CodingKeys: String, CodingKey {
        case muted, captions, label, effect
        case defaultPosition = "default_position"
        case defaultCropXFrac = "default_crop_x_frac"
    }

    init(muted: Bool = false, label: String? = nil, defaultPosition: String = "top",
         captions: String = "none", defaultCropXFrac: Double? = nil, effect: EffectSpec? = nil) {
        self.muted = muted
        self.label = label
        self.defaultPosition = defaultPosition
        self.captions = captions
        self.effect = effect
        self.defaultCropXFrac = defaultCropXFrac
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        muted = try container.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        label = try container.decodeIfPresent(String.self, forKey: .label)
        defaultPosition = try container.decodeIfPresent(String.self, forKey: .defaultPosition) ?? ""
        if let flag = try? container.decode(Bool.self, forKey: .captions) {
            captions = flag ? "bottom" : "none"
        } else if let value = try? container.decode(String.self, forKey: .captions),
                  Self.captionChoices.contains(value) {
            captions = value
        } else {
            captions = "none"
        }
        effect = try container.decodeIfPresent(EffectSpec.self, forKey: .effect)
        defaultCropXFrac = try container.decodeIfPresent(Double.self, forKey: .defaultCropXFrac)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(muted, forKey: .muted)
        try encodeOrNull(label, in: &container, forKey: .label)
        try container.encode(defaultPosition, forKey: .defaultPosition)
        try container.encode(captions, forKey: .captions)
        try container.encodeIfPresent(effect, forKey: .effect)
        try encodeOrNull(defaultCropXFrac, in: &container, forKey: .defaultCropXFrac)
    }
}

/// One music block on the sound track.
nonisolated struct SoundItem: Codable, Sendable, Equatable, Identifiable {
    var uid = UUID()
    var name: String = ""
    var volume: Int = 3            // 1-5
    var startTime: Double = 0
    var duration: Double = 10
    /// Where in the song this item starts (seconds). Nonzero when a timeline
    /// is windowed or trimmed from the front so the song continues rather than
    /// restarting; omitted from JSON when zero.
    var sourceOffset: Double = 0

    enum CodingKeys: String, CodingKey {
        case name, volume, duration
        case startTime = "start_time"
        case sourceOffset = "source_offset"
    }

    init(name: String = "", volume: Int = 3, startTime: Double = 0, duration: Double = 10, sourceOffset: Double = 0) {
        self.name = name
        self.volume = volume
        self.startTime = startTime
        self.duration = duration
        self.sourceOffset = sourceOffset
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        volume = try container.decodeIfPresent(Int.self, forKey: .volume) ?? 3
        startTime = try container.decodeIfPresent(Double.self, forKey: .startTime) ?? 0
        duration = try container.decodeIfPresent(Double.self, forKey: .duration) ?? 10
        sourceOffset = max(0, try container.decodeIfPresent(Double.self, forKey: .sourceOffset) ?? 0)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(volume, forKey: .volume)
        try container.encode(startTime, forKey: .startTime)
        try container.encode(duration, forKey: .duration)
        if sourceOffset > 0 { try container.encode(sourceOffset, forKey: .sourceOffset) }
    }

    static func == (lhs: SoundItem, rhs: SoundItem) -> Bool {
        lhs.uid == rhs.uid && lhs.name == rhs.name && lhs.volume == rhs.volume
            && lhs.startTime == rhs.startTime && lhs.duration == rhs.duration
            && lhs.sourceOffset == rhs.sourceOffset
    }

    var id: UUID { uid }
}

/// One image overlay: a picture from the Images library composited over the
/// video for a time window, with the same enter/exit transitions as text
/// overlays. Position/size are fractions of the frame; width sets the scale
/// and height follows the image's aspect ratio.
nonisolated struct ImageOverlayItem: Codable, Sendable, Equatable, Identifiable {
    /// SwiftUI identity only — never encoded.
    var uid = UUID()

    var path: String = ""               // absolute path into the Images library
    var startTime: Double = 0
    var endTime: Double = 3
    var xFrac: Double = 0.5             // center, as fraction of frame width
    var yFrac: Double = 0.5             // center, as fraction of frame height
    var wFrac: Double = 0.3             // width as fraction of frame width
    /// Absolute timeline seconds; nil keeps static placement.
    var track: [ImageTrackKey]?
    var opacity: Double = 1
    var transIn: String = "fade"
    var transOut: String = "fade"
    /// Never moved clear of platform chrome (set when an exact-placement block expands).
    var keepsPlacement: Bool = false
    /// Template-only: ignore endTime and last as long as the whole overlay
    /// is visible. Resolved to a concrete endTime when the template is
    /// applied (clip end in the Wizard, composition end in the Builder).
    var unbounded: Bool = false

    var id: UUID { uid }
    var duration: Double { max(0, endTime - startTime) }
    var url: URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
    var displayName: String { url.deletingPathExtension().lastPathComponent }

    enum CodingKeys: String, CodingKey {
        case path, opacity, unbounded, track
        case keepsPlacement = "keeps_placement"
        case startTime = "start_time"
        case endTime = "end_time"
        case xFrac = "x_frac"
        case yFrac = "y_frac"
        case wFrac = "w_frac"
        case transIn = "trans_in"
        case transOut = "trans_out"
    }

    init(path: String = "", startTime: Double = 0, endTime: Double = 3) {
        self.path = path
        self.startTime = startTime
        self.endTime = endTime
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        track = try container.decodeIfPresent([ImageTrackKey].self, forKey: .track)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        startTime = try container.decodeIfPresent(Double.self, forKey: .startTime) ?? 0
        endTime = try container.decodeIfPresent(Double.self, forKey: .endTime) ?? 3
        xFrac = try container.decodeIfPresent(Double.self, forKey: .xFrac) ?? 0.5
        yFrac = try container.decodeIfPresent(Double.self, forKey: .yFrac) ?? 0.5
        wFrac = try container.decodeIfPresent(Double.self, forKey: .wFrac) ?? 0.3
        opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        transIn = try container.decodeIfPresent(String.self, forKey: .transIn) ?? "fade"
        transOut = try container.decodeIfPresent(String.self, forKey: .transOut) ?? "fade"
        unbounded = try container.decodeIfPresent(Bool.self, forKey: .unbounded) ?? false
        keepsPlacement = try container.decodeIfPresent(Bool.self, forKey: .keepsPlacement) ?? false
    }

    static func == (lhs: ImageOverlayItem, rhs: ImageOverlayItem) -> Bool {
        lhs.uid == rhs.uid && lhs.path == rhs.path && lhs.startTime == rhs.startTime
            && lhs.endTime == rhs.endTime && lhs.xFrac == rhs.xFrac && lhs.yFrac == rhs.yFrac
            && lhs.wFrac == rhs.wFrac && lhs.opacity == rhs.opacity && lhs.track == rhs.track
            && lhs.transIn == rhs.transIn && lhs.transOut == rhs.transOut
            && lhs.unbounded == rhs.unbounded && lhs.keepsPlacement == rhs.keepsPlacement
    }
}

/// One text overlay. Optional keys are encoded only when meaningful, matching
/// the web serializer (bold/italic only when true, fractions only when set).
nonisolated struct TextOverlayItem: Codable, Sendable, Equatable, Identifiable {
    var fontOverride: String?
    var decor: TextDecor?
    var sharedStyleID: String?
    var uid = UUID()
    var stat: StrikeStatPayload?
    var text: String = ""
    var startTime: Double = 0
    var endTime: Double = 3
    var fontsize: Int = 42
    var fontcolor: String = "white"
    var fontfamily: String?
    var boxOpacity: Double = 0.5
    var bold: Bool = false
    var italic: Bool = false
    var underline: Bool?
    var strikethrough: Bool?

    var resolvedUnderline: Bool { underline ?? false }
    var resolvedStrikethrough: Bool { strikethrough ?? false }
    var bgcolor: String?
    var xFrac: Double?
    var yFrac: Double?
    var wFrac: Double?
    var hFrac: Double?
    var position: String = "bottom"     // used when fractions are absent
    var transIn: String = "fade"
    var transOut: String = "fade"
    // Style flair (all default to the legacy flat look when absent).
    var strokeColor: String?            // outline color; nil = no outline
    var strokeWidthEm: Double = 0       // outline width as a fraction of font size
    var shadowOpacity: Double = 0       // drop shadow strength, 0 = none
    var highlightColor: String?         // color for *starred* words in `text`
    /// Most words on one line before the text wraps, on top of the pixel
    /// width; nil = the default, 0 = width only. Captions have "Words per
    /// page"; this is the overlay equivalent.
    var wordsPerLine: Int?
    static let defaultWordsPerLine = 6
    var resolvedWordsPerLine: Int? {
        let value = wordsPerLine ?? Self.defaultWordsPerLine
        return value <= 0 ? nil : min(12, max(1, value))
    }
    // Pro compositions ("hero" = kicker bar + gradient headline,
    // "tag" = skewed chip); nil = plain line rendering.
    var design: String?
    var tagStyle: TagStyle?
    var kicker: String?                 // small label above a hero headline
    var accentColor: String?            // bar/stripe color for hero/tag
    /// Overlay-template flag: the AI Wizard may replace this text with its
    /// own copy. Meaningless on timeline overlays.
    var isDynamic: Bool = false
    /// Template-only: what a replaceable text should say, for the model
    /// that writes it ("a 3–7 word all-caps hook…"). Nil leaves the example
    /// text as the only guide.
    var hint: String?
    /// Whole-element opacity (text, outline, shadow, and box together);
    /// boxOpacity stays the background box's own alpha.
    var opacity: Double = 1
    /// Background box corner radius in video pixels; nil = legacy 4px.
    var boxRadius: Double?
    /// Template-only: ignore endTime and last as long as the whole overlay
    /// is visible (resolved to a concrete endTime when applied).
    var unbounded: Bool = false
    /// Horizontal alignment inside the box: "left", "center" or "right".
    /// Text that overflows the box grows it toward the opposite side.
    var alignment: String = "center"
    /// Never moved clear of platform chrome (set when an exact-placement block expands).
    var keepsPlacement: Bool = false
    /// The box was sized by hand (Express resize): text that overflows wraps
    /// at the box width instead of widening the box. nil = false.
    var lockedWidth: Bool?
    /// Where an evidence-linked story card's copy came from (outcome and
    /// research records). Nil for every other overlay.
    var provenance: StoryProvenance?
    /// A Wizard animation the transitions cannot express: "word_reveal"
    /// (`WordRevealSchedule`). Set only on Wizard documents; nil renders by
    /// `transIn`/`transOut` as before.
    var animation: String?

    var duration: Double { max(0, endTime - startTime) }
    var resolvedLockedWidth: Bool { lockedWidth ?? false }

    static let alignmentChoices = ["left", "center", "right"]
    static let transitionChoices = ["fade", "slide_left", "slide_right", "slide_up", "slide_down", "pop", "cut"]

    enum CodingKeys: String, CodingKey {
        case fontOverride = "font_override"
        case decor = "decor"
        case sharedStyleID = "shared_style_id"
        case stat
        case text, fontsize, fontcolor, fontfamily, bold, italic, underline, strikethrough, bgcolor, position
        case startTime = "start_time"
        case endTime = "end_time"
        case boxOpacity = "box_opacity"
        case xFrac = "x_frac"
        case yFrac = "y_frac"
        case wFrac = "w_frac"
        case hFrac = "h_frac"
        case transIn = "trans_in"
        case transOut = "trans_out"
        case strokeColor = "stroke_color"
        case strokeWidthEm = "stroke_width_em"
        case shadowOpacity = "shadow_opacity"
        case highlightColor = "highlight_color"
        case wordsPerLine = "words_per_line"
        case tagStyle = "tag_style"
        case design, kicker
        case accentColor = "accent_color"
        case isDynamic = "dynamic"
        case opacity, unbounded, alignment
        case keepsPlacement = "keeps_placement"
        case boxRadius = "box_radius"
        case lockedWidth = "locked_width"
        case provenance
        case animation
        case hint
    }

    init(text: String = "", startTime: Double = 0, endTime: Double = 3) {
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fontOverride = try container.decodeIfPresent(String.self, forKey: .fontOverride)
        decor = try container.decodeIfPresent(TextDecor.self, forKey: .decor)
        sharedStyleID = try container.decodeIfPresent(String.self, forKey: .sharedStyleID)
        stat = try container.decodeIfPresent(StrikeStatPayload.self, forKey: .stat)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        startTime = try container.decodeIfPresent(Double.self, forKey: .startTime) ?? 0
        endTime = try container.decodeIfPresent(Double.self, forKey: .endTime) ?? 3
        fontsize = try container.decodeIfPresent(Int.self, forKey: .fontsize) ?? 42
        fontcolor = try container.decodeIfPresent(String.self, forKey: .fontcolor) ?? "white"
        fontfamily = try container.decodeIfPresent(String.self, forKey: .fontfamily)
        boxOpacity = try container.decodeIfPresent(Double.self, forKey: .boxOpacity) ?? 0.5
        bold = try container.decodeIfPresent(Bool.self, forKey: .bold) ?? false
        italic = try container.decodeIfPresent(Bool.self, forKey: .italic) ?? false
        underline = try container.decodeIfPresent(Bool.self, forKey: .underline)
        strikethrough = try container.decodeIfPresent(Bool.self, forKey: .strikethrough)
        bgcolor = try container.decodeIfPresent(String.self, forKey: .bgcolor)
        xFrac = try container.decodeIfPresent(Double.self, forKey: .xFrac)
        yFrac = try container.decodeIfPresent(Double.self, forKey: .yFrac)
        wFrac = try container.decodeIfPresent(Double.self, forKey: .wFrac)
        hFrac = try container.decodeIfPresent(Double.self, forKey: .hFrac)
        position = try container.decodeIfPresent(String.self, forKey: .position) ?? "bottom"
        transIn = try container.decodeIfPresent(String.self, forKey: .transIn) ?? "fade"
        transOut = try container.decodeIfPresent(String.self, forKey: .transOut) ?? "fade"
        strokeColor = try container.decodeIfPresent(String.self, forKey: .strokeColor)
        strokeWidthEm = try container.decodeIfPresent(Double.self, forKey: .strokeWidthEm) ?? 0
        shadowOpacity = try container.decodeIfPresent(Double.self, forKey: .shadowOpacity) ?? 0
        highlightColor = try container.decodeIfPresent(String.self, forKey: .highlightColor)
        wordsPerLine = try container.decodeIfPresent(Int.self, forKey: .wordsPerLine)
        design = try container.decodeIfPresent(String.self, forKey: .design)
        tagStyle = try container.decodeIfPresent(TagStyle.self, forKey: .tagStyle)
        kicker = try container.decodeIfPresent(String.self, forKey: .kicker)
        accentColor = try container.decodeIfPresent(String.self, forKey: .accentColor)
        isDynamic = try container.decodeIfPresent(Bool.self, forKey: .isDynamic) ?? false
        opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        boxRadius = try container.decodeIfPresent(Double.self, forKey: .boxRadius)
        unbounded = try container.decodeIfPresent(Bool.self, forKey: .unbounded) ?? false
        alignment = try container.decodeIfPresent(String.self, forKey: .alignment) ?? "center"
        keepsPlacement = try container.decodeIfPresent(Bool.self, forKey: .keepsPlacement) ?? false
        lockedWidth = try container.decodeIfPresent(Bool.self, forKey: .lockedWidth)
        provenance = try container.decodeIfPresent(StoryProvenance.self, forKey: .provenance)
        animation = try container.decodeIfPresent(String.self, forKey: .animation)
        hint = try container.decodeIfPresent(String.self, forKey: .hint)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(animation, forKey: .animation)
        try container.encodeIfPresent(hint, forKey: .hint)
        try container.encodeIfPresent(fontOverride, forKey: .fontOverride)
        try container.encodeIfPresent(decor, forKey: .decor)
        try container.encodeIfPresent(sharedStyleID, forKey: .sharedStyleID)
        try container.encodeIfPresent(stat, forKey: .stat)
        try container.encode(text, forKey: .text)
        try container.encode(startTime, forKey: .startTime)
        try container.encode(endTime, forKey: .endTime)
        try container.encode(fontsize, forKey: .fontsize)
        try container.encode(fontcolor, forKey: .fontcolor)
        try container.encode(boxOpacity, forKey: .boxOpacity)
        try container.encodeIfPresent(wordsPerLine, forKey: .wordsPerLine)
        try container.encode(transIn, forKey: .transIn)
        try container.encode(transOut, forKey: .transOut)
        try container.encode(position, forKey: .position)
        if let fontfamily { try container.encode(fontfamily, forKey: .fontfamily) }
        if let xFrac, let yFrac {
            try container.encode(xFrac, forKey: .xFrac)
            try container.encode(yFrac, forKey: .yFrac)
        }
        if let wFrac, let hFrac, wFrac > 0, hFrac > 0 {
            try container.encode(wFrac, forKey: .wFrac)
            try container.encode(hFrac, forKey: .hFrac)
        }
        if bold { try container.encode(true, forKey: .bold) }
        if italic { try container.encode(true, forKey: .italic) }
        if resolvedUnderline { try container.encode(true, forKey: .underline) }
        if resolvedStrikethrough { try container.encode(true, forKey: .strikethrough) }
        if let bgcolor { try container.encode(bgcolor, forKey: .bgcolor) }
        if let strokeColor, strokeWidthEm > 0 {
            try container.encode(strokeColor, forKey: .strokeColor)
            try container.encode(strokeWidthEm, forKey: .strokeWidthEm)
        }
        if shadowOpacity > 0 { try container.encode(shadowOpacity, forKey: .shadowOpacity) }
        if let highlightColor { try container.encode(highlightColor, forKey: .highlightColor) }
        try container.encodeIfPresent(tagStyle, forKey: .tagStyle)
        if let design { try container.encode(design, forKey: .design) }
        if let kicker { try container.encode(kicker, forKey: .kicker) }
        if let accentColor { try container.encode(accentColor, forKey: .accentColor) }
        if isDynamic { try container.encode(true, forKey: .isDynamic) }
        if opacity < 1 { try container.encode(opacity, forKey: .opacity) }
        if let boxRadius { try container.encode(boxRadius, forKey: .boxRadius) }
        if unbounded { try container.encode(true, forKey: .unbounded) }
        if alignment != "center" { try container.encode(alignment, forKey: .alignment) }
        if keepsPlacement { try container.encode(true, forKey: .keepsPlacement) }
        if resolvedLockedWidth { try container.encode(true, forKey: .lockedWidth) }
        try container.encodeIfPresent(provenance, forKey: .provenance)
    }

    static func == (lhs: TextOverlayItem, rhs: TextOverlayItem) -> Bool {
        lhs.fontOverride == rhs.fontOverride && lhs.decor == rhs.decor && lhs.sharedStyleID == rhs.sharedStyleID && lhs.stat == rhs.stat && lhs.uid == rhs.uid && lhs.text == rhs.text && lhs.startTime == rhs.startTime
            && lhs.endTime == rhs.endTime && lhs.fontsize == rhs.fontsize
            && lhs.fontcolor == rhs.fontcolor && lhs.fontfamily == rhs.fontfamily
            && lhs.boxOpacity == rhs.boxOpacity && lhs.bold == rhs.bold && lhs.italic == rhs.italic
            && lhs.resolvedUnderline == rhs.resolvedUnderline && lhs.resolvedStrikethrough == rhs.resolvedStrikethrough
            && lhs.bgcolor == rhs.bgcolor && lhs.xFrac == rhs.xFrac && lhs.yFrac == rhs.yFrac
            && lhs.wFrac == rhs.wFrac && lhs.hFrac == rhs.hFrac && lhs.position == rhs.position
            && lhs.transIn == rhs.transIn && lhs.transOut == rhs.transOut
            && lhs.strokeColor == rhs.strokeColor && lhs.strokeWidthEm == rhs.strokeWidthEm
            && lhs.shadowOpacity == rhs.shadowOpacity && lhs.highlightColor == rhs.highlightColor
            && lhs.tagStyle == rhs.tagStyle
            && lhs.design == rhs.design && lhs.kicker == rhs.kicker
            && lhs.accentColor == rhs.accentColor && lhs.isDynamic == rhs.isDynamic
            && lhs.opacity == rhs.opacity && lhs.boxRadius == rhs.boxRadius
            && lhs.unbounded == rhs.unbounded && lhs.alignment == rhs.alignment
            && lhs.keepsPlacement == rhs.keepsPlacement
            && lhs.resolvedLockedWidth == rhs.resolvedLockedWidth
            // Resolved so nil and the default compare equal, as they render.
            && lhs.resolvedWordsPerLine == rhs.resolvedWordsPerLine
            && lhs.provenance == rhs.provenance
            && lhs.hint == rhs.hint
    }

    var id: UUID { uid }
}

/// Where a clip or card of an evidence-linked fight story came from, so the
/// Builder can trace every claim back to its transcript range, fight
/// events, or research record (docs/Fight-Story-Plan.md).
nonisolated struct StoryProvenance: Codable, Sendable, Equatable, Hashable {
    enum Kind: String, Codable, Sendable, Hashable {
        case transcript, fightAction, outcome, research
    }

    var kind: Kind
    var videoID: Int64?
    var sourceStart: Double?
    var sourceEnd: Double?
    var transcriptPickID: Int64?
    var fightPickID: Int64?
    var eventIDs: [Int64]?
    var researchVideoID: Int64?
    var label: String?

    enum CodingKeys: String, CodingKey {
        case kind
        case videoID = "video_id"
        case sourceStart = "source_start"
        case sourceEnd = "source_end"
        case transcriptPickID = "transcript_pick_id"
        case fightPickID = "fight_pick_id"
        case eventIDs = "event_ids"
        case researchVideoID = "research_video_id"
        case label
    }

    init(kind: Kind, videoID: Int64? = nil, sourceStart: Double? = nil, sourceEnd: Double? = nil,
         transcriptPickID: Int64? = nil, fightPickID: Int64? = nil, eventIDs: [Int64]? = nil,
         researchVideoID: Int64? = nil, label: String? = nil) {
        self.kind = kind
        self.videoID = videoID
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.transcriptPickID = transcriptPickID
        self.fightPickID = fightPickID
        self.eventIDs = eventIDs
        self.researchVideoID = researchVideoID
        self.label = label
    }
}

/// Free-mode crop: one source rectangle mapped to one destination rectangle
/// on the 1080x1920 canvas, composited in z order.
nonisolated struct FreeCrop: Codable, Sendable, Equatable {
    var src: FreeCropRect
    var dst: FreeCropRect
    var z: Int = 0
}

/// A known face center expressed as fractions of the full source frame.
nonisolated struct AreaFocus: Codable, Sendable, Hashable {
    var x: Double
    var y: Double
}

nonisolated struct FreeCropRect: Codable, Sendable, Hashable {
    var xFrac: Double = 0
    var yFrac: Double = 0
    var wFrac: Double = 1
    var hFrac: Double = 1

    enum CodingKeys: String, CodingKey {
        case xFrac = "x_frac"
        case yFrac = "y_frac"
        case wFrac = "w_frac"
        case hFrac = "h_frac"
    }
}

/// A full-frame brand PNG (the logo watermark or the result headline) the
/// Wizard draws over every footage clip, never over bumpers or its own
/// title/outro cards. The file lives with the Wizard's retained cards.
nonisolated struct BrandLayerItem: Codable, Sendable, Equatable {
    var path: String
    /// "watermark" or "headline".
    var kind: String

    static let watermark = "watermark"
    static let headline = "headline"
}
