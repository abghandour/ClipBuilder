import AVFoundation
import CoreGraphics
import Vision

/// The faces in a rendered picture over time, for text to keep clear of
/// (docs/Text-Avoidance-Plan.md). Sampled from the picture before any text
/// is burned in, so crop, reframing and B-roll are already applied. Each
/// face is padded to the whole head (hair above, chin below) and held for
/// the time around its sample.
nonisolated enum FaceTrackSampler {
    /// Samples a second.
    static let rate = 4.0

    @concurrent
    static func faces(in url: URL, duration: Double, rate: Double = rate) async -> [TextAvoidance.Obstacle] {
        guard let size = await displaySize(of: url), duration > 0 else { return [] }
        let step = 1 / rate
        let found = await detect(in: url, from: 0, to: duration, rate: rate)
        let result = found.flatMap { sample in
            sample.rects.map { face in
                TextAvoidance.Obstacle(rect: head(fraction: face, in: size),
                                       start: max(0, sample.t - step / 2), end: min(duration, sample.t + step / 2))
            }
        }
        return joined(result, step: step)
    }

    /// The displayed size of a video's picture.
    static func displaySize(of url: URL) async -> CGSize? {
        guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let natural = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else { return nil }
        let shown = natural.applying(transform)
        let size = CGSize(width: abs(shown.width), height: abs(shown.height))
        return size.width > 0 && size.height > 0 ? size : nil
    }

    /// Faces in `url` between two times, `rate` samples a second, as
    /// fractions of the displayed frame with y down, unpadded.
    @concurrent
    static func detect(in url: URL, from start: Double, to end: Double, rate: Double = rate) async -> [SourceFaceTrack.Sample] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // Faces need little detail: a small picture is decoded much faster.
        generator.maximumSize = CGSize(width: 480, height: 480)
        let tolerance = CMTime(seconds: 0.5 / rate, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let step = 1 / rate
        // On a whole grid of the source clock, so stretches measured apart line up.
        let first = (start / step).rounded(.down) * step + step / 2
        let times = stride(from: first, to: end, by: step).filter { $0 >= start - step / 2 }
            .map { CMTime(seconds: $0, preferredTimescale: 600) }
        var result: [SourceFaceTrack.Sample] = []
        for await image in generator.images(for: times) {
            if Task.isCancelled { break }
            guard let picture = try? image.image else { continue }
            let request = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cgImage: picture, options: [:]).perform([request])
            let faces = (request.results ?? []).filter { $0.confidence > 0.5 }.map { face -> [Double] in
                let box = face.boundingBox
                let values: [Double] = [Double(box.minX), Double(1 - box.maxY), Double(box.width), Double(box.height)]
                return values.map { ($0 * 10_000).rounded() / 10_000 }
            }
            result.append(.init(t: image.requestedTime.seconds, f: faces))
        }
        return result.sorted { $0.t < $1.t }
    }

    /// A face as fractions of the frame (y down) as the head it belongs to,
    /// in pixels of `size`: a little above the brows, the chin and a margin
    /// below and aside. Text may cover hair.
    static func head(fraction face: CGRect, in size: CGSize) -> CGRect {
        let padded = padded(face)
        return CGRect(x: padded.minX * size.width, y: padded.minY * size.height,
                      width: padded.width * size.width, height: padded.height * size.height).integral
    }

    /// A face box grown to the head it belongs to, in the same units.
    static func padded(_ face: CGRect) -> CGRect {
        CGRect(x: face.minX - face.width * 0.1, y: face.minY - face.height * 0.12,
               width: face.width * 1.2, height: face.height * 1.27)
    }

    /// A face's normalized Vision box (y up) as the head it belongs to, in pixels with y down.
    static func head(_ box: CGRect, in size: CGSize) -> CGRect {
        head(fraction: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height), in: size)
    }

    /// The same face in back-to-back samples becomes one obstacle.
    static func joined(_ faces: [TextAvoidance.Obstacle], step: Double) -> [TextAvoidance.Obstacle] {
        var result: [TextAvoidance.Obstacle] = []
        for face in faces.sorted(by: { $0.start < $1.start }) {
            // Joined only while the head stays put: a moving head starts a new one, so no box grows over the frame.
            if let index = result.lastIndex(where: {
                abs($0.end - face.start) < step * 0.25 && overlap($0.rect, face.rect) > 0.8
                    && area($0.rect.union(face.rect)) <= area(face.rect) * 1.3
            }) {
                result[index].end = face.end
                result[index].rect = result[index].rect.union(face.rect)
            } else {
                result.append(face)
            }
        }
        return result
    }

    private static func area(_ rect: CGRect) -> CGFloat { rect.width * rect.height }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let shared = a.intersection(b)
        guard !shared.isNull else { return 0 }
        let smaller = min(a.width * a.height, b.width * b.height)
        return smaller > 0 ? Double(shared.width * shared.height / smaller) : 0
    }
}
