import Accelerate
import CoreGraphics
import CoreML
import Foundation
import ImageIO
import Synchronization

/// The people in one still and their joints, from the two bundled models
/// (FighterBodyDetector, FighterBodyPose; see FighterBody-NOTICE.txt and
/// docs/Fighter-Tracking-Plan.md). Built for fight footage, where Apple
/// Vision's body pose loses a fighter in about half of the strike frames.
///
/// The pipeline is the one the models were trained with (OpenMMLab rtmlib):
/// the detector sees the still letterboxed into 640x640 and boxes people;
/// each box, widened by a quarter and cut to 3:4, is read by the pose model,
/// whose SimCC answer gives every COCO keypoint's place along x and y.
/// The pure steps (`keep`, `crop`, `keypoints`, `pose`) are tested.
nonisolated enum FighterPose {
    nonisolated enum Backend: String, Codable, CaseIterable, Identifiable, Sendable {
        case fighterModel = "fighter_model"
        case vision

        var id: String { rawValue }
        var label: String {
            switch self {
            case .fighterModel: "Fighter model"
            case .vision: "Built-in (Apple Vision)"
            }
        }

        /// The stored setting; nil or unknown is the fighter model.
        init(setting: String?) { self = setting.flatMap(Backend.init(rawValue:)) ?? .fighterModel }
    }

    /// One person in a still. Points are 0…1 of the frame, top-left origin.
    nonisolated struct Person: Equatable, Sendable {
        var box: CGRect
        var score: Double
        var pose: StrikeHighlightRules.Pose
        /// Mean colour of the shorts (hips to upper thigh); nil when unseen.
        var shorts: RGB?
    }

    /// A colour, each channel 0…1.
    nonisolated struct RGB: Equatable, Codable, Sendable {
        var red: Double, green: Double, blue: Double
    }

    // MARK: Settings

    private static let chosen = Mutex<Backend>(.fighterModel)

    /// What the user chose in Settings › AI. AppStore keeps it current.
    static var backend: Backend {
        get { chosen.withLock { $0 } }
        set { chosen.withLock { $0 = newValue } }
    }

    /// The backend in effect: the fighter model unless the user chose Vision
    /// or the bundled models cannot load on this Mac. Never loads them, so
    /// views and the main actor may ask.
    static var active: Backend { active(chosen: backend, loaded: loadable) }

    /// False once a load failed or when the bundle lacks the models; true
    /// before the first load, which happens off the main actor in `people`.
    static var loadable: Bool {
        // While a load holds the lock, say what the bundle says rather than wait.
        cached.withLockIfAvailable { slot in
            switch slot {
            case .success?: true
            case .failure?: false
            case nil: bundled
            }
        } ?? bundled
    }

    private static let bundled = ["FighterBodyDetector", "FighterBodyPose"].allSatisfy {
        Bundle.main.url(forResource: $0, withExtension: "mlmodelc") != nil
    }

    /// Vision whenever the fighter model is not chosen or did not load.
    static func active(chosen: Backend, loaded: Bool) -> Backend {
        chosen == .fighterModel && loaded ? .fighterModel : .vision
    }

    // MARK: Models

    struct Models: @unchecked Sendable {
        let detector: MLModel
        let pose: MLModel
    }

    private static let cached = Mutex<Result<Models, Error>?>(nil)

    /// Both compiled models, loaded once; nil when the bundle lacks them or
    /// Core ML cannot load them. The first call takes a while: never call it
    /// on the main actor.
    static func models() -> Models? {
        cached.withLock { slot in
            if slot == nil {
                slot = Result {
                    func load(_ name: String) throws -> MLModel {
                        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else {
                            throw CocoaError(.fileNoSuchFile)
                        }
                        let configuration = MLModelConfiguration()
                        configuration.computeUnits = .all
                        return try MLModel(contentsOf: url, configuration: configuration)
                    }
                    return Models(detector: try load("FighterBodyDetector"), pose: try load("FighterBodyPose"))
                }
                if case .failure(let error)? = slot {
                    ErrorLog.record("Fighter model", "Could not load: \(error.localizedDescription)")
                }
            }
            return try? slot?.get()
        }
    }

    // MARK: Constants

    static let detectorEdge = 640
    static let poseWidth = 192, poseHeight = 256
    /// The detector's score below which a box is not a person.
    static let minimumScore: Float = 0.3
    /// Boxes overlapping more than this are one person.
    static let overlap: CGFloat = 0.65
    /// Poses are read for this many people, largest first: two fighters,
    /// the referee, and one spare for a cornerman leaning in.
    static let maximumPeople = 4
    /// A joint the pose model is less sure of than this is treated as unseen.
    static let minimumJointScore: Double = 0.3
    /// Joints this close to the frame's edge are guesses at a body part
    /// outside the picture (tight close-ups), and are dropped.
    static let edgeMargin: CGFloat = 0.004
    static let simccSplit = 2.0
    static let boxPadding: CGFloat = 1.25
    static let mean: [Float] = [123.675, 116.28, 103.53]
    static let deviation: [Float] = [58.395, 57.12, 57.375]

    /// COCO keypoint order as the pose model returns it, mapped to the app's
    /// joints. Eyes and ears are not used.
    static let coco: [StrikeHighlightRules.Joint?] = [
        .nose, nil, nil, nil, nil,
        .leftShoulder, .rightShoulder, .leftElbow, .rightElbow, .leftWrist, .rightWrist,
        .leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle,
    ]

    // MARK: Reading a still

    /// Every person in a JPEG still, largest first; nil when the models are
    /// unavailable or the still cannot be read. Off the caller's actor: the
    /// models run here, and callers include the main actor.
    @concurrent
    static func people(jpeg: Data) async -> [Person]? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return await people(image)
    }

    @concurrent
    static func people(_ image: CGImage) async -> [Person]? {
        guard let models = models() else { return nil }
        guard let permit = try? await MediaWorkScheduler.current.acquire(.vision) else { return nil }
        defer { withExtendedLifetime(permit) {} }
        do {
            return try read(image, models: models)
        } catch {
            ErrorLog.record("Fighter model", error.localizedDescription)
            return nil
        }
    }

    /// The poses of a still with the backend in effect, in the shape the
    /// strike and technique rules take.
    static func poses(jpeg: Data) async -> [StrikeHighlightRules.Pose]? {
        await people(jpeg: jpeg)?.map(\.pose)
    }

    static func read(_ image: CGImage, models: Models) throws -> [Person] {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        guard width > 0, height > 0 else { return [] }
        let (input, scale) = try detectorInput(image)
        let output = try models.detector.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input": input]))
        guard let boxes = output.featureValue(for: "boxes")?.multiArrayValue,
              let scores = output.featureValue(for: "scores")?.multiArrayValue else {
            throw ScriptError.invalid("The fighter detector returned nothing.")
        }
        let candidates = detections(boxes: boxes, scores: scores, scale: scale,
                                    size: CGSize(width: width, height: height))
        let pixels = StrikeHighlightFinder.Pixels(image)
        var people: [Person] = []
        for (box, score) in keep(candidates).prefix(maximumPeople) {
            let crop = crop(box)
            let input = try poseInput(image, crop: crop)
            let answer = try models.pose.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input": input]))
            guard let x = answer.featureValue(for: "simcc_x")?.multiArrayValue,
                  let y = answer.featureValue(for: "simcc_y")?.multiArrayValue else { continue }
            let points = keypoints(simccX: rows(x), simccY: rows(y), count: coco.count,
                                   widthBins: x.shape.last?.intValue ?? 0, heightBins: y.shape.last?.intValue ?? 0,
                                   crop: crop)
            var pose = self.pose(points, size: CGSize(width: width, height: height))
            if let pixels { pose.bare = StrikeHighlightFinder.bareTorso(pose.joints, in: pixels) }
            people.append(Person(box: CGRect(x: box.minX / width, y: box.minY / height,
                                             width: box.width / width, height: box.height / height),
                                 score: Double(score), pose: pose,
                                 shorts: pixels.flatMap { shorts(pose.joints, in: $0) }))
        }
        return people
    }

    // MARK: Pure steps

    /// Boxes in still pixels with their person score, highest first, after
    /// overlap removal; then the largest `maximumPeople` of them are read.
    static func keep(_ candidates: [(box: CGRect, score: Float)]) -> [(box: CGRect, score: Float)] {
        let sorted = candidates.filter { $0.score > minimumScore && $0.box.width > 1 && $0.box.height > 1 }
            .sorted { $0.score > $1.score }
        var kept: [(box: CGRect, score: Float)] = []
        for candidate in sorted where !kept.contains(where: { iou($0.box, candidate.box) > overlap }) {
            kept.append(candidate)
        }
        return kept.sorted { $0.box.width * $0.box.height > $1.box.width * $1.box.height }
    }

    static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let shared = a.intersection(b)
        guard !shared.isNull, shared.width > 0, shared.height > 0 else { return 0 }
        let both = shared.width * shared.height
        return both / (a.width * a.height + b.width * b.height - both)
    }

    /// The part of the still the pose model reads for a box: the box
    /// widened by `boxPadding` and grown to the model's 3:4, same centre.
    static func crop(_ box: CGRect) -> CGRect {
        var width = box.width * boxPadding, height = box.height * boxPadding
        let aspect = CGFloat(poseWidth) / CGFloat(poseHeight)
        if width > height * aspect { height = width / aspect } else { width = height * aspect }
        return CGRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height)
    }

    /// Each keypoint's place in still pixels and its score, from the SimCC
    /// answer: the peak along x and along y, the score their mean.
    static func keypoints(simccX: [Float], simccY: [Float], count: Int, widthBins: Int, heightBins: Int,
                          crop: CGRect) -> [(point: CGPoint, score: Double)] {
        guard widthBins > 0, heightBins > 0, simccX.count >= count * widthBins, simccY.count >= count * heightBins
        else { return [] }
        return (0..<count).map { k in
            let (ix, vx) = peak(simccX, from: k * widthBins, count: widthBins)
            let (iy, vy) = peak(simccY, from: k * heightBins, count: heightBins)
            let x = Double(ix) / simccSplit / Double(poseWidth) * crop.width + crop.minX
            let y = Double(iy) / simccSplit / Double(poseHeight) * crop.height + crop.minY
            return (CGPoint(x: x, y: y), Double(vx + vy) / 2)
        }
    }

    private static func peak(_ values: [Float], from start: Int, count: Int) -> (Int, Float) {
        var best = 0, value = -Float.infinity
        for index in 0..<count where values[start + index] > value {
            value = values[start + index]
            best = index
        }
        return (best, value)
    }

    /// The app's pose from COCO keypoints in still pixels: confident joints
    /// inside the picture, with the neck and root between the shoulders
    /// and between the hips.
    static func pose(_ points: [(point: CGPoint, score: Double)], size: CGSize) -> StrikeHighlightRules.Pose {
        var joints: [StrikeHighlightRules.Joint: CGPoint] = [:]
        for (index, joint) in coco.enumerated() {
            guard let joint, index < points.count, points[index].score >= minimumJointScore else { continue }
            let point = CGPoint(x: points[index].point.x / size.width, y: points[index].point.y / size.height)
            guard point.x > edgeMargin, point.x < 1 - edgeMargin, point.y > edgeMargin, point.y < 1 - edgeMargin
            else { continue }
            joints[joint] = point
        }
        for (middle, a, b) in [(StrikeHighlightRules.Joint.neck, StrikeHighlightRules.Joint.leftShoulder, StrikeHighlightRules.Joint.rightShoulder),
                               (.root, .leftHip, .rightHip)] {
            if let first = joints[a], let second = joints[b] {
                joints[middle] = CGPoint(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
            }
        }
        return StrikeHighlightRules.Pose(joints: joints)
    }

    /// The colour of the shorts: points a third of the way from each hip to
    /// its knee, and between the hips.
    static func shorts(_ joints: [StrikeHighlightRules.Joint: CGPoint], in pixels: StrikeHighlightFinder.Pixels) -> RGB? {
        var points: [CGPoint] = []
        for (hip, knee) in [(StrikeHighlightRules.Joint.leftHip, StrikeHighlightRules.Joint.leftKnee), (.rightHip, .rightKnee)] {
            guard let top = joints[hip], let bottom = joints[knee] else { continue }
            for share in [0.2, 0.35] as [CGFloat] {
                points.append(CGPoint(x: top.x + (bottom.x - top.x) * share, y: top.y + (bottom.y - top.y) * share))
            }
        }
        if let left = joints[.leftHip], let right = joints[.rightHip] {
            points.append(CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2))
        }
        let colours = points.compactMap(pixels.rgb)
        guard colours.count >= 3 else { return nil }
        return FighterTracks.mean(colours)
    }

    // MARK: Model inputs and outputs

    /// The still letterboxed into the detector's square at the top left,
    /// grey 114 elsewhere, as BGR planes of 0…255. Returns the scale applied.
    private static func detectorInput(_ image: CGImage) throws -> (MLMultiArray, CGFloat) {
        let edge = detectorEdge
        let scale = min(CGFloat(edge) / CGFloat(image.width), CGFloat(edge) / CGFloat(image.height))
        let drawn = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let bytes = try render(image, width: edge, height: edge, fill: 114,
                               rect: CGRect(x: 0, y: CGFloat(edge) - drawn.height, width: drawn.width, height: drawn.height))
        return (try planes(bytes, width: edge, height: edge, mean: [0, 0, 0], deviation: [1, 1, 1]), scale)
    }

    /// The crop of the still the pose model reads, black outside the still,
    /// normalised as the model was trained.
    private static func poseInput(_ image: CGImage, crop: CGRect) throws -> MLMultiArray {
        let scale = CGFloat(poseWidth) / crop.width
        // Top-left coordinates of the whole still inside the crop's canvas,
        // turned into CoreGraphics' bottom-left ones.
        let top = -crop.minY * scale, height = CGFloat(image.height) * scale
        let rect = CGRect(x: -crop.minX * scale, y: CGFloat(poseHeight) - (top + height),
                          width: CGFloat(image.width) * scale, height: height)
        let bytes = try render(image, width: poseWidth, height: poseHeight, fill: 0, rect: rect)
        return try planes(bytes, width: poseWidth, height: poseHeight, mean: mean, deviation: deviation)
    }

    private static func render(_ image: CGImage, width: Int, height: Int, fill: UInt8, rect: CGRect) throws -> [UInt8] {
        var bytes = [UInt8](repeating: fill, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: rect)
            return true
        }
        guard drawn else { throw ScriptError.invalid("Could not draw a still for the fighter model.") }
        return bytes
    }

    /// RGBA bytes (top row first) as a [1, 3, height, width] array of B, G, R
    /// planes, each `(value - mean) / deviation` in that plane's order.
    /// Done with vImage: a plain loop takes most of a frame's time in Debug.
    private static func planes(_ bytes: [UInt8], width: Int, height: Int, mean: [Float], deviation: [Float]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: [1, 3, NSNumber(value: height), NSNumber(value: width)], dataType: .float32)
        let count = width * height
        let floats = array.dataPointer.bindMemory(to: Float.self, capacity: count * 3)
        // Four separate arrays: nesting access to elements of one array of
        // arrays would overlap exclusive accesses.
        var reds = [UInt8](repeating: 0, count: count), greens = reds, blues = reds, alphas = reds
        var source = bytes
        let split = source.withUnsafeMutableBytes { rgba -> vImage_Error in
            reds.withUnsafeMutableBytes { r in
                greens.withUnsafeMutableBytes { g in
                    blues.withUnsafeMutableBytes { b in
                        alphas.withUnsafeMutableBytes { a in
                            var input = vImage_Buffer(data: rgba.baseAddress, height: vImagePixelCount(height),
                                                      width: vImagePixelCount(width), rowBytes: width * 4)
                            func plane(_ buffer: UnsafeMutableRawBufferPointer) -> vImage_Buffer {
                                vImage_Buffer(data: buffer.baseAddress, height: vImagePixelCount(height),
                                              width: vImagePixelCount(width), rowBytes: width)
                            }
                            var red = plane(r), green = plane(g), blue = plane(b), alpha = plane(a)
                            // Splits the four channels in memory order, whatever they are named.
                            return vImageConvert_ARGB8888toPlanar8(&input, &red, &green, &blue, &alpha,
                                                                   vImage_Flags(kvImageNoFlags))
                        }
                    }
                }
            }
        }
        guard split == kvImageNoError else { throw ScriptError.invalid("Could not split a still for the fighter model.") }
        // B, G, R into planes 0, 1, 2; 0 maps to -mean/deviation, 255 to (255-mean)/deviation.
        for (plane, channel) in [(0, blues), (1, greens), (2, reds)] {
            let low = -mean[plane] / deviation[plane], high = (255 - mean[plane]) / deviation[plane]
            var channel = channel
            let converted = channel.withUnsafeMutableBytes { input -> vImage_Error in
                var from = vImage_Buffer(data: input.baseAddress, height: vImagePixelCount(height),
                                         width: vImagePixelCount(width), rowBytes: width)
                var to = vImage_Buffer(data: floats + plane * count, height: vImagePixelCount(height),
                                       width: vImagePixelCount(width), rowBytes: width * MemoryLayout<Float>.size)
                return vImageConvert_Planar8toPlanarF(&from, &to, high, low, vImage_Flags(kvImageNoFlags))
            }
            guard converted == kvImageNoError else { throw ScriptError.invalid("Could not convert a still for the fighter model.") }
        }
        return array
    }

    /// The detector's boxes (x1, y1, x2, y2 in its 640 square) and person
    /// scores, in still pixels.
    private static func detections(boxes: MLMultiArray, scores: MLMultiArray, scale: CGFloat,
                                   size: CGSize) -> [(box: CGRect, score: Float)] {
        let count = boxes.shape.count == 3 ? boxes.shape[1].intValue : 0
        guard count > 0, scale > 0, scores.shape.count >= 2, scores.shape[1].intValue >= count,
              boxes.shape[2].intValue >= 4 else { return [] }
        let frame = CGRect(origin: .zero, size: size)
        var result: [(box: CGRect, score: Float)] = []
        let box = Reader(boxes), score = Reader(scores)
        for index in 0..<count {
            let value = score[index * score.strides[1]]
            guard value > minimumScore else { continue }
            func corner(_ k: Int) -> CGFloat { CGFloat(box[index * box.strides[1] + k * box.strides[2]]) / scale }
            let rect = CGRect(x: corner(0), y: corner(1), width: corner(2) - corner(0), height: corner(3) - corner(1))
                .intersection(frame)
            guard !rect.isNull else { continue }
            result.append((rect, value))
        }
        return result
    }

    /// A [1, joints, bins] answer as joints x bins contiguous values,
    /// whatever padding Core ML gave its rows.
    private static func rows(_ array: MLMultiArray) -> [Float] {
        guard array.shape.count == 3 else { return [] }
        let joints = array.shape[1].intValue, bins = array.shape[2].intValue
        let reader = Reader(array)
        var values = [Float](repeating: 0, count: joints * bins)
        for joint in 0..<joints {
            for bin in 0..<bins { values[joint * bins + bin] = reader[joint * reader.strides[1] + bin * reader.strides[2]] }
        }
        return values
    }

    /// Reads an array's elements by memory offset (index times strides),
    /// whatever padding Core ML gave its rows: Float32 directly, Float16
    /// and Double converted. Strides are read once, not per element.
    private struct Reader {
        let strides: [Int]
        private let base: UnsafeMutableRawPointer
        private let type: MLMultiArrayDataType

        init(_ array: MLMultiArray) {
            strides = array.strides.map(\.intValue)
            base = array.dataPointer
            type = array.dataType
        }

        subscript(offset: Int) -> Float {
            switch type {
            case .float16: Self.half(base.load(fromByteOffset: offset * 2, as: UInt16.self))
            case .double: Float(base.load(fromByteOffset: offset * MemoryLayout<Double>.stride, as: Double.self))
            default: base.load(fromByteOffset: offset * MemoryLayout<Float>.stride, as: Float.self)
            }
        }

        /// An IEEE half read as Float. Swift's Float16 is not available on
        /// Intel Macs, so the bits are widened by hand.
        static func half(_ bits: UInt16) -> Float {
            let sign: Float = bits & 0x8000 == 0 ? 1 : -1
            let exponent = Int((bits >> 10) & 0x1F), fraction = UInt32(bits & 0x3FF)
            switch exponent {
            case 0: return sign * Float(fraction) * 0x1p-24
            case 31: return fraction == 0 ? sign * .infinity : .nan
            default:
                let magnitude = Float(bitPattern: UInt32(exponent + 112) << 23 | fraction << 13)
                return sign * magnitude
            }
        }
    }
}
