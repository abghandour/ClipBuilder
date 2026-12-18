import CoreGraphics
import Foundation
import ImageIO

/// Footage edited into a podcast or interview recording: fight clips,
/// training montages, city shots, title cards. The transcript-first pass
/// cuts scenes on speech, so an insert sits inside an exchange and a B-roll
/// pick of that exchange runs on past the insert into the recording. Here
/// the picture's own cuts split the video into shots, and a shot with no
/// face anywhere near the size the recording's shots show is an insert.
/// Each insert is saved as its own B-roll scene.
nonisolated enum PodcastInserts {
    /// What two frames of one shot showed: the height of the largest face
    /// (0 when none, as a fraction of the frame) and the mean brightness (0...1).
    struct Sample: Sendable, Equatable {
        var face: Double
        var brightness: Double
    }

    struct Shot: Sendable, Equatable {
        var range: ClosedRange<Double>
        var samples: [Sample]
    }

    /// Cuts closer than this are one burst (a flash, a fast whip): the shot
    /// they open runs on to the next cut that is not part of the burst.
    static let burstGap = 0.4
    /// An insert shorter than this is no B-roll anyone would place.
    static let minimumLength = 0.5
    /// A shot this dark is a fade or a black gap, not footage.
    static let darkLevel = 0.08
    /// The recording's shots show their people far larger than inserts do:
    /// a shot counts as the recording while its largest face is at least
    /// this share of the recording's typical largest face.
    static let faceShare = 0.5
    static let minimumFace = 0.04
    /// More than this share of the video found as inserts means the
    /// recording itself was misread (no faces, a wide stage): nothing is kept.
    static let maximumCoverage = 0.5
    /// One frame at 30 fps: kept off each end so an insert never opens or
    /// closes on a frame of the recording.
    static let edge = 1.0 / 30

    /// The stretches between the picture's cuts.
    static func shots(cuts: [Double], duration: Double) -> [ClosedRange<Double>] {
        guard duration > 0 else { return [] }
        var bounds: [Double] = [0]
        for cut in cuts.sorted() where cut > 0 && cut < duration && cut - bounds[bounds.count - 1] >= burstGap {
            bounds.append(cut)
        }
        if duration - bounds[bounds.count - 1] < burstGap, bounds.count > 1 { bounds.removeLast() }
        bounds.append(duration)
        return zip(bounds, bounds.dropFirst()).map { $0...$1 }
    }

    /// Where in a shot its two frames are read.
    static func sampleTimes(_ shot: ClosedRange<Double>) -> [Double] {
        let length = shot.upperBound - shot.lowerBound
        return [shot.lowerBound + length / 3, shot.lowerBound + length * 2 / 3]
    }

    /// The smallest largest-face that still counts as the recording: a share
    /// of the face most of the video's running time shows. Nil when most of
    /// the video shows no face, where inserts cannot be told apart.
    static func faceThreshold(_ shots: [Shot]) -> Double? {
        let weighted = shots.flatMap { shot in
            shot.samples.map { (face: $0.face, weight: (shot.range.upperBound - shot.range.lowerBound) / Double(shot.samples.count)) }
        }.sorted { $0.face < $1.face }
        let total = weighted.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        var running = 0.0
        for entry in weighted {
            running += entry.weight
            if running >= total / 2 {
                // A recording whose own faces are this small cannot be told from its inserts.
                return entry.face >= minimumFace ? max(minimumFace, entry.face * faceShare) : nil
            }
        }
        return nil
    }

    /// The inserts among measured shots: shots with no face at the
    /// recording's size that are not dark, neighbours joined, the short
    /// ones dropped and a frame kept off each end.
    static func inserts(_ shots: [Shot], duration: Double) -> [ClosedRange<Double>] {
        guard let threshold = faceThreshold(shots) else { return [] }
        var found: [ClosedRange<Double>] = []
        for shot in shots {
            guard !shot.samples.isEmpty,
                  shot.samples.allSatisfy({ $0.face < threshold }),
                  shot.samples.contains(where: { $0.brightness >= darkLevel }) else { continue }
            if let last = found.last, abs(last.upperBound - shot.range.lowerBound) < 1e-6 {
                found[found.count - 1] = last.lowerBound...shot.range.upperBound
            } else {
                found.append(shot.range)
            }
        }
        let trimmed = found.compactMap { range -> ClosedRange<Double>? in
            let lower = range.lowerBound > 0 ? range.lowerBound + edge : 0
            let upper = range.upperBound < duration ? range.upperBound - edge : duration
            return upper - lower >= minimumLength ? lower...upper : nil
        }
        let covered = found.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        let measured = shots.reduce(0) { $0 + ($1.samples.isEmpty ? 0 : $1.range.upperBound - $1.range.lowerBound) }
        return duration > 0 && covered <= measured * maximumCoverage ? trimmed : []
    }

    /// Mean brightness of a JPEG, 0...1.
    static func brightness(_ jpeg: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = 32, height = 18
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return Double(pixels.reduce(0) { $0 + Int($1) }) / Double(pixels.count) / 255
    }

    /// The inserts that are not also an exchange or chapter of the same
    /// batch: scenes are keyed by their range, so an insert on (or within a
    /// frame of) an exchange's bounds would merge into it or take its title.
    static func distinct(_ inserts: [ClosedRange<Double>],
                         from ranges: [(start: Double, end: Double)]) -> [ClosedRange<Double>] {
        inserts.filter { insert in
            !ranges.contains { abs($0.start - insert.lowerBound) < 0.05 && abs($0.end - insert.upperBound) < 0.05 }
        }
    }

    /// The inserts of one recording. Empty when the picture cannot be read,
    /// so the analysis goes on without them; a cancelled search throws, so
    /// the analysis around it stops instead of saving without them.
    @concurrent
    static func find(url: URL, duration: Double, log: @escaping @Sendable (String) -> Void) async throws -> [ClosedRange<Double>] {
        try Task.checkCancellation()
        guard duration > 0 else { return [] }
        let cuts: [Double]
        do {
            // Decoding a long 4K recording takes about a tenth of its length.
            cuts = try await FFmpeg.sceneChangeTimestamps(of: url, timeout: max(300, duration * 0.4), width: 320)
        } catch {
            // Only this search being stopped stops the analysis; a Drive
            // download stopped elsewhere is a picture that could not be read.
            try Task.checkCancellation()
            log("Inserted footage: could not read the picture's cuts — \(error.userMessage)")
            return []
        }
        let ranges = shots(cuts: cuts, duration: duration)
        guard ranges.count > 1 else { return [] }
        let times = ranges.flatMap(sampleTimes)
        let frames = await ThumbnailService.jpegFrames(url: url, at: times, maxDimension: 720, quality: 0.75, tolerance: 0.05)
        try Task.checkCancellation()
        var measured: [Shot] = []
        for (index, range) in ranges.enumerated() {
            var samples: [Sample] = []
            for jpeg in frames[(index * 2)..<min(frames.count, index * 2 + 2)].compactMap({ $0 }) {
                // A frame that does not decode says nothing about the shot.
                guard let level = brightness(jpeg) else { continue }
                let faces = await PodcastVisualAnalyzer.faceSamplesIfRead(jpeg)
                try Task.checkCancellation()
                // A frame Vision could not read is not a frame without faces.
                guard let faces else { continue }
                samples.append(Sample(face: Double(faces.map(\.box.height).max() ?? 0), brightness: level))
            }
            measured.append(Shot(range: range, samples: samples))
        }
        try Task.checkCancellation()
        let found = inserts(measured, duration: duration)
        if !found.isEmpty {
            let seconds = found.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
            log("Inserted footage: \(found.count) stretch\(found.count == 1 ? "" : "es") (\(Int(seconds.rounded())) s) saved as B-roll scenes")
        }
        return found
    }
}
