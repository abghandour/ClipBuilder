import AVFoundation
import CoreGraphics
import Foundation
import Vision

/// The faces seen in a source video over time (docs/Text-Avoidance-Plan.md),
/// on the source's own clock and picture: each face is its Vision box as
/// fractions of the displayed frame, top-left origin, unpadded. Measured in
/// analysis and, for any stretch still missing, when a render needs it.
nonisolated struct SourceFaceTrack: Codable, Sendable, Equatable {
    /// Raise when the measurement changes: older tracks are measured again.
    static let version = 1

    struct Sample: Codable, Sendable, Equatable {
        /// Source seconds.
        var t: Double
        /// Faces as [x, y, w, h] fractions of the displayed frame, y down.
        var f: [[Double]]

        var rects: [CGRect] { f.compactMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil } }
    }

    /// Samples a second.
    var rate: Double = FaceTrackSampler.rate
    /// The source stretches measured, as [start, end] pairs, joined and sorted.
    var covered: [[Double]] = []
    var samples: [Sample] = []

    var coveredRanges: [ClosedRange<Double>] { covered.compactMap { $0.count == 2 && $0[1] >= $0[0] ? $0[0]...$0[1] : nil } }

    /// The parts of `range` not measured yet.
    func missing(_ range: ClosedRange<Double>) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        var cursor = range.lowerBound
        let step = 1 / rate
        for done in coveredRanges.sorted(by: { $0.lowerBound < $1.lowerBound }) where done.upperBound > cursor {
            if done.lowerBound > cursor + step { result.append(cursor...min(range.upperBound, done.lowerBound)) }
            cursor = max(cursor, done.upperBound)
            if cursor >= range.upperBound { break }
        }
        if range.upperBound > cursor + step { result.append(cursor...range.upperBound) }
        return result.filter { $0.upperBound > $0.lowerBound }
    }

    /// Samples measured over one stretch, to merge into a saved track.
    struct Piece: Sendable {
        var samples: [Sample]
        var range: ClosedRange<Double>
    }

    /// `ranges` sorted, overlapping ones joined.
    static func joined(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for next in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, next.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, next.upperBound)
            } else {
                result.append(next)
            }
        }
        return result
    }

    /// This track with `more` samples over `range` added.
    func adding(_ more: [Sample], over range: ClosedRange<Double>) -> SourceFaceTrack {
        var result = self
        result.samples = (samples.filter { !range.contains($0.t) } + more).sorted { $0.t < $1.t }
        var ranges = (coveredRanges + [range]).sorted { $0.lowerBound < $1.lowerBound }
        var joined: [ClosedRange<Double>] = []
        for next in ranges {
            if let last = joined.last, next.lowerBound <= last.upperBound + 1 / rate {
                joined[joined.count - 1] = last.lowerBound...max(last.upperBound, next.upperBound)
            } else {
                joined.append(next)
            }
        }
        ranges = joined
        result.covered = ranges.map { [$0.lowerBound, $0.upperBound] }
        return result
    }

    /// The samples between two source times, in order.
    func samples(from start: Double, to end: Double) -> [Sample] {
        samples.filter { $0.t >= start - 0.5 / rate && $0.t <= end + 0.5 / rate }
    }
}

nonisolated enum SourceFaces {
    /// The saved track of `videoID`, measured now over any part of `ranges`
    /// not measured yet (all of the video with nil). Nil when the file
    /// cannot be read. Never throws: no faces is a fine answer for text.
    @concurrent
    static func track(videoID: Int64, url: URL, ranges: [ClosedRange<Double>]? = nil, database: Database,
                      log: (@Sendable (String) -> Void)? = nil) async -> SourceFaceTrack? {
        guard let fingerprint = try? ContentHash.fingerprint(of: url) else { return nil }
        var track = (try? await database.sourceFaceTrack(videoID: videoID, fingerprint: fingerprint)) ?? SourceFaceTrack()
        let wanted: [ClosedRange<Double>]
        if let ranges {
            wanted = ranges
        } else if let duration = try? await AVURLAsset(url: url).load(.duration).seconds, duration.isFinite, duration > 0 {
            wanted = [0...duration]
        } else {
            return track
        }
        let missing = SourceFaceTrack.joined(wanted).flatMap(track.missing)
        guard !missing.isEmpty else { return track }
        let started = ContinuousClock.now
        var measured: [SourceFaceTrack.Piece] = []
        for range in missing {
            if Task.isCancelled { break }
            let found = await FaceTrackSampler.detect(in: url, from: range.lowerBound, to: range.upperBound, rate: track.rate)
            // A stopped scan returns part of the stretch: never saved as all of it.
            if Task.isCancelled { break }
            measured.append(.init(samples: found, range: range))
            track = track.adding(found, over: range)
        }
        guard !measured.isEmpty else { return track }
        // Merged into the row as saved now: renders of one video's clips run
        // side by side, and each must keep what the others measured.
        if let merged = try? await database.mergeSourceFaceTrack(measured, videoID: videoID, fingerprint: fingerprint) {
            track = merged
        }
        let seconds = measured.reduce(0) { $0 + $1.range.upperBound - $1.range.lowerBound }
        log?(String(format: "Faces: measured %.0f s of %@ in %.1f s", seconds, url.lastPathComponent,
                    (ContinuousClock.now - started).seconds))
        return track
    }
}
