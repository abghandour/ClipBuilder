import CoreGraphics
import Foundation
import ImageIO

/// "Avoid overlaps": how far the overlay design has to move, as one piece,
/// to clear the text that is on screen at the same time. Pixels, y down.
nonisolated enum OverlayAvoidance {
    /// Something drawn at `rect` from `start` until `end` seconds.
    struct Box: Sendable, Equatable {
        var rect: CGRect
        var start: Double
        var end: Double

        func isUp(with other: Box) -> Bool { start < other.end - 0.001 && other.start < end - 0.001 }
    }

    enum Result: Sendable, Equatable {
        /// Nothing overlaps where it is.
        case clear
        /// Move down by this much; negative is up.
        case move(CGFloat)
        /// It overlaps, and there is nowhere inside the frame to go.
        case blocked
    }

    /// `brand` (logo, watermark) never makes the design move, but it is not
    /// moved onto it when there is another place.
    static func resolve(design: [Box], obstacles: [Box], brand: [Box] = [], frame: CGRect) -> Result {
        let touching = design.contains { item in
            obstacles.contains { item.isUp(with: $0) && !item.rect.intersection($0.rect).isEmpty }
        }
        guard touching else { return .clear }
        if let dy = shift(design: design, obstacles: obstacles + brand, frame: frame)
            ?? shift(design: design, obstacles: obstacles, frame: frame) { return .move(dy) }
        return .blocked
    }

    /// The shortest free move inside `frame`; up wins a tie.
    private static func shift(design: [Box], obstacles: [Box], frame: CGRect) -> CGFloat? {
        let bounds = design.reduce(CGRect.null) { $0.union($1.rect) }
        // A design already past the frame's edge may stay there, not go further.
        let lowest = min(0, frame.minY - bounds.minY), highest = max(0, frame.maxY - bounds.maxY)
        let gap = frame.height * 0.015
        var taken: [(from: CGFloat, to: CGFloat)] = []
        for item in design {
            for other in obstacles where item.isUp(with: other) {
                guard item.rect.minX < other.rect.maxX, other.rect.minX < item.rect.maxX else { continue }
                taken.append((from: other.rect.minY - gap - item.rect.maxY, to: other.rect.maxY + gap - item.rect.minY))
            }
        }
        var best: CGFloat?
        for edges in taken {
            for dy: CGFloat in [edges.from.rounded(.down), edges.to.rounded(.up)] {
                guard dy >= lowest, dy <= highest else { continue }
                let free = taken.allSatisfy { dy <= $0.from || dy >= $0.to }
                guard free else { continue }
                if let current = best {
                    let shorter = abs(dy) < abs(current) || (abs(dy) == abs(current) && dy < current)
                    if !shorter { continue }
                }
                best = dy
            }
        }
        return best
    }
}

/// Measures what is really drawn: the visible pixels of each rendered
/// picture, not its box (a left-aligned name fills half of its box, and a
/// caption's picture carries room for its glow).
nonisolated struct OverlayMeasure: Sendable {
    var width: Int
    var height: Int
    var textStyles: [NamedTextStyle]
    var scratch: URL

    /// Where the design may go: the platforms' safe area, else just inside the edges.
    func frame(safeArea: PlatformSafeArea?) -> CGRect {
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        guard let rect = safeArea?.rect else { return canvas.insetBy(dx: 0, dy: CGFloat(height) * 0.03) }
        return CGRect(x: rect.minX * canvas.width, y: rect.minY * canvas.height,
                      width: rect.width * canvas.width, height: rect.height * canvas.height)
    }

    func boxes(of blocks: [OverlayBlockItem], within window: ClosedRange<Double>) -> [OverlayAvoidance.Box] {
        var document = TimelineDocument()
        document.overlayBlocks = blocks
        return boxes(of: document, within: window)
    }

    /// Every text and image of the document that shows inside the window. A
    /// picture over most of the frame is a backdrop, not something to clear.
    func boxes(of document: TimelineDocument, within window: ClosedRange<Double>) -> [OverlayAvoidance.Box] {
        let document = document.expandingOverlayBlocks()
        let texts = TextOverlayRenderer(videoWidth: width, videoHeight: height, textStyles: textStyles)
        let images = ImageOverlayRenderer(videoWidth: width, videoHeight: height)
        func box(_ png: URL?, _ start: Double, _ end: Double) -> OverlayAvoidance.Box? {
            guard let png, let ink = Self.ink(of: png), ink.height < CGFloat(height) * 0.6 else { return nil }
            return .init(rect: ink, start: start, end: end)
        }
        func shows(_ start: Double, _ end: Double) -> Bool { start < window.upperBound && end > window.lowerBound }
        return document.imageOverlays.filter { shows($0.startTime, $0.endTime) }
            .compactMap { box(try? images.render($0, to: scratch), $0.startTime, $0.endTime) }
            + document.textOverlays.filter { shows($0.startTime, $0.endTime) }
            .compactMap { box(try? texts.render($0, to: scratch), $0.startTime, $0.endTime) }
    }

    /// A full-frame picture that is up for the whole window.
    func box(of png: URL, window: ClosedRange<Double>) -> OverlayAvoidance.Box? {
        Self.ink(of: png).map { .init(rect: $0, start: window.lowerBound, end: window.upperBound) }
    }

    /// Captions as they are drawn, each state for as long as it is up.
    @concurrent
    func boxes(of captions: [CaptionOverlayPlan.Overlay], renderers: CaptionRendererSet,
               within window: ClosedRange<Double>) async -> [OverlayAvoidance.Box] {
        let cache = CaptionPNGCache(renderers: renderers, directory: scratch)
        var inks: [URL: CGRect?] = [:]
        var boxes: [OverlayAvoidance.Box] = []
        for caption in captions where caption.start < window.upperBound && caption.end > window.lowerBound {
            if Task.isCancelled { return boxes }
            // At rest: a state fading or sliding in ends up here.
            var raster = caption.raster
            raster.frame = CaptionAnimation.Frame()
            raster.frame.visibleWords = caption.raster.frame.visibleWords
            guard let rendered = try? await cache.rendered(raster) else { continue }
            let measured = inks[rendered.pngURL] ?? Self.ink(of: rendered.pngURL)
            inks[rendered.pngURL] = measured
            guard let ink = measured else { continue }
            let origin = cache.renderer(styleID: raster.styleID).position(for: rendered, positionOverride: caption.position)
            boxes.append(.init(rect: ink.offsetBy(dx: CGFloat(origin.x), dy: CGFloat(origin.y)),
                               start: caption.start, end: caption.end))
        }
        return boxes
    }

    /// The bounds of a picture's solid pixels; soft shadows and glows do not
    /// count. nil when it is empty or unreadable.
    static func ink(of png: URL) -> CGRect? {
        guard let source = CGImageSourceCreateWithURL(png as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let step = 3
        let w = max(1, image.width / step), h = max(1, image.height / step)
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = context.data else { return nil }
        let alpha = data.bindMemory(to: UInt8.self, capacity: w * h)
        var peak: UInt8 = 0
        for index in 0..<(w * h) { peak = max(peak, alpha[index]) }
        guard peak > 8 else { return nil }
        let solid = UInt8(Double(peak) * 0.45)
        var left = w, right = -1, top = h, bottom = -1
        for y in 0..<h {
            for x in 0..<w where alpha[y * w + x] > solid {
                left = min(left, x); right = max(right, x)
                top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left, bottom >= top else { return nil }
        let sx = CGFloat(image.width) / CGFloat(w), sy = CGFloat(image.height) / CGFloat(h)
        return CGRect(x: CGFloat(left) * sx, y: CGFloat(top) * sy,
                      width: CGFloat(right - left + 1) * sx, height: CGFloat(bottom - top + 1) * sy)
    }
}

/// The same answer for the rough cut sheet's still, before anything renders.
nonisolated enum OverlayAvoidancePreview {
    /// How far the overlay moves down, as a fraction of the height.
    @concurrent
    static func shift(options: WizardOptions, profile: BrandProfile, reel: [WizardPreviewClip],
                      database: Database) async -> Double {
        await RenderContext.$settings.withValue(options.renderSettings) {
            await measured(options: options, profile: profile, reel: reel, database: database)
        }
    }

    @concurrent
    private static func measured(options: WizardOptions, profile: BrandProfile, reel: [WizardPreviewClip],
                                 database: Database) async -> Double {
        var cursor = 0.0
        let cuts = reel.map { clip in
            let start = clip.outputStart ?? cursor
            let duration = clip.outputDuration ?? clip.duration
            cursor = start + duration
            return (clip: clip, start: start, duration: duration)
        }
        guard let block = WizardFixedOverlay.block(options: options, templates: OverlayTemplateStore.list(),
                                                   totalDuration: cursor) else { return 0 }
        let window = block.startTime...max(block.startTime, block.endTime)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("overlay-avoidance-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)) != nil else { return 0 }
        defer { try? FileManager.default.removeItem(at: scratch) }
        let settings = options.renderSettings
        let measure = OverlayMeasure(width: settings.width, height: settings.height,
                                     textStyles: profile.textStyles ?? [], scratch: scratch)
        let design = measure.boxes(of: [block], within: window)
        guard !design.isEmpty else { return 0 }

        var obstacles: [OverlayAvoidance.Box] = []
        if options.addCaptions {
            let style = profile.renderCaptionStyle(id: options.captionStyleID)
            let base = CaptionRenderer(videoWidth: settings.width, videoHeight: settings.height,
                style: style, safeArea: options.resolvedSafeArea, safeAreaOnly: options.safeAreaOnly == true)
            let run = options.captionPositionOverride ?? "auto"
            for cut in cuts where cut.start < window.upperBound && cut.start + cut.duration > window.lowerBound {
                guard !Task.isCancelled, cut.duration > 0, cut.clip.duration > 0 else { continue }
                let video = cut.clip.scene.videoID
                // The captions the preview draws (the original's spoken
                // language, never a dub's), so the overlay avoids those.
                let segments = (try? await database.transcriptSegments(videoID: video, start: cut.clip.start, end: cut.clip.end,
                                                                       language: options.previewCaptionLanguage)) ?? []
                let evidence = await CaptionSpeakerEvidence.load(database: database, videoID: video)
                let ordinals = CaptionSpeakerOrder.ordinals(turns: evidence.turns, rows: evidence.rows, roster: evidence.rosterKeys)
                // Each speaker's style as the render draws it: the run's own by speaking order first.
                let renderers = CaptionRendererSet(base: base, speakerStyles: profile.speakerCaptionStyles(
                    runStyleID: options.captionStyleID,
                    overrides: CaptionSpeakerOrder.styles(slots: options.speakerCaptionStyles, ordinals: ordinals)))
                let pages = CaptionOverlayPlan.pages(segments: segments, renderers: renderers, sourceStart: cut.clip.start,
                    speed: cut.clip.duration / cut.duration, duration: cut.duration, position: run,
                    language: options.previewCaptionLanguage ?? "", speakerTurns: evidence.turns, speakerRows: evidence.rows,
                    speakerPositions: { person in
                        CaptionSpeakerOrder.position(forPerson: person, ordinals: ordinals,
                                                     positions: options.speakerCaptionPositions, runPosition: run)
                    })
                // The render plans phrase-layout pages around exact-placement
                // overlays; measure the places it will really draw.
                let bands = CaptionPhraseLayout.bands(of: [block].filter(\.exactPlacement)).map { $0.shifted(by: -cut.start) }
                let planned = (try? CaptionOverlayPlan.plan(pages: pages, style: style, styles: renderers.styles,
                                                            bands: bands))?.overlays ?? []
                obstacles += await measure.boxes(of: planned.map { overlay in
                    var overlay = overlay
                    overlay.start += cut.start
                    overlay.end += cut.start
                    return overlay
                }, renderers: renderers, within: window)
            }
        }
        guard !Task.isCancelled else { return 0 }
        var brand: [OverlayAvoidance.Box] = []
        if let watermark = WizardFixedOverlay.watermarkBlock(options: options, templates: OverlayTemplateStore.list(),
                                                             totalDuration: cursor) {
            brand = measure.boxes(of: [watermark], within: window)
        } else if options.includeWatermark, options.watermarkOverlayTemplate?.isEmpty != false, let logo = profile.logoURL,
                  let png = BrandRenderer.watermark(logoURL: logo, to: scratch, position: options.watermarkPosition) {
            brand = [measure.box(of: png, window: window)].compactMap { $0 }
        }
        guard case .move(let dy) = OverlayAvoidance.resolve(design: design, obstacles: obstacles, brand: brand,
            frame: measure.frame(safeArea: options.resolvedSafeArea)) else { return 0 }
        return Double(dy) / Double(settings.height)
    }
}
