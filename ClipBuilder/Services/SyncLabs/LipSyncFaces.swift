import AVFoundation
import CoreGraphics
import Foundation
import Vision

/// Which face Sync Labs redraws. Left to guess, it takes the most prominent
/// face in the shot whoever is talking: in a two-person call the interviewer's
/// dub went onto the guest's mouth and the interviewer's own kept speaking the
/// original. The app knows who says each dubbed line and where they sit.
nonisolated enum LipSyncFaces {
    /// Where a person sits in a source, as fractions of its frame from the top left.
    struct Place: Equatable, Sendable {
        var region: CGRect
        /// Their face's usual spot, when the layout pass measured it.
        var face: CGPoint?
    }

    /// Everyone's place, by person key; empty for a source with one person,
    /// where there is no other face to pick.
    static func places(video: VideoRecord, roster: [VideoPersonRecord], turns: [SpeakerTurn]) -> [String: Place] {
        var result: [String: Place] = [:]
        for tile in InterviewFaceSampling.feedTiles(video: video, roster: roster, turns: turns) {
            guard let key = tile.personKey, !key.isEmpty else { continue }
            let picture = tile.picture
            result[key] = Place(region: CGRect(x: picture.x, y: picture.y, width: picture.w, height: picture.h),
                                face: tile.faceCenter.map { CGPoint(x: $0.x, y: $0.y) })
        }
        return result.count > 1 ? result : [:]
    }

    /// The places in each of `paths`. A source that cannot be read is left
    /// out: Sync Labs picks the face there, as it does in a single shot.
    @concurrent
    static func places(paths: Set<String>, database: Database) async -> [String: [String: Place]] {
        guard !paths.isEmpty, let videos = try? await database.fetchVideos() else { return [:] }
        var result: [String: [String: Place]] = [:]
        for path in paths {
            let standard = URL(fileURLWithPath: path).standardizedFileURL.path
            guard let video = videos.first(where: { $0.path.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == standard }),
                  let roster = try? await database.fetchVideoPeople(videoID: video.id),
                  let turns = try? await database.fetchSpeakerTurns(videoID: video.id) else { continue }
            let found = places(video: video, roster: roster, turns: turns)
            if !found.isEmpty { result[path] = found }
        }
        return result
    }

    /// A face box, in the clip's pixels.
    struct Seen: Equatable, Sendable {
        var frame: Int
        var box: CGRect
    }

    /// What Sync Labs is told. One speaker: a point on their face. Several: a
    /// box on every frame, on whoever speaks next or last spoke. Any line whose
    /// speaker has no known face leaves the choice to Sync Labs.
    static func detection(cues: [LipSyncTakes.Cue], seen: [String: [Seen]], frames: Int,
                          framesPerSecond: Double) -> LipSync.SpeakerDetection {
        let speakers = cues.compactMap(\.speaker)
        guard !cues.isEmpty, speakers.count == cues.count, frames > 0, framesPerSecond > 0,
              speakers.allSatisfy({ seen[$0]?.isEmpty == false }) else { return .init() }
        if Set(speakers).count == 1, let spot = seen[speakers[0]]?.first {
            return .init(autoDetect: false, frameNumber: min(frames - 1, max(0, spot.frame)),
                         coordinates: [Int(spot.box.midX.rounded()), Int(spot.box.midY.rounded())])
        }
        let boxes = (0..<frames).map { frame -> [Int] in
            let time = Double(frame) / framesPerSecond
            let cue = cues.last { $0.offset <= time } ?? cues[0]
            let spots = seen[cue.speaker ?? ""] ?? []
            let box = spots.min { abs($0.frame - frame) < abs($1.frame - frame) }?.box ?? .zero
            return [Int(box.minX.rounded()), Int(box.minY.rounded()), Int(box.maxX.rounded()), Int(box.maxY.rounded())]
        }
        return .init(autoDetect: false, boundingBoxes: boxes)
    }

    /// Frames to look at for one speaker: spread over the time they speak.
    static func sampleFrames(speaker: String, cues: [LipSyncTakes.Cue], frames: Int, framesPerSecond: Double,
                             limit: Int = 24) -> [Int] {
        guard frames > 0, framesPerSecond > 0 else { return [] }
        var result: [Int] = []
        for cue in cues where cue.speaker == speaker {
            let first = Int(cue.offset * framesPerSecond)
            let last = Int((cue.offset + max(0, cue.seconds ?? 0)) * framesPerSecond)
            let step = max(1, Int(framesPerSecond / 2))
            result += stride(from: first, through: max(first, last), by: step)
        }
        let inside = Array(Set(result.map { min(frames - 1, max(0, $0)) })).sorted()
        return InterviewFaceSampling.thinned(inside.map(Double.init), limit: limit).map { Int($0) }
    }

    /// Looks at the clip being sent for the face of everyone who speaks in it.
    @concurrent
    static func detection(picture: URL, request: LipSyncTakes.Request, frames: Int, seconds: Double,
                          width: Int, height: Int) async -> LipSync.SpeakerDetection {
        guard !request.places.isEmpty, frames > 0, seconds > 0, width > 0, height > 0 else { return .init() }
        let rate = Double(frames) / seconds
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: picture))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var seen: [String: [Seen]] = [:]
        for speaker in Set(request.cues.compactMap(\.speaker)) {
            guard let place = request.places[speaker] else { continue }
            let samples = sampleFrames(speaker: speaker, cues: request.cues, frames: frames, framesPerSecond: rate)
            for frame in samples {
                if Task.isCancelled { return .init() }
                let time = CMTime(seconds: (Double(frame) + 0.5) / rate, preferredTimescale: 60_000)
                guard let image = try? await generator.image(at: time).image,
                      let face = await face(in: image, place: place) else { continue }
                seen[speaker, default: []].append(Seen(frame: frame, box: CGRect(
                    x: face.minX * Double(width), y: face.minY * Double(height),
                    width: face.width * Double(width), height: face.height * Double(height))))
            }
            // Too small or turned away to be found: the spot the layout pass measured.
            if seen[speaker] == nil, let spot = place.face {
                let side = min(place.region.width * Double(width), place.region.height * Double(height)) * 0.4
                seen[speaker] = [Seen(frame: samples.first ?? 0, box: CGRect(
                    x: spot.x * Double(width) - side / 2, y: spot.y * Double(height) - side / 2, width: side, height: side))]
            }
        }
        return detection(cues: request.cues, seen: seen, frames: frames, framesPerSecond: rate)
    }

    /// The largest face inside a person's place, as fractions of the whole
    /// frame. The place is enlarged first: a small feed hides its face from Vision.
    @concurrent
    private static func face(in image: CGImage, place: Place) async -> CGRect? {
        let width = Double(image.width), height = Double(image.height)
        let crop = CGRect(x: place.region.minX * width, y: place.region.minY * height,
                          width: place.region.width * width, height: place.region.height * height)
            .integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard crop.width > 4, crop.height > 4, let cut = image.cropping(to: crop) else { return nil }
        let scale = max(1, 640 / min(crop.width, crop.height))
        var enlarged = cut
        if scale > 1, let context = CGContext(data: nil, width: Int(crop.width * scale), height: Int(crop.height * scale),
                                              bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            context.interpolationQuality = .high
            context.draw(cut, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
            enlarged = context.makeImage() ?? cut
        }
        let faces = (try? await DetectFaceRectanglesRequest(.revision3).perform(on: enlarged)) ?? []
        guard let best = faces.map(\.boundingBox.cgRect).max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        // Vision counts from the bottom left.
        return CGRect(x: (crop.minX + best.minX * crop.width) / width,
                      y: (crop.minY + (1 - best.maxY) * crop.height) / height,
                      width: best.width * crop.width / width, height: best.height * crop.height / height)
    }
}
