import Foundation
import Testing
@testable import Clip_Builder

struct CaptionPhraseLayoutTests {
    private func pages(_ count: Int, length: Double = 1) -> [(start: Double, end: Double)] {
        (0..<count).map { (Double($0) * length, Double($0 + 1) * length) }
    }

    @Test func neverTheSamePlaceTwiceInARowAndStableForASeed() {
        let slots = CaptionPhraseLayout.schedule(pages: pages(40), bands: [], seed: 7)
        #expect(slots.count == 40)
        for (previous, next) in zip(slots, slots.dropFirst()) { #expect(previous != next) }
        #expect(slots == CaptionPhraseLayout.schedule(pages: pages(40), bands: [], seed: 7))
        #expect(Set(slots.map(\.alignment)).count > 1)
        #expect(Set(slots.map(\.height)).count > 1)
        #expect(slots.allSatisfy { CaptionPhraseLayout.alignments.contains($0.alignment) && CaptionPhraseLayout.heights.contains($0.height) })
    }

    @Test func pagesStayAboveTheTitleWhileItIsOnScreen() {
        let title = CaptionPhraseLayout.Band(start: 0, end: 3.5, top: 0.62, bottom: 0.72)
        let slots = CaptionPhraseLayout.schedule(pages: pages(10), bands: [title], seed: 3)
        // Pages 0–3 overlap the title's 0–3.5 s; only 0.50 clears it.
        #expect(slots.prefix(4).allSatisfy { $0.height == 0.50 })
        // Still never the same pair in a row: the alignment changes instead.
        for (previous, next) in zip(slots.prefix(4), slots.prefix(4).dropFirst()) { #expect(previous != next) }
        #expect(CaptionPhraseLayout.clearHeights(start: 5, end: 6, bands: [title]) == CaptionPhraseLayout.heights)
    }

    @Test func aBandCoveringEverythingFallsBackToTheLeastCovered() {
        let wide = CaptionPhraseLayout.Band(start: 0, end: 10, top: 0.40, bottom: 0.66)
        #expect(CaptionPhraseLayout.clearHeights(start: 0, end: 1, bands: [wide]) == [0.64])
    }

    @Test func overlayTextsBecomeBandsOnTheBlockClock() {
        var title = TextOverlayItem(text: "TITLE", startTime: 0, endTime: 3.5)
        title.yFrac = 0.67
        title.hFrac = 0.1
        var block = OverlayBlockItem()
        block.startTime = 2
        block.duration = 10
        block.composition = OverlayComposition(texts: [title])
        let bands = CaptionPhraseLayout.bands(of: [block])
        #expect(bands.count == 1)
        #expect(abs(bands[0].start - 2) < 1e-9 && abs(bands[0].end - 5.5) < 1e-9)
        #expect(abs(bands[0].top - 0.62) < 1e-9 && abs(bands[0].bottom - 0.72) < 1e-9)
        #expect(bands[0].shifted(by: -2).start == 0)
    }

    /// The renderer flattens overlay blocks before it plans captions; the
    /// title's band must survive that, and a windowed preview's rebase.
    @Test func documentBandsSurviveBlockExpansionAndWindowing() {
        var title = TextOverlayItem(text: "TITLE", startTime: 0, endTime: 3.5)
        title.yFrac = 0.67
        title.hFrac = 0.1
        var placed = OverlayBlockItem()
        placed.startTime = 2
        placed.duration = 10
        placed.exactPlacement = true
        placed.composition = OverlayComposition(texts: [title])
        var loose = placed
        loose.uid = UUID()
        loose.exactPlacement = false
        var document = TimelineDocument()
        document.overlayBlocks = [placed, loose]

        let before = CaptionPhraseLayout.bands(of: document)
        #expect(before.count == 1)
        let expanded = document.expandingOverlayBlocks()
        #expect(expanded.overlayBlocks.isEmpty)
        #expect(CaptionPhraseLayout.bands(of: expanded) == before)

        let window = MultitrackRenderer.windowed(document, from: 1, to: 20)
        let shifted = CaptionPhraseLayout.bands(of: window)
        #expect(shifted.count == 1)
        #expect(abs(shifted[0].start - 1) < 1e-9 && abs(shifted[0].end - 4.5) < 1e-9)
        #expect(abs(shifted[0].top - 0.62) < 1e-9 && abs(shifted[0].bottom - 0.72) < 1e-9)
    }

    /// The still preview holds the drawn title's band over its one page.
    @Test func stillBandsCoverThePageWhileTheTitleShows() {
        var title = TextOverlayItem(text: "TITLE", startTime: 0, endTime: 3.5)
        title.yFrac = 0.67
        title.hFrac = 0.1
        var block = OverlayBlockItem()
        block.startTime = 1
        block.duration = 10
        block.exactPlacement = true
        block.composition = OverlayComposition(texts: [title])
        let bands = CaptionPhraseLayout.stillBands(of: block, at: 2, start: 40, end: 42)
        #expect(bands.count == 1)
        #expect(bands[0].start == 40 && bands[0].end > 42)
        #expect(abs(bands[0].top - 0.62) < 1e-9)
        #expect(CaptionPhraseLayout.clearHeights(start: 40, end: 42, bands: bands) == [0.50])
        // Off screen at the sampled moment, or not placed: nothing to avoid.
        #expect(CaptionPhraseLayout.stillBands(of: block, at: 5, start: 40, end: 42).isEmpty)
        block.exactPlacement = false
        #expect(CaptionPhraseLayout.stillBands(of: block, at: 2, start: 40, end: 42).isEmpty)
    }

    @Test func variedStyleMovesEachPageInThePlan() throws {
        var style = CaptionStyle()
        style.phraseLayout = "varied"
        let pages = (0..<6).map { index in
            CaptionOverlayPlan.Page(caption: .init(text: "word\(index) more", start: Double(index), end: Double(index + 1)),
                                    position: "middle")
        }
        let title = CaptionPhraseLayout.Band(start: 0, end: 3.5, top: 0.62, bottom: 0.72)
        let plan = try CaptionOverlayPlan.plan(pages: pages, style: style, bands: [title])
        #expect(plan.overlays.count == 6)
        #expect(plan.overlays.allSatisfy { CustomPosition.isCustom($0.position) && $0.raster.alignment != nil })
        for (previous, next) in zip(plan.overlays, plan.overlays.dropFirst()) {
            #expect(previous.position != next.position || previous.raster.alignment != next.raster.alignment)
        }
        #expect(plan.overlays.prefix(4).allSatisfy { abs((CustomPosition($0.position)?.y ?? 0) - 0.50) < 0.001 })
        // A steady style keeps its pages where they were put.
        let steady = try CaptionOverlayPlan.plan(pages: pages, style: CaptionStyle(), bands: [title])
        #expect(steady.overlays.allSatisfy { $0.position == "middle" && $0.raster.alignment == nil })
    }

    @Test func staticFallbackMergesOnlyAdjacentPagesInOnePlace() throws {
        var style = CaptionStyle()
        style.highlight = "color"
        let positions = ["top", "bottom", "top", "top"]
        let pages = positions.enumerated().map { index, position in
            CaptionOverlayPlan.Page(caption: .init(text: "word\(index)", start: Double(index), end: Double(index + 1)),
                                    position: position)
        }
        let plan = try CaptionOverlayPlan.plan(pages: pages, style: style, limit: 3)
        #expect(plan.usedPageFallback)
        // The two "top" pages either side of "bottom" never join.
        #expect(plan.overlays.map(\.raster.text) == ["word0", "word1", "word2 word3"])
        #expect(plan.overlays.map(\.position) == ["top", "bottom", "top"])
    }
}
