import Foundation
import Synchronization

/// Shared extraction for every wizard cut. Transient burn-in and mute settings
/// never alter the editable Builder document; source clocks stay in MultitrackRenderer.
nonisolated enum ExpressPodcastRenderer {
    @concurrent
    static func extract(document: TimelineDocument, scenes: [SceneRecord], profile: BrandProfile,
                        database: Database, render: RenderEngine, camera: String,
                        overlays: [RenderEngine.ClipOverlay], look: EffectSpec?, mute: Bool,
                        clipNumber: Int, duration: Double, output: URL,
                        contentSource: URL? = nil, contentBox: RenderEngine.ContentBox? = nil,
                        cache: RenderSegmentCache = .shared,
                        strikeHighlightTracks: [String: [StrikeHighlightRules.Track]] = [:],
                        placement: ClipTextPlacement.Request? = nil,
                        emit: @escaping @Sendable (String) -> Void) async throws {
        var extraction = MultitrackRenderer.windowed(document, from: 0, to: duration)
        for index in extraction.videoTrack.indices { extraction.videoTrack[index].captions = "none" }
        extraction.textOverlays.removeAll { $0.design == "nameTag" }
        // Speech Polish runs once on the assembled reel, after music.
        extraction.renderSettings.speechPolish = nil
        let contentWindows: [String: FreeCropRect]
        if let source = contentSource, let box = contentBox {
            contentWindows = [source.path: FreeCropRect(xFrac: box.x, yFrac: box.y, wFrac: box.w, hFrac: box.h)]
        } else {
            contentWindows = [:]
        }
        // Avoid text and faces needs the picture without its text first: the
        // faces are found in it, then the text is placed and burned in.
        var placing = placement.flatMap { !$0.moving.isEmpty ? $0 : nil }
        var overlays = overlays
        if var request = placing {
            // Drawn at the document's size, as the render below is.
            let stats = try await RenderContext.$settings.withValue(document.renderSettings) {
                try await statPictures(extraction: extraction, scenes: scenes, profile: profile, database: database,
                                       duration: duration, scratch: output.deletingLastPathComponent())
            }
            if request.moving.contains(.stats) {
                // Stats move too: drawn here as burn-ins rather than in the picture.
                extraction.textOverlays.removeAll { $0.stat != nil }
                for (offset, stat) in stats.enumerated() {
                    overlays.append(stat)
                    request.roles.append(ClipTextPlacement.Role(kind: .stats, group: 1_000_000 + offset))
                }
            } else {
                request.drawn += stats.compactMap { stat in
                    OverlayMeasure.ink(of: stat.png).map {
                        TextAvoidance.Obstacle(rect: $0, start: stat.start ?? 0, end: stat.end ?? duration)
                    }
                }
            }
            // Only worth a second pass when a picture may move.
            let movable = request.roles.contains { $0.kind.map(request.moving.contains) ?? false }
            placing = overlays.isEmpty || !movable ? nil : request
        }
        let legacy = ExpressRenderTesting.twoPassExtract
        // Text placed inside the render, around the faces where the render
        // draws them; a picture it cannot describe asks for a clean render
        // and the faces are found on that instead.
        let clean = Mutex(false)
        let placer: BurnInPlacer? = placing.map { request in
            { [overlays] plan in
                guard plan.complete else {
                    emit("Clip \(clipNumber): avoid text and faces: finding faces on the rendered picture ("
                         + plan.unsupported.joined(separator: ", ") + ")")
                    clean.withLock { $0 = true }
                    return .clean
                }
                let faces = await pictureFaces(plan, database: database, log: emit)
                if ProcessInfo.processInfo.environment["CLIPBUILDER_AVOID_DEBUG"] != nil {
                    for piece in plan.pieces {
                        emit("Clip \(clipNumber): geometry \(piece.start)-\(piece.end) \(URL(fileURLWithPath: piece.path).lastPathComponent) video \(piece.videoID.map(String.init) ?? "-") picture \(piece.pictureRange) map \(piece.map) visible \(piece.visible)")
                    }
                    for face in faces.prefix(6) { emit("Clip \(clipNumber): face \(face.start)-\(face.end) \(face.rect)") }
                }
                let placed = ClipTextPlacement.placed(overlays, request: request, faces: faces, duration: duration)
                report(placed, faces: faces.count, clipNumber: clipNumber, emit: emit)
                return .burnIns(placed.overlays)
            }
        }
        try await FFmpeg.$renderLog.withValue(emit) {
            try await RenderContext.$settings.withValue(document.renderSettings) {
                let framed = try await MultitrackRenderer(render: render, segmentCache: cache).render(
                    document: extraction, scenes: scenes, profile: profile, database: database,
                    centerStageCamera: camera, preview: true, contentWindows: contentWindows,
                    strikeHighlightTracks: strikeHighlightTracks, burnIns: legacy ? [] : overlays,
                    muteSource: !legacy && mute, compositeEffect: legacy ? nil : look,
                    burnInPlacer: legacy ? nil : placer, emit: emit)
                defer { try? FileManager.default.removeItem(at: framed.url) }
                if let placing, clean.withLock({ $0 }) || legacy {
                    let faces = await FaceTrackSampler.faces(in: framed.url, duration: duration)
                    try Task.checkCancellation()
                    let placed = ClipTextPlacement.placed(overlays, request: placing, faces: faces, duration: duration)
                    report(placed, faces: faces.count, clipNumber: clipNumber, emit: emit)
                    try await render.extractClip(source: framed.url, start: 0, duration: duration,
                        overlays: placed.overlays, effect: look, mute: mute, intermediateSource: true, output: output)
                } else if legacy {
                    emit("Clip \(clipNumber): legacy extract decode/encode for look and overlays")
                    try await render.extractClip(source: framed.url, start: 0, duration: duration,
                        overlays: overlays, effect: look, mute: mute, intermediateSource: true, output: output)
                } else {
                    try FileManager.default.copyItemReplacing(at: framed.url, to: output)
                    emit("Clip \(clipNumber): extraction complete; look and \(overlays.count) overlays applied")
                }
            }
        }
    }

    private static func report(_ placed: ClipTextPlacement.Result, faces: Int, clipNumber: Int,
                               emit: @Sendable (String) -> Void) {
        emit("Clip \(clipNumber): avoid text and faces: \(faces) face spans, \(placed.moved) moved"
             + (placed.blocked > 0 ? ", \(placed.blocked) with nowhere clear to go" : ""))
        for note in placed.notes { emit("Clip \(clipNumber): avoid: \(note)") }
    }

    /// The faces of a render's pictures on its canvas: an original video's
    /// from its saved track (measured now where missing), a framed
    /// picture's found in the file itself.
    @concurrent
    static func pictureFaces(_ plan: PictureGeometry.Plan, database: Database,
                             log: @escaping @Sendable (String) -> Void) async -> [TextAvoidance.Obstacle] {
        var samples: [String: [SourceFaceTrack.Sample]] = [:]
        for (path, pieces) in Dictionary(grouping: plan.pieces, by: \.path) {
            if Task.isCancelled { return [] }
            let url = URL(fileURLWithPath: path)
            let ranges = pieces.map { piece in
                let range = piece.pictureRange
                return max(0, range.lowerBound - 0.25)...(range.upperBound + 0.25)
            }
            if let videoID = pieces.first?.videoID {
                samples[path] = await SourceFaces.track(videoID: videoID, url: url, ranges: ranges, database: database, log: log)?.samples ?? []
            } else {
                var found: [SourceFaceTrack.Sample] = []
                for range in ranges {
                    found += await FaceTrackSampler.detect(in: url, from: range.lowerBound, to: range.upperBound)
                }
                samples[path] = found
            }
        }
        return PictureGeometry.obstacles(plan, step: 1 / FaceTrackSampler.rate) { piece in
            let range = piece.pictureRange
            let all = samples[piece.path] ?? []
            guard let hold = piece.holdAt else {
                return all.filter { $0.t >= range.lowerBound - 0.13 && $0.t <= range.upperBound + 0.13 }
            }
            return all.min(by: { abs($0.t - hold) < abs($1.t - hold) }).map { [$0] } ?? []
        }
    }

    /// The strike stats the picture would draw, as full-frame burn-ins on the
    /// clip clock, placed as the renderer places them.
    private static func statPictures(extraction: TimelineDocument, scenes: [SceneRecord], profile: BrandProfile,
                                     database: Database, duration: Double, scratch: URL) async throws -> [RenderEngine.ClipOverlay] {
        let items = extraction.textOverlays.filter { $0.stat != nil }
        guard !items.isEmpty else { return [] }
        let videos = try await database.fetchVideos()
        let safeArea = PlatformSafeArea.resolve(extraction.renderSettings)
        let renderer = TextOverlayRenderer(videoWidth: RenderEngine.outputWidth, videoHeight: RenderEngine.outputHeight,
                                           safeArea: safeArea, textStyles: profile.textStyles ?? [])
        var result: [RenderEngine.ClipOverlay] = []
        for item in items.flatMap({ StrikeStatSourceBinding.mapped($0, clips: extraction.videoTrack, scenes: scenes, videos: videos) }) {
            let placed = item.keptClear(of: safeArea)
            let start = max(0, placed.startTime), end = min(duration, placed.endTime)
            guard end > start, let png = try? renderer.render(placed, to: scratch) else { continue }
            result.append(RenderEngine.ClipOverlay(png: png, x: 0, y: 0, start: start, end: end))
        }
        return result
    }
}
