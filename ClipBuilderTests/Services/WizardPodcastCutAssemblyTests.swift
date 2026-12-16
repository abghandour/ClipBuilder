import Foundation
import Testing
@testable import Clip_Builder

/// A podcast cut whose main track holds several pieces (VIP feed changes) is
/// one extracted file: assembly must give that file the whole cut's length.
struct WizardPodcastCutAssemblyTests {
    @Test func piecesOfOneCutShareTheExtractedFile() throws {
        let scene = Fixtures.scene(id: 7, start: 100, end: 169)
        let plan = Fixtures.plan(clips: [Fixtures.planClip(sceneID: scene.id, start: 100, end: 169)], transitions: [])
        var cut = TimelineDocument()
        for (start, duration) in [(0.0, 40.0), (40.0, 29.0)] {
            var piece = TimelineClip()
            piece.videoFile = scene.videoPath
            piece.sceneID = scene.id
            piece.sourceStart = 100 + start
            piece.sourceEnd = 100 + start + duration
            piece.startTime = start
            piece.duration = duration
            piece.track = 0
            cut.videoTrack.append(piece)
        }
        let document = WizardEngine.timelineDocument(from: plan, sceneMap: [scene.id: scene], podcastCuts: [0: cut])
        let pieces = document.videoTrack.filter { $0.track == 0 }
        #expect(pieces.count == 2)
        #expect(Set(pieces.map(\.originKey)).count == 1)

        let prepared = WizardEngine.preparedDocument(from: document,
            clipURLs: [URL(fileURLWithPath: "/tmp/extracted-7.mp4")], transitions: [])
        let main = prepared.videoTrack.filter { $0.track == 0 && !$0.isCutaway }
        #expect(main.count == 1)
        #expect(main.first?.duration == 69)
        #expect(main.first?.startTime == 0)
        #expect(main.first?.sourceEnd == 69)
    }

    @Test func separateCutsStillPairOneFileEach() throws {
        let a = Fixtures.scene(id: 1, start: 0, end: 10), b = Fixtures.scene(id: 2, start: 20, end: 25)
        let plan = Fixtures.plan(clips: [Fixtures.planClip(sceneID: 1, start: 0, end: 10),
                                         Fixtures.planClip(sceneID: 2, start: 20, end: 25)], transitions: ["fade"])
        let document = WizardEngine.timelineDocument(from: plan, sceneMap: [1: a, 2: b])
        let prepared = WizardEngine.preparedDocument(from: document,
            clipURLs: [URL(fileURLWithPath: "/tmp/1.mp4"), URL(fileURLWithPath: "/tmp/2.mp4")], transitions: ["fade"])
        let main = prepared.videoTrack.filter { $0.track == 0 }
        #expect(main.map(\.duration) == [10, 5])
        #expect(main.map(\.startTime) == [0, 10])
    }

    @Test func unmergedPiecesOfOneCutGetNoTransitionBetweenThem() {
        func piece(_ file: String, origin: String, start: Double, duration: Double) -> TimelineClip {
            var clip = Fixtures.timelineClip(duration: duration, startTime: start)
            clip.videoFile = file
            clip.originKey = origin
            return clip
        }
        // cut-a plays as two pieces 0.5 s apart; cut-b follows.
        var document = TimelineDocument()
        document.videoTrack = [piece("/a.mov", origin: "cut-a", start: 0, duration: 4),
                               piece("/a.mov", origin: "cut-a", start: 4.5, duration: 3),
                               piece("/b.mov", origin: "cut-b", start: 7.5, duration: 5)]
        let prepared = WizardEngine.preparedDocument(from: document,
            clipURLs: [URL(fileURLWithPath: "/tmp/a.mp4"), URL(fileURLWithPath: "/tmp/b.mp4")], transitions: ["wipeleft"])
        let main = prepared.videoTrack.filter { $0.track == 0 }.sorted { $0.startTime < $1.startTime }
        #expect(main.map(\.videoFile) == ["/tmp/a.mp4", "/tmp/a.mp4", "/tmp/b.mp4"])
        #expect(main[0].transOut != "wipeleft")
        #expect(main[1].transIn != "wipeleft")
        #expect(main[1].transOut == "wipeleft")
        #expect(main[2].transIn == "wipeleft")
    }
}
