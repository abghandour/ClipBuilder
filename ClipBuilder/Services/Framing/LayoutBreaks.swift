import Foundation

/// A layout with full-screen breaks (`Framing.layoutBreaks`): the cut shows
/// its layout (a guest-over-host Split) and every few seconds cuts to
/// whoever is talking, full screen, for about a second, then back. Like
/// @peacegrappler_podcast's Chris Taco reel (docs/IG-Reel-Parity-Plan.md).
nonisolated enum LayoutBreaks {
    static let defaultSplit = 2.0
    static let defaultFull = 1.2
    /// Shortest break worth cutting to, and the least layout kept at the end.
    static let minimumFull = 0.8
    static let tail = 0.5

    /// The layout a composed cut shows, or nil for any other cut.
    static func layout(of document: TimelineDocument) -> ScreenCropLayout? {
        for clip in document.videoTrack {
            if case .composed(let layout, _, _) = clip.framingPlan { return layout }
        }
        return nil
    }

    /// The layout has a cell for B-roll; without one, B-roll covers the whole frame.
    static func hasBRollArea(_ layout: ScreenCropLayout) -> Bool {
        layout.areas.contains { $0.role == .broll }
    }

    /// The same answer for a layout by name, resolved as FramingPlanner
    /// resolves it: the default for the video type, the virtual grids
    /// (people only), and a missing name falling back to the first built-in.
    static func hasBRollArea(name: String?, type: VideoType?, layouts: [ScreenCropLayout]) -> Bool {
        let name = name ?? (type == .screen ? "Screen + presenter" : "Split")
        guard !FramingMenu.virtualLayouts.contains(name) else { return false }
        let layout = (layouts + ScreenCropStore.builtIn).first { $0.name == name } ?? ScreenCropStore.builtIn[0]
        return hasBRollArea(layout)
    }

    /// The shot clock the break's talker cut runs on: it follows the talker
    /// as soon as a turn counts, and holds one person as long as allowed.
    static let talkerTimings = (max: TalkerShotPlanning.maxRange.upperBound, min: TalkerShotPlanning.minRange.lowerBound)

    /// The stretches (source seconds) where the talker cut shows the person
    /// actually talking: the same segments and shot clock its planner uses,
    /// so a break never lands on a listener, a forced cut, or a turn the
    /// planner ignores. Empty when no turn maps to a feed.
    static func talkerStretches(turns: [SpeakerTurn], tiles: [PodcastTile], range: ClosedRange<Double>) -> [SpeakerTurn] {
        let segments = CropRecipePlanner.segments(turns: turns, tiles: tiles, range: range, hold: 0)
        let events = TalkerShotPlanning.events(segments: segments, range: range, order: tiles.map(\.index),
                                               maxShot: talkerTimings.max, minShot: talkerTimings.min)
        var result: [SpeakerTurn] = []
        for (index, event) in events.enumerated() {
            let end = events[safe: index + 1]?.time ?? range.upperBound
            for segment in segments where segment.talker == event.tile && segment.end > event.time && segment.start < end {
                result.append(SpeakerTurn(videoID: 0, start: max(segment.start, event.time), end: min(segment.end, end),
                                          cluster: segment.talker, confidence: 1, tile: segment.talker))
            }
        }
        return result
    }

    /// The break windows on a cut's clock (0 = the cut's start, which plays
    /// `range.lowerBound` of the source). The layout holds `split` seconds,
    /// then the picture goes full screen for up to `full` seconds while one
    /// person keeps talking; a break never crosses a speaker change or
    /// covers B-roll (`avoiding`, on the cut's clock), and the cut ends on
    /// the layout.
    static func windows(turns: [SpeakerTurn], range: ClosedRange<Double>, avoiding: [Range<Double>] = [],
                        split: Double? = nil, full: Double? = nil) -> [Range<Double>] {
        let split = max(0.5, split ?? defaultSplit), full = max(minimumFull, full ?? defaultFull)
        let length = range.upperBound - range.lowerBound
        guard length > 0 else { return [] }
        // Talking stretches on the cut's clock, one speaker each.
        var talking: [Range<Double>] = []
        for turn in turns {
            let from: Double = max(turn.start, range.lowerBound) - range.lowerBound
            let to: Double = min(turn.end, range.upperBound) - range.lowerBound
            if to - from >= minimumFull { talking.append(from..<to) }
        }
        talking.sort { $0.lowerBound < $1.lowerBound }
        let blocked = avoiding.sorted { $0.lowerBound < $1.lowerBound }
        var result: [Range<Double>] = []
        var layoutSince = 0.0
        var guardCount = 0
        while guardCount < 1000 {
            guardCount += 1
            var start = layoutSince + split
            // Wait for someone to be talking, and for any B-roll to end.
            guard let turn = talking.first(where: { $0.upperBound - max($0.lowerBound, start) >= minimumFull }) else { break }
            start = max(start, turn.lowerBound)
            // B-roll that ended after the layout came back, or covers the
            // start: the layout gets its full time again after it.
            if let cover = blocked.filter({ !$0.isEmpty && $0.upperBound > layoutSince + 1e-9 && $0.lowerBound <= start })
                .max(by: { $0.upperBound < $1.upperBound }) {
                layoutSince = cover.upperBound
                continue
            }
            var end = min(start + full, turn.upperBound, length - tail)
            let next = blocked.first(where: { !$0.isEmpty && $0.lowerBound > start })
            if let next { end = min(end, next.lowerBound) }
            guard end - start >= minimumFull - 1e-9 else {
                if let next, next.lowerBound - start < minimumFull - 1e-9 {
                    // B-roll comes too soon: wait it out.
                    layoutSince = max(layoutSince, next.upperBound)
                } else {
                    // Too short here: try again after this stretch.
                    layoutSince = max(layoutSince + 0.25, end - split + 0.25)
                }
                if start >= length - tail { break }
                continue
            }
            result.append(start..<end)
            layoutSince = end
        }
        return result
    }

    /// The layout cut with each window replaced by the talker cut's picture:
    /// the layout's clips are cut out of the windows, the talker's clips kept
    /// only inside them, and the crop block covers only the layout's time,
    /// each window under a Full Screen block. Cutaways and other overlays stay as they are.
    static func splice(layout: TimelineDocument, talker: TimelineDocument, windows: [Range<Double>]) -> TimelineDocument {
        guard !windows.isEmpty else { return layout }
        var result = layout
        let edges = windows.flatMap { [$0.lowerBound, $0.upperBound] }
        func inside(_ clip: TimelineClip) -> Bool {
            let middle = clip.startTime + clip.duration / 2
            return windows.contains { $0.contains(middle) }
        }
        // Layout footage: cut at every edge, drop what plays inside a window.
        var kept: [TimelineClip] = []
        for clip in layout.videoTrack {
            guard !clip.isCutaway, !clip.bumper else { kept.append(clip); continue }
            kept += pieces(of: clip, at: edges).filter { !inside($0) }
        }
        // The talker's picture, inside the windows only, on the first track.
        for clip in talker.videoTrack where !clip.isCutaway && !clip.bumper && clip.track == 0 {
            kept += pieces(of: clip, at: edges).filter(inside)
        }
        result.videoTrack = kept.sorted { ($0.track, $0.startTime) < ($1.track, $1.startTime) }
        // The crop block(s), with the windows taken out.
        var blocks: [CropBlockItem] = []
        for block in layout.cropBlocks {
            var from = block.startTime
            let end = block.startTime + block.duration
            for window in windows.sorted(by: { $0.lowerBound < $1.lowerBound })
            where window.upperBound > from && window.lowerBound < end {
                if window.lowerBound - from > 0.01 {
                    var piece = block
                    piece.uid = blocks.isEmpty && from == block.startTime ? block.uid : UUID()
                    piece.startTime = from
                    piece.duration = window.lowerBound - from
                    blocks.append(piece)
                }
                from = max(from, window.upperBound)
            }
            if end - from > 0.01 {
                var piece = block
                piece.uid = from == block.startTime ? block.uid : UUID()
                piece.startTime = from
                piece.duration = end - from
                blocks.append(piece)
            }
        }
        // Each window gets its own Full Screen block. A gap in the row would
        // not do: the renderer reads a clip past the row's blocks as under the
        // last one, and a talker piece before that block comes out empty.
        for window in windows {
            blocks.append(CropBlockItem(layout: .fullScreen, startTime: window.lowerBound,
                                        duration: window.upperBound - window.lowerBound))
        }
        result.cropBlocks = blocks.sorted { $0.startTime < $1.startTime }
        return result
    }

    /// A clip cut at every edge inside it.
    static func pieces(of clip: TimelineClip, at edges: [Double]) -> [TimelineClip] {
        var result: [TimelineClip] = []
        var rest = clip
        for edge in edges.sorted() where edge > rest.startTime + 0.01 && edge < rest.startTime + rest.duration - 0.01 {
            guard let split = TimelineSplit.pieces(rest, at: edge, minimum: 0.01) else { continue }
            var head = split.head
            head.precision = .speech
            result.append(head)
            rest = split.tail
            rest.precision = .speech
        }
        result.append(rest)
        return result
    }
}
