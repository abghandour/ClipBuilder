import CoreGraphics
import Foundation

/// Where each picture of a render lands on the canvas over time, as the
/// compositor draws it (docs/Text-Avoidance-Plan.md): one piece per drawn
/// picture per segment. Used to bring faces measured on a source video, or
/// on a framed picture file, onto the output without rendering it first.
nonisolated enum PictureGeometry {
    /// How a picture's fractions (top-left origin) become canvas pixels.
    enum Map: Sendable, Equatable {
        /// `source` (fractions of the picture) is drawn into `destination`
        /// (canvas pixels), stretched to fill it.
        case fixed(source: CGRect, destination: CGRect)
        /// A camera path: at picture time `start + k.t` the window is k's
        /// rect, drawn into `destination`.
        case path(keys: [CameraPathKeyframe], start: Double, destination: CGRect)

        /// The window and its destination at picture time `time`.
        func at(_ time: Double) -> (source: CGRect, destination: CGRect)? {
            switch self {
            case .fixed(let source, let destination):
                return (source, destination)
            case .path(let keys, let start, let destination):
                guard let key = CenterStageService.interpolated(keys, at: time - start) else { return nil }
                return (CGRect(x: key.x, y: key.y, width: key.w, height: key.h), destination)
            }
        }
    }

    /// One picture drawn over a stretch of the render's timeline.
    struct Piece: Sendable, Equatable {
        var start: Double
        var end: Double
        /// The file read: an original video, or a framed picture whose frame is the canvas.
        var path: String
        /// The original video's row, when `path` is one: its faces are saved.
        var videoID: Int64?
        /// Picture time at `start`, and picture seconds per timeline second.
        var pictureStart: Double
        var speed: Double = 1
        /// A held frame: the picture time shown for the whole piece.
        var holdAt: Double?
        var map: Map
        /// Where on the canvas the picture shows.
        var visible: CGRect
        /// Draw order within the segment: higher covers lower.
        var order: Int = 0

        /// The picture times this piece reads.
        var pictureRange: ClosedRange<Double> {
            if let holdAt { return holdAt...holdAt }
            let end = pictureStart + (self.end - start) * speed
            return pictureStart...max(pictureStart, end)
        }
    }

    /// The pieces, and whether every drawn picture is described.
    struct Plan: Sendable, Equatable {
        var pieces: [Piece] = []
        /// False when some picture is drawn in a way not described here:
        /// faces must then be found on the rendered picture.
        var complete = true
        var unsupported: [String] = []
    }

    /// A rect of fractions of the picture, through `source` → `destination`.
    static func mapped(_ rect: CGRect, source: CGRect, destination: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return .null }
        let sx = destination.width / source.width, sy = destination.height / source.height
        return CGRect(x: destination.minX + (rect.minX - source.minX) * sx,
                      y: destination.minY + (rect.minY - source.minY) * sy,
                      width: rect.width * sx, height: rect.height * sy)
    }

    /// The window `source` (fractions of a picture of `size` pixels) scaled
    /// without distortion to cover (or fit inside) `box`, centred: the
    /// destination rect its full extent lands on.
    static func fitted(_ source: CGRect, size: CGSize, into box: CGRect, cover: Bool) -> CGRect {
        let width = source.width * size.width, height = source.height * size.height
        guard width > 0, height > 0 else { return box }
        let scale = cover ? max(box.width / width, box.height / height) : min(box.width / width, box.height / height)
        return CGRect(x: box.midX - width * scale / 2, y: box.midY - height * scale / 2,
                      width: width * scale, height: height * scale)
    }

    /// Faces on the canvas over the timeline, padded to the head. `faces`
    /// gives a piece's picture's samples (fractions, top-left) between two
    /// picture times. A face hidden under a picture drawn over it is dropped.
    static func obstacles(_ plan: Plan, step: Double,
                          faces: (Piece) -> [SourceFaceTrack.Sample]) -> [TextAvoidance.Obstacle] {
        var result: [TextAvoidance.Obstacle] = []
        for piece in plan.pieces {
            let covering = plan.pieces.filter {
                $0.order > piece.order && $0.start < piece.end && $0.end > piece.start
            }
            for sample in faces(piece) {
                // The timeline stretch this sample stands for.
                let window: ClosedRange<Double>
                if piece.holdAt != nil {
                    window = piece.start...piece.end
                } else {
                    let at = piece.start + (sample.t - piece.pictureStart) / max(0.01, piece.speed)
                    let half = step / 2 / max(0.01, piece.speed)
                    let lower = max(piece.start, at - half), upper = min(piece.end, at + half)
                    guard upper > lower else { continue }
                    window = lower...upper
                }
                guard let frame = piece.map.at(piece.holdAt ?? sample.t) else { continue }
                for face in sample.rects {
                    let head = FaceTrackSampler.padded(face)
                    let onCanvas = mapped(head, source: frame.source, destination: frame.destination)
                        .intersection(piece.visible)
                    guard !onCanvas.isNull, onCanvas.width > 1, onCanvas.height > 1 else { continue }
                    if covering.contains(where: {
                        $0.visible.contains(onCanvas) && $0.start <= window.lowerBound && $0.end >= window.upperBound
                    }) { continue }
                    result.append(.init(rect: onCanvas.integral, start: window.lowerBound, end: window.upperBound))
                }
            }
        }
        return FaceTrackSampler.joined(result, step: step)
    }
}
