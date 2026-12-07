import AVFoundation
import Foundation
import Testing
@testable import Clip_Builder

/// Tracks the fighters through a recording with the fighter model and
/// writes every limb movement (`StrikeCandidates.Motion`) and the
/// candidates, for tuning the strike-candidate thresholds against the
/// scored events (docs/Fighter-Tracking-Plan.md, phase 4).
///
/// Off unless CLIPBUILDER_FIGHTERTRACK_VIDEO names a local file outside
/// ~/Documents; CLIPBUILDER_FIGHTERTRACK_OUT is the JSON file to write;
/// CLIPBUILDER_FIGHTERTRACK_RANGE "start-end" (default: the whole file).
@Suite("Fighter track diagnostic",
       .enabled(if: ProcessInfo.processInfo.environment["CLIPBUILDER_FIGHTERTRACK_VIDEO"] != nil))
struct FighterTrackDiagnosticTests {
    @Test("track the recording and write the limb movements", .timeLimit(.minutes(30)))
    func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        let url = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_FIGHTERTRACK_VIDEO"]))
        let out = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_FIGHTERTRACK_OUT"]))
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let size = try await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize) ?? CGSize(width: 16, height: 9)
        let transform = try await asset.loadTracks(withMediaType: .video).first?.load(.preferredTransform) ?? .identity
        let shown = size.applying(transform)
        let aspect = abs(shown.width) / max(1, abs(shown.height))
        let bounds = (environment["CLIPBUILDER_FIGHTERTRACK_RANGE"] ?? "").split(separator: "-").compactMap { Double($0) }
        let range = bounds.count == 2 && bounds[1] > bounds[0] ? bounds[0]...bounds[1] : 0...duration
        let start = Date()
        let frames = try #require(await FighterTracking.frames(url: url, range: range, fps: FighterTracking.framesPerSecond))
        let seconds = Date().timeIntervalSince(start)
        let tracks = FighterTracks.tracks(frames, aspect: aspect)
        let motions = StrikeCandidates.motions(tracks, aspect: aspect)
        let candidates = StrikeCandidates.candidates(motions)
        let both = frames.filter { frame in
            FighterTracks.fighters(in: tracks, at: frame.time, tolerance: 0.01).count >= 2
        }.count
        let json: [String: Any] = [
            "seconds": seconds, "frames": frames.count, "bothFighters": both, "aspect": Double(aspect),
            "tracks": tracks.map { ["id": $0.id, "role": $0.role.rawValue, "start": $0.start, "end": $0.end,
                                    "samples": $0.samples.count] },
            "motions": try JSONSerialization.jsonObject(with: JSONEncoder().encode(motions)),
            "candidates": candidates.map { ["time": $0.time, "limb": $0.limb.rawValue, "onLeft": $0.onLeft, "speed": $0.speed] },
        ]
        try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]).write(to: out)
        print("Fighter track diagnostic: \(frames.count) stills in \(Int(seconds)) s, both fighters in \(both), " +
              "\(tracks.filter { $0.role == .fighter }.count) fighter tracks, \(candidates.count) candidates")
        #expect(!frames.isEmpty)
    }
}
