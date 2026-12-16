import AppKit
import CoreGraphics
import Foundation

/// The media half of `TechniqueAnalysis`: the still a moment pauses on, and
/// the ruled copy of it the model points at.
nonisolated enum TechniqueFrames {
    /// Longest edge of the still as it is decoded, and of each picture sent
    /// for pointing. The still is kept larger so a close-up of one fighter
    /// is cut from real pixels.
    static let stillEdge: CGFloat = 2560, edge: CGFloat = 1280

    nonisolated struct Still: Sendable {
        var jpeg: Data
        /// Width over height, with the video's rotation applied.
        var aspect: CGFloat
    }

    @concurrent
    static func still(url: URL, time: Double) async -> Still? {
        let frames = await ThumbnailService.jpegFrames(url: url, at: [time], maxDimension: stillEdge, tolerance: 0)
        guard let jpeg = frames.first ?? nil, let image = NSBitmapImageRep(data: jpeg)?.cgImage,
              image.width > 0, image.height > 0 else { return nil }
        return Still(jpeg: jpeg, aspect: CGFloat(image.width) / CGFloat(image.height))
    }

    /// The still, or the `crop` of it (0...1, top-left origin), no longer
    /// than `edge`, with a percentage ruler on its top and left edges and a
    /// faint grid line every 10, which is what the pointing prompts describe.
    static func ruled(_ jpeg: Data, crop: CGRect? = nil) -> Data? {
        guard var image = NSBitmapImageRep(data: jpeg)?.cgImage else { return nil }
        if let crop {
            let pixels = CGRect(x: crop.minX * CGFloat(image.width), y: crop.minY * CGFloat(image.height),
                                width: crop.width * CGFloat(image.width), height: crop.height * CGFloat(image.height)).integral
            guard pixels.width >= 8, pixels.height >= 8, let cut = image.cropping(to: pixels) else { return nil }
            image = cut
        }
        // A close-up is enlarged to the full edge: the model reads a small
        // picture no better than it read the wide one.
        let scale = edge / CGFloat(max(image.width, image.height))
        let width = (CGFloat(image.width) * scale).rounded(), height = (CGFloat(image.height) * scale).rounded()
        guard let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let size = max(11, min(width, height) / 48)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .bold),
                                                         .foregroundColor: NSColor.white, .backgroundColor: NSColor.black]
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
        context.setLineWidth(1)
        for step in 1..<10 {
            let x = width * CGFloat(step) / 10, y = height * (1 - CGFloat(step) / 10)
            context.strokeLineSegments(between: [CGPoint(x: x, y: 0), CGPoint(x: x, y: height),
                                                 CGPoint(x: 0, y: y), CGPoint(x: width, y: y)])
            let text = NSAttributedString(string: "\(step * 10)", attributes: attributes)
            let box = text.size()
            text.draw(at: CGPoint(x: x - box.width / 2, y: height - box.height))
            text.draw(at: CGPoint(x: 0, y: y - box.height / 2))
        }
        guard let drawn = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: drawn).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }

    /// The figures of one moment, placed by model pointing: one call for the
    /// fighters' boxes, one for the parts on a close-up of each fighter. A
    /// fighter the first call did not box is pointed at on the whole still.
    /// `whole` skips the boxes and points on the whole still only.
    /// `tracked` are the two fighters as the fighter tracker found them at
    /// this moment: their boxes stand in for the box call, and the pointed
    /// spots are moved onto their joints.
    static func figures(for moment: TechniqueAnalysis.Moment, fighters: [TechniqueAnalysis.Fighter], still: Still,
                        ai: AIService, model: String? = nil, provider: String? = nil, whole: Bool = false,
                        tracked: [TechniqueAnalysis.Who: FighterPose.Person] = [:],
                        log: (@Sendable (String) -> Void)? = nil,
                        trace: (@Sendable (String, Data) -> Void)? = nil) async throws -> [Telestration.Figure] {
        let targets = TechniqueAnalysis.targets(for: moment, fighters: fighters)
        guard !targets.isEmpty, let wide = ruled(still.jpeg) else { return [] }
        let label = FightSampling.stamp(moment.time)
        var crops: [TechniqueAnalysis.Who: CGRect] = [:]
        if !whole, tracked.count == 2 {
            crops = tracked.mapValues { TechniqueAnalysis.zoom($0.box, aspect: still.aspect) }
        } else if !whole {
            do {
                let prompt = TechniqueAnalysis.boxPrompt(moment: moment, fighters: fighters)
                let answer = try await ai.call(prompt: prompt, task: .technique, frames: [AIFrame(jpeg: wide, label: label)],
                                               model: model, provider: provider, log: log)
                trace?("boxes.txt", Data(answer.text.utf8))
                crops = TechniqueAnalysis.parseBoxes(answer.text).mapValues { TechniqueAnalysis.zoom($0, aspect: still.aspect) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log?("The fighters could not be boxed, pointing on the whole frame: \(error.userMessage)")
            }
        }
        var pictures: [TechniqueAnalysis.Who] = [], frames: [AIFrame] = []
        for who in [TechniqueAnalysis.Who.fighter, .opponent] where targets.contains(where: { $0.anchor.who == who }) {
            if let crop = crops[who], let picture = ruled(still.jpeg, crop: crop) {
                frames.append(AIFrame(jpeg: picture, label: label))
            } else {
                crops[who] = nil
                frames.append(AIFrame(jpeg: wide, label: label))
            }
            pictures.append(who)
        }
        // A boxed fighter no mark refers to has no picture; it must not make
        // the whole-frame picture read as a close-up.
        crops = crops.filter { pictures.contains($0.key) }
        let prompt = crops.isEmpty
            ? TechniqueAnalysis.pointPrompt(moment: moment, targets: targets, fighters: fighters)
            : TechniqueAnalysis.zoomPrompt(moment: moment, targets: targets, fighters: fighters, pictures: pictures)
        let answer = try await ai.call(prompt: prompt, task: .technique, frames: crops.isEmpty ? [frames[0]] : frames,
                                       model: model, provider: provider, log: log)
        if let trace {
            for (index, frame) in (crops.isEmpty ? [frames[0]] : frames).enumerated() { trace("picture\(index + 1).jpg", frame.jpeg) }
            trace("points.txt", Data((prompt + "\n\n" + answer.text).utf8))
        }
        var spots = TechniqueAnalysis.parseSpots(answer.text, targets: targets, crops: crops)
        if !tracked.isEmpty {
            spots = TechniqueAnalysis.snapped(spots, poses: tracked.mapValues(\.pose), aspect: still.aspect)
        }
        return TechniqueAnalysis.place(moment, spots: spots, aspect: still.aspect)
    }
}
