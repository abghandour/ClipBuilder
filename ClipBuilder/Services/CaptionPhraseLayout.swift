import Foundation

/// "Move each phrase" (`CaptionStyle.phraseLayout == "varied"`): each page
/// gets its own alignment and height from a seeded rotation, never the same
/// pair twice in a row, and never a height that would cover a fixed overlay
/// (the title) while it is on screen.
nonisolated enum CaptionPhraseLayout {
    static let alignments = ["leading", "center", "trailing"]
    /// Caption centres, as fractions of the frame height.
    static let heights: [Double] = [0.50, 0.57, 0.64]
    /// The box centre across the frame for each alignment. A wide page is
    /// kept inside the frame, so it sits at the edge; a narrow one moves.
    static let centers: [String: Double] = ["leading": 0.32, "center": 0.5, "trailing": 0.68]
    /// Half of a two-row caption's height, as a share of the frame height.
    static let halfHeight = 0.06

    /// Where a fixed overlay is on screen: seconds on the pages' clock and
    /// its top and bottom as fractions of the frame height.
    struct Band: Equatable, Sendable {
        var start: Double
        var end: Double
        var top: Double
        var bottom: Double

        init(start: Double, end: Double, top: Double, bottom: Double) {
            self.start = start
            self.end = end
            self.top = min(top, bottom)
            self.bottom = max(top, bottom)
        }

        func shifted(by seconds: Double) -> Band {
            Band(start: start + seconds, end: end + seconds, top: top, bottom: bottom)
        }
    }

    /// One page's place.
    struct Slot: Equatable, Sendable {
        var alignment: String
        var height: Double

        var position: CustomPosition { CustomPosition(x: CaptionPhraseLayout.centers[alignment] ?? 0.5, y: height) }
    }

    /// The bands of an overlay's texts: each text's window and box, offset
    /// by the block's start. A text with no size is taken as two lines of
    /// its font on a 1920-pixel-high frame.
    static func bands(of blocks: [OverlayBlockItem]) -> [Band] {
        blocks.flatMap { block in
            block.composition.texts.compactMap { text -> Band? in
                let start = block.startTime + max(0, text.startTime)
                let end = text.unbounded ? block.endTime : min(block.endTime, block.startTime + text.endTime)
                return band(of: text, start: start, end: end)
            }
        }
    }

    /// The bands of a document's placed overlays, whether its overlay
    /// blocks are still blocks or were already flattened for a render
    /// (`expandingOverlayBlocks` clears the blocks and marks the texts of
    /// an exact-placement block `keepsPlacement`).
    static func bands(of document: TimelineDocument) -> [Band] {
        bands(of: document.overlayBlocks.filter(\.exactPlacement))
            + document.textOverlays.filter(\.keepsPlacement).compactMap {
                band(of: $0, start: max(0, $0.startTime), end: $0.endTime)
            }
    }

    /// A still preview draws one caption page with the overlay as it is at
    /// `time` on the block's clock: the bands on screen then, held over the
    /// page's whole `start...end` so the page is placed clear of them.
    static func stillBands(of block: OverlayBlockItem, at time: Double, start: Double, end: Double) -> [Band] {
        bands(of: [block].filter(\.exactPlacement))
            .filter { $0.start <= time && time < $0.end }
            .map { Band(start: min(start, end), end: max(start, end).nextUp, top: $0.top, bottom: $0.bottom) }
    }

    private static func band(of text: TextOverlayItem, start: Double, end: Double) -> Band? {
        guard let y = text.yFrac, end > start else { return nil }
        let height = text.hFrac ?? 0
        let half = height > 0 ? height / 2 : Double(text.fontsize) * 1.3 / 1920
        return Band(start: start, end: end, top: y - half, bottom: y + half)
    }

    /// Heights a page from `start` to `end` may use: those clear of every
    /// band on screen with it. When none is clear, the one that covers the
    /// least.
    static func clearHeights(start: Double, end: Double, bands: [Band]) -> [Double] {
        let active = bands.filter { $0.start < end && $0.end > start }
        guard !active.isEmpty else { return heights }
        func overlap(_ height: Double) -> Double {
            active.reduce(0) { total, band in
                total + max(0, min(band.bottom, height + halfHeight) - max(band.top, height - halfHeight))
            }
        }
        let clear = heights.filter { overlap($0) <= 0 }
        if !clear.isEmpty { return clear }
        let least = heights.map(overlap).min() ?? 0
        return heights.filter { overlap($0) <= least + 1e-9 }
    }

    /// One slot per page, in order. `pages` are each page's start and end.
    static func schedule(pages: [(start: Double, end: Double)], bands: [Band], seed: UInt64 = 0) -> [Slot] {
        var state = seed &+ 0x9E37_79B9_7F4A_7C15
        func next() -> UInt64 {
            // SplitMix64: stable across launches and Macs.
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        var slots: [Slot] = []
        for page in pages {
            let allowed = clearHeights(start: page.start, end: page.end, bands: bands)
            var candidates = alignments.flatMap { alignment in allowed.map { Slot(alignment: alignment, height: $0) } }
            if let last = slots.last {
                let fresh = candidates.filter { $0 != last }
                if !fresh.isEmpty { candidates = fresh }
            }
            slots.append(candidates[Int(next() % UInt64(candidates.count))])
        }
        return slots
    }

    /// A seed from the words, so a page lands in the same place in the
    /// preview, the render and the Builder.
    static func seed(_ texts: [String]) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in texts.joined(separator: "|").utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
