import Foundation
import Testing
@testable import Clip_Builder

struct PodcastInsertsTests {
    private func shot(_ start: Double, _ end: Double, face: Double, brightness: Double = 0.4) -> PodcastInserts.Shot {
        .init(range: start...end, samples: [.init(face: face, brightness: brightness), .init(face: face, brightness: brightness)])
    }

    @Test("a burst of cuts a frame apart folds into the shot it opens")
    func burstsFold() {
        let shots = PodcastInserts.shots(cuts: [10, 10.1, 10.2, 10.3, 20, 59.9], duration: 60)
        #expect(shots == [0...10, 10...20, 20...60])
    }

    @Test("the recording's typical face sets the bar, weighted by running time")
    func thresholdFollowsTheRecording() {
        let shots = [shot(0, 50, face: 0.3), shot(50, 52, face: 0), shot(52, 100, face: 0.28)]
        #expect(abs((PodcastInserts.faceThreshold(shots) ?? 0) - 0.14) < 1e-9)
        // A wide studio shot: small faces are still the recording.
        let wide = [shot(0, 90, face: 0.06), shot(90, 92, face: 0)]
        #expect(PodcastInserts.faceThreshold(wide) == PodcastInserts.minimumFace)
        #expect(PodcastInserts.faceThreshold([shot(0, 10, face: 0)]) == nil)
        // Short shots outnumber the long one: only weighting by running time picks the long shot's face.
        let outnumbered = [shot(0, 60, face: 0.3), shot(60, 61, face: 0.2), shot(61, 62, face: 0.2), shot(62, 63, face: 0.2)]
        #expect(abs((PodcastInserts.faceThreshold(outnumbered) ?? 0) - 0.15) < 1e-9)
        // A shot read from one frame weighs as much as one read from two.
        let oneFrame = PodcastInserts.Shot(range: 0...10, samples: [.init(face: 0.4, brightness: 0.4)])
        #expect(abs((PodcastInserts.faceThreshold([oneFrame, shot(10, 19, face: 0.1)]) ?? 0) - 0.2) < 1e-9)
    }

    @Test("an insert on an exchange's bounds is left to the exchange")
    func insertsMatchingAnExchangeAreDropped() {
        let edge = PodcastInserts.edge
        let exchanges = [(start: 0.0, end: 3.0), (start: 3.0, end: 50.0)]
        // Trimmed a frame at each end, still the exchange's range.
        #expect(PodcastInserts.distinct([0...(3 - edge), (3 + edge)...(50 - edge)], from: exchanges).isEmpty)
        // Sharing one bound, or a tenth of a second off: a different stretch.
        let kept: [ClosedRange<Double>] = [0...1.5, 0...2.9, 3.1...50]
        #expect(PodcastInserts.distinct(kept, from: exchanges) == kept)
    }

    @Test("an insert ends at the picture's cut, not at the exchange around it")
    func insertStopsAtTheCut() {
        // The Prates recording: fight footage from 214.07 to 216.73, two shots of it.
        let shots = [shot(0, 214.07, face: 0.3), shot(214.07, 215.4, face: 0), shot(215.4, 216.73, face: 0.07),
                     shot(216.73, 400, face: 0.32)]
        let found = PodcastInserts.inserts(shots, duration: 400)
        #expect(found.count == 1)
        #expect(abs(found[0].lowerBound - (214.07 + PodcastInserts.edge)) < 1e-9)
        #expect(abs(found[0].upperBound - (216.73 - PodcastInserts.edge)) < 1e-9)
    }

    @Test("black gaps, slivers and a recording misread as inserts are left out")
    func whatIsNotAnInsert() {
        let shots = [shot(0, 100, face: 0.3), shot(100, 101, face: 0, brightness: 0.02),
                     shot(101, 101.4, face: 0), shot(101.4, 200, face: 0.3),
                     // One face shot the recording shows small, beside its own close-up: still the recording.
                     shot(200, 203, face: 0.2), shot(203, 300, face: 0.3)]
        #expect(PodcastInserts.inserts(shots, duration: 300).isEmpty)
        // The recording's own faces too small to tell it from inserts: nothing is trusted.
        let misread = [shot(0, 40, face: 0.3), shot(40, 100, face: 0.01)]
        #expect(PodcastInserts.faceThreshold(misread) == nil)
        #expect(PodcastInserts.inserts(misread, duration: 100).isEmpty)
        // A shot whose frames could not be read weighs nothing and is never an insert.
        let unread = [PodcastInserts.Shot(range: 0...60, samples: []), shot(60, 75, face: 0.3), shot(75, 80, face: 0)]
        #expect(abs((PodcastInserts.faceThreshold(unread) ?? 0) - 0.15) < 1e-9)
        #expect(PodcastInserts.inserts(unread, duration: 100).map(\.lowerBound) == [75 + PodcastInserts.edge])
    }

    @Test("an insert at either end of the video keeps that end")
    func insertsAtTheEnds() {
        let shots = [shot(0, 3, face: 0), shot(3, 97, face: 0.3), shot(97, 100, face: 0)]
        let found = PodcastInserts.inserts(shots, duration: 100)
        #expect(found.count == 2)
        #expect(found.first?.lowerBound == 0)
        #expect(found.last?.upperBound == 100)
    }

    @Test("brightness reads black as dark and a lit frame as not",
          .enabled(if: FFmpeg.isAvailable))
    func brightnessOfFrames() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("inserts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func jpeg(_ color: String) throws -> Data {
            let url = folder.appendingPathComponent("\(color).jpg")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: try FFmpeg.ffmpegURL().path)
            process.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "color=c=\(color):s=320x180", "-frames:v", "1", url.path]
            try process.run()
            process.waitUntilExit()
            return try Data(contentsOf: url)
        }
        #expect((PodcastInserts.brightness(try jpeg("black")) ?? 1) < PodcastInserts.darkLevel)
        #expect((PodcastInserts.brightness(try jpeg("gray")) ?? 0) > 0.3)
    }

    @Test("missing passes save inserts as their own B-roll scenes and never tag an exchange")
    func insertsJoinAnExistingBatch() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        // An earlier exchanges attempt left a scene at 40-50 in the batch.
        let runID = try await temp.database.saveAnalysis(videoID: videoID, runName: "Batch", instructions: "", sampleInterval: nil,
            notesJSON: nil, tagRanges: ["podcast-exchange": [(start: 40, end: 50)]], moments: [], analyzedTags: [],
            provider: nil, model: nil, mode: "speech")
        let run = try #require(try await temp.database.fetchAnalysisRuns().first { $0.id == runID })
        let edge = PodcastInserts.edge
        try await temp.database.addAnalysisExchanges(run: run, ranges: ["podcast-exchange": [(start: 0, end: 10)]],
            inserts: [(10 + edge)...(14 - edge), 0...(10 - edge), (40 + edge)...(50 - edge)])
        let scenes = try await temp.database.fetchScenes(videoID: videoID).filter { $0.runID == runID }
            .sorted { $0.startTime < $1.startTime }
        #expect(scenes.map(\.startTime) == [0, 10 + edge, 40])
        #expect(scenes.filter(\.isBRoll).map(\.startTime) == [10 + edge])
    }

    /// A real recording, run by hand: CLIPBUILDER_INSERTS_VIDEO names a copy
    /// outside ~/Documents (the test host cannot read it), and the inserts
    /// found are written to CLIPBUILDER_INSERTS_OUT.
    @Test("inserts of a real recording",
          .enabled(if: ProcessInfo.processInfo.environment["CLIPBUILDER_INSERTS_VIDEO"] != nil),
          .timeLimit(.minutes(10)))
    func realRecording() async throws {
        let environment = ProcessInfo.processInfo.environment
        let url = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_INSERTS_VIDEO"]))
        let duration = try #require(Double(environment["CLIPBUILDER_INSERTS_DURATION"] ?? ""))
        let found = try await PodcastInserts.find(url: url, duration: duration) { _ in }
        let text = found.map { String(format: "%.2f-%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: "\n")
        if let out = environment["CLIPBUILDER_INSERTS_OUT"] {
            try text.write(to: URL(fileURLWithPath: out), atomically: true, encoding: .utf8)
        }
        #expect(!found.isEmpty)
    }
}
