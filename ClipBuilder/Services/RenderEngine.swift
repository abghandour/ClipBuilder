import Foundation
import Synchronization

/// Headless linear render engine — the Swift port of video.py's wizard path:
/// trim → normalize to 1080x1920@30 → concat with xfade transitions → music
/// overlay → caption/text burn-in. Multi-track compositing (the manual
/// builder) is intentionally out of scope for now.
actor RenderEngine {
    static var outputWidth: Int { RenderContext.settings.width }
    static var outputHeight: Int { RenderContext.settings.height }

    /// xfade transition names accepted by the planner (video.py TRANSITIONS).
    static let transitions: [String] = [
        "fade", "fadeblack", "fadewhite", "wipeleft", "wiperight", "wipeup", "wipedown",
        "slideleft", "slideright", "circlecrop", "circleopen", "circleclose", "radial",
        "dissolve", "smoothleft", "smoothright", "diagtl", "diagbr", "horzopen", "horzclose",
        "vertopen", "vertclose", "hlslice", "hrslice", "zoomin",
        "coverleft", "coverright", "revealleft", "revealright", "pixelize",
    ]

    /// Action-pack transitions: recipe bridges (TransitionRecipes) plus the
    /// flash cuts, which are just very short xfades (see `xfadeAliases`).
    static let actionTransitions: [String] =
        TransitionRecipes.names + ["flash_white", "flash_black"]

    /// Every name the timeline/planner may carry (hard cut is nil / "cut").
    static let allTransitions: [String] = actionTransitions + transitions

    /// Action names that resolve to a plain xfade with a fixed short
    /// duration — 0.12s of fadewhite reads as a flash frame, not a fade.
    static let xfadeAliases: [String: (name: String, duration: Double)] = [
        "flash_white": ("fadewhite", 0.12),
        "flash_black": ("fadeblack", 0.12),
    ]

    /// Timeline seconds a transition at a gap consumes (its overlap): plain
    /// xfades consume the configured crossfade duration, flash cuts their
    /// fixed 0.12s, recipes whatever their bridge eats, hard cuts nothing.
    /// The wizard's duration math and beat snapping share this.
    nonisolated static func consumedOverlap(_ name: String?, xfadeDuration: Double) -> Double {
        guard let name, name != "cut" else { return 0 }
        if let alias = xfadeAliases[name] { return alias.duration }
        if TransitionRecipes.isRecipe(name) { return TransitionRecipes.consumedOverlap(for: name) }
        return xfadeDuration
    }

    /// Which gaps can carry their action recipe: a clip must keep >= 0.4 s
    /// of real content after losing its head to the previous gap's recipe
    /// and its tail to the next gap's. The others become hard cuts. Shared
    /// with the clock predictions made before the join is rendered.
    nonisolated static func affordableRecipes(durations: [Double], transitions: [String?])
        -> (recipe: [String?], headTrim: [Double], tailTrim: [Double]) {
        let minRemainder = 0.4
        var headTrim = [Double](repeating: 0, count: durations.count)
        var tailTrim = [Double](repeating: 0, count: durations.count)
        var recipe = [String?](repeating: nil, count: transitions.count)
        for gap in transitions.indices where gap + 1 < durations.count {
            guard let name = transitions[gap], TransitionRecipes.isRecipe(name) else { continue }
            let (tail, head) = TransitionRecipes.pieces(for: name)
            // The incoming clip may still lose its own tail to the NEXT gap's
            // recipe — that gap's check sees headTrim[gap + 1] and guards it.
            guard durations[gap] - headTrim[gap] - tail >= minRemainder,
                  durations[gap + 1] - head >= minRemainder else { continue }
            recipe[gap] = name
            tailTrim[gap] = tail
            headTrim[gap + 1] = head
        }
        return (recipe, headTrim, tailTrim)
    }

    /// Shared with stay synchronization. Recipe bridges remove their neighbours'
    /// heads/tails before the remaining xfade runs are clamped. Assembly itself
    /// passes the already-trimmed file lengths and leaves this flag off.
    nonisolated static func crossfadeOverlaps(durations input: [Double], transitions inputTransitions: [String?],
                                              transitionDuration: Double, applyingRecipeTrims: Bool = false) -> [Int: Double] {
        var durations = input
        var transitions = inputTransitions
        if applyingRecipeTrims {
            let plan = affordableRecipes(durations: durations, transitions: transitions)
            durations = recipeRemainders(durations: durations, headTrim: plan.headTrim, tailTrim: plan.tailTrim)
            transitions = transitions.map { $0 == "cut" || TransitionRecipes.isRecipe($0) ? nil : $0 }
        }
        var overlaps: [Int: Double] = [:]
        var runStart = 0
        func close(_ end: Int) {
            // Clips runStart...end joined by crossfades at gaps runStart..<end.
            guard end > runStart else { return }
            let names = (runStart..<end).map { transitions[safe: $0].flatMap { $0 } ?? "fade" }
            let used = (try? RenderEngine.resolvedGaps(durations: Array(durations[runStart...end]), transitions: names,
                                                       configured: transitionDuration, maximumOverlap: nil))?
                .map(\.duration)
            for (offset, gap) in (runStart..<end).enumerated() { overlaps[gap] = used?[offset] ?? 0 }
        }
        for gap in 0..<max(0, durations.count - 1) where (transitions[safe: gap] ?? nil) == nil {
            close(gap)
            runStart = gap + 1
        }
        close(durations.count - 1)
        return overlaps
    }

    /// The frame-bounded compositor and exact-preview clock share both the
    /// affordability/fallback rule and the final 30 fps quantization.
    nonisolated static func frameCrossfadeOverlaps(durations: [Double], transitions: [String?],
                                                   transitionDuration: Double,
                                                   maximumOverlap: Double? = nil) -> [Int: Double] {
        let names = transitions.map { $0 == "cut" ? nil : $0 }
        return crossfadeOverlaps(durations: durations, transitions: names,
            transitionDuration: transitionDuration).mapValues {
                let requested = min($0, maximumOverlap ?? .greatestFiniteMagnitude)
                return Double(max(0, Int((requested * 30).rounded()))) / 30
            }
    }

    /// The expanded frame clock for dubbed bumper documents. Their recipe
    /// pieces are bounded to editorial lengths, rather than encoder padding.
    nonisolated static func frameAssemblyJoins(durations: [Double], transitions: [String?],
                                               transitionDuration: Double) -> JoinOverlaps {
        let joins = JoinOverlaps()
        let plan = affordableRecipes(durations: durations, transitions: transitions)
        guard plan.recipe.contains(where: { $0 != nil }) else {
            let plain = transitions.map { TransitionRecipes.isRecipe($0) ? nil : $0 }
            for (gap, overlap) in frameCrossfadeOverlaps(durations: durations, transitions: plain,
                transitionDuration: transitionDuration) { joins.record(gap, overlap) }
            return joins
        }
        let remaining = recipeRemainders(durations: durations, headTrim: plan.headTrim, tailTrim: plan.tailTrim)
        var expanded: [Double] = []
        var names: [String?] = []
        var origins: [Int?] = []
        var pieces: [RecipeAssemblyClock.Piece] = []
        var bridges: [(gap: Int, index: Int)] = []
        for index in durations.indices {
            if index > 0 {
                let gap = index - 1
                if let name = plan.recipe[safe: gap] ?? nil {
                    let (tail, head) = TransitionRecipes.pieces(for: name)
                    bridges.append((gap, expanded.count))
                    expanded.append(tail + head - TransitionRecipes.consumedOverlap(for: name))
                    names += [nil, nil]; origins += [nil, nil]
                } else {
                    let name = transitions[safe: gap] ?? nil
                    names.append(TransitionRecipes.isRecipe(name) ? nil : name)
                    origins.append(gap)
                }
            }
            pieces.append(.init(originalIndex: index, expandedIndex: expanded.count,
                head: plan.headTrim[index], tail: plan.tailTrim[index]))
            expanded.append(remaining[index])
        }
        let overlaps = frameCrossfadeOverlaps(durations: expanded, transitions: names, transitionDuration: transitionDuration)
        let ranges = RecipeAssemblyClock.ranges(durations: expanded, overlaps: overlaps)
        for (index, origin) in origins.enumerated() {
            if let origin { joins.record(origin, overlaps[index] ?? 0) }
        }
        for piece in pieces {
            let range = ranges[piece.expandedIndex]
            joins.reconcile(piece.originalIndex, range: (range.lowerBound - piece.head)..<(range.upperBound + piece.tail))
        }
        for bridge in bridges {
            let tail = plan.tailTrim[bridge.gap], head = plan.headTrim[bridge.gap + 1]
            let range = ranges[bridge.index]
            joins.record(bridge.gap, max(0, tail + head - (range.upperBound - range.lowerBound)))
            joins.bridge(gap: bridge.gap, tail: tail, head: head, range: range)
        }
        return joins
    }

    nonisolated static func recipeRemainders(durations: [Double], headTrim: [Double], tailTrim: [Double]) -> [Double] {
        durations.indices.map { durations[$0] - headTrim[$0] - tailTrim[$0] }
    }

    private let workDirectory: URL

    init() {
        workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipBuilderRender", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    func makeScratchDirectory() throws -> URL {
        let dir = workDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var normalizeFilter: String {
        "scale=\(outputWidth):\(outputHeight):force_original_aspect_ratio=decrease," +
        "pad=\(outputWidth):\(outputHeight):(ow-iw)/2:(oh-ih)/2:color=black,setsar=1,fps=30"
    }

    // MARK: - Subclip extraction

    /// A PNG composited over a clip during extraction (caption or text
    /// overlay). `start`/`end` bound the enable window in clip-local time;
    /// nil shows the overlay for the whole clip.
    ///
    /// `animation` ("fade" | "pop" | "slide_up") animates the overlay in and
    /// fades it out. Animated overlays must be full-frame PNGs shown for the
    /// whole clip (start/end nil) — the timing expressions assume clip-local
    /// time starting at 0.
    nonisolated struct ClipOverlay: Codable, Sendable {
        var png: URL
        var x: Int
        var y: Int
        var start: Double?
        var end: Double?
        var animation: String?
    }

    /// Baked-in letterbox detection result: the sub-rect of the source that
    /// holds real footage (screen recordings and reposts bake black bars into
    /// the pixels), as frame fractions with a top-left origin.
    nonisolated struct ContentBox: Sendable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        /// Pixel aspect of the content region (width / height).
        var aspect: Double

        var isWide: Bool { aspect > 1.05 }
    }

    /// Trim [start, start+duration], normalize to portrait 1080x1920@30, and
    /// burn any overlays — all in ONE decode→encode pass (captions, text and
    /// mute used to be separate full re-encodes). Sources without audio get a
    /// silent stereo track so every intermediate clip is concat-compatible.
    /// `mask` is a screen-crop PNG (white = visible): the finished frame is
    /// alpha-masked with it and composited over black, so only the named
    /// area of the clip shows.
    func extractClip(source: URL, start: Double, duration: Double,
                     contentBox: ContentBox? = nil,
                     overlays: [ClipOverlay] = [],
                     effect: EffectSpec? = nil,
                     mute: Bool = false,
                     speed: Double = 1,
                     mask: URL? = nil,
                     intermediateSource: Bool = false,
                     output: URL) async throws {
        let source = try await DriveMediaResolver.shared.ensureLocal(source)
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "\(source.lastPathComponent): Not on this Mac. Download or import the source file first."])
        }
        let hasAudio = mute ? false : await FFmpeg.hasAudioStream(source)
        var arguments = ["-y"] + (await FFmpeg.intermediateDecodeArguments(for: source, eligible: intermediateSource))
            + ["-ss", String(format: "%.2f", start), "-i", source.path]
        if !hasAudio { arguments += ["-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo"] }
        let overlayBase = hasAudio ? 1 : 2
        for overlay in overlays {
            if overlay.animation != nil {
                // Fade needs a real stream to act on, not a single still frame.
                arguments += ["-threads", "1", "-loop", "1", "-t", String(format: "%.2f", duration),
                              "-i", overlay.png.path]
            } else {
                // One decoder thread per still: word states can mean hundreds
                // of inputs, and a thread pool each would hit the process limit.
                arguments += ["-threads", "1", "-i", overlay.png.path]
            }
        }
        let maskIndex = overlayBase + overlays.count
        if let mask {
            arguments += ["-loop", "1", "-t", String(format: "%.2f", duration), "-i", mask.path]
        }

        var filters: [String] = []
        // With a mask, the overlay chain's result is an intermediate the
        // masking stage turns into [vout].
        let finalLabel = mask == nil ? "[vout]" : "[premask]"
        let framedLabel = overlays.isEmpty ? finalLabel : "[base]"
        // A look grades the normalized footage before captions, tags and
        // overlays land on it, so the text stays clean.
        let lookFragment = effect.map {
            EffectCatalog.filter(for: $0, width: Self.outputWidth, height: Self.outputHeight, namespace: "look_")
        } ?? ""
        let baseLabel = lookFragment.isEmpty ? framedLabel : "[framed]"
        // Baked-in bars come off first, so the wide treatments below see the
        // real footage; every later iw/ih refers to the cropped stream.
        var sourceStream = "[0:v]"
        if let box = contentBox {
            filters.append(String(format: "[0:v]crop=iw*%.4f:ih*%.4f:iw*%.4f:ih*%.4f[content]",
                                  box.w, box.h, box.x, box.y))
            sourceStream = "[content]"
        }
        // Slow motion (replay/payoff moments): stretch video timestamps;
        // the matching audio tempo change rides on the -af below.
        if speed != 1 {
            filters.append(String(format: "%@setpts=PTS/%.4f[speed]", sourceStream, speed))
            sourceStream = "[speed]"
        }
        filters.append("\(sourceStream)\(Self.normalizeFilter)\(baseLabel)")
        if !lookFragment.isEmpty {
            filters.append("[framed]\(lookFragment)\(framedLabel)")
        }

        RenderBurnIns.append(overlays, duration: duration, offset: 0,
            firstInput: overlayBase, previous: framedLabel, output: finalLabel, filters: &filters)
        if mask != nil {
            filters.append("[\(maskIndex):v]format=gray,scale=\(Self.outputWidth):\(Self.outputHeight)[maskv]")
            filters.append("\(finalLabel)[maskv]alphamerge[masked]")
            filters.append(String(format: "color=c=black:s=%dx%d:r=30:d=%.2f[maskbg]",
                                  Self.outputWidth, Self.outputHeight, duration))
            filters.append("[maskbg][masked]overlay=shortest=1,format=yuv420p[vout]")
        }

        arguments += ["-filter_complex", filters.joined(separator: ";"),
                      "-map", "[vout]", "-map", hasAudio ? "0:a" : "1:a"]
        if speed != 1, hasAudio {
            arguments += ["-af", String(format: "atempo=%.4f", min(2, max(0.5, speed)))]
        }
        arguments += ["-t", String(format: "%.2f", duration)]
        try await FFmpeg.run(arguments + FFmpeg.encodeArgs + [output.path], timeout: 900,
            capture: .boundedStderrTail(), purpose: "extract clip: framing, look and overlays")
    }

    /// Plain trim + normalize (no overlays).
    func extractSubclip(source: URL, start: Double, duration: Double, output: URL) async throws {
        try await extractClip(source: source, start: start, duration: duration, output: output)
    }

    /// Re-encode an arbitrary clip (intro/outro) to the standard format.
    func normalizeClip(source: URL, output: URL) async throws {
        let duration = await FFmpeg.duration(of: source)
        try await extractSubclip(source: source, start: 0, duration: max(duration, 0.1), output: output)
    }

    // MARK: - Wide-source handling

    /// Detect baked-in black bars (screen recordings, reposted reels): rows
    /// and columns that stay black across sampled frames are bars; what's
    /// left is the content box. Returns nil when the content effectively
    /// fills the frame or detection is unreliable (dark footage).
    func detectContentBox(source: URL, start: Double, duration: Double) async -> ContentBox? {
        let key = ContentBoxKey(source: source, start: start, duration: duration)
        if let key, let cached = Self.contentBoxes.withLock({ $0[key] }) { return cached }
        let (box, sampled) = await measureContentBox(source: source, start: start, duration: duration)
        // Only a full sample of a file that did not change meanwhile is kept:
        // a cancelled or partly unreadable probe is asked again next time.
        if let key, sampled, !Task.isCancelled, ContentBoxKey(source: source, start: start, duration: duration) == key {
            Self.contentBoxes.withLock { cache in
                if cache.count >= Self.contentBoxLimit { cache.removeAll() }
                cache[key] = .some(box)
            }
        }
        return box
    }

    /// Detection results by file version and range: a take's clips, its
    /// re-renders, rough cuts and Regenerate ask for the same ranges.
    private static let contentBoxes = Mutex<[ContentBoxKey: ContentBox?]>([:])
    private static let contentBoxLimit = 4_000
    /// Frames sampled across the range; a probe that got fewer is not cached.
    private static let contentBoxSamples = 5

    private nonisolated struct ContentBoxKey: Hashable, Sendable {
        var path: String
        var file: UInt64
        var size: UInt64
        var modified: Date
        var start: Double
        var duration: Double

        /// The file itself (links followed), so a replaced file is a new key.
        init?(source: URL, start: Double, duration: Double) {
            let resolved = source.resolvingSymlinksInPath().standardizedFileURL
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path),
                  let modified = attributes[.modificationDate] as? Date,
                  let size = (attributes[.size] as? NSNumber)?.uint64Value else { return nil }
            path = resolved.path
            file = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            self.size = size
            self.modified = modified
            self.start = start
            self.duration = duration
        }
    }

    /// The box and whether every sampled frame decoded (a result worth keeping).
    private func measureContentBox(source: URL, start: Double, duration: Double) async -> (ContentBox?, Bool) {
        let frames: [(pixels: [UInt8], width: Int, height: Int)] =
            await withTaskGroup(of: (pixels: [UInt8], width: Int, height: Int)?.self) { group in
                for i in 0..<Self.contentBoxSamples {
                    let t = start + duration * (0.1 + 0.8 * Double(i) / Double(Self.contentBoxSamples - 1))
                    group.addTask {
                        await ThumbnailService.grayscaleFrame(url: source, at: t, width: 256)
                    }
                }
                var collected: [(pixels: [UInt8], width: Int, height: Int)] = []
                for await frame in group where frame != nil {
                    collected.append(frame!)
                }
                return collected
            }
        // A probe that lost frames (cancelled, file still arriving) still answers, but is not kept.
        let complete = frames.count == Self.contentBoxSamples
        guard let first = frames.first else { return (nil, false) }
        let width = first.width
        let height = first.height
        guard frames.allSatisfy({ $0.width > 0 && $0.height > 0 }) else { return (nil, false) }
        guard frames.allSatisfy({ $0.width == width && $0.height == height }) else { return (nil, complete) }

        // A row/column is "lit" if any sampled frame has a pixel above the
        // compression-noise floor there.
        var rowMax = [UInt8](repeating: 0, count: height)
        var columnMax = [UInt8](repeating: 0, count: width)
        for frame in frames {
            frame.pixels.withUnsafeBufferPointer { pixels in
                var offset = 0
                for y in 0..<height {
                    for x in 0..<width {
                        let v = pixels[offset]
                        offset += 1
                        if v > rowMax[y] { rowMax[y] = v }
                        if v > columnMax[x] { columnMax[x] = v }
                    }
                }
            }
        }
        let threshold: UInt8 = 32
        guard let top = rowMax.firstIndex(where: { $0 > threshold }),
              let bottom = rowMax.lastIndex(where: { $0 > threshold }),
              let left = columnMax.firstIndex(where: { $0 > threshold }),
              let right = columnMax.lastIndex(where: { $0 > threshold }),
              bottom > top, right > left else { return (nil, complete) }

        // Inset one sample pixel so soft bar edges don't leave a seam.
        let contentWidth = Double(right - left - 1)
        let contentHeight = Double(bottom - top - 1)
        // Unreliable when almost everything is black (night footage, fades).
        guard contentWidth >= Double(width) * 0.2, contentHeight >= Double(height) * 0.2 else { return (nil, complete) }
        // No meaningful bars — don't add a useless crop stage.
        guard contentWidth < Double(width) * 0.94 || contentHeight < Double(height) * 0.94 else { return (nil, complete) }
        // The sample preserves the source aspect, so content aspect is
        // directly measurable in sample pixels.
        return (ContentBox(x: Double(left + 1) / Double(width),
                           y: Double(top + 1) / Double(height),
                           w: contentWidth / Double(width),
                           h: contentHeight / Double(height),
                           aspect: contentWidth / contentHeight), complete)
    }

    // MARK: - Concatenation

    /// The caller owns staging and publishes entries only after its complete
    /// render succeeds. Crossfade scratch files disappear when assembly ends.
    nonisolated struct AssemblyCache: Sendable {
        var cache: RenderSegmentCache
        var stagingDirectory: URL
        var record: @Sendable (RenderSegmentCache.Entry) -> Void
        var hit: @Sendable () -> Void
        var dub: DubSettings? = nil
        var dubLines: [DubLine]? = nil
    }

    /// Concatenate normalized clips with per-gap transitions or hard cuts —
    /// the port of video.py concatenate_clips(). Each transitions entry is an
    /// xfade name, an action recipe name, "cut"/nil (hard cut). Recipe gaps
    /// are resolved first into trimmed clips + rendered bridge segments; the
    /// rest groups consecutive xfade-joined clips, xfades within each group,
    /// then plain-concats the groups. Falls back to the concat demuxer on
    /// degenerate durations.
    /// One input of the final hard-cut concatenation: a single segment or a
    /// crossfaded run. `output` lives only until concatenation returns.
    nonisolated struct AssemblyGroup: Sendable {
        var output: URL
        var clips: [URL]
        var transitions: [String]
    }

    /// `overlaps` receives the seconds each join actually took out of the
    /// clock (keyed by gap index + `gapOffset`): a crossfade's clamped
    /// overlap, what a recipe bridge consumed, 0 for a hard cut or a
    /// crossfade that fell back to one. Timeline-clock work done after
    /// assembly maps through it (`RenderClock`).
    func concatenate(clips: [URL], transitions: [String?], output: URL,
                     clipDurations: [Double]? = nil,
                     boundRecipes: Bool = false,
                     maximumOverlap: Double? = nil, transitionDuration: Double? = nil,
                     assemblyCache: AssemblyCache? = nil,
                     overlaps: JoinOverlaps? = nil, gapOffset: Int = 0,
                     onFallback: (@Sendable () -> Void)? = nil,
                     onGroups: (@Sendable ([AssemblyGroup]) async -> Void)? = nil) async throws {
        let timing = PerfSignpost.begin("Assembly", metadata: "clips=\(clips.count)")
        defer { PerfSignpost.end(timing) }
        guard !clips.isEmpty else { return }
        if let clipDurations, clipDurations.count == clips.count,
           !transitions.contains(where: { TransitionRecipes.isRecipe($0) }) {
            try await concatenateTimed(clips: clips, durations: clipDurations, transitions: transitions,
                output: output, maximumOverlap: maximumOverlap,
                transitionDuration: transitionDuration ?? RenderContext.transitions.xfadeDuration,
                overlaps: overlaps, gapOffset: gapOffset)
            return
        }
        if clips.count == 1 {
            try FileManager.default.copyItemReplacing(at: clips[0], to: output)
            return
        }
        var padded = transitions.map { $0 == "cut" ? nil : $0 }
        while padded.count < clips.count - 1 { padded.append(nil) }
        padded = Array(padded.prefix(clips.count - 1))
        for gap in padded.indices { overlaps?.record(gap + gapOffset, 0) }
        // The original gap each (possibly recipe-expanded) gap stands for.
        var origins: [Int?] = Array(padded.indices)

        // Recipe gaps produce intermediate files that must live until the
        // final concat below, so their scratch is cleaned at function exit.
        var recipeScratch: URL?
        defer { if let recipeScratch { try? FileManager.default.removeItem(at: recipeScratch) } }
        var clips = clips
        if padded.contains(where: { TransitionRecipes.isRecipe($0) }) {
            let scratch = try makeScratchDirectory()
            recipeScratch = scratch
            let resolved = try await resolveRecipeGaps(clips: clips, transitions: padded, scratch: scratch,
                boundedDurations: boundRecipes ? clipDurations : nil)
            (clips, padded, origins) = (resolved.clips, resolved.transitions, resolved.origins)
            for (gap, consumed) in resolved.consumed { overlaps?.record(gap + gapOffset, consumed) }
            if !resolved.consumed.isEmpty {
                // Recipe trims and bridges can carry encoder tails. Probe each
                // final piece once, then use those same cumulative frame bounds
                // for concatenation AND every consumer of the assembled clock.
                let measured: [Double]
                if let bounded = resolved.boundedDurations {
                    measured = bounded
                } else {
                    measured = try await BoundedConcurrency.map(clips, limit: FFmpeg.jobLimit) { _, clip in
                        await FFmpeg.duration(of: clip)
                    }
                }
                for index in 1..<resolved.pieces.count {
                    let previous = resolved.pieces[index - 1], next = resolved.pieces[index]
                    if next.expandedIndex == previous.expandedIndex + 2 {
                        overlaps?.record(previous.originalIndex + gapOffset,
                            max(0, previous.tail + next.head - measured[next.expandedIndex - 1]))
                    }
                }
                let expandedJoins = JoinOverlaps()
                try await concatenateTimed(clips: clips, durations: measured, transitions: padded,
                    output: output, maximumOverlap: maximumOverlap,
                    transitionDuration: transitionDuration ?? RenderContext.transitions.xfadeDuration,
                    overlaps: expandedJoins, gapOffset: 0)
                let ranges = RecipeAssemblyClock.ranges(durations: measured, overlaps: expandedJoins.all)
                for index in 1..<resolved.pieces.count {
                    let previous = resolved.pieces[index - 1], next = resolved.pieces[index]
                    if next.expandedIndex == previous.expandedIndex + 2 {
                        overlaps?.bridge(gap: previous.originalIndex + gapOffset,
                            tail: previous.tail, head: next.head, range: ranges[next.expandedIndex - 1])
                    }
                }
                for piece in resolved.pieces {
                    let range = ranges[piece.expandedIndex]
                    overlaps?.reconcile(piece.originalIndex + gapOffset,
                        range: (range.lowerBound - piece.head)..<(range.upperBound + piece.tail))
                }
                for (index, origin) in origins.enumerated() {
                    if let origin { overlaps?.record(origin + gapOffset, expandedJoins.all[index] ?? 0) }
                }
                return
            }
        }
        if boundRecipes, let clipDurations, clipDurations.count == clips.count {
            // Every requested recipe fell back to a cut; retain the bounded policy.
            try await concatenateTimed(clips: clips, durations: clipDurations, transitions: padded,
                output: output, maximumOverlap: maximumOverlap,
                transitionDuration: transitionDuration ?? RenderContext.transitions.xfadeDuration,
                overlaps: overlaps, gapOffset: gapOffset)
            return
        }
        // Record a crossfaded run's clamped overlaps against the original gaps.
        let recordRun: @Sendable ([Int?], [Double]) -> Void = { runOrigins, used in
            for (origin, overlap) in zip(runOrigins, used) {
                if let origin { overlaps?.record(origin + gapOffset, overlap) }
            }
        }

        if padded.allSatisfy({ $0 == nil }) {
            await onGroups?(clips.map { AssemblyGroup(output: $0, clips: [$0], transitions: []) })
            try await concatPlain(clips: clips, output: output)
            return
        }
        if padded.allSatisfy({ $0 != nil }) {
            do {
                let used = try await cachedXfade(clips: clips, transitions: padded.compactMap { $0 }, output: output,
                                                 maximumOverlap: maximumOverlap, transitionDuration: transitionDuration,
                                                 cache: assemblyCache)
                recordRun(origins, used)
            } catch {
                try Task.checkCancellation()
                onFallback?()
                try await concatPlain(clips: clips, output: output)
            }
            return
        }

        // Mixed: group runs of transition-joined clips.
        var groups: [(clips: [URL], transitions: [String], origins: [Int?])] = []
        var currentClips = [clips[0]]
        var currentTransitions: [String] = []
        var currentOrigins: [Int?] = []
        for index in 1..<clips.count {
            if let name = padded[index - 1] {
                currentClips.append(clips[index])
                currentTransitions.append(name)
                currentOrigins.append(origins[index - 1])
            } else {
                groups.append((currentClips, currentTransitions, currentOrigins))
                currentClips = [clips[index]]
                currentTransitions = []
                currentOrigins = []
            }
        }
        groups.append((currentClips, currentTransitions, currentOrigins))

        let scratch = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        var groupOutputs: [URL] = []
        for (index, group) in groups.enumerated() {
            if group.clips.count == 1 {
                groupOutputs.append(group.clips[0])
            } else {
                let groupOutput = scratch.appendingPathComponent("group_\(index).mp4")
                do {
                    let used = try await cachedXfade(clips: group.clips, transitions: group.transitions,
                                                     output: groupOutput, maximumOverlap: maximumOverlap,
                                                     transitionDuration: transitionDuration, cache: assemblyCache)
                    recordRun(group.origins, used)
                } catch {
                    try Task.checkCancellation()
                    onFallback?()
                    try await concatPlain(clips: group.clips, output: groupOutput)
                }
                groupOutputs.append(groupOutput)
            }
        }
        await onGroups?(zip(groups, groupOutputs).map {
            AssemblyGroup(output: $1, clips: $0.clips, transitions: $0.transitions)
        })
        if groupOutputs.count == 1 {
            try FileManager.default.copyItemReplacing(at: groupOutputs[0], to: output)
        } else {
            try await concatPlain(clips: groupOutputs, output: output)
        }
    }

    /// Returns each gap's crossfade length.
    @discardableResult
    private func cachedXfade(clips: [URL], transitions: [String], output: URL,
                             maximumOverlap: Double?, transitionDuration: Double?,
                             cache: AssemblyCache?) async throws -> [Double] {
        let duration = transitionDuration ?? RenderContext.transitions.xfadeDuration
        let key: String?
        if cache != nil {
            key = try? await RenderFinishingKey.make(segments: clips, transitions: transitions.map { $0 },
                transitionDuration: duration, overlays: [], settings: RenderContext.settings,
                encoder: FFmpeg.encodeArgs + FFmpeg.intermediateCacheIdentity,
                maximumOverlap: maximumOverlap, version: "multitrack-assembly-v1",
                dub: cache?.dub, dubLines: cache?.dubLines)
        } else {
            key = nil
        }
        try Task.checkCancellation()
        if let cache, let key, await cache.cache.restore(key: key, to: output) {
            cache.hit()
            PerfSignpost.event("AssemblyCacheHit", metadata: "clips=\(clips.count)")
            try Task.checkCancellation()
            // The cached run was made by the same clamping from the same inputs.
            let durations = try await BoundedConcurrency.map(clips, limit: FFmpeg.jobLimit) { _, clip in
                await FFmpeg.duration(of: clip)
            }
            return (try? Self.resolvedGaps(durations: durations, transitions: transitions,
                                           configured: duration, maximumOverlap: maximumOverlap))?
                .map(\.duration) ?? []
        }
        let used = try await xfadeAll(clips: clips, transitions: transitions, output: output,
                                      maximumOverlap: maximumOverlap, transitionDuration: duration)
        try Task.checkCancellation()
        if let cache, let key {
            let staged = cache.stagingDirectory.appendingPathComponent("assembly-\(UUID().uuidString).mp4")
            // A cache I/O failure must not turn a successful crossfade into
            // a hard-cut fallback. Staging belongs to the caller's scratch.
            if (try? FileManager.default.copyItem(at: output, to: staged)) != nil {
                cache.record(.init(key: key, source: staged))
            }
        }
        return used
    }

    // MARK: - Action recipe bridges

    /// Replace every gap carrying a TransitionRecipes name with three pieces:
    /// the outgoing clip minus its tail, a rendered bridge segment, and the
    /// incoming clip minus its head — all hard-cut. Gaps whose clips are too
    /// short, and bridges that fail to render, degrade to plain hard cuts.
    private func resolveRecipeGaps(clips: [URL], transitions: [String?], scratch: URL,
                                   boundedDurations: [Double]? = nil)
        async throws -> (clips: [URL], transitions: [String?], origins: [Int?], consumed: [Int: Double], pieces: [RecipeAssemblyClock.Piece], boundedDurations: [Double]?) {
        let durations: [Double]
        if let boundedDurations, boundedDurations.count == clips.count {
            durations = boundedDurations
        } else {
            durations = try await BoundedConcurrency.map(clips, limit: FFmpeg.jobLimit) { _, clip in
                await FFmpeg.duration(of: clip)
            }
        }
        let sfxEnabled = RenderContext.transitions.sfxEnabled

        var (recipe, headTrim, tailTrim) = Self.affordableRecipes(durations: durations, transitions: transitions)

        // Render every bridge; a failed bridge reverts its gap to a hard cut.
        struct Bridge: Sendable { var gap: Int; var url: URL? }
        let plans: [(gap: Int, name: String)] = recipe.indices.compactMap { gap in
            recipe[gap].map { (gap, $0) }
        }
        let bridges = try await BoundedConcurrency.map(plans, limit: FFmpeg.jobLimit) { _, plan -> Bridge in
            let (gap, name) = plan
            let (tail, head) = TransitionRecipes.pieces(for: name)
            do {
                var tailPiece: URL?
                var headPiece: URL?
                var lastFrame: URL?
                if tail > 0 {
                    tailPiece = scratch.appendingPathComponent("tail_\(gap).mp4")
                    try await Self.trim(clips[gap], from: durations[gap] - tail,
                                        duration: tail, output: tailPiece!)
                }
                if head > 0 {
                    headPiece = scratch.appendingPathComponent("head_\(gap).mp4")
                    try await Self.trim(clips[gap + 1], from: 0, duration: head, output: headPiece!)
                }
                if name == "knife_slash" {
                    lastFrame = scratch.appendingPathComponent("last_\(gap).png")
                    try await FFmpeg.run(["-y", "-ss", String(format: "%.3f", max(0, durations[gap] - 0.05)),
                                          "-i", clips[gap].path, "-frames:v", "1",
                                          "-update", "1", lastFrame!.path], timeout: 60, capture: .boundedStderrTail(), purpose: "transition hold frame")
                }
                var sfx: URL?
                if sfxEnabled, let kind = TransitionSFX.kind(for: name) {
                    sfx = await TransitionSFX.url(for: kind, in: scratch)
                }
                let bridge = scratch.appendingPathComponent("bridge_\(gap).mp4")
                try await TransitionRecipes.renderBridge(name: name, tailPiece: tailPiece,
                                                         headPiece: headPiece, lastFrameA: lastFrame,
                                                         sfx: sfx, output: bridge)
                return Bridge(gap: gap, url: bridge)
            } catch {
                return Bridge(gap: gap, url: nil)
            }
        }
        let bridgeByGap = Dictionary(uniqueKeysWithValues: bridges.map { ($0.gap, $0.url) })
        for plan in plans where (bridgeByGap[plan.gap] ?? nil) == nil {
            recipe[plan.gap] = nil
            tailTrim[plan.gap] = 0
            headTrim[plan.gap + 1] = 0
        }

        // Trim the source clips that lost a head and/or tail to a bridge.
        let headTrims = headTrim
        let tailTrims = tailTrim
        let remainders = Self.recipeRemainders(durations: durations, headTrim: headTrims, tailTrim: tailTrims)
        let trimmed = try await BoundedConcurrency.map(Array(clips.indices),
                                                       limit: FFmpeg.jobLimit) { _, index -> URL in
            guard headTrims[index] > 0 || tailTrims[index] > 0 else { return clips[index] }
            let remainder = remainders[index]
            let url = scratch.appendingPathComponent("trimmed_\(index).mp4")
            try await Self.trim(clips[index], from: headTrims[index],
                                duration: remainder, output: url)
            return url
        }

        var outClips: [URL] = [trimmed[0]]
        var outDurations = [remainders[0]]
        var outTransitions: [String?] = []
        var outOrigins: [Int?] = []
        var consumed: [Int: Double] = [:]
        var pieces = [RecipeAssemblyClock.Piece(originalIndex: 0, expandedIndex: 0,
            head: headTrim[0], tail: tailTrim[0])]
        for gap in transitions.indices {
            if recipe[gap] != nil, let bridge = bridgeByGap[gap] ?? nil {
                outTransitions.append(nil)
                outClips.append(bridge)
                outDurations.append(tailTrim[gap] + headTrim[gap + 1]
                    - TransitionRecipes.consumedOverlap(for: recipe[gap]!))
                outTransitions.append(nil)
                outOrigins += [nil, nil]
                // The bridge replaces the tail and head; whatever it is
                // shorter by is the time this join took out of the clock.
                consumed[gap] = TransitionRecipes.consumedOverlap(for: recipe[gap]!)
            } else {
                outTransitions.append(TransitionRecipes.isRecipe(transitions[gap]) ? nil : transitions[gap])
                outOrigins.append(gap)
            }
            pieces.append(.init(originalIndex: gap + 1, expandedIndex: outClips.count,
                head: headTrim[gap + 1], tail: tailTrim[gap + 1]))
            outClips.append(trimmed[gap + 1])
            outDurations.append(remainders[gap + 1])
        }
        return (outClips, outTransitions, outOrigins, consumed, pieces, boundedDurations == nil ? nil : outDurations)
    }

    /// Frame-accurate re-encoded sub-clip of a normalized intermediate.
    private nonisolated static func trim(_ source: URL, from start: Double,
                                         duration: Double, output: URL) async throws {
        try await FFmpeg.run(["-y", "-ss", String(format: "%.3f", max(0, start)),
                              "-i", source.path,
                              "-t", String(format: "%.3f", duration)]
                             + FFmpeg.encodeArgs + [output.path], timeout: 300, capture: .boundedStderrTail(), purpose: "transition trim")
    }

    /// xfade every gap in one pass with per-gap transition durations (flash
    /// cuts run 0.12s, regular crossfades the configured duration); throws
    /// when durations can't support the crossfades so callers can fall back
    /// to a plain concat.
    /// Each gap's (xfade name, duration): the requested duration clamped to
    /// what the adjoining clips can afford. Any gap that can't fit even a
    /// minimal crossfade sinks the whole pass to plain concat (throws).
    nonisolated static func resolvedGaps(durations: [Double], transitions: [String], configured: Double,
                                         maximumOverlap: Double?) throws -> [(name: String, duration: Double)] {
        var resolved: [(name: String, duration: Double)] = []
        for index in 0..<max(0, durations.count - 1) {
            let raw = transitions[safe: index] ?? "fade"
            let (name, requested) = Self.xfadeAliases[raw]
                ?? (Self.transitions.contains(raw) ? raw : "fade", configured)
            let affordable = min(durations[index], durations[index + 1]) * 0.4
            let actual = min(requested, affordable, maximumOverlap ?? .greatestFiniteMagnitude)
            guard actual >= 0.05 else { throw CocoaError(.featureUnsupported) }
            resolved.append((name, actual))
        }
        return resolved
    }

    @discardableResult
    private func xfadeAll(clips: [URL], transitions: [String], output: URL,
                          maximumOverlap: Double? = nil, transitionDuration: Double? = nil) async throws -> [Double] {
        let durations = try await BoundedConcurrency.map(clips, limit: FFmpeg.jobLimit) { _, clip in
            await FFmpeg.duration(of: clip)
        }
        let configured = transitionDuration ?? RenderContext.transitions.xfadeDuration
        let resolved = try Self.resolvedGaps(durations: durations, transitions: transitions,
                                             configured: configured, maximumOverlap: maximumOverlap)

        var arguments = ["-y"]
        for clip in clips {
            arguments += await FFmpeg.intermediateDecodeArguments(for: clip)
            arguments += ["-i", clip.path]
        }

        var filterParts: [String] = []
        var previousVideo = "[0:v]"
        var previousAudio = "[0:a]"
        var offset = durations[0] - resolved[0].duration
        for index in 1..<clips.count {
            let gap = resolved[index - 1]
            let outVideo = index == clips.count - 1 ? "[vout]" : "[v\(index)]"
            let outAudio = index == clips.count - 1 ? "[aout]" : "[a\(index)]"
            filterParts.append("\(previousVideo)[\(index):v]xfade=transition=\(gap.name):" +
                               String(format: "duration=%.3f:offset=%.3f", gap.duration, offset) + outVideo)
            filterParts.append("\(previousAudio)[\(index):a]acrossfade=" +
                               String(format: "d=%.3f", gap.duration) + outAudio)
            previousVideo = outVideo
            previousAudio = outAudio
            if index < clips.count - 1 {
                offset += durations[index] - resolved[index].duration
            }
        }

        try await FFmpeg.run(arguments + [
            "-filter_complex", filterParts.joined(separator: ";"),
            "-map", "[vout]", "-map", "[aout]",
        ] + FFmpeg.encodeArgs + [output.path], timeout: 1800, capture: .boundedStderrTail(), purpose: "transition compositor")
        return resolved.map(\.duration)
    }

    /// Every input is one of our own normalized intermediates (identical
    /// codec/resolution/fps/pixel format), so the video stream can be
    /// stream-copied — a sub-second remux instead of re-encoding the whole
    /// timeline. Audio is re-encoded (fast) to smooth AAC priming gaps at
    /// the joins.
    private func concatPlain(clips: [URL], output: URL) async throws {
        let listFile = workDirectory.appendingPathComponent("concat_\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: listFile) }
        let listing = clips
            .map { "file '\($0.path.replacingOccurrences(of: "'", with: "'\\''"))'" }
            .joined(separator: "\n")
        try listing.write(to: listFile, atomically: true, encoding: .utf8)
        try await FFmpeg.run(["-y", "-f", "concat", "-safe", "0", "-i", listFile.path,
                              "-c:v", "copy"] + FFmpeg.audioEncodeArgs +
                             ["-movflags", "+faststart", output.path],
                             timeout: 600, capture: .boundedStderrTail(), purpose: "concat: video stream copy, final audio encode")
        FFmpeg.renderLog?("Finishing: stream copy")
    }

    /// Pause assemblies have an editorial clock, independent of each MP4's
    /// AAC priming/padding and encoder tail. Decode inputs separately (so their
    /// skip-sample metadata is honoured), bound both streams, and encode once.
    /// Plain reels retain the cheaper stream-copy assembly above.
    private func concatenateTimed(clips: [URL], durations: [Double], transitions: [String?],
                                  output: URL, maximumOverlap: Double?, transitionDuration: Double,
                                  overlaps: JoinOverlaps?, gapOffset: Int) async throws {
        guard durations.allSatisfy({ $0.isFinite && $0 > 0 }) else { throw CocoaError(.fileReadCorruptFile) }
        var arguments = ["-y"]
        var filters: [String] = []
        var frames: [Int] = []
        var cursor = 0.0
        var previousEnd = 0
        for (index, clip) in clips.enumerated() {
            // Round cumulative boundaries, not each piece independently: many
            // sub-frame holds must not accumulate a frame of error apiece.
            cursor += durations[index]
            let end = Int((cursor * 30).rounded())
            let count = max(1, end - previousEnd)
            previousEnd += count
            frames.append(count)
            arguments += ["-threads", "1", "-i", clip.path]
            filters.append("[\(index):v]setpts=PTS-STARTPTS,fps=30," +
                "tpad=stop_mode=clone:stop_duration=1,trim=end_frame=\(count)," +
                "setpts=N/(30*TB),settb=AVTB[v\(index)]")
            // 44,100 / 30 = 1,470 audio samples per output frame.
            let samples = count * 1470
            filters.append("[\(index):a]aresample=44100,asetpts=PTS-STARTPTS," +
                "apad=whole_len=\(samples),atrim=end_sample=\(samples),asetpts=N/SR/TB[a\(index)]")
        }
        let names = (0..<max(0, clips.count - 1)).map { index -> String? in
            let name = transitions[safe: index] ?? nil
            return name == "cut" ? nil : name
        }
        // Use the same run-level fallback policy as ordinary assembly/preview.
        let planned = Self.frameCrossfadeOverlaps(durations: durations, transitions: names,
            transitionDuration: transitionDuration, maximumOverlap: maximumOverlap)
        var video = "[v0]", audio = "[a0]"
        var totalFrames = frames[0]
        for index in 1..<clips.count {
            let requested = planned[index - 1] ?? 0
            let overlapFrames = max(0, Int((requested * 30).rounded()))
            let used = Double(overlapFrames) / 30
            overlaps?.record(index - 1 + gapOffset, used)
            let nextVideo = "[joinedv\(index)]", nextAudio = "[joineda\(index)]"
            if overlapFrames > 0, let raw = names[index - 1] {
                let name = Self.xfadeAliases[raw]?.0 ?? (Self.transitions.contains(raw) ? raw : "fade")
                filters.append("\(video)[v\(index)]xfade=transition=\(name):" +
                    String(format: "duration=%.6f:offset=%.6f", used, Double(totalFrames - overlapFrames) / 30) + nextVideo)
                filters.append("\(audio)[a\(index)]acrossfade=ns=\(overlapFrames * 1470)" + nextAudio)
            } else {
                filters.append("\(video)\(audio)[v\(index)][a\(index)]concat=n=2:v=1:a=1" + nextVideo + nextAudio)
            }
            totalFrames += frames[index] - overlapFrames
            // concat and xfade use different time bases; normalize each join
            // before a later xfade and remove any extra terminal video frame.
            filters.append("\(nextVideo)fps=30,trim=end_frame=\(totalFrames),setpts=N/(30*TB),settb=AVTB[clockv\(index)]")
            video = "[clockv\(index)]"
            audio = nextAudio
        }
        let graph = workDirectory.appendingPathComponent("timed-\(UUID().uuidString).filters")
        try filters.joined(separator: ";\n").write(to: graph, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: graph) }
        try await FFmpeg.run(arguments + ["-/filter_complex", graph.path, "-map", video, "-map", audio,
            "-t", String(format: "%.6f", Double(totalFrames) / 30)] + FFmpeg.encodeArgs + [output.path],
            timeout: 1800, capture: .boundedStderrTail(), purpose: "pause assembly on the planned frame/sample clock")
    }

    // MARK: - Audio

    /// Mix a music bed under the video: music at 0.18 (0.25 when the video
    /// is silent), with a 2s fade-out at the end. Port of overlay_music().
    /// `volume` is the plan's 1–5 music level; 3 (and nil) keeps the
    /// classic gain, the others scale it proportionally.
    nonisolated static func musicGain(base: Double, volume: Int?) -> Double {
        guard let volume else { return base }
        return base * Double(min(5, max(1, volume))) / 3.0
    }

    func overlayMusic(video: URL, music: URL, output: URL, volume: Int? = nil) async throws {
        let duration = await FFmpeg.duration(of: video)
        let fadeStart = max(0, duration - 2.0)
        let hasAudio = await FFmpeg.hasAudioStream(video)
        if hasAudio {
            let filter = String(format: "[1:a]volume=%.3f,afade=t=out:st=%.2f:d=2.0[music];" +
                                "[0:a][music]amix=inputs=2:duration=first:dropout_transition=2[aout]",
                                Self.musicGain(base: 0.18, volume: volume), fadeStart)
            try await FFmpeg.run(["-y", "-i", video.path, "-stream_loop", "-1", "-i", music.path,
                                  "-filter_complex", filter,
                                  "-map", "0:v", "-map", "[aout]",
                                  "-c:v", "copy", "-c:a", "aac", "-ar", "44100", "-ac", "2", "-b:a", "192k",
                                  "-shortest", output.path], timeout: 1200, capture: .boundedStderrTail(), purpose: "music mix; video stream copy")
        } else {
            let filter = String(format: "[1:a]volume=%.3f,afade=t=out:st=%.2f:d=2.0[aout]",
                                Self.musicGain(base: 0.25, volume: volume), fadeStart)
            try await FFmpeg.run(["-y", "-i", video.path, "-stream_loop", "-1", "-i", music.path,
                                  "-filter_complex", filter,
                                  "-map", "0:v", "-map", "[aout]",
                                  "-c:v", "copy", "-c:a", "aac", "-ar", "44100", "-ac", "2", "-b:a", "192k",
                                  "-shortest", output.path], timeout: 1200, capture: .boundedStderrTail(), purpose: "music mix; video stream copy")
        }
    }

}

nonisolated extension FileManager {
    /// The copy is made beside the destination first: a full disk or a
    /// missing source leaves the file that was there as it was.
    func copyItemReplacing(at source: URL, to destination: URL) throws {
        guard fileExists(atPath: destination.path) else {
            try copyItem(at: source, to: destination)
            return
        }
        guard source.standardizedFileURL.path != destination.standardizedFileURL.path else { return }
        let copy = destination.deletingLastPathComponent()
            .appendingPathComponent(".copy-\(UUID().uuidString)").appendingPathExtension(destination.pathExtension)
        do {
            try copyItem(at: source, to: copy)
            guard rename(copy.path, destination.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? removeItem(at: copy)
            throw error
        }
    }
}

nonisolated extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
