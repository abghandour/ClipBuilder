import Foundation
import Testing
@testable import Clip_Builder

struct LayoutBreaksTests {
    private func turn(_ start: Double, _ end: Double, _ cluster: Int = 0) -> SpeakerTurn {
        SpeakerTurn(videoID: 1, start: start, end: end, cluster: cluster, confidence: 0.9)
    }

    @Test func breaksAlternateWithTheLayoutWhileOnePersonTalks() {
        // One answer from 100 s to 112 s; the cut plays 100–112.
        let windows = LayoutBreaks.windows(turns: [turn(100, 112)], range: 100...112, split: 2, full: 1.2)
        let first = try? #require(windows.first)
        #expect(abs((first?.lowerBound ?? 0) - 2) < 1e-9 && abs((first?.upperBound ?? 0) - 3.2) < 1e-9)
        #expect(windows.count == 3) // 2–3.2, 5.2–6.4, 8.4–9.6; 11.6 leaves too little
        // Every break is followed by the layout for `split` seconds.
        for (a, b) in zip(windows, windows.dropFirst()) {
            #expect(abs(b.lowerBound - a.upperBound - 2) < 1e-9)
        }
        // The cut ends on the layout.
        #expect(windows.allSatisfy { $0.upperBound <= 12 - LayoutBreaks.tail + 1e-9 })
    }

    @Test func aBreakNeverCrossesASpeakerChangeOrCoversBRoll() {
        // Question 0–3 s, answer 3–15 s; B-roll covers 4–7 s.
        let windows = LayoutBreaks.windows(turns: [turn(0, 3, 1), turn(3, 15, 0)], range: 0...15,
                                           avoiding: [4..<7], split: 1, full: 1.2)
        for window in windows {
            #expect(!(window.lowerBound < 3 && window.upperBound > 3))
            #expect(!window.overlaps(4..<7))
            #expect(window.upperBound - window.lowerBound >= LayoutBreaks.minimumFull - 1e-9)
        }
        // After the B-roll the layout holds again before the next break.
        #expect(windows.contains { $0.lowerBound >= 8 - 1e-9 })
        #expect(!windows.contains { $0.lowerBound > 7 && $0.lowerBound < 8 - 1e-9 })
    }

    @Test func theLayoutHoldsItsTimeAfterBRollThatEndsJustBeforeABreak() {
        // B-roll 0.5–1.95 s with a 2 s hold: the first break waits until
        // 2 s after the B-roll, not 0.05 s after it.
        let one = LayoutBreaks.windows(turns: [turn(0, 20)], range: 0...20, avoiding: [0.5..<1.95], split: 2, full: 1.2)
        #expect(one.first.map { $0.lowerBound >= 3.95 - 1e-9 } == true)
        // B-roll 2.4–2.6 s, too close to the 2 s break to fit one before it.
        let two = LayoutBreaks.windows(turns: [turn(0, 20)], range: 0...20, avoiding: [2.4..<2.6], split: 2, full: 1.2)
        #expect(two.first.map { $0.lowerBound >= 4.6 - 1e-9 } == true)
        #expect(!two.contains { $0.overlaps(2.4..<2.6) })
    }

    @Test func aLayoutByNameResolvesAsThePlannerDoes() {
        // No name: Split for a podcast, which has no B-roll cell; the
        // virtual grids show people only; a missing name falls back to Split.
        #expect(!LayoutBreaks.hasBRollArea(name: nil, type: .podcast, layouts: []))
        for name in FramingMenu.virtualLayouts {
            #expect(!LayoutBreaks.hasBRollArea(name: name, type: .podcast, layouts: []))
        }
        #expect(!LayoutBreaks.hasBRollArea(name: "Deleted layout", type: .podcast, layouts: []))
        if let withCell = ScreenCropStore.builtIn.first(where: LayoutBreaks.hasBRollArea) {
            #expect(LayoutBreaks.hasBRollArea(name: withCell.name, type: .podcast, layouts: []))
        }
    }

    @Test func breaksOnlyWhereTheTalkerCutShowsTheTalker() {
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        func onTile(_ start: Double, _ end: Double, _ tile: Int) -> SpeakerTurn {
            SpeakerTurn(videoID: 1, start: start, end: end, cluster: tile, confidence: 1, tile: tile)
        }
        // Ann asks 0–1 s, Bob answers 1–10 s: the talker cut is on Bob from 1 s.
        let stretches = LayoutBreaks.talkerStretches(turns: [onTile(0, 1, 0), onTile(1, 10, 1)], tiles: tiles, range: 0...10)
        #expect(stretches.contains { $0.tile == 1 && abs($0.start - 1) < 1e-9 })
        let windows = LayoutBreaks.windows(turns: stretches, range: 0...10, split: 1.2, full: 1.2)
        #expect(!windows.isEmpty)
        for window in windows {
            #expect(stretches.contains { $0.tile == 1 && $0.start <= window.lowerBound + 1e-9 && $0.end >= window.upperBound - 1e-9 })
        }
        // A turn the planner ignores (under a second) gets no break of its own.
        let short = LayoutBreaks.talkerStretches(turns: [onTile(0, 2, 0), onTile(2, 2.9, 1), onTile(2.9, 6, 0)], tiles: tiles, range: 0...6)
        #expect(!short.contains { $0.tile == 1 })
        // No turn on any feed: nothing to break to.
        #expect(LayoutBreaks.talkerStretches(turns: [turn(0, 5)], tiles: [], range: 0...5).isEmpty)
    }

    @Test func spliceCutsTheLayoutAroundTheTalkersPicture() {
        func clip(track: Int, path: String) -> TimelineClip {
            var clip = TimelineClip()
            clip.track = track
            clip.videoFile = path
            clip.startTime = 0
            clip.duration = 10
            clip.sourceStart = 50
            clip.sourceEnd = 60
            return clip
        }
        var layout = TimelineDocument()
        layout.videoTrack = [clip(track: 0, path: "/a.mov"), clip(track: 1, path: "/a.mov")]
        layout.cropBlocks = [CropBlockItem(layout: CropLayoutRef(name: "Split"), startTime: 0, duration: 10)]
        var talker = TimelineDocument()
        talker.videoTrack = [clip(track: 0, path: "/talker.mov")]
        let spliced = LayoutBreaks.splice(layout: layout, talker: talker, windows: [2..<3.5, 6..<7])

        let talkerPieces = spliced.videoTrack.filter { $0.videoFile == "/talker.mov" }
        #expect(talkerPieces.map(\.startTime) == [2, 6])
        #expect(talkerPieces.map(\.duration) == [1.5, 1])
        // The talker piece plays the same source moment as the layout would have.
        #expect(talkerPieces.first?.sourceStart == 52)
        // Neither layout track plays inside a window.
        for piece in spliced.videoTrack where piece.videoFile == "/a.mov" {
            let middle = piece.startTime + piece.duration / 2
            #expect(!(2..<3.5).contains(middle) && !(6..<7).contains(middle))
        }
        #expect(spliced.videoTrack.filter { $0.videoFile == "/a.mov" && $0.track == 0 }.map(\.startTime) == [0, 3.5, 7])
        // The Split block covers only the layout's time; each window has a
        // Full Screen block of its own.
        #expect(spliced.cropBlocks.map(\.startTime) == [0, 2, 3.5, 6, 7])
        #expect(spliced.cropBlocks.map(\.duration) == [2, 1.5, 2.5, 1, 3])
        #expect(spliced.cropBlocks.map(\.layout.isFullScreen) == [false, true, false, true, false])
        // The renderer keeps every piece: a talker piece in a gap of the row
        // used to be read as under the last Split block and came out empty.
        let rendered = MultitrackRenderer.resolveClips(document: spliced, scenes: [])
        #expect(rendered.filter { $0.sourcePath == "/talker.mov" }.map(\.startTime) == [2, 6])
    }

    @Test func storedFramingsWithoutBreaksDecodeOff() throws {
        let old = try #require(Framing.split(#"{"layout":"Split","subject":"layout"}"#))
        #expect(old.layoutBreaks == nil)
        var framing = old
        framing.layoutBreaks = true
        framing.layoutBreakSplit = 1.2
        let round = try #require(Framing.split(framing.joined))
        #expect(round.layoutBreaks == true && round.layoutBreakSplit == 1.2 && round.layoutBreakFull == nil)
    }
}
