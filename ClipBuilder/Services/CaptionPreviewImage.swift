import Foundation
import CoreGraphics

nonisolated struct CaptionPreviewImage: Sendable {
    static let sampleText = "Every strong moment earns victory"
    /// Seconds of speech per word in the sample line, so a longer phrase
    /// plays at a natural pace instead of being squeezed into three seconds.
    static let secondsPerWord = 0.6

    /// The line the preview speaks: the user's phrase, or the stock sample
    /// when it is blank.
    static func text(_ custom: String?) -> String {
        let trimmed = custom?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? sampleText : trimmed
    }

    /// How long the preview loop lasts for a line: at least three seconds.
    static func duration(of text: String) -> Double {
        let words = text.split(whereSeparator: \.isWhitespace).count
        return max(3, Double(words) * secondsPerWord)
    }

    let data: Data
    let size: CGSize
    var origin: CGPoint
    var start: Double = 0
    var end: Double = 3

    /// One word in each styling state the editor controls, so a change to
    /// the Text, Highlight or Emphasis group shows up on its own swatch.
    struct WordState: Sendable, Identifiable {
        enum Kind: String, CaseIterable, Sendable { case text = "Text", highlight = "Highlight", emphasis = "Emphasis", emphasis2 = "Emphasis 2" }
        var kind: Kind
        var image: CaptionPreviewImage
        var id: Kind { kind }
    }

    /// The three word states rendered with `style`: the plain word, the
    /// spoken (highlighted) word and the emphasis word.
    static func wordStates(style: CaptionStyle) throws -> [WordState] {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let renderer = CaptionRenderer(videoWidth: 1080, videoHeight: 1920, style: style, safeArea: nil)
        return try WordState.Kind.allCases.map { kind in
            try Task.checkCancellation()
            let caption = try renderer.render(text: kind.rawValue,
                                              activeIndex: kind == .highlight ? 0 : nil,
                                              emphasis: kind == .emphasis || kind == .emphasis2 ? [0] : [],
                                              alternateEmphasis: kind == .emphasis2 ? [0] : [], to: scratch)
            let image = Self(data: try Data(contentsOf: caption.pngURL),
                             size: CGSize(width: caption.width, height: caption.height), origin: .zero)
            return WordState(kind: kind, image: image)
        }
    }

    static func render(style: CaptionStyle, text: String? = nil) throws -> Self {
        let frames = try frames(style: style, text: text)
        if style.resolvedReveal == "word", style.resolvedFixedReveal {
            let sample = Self.text(text)
            let renderer = CaptionRenderer(videoWidth: 1080, videoHeight: 1920, style: style, safeArea: nil)
            let firstEnd = renderer.pages(for: TranscriptSegment(start: 0, end: duration(of: sample), text: sample)).first?.end ?? 0
            // A fixed-layout thumbnail shows the first completed page, with
            // both retained text and the newest word in their actual slots.
            if let settled = frames.last(where: { $0.start < firstEnd }) { return settled }
        }
        // Show the settled entrance, not the transparent first frame of a fade.
        return frames.first { $0.start <= 0.3 && $0.end > 0.3 } ?? frames[0]
    }

    /// Every frame of the sample's loop. A look with an entrance animation
    /// has a few dozen, and drawing them all takes most of a second, so the
    /// frame on screen at `leadTime` is drawn first and handed to `onLead`
    /// before the rest: the editor shows a change at once and the loop
    /// follows.
    static func frames(style: CaptionStyle, text custom: String? = nil,
                       leadTime: Double? = nil, onLead: (@Sendable (Self) -> Void)? = nil) throws -> [Self] {
        let sampleText = text(custom)
        let length = duration(of: sampleText)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let renderer = CaptionRenderer(videoWidth: 1080, videoHeight: 1920, style: style, safeArea: nil)
        let segment = TranscriptSegment(start: 0, end: length, text: sampleText)
        let pages = CaptionOverlayPlan.pages(segments: [segment], renderer: renderer,
            sourceStart: 0, speed: 1, duration: length, position: style.position,
            speakerTurns: [.init(videoID: 0, start: 0, end: length, cluster: 0, confidence: 1)])
        let plan = try CaptionOverlayPlan.plan(pages: pages, style: style)
        var cache: [CaptionOverlayPlan.Raster: Self] = [:]
        // A moved phrase ("Move each phrase") stands where its page was put.
        func origin(_ overlay: CaptionOverlayPlan.Overlay, size: CGSize) -> CGPoint {
            let box = CaptionRenderer.RenderedCaption(pngURL: scratch, width: Int(size.width), height: Int(size.height))
            let position = CustomPosition.isCustom(overlay.position)
                ? renderer.position(for: box, positionOverride: overlay.position) : renderer.position(for: box)
            return CGPoint(x: position.x, y: position.y)
        }
        func image(_ overlay: CaptionOverlayPlan.Overlay) throws -> Self {
            try Task.checkCancellation()
            if var hit = cache[overlay.raster] {
                hit.start = overlay.start
                hit.end = overlay.end
                hit.origin = origin(overlay, size: hit.size)
                return hit
            }
            let raster = overlay.raster
            let caption = try renderer.render(raster, to: scratch)
            let position = origin(overlay, size: CGSize(width: caption.width, height: caption.height))
            let image = Self(data: try Data(contentsOf: caption.pngURL),
                             size: CGSize(width: caption.width, height: caption.height),
                             origin: CGPoint(x: position.x, y: position.y), start: overlay.start, end: overlay.end)
            cache[raster] = image
            return image
        }
        if let leadTime, let onLead,
           let lead = plan.overlays.first(where: { $0.start <= leadTime && leadTime < $0.end }) {
            onLead(try image(lead))
        }
        return try plan.overlays.map(image)
    }
}
