import Testing
@testable import Clip_Builder

@Suite("Gaze avoidance in reel planning")
struct GazeAvoidanceTests {
    private func row(_ start: Double, _ end: Double, _ kind: GazeMeter.Span.Kind = .down, tile: Int = 0) -> GazeSpanRecord {
        GazeSpanRecord(videoID: 1, tile: tile, personKey: nil, start: start, end: end, kind: kind, meterVersion: GazeMeter.meterVersion)
    }

    @Test("a scene the person looks away through is marked with the stretches to leave out")
    func sceneNote() {
        let source = GazeAvoidance.Source(spans: [row(12, 15), row(15.3, 19.3, .aside), row(40, 41)], separateFeeds: false)
        #expect(GazeAvoidance.sceneNote(range: 10...30, source: source) == "LOOKS-AWAY 35% (away at 12.0-19.3)",
                "glances a moment apart are one look away")
        #expect(GazeAvoidance.sceneNote(range: 20...40, source: source) == nil, "a steady scene carries no mark")
        #expect(GazeAvoidance.sceneNote(range: 30...50, source: source) == nil, "one second in twenty is under the line")
    }

    @Test("only clips with a third or more looking away are sent back, and unmeasured recordings never are")
    func findings() {
        let sources = [Int64(1): GazeAvoidance.Source(spans: [row(12, 18.5)], separateFeeds: false)]
        let clips: [(sceneID: Int64, start: Double, end: Double)] = [(7, 10, 20), (7, 18, 30), (9, 12, 18)]
        let found = GazeAvoidance.findings(clips: clips, sceneVideo: [7: 1, 9: 2], sources: sources)
        #expect(found.count == 1)
        #expect(found.first?.hasPrefix("Clip 1 (scene #7): the person on camera looks away for 65% of it (at 12.0-18.5)") == true)
    }

    @Test("with separate feeds the most distracted person decides; one frame reads tile 0 only")
    func tiles() {
        let spans = [row(0, 1, tile: 0), row(0, 8, tile: 1)]
        #expect(GazeAvoidance.sceneNote(range: 0...10, source: .init(spans: spans, separateFeeds: true)) == "LOOKS-AWAY 80% (away at 0.0-8.0)")
        #expect(GazeAvoidance.sceneNote(range: 0...10, source: .init(spans: spans, separateFeeds: false)) == nil)
    }
}
