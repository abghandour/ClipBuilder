import CoreVideo
import Foundation
import Testing
@testable import Clip_Builder

@Suite("Visual speech activity")
struct VisualSpeechActivityTests {
    private func frame(width: Int, height: Int, draw: (UnsafeMutablePointer<UInt8>, Int) -> Void) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixelBuffer = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let base = CVPixelBufferGetBaseAddress(pixelBuffer)!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for y in 0..<height { for x in 0..<width {
            let p = base + y * rowBytes + x * 4
            p[0] = 40; p[1] = 40; p[2] = 40; p[3] = 255   // dark gray
        } }
        draw(base, rowBytes)
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        return pixelBuffer
    }

    @Test("a green border inside one cell scores that cell on several edges and not its neighbor")
    func borderScoresItsCell() throws {
        let width = 320, height = 180
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        let buffer = try frame(width: width, height: height) { base, rowBytes in
            // A 2 px green rectangle from (8,8) to (152,172): inside cell 0's
            // 20% edge bands, whose right band spans x 128…160.
            func paint(_ x: Int, _ y: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
                let p = base + y * rowBytes + x * 4; p[0] = b; p[1] = g; p[2] = r
            }
            for x in 8...152 { for y in [8, 9, 171, 172] { paint(x, y, 30, 220, 40) } }
            for y in 8...172 { for x in [8, 9, 151, 152] { paint(x, y, 30, 220, 40) } }
            // A green shirt in cell 1: a thick block, not a line.
            for x in 200...300 { for y in 60...170 { paint(x, y, 30, 200, 40) } }
        }
        let lit = VisualSpeechActivity.ringHues(buffer, tile: tiles[0])
        let neighbor = VisualSpeechActivity.ringHues(buffer, tile: tiles[1])
        #expect(lit[4] > 0.5 && lit[VisualSpeechActivity.hueBuckets + 4] > 0.5, "\(lit)")
        #expect(neighbor[4] == 0 && neighbor[VisualSpeechActivity.hueBuckets + 4] == 0, "\(neighbor)")
        #expect(lit.indices.filter { $0 != 4 && $0 != VisualSpeechActivity.hueBuckets + 4 }.allSatisfy { lit[$0] == 0 })
    }

    @Test("the highlight hue is the one that lights one moving slot at a time; a constant color is ignored")
    func highlightLearning() {
        let slots = 2, bins = 20, buckets = VisualSpeechActivity.hueBuckets
        var rings = [[[Double]]](repeating: [[Double]](repeating: [Double](repeating: 0, count: buckets * 2), count: bins), count: slots)
        for b in 0..<bins {
            let lit = b < 10 ? 0 : 1
            rings[lit][b][4] = 0.8; rings[lit][b][buckets + 4] = 0.8
            // Slot 0 always carries an orange line (a poster edge).
            rings[0][b][1] = 0.9; rings[0][b][buckets + 1] = 0.9
        }
        let frames = [[Int]](repeating: [Int](repeating: 1, count: bins), count: slots)
        let highlight = VisualSpeechActivity.highlightShares(rings: rings, frames: frames)
        #expect(highlight.count == 2)
        #expect(highlight[0].prefix(10).allSatisfy { $0 == 1 } && highlight[0].suffix(10).allSatisfy { $0 == 0 })
        #expect(highlight[1].prefix(10).allSatisfy { $0 == 0 } && highlight[1].suffix(10).allSatisfy { $0 == 1 })
        #expect(VisualSpeechActivity.lastHighlightHue == 4)
        // Nothing moving: no highlight.
        var still = rings
        for b in 0..<bins { still[0][b][4] = 0.8; still[0][b][buckets + 4] = 0.8; still[1][b][4] = 0; still[1][b][buckets + 4] = 0 }
        #expect(VisualSpeechActivity.highlightShares(rings: still, frames: frames).isEmpty)
    }

    /// Tiles are upright; a portrait phone recording decodes turned, so the
    /// cell must be read from the buffer's own frame.
    @Test func uprightTileMapsIntoTheTurnedBuffer() {
        let tile = PodcastTile(index: 3, x: 0.1, y: 0.2, w: 0.3, h: 0.4)
        #expect(VisualSpeechActivity.bufferTile(tile, orientation: .up) == tile)
        let right = VisualSpeechActivity.bufferTile(tile, orientation: .right)
        #expect(right.index == 3)
        #expect(abs(right.x - 0.2) < 1e-9 && abs(right.y - 0.6) < 1e-9)
        #expect(abs(right.w - 0.4) < 1e-9 && abs(right.h - 0.3) < 1e-9)
        let left = VisualSpeechActivity.bufferTile(tile, orientation: .left)
        #expect(abs(left.x - 0.4) < 1e-9 && abs(left.y - 0.1) < 1e-9)
        let down = VisualSpeechActivity.bufferTile(tile, orientation: .down)
        #expect(abs(down.x - 0.6) < 1e-9 && abs(down.y - 0.4) < 1e-9)
        #expect(abs(down.w - 0.3) < 1e-9 && abs(down.h - 0.4) < 1e-9)
    }
}

@Suite("Speaker tracker")
struct SpeakerTrackerTests {
    @Test("turns follow the highlighted slot and a one-bin flicker does not switch the speaker")
    func followsHighlight() {
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1, personKey: "host"),
                     PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1, personKey: "guest")]
        let bins = 40
        var highlight = [[Double]](repeating: [Double](repeating: 0, count: bins), count: 2)
        for b in 0..<bins { highlight[b < 20 ? 0 : 1][b] = 1 }
        highlight[0][10] = 0; highlight[1][10] = 1   // a flicker
        let activity = VisualSpeechActivity.Activity(binSeconds: 0.25,
            motion: [[Double]](repeating: [Double](repeating: 0, count: bins), count: 2), highlight: highlight)
        let outcome = SpeakerTracker.track(.init(audioWindows: [], activity: activity, speech: [0...10],
                                                 tiles: tiles, duration: 10), videoID: 7)
        #expect(outcome.turns.count == 2, "\(outcome.turns.map { ($0.start, $0.end, $0.tile) })")
        #expect(outcome.turns.first?.tile == 0 && outcome.turns.first?.personKey == "host" && outcome.turns.first?.start == 0)
        #expect(outcome.turns.last?.tile == 1 && outcome.turns.last?.personKey == "guest")
        #expect(abs((outcome.turns.first?.end ?? 0) - 5) < 0.3)
        #expect(outcome.turns.allSatisfy { $0.videoID == 7 && $0.confidence > 0.9 })
    }

    @Test("mouth motion decides without a highlight and silence splits turns")
    func mouthsAndSilence() {
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        let bins = 40
        var motion = [[Double]](repeating: [Double](repeating: 0.2, count: bins), count: 2)
        for b in 0..<bins { motion[b < 20 ? 0 : 1][b] = 3 }
        let activity = VisualSpeechActivity.Activity(binSeconds: 0.25, motion: motion)
        let outcome = SpeakerTracker.track(.init(audioWindows: [], activity: activity, speech: [0...4, 6...10],
                                                 tiles: tiles, duration: 10), videoID: 1)
        #expect(outcome.turns.map(\.tile) == [0, 1])
        #expect(outcome.turns.map { $0.start } == [0, 6])
    }

    @Test("the smoothed path pays to switch")
    func viterbi() {
        let path = SpeakerTracker.viterbi(scores: [[1, 0], [0.9, 1.0], [1, 0]], active: [true, true, true])
        #expect(path == [0, 0, 0])
        let real = SpeakerTracker.viterbi(scores: [[1, 0], [0, 1], [0, 1], [0, 1]], active: [true, true, true, true])
        #expect(real == [0, 1, 1, 1])
        #expect(SpeakerTracker.viterbi(scores: [[1, 0], [1, 0]], active: [true, false]) == [0, -1])
    }

    @Test("long lit stretches teach each tile its voice; a well-separated profile is trusted, a muddled one is not")
    func enrollmentFromBorder() {
        // Two tiles; 0.25 s bins over 20 s. Tile 0 lit alone for 0–8 s, tile 1 for 10–18 s.
        let binSeconds = 0.25
        let bins = 80
        let highlight: [[Double]] = [(0..<bins).map { $0 < 32 ? 1.0 : 0.0 }, (0..<bins).map { $0 >= 40 && $0 < 72 ? 1.0 : 0.0 }]
        let speech = [Bool](repeating: true, count: bins)
        // Voice windows of 1 s: tile 0's voice near +1, tile 1's near -1.
        func window(_ start: Double, _ value: Double) -> SpeakerFeatures.Window {
            SpeakerFeatures.Window(start: start, end: start + 1, vector: [value, value * 0.5, -value])
        }
        var windows: [SpeakerFeatures.Window] = []
        for i in 0..<8 { windows.append(window(Double(i), 1.0 + Double(i % 3) * 0.05)) }
        for i in 10..<18 { windows.append(window(Double(i), -1.0 - Double(i % 3) * 0.05)) }
        let vectors = SpeakerClustering.standardize(windows.map(\.vector))
        let enrollment = try! #require(SpeakerTracker.enroll(windows: windows, vectors: vectors, highlight: highlight,
                                                              speech: speech, binSeconds: binSeconds, slots: 2))
        #expect(enrollment.slotCount == 2)
        #expect(enrollment.windowsPerSlot == [0: 8, 1: 8])
        #expect(enrollment.separation > 1.8 && enrollment.trust == 1)
        // A window that sounds like tile 0 is placed on tile 0.
        let voice = SpeakerTracker.slotPosterior(vectors[0], enrollment: enrollment, slots: 2)
        #expect(voice[0] > 0.9 && voice[1] < 0.1)

        // Muddled voices: both tiles sound alike → low separation, no trust.
        var alike: [SpeakerFeatures.Window] = []
        for i in 0..<8 { alike.append(window(Double(i), Double(i % 4) * 0.5 - 0.75)) }
        for i in 10..<18 { alike.append(window(Double(i), Double(i % 4) * 0.5 - 0.75)) }
        let muddled = try! #require(SpeakerTracker.enroll(windows: alike, vectors: SpeakerClustering.standardize(alike.map(\.vector)),
                                                          highlight: highlight, speech: speech, binSeconds: binSeconds, slots: 2))
        #expect(muddled.separation < 0.8 && muddled.trust == 0)

        // A stretch shorter than four seconds teaches nothing.
        let brief: [[Double]] = [(0..<bins).map { $0 < 12 ? 1.0 : 0.0 }, (0..<bins).map { $0 >= 40 && $0 < 72 ? 1.0 : 0.0 }]
        #expect(SpeakerTracker.enroll(windows: windows, vectors: vectors, highlight: brief, speech: speech,
                                      binSeconds: binSeconds, slots: 2) == nil)
    }

    /// Two tiles over 0.25 s bins: tile 0 lit alone for 0–8 s and 18–26 s,
    /// tile 1 for 10–18 s; a two-second border hop to tile 1 at 20–22 s.
    /// One-second voice windows: tile 0's voice near +1, tile 1's near −1.
    private func hopFixture(hopVoice: Double) -> SpeakerTracker.Input {
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1, personKey: "host"),
                     PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1, personKey: "guest")]
        let bins = 104
        var highlight = [[Double]](repeating: [Double](repeating: 0, count: bins), count: 2)
        for b in 0..<bins {
            let seconds = Double(b) * 0.25
            let hop = seconds >= 20 && seconds < 22
            if seconds < 8 || (seconds >= 18 && !hop) { highlight[0][b] = 1 }
            if (seconds >= 10 && seconds < 18) || hop { highlight[1][b] = 1 }
        }
        func window(_ start: Double, _ value: Double) -> SpeakerFeatures.Window {
            SpeakerFeatures.Window(start: start, end: start + 1, vector: [value, value * 0.5, -value])
        }
        var windows: [SpeakerFeatures.Window] = []
        for i in 0..<8 { windows.append(window(Double(i), 1.0 + Double(i % 3) * 0.05)) }
        for i in 10..<18 { windows.append(window(Double(i), -1.0 - Double(i % 3) * 0.05)) }
        for i in 18..<26 {
            let hop = i >= 20 && i < 22
            windows.append(window(Double(i), (hop ? hopVoice : 1.0) + Double(i % 3) * 0.05))
        }
        let activity = VisualSpeechActivity.Activity(binSeconds: 0.25,
            motion: [[Double]](repeating: [Double](repeating: 0, count: bins), count: 2), highlight: highlight)
        return .init(audioWindows: windows, activity: activity, speech: [0...26], tiles: tiles, duration: 26)
    }

    @Test("a trusted voice holds the speaker through a border hop to another tile; a real handover still switches")
    func trustedVoiceHoldsThroughBorderHop() {
        let reaction = SpeakerTracker.track(hopFixture(hopVoice: 1.0), videoID: 1)
        #expect(reaction.enrollment?.trust == 1)
        #expect(reaction.turns.map(\.tile) == [0, 1, 0], "\(reaction.turns.map { ($0.start, $0.end, $0.tile) })")
        #expect(reaction.disagreement.bins == 8 && reaction.disagreement.followedAudio == 8)
        #expect(reaction.turns.last?.end == 26)
        // With the voice trusted, confidence is the voice's support for the chosen tile.
        // (The middle turn spans the unvoiced 8–10 s gap, so its support is lower.)
        #expect(reaction.turns.allSatisfy { $0.confidence > 0.7 }, "\(reaction.turns.map(\.confidence))")

        let handover = SpeakerTracker.track(hopFixture(hopVoice: -1.0), videoID: 1)
        #expect(handover.turns.map(\.tile) == [0, 1, 0, 1, 0], "\(handover.turns.map { ($0.start, $0.end, $0.tile) })")
        #expect(handover.disagreement.bins == 0)
    }

    @Test("rows attributed by hand teach the tiles their voices without any border")
    func correctionsTeachVoices() {
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        let bins = 72
        func window(_ start: Double, _ value: Double) -> SpeakerFeatures.Window {
            SpeakerFeatures.Window(start: start, end: start + 1, vector: [value, value * 0.5, -value])
        }
        var windows: [SpeakerFeatures.Window] = []
        for i in 0..<8 { windows.append(window(Double(i), 1.0 + Double(i % 3) * 0.05)) }
        for i in 10..<18 { windows.append(window(Double(i), -1.0 - Double(i % 3) * 0.05)) }
        let activity = VisualSpeechActivity.Activity(binSeconds: 0.25,
            motion: [[Double]](repeating: [Double](repeating: 0, count: bins), count: 2))
        var input = SpeakerTracker.Input(audioWindows: windows, activity: activity, speech: [0...18], tiles: tiles, duration: 18)
        #expect(SpeakerTracker.track(input, videoID: 1).enrollment == nil)
        input.corrections = [.init(range: 0...8, slot: 0), .init(range: 10...18, slot: 1)]
        let outcome = SpeakerTracker.track(input, videoID: 1)
        let enrollment = try! #require(outcome.enrollment)
        #expect(enrollment.slotCount == 2 && enrollment.trust == 1)
        #expect(enrollment.correctionWindows == 16)
        #expect(outcome.turns.map(\.tile) == [0, 1], "\(outcome.turns.map { ($0.start, $0.end, $0.tile) })")
    }

    @Test("remembered voices enroll tiles the border never taught, never count as the file's own teaching, and follow the file's dimension")
    func priorsSeedEnrollment() {
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        let bins = 72
        // Unit embeddings: tile 0's voice near e0, tile 1's near e1.
        func window(_ start: Double, _ vector: [Double]) -> SpeakerFeatures.Window {
            SpeakerFeatures.Window(start: start, end: start + 1, vector: SpeakerClustering.normalized(vector))
        }
        var windows: [SpeakerFeatures.Window] = []
        for i in 0..<8 { windows.append(window(Double(i), [1, Double(i % 3) * 0.05, 0])) }
        for i in 10..<18 { windows.append(window(Double(i), [Double(i % 3) * 0.05, 1, 0])) }
        let activity = VisualSpeechActivity.Activity(binSeconds: 0.25,
            motion: [[Double]](repeating: [Double](repeating: 0, count: bins), count: 2))
        var input = SpeakerTracker.Input(audioWindows: windows, activity: activity, speech: [0...18], tiles: tiles,
                                         duration: 18, featureKind: .embedding)
        #expect(SpeakerTracker.track(input, videoID: 1).enrollment == nil)
        input.priors = [.init(slot: 0, vector: [1, 0, 0], windows: 100), .init(slot: 1, vector: [0, 1, 0], windows: 100)]
        let outcome = SpeakerTracker.track(input, videoID: 1)
        let enrollment = try! #require(outcome.enrollment)
        #expect(enrollment.priorSlots == [0, 1] && enrollment.slotCount == 2)
        #expect(enrollment.fileCentroids.isEmpty, "nothing here taught a voice; the memory is not the file's own")
        #expect(enrollment.trust == 1)
        #expect(outcome.turns.map(\.tile) == [0, 1], "\(outcome.turns.map { ($0.start, $0.end, $0.tile) })")

        // Tile 0 attributed by hand, tile 1 only remembered: the file teaches 0 alone.
        input.corrections = [.init(range: 0...8, slot: 0)]
        input.priors = [.init(slot: 1, vector: [0, 1, 0], windows: 100)]
        let mixed = try! #require(SpeakerTracker.track(input, videoID: 1).enrollment)
        #expect(Set(mixed.fileCentroids.keys) == [0] && mixed.priorSlots == [1])
        #expect(mixed.correctionWindowsPerSlot[0] == 8)

        // A memory of another dimension (an older model) is ignored.
        input.corrections = []
        input.priors = [.init(slot: 0, vector: [1, 0], windows: 100), .init(slot: 1, vector: [0, 1], windows: 100)]
        #expect(SpeakerTracker.track(input, videoID: 1).enrollment == nil)
    }
}

extension SpeakerTrackerTests {
    /// One camera, two people: the half-frame tiles' mouth motion flips
    /// almost at random while the voices are certain and swap at 5 s. The
    /// voices should set the turns, with each voice's weakly preferred tile.
    @Test("certain voices outweigh noisy mouths when the picture taught nothing")
    func voicesLeadWhenMouthsAreNoise() {
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1), PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1)]
        let bins = 40
        var motion = [[Double]](repeating: [Double](repeating: 0.2, count: bins), count: 2)
        // Mouths: while voice A speaks tile 1 is the lively one in three bins
        // of five and tile 0 in the other two; while voice B speaks the other
        // way round. Each voice leans to its own tile, but only weakly, and
        // two bins in five point at the wrong person (as a two-shot with
        // both faces near the seam gives).
        for b in 0..<bins {
            let own = b < 20 ? 1 : 0
            let lively = b % 5 < 3 ? own : 1 - own
            motion[lively][b] = 3
        }
        func window(_ start: Double, _ value: Double) -> SpeakerFeatures.Window {
            SpeakerFeatures.Window(start: start, end: start + 1, vector: [value, value * 0.5, -value])
        }
        var windows: [SpeakerFeatures.Window] = []
        for i in 0..<5 { windows.append(window(Double(i), 1.0 + Double(i % 3) * 0.05)) }
        for i in 5..<10 { windows.append(window(Double(i), -1.0 - Double(i % 3) * 0.05)) }
        let activity = VisualSpeechActivity.Activity(binSeconds: 0.25, motion: motion)
        let outcome = SpeakerTracker.track(.init(audioWindows: windows, activity: activity, speech: [0...10],
                                                 tiles: tiles, duration: 10), videoID: 1)
        #expect(outcome.enrollment == nil, "no border, no corrections: nothing taught")
        #expect(outcome.clusterCount == 2, "clusters=\(outcome.clusterCount) slots=\(outcome.clusterSlots) affinity=\(outcome.affinity) voices@2=\(outcome.bins[2].voices) voices@30=\(outcome.bins[30].voices) mouths@2=\(outcome.bins[2].mouths) path=\(outcome.path)")
        #expect(outcome.turns.count == 2, "\(outcome.turns.map { ($0.start, $0.end, $0.tile, $0.cluster) }) clusters=\(outcome.clusterCount) slots=\(outcome.clusterSlots) affinity=\(outcome.affinity) voices@2=\(outcome.bins[2].voices) voices@30=\(outcome.bins[30].voices) mouths@2=\(outcome.bins[2].mouths) path=\(outcome.path)")
        #expect(abs((outcome.turns.first?.end ?? 0) - 5) <= 0.5, "the handover follows the voices, not the mouths")
        #expect(outcome.turns.first?.cluster != outcome.turns.last?.cluster)
        #expect(outcome.turns.first?.tile != outcome.turns.last?.tile, "each voice keeps the tile it leans to")
    }
}

extension SpeakerTrackerTests {
    /// A two-shot interview on neural embeddings: the host speaks for the
    /// first half, the guest for the second, and the guest's mouth is the
    /// livelier one throughout (nodding along), so both voices lean toward
    /// the guest's tile when read alone.
    private func twoShot(priors: [SpeakerTracker.Prior] = []) -> SpeakerTracker.Input {
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1, personKey: "host"),
                     PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1, personKey: "guest")]
        let bins = 80
        var motion = [[Double]](repeating: [Double](repeating: 0.2, count: bins), count: 2)
        for b in 0..<bins {
            // Three bins in five light the guest, two the host, whoever speaks.
            motion[b % 5 < 3 ? 1 : 0][b] = 3
        }
        func window(_ start: Double, _ vector: [Double]) -> SpeakerFeatures.Window {
            SpeakerFeatures.Window(start: start, end: start + 1, vector: SpeakerClustering.normalized(vector))
        }
        var windows: [SpeakerFeatures.Window] = []
        for i in 0..<10 { windows.append(window(Double(i), [1, Double(i % 3) * 0.05, 0])) }
        for i in 10..<20 { windows.append(window(Double(i), [Double(i % 3) * 0.05, 1, 0])) }
        let activity = VisualSpeechActivity.Activity(binSeconds: 0.25, motion: motion)
        return .init(audioWindows: windows, activity: activity, speech: [0...20], tiles: tiles,
                     duration: 20, featureKind: .embedding, priors: priors)
    }

    @Test("two distinct voices never share a tile: the voice that leans to a taken tile takes the other one")
    func distinctVoicesTakeDistinctTiles() {
        let outcome = SpeakerTracker.track(twoShot(), videoID: 1)
        #expect(outcome.clusterCount == 2 && outcome.anchors.isEmpty)
        #expect(Set(outcome.clusterSlots.values) == [0, 1], "\(outcome.clusterSlots) affinity=\(outcome.affinity)")
        #expect(outcome.turns.count == 2, "\(outcome.turns.map { ($0.start, $0.end, $0.tile, $0.cluster) })")
        #expect(outcome.turns.first?.tile != outcome.turns.last?.tile, "\(outcome.turns.map { ($0.start, $0.end, $0.tile) })")
        #expect(abs((outcome.turns.first?.end ?? 0) - 10) <= 0.5, "the handover follows the voices")
    }

    /// The Alice Pereira interview (2026-11-25) in small: the guest talks
    /// 52 of 60 seconds, and the host's tile is the restless one, so both
    /// voices lean toward it: the guest's 62% of her time, the host's 80%
    /// of his. By raw sums the guest's long answers own the host's tile.
    private func longAnswers() -> SpeakerTracker.Input {
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1, personKey: "guest"),
                     PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1, personKey: "host")]
        let bins = 240, guestBins = 208
        var motion = [[Double]](repeating: [Double](repeating: 1, count: bins), count: 2)
        // The host's tile moves four times as much two bins in five while
        // the guest speaks, and all the time while the host does.
        for b in 0..<bins where b >= guestBins || b % 5 >= 3 { motion[1][b] = 4 }
        func window(_ start: Double, _ vector: [Double]) -> SpeakerFeatures.Window {
            SpeakerFeatures.Window(start: start, end: start + 1, vector: SpeakerClustering.normalized(vector))
        }
        var windows: [SpeakerFeatures.Window] = []
        for i in 0..<52 { windows.append(window(Double(i), [1, Double(i % 3) * 0.05, 0])) }
        for i in 52..<60 { windows.append(window(Double(i), [Double(i % 3) * 0.05, 1, 0])) }
        let activity = VisualSpeechActivity.Activity(binSeconds: 0.25, motion: motion)
        return .init(audioWindows: windows, activity: activity, speech: [0...60], tiles: tiles,
                     duration: 60, featureKind: .embedding)
    }

    @Test("the voice that talks longest does not take the tile another voice sits on more of its own time")
    func talkTimeDoesNotDecideTheTile() throws {
        let outcome = SpeakerTracker.track(longAnswers(), videoID: 1)
        #expect(outcome.clusterCount == 2 && outcome.anchors.isEmpty)
        func tile(at time: Double) -> Int? { outcome.turns.first { $0.start <= time && time < $0.end }?.tile }
        let guestCluster = try #require(outcome.turns.first { $0.start <= 10 && 10 < $0.end }?.cluster)
        let hostCluster = try #require(outcome.turns.first { $0.start <= 56 && 56 < $0.end }?.cluster)
        #expect(guestCluster != hostCluster)
        // The premise: both voices lean to the host's tile, and the raw sum
        // there is the guest's by a wide margin.
        let guest = outcome.affinity[guestCluster], host = outcome.affinity[hostCluster]
        #expect(guest[1] > guest[0] && host[1] > host[0], "affinity=\(outcome.affinity)")
        #expect(guest[1] > 3 * host[1], "affinity=\(outcome.affinity)")
        #expect(host[1] / (host[0] + host[1]) > guest[1] / (guest[0] + guest[1]), "affinity=\(outcome.affinity)")
        // The ranking: each voice gets the tile it goes with beyond chance.
        #expect(outcome.clusterSlots[guestCluster] == 0 && outcome.clusterSlots[hostCluster] == 1,
                "\(outcome.clusterSlots) affinity=\(outcome.affinity)")
        #expect(tile(at: 10) == 0 && tile(at: 40) == 0 && tile(at: 56) == 1,
                "\(outcome.turns.map { ($0.start, $0.end, $0.tile) })")
    }

    @Test("a remembered voice anchors its cluster to its tile when the border taught nothing")
    func rememberedVoiceAnchorsCluster() {
        // Only the host's voice is remembered, and it is the first voice.
        let outcome = SpeakerTracker.track(twoShot(priors: [.init(slot: 0, vector: [1, 0, 0], windows: 60)]), videoID: 1)
        #expect(outcome.enrollment == nil, "one remembered voice alone enrolls nothing")
        #expect(outcome.anchors.values.contains(0), "\(outcome.anchors)")
        let first = outcome.turns.first
        #expect(first?.tile == 0 && first?.personKey == "host", "\(outcome.turns.map { ($0.start, $0.end, $0.tile, $0.personKey ?? "-") })")
        #expect(outcome.turns.last?.tile == 1, "\(outcome.turns.map { ($0.start, $0.end, $0.tile) })")
        // A memory of another dimension, or of a voice unlike either cluster, anchors nothing.
        #expect(SpeakerTracker.anchoredClusters(centroids: [[1, 0, 0], [0, 1, 0]], priors: [.init(slot: 0, vector: [1, 0], windows: 9)],
                                                slots: 2, geometry: .cosine).isEmpty)
        #expect(SpeakerTracker.anchoredClusters(centroids: [[1, 0, 0], [0, 1, 0]], priors: [.init(slot: 0, vector: [0, 0, 1], windows: 9)],
                                                slots: 2, geometry: .cosine).isEmpty)
        #expect(SpeakerTracker.anchoredClusters(centroids: [[1, 0, 0], [0, 1, 0]], priors: [.init(slot: 1, vector: [0, 1, 0], windows: 9)],
                                                slots: 2, geometry: .cosine) == [1: 1])
        // Two memories nearest the same cluster: the better-attested one
        // takes it and the other anchors nothing, never the runner-up.
        #expect(SpeakerTracker.anchoredClusters(centroids: [[1, 0, 0], [0, 1, 0]],
                                                priors: [.init(slot: 1, vector: [0.8, 0.6, 0], windows: 9),
                                                         .init(slot: 0, vector: [1, 0, 0], windows: 90)],
                                                slots: 2, geometry: .cosine) == [0: 0])
        #expect(!SpeakerTracker.distinctVoices([[1, 0, 0], [0.9, 0.1, 0]], geometry: .cosine), "one talker split in two")
        #expect(SpeakerTracker.distinctVoices([[1, 0, 0], [0, 1, 0]], geometry: .cosine))
        #expect(!SpeakerTracker.distinctVoices([[1, 0, 0], [0, 1, 0]], geometry: .standardized))
    }

    @Test("with more tiles than voices, elimination alone never places a voice that has no preference")
    func eliminationNeedsOneTileLeft() {
        var input = twoShot(priors: [.init(slot: 0, vector: [1, 0, 0], windows: 60)])
        input.tiles.append(PodcastTile(index: 2, x: 0, y: 0, w: 1, h: 1, personKey: "producer"))
        // Three tiles' mouths move alike: the second voice prefers nothing.
        let bins = input.activity.motion[0].count
        input.activity.motion = [[Double]](repeating: [Double](repeating: 1, count: bins), count: 3)
        let outcome = SpeakerTracker.track(input, videoID: 1)
        #expect(outcome.anchors == [0: 0], "\(outcome.anchors)")
        #expect(outcome.turns.first?.tile == 0, "the remembered voice still owns its tile")
        #expect(outcome.turns.count == 1, "the unplaced voice follows nothing: \(outcome.turns.map { ($0.start, $0.end, $0.tile) })")
        #expect(outcome.voiceTrust == SpeakerTracker.blindTrust)
    }

    @Test("a short reply the placed voice backs survives the turn cleanup")
    func placedVoiceKeepsShortReply() {
        // Host speaks 0–8 s, guest answers 8–10 s, host resumes 10–18 s; no
        // border, only the guest's remembered voice.
        let tiles = [PodcastTile(index: 0, x: 0, y: 0, w: 0.5, h: 1, personKey: "host"),
                     PodcastTile(index: 1, x: 0.5, y: 0, w: 0.5, h: 1, personKey: "guest")]
        func window(_ start: Double, _ vector: [Double]) -> SpeakerFeatures.Window {
            SpeakerFeatures.Window(start: start, end: start + 1, vector: SpeakerClustering.normalized(vector))
        }
        var windows: [SpeakerFeatures.Window] = []
        for i in 0..<8 { windows.append(window(Double(i), [1, Double(i % 3) * 0.05, 0])) }
        for i in 8..<10 { windows.append(window(Double(i), [Double(i % 3) * 0.05, 1, 0])) }
        for i in 10..<18 { windows.append(window(Double(i), [1, Double(i % 3) * 0.05, 0])) }
        let activity = VisualSpeechActivity.Activity(binSeconds: 0.25,
            motion: [[Double]](repeating: [Double](repeating: 1, count: 72), count: 2))
        let outcome = SpeakerTracker.track(.init(audioWindows: windows, activity: activity, speech: [0...18], tiles: tiles,
                                                 duration: 18, featureKind: .embedding,
                                                 priors: [.init(slot: 1, vector: [0, 1, 0], windows: 60)]), videoID: 1)
        #expect(outcome.turns.map(\.tile) == [0, 1, 0], "\(outcome.turns.map { ($0.start, $0.end, $0.tile, $0.confidence) })")
        let words = stride(from: 0.0, to: 18, by: 0.5).map { TranscriptWord(word: "w", start: $0, end: $0 + 0.4) }
        let kept = PodcastAnalysisService.cleaned(outcome.turns, words: words, audioTrust: outcome.voiceTrust, log: { _ in })
        #expect(kept.count == 3, "\(kept.map { ($0.start, $0.end, $0.tile) })")
        let folded = PodcastAnalysisService.cleaned(outcome.turns, words: words, audioTrust: 0, log: { _ in })
        #expect(folded.count == 1, "without voice trust the reply folds into the host: \(folded.map { ($0.start, $0.end, $0.tile) })")
    }
}
