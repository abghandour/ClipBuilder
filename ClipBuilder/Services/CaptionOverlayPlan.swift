import Foundation

/// Shared by the Builder, Wizard, and preview. All times are output seconds;
/// word clocks are converted before states are scheduled (including slow motion).
nonisolated enum CaptionOverlayPlan {
    /// ffmpeg takes one input per overlay; with single-threaded still decoders
    /// this stays well under the process thread limit next to the video
    /// decoders and the encoder.
    static let inputLimit = 300

    struct Page: Sendable {
        var caption: CaptionPage
        var position: String
        var language: String = ""
        var textColor: String?
        var highlightColor: String?
        var streamID: String = ""
        var windowStart: Double?
        var windowEnd: Double?
        var styleID: String?
        /// Row alignment for this page alone ("Move each phrase"); nil keeps the style's.
        var alignment: String?
    }

    struct Raster: Hashable, Sendable {
        var text: String
        var activeIndex: Int?
        var emphasis: [Int] = []
        var alternateEmphasis: [Int] = []
        var textColor: String?
        var highlightColor: String?
        var frame = CaptionAnimation.Frame()
        var styleID: String?
        /// Small connecting words drawn at the style's minor word scale.
        var minorWords: [Int] = []
        /// The page's own row alignment; nil keeps the style's.
        var alignment: String?
    }

    struct Overlay: Sendable {
        var raster: Raster
        var position: String
        var start: Double
        var end: Double
    }

    struct Plan: Sendable {
        var overlays: [Overlay]
        var usedPageFallback: Bool
        var usedRevealFallback: Bool = false
    }

    static func pages(segments: [TranscriptSegment], renderer: CaptionRenderer,
                      sourceStart: Double, speed: Double, duration: Double, position: String, language: String = "",
                      speakerTurns: [SpeakerTurn] = [], speakerRows: [TranscriptRow] = [], streamID: String = "") -> [Page] {
        pages(segments: segments, renderers: CaptionRendererSet(base: renderer), sourceStart: sourceStart,
              speed: speed, duration: duration, position: position, language: language,
              speakerTurns: speakerTurns, speakerRows: speakerRows, streamID: streamID)
    }

    static func pages(segments: [TranscriptSegment], renderers: CaptionRendererSet,
                      sourceStart: Double, speed: Double, duration: Double, position: String, language: String = "",
                      speakerTurns: [SpeakerTurn] = [], speakerRows: [TranscriptRow] = [], streamID: String = "",
                      speakerPositions: ((String?) -> String)? = nil) -> [Page] {
        guard speed.isFinite, speed > 0 else { return [] }
        let speakers = CaptionSpeakerColors.Sorted(turns: speakerTurns, rows: speakerRows)
        let pages = segments.flatMap { segment -> [Page] in
            let (renderer, styleID) = renderers.renderer(for: segment, speakers: speakers)
            let color = renderer.style.resolvedSpeakerColors
                ? CaptionSpeakerColors.color(for: segment, sorted: speakers) : nil
            let person = CaptionSpeakerColors.personKey(CaptionSpeakerColors.speakerKey(
                for: segment, sorted: speakers))
            let resolvedPosition = speakerPositions?(person) ?? position
            return renderer.pages(for: segment).compactMap { original in
                var page = original
                page.start = (original.start - sourceStart) / speed
                page.end = (original.end - sourceStart) / speed
                guard min(duration, page.end) > max(0, page.start) else { return nil }
                page.words = original.words?.map {
                    var word = $0
                    word.start = ($0.start - sourceStart) / speed
                    word.end = ($0.end - sourceStart) / speed
                    return word
                }
                return Page(caption: page, position: resolvedPosition, language: language, textColor: color, streamID: streamID,
                            windowStart: 0, windowEnd: duration, styleID: styleID)
            }
        }
        return held(pages) { id in
            (id.flatMap { renderers.styles[$0] } ?? renderers.base.style).resolvedPageHold
        }
    }

    /// Keeps a page up through a pause: until the next page comes in, or
    /// for its style's hold after the last word.
    static func held(_ pages: [Page], hold: (String?) -> Double) -> [Page] {
        let starts = pages.map(\.caption.start).sorted()
        return pages.map { page in
            let seconds = hold(page.styleID)
            guard seconds > 0 else { return page }
            // A page that begins before this one ends overlaps it already.
            let next = starts.first { $0 > page.caption.start + 0.000_001 } ?? .infinity
            var page = page
            page.caption.end = max(page.caption.end, min(next, page.caption.end + seconds))
            return page
        }
    }

    /// `bands` are where fixed overlays (a title) sit while on screen, on
    /// the pages' clock: "Move each phrase" keeps its pages clear of them.
    static func plan(pages: [Page], style: CaptionStyle, styles: [String: CaptionStyle] = [:], limit: Int = inputLimit,
                     bands: [CaptionPhraseLayout.Band] = []) throws -> Plan {
        // Number pages within each independent caption stream, never per word/frame.
        // Carry the resolved colour in the raster key so repeated text cannot reuse
        // the previous page's PNG. Static fallback retains its first page's colour.
        var pageCounts: [String: Int] = [:]
        let numbered = pages.map { item in
            var item = item
            let index = pageCounts[item.streamID, default: 0]
            pageCounts[item.streamID] = index + 1
            let pageStyle = item.styleID.flatMap { styles[$0] } ?? style
            if pageStyle.highlightColors?.isEmpty == false {
                item.highlightColor = CaptionRenderer.highlightColor(forPage: index, style: pageStyle)
            }
            return item
        }
        let pages = phrased(numbered, style: style, styles: styles, bands: bands)
        func raster(for item: Page, activeIndex: Int? = nil) -> Raster {
            let style = item.styleID.flatMap { styles[$0] } ?? style
            let selection = style.resolvedEmphasis == "none" ? CaptionEmphasis.Selection()
                : CaptionEmphasis.selection(for: item.caption, language: item.language)
            let emoji = style.resolvedEmoji ? CaptionEmphasis.emoji(for: item.caption, language: item.language) : nil
            // Emphasis wins: a marked word keeps its own size.
            let minor = CaptionMinorWords.scaled(in: item.caption.text, language: item.language, style: style,
                                                 emphasis: selection.indices)
            return Raster(text: item.caption.text + (emoji.map { " " + $0 } ?? ""),
                          activeIndex: activeIndex, emphasis: selection.indices, alternateEmphasis: selection.alternate, textColor: item.textColor, highlightColor: item.highlightColor, styleID: item.styleID,
                          minorWords: minor, alignment: item.alignment)
        }
        func clipped(_ overlay: Overlay, to item: Page) -> Overlay? {
            var overlay = overlay
            overlay.start = max(item.windowStart ?? overlay.start, overlay.start)
            overlay.end = min(item.windowEnd ?? overlay.end, overlay.end)
            return overlay.end > overlay.start ? overlay : nil
        }
        func scheduledOverlays(reveal: Bool, revealMotion: Bool) -> [Overlay] {
            pages.flatMap { item -> [Overlay] in
                let style = item.styleID.flatMap { styles[$0] } ?? style
                let reveal = reveal && style.resolvedReveal == "word"
                let fixedReveal = reveal && style.resolvedFixedReveal
                let revealMotion = revealMotion && style.resolvedRevealMotion
                let baseRaster = raster(for: item)
                let tokens = item.caption.text.split(whereSeparator: \.isWhitespace)
                func emphasisDecor(_ index: Int) -> CaptionWordDecor? {
                    baseRaster.alternateEmphasis.contains(index)
                        ? style.alternateEmphasisStyle.emphasisDecor : style.emphasisDecor
                }
                let states = !reveal && style.resolvedHighlight == "none"
                    ? [CaptionWordStates.State(page: item.caption, start: item.caption.start, end: item.caption.end)]
                    : CaptionWordStates.states(for: item.caption, words: item.caption.words,
                                               holdHighlight: style.resolvedHighlightHold,
                                               unheldIndices: Set(baseRaster.emphasis.filter { emphasisDecor($0)?.highlightHold == false }),
                                               heldIndices: Set(baseRaster.emphasis.filter { emphasisDecor($0)?.highlightHold == true }))
                var visible = 0
                var isFirstOverlay = true
                let scheduled = states.flatMap { state -> [Overlay] in
                    var raster = baseRaster
                    let previousVisible = visible
                    if reveal {
                        if let activeIndex = state.activeIndex { visible = activeIndex + 1 }
                        guard visible > 0 else { return [] }
                        let prefix = tokens.prefix(visible).joined(separator: " ")
                        // The full raster already carries the optional emoji; only
                        // append that suffix once all transcript tokens are visible.
                        let suffix = visible == tokens.count ? String(baseRaster.text.dropFirst(item.caption.text.count)) : ""
                        if fixedReveal {
                            raster.frame.visibleWords = visible == tokens.count
                                ? baseRaster.text.split(whereSeparator: \.isWhitespace).count : visible
                        }
                        else {
                            raster.text = prefix + suffix
                            raster.minorWords = baseRaster.minorWords.filter { $0 < visible }
                        }
                        if !fixedReveal || (style.resolvedRowFit == nil && style.emphasisDecor?.resolvedFitLineMinimumScale == nil && baseRaster.alternateEmphasis.isEmpty) {
                            raster.emphasis = baseRaster.emphasis.filter { $0 < visible }
                            raster.alternateEmphasis = baseRaster.alternateEmphasis.filter { $0 < visible }
                        }
                    }
                    raster.activeIndex = style.resolvedHighlight == "none" ? nil : state.activeIndex
                    let minimum = style.resolvedAnimationMinimumWordDuration
                    // Ending an emphasis highlight does not end the word's
                    // visibility. Judge its entrance against the next onset.
                    var animationWindow = state.end - state.start
                    if fixedReveal, let index = state.activeIndex,
                       emphasisDecor(index)?.highlightHold == false, baseRaster.emphasis.contains(index) {
                        let next = item.caption.words.flatMap { index + 1 < $0.count ? $0[index + 1].start : nil }
                            ?? item.caption.end
                        animationWindow = next - state.start
                    }
                    let longEnough = minimum == 0 || animationWindow > minimum + 0.000_001
                    let animate = (isFirstOverlay || (reveal && revealMotion && visible > previousVisible)) && longEnough
                    isFirstOverlay = false
                    guard animate, style.resolvedAnimation != "none" else {
                        return [Overlay(raster: raster, position: item.position, start: state.start, end: state.end)]
                    }
                    let duration = min(CaptionAnimation.duration(for: style.resolvedAnimation), state.end - state.start)
                    let frames = CaptionAnimation.frames(for: style.resolvedAnimation, duration: duration)
                    return frames.enumerated().compactMap { index, frame in
                        let end = index + 1 < frames.count ? state.start + frames[index + 1].at : state.end
                        let start = state.start + frame.at
                        guard end > start else { return nil }
                        var animated = raster
                        animated.frame = frame
                        animated.frame.visibleWords = raster.frame.visibleWords
                        if fixedReveal { animated.frame.wordIndex = visible - 1 }
                        animated.frame.at = 0 // Time does not affect pixels or the cache identity.
                        return Overlay(raster: animated, position: item.position, start: start, end: end)
                    }
                }
                // A glow that grows in: off while the word is the spoken
                // one, then stepped up from the end of that state.
                var grown = scheduled
                for index in baseRaster.emphasis {
                    let seconds = emphasisDecor(index)?.resolvedGlowIn ?? 0
                    guard seconds > 0 else { continue }
                    let release = states.first { $0.activeIndex == index }?.end
                        ?? item.caption.words.flatMap { index < $0.count ? $0[index].start : nil } ?? item.caption.start
                    grown = CaptionAnimation.growingGlow(grown, word: index, release: release, duration: seconds)
                }
                return grown.compactMap { clipped($0, to: item) }
            }
        }
        let pageStyles = pages.map { $0.styleID.flatMap { styles[$0] } ?? style }
        let reveal = pageStyles.contains { $0.resolvedReveal == "word" }
        let revealMotion = pageStyles.contains {
            $0.resolvedReveal == "word" && $0.resolvedRevealMotion && $0.resolvedAnimation != "none"
        }
        var overlays = scheduledOverlays(reveal: reveal, revealMotion: revealMotion)
        var usedRevealFallback = false
        if overlays.count > limit, revealMotion {
            overlays = scheduledOverlays(reveal: true, revealMotion: false)
            usedRevealFallback = true
        }
        if overlays.count > limit, reveal {
            overlays = scheduledOverlays(reveal: false, revealMotion: false)
            usedRevealFallback = true
        }
        guard overlays.count > limit else {
            return Plan(overlays: overlays, usedPageFallback: false, usedRevealFallback: usedRevealFallback)
        }
        return Plan(overlays: try staticPages(pages, limit: limit).compactMap {
            clipped(Overlay(raster: raster(for: $0), position: $0.position,
                            start: $0.caption.start, end: $0.caption.end), to: $0)
        }, usedPageFallback: true, usedRevealFallback: usedRevealFallback)
    }

    /// "Move each phrase": each page of a varied style gets its own place,
    /// stream by stream, in page order.
    static func phrased(_ pages: [Page], style: CaptionStyle, styles: [String: CaptionStyle],
                        bands: [CaptionPhraseLayout.Band]) -> [Page] {
        let varied = pages.indices.filter { (pages[$0].styleID.flatMap { styles[$0] } ?? style).resolvedVariedPhrases }
        guard !varied.isEmpty else { return pages }
        var result = pages
        var streams: [String: [Int]] = [:]
        var order: [String] = []
        for index in varied {
            if streams[pages[index].streamID] == nil { order.append(pages[index].streamID) }
            streams[pages[index].streamID, default: []].append(index)
        }
        for stream in order {
            let indices = streams[stream] ?? []
            let slots = CaptionPhraseLayout.schedule(
                pages: indices.map { (pages[$0].caption.start, pages[$0].caption.end) }, bands: bands,
                seed: CaptionPhraseLayout.seed(indices.map { pages[$0].caption.text }))
            for (index, slot) in zip(indices, slots) {
                result[index].position = slot.position.string
                result[index].alignment = slot.alignment
            }
        }
        return result
    }

    private enum PlanningError: LocalizedError {
        case tooManyStreams
        var errorDescription: String? { "Too many simultaneous caption tracks. Reduce the number of captioned tracks and render again." }
    }

    /// Very long one-word templates can exceed the limit even without word
    /// highlights. Coarsen only the static fallback, retaining every token and
    /// each independent clip's placement. A merged page uses its first colour.
    private static func staticPages(_ pages: [Page], limit: Int) throws -> [Page] {
        guard pages.count > limit else { return pages }
        var streams: [[Page]] = []
        var keys: [String] = []
        for page in pages {
            if let index = keys.firstIndex(of: page.streamID) { streams[index].append(page) }
            else { keys.append(page.streamID); streams.append([page]) }
        }
        // Only adjacent pages of one stream merge, and only while they keep
        // one place, alignment and speaker style. A → B → A never joins the
        // two A pages: that would show A's merged caption over B's words
        // and placement, or bring a moved phrase back to an earlier place.
        func runs(keepingPlace: Bool) -> [[Page]] {
            streams.flatMap { stream -> [[Page]] in
                var runs: [[Page]] = []
                for page in stream {
                    if let last = runs.last?.last, last.styleID == page.styleID,
                       !keepingPlace || (last.position == page.position && last.alignment == page.alignment) {
                        runs[runs.count - 1].append(page)
                    } else {
                        runs.append([page])
                    }
                }
                return runs
            }
        }
        var groups = runs(keepingPlace: true)
        // Pages that each moved can outnumber the inputs: they then merge
        // where the first of them stands.
        if groups.count > limit { groups = runs(keepingPlace: false) }
        guard limit > 0, groups.count <= limit else { throw PlanningError.tooManyStreams }
        var result: [Page] = []
        var remaining = limit
        for (index, group) in groups.enumerated() {
            let quota = min(group.count, max(1, remaining / (groups.count - index)))
            let chunkSize = Int(ceil(Double(group.count) / Double(quota)))
            for start in stride(from: 0, to: group.count, by: chunkSize) {
                let chunk = group[start..<min(group.count, start + chunkSize)]
                var page = group[start]
                page.caption.text = chunk.map { $0.caption.text }.joined(separator: " ")
                page.caption.start = chunk.map { $0.caption.start }.min() ?? page.caption.start
                page.caption.end = chunk.map { $0.caption.end }.max() ?? page.caption.end
                let words = chunk.flatMap { item in
                    item.caption.words ?? item.caption.text.split(whereSeparator: \.isWhitespace).map {
                        TranscriptWord(word: String($0), start: item.caption.start, end: item.caption.end)
                    }
                }
                page.caption.words = words.contains { $0.emphasis != nil } ? words : nil
                result.append(page)
                remaining -= 1
            }
        }
        return result
    }

}
