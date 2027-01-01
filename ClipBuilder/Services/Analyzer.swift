import AppKit
import Foundation
import Synchronization
import Vision

// MAP (2.5k lines), by MARK section:
//   Discovery                 finding source videos on disk
//   Frame sampling            ffmpeg frame extraction and thinning
//   Prompts                   the analysis prompts (verbatim from analyzer.py)
//   Smart Sampling            scene-aware frame selection
//   People-only pass          task .people
//   Trim suggestion           task .trim
//   Fight scoring pass        action scoring from tags
//   Taste rubric distillation task .distill for the profile rubric
// AI calls go through callThinningFrames(task:), which retries with fewer frames.

/// Visual analysis pipeline — the Swift port of analyzer.py's visual mode:
/// sample frames, ask the AI for tag time-ranges + moments, persist scenes.
actor Analyzer {
    static let videoExtensions: Set<String> = ["mp4", "mov", "avi", "mkv", "webm"]
    static let maxFrames = 30

    private let ai: AIService

    init(ai: AIService) {
        self.ai = ai
    }

    /// The visual pass owns its stamp even when it infers a talking-footage type.
    nonisolated static func runSettings(_ settings: AnalysisRunSettings) -> AnalysisRunSettings {
        var settings = settings
        settings.pipeline = AnalysisPipeline.visualPass
        return settings
    }

    // MARK: - Discovery

    /// Probe format version. v3 reports display (rotation-applied)
    /// dimensions — rows probed earlier may carry sideways width/height and a
    /// wrong `wide` flag, so bumping this forces one full re-probe per DB.
    static let probeVersion = 3

    struct SourceScan: Equatable, Sendable {
        /// Files registered for the first time.
        var discovered = 0
        /// Files still being written (a copy in progress): not registered
        /// yet, the caller scans again once they have settled.
        var settling = 0
        /// Zero-duration rows removed because the same file registered
        /// properly under its finished fingerprint.
        var repaired = 0
        /// Rows without a file on this Mac that were pointed at a copy added
        /// here (`SourceRelink`), instead of registering a blank duplicate.
        var linked = 0
    }

    /// Size and modification date: the two values a copy in progress changes.
    nonisolated private static func signature(of url: URL) -> (size: Int?, modified: Date?)? {
        guard let values = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return ((values[.size] as? NSNumber)?.intValue, values[.modificationDate] as? Date)
    }

    /// Files modified this recently may still be arriving (Finder and the
    /// app's own import write them in place); they get a second look after
    /// a short pause before anything is fingerprinted.
    nonisolated static let settleWindow: TimeInterval = 5
    nonisolated(unsafe) static var settlePause: Duration = .seconds(1)

    /// Register every video file in the profile's source folder (recursive),
    /// keyed by content fingerprint so renames/moves don't duplicate rows.
    /// Files still being written wait for a later scan.
    @discardableResult
    func scanSourceFolder(profile: BrandProfile, database: Database) async throws -> SourceScan {
        let timing = PerfSignpost.begin("SourceScan", metadata: profile.sourceFolderURL.lastPathComponent)
        defer { PerfSignpost.end(timing) }
        let folder = profile.sourceFolderURL
        let probeVersionKey = "analyzer.probeVersion.\(profile.profileName)"
        let reprobeAll = UserDefaults.standard.integer(forKey: probeVersionKey) < Self.probeVersion
        let videos = try await database.fetchVideos()
        let known = Dictionary(videos.map { ($0.hash, ($0.path, $0.duration)) },
                               uniquingKeysWith: { first, _ in first })
        var result = SourceScan()
        var files: [(url: URL, before: (size: Int?, modified: Date?))] = []
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        while let item = enumerator?.nextObject() as? URL {
            guard Self.videoExtensions.contains(item.pathExtension.lowercased()) else { continue }
            try Task.checkCancellation()
            guard let before = Self.signature(of: item) else { continue }
            files.append((item, before))
        }
        // A file whose fingerprint and probe would describe a truncated copy
        // must not be registered: it would come back as a second row (with a
        // zero duration) once the copy finished. Freshly modified files are
        // measured again after a pause; one that grew or was touched is
        // still arriving.
        let now = Date.now
        let fresh = files.filter { file in
            guard let modified = file.before.modified else { return true }
            return now.timeIntervalSince(modified) < Self.settleWindow
        }
        if !fresh.isEmpty { try await Task.sleep(for: Self.settlePause) }
        var candidates: [(url: URL, hash: String, before: (size: Int?, modified: Date?))] = []
        for file in files {
            if fresh.contains(where: { $0.url == file.url }) {
                guard let after = Self.signature(of: file.url), after == file.before else {
                    result.settling += 1; continue
                }
            }
            let fingerprint = try? SourceIdentityCache.shared.fingerprint(of: file.url, force: reprobeAll)
            guard let hash = fingerprint else { continue }
            // Known and unmoved — skip the probes; rescans fire on every
            // folder event, so this must be cheap for existing files. A zero
            // duration means the registration probe failed (e.g. ffmpeg was
            // missing), so those rows get re-probed.
            if !reprobeAll, let (path, duration) = known[hash], path == file.url.path, duration > 0 { continue }
            candidates.append((file.url, hash, file.before))
        }
        let probed = try await BoundedConcurrency.map(candidates, limit: FFmpeg.jobLimit) { _, candidate in
            (candidate, await FFmpeg.info(of: candidate.url))
        }
        var claimed: Set<Int64> = [] // rows a file in this scan already took over
        for (candidate, info) in probed {
            // Changed while it was being fingerprinted and probed: still arriving.
            guard let after = Self.signature(of: candidate.url), after == candidate.before else {
                result.settling += 1; continue
            }
            let wide = info.width > 0 && info.height > 0 && info.width > info.height
            if known[candidate.hash] == nil {
                // A re-added copy of footage whose row has no file here (a
                // teammate's row, a moved file) takes that row over, scenes
                // and transcript included, rather than registering blank.
                if let target = SourceRelink.target(filename: candidate.url.lastPathComponent, duration: info.duration,
                                                    path: candidate.url.path,
                                                    in: videos.filter { !claimed.contains($0.id) }) {
                    claimed.insert(target.id)
                    try await database.linkVideo(id: target.id, path: candidate.url.path, duration: info.duration,
                                                 width: info.width, height: info.height, wide: wide)
                    if target.path != candidate.url.path { result.linked += 1 }
                    continue
                }
                result.discovered += 1
            }
            try await database.registerVideo(hash: candidate.hash, filename: candidate.url.lastPathComponent,
                                             path: candidate.url.path, duration: info.duration,
                                             width: info.width, height: info.height, wide: wide)
        }
        // A file registered while it was still copying left a zero-duration
        // row under the truncated fingerprint; once the finished file has its
        // own row at the same path, that row is a duplicate with nothing
        // attached (it was never analyzed). Remove it.
        let registered = try await database.fetchVideos()
        let byPath = Dictionary(grouping: registered.filter { $0.path != nil }, by: \.path)
        let ghosts = byPath.values.flatMap { rows -> [VideoRecord] in
            guard rows.contains(where: { $0.duration > 0 }) else { return [] }
            return rows.filter { $0.duration <= 0 }
        }
        if !ghosts.isEmpty {
            try await database.deleteVideos(ghosts.map(\.id))
            result.repaired = ghosts.count
        }
        // A copy registered under its own hash while the row it duplicates
        // had no file here: fold the copy into that row while nothing has
        // been produced from it yet.
        for pair in SourceRelink.duplicates(in: registered) where pair.local.id != pair.missing.id {
            guard try await !database.videoHasContent(id: pair.local.id) else { continue }
            try await database.mergeVideo(pair.local, into: pair.missing)
            result.linked += 1
        }
        // Only after every row was rewritten — a thrown probe retries the
        // full pass on the next scan.
        if reprobeAll, result.settling == 0 {
            UserDefaults.standard.set(Self.probeVersion, forKey: probeVersionKey)
        }
        return result
    }

    // MARK: - Frame sampling

    /// A user-chosen interval may sample denser than the automatic mode.
    static let maxCustomFrames = 100
    static let maxImageTokens = 150_000

    static func analysisTimeout(sampledFrameCount: Int) -> TimeInterval {
        sampledFrameCount > 30 ? 600 : 300
    }

    static func estimatedImageTokens(width: Int, height: Int) -> Int {
        Int(ceil(Double(width) * Double(height) / 750))
    }

    /// Evenly retain the largest grid that fits, reserving every reference.
    static func budgetedFrameIndices(tokens: [Int], referenceTokens: [Int] = []) -> [Int] {
        let allowance = maxImageTokens - referenceTokens.reduce(0, +)
        let cap = min(tokens.count, maxCustomFrames - referenceTokens.count)
        guard allowance >= 0, cap > 0 else { return [] }
        for count in stride(from: cap, through: 1, by: -1) {
            let indices = count == 1 ? [tokens.count / 2] : (0..<count).map {
                Int((Double($0) * Double(tokens.count - 1) / Double(count - 1)).rounded())
            }
            if indices.reduce(0, { $0 + tokens[$1] }) <= allowance { return indices }
        }
        return []
    }

    private static func imageTokens(_ frame: AIFrame) -> Int {
        guard let bitmap = NSBitmapImageRep(data: frame.jpeg) else {
            // Unknown dimensions must not silently bypass the request budget.
            return maxImageTokens + 1
        }
        return estimatedImageTokens(width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
    }

    private static func fitModelBudget(_ frames: [AIFrame], auxiliary: [AIFrame] = []) throws -> [AIFrame] {
        let references = auxiliary.map { imageTokens($0) }
        guard references.count <= maxCustomFrames, references.reduce(0, +) <= maxImageTokens else {
            throw AIError.unusableResponse("Reference images exceed the model's image budget. Reduce the number or size of references.")
        }
        return budgetedFrameIndices(tokens: frames.map { imageTokens($0) }, referenceTokens: references)
            .map { frames[$0] }
    }

    /// Scenes shorter than this aren't worth a breakdown pass — they're
    /// already about one action long.
    static let minBreakdownDuration = 8.0

    /// Variable-interval sampling matching analyzer.py: 1s (≤10s),
    /// 2s (≤60s), 3s (>60s); from 0.5s to duration−0.3s; max 30 frames.
    /// A non-nil `interval` overrides the automatic choice, capped at 100
    /// frames — when the requested density exceeds the cap, the interval is
    /// stretched so the frames still cover the WHOLE video evenly instead of
    /// only its first seconds.
    static func frameTimestamps(duration: Double, interval custom: Double? = nil) -> [Double] {
        frameTimestamps(start: 0, end: duration, interval: custom)
    }

    /// Windowed variant: samples only [start, end] (a trim range).
    static func frameTimestamps(start: Double, end: Double,
                                interval custom: Double? = nil, frameLimit: Int = maxCustomFrames) -> [Double] {
        let windowSpan = end - start
        var interval = custom ?? (windowSpan <= 10 ? 1.0 : (windowSpan <= 60 ? 2.0 : 3.0))
        let cap = custom == nil ? maxFrames : max(1, min(maxCustomFrames, frameLimit))
        let span = max(0, windowSpan - 0.8)
        if cap > 1, span / max(0.2, interval) >= Double(cap) {
            interval = span / Double(cap - 1)
        }
        var timestamps: [Double] = []
        var t = start + 0.5
        while t < end - 0.3 && timestamps.count < cap {
            timestamps.append(t)
            t += max(0.2, interval)
        }
        if timestamps.isEmpty && windowSpan > 0 {
            timestamps.append(start + min(0.5, windowSpan / 2))
        }
        return timestamps
    }

    private func extractFrames(url: URL, start: Double, end: Double, interval: Double?,
                               log: @Sendable (String) -> Void) async -> [AIFrame] {
        let timestamps = Self.frameTimestamps(start: start, end: end, interval: interval)
        var frames = await extractFrames(url: url, timestamps: timestamps, log: log)
        if let interval {
            // Once the fitted JPEGs reveal the actual token cost, resample
            // at the new interval rather than leaving holes in the old grid.
            if !frames.isEmpty, frames.count < timestamps.count {
                let stretched = Self.frameTimestamps(start: start, end: end, interval: interval,
                                                     frameLimit: frames.count)
                frames = await extractFrames(url: url, timestamps: stretched, log: log)
            }
            let wanted = Int(((end - start - 0.8) / max(0.2, interval)).rounded(.up))
            if wanted > frames.count, frames.count > 1 {
                let first = frames.first.flatMap { Double($0.label.dropLast()) } ?? start + 0.5
                let last = frames.last.flatMap { Double($0.label.dropLast()) } ?? end - 0.3
                log(String(format: "Sampling every %.1f s exceeds the model's image budget — stretched to every %.1f s (%d frames)",
                           interval, (last - first) / Double(frames.count - 1), frames.count))
            } else {
                log(String(format: "Sampling every %.1fs (%d frames)", interval, frames.count))
            }
        }
        return frames
    }

    /// Run an analysis-task AI call, halving the sampled frame grid and
    /// retrying whenever the provider rejects the request as too long — a
    /// thinner analysis beats a dead one. Auxiliary frames (markers, notes,
    /// taste examples) are never dropped; their labels and pixel sizes stay intact.
    /// `heartbeat`, when given, receives a fresh status line every few seconds
    /// while the provider is working ("waiting for Claude Code · 43 frames ·
    /// 2:15 of up to 10:00"), so a long call never looks stalled.
    private func callThinningFrames(prompt: String, task: AITask = .analysis,
                                    auxiliary: [AIFrame], sampled: [AIFrame],
                                    video: URL? = nil, lazySampled: AnalysisFrameSource? = nil,
                                    model: String?, provider: String?,
                                    progress: (@Sendable (Int) -> Void)? = nil,
                                    heartbeat: (@Sendable (String) -> Void)? = nil,
                                    log: @escaping @Sendable (String) -> Void) async throws -> AIResponse {
        let auxiliary = try await AnalysisImageBudget.fitReferences(auxiliary, log: log)
        let referenceBytes = auxiliary.reduce(0) { $0 + $1.jpeg.count }
        var frames = await AnalysisImageBudget.fit(sampled, reservingBytes: referenceBytes, log: log)
        frames = try Self.fitModelBudget(frames, auxiliary: auxiliary)
        try Task.checkCancellation()
        guard sampled.isEmpty || !frames.isEmpty else {
            throw AIError.unusableResponse("No sampled frame fits within the analysis image budget alongside the reference images.")
        }
        var currentVideo = video
        let fallbackFrames: (@Sendable () async throws -> [AIFrame])?
        if let lazySampled {
            fallbackFrames = {
                let sampled = try await lazySampled.frames()
                let byteFitted = await AnalysisImageBudget.fit(sampled, reservingBytes: referenceBytes, log: log)
                let fitted = try Self.fitModelBudget(byteFitted, auxiliary: auxiliary)
                try Task.checkCancellation()
                guard !fitted.isEmpty else {
                    throw AIError.unusableResponse("No fallback still fits within the analysis image budget.")
                }
                progress?(fitted.count)
                return auxiliary + fitted
            }
        } else {
            fallbackFrames = nil
        }
        while true {
            if currentVideo == nil { progress?(frames.count) }
            let waitState = Mutex<(provider: String, timeout: TimeInterval, started: ContinuousClock.Instant)?>(nil)
            let frameCount = frames.count
            let pulse: Task<Void, Never>? = heartbeat.map { heartbeat in
                Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(5))
                        guard !Task.isCancelled, let state = waitState.withLock({ $0 }) else { continue }
                        let elapsed = state.started.duration(to: .now).seconds
                        heartbeat("waiting for \(state.provider) · \(frameCount) frames · \(Self.clock(elapsed)) of up to \(Self.clock(state.timeout))")
                    }
                }
            }
            defer { pulse?.cancel() }
            do {
                return try await ai.call(prompt: prompt, task: task,
                                         frames: auxiliary + frames, video: currentVideo,
                                         fallbackFrames: currentVideo == nil ? nil : fallbackFrames,
                                         model: model, provider: provider,
                                         timeout: Self.analysisTimeout(sampledFrameCount: frames.count),
                                         timeoutForFrameCount: { count in
                                             Self.analysisTimeout(sampledFrameCount: count - auxiliary.count)
                                         }, log: log,
                                         waiting: { providerLabel, timeout in
                                             waitState.withLock { $0 = (providerLabel, timeout, .now) }
                                             heartbeat?("waiting for \(providerLabel) · \(frameCount) frames · 0:00 of up to \(Self.clock(timeout))")
                                         })
            } catch let error as ProcessRunnerError {
                guard case .timedOut = error else { throw error }
                if currentVideo != nil, let lazySampled {
                    currentVideo = nil
                    let fitted = await AnalysisImageBudget.fit(try await lazySampled.frames(),
                                                               reservingBytes: referenceBytes, log: log)
                    frames = try Self.fitModelBudget(fitted, auxiliary: auxiliary)
                }
                guard frames.count > 16 else { throw error }
                let previousCount = frames.count
                frames = frames.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element)
                log("Timed out with \(previousCount) frames — retrying with \(frames.count) frames")
            } catch let error as AIError {
                guard case .promptTooLong = error else { throw error }
                if currentVideo != nil, let lazySampled {
                    currentVideo = nil
                    frames = await AnalysisImageBudget.fit(try await lazySampled.frames(),
                                                          reservingBytes: referenceBytes, log: log)
                    frames = try Self.fitModelBudget(frames, auxiliary: auxiliary)
                    guard !frames.isEmpty else { throw error }
                    log("Native request too long — retrying with \(frames.count) still frames")
                    continue
                }
                guard frames.count > 8 else { throw error }
                frames = frames.enumerated()
                    .filter { $0.offset.isMultiple(of: 2) }
                    .map(\.element)
                log("Prompt too long for the model — retrying with \(frames.count) frames")
            }
        }
    }

    private nonisolated static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// Best-effort explanation for a frame batch that yielded nothing.
    nonisolated private static func unreadableSourceReason(_ url: URL) async -> String {
        guard FileManager.default.fileExists(atPath: url.path) else {
            let drive = (try? await DriveMediaResolver.shared.isDriveMedia(url)) ?? false
            return drive ? "the local copy is not on disk; Drive download pending or failed" : "the file is missing"
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        do {
            _ = try await DriveMediaResolver.shared.acquire(url)
        } catch {
            return "Drive media lease refused: \(GoogleDriveError.message(for: error)); \(size) bytes on disk"
        }
        return "file present, \(size) bytes, but no decoder produced a frame"
    }

    private func extractFrames(url: URL, timestamps: [Double],
                               log: @Sendable (String) -> Void) async -> [AIFrame] {
        let jpegFrames = await ThumbnailService.jpegFrames(
            url: url, at: timestamps, maxDimension: CGFloat(AnalysisImageBudget.longestEdge))
        let frames = zip(timestamps, jpegFrames).compactMap { timestamp, jpeg in
            jpeg.map { AIFrame(jpeg: $0, label: String(format: "%.1fs", timestamp)) }
        }
        let fitted = await AnalysisImageBudget.fit(frames, log: log)
        return (try? Self.fitModelBudget(fitted)) ?? []
    }

    // MARK: - Prompts (verbatim from analyzer.py)

    private static func tagList(_ tags: [String: [String]]) -> String {
        tags.sorted { $0.key < $1.key }
            .map { "  \($0.key.uppercased()): \($0.value.joined(separator: ", "))" }
            .joined(separator: "\n") + "\n"
    }

    /// User-supplied context injected ahead of the tagging rules.
    private static func instructionsBlock(_ instructions: String) -> String {
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return """

        ## USER CONTEXT (HIGHEST PRIORITY — apply this when tagging and noting moments)
        \(trimmed)

        If this context RESTRICTS what footage to include (e.g. "only scenes with a particular person"), treat it as a HARD FILTER: omit every time range where the restriction is not met, even if tags would otherwise apply there. Returning fewer ranges — or none at all — is the correct behavior when little or nothing matches. Never tag excluded footage "just in case".

        """
    }

    /// The profile's taste knowledge — a general rubric plus per-video-type
    /// rubrics distilled from exemplar reels. Matching moments get the
    /// "highlight" tag; type matches also get "highlight:<category>".
    /// `exampleCount` = attached "TASTE EXAMPLE" frames riding along.
    private static func tasteBlock(_ rubric: String, categories: [TasteCategory],
                                   exampleCount: Int) -> String {
        let trimmed = rubric.trimmingCharacters(in: .whitespacesAndNewlines)
        let active = categories.filter {
            !$0.rubric.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !trimmed.isEmpty || !active.isEmpty else { return "" }
        var block = "\n## TASTE RUBRIC (what a keeper moment looks like for this user)\n"
        if !trimmed.isEmpty { block += trimmed + "\n" }
        if !active.isEmpty {
            block += "\nVIDEO-TYPE RUBRICS — a range matching one of these ALSO gets that type's own tag:\n"
            for category in active {
                block += "- tag \"highlight:\(category.key)\" (\(category.label)):\n"
                    + category.rubric.split(separator: "\n")
                        .map { "  \($0)" }.joined(separator: "\n") + "\n"
            }
        }
        if exampleCount > 0 {
            block += "\n\(exampleCount) image(s) labeled \"TASTE EXAMPLE …\" ride along with the frames — actual moments from the user's exemplar reels. Treat them as visual definitions of these rubrics.\n"
        }
        block += "\nIn ADDITION to the tag vocabulary below, tag every time range matching the rules above with \"highlight\" (plus the matching \"highlight:<type>\" tag when a video-type rubric matched). Be selective — highlights mark the genuinely strong moments, not everything that vaguely qualifies.\n"
        return block
    }

    /// Timestamped, per-video notes — the model relates each to the nearest
    /// sampled frames. When `withReferenceFrames`, each note's exact anchor
    /// frame rides along so the model can resolve what the note points at.
    private static func notesBlock(_ notes: [VideoNote], withReferenceFrames: Bool) -> String {
        guard !notes.isEmpty else { return "" }
        let lines = notes
            .sorted { $0.atTime < $1.atTime }
            .map { String(format: "- at %.1fs: %@", $0.atTime, $0.note) }
            .joined(separator: "\n")
        let referenceGuidance = withReferenceFrames ? """
        Each note has a matching image labeled "REFERENCE for note at Xs" — the exact frame the user was looking at when they wrote it. Use it to resolve what the note refers to (e.g. which person "this guy" is), then apply the note.
        """ : ""
        return """

        ## USER NOTES FOR THIS VIDEO (HIGHEST PRIORITY — each anchored at a video timestamp)
        \(lines)
        \(referenceGuidance)
        Relate each note to the frames nearest its timestamp and let it guide your tagging and moments around that part of the video. If a note states a video-wide restriction (e.g. "only include scenes with this person"), treat it as a HARD FILTER for the whole video: omit every time range where the restriction is not met.

        """
    }

    /// The people breakdown: every distinct person gets a stable key. Known
    /// people from earlier videos ride along (with the user's names) so the
    /// same person keeps one identity across the whole library. The filename
    /// often carries the subjects' real names — offered for matching known
    /// people and for suggesting names on new ones.
    /// nil = people detection off for this run: no block at all.
    private static func peopleBlock(_ knownPeople: [PersonRecord]?, filename: String) -> String {
        guard let knownPeople else { return "" }
        let known = knownPeople.isEmpty ? "None yet — every person you find is new." :
            knownPeople.map { person in
                let named = person.name.isEmpty ? "" : " (the user calls them \"\(person.name)\")"
                return "  - key \"\(person.key)\": \(person.descriptor)\(named)"
            }.joined(separator: "\n")
        return """

        ## PEOPLE BREAKDOWN (always include)
        Identify each DISTINCT person who appears clearly in the video (skip incidental background passers-by).
        Skip officials and support staff — referees, judges, cornermen, ring/production staff, commentators — unless the user context explicitly asks for them: they get no people entry and no person tags. The subjects are the people the footage is ABOUT.
        KNOWN PEOPLE from this library — when someone in the frames is visually the same person, REUSE their exact key:
        \(known)
        The video's filename is "\(filename)". Real names come from TWO sources — read both:
        - ON-SCREEN TEXT (strongest evidence): broadcast graphics such as chyrons/lower-thirds (e.g. "DU PLESSIS ⋯ STRICKLAND" beside the fight clock), corner name banners, tale-of-the-tape cards, scoreboards, walkout captions, commentary name straps. Match each name to the person it labels — a lower-third lists the fighters in their on-screen corner order, and the name usually sits nearest its fighter.
        - FILENAME: filenames often carry the real names of the people in the footage.
        Use these names three ways:
        - If a name matches a KNOWN person's name above, that is strong evidence to reuse their key.
        - Set "suggested_name" whenever you are confident of a person's real name from these sources: on every NEW key, AND on a reused KNOWN key whose entry above has no user name yet. Copy names as written (normalize ALL-CAPS to standard capitalization); null when unsure — never invent or guess a name.
        - If a KNOWN person's registered name above is MISSPELLED — the on-screen graphics or the person's standard, well-documented spelling shows the correct form — set "corrected_name" on their entry to the fixed spelling (accents and capitalization included). Fix ONLY the spelling of the SAME name: never substitute a different person's name or swap in a nickname; null when the registered name is already right or you are unsure.
        In your JSON response, ALSO include a top-level "people" array:
        "people": [{"key": "<known key, or a new kebab-case slug you invent>", "description": "<concise visual description: build, hair, clothing, distinguishing marks>", "suggested_name": "<name from on-screen graphics or the filename, or null>", "corrected_name": "<fixed spelling of a known person's misspelled registered name, or null>", "ranges": [{"start": 0.0, "end": 5.2}]}]
        Rules: reuse a known key ONLY when confident it is the same person; invent a new key otherwise; one entry per person; ranges cover where that person is clearly visible.
        Every time range you return in "tags" that shows a person MUST be covered by that person's ranges here — footage with people but no person attribution is an error. (Footage with nobody in it may still be tagged normally.)
        AND include a top-level "outcome" object IF this video shows a fight/match RESULT — signals: the referee stopping the action, a fighter unconscious or tapping, the hand raise, a victory celebration, broadcast result graphics:
        "outcome": {"method": "<ko|tko|submission|decision|draw|no-contest>", "winner_key": "<person key of the winner, or null if unsure>", "loser_key": "<person key, or null>", "event": "<event name from broadcast graphics/filename (e.g. \"UFC 330\" or a title-fight strap like \"UFC MIDDLEWEIGHT CHAMPIONSHIP\"), or null>", "round": <round number when the fight clock's round indicator is readable (e.g. "R5" → 5), or null>}
        Use "outcome": null when the video shows no result (training, interview, preview). Never guess the winner — null beats wrong.

        """
    }

    /// Once-per-analysis filename proposal: auto-generated names (screen
    /// recordings, camera defaults, hex dumps) get a descriptive replacement
    /// built from what the model actually saw; a descriptive name that
    /// misspells a person or event gets its spelling fixed.
    private static func filenameBlock(_ filename: String) -> String {
        """

        ## FILENAME SUGGESTION
        The file is currently named "\(filename)". Include a top-level "suggested_filename" in TWO cases:
        - The name looks auto-generated or says nothing about the content — screen-recording/camera defaults ("ScreenRecording_…", "IMG_1234", "DSC…"), bare dates/timestamps, hex or UUID strings: build a short human-readable name from what the footage actually shows: the people (named via on-screen graphics or known people), event, round, and content type. Example: "Du Plessis vs Strickland - UFC Middleweight Championship R5".
        - The name describes the content but MISSPELLS a person's or event's name: return the same name with ONLY the spelling fixed (use the person's standard, well-documented spelling).
        Plain text only — no file extension, no slashes, colons, or quotes, at most 60 characters. If the current name already describes the content and is spelled correctly, return "suggested_filename": null.

        """
    }

    /// A model-proposed filename made safe for disk: path/quote characters
    /// stripped, whitespace collapsed, length capped — nil when nothing
    /// usable remains or it just matches the current name anyway.
    static func sanitizedFilenameSuggestion(_ raw: String, currentFilename: String) -> String? {
        let cleaned = raw
            .components(separatedBy: CharacterSet(charactersIn: "/\\:\"\n\r"))
            .joined(separator: " ")
            .components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            .joined(separator: " ")
        let currentBase = (currentFilename as NSString).deletingPathExtension
        guard !cleaned.isEmpty,
              cleaned.caseInsensitiveCompare(currentBase) != .orderedSame else { return nil }
        return String(cleaned.prefix(80))
    }

    /// True when `candidate` is plausibly the same name as `current` with
    /// only its spelling fixed — accents, capitalization, a few letters —
    /// measured as a small edit distance between the case/diacritic-folded
    /// strings. The gate that keeps a model "correction" from ever replacing
    /// a person's name with a different person's.
    static func isSpellingFix(of current: String, candidate: String) -> Bool {
        func folded(_ name: String) -> [Character] {
            Array(name.folding(options: [.diacriticInsensitive, .caseInsensitive],
                               locale: nil))
        }
        let a = folded(current), b = folded(candidate)
        guard !a.isEmpty, !b.isEmpty else { return false }
        // Levenshtein, single-row.
        var row = Array(0...b.count)
        for (i, charA) in a.enumerated() {
            var previous = row[0]
            row[0] = i + 1
            for (j, charB) in b.enumerated() {
                let cost = charA == charB ? previous : min(previous, row[j], row[j + 1]) + 1
                previous = row[j + 1]
                row[j + 1] = cost
            }
        }
        // A third of the name, at least one edit — "Sean" → "Juan" (2 edits
        // on 4 letters) must fail while "Blanchowics" → "Blachowicz" passes.
        return row[b.count] <= max(1, min(a.count, b.count) / 3)
    }

    /// The ground-truth block for user-drawn identity boxes: each marker has
    /// a matching cropped portrait image riding along with the frames.
    private static func markerBlock(_ markers: [(marker: PersonMarker, person: PersonRecord)]) -> String {
        guard !markers.isEmpty else { return "" }
        let lines = markers.map { entry in
            String(format: "- At %.1fs: \"%@\" — REUSE their exact key \"%@\"",
                   entry.marker.atTime, entry.person.displayName, entry.person.key)
        }.joined(separator: "\n")
        return """

        ## PERSON MARKERS (ground truth from the user — absolute)
        The user drew a box around specific people. Each marker below has a matching image labeled "PERSON MARKER: <name> at <time>s" — a crop showing EXACTLY that person at that moment.
        \(lines)
        Treat these identities as fact: study each portrait, recognize the same person everywhere they appear in the frames, and use their exact key in the people breakdown and tag ranges. Never assign a marker's key to someone who doesn't match its portrait, and never invent a new key for a marked person.

        """
    }

    /// The boxed people the user excluded — their portraits ride along.
    private static func ignoreBlock(_ count: Int) -> String {
        guard count > 0 else { return "" }
        return """

        ## IGNORE MARKERS (absolute)
        The user boxed \(count) person(s) to EXCLUDE — each has a matching image labeled "IGNORE MARKER at Xs". These are officials, staff, or bystanders: never create a people entry for them, never tag ranges for them, and never let their presence influence which footage is kept. Treat them as background.

        """
    }

    private static func fullAnalysisPrompt(domain: String, duration: Double, tags: [String: [String]],
                                           instructions: String, notes: [VideoNote],
                                           notesHaveReferenceFrames: Bool,
                                           knownPeople: [PersonRecord]?,
                                           markers: [(marker: PersonMarker, person: PersonRecord)],
                                           filename: String,
                                           tasteRubric: String = "",
                                           tasteCategories: [TasteCategory] = [],
                                           tasteExampleCount: Int = 0,
                                           ignoreCount: Int = 0) -> String {
        """
        You are analyzing frames from a \(domain) video.
        Video duration: \(String(format: "%.1f", duration))s. Frames are shown at their timestamps.
        \(instructionsBlock(instructions))\(tasteBlock(tasteRubric, categories: tasteCategories, exampleCount: tasteExampleCount))\(notesBlock(notes, withReferenceFrames: notesHaveReferenceFrames))\(peopleBlock(knownPeople, filename: filename))\(filenameBlock(filename))\(markerBlock(markers))\(ignoreBlock(ignoreCount))
        Your job: produce a TAG-CENTRIC analysis. For each tag that applies to this
        video, provide the TIME RANGES where that tag is present. Also note any
        important moments (dialog, key events).

        AVAILABLE TAGS (only use tags from this list):
        \(tagList(tags))
        Return a JSON object with this exact structure:
        {
          "video_type": "<fight|training|interview|talking_head|podcast|recap|other>",
          "tags": {
            "tag_name": [{"start": 0.0, "end": 5.2}, {"start": 12.0, "end": 18.5}],
            "another_tag": [{"start": 0.0, "end": 30.0}]
          },
          "sequences": [
            {"start": 12.0, "end": 18.5, "narrative": "A pressures B against the cage, lands a 3-punch combination; B changes levels, A sprawls and finishes with two knees — B drops to seated.", "score": 8.7, "reason": "escalating exchange with a clear payoff"}
          ],
          "moments": [
            {"at": 3.5, "note": "clean right hook lands", "dialog": null},
            {"at": 15.0, "note": "coach gives instructions", "dialog": "Mao na cara dele [EN: Hand on his face]"}
          ]
        }

        SEQUENCES — the part that makes highlights good:
        - For every action time range you tag, add a matching "sequences" entry with the SAME start/end: a beat-by-beat story (1-3 sentences) of what happens, who does what to whom.
        - "score" is 0-10 for ENTERTAINMENT, not action count. Score the shape of the sequence: pressure → exchange → escalation → visible payoff (a landed shot, a reaction, a takedown, a reversal) scores high; isolated strikes with no consequence score low. A knockdown/finish/near-finish is 9+; a clean escalating exchange 7-9; routine action 4-6; filler under 4.
        - Pad each sequence's range to include its lead-in and its payoff/reaction — a highlight cut without the reaction feels amputated.
        - Non-action ranges (arena, backstage, interviews) don't need sequence entries.

        RULES:
        - "video_type" classifies the WHOLE video: "fight" = an actual competitive bout (a result at stake, referee/cage/ring context), "training" = gym/practice/sparring/pad-work footage, "interview" = a press or Q&A clip with an interviewer, "talking_head" = one person speaking straight to camera, under about 3 minutes, "podcast" = a long-form conversation, often two speakers side by side or in a studio, "recap" = an edited recap/highlight package about a fight, "other" = anything else. Pick the single best fit for what dominates the video.
        - Only include tags that actually appear in the video
        - Time ranges can overlap -- e.g. "striking" and "high-energy" can cover different ranges
        - A tag can have multiple ranges if it appears at different times
        - Be precise with timestamps -- use the frame timestamps as anchors
        - Ranges must be within 0.0 to \(String(format: "%.1f", duration))
        - A broad tag like "cage" can span the entire video if applicable
        - For "moments": include dialog/speech (with English translation if not English),
          key events, visible on-screen text, and any notable points useful for montage editing
        - Apply "low-quality" to ranges that are unusable for a highlight reel:
          badly out-of-focus, motion-blurred to the point of being unreadable,
          black/blank/transition frames, severe shaky-cam, accidental footage
          (filmer's feet, lens cap), or visually broken (compression artifacts).
          Do NOT apply "low-quality" just because the action is calm or boring --
          only when the FOOTAGE itself is unusable.
        - Return ONLY the JSON object, no markdown fences, no explanation
        """
    }

    private static func incrementalPrompt(domain: String, duration: Double, newTags: [String],
                                          instructions: String, notes: [VideoNote],
                                          notesHaveReferenceFrames: Bool) -> String {
        """
        You are analyzing frames from a \(domain) video.
        Video duration: \(String(format: "%.1f", duration))s. Frames are shown at their timestamps.
        \(instructionsBlock(instructions))\(notesBlock(notes, withReferenceFrames: notesHaveReferenceFrames))
        This video has already been analyzed for some tags. Now I need you to check
        for ONLY these NEW tags:
        \(newTags.sorted().joined(separator: ", "))

        For each of these tags that appears in the video, provide the time ranges
        where it is present. Skip any tag that doesn't apply.

        Return a JSON object:
        {
          "tags": {
            "tag_name": [{"start": 0.0, "end": 5.2}, ...],
            ...
          }
        }

        RULES:
        - Only check for the tags listed above -- ignore everything else
        - Time ranges must be within 0.0 to \(String(format: "%.1f", duration))
        - Be precise with timestamps using the frame timestamps as anchors
        - Return ONLY the JSON object, no markdown fences, no explanation
        - If NONE of the new tags apply, return: {"tags": {}}
        """
    }

    /// Second-pass prompt: split one coarse scene into its individual
    /// actions, using the same tag vocabulary and JSON shape as the main
    /// pass so the results merge straight into it.
    static func breakdownPrompt(domain: String, start: Double, end: Double,
                                tags: [String: [String]], instructions: String = "") -> String {
        String(format: """
        You are analyzing ONE continuous scene from a %@ video, running from %.1fs to %.1fs. \
        The attached frames are labeled with their absolute timestamps within that window.
        %@

        Break this scene down into its individual actions. Each distinct exchange — a strike \
        combination, a takedown attempt, a scramble, a submission attempt, or any other \
        self-contained action — must be its OWN time range: start when the action begins, end \
        when it resolves or the participants reset. Never return one range spanning several \
        exchanges.

        TAGS (tag each range with every tag that applies):
        %@
        Rules:
        - All time ranges must be within %.1f to %.1f
        - Typical actions last 1–8 seconds; quiet stretches between actions may be left untagged
        - Ranges for the same tag must not overlap
        - Anchor timestamps on the frame labels
        - ALSO return a "sequences" entry per action range: same start/end, "narrative" (a 1-2 sentence beat-by-beat story of the action) and "score" (0-10 ENTERTAINMENT: escalation with a visible payoff scores high, isolated action low)
        - Return ONLY a JSON object of the form {"tags": {"tag-name": [{"start": 12.0, "end": 15.5}]}, "sequences": [{"start": 12.0, "end": 15.5, "narrative": "...", "score": 7.5}]} — no markdown fences, no explanation
        - If nothing distinct happens, return: {"tags": {}, "sequences": []}
        """, domain, start, end, instructionsBlock(instructions), tagList(tags), start, end)
    }

    /// One dense look at a single scene's window: up to 120 frames at ≥0.25s
    /// spacing, returning validated tag ranges (absolute timestamps) for the
    /// individual actions inside it.
    private func breakdownScene(url: URL, window: (start: Double, end: Double),
                                domain: String, tags: [String: [String]], allTags: Set<String>,
                                instructions: String = "",
                                provider: String?, model: String?,
                                log: @escaping @Sendable (String) -> Void) async throws
        -> (tags: [String: [(start: Double, end: Double)]],
            sequences: [(start: Double, end: Double, narrative: String, score: Double)]) {
        let span = window.end - window.start
        let interval = max(0.25, span / Double(Self.maxCustomFrames))
        var timestamps: [Double] = []
        var t = window.start + 0.1
        while t < window.end - 0.1 && timestamps.count < Self.maxCustomFrames {
            timestamps.append(t.rounded(toPlaces: 1))
            t += interval
        }
        let frames = await extractFrames(url: url, timestamps: timestamps, log: log)
        guard !frames.isEmpty else { return ([:], []) }
        log(String(format: "Re-examining %.1f–%.1fs with %d dense frames…",
                   window.start, window.end, frames.count))
        let prompt = Self.breakdownPrompt(domain: domain, start: window.start, end: window.end,
                                          tags: tags, instructions: instructions)
        let response = try await callThinningFrames(prompt: prompt, auxiliary: [], sampled: frames,
                                                    model: model, provider: provider, log: log)
        guard let object = AIResponseParser.jsonObject(from: response.text),
              let rawTags = object["tags"] as? [String: Any] else { return ([:], []) }
        var cleanTags: [String: [(start: Double, end: Double)]] = [:]
        for (tag, value) in rawTags {
            guard allTags.contains(tag), let ranges = value as? [[String: Any]] else { continue }
            var clean: [(Double, Double)] = []
            for range in ranges {
                let start = max(window.start,
                                ((range["start"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
                let end = min(window.end,
                              ((range["end"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
                if end > start { clean.append((start, end)) }
            }
            if !clean.isEmpty { cleanTags[tag] = clean }
        }
        var sequences: [(start: Double, end: Double, narrative: String, score: Double)] = []
        for entry in object["sequences"] as? [[String: Any]] ?? [] {
            let start = max(window.start, ((entry["start"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
            let end = min(window.end, ((entry["end"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
            let narrative = (entry["narrative"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard end > start, !narrative.isEmpty else { continue }
            let score = min(10, max(0, (entry["score"] as? NSNumber)?.doubleValue ?? 5))
            sequences.append((start, end, narrative, score))
        }
        return (cleanTags, sequences)
    }

    // MARK: - Smart Sampling

    /// One coarse window of the Smart Sampling map: tags, sequences and
    /// moments inside it plus how busy the section is.
    nonisolated struct WindowMap: Sendable {
        var window: (start: Double, end: Double)
        var tags: [String: [(start: Double, end: Double)]] = [:]
        var sequences: [(start: Double, end: Double, narrative: String, score: Double)] = []
        var moments: [(at: Double, note: String, dialog: String?)] = []
        var activity = 0.0

        init(window: (start: Double, end: Double)) { self.window = window }

        /// A window restored from the checkpoint of an interrupted run.
        init(_ saved: AnalysisCheckpoint.WindowResult) {
            window = saved.window.tuple
            tags = AnalysisCheckpoint.Range.decode(saved.tags)
            sequences = saved.sequences.map(\.tuple)
            moments = saved.moments.map(\.tuple)
            activity = saved.activity
        }

        var checkpointResult: AnalysisCheckpoint.WindowResult {
            AnalysisCheckpoint.WindowResult(window: AnalysisCheckpoint.Range(window),
                                            tags: AnalysisCheckpoint.Range.encode(tags),
                                            sequences: sequences.map { AnalysisCheckpoint.Sequence($0) },
                                            moments: moments.map { AnalysisCheckpoint.Moment($0) },
                                            activity: activity)
        }
    }

    /// Coarse-map prompt: the full pass's tag/sequence/moment shape for one
    /// section, plus an activity score that decides whether the dense pass
    /// looks here at all.
    static func windowMapPrompt(domain: String, start: Double, end: Double,
                                tags: [String: [String]], instructions: String) -> String {
        String(format: """
        You are analyzing ONE SECTION of a %@ video: from %.1fs to %.1fs of a longer recording. \
        Frames are sampled about %.0f seconds apart and labeled with their absolute timestamps.
        %@
        Your job: map what happens in this section. For each tag that applies, give the TIME RANGES \
        where it is present, and rate the section's physical ACTIVITY.

        AVAILABLE TAGS (only use tags from this list):
        %@
        Return ONLY a JSON object of this exact shape:
        {"activity": 0, "tags": {"tag_name": [{"start": 0.0, "end": 5.2}]}, "sequences": [{"start": 0.0, "end": 5.2, "narrative": "...", "score": 0}], "moments": [{"at": 3.5, "note": "...", "dialog": null}]}

        RULES:
        - "activity" is 0-10 for how much physical action the section holds: 0 = people sitting and talking, \
          5 = drills or light movement, 8+ = live exchanges, sparring, or a bout in progress.
        - All time ranges must be within %.1f to %.1f. Frames are sparse, so ranges may be approximate — \
          a denser pass follows wherever there is action.
        - Add a "sequences" entry (beat-by-beat narrative, 0-10 ENTERTAINMENT score) only for action ranges.
        - Only include tags that actually appear in these frames.
        - Return ONLY the JSON object, no markdown fences, no explanation.
        """, domain, start, end, SmartSampling.coarseInterval, instructionsBlock(instructions),
           tagList(tags), start, end)
    }

    nonisolated static func parseWindowMap(_ text: String, window: (start: Double, end: Double),
                                           allTags: Set<String>) -> WindowMap {
        var result = WindowMap(window: window)
        guard let object = AIResponseParser.jsonObject(from: text) else { return result }
        result.activity = min(10, max(0, (object["activity"] as? NSNumber)?.doubleValue ?? 0))
        for (tag, value) in object["tags"] as? [String: Any] ?? [:] {
            guard allTags.contains(tag), let ranges = value as? [[String: Any]] else { continue }
            var clean: [(Double, Double)] = []
            for range in ranges {
                let start = max(window.start, ((range["start"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
                let end = min(window.end, ((range["end"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
                if end > start { clean.append((start, end)) }
            }
            if !clean.isEmpty { result.tags[tag] = clean }
        }
        for entry in object["sequences"] as? [[String: Any]] ?? [] {
            let start = max(window.start, ((entry["start"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
            let end = min(window.end, ((entry["end"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
            let narrative = (entry["narrative"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard end > start, !narrative.isEmpty else { continue }
            let score = min(10, max(0, (entry["score"] as? NSNumber)?.doubleValue ?? 5))
            result.sequences.append((start, end, narrative, score))
        }
        for moment in object["moments"] as? [[String: Any]] ?? [] {
            let at = ((moment["at"] as? NSNumber)?.doubleValue ?? -1).rounded(toPlaces: 1)
            guard at >= window.start, at <= window.end else { continue }
            result.moments.append((at, moment["note"] as? String ?? "", moment["dialog"] as? String))
        }
        return result
    }

    /// Smart Sampling phase 2: every coarse window in parallel. A failed
    /// window logs and yields nothing; the classic pass already covered it.
    private func coarseMapPass(url: URL, windows: [(start: Double, end: Double)], domain: String,
                               tags: [String: [String]], allTags: Set<String>, instructions: String,
                               provider: String?, model: String?,
                               recorder: AnalysisCheckpointRecorder<AnalysisCheckpoint.VisualState>,
                               log: @escaping @Sendable (String) -> Void,
                               progress: @escaping @Sendable (Double, String) -> Void) async throws -> [WindowMap] {
        let done = await recorder.state.coarse
        return try await BoundedConcurrency.map(windows, limit: SmartSampling.coarseConcurrency) { index, window in
            try Task.checkCancellation()
            // Mapped before the run stopped: the saved answer stands.
            if let saved = done.first(where: { $0.window.matches(window) }) {
                return WindowMap(saved)
            }
            progress(0.3 + 0.25 * Double(index) / Double(max(1, windows.count)),
                     "mapping section \(index + 1) of \(windows.count)")
            let frames = await self.extractFrames(url: url, timestamps: SmartSampling.coarseTimestamps(window: window), log: log)
            guard !frames.isEmpty else { return WindowMap(window: window) }
            let prompt = Self.windowMapPrompt(domain: domain, start: window.start, end: window.end,
                                              tags: tags, instructions: instructions)
            do {
                let response = try await self.callThinningFrames(prompt: prompt, auxiliary: [], sampled: frames,
                                                                 model: model, provider: provider, log: log)
                let map = Self.parseWindowMap(response.text, window: window, allTags: allTags)
                log(String(format: "Smart Sampling: %.0f–%.0fs mapped — activity %.0f, %d tag(s)",
                           window.start, window.end, map.activity, map.tags.count))
                let result = map.checkpointResult
                await recorder.record { $0.coarse.append(result) }
                return map
            } catch is CancellationError {
                throw CancellationError()
            } catch where Self.isSkippableWindowError(error) {
                log(String(format: "Smart Sampling: %.0f–%.0fs failed — %@", window.start, window.end,
                           error.localizedDescription))
                return WindowMap(window: window)
            } catch {
                if await self.leavesOut(window, after: error, provider: provider, model: model, recorder: recorder, log: log) {
                    return WindowMap(window: window)
                }
                // The provider itself is the problem (unreachable, signed
                // out, out of quota): stop with the checkpoint intact
                // rather than finish with silent holes in the map.
                log(String(format: "Smart Sampling: %.0f–%.0fs failed — %@. Stopping here; Analyze again to resume.",
                           window.start, window.end, error.localizedDescription))
                throw error
            }
        }
    }

    /// A window whose answer could not be used is skipped (the classic
    /// pass already covers it); any other failure — the provider
    /// unreachable, not signed in, out of quota — stops the run so it can
    /// resume from its checkpoint.
    nonisolated static func isSkippableWindowError(_ error: Error) -> Bool {
        switch error as? AIError {
        case .emptyResponse, .unusableResponse, .promptTooLong: true
        default: false
        }
    }

    /// What to do about a window whose call failed for the provider's own
    /// reason. The first time, always stop: the run resumes there. A window
    /// that fails again while the provider answers everything else (a refused
    /// picture, say) would stop every resume, so it alone is left out, and
    /// the finished run says so.
    nonisolated static func leavesOutWindow(_ error: Error, failedBefore: Bool, providerAnswers: Bool) -> Bool {
        if isSkippableWindowError(error) { return true }
        switch error as? AIError {
        case .quotaExhausted, .notAuthenticated, .notConfigured: return false
        default: return failedBefore && providerAnswers
        }
    }

    /// Notes a failed window in the checkpoint and answers whether the run
    /// goes on without it.
    private func leavesOut(_ window: (start: Double, end: Double), after error: Error, provider: String?, model: String?,
                           recorder: AnalysisCheckpointRecorder<AnalysisCheckpoint.VisualState>,
                           log: @escaping @Sendable (String) -> Void) async -> Bool {
        let range = AnalysisCheckpoint.Range(window)
        // Another window already stopped the run: this one only died with it.
        guard !Task.isCancelled else { return false }
        let before = await recorder.state.failed?.contains(range) == true
        let answers = before ? await providerAnswers(provider: provider, model: model) : false
        guard !Task.isCancelled else { return false }
        let leaves = Self.leavesOutWindow(error, failedBefore: before, providerAnswers: answers)
        await recorder.record { state in
            if leaves { state.leftOut = (state.leftOut ?? []) + [range] }
            else if !before { state.failed = (state.failed ?? []) + [range] }
        }
        if leaves {
            log(String(format: "%.0f–%.0fs failed twice while the AI answers everything else. Left out: %@",
                       window.start, window.end, error.localizedDescription))
        }
        return leaves
    }

    /// One short question to the same provider, asked only about a window
    /// that already stopped an earlier run.
    private func providerAnswers(provider: String?, model: String?) async -> Bool {
        (try? await ai.call(prompt: "Reply with the single word: ready", task: .analysis, model: model,
                            provider: provider, timeout: 90)) != nil
    }

    // MARK: - People-only pass

    private static func peopleOnlyPrompt(domain: String, duration: Double,
                                         knownPeople: [PersonRecord],
                                         markers: [(marker: PersonMarker, person: PersonRecord)],
                                         ignoreCount: Int, filename: String, videoType: VideoType?,
                                         speaking: String) -> String {
        let known = knownPeople.isEmpty ? "None yet — every person you find is new." :
            knownPeople.map { person in
                let named = person.name.isEmpty ? "" : " (the user calls them \"\(person.name)\")"
                return "  - key \"\(person.key)\": \(person.descriptor)\(named)"
            }.joined(separator: "\n")
        return """
        You are identifying the PEOPLE in a \(domain) video — nothing else.
        Video duration: \(String(format: "%.1f", duration))s. Frames are shown at their timestamps.
        \(markerBlock(markers))\(ignoreBlock(ignoreCount))
        Identify each DISTINCT person who appears clearly in the video (skip incidental background passers-by).
        Skip officials and support staff — referees, judges, cornermen, ring/production staff, commentators — they are not subjects.
        KNOWN PEOPLE from this library — when someone in the frames is visually the same person, REUSE their exact key:
        \(known)
        The video's filename is "\(filename)". Real names come from two sources: ON-SCREEN TEXT — broadcast graphics like chyrons/lower-thirds, corner name banners, tale-of-the-tape cards, scoreboards, captions (match each name to the person it labels) — and the FILENAME, which often carries the subjects' real names. If a name matches a KNOWN person, that supports reusing their key; set "suggested_name" for a NEW person, or for a reused KNOWN key whose entry above has no user name, whenever you are confident (normalize ALL-CAPS; null when unsure — never guess).
        If a KNOWN person's registered name above is MISSPELLED — the on-screen graphics or the person's standard, well-documented spelling shows the correct form — set "corrected_name" on their entry to the fixed spelling (accents and capitalization included). Fix ONLY the spelling of the SAME name: never substitute a different person's name or swap in a nickname; null when the registered name is already right or you are unsure.
        \(filenameBlock(filename))
        \(VIPRules.promptGuidance(videoType: videoType))
        \(speaking.isEmpty ? "" : speaking + "\nUse who speaks, for how long, and who asks the questions to tell guests from hosts.")
        Return ONLY a JSON object, no markdown fences:
        {"people": [{"key": "<known key, or a new kebab-case slug>", "description": "<concise visual description: build, hair, clothing, marks>", "vip": true, "vip_reason": "<why this person is or is not a VIP>", "suggested_name": "<name from on-screen graphics or the filename, or null>", "corrected_name": "<fixed spelling of a known person's misspelled registered name, or null>", "ranges": [{"start": 0.0, "end": 5.2}], "portrait": {"at": <timestamp of a frame where this person is clearly and fully visible>, "x": 0.1, "y": 0.2, "w": 0.25, "h": 0.6}}], "suggested_filename": "<per the FILENAME SUGGESTION section, or null>"}
        "portrait" is a normalized top-left box tightly around that person at that frame — it becomes their avatar, so prefer a moment where they are unobstructed and facing the camera.
        """
    }

    /// People-only pass: identify everyone in the video (reusing known
    /// identities, honoring person and ignore markers), upsert the registry,
    /// and record the roster on the video with portrait boxes for avatars.
    /// No tagging happens. Misspelled registered names the model can correct
    /// from on-screen graphics are fixed in place; a filename proposal
    /// (auto-generated or misspelled current name) rides along for review.
    /// Returns the fresh roster plus that proposal.
    /// Route unclassified long recordings before committing to the visual pipeline.
    /// Shorter recordings are never classified: the prompt needs minutes of
    /// footage to tell a talk from a fight, so the user is asked instead.
    nonisolated static let minimumClassifiableDuration: Double = 300

    func classifyLongRecording(video: VideoRecord, provider: String?, model: String?,
                               log: @escaping @Sendable (String) -> Void, useLocal: Bool = false,
                               speechFraction: Double? = nil, cuts: [Double]? = nil) async throws -> VideoType? {
        try video.requirePresent()
        guard video.type == nil, video.duration >= Self.minimumClassifiableDuration else { return video.type }
        let times = (0..<5).map { (Double($0) + 0.5) * video.duration / 5 }
        let frames = await extractFrames(url: video.url, timestamps: times, log: log)
        guard !frames.isEmpty else { return nil }
        if useLocal {
            var signals: [VisionImageTagger.Signals] = []
            for frame in frames {
                if let signal = try? await VisionImageTagger.inspect(frame.jpeg) { signals.append(signal) }
            }
            // The caller passes the cached detector cut list when it has one;
            // otherwise detect here. No cut count means no rule can fire: the
            // recap rule reads a high rate.
            var cuts = cuts
            if cuts == nil { cuts = try? await FFmpeg.sceneChangeTimestamps(of: video.url) }
            if let cuts,
               let label = LongRecordingClassifier.classify(frames: signals,
                cutsPerMinute: Double(cuts.count) * 60 / video.duration, speechFraction: speechFraction) {
                AIRunCapture.current?.append(.local(technique: "vision-cut-rate"), prompt: "Long recording classification")
                log("Long recording classified by Vision and cut-rate signals")
                return VideoType(rawValue: label)
            }
        }
        log(useLocal ? "Classification signals unsure — asking the model" : "Long recording classification — asking the model")
        let response = try await ai.call(prompt: """
            Classify this \(Int(video.duration))-second recording from its sparse overview.
            Return JSON {"video_type":"fight|training|interview|podcast|recap|other"}.
            A podcast is a long conversation, usually stable talking heads in a studio,
            a single-camera interview, or two equal Zoom feeds side by side.
            Fight is a competitive bout; training is practice; recap is an edited highlights package.
            Use interview for short press or Q&A material. Do not classify a bout as a podcast.
            """, task: .analysis, frames: frames, model: model, provider: provider,
            timeout: 120, log: log)
        return (AIResponseParser.jsonObject(from: response.text)?["video_type"] as? String)
            .flatMap(VideoType.parse)
    }

    func detectPeopleOnly(video: VideoRecord, profile: BrandProfile, database: Database,
                          provider: String? = nil, model: String? = nil,
                          sampleTimes: [Double]? = nil, speakerTurns: [SpeakerTurn]? = nil,
                          speakerHoldSeconds: Double = 1.5,
                          remapSpeakers: (@MainActor @Sendable () async throws -> Void)? = nil,
                          remapIfNeeded: Bool = true,
                          log: @escaping @Sendable (String) -> Void) async throws
        -> (roster: [VideoPersonRecord], suggestedFilename: String?, suggestedNames: [String: String]) {
        try video.requirePresent()
        guard FFmpeg.isAvailable else { throw FFmpegError.toolNotFound("ffmpeg") }
        let rosterBefore = Set(try await database.fetchVideoPeople(videoID: video.id).map(\.key))
        let duration = video.duration > 0 ? video.duration : await FFmpeg.duration(of: video.url)
        let frames: [AIFrame]
        if let sampleTimes {
            frames = await extractFrames(url: video.url, timestamps: sampleTimes, log: log)
        } else {
            frames = await extractFrames(url: video.url, start: 0, end: duration,
                                         interval: nil, log: log)
        }
        guard !frames.isEmpty else {
            throw FFmpegError.commandFailed(tool: "frame extraction", exitCode: 1,
                                            stderr: "no frames could be extracted from \(video.filename)")
        }
        let currentPeople = (try? await database.fetchPeople()) ?? []
        let knownPeople = AnalysisRequestContext.current?.resolvedPeople(current: currentPeople) ?? currentPeople
        let peopleByID = Dictionary(uniqueKeysWithValues: knownPeople.map { ($0.id, $0) })
        let currentMarkers = (try? await database.personMarkers(videoID: video.id)) ?? []
        let allMarkers = AnalysisRequestContext.current?.resolvedMarkers(videoID: video.id, people: knownPeople) ?? currentMarkers
        let namedMarkers: [(marker: PersonMarker, person: PersonRecord)] = allMarkers
            .compactMap { marker in
                guard !marker.ignored else { return nil }
                return marker.personID.flatMap { peopleByID[$0] }.map { (marker, $0) }
            }
        let markerFrames: [AIFrame] = await withPortraits(url: video.url, duration: duration,
                                                          markers: namedMarkers.map(\.marker)) {
            String(format: "PERSON MARKER: %@ at %.1fs",
                   namedMarkers[$0].person.displayName, namedMarkers[$0].marker.atTime)
        }
        let ignoreMarkers = allMarkers.filter(\.ignored)
        let ignoreFrames: [AIFrame] = await withPortraits(url: video.url, duration: duration,
                                                          markers: ignoreMarkers) {
            String(format: "IGNORE MARKER at %.1fs", ignoreMarkers[$0].atTime)
        }

        log("Detecting people in \(video.filename) (\(frames.count) frames)…")
        var profilePortraits: [AIFrame] = []
        if video.type?.usesPodcastPass == true {
            for reference in try await database.podcastPortraitReferences() {
                try Task.checkCancellation()
                let images = await ThumbnailService.jpegFrames(
                    url: URL(fileURLWithPath: reference.path), at: [reference.time])
                if let image = images.first ?? nil,
                   let portrait = Self.boxPortrait(from: image, box: reference.box) {
                    profilePortraits.append(AIFrame(jpeg: portrait,
                                                   label: "KNOWN PERSON portrait: \(reference.key)"))
                }
            }
        }
        let savedTurns = video.type?.usesPodcastPass == true
            ? try await database.fetchSpeakerTurns(videoID: video.id) : []
        // Fresh separated turns are not saved until after this pass. Named saved turns
        // provide identities on reruns; voice clusters still supply evidence on the first pass.
        let turns = savedTurns.contains(where: { $0.personKey != nil }) ? savedTurns : speakerTurns ?? savedTurns
        let talkShare = VIPRules.talkShare(turns: turns)
        let transcripts = video.type?.usesPodcastPass == true
            ? try await database.fetchTranscripts(videoID: video.id) : []
        let speaking = VIPRules.speakingEvidence(turns: turns, transcripts: transcripts)
        let prompt = Self.peopleOnlyPrompt(domain: profile.effectiveDomain, duration: duration,
                                           knownPeople: knownPeople, markers: namedMarkers,
                                           ignoreCount: ignoreFrames.count,
                                           filename: video.filename, videoType: video.type, speaking: speaking)
        let response = try await callThinningFrames(prompt: prompt, task: .people,
                                                    auxiliary: profilePortraits + markerFrames + ignoreFrames,
                                                    sampled: frames,
                                                    model: model, provider: provider, log: log)
        guard let object = AIResponseParser.jsonObject(from: response.text),
              let rawPeople = object["people"] as? [[String: Any]] else {
            throw AIError.emptyResponse("people detection (unparseable JSON)")
        }

        var pixelBoxKeys: Set<String> = []
        var entries: [(key: String, descriptor: String, portraitAt: Double,
                       portraitJSON: String?, rangesJSON: String?, vip: Bool?)] = []
        var seenKeys = Set<String>()
        // Spelling fixes for known, already-named people (unnamed people are
        // named through the review flows instead).
        let knownByKey = Dictionary(uniqueKeysWithValues: knownPeople.map { ($0.key, $0) })
        var corrections: [(person: PersonRecord, name: String)] = []
        // Real names read off the graphics or the filename, by key: the
        // review sheet pre-fills new people with them.
        var suggestedNames: [String: String] = [:]
        // Pixel answers refer to the frames the model saw, which are fitted
        // inside the analysis image budget, not to the source size.
        let frameSize = PortraitBoxParsing.frameSize(width: video.width, height: video.height,
                                                     longestEdge: AnalysisImageBudget.longestEdge)
        for raw in rawPeople {
            let rawKey = (raw["key"] as? String ?? "").lowercased()
            var key = rawKey.map { $0.isLetter || $0.isNumber ? $0 : "-" }
                .reduce(into: "") { result, character in
                    if character != "-" || result.last != "-" { result.append(character) }
                }
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if key.isEmpty { key = "person-\(seenKeys.count + 1)" }
            guard !seenKeys.contains(key) else { continue }
            seenKeys.insert(key)
            let descriptor = (raw["description"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let suggested = (raw["suggested_name"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !suggested.isEmpty {
                suggestedNames[key] = suggested
            }
            if let corrected = (raw["corrected_name"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !corrected.isEmpty,
               let existing = knownByKey[key], !existing.name.isEmpty,
               corrected != existing.name,
               Self.isSpellingFix(of: existing.name, candidate: corrected) {
                corrections.append((existing, corrected))
            }
            var portraitAt = duration / 2
            var portraitJSON: String?
            if let portrait = raw["portrait"] as? [String: Any] {
                portraitAt = min(max(0, (portrait["at"] as? NSNumber)?.doubleValue ?? portraitAt),
                                 max(0, duration - 0.1))
                let parsed = PortraitBoxParsing.normalise(.init(
                    x: (portrait["x"] as? NSNumber)?.doubleValue ?? 0,
                    y: (portrait["y"] as? NSNumber)?.doubleValue ?? 0,
                    w: (portrait["w"] as? NSNumber)?.doubleValue ?? 0.3,
                    h: (portrait["h"] as? NSNumber)?.doubleValue ?? 0.6),
                    width: frameSize.width, height: frameSize.height)
                if parsed.wasPixels { pixelBoxKeys.insert(key); log("Portrait box for \(key) given in pixels; normalised") }
                portraitJSON = (try? JSONEncoder().encode(parsed.box))
                    .flatMap { String(data: $0, encoding: .utf8) }
            }
            let ranges = (raw["ranges"] as? [[String: Any]] ?? []).compactMap { range -> [String: Double]? in
                let start = max(0, ((range["start"] as? NSNumber)?.doubleValue ?? 0))
                let end = min(duration, ((range["end"] as? NSNumber)?.doubleValue ?? 0))
                return end > start ? ["start": start, "end": end] : nil
            }
            let rangesJSON = (try? JSONSerialization.data(withJSONObject: ranges))
                .flatMap { String(data: $0, encoding: .utf8) }
            // The portrait becomes the avatar: it must show the face. When
            // the model's moment does not, the nearest frame that does
            // (within the person's on-screen ranges) replaces it. A pixel box
            // is at an unknown scale, so it is snapped to the faces at the
            // model's moment first (below) and searched for only if none fit.
            if !pixelBoxKeys.contains(key), let portraitJSON,
               let box = try? JSONDecoder().decode(VideoPersonRecord.PortraitBox.self, from: Data(portraitJSON.utf8)) {
                let marker = PersonMarker(id: 0, videoID: video.id, atTime: portraitAt,
                                          x: box.x, y: box.y, width: box.w, height: box.h)
                let onScreen = ranges.compactMap { range -> ClosedRange<Double>? in
                    guard let start = range["start"], let end = range["end"], end > start else { return nil }
                    return start...end
                }
                if let found = await PortraitMoment.faceFrame(url: video.url, marker: marker, duration: duration,
                                                              ranges: onScreen), found.time != portraitAt {
                    log("Portrait for \(key): no face at \(portraitAt.timecode), using \(found.time.timecode)")
                    portraitAt = found.time
                }
            }
            if let reason = raw["vip_reason"] as? String, !reason.isEmpty {
                var metadata = portraitJSON.flatMap {
                    try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
                } ?? [:]
                metadata["vip_reason"] = reason
                portraitJSON = String(decoding: try JSONSerialization.data(withJSONObject: metadata), as: UTF8.self)
            }
            entries.append((key, descriptor, portraitAt, portraitJSON, rangesJSON, raw["vip"] as? Bool))
        }
        // Pixel answers are at the provider's unknown frame scale; the faces on
        // the frame at that moment decide where each person's portrait sits.
        if !pixelBoxKeys.isEmpty {
            // Grouped before the loop: a fallback below moves an entry's
            // portraitAt, possibly onto a later moment it must not join.
            let byMoment = Dictionary(grouping: entries.indices.filter { pixelBoxKeys.contains(entries[$0].key) },
                                      by: { entries[$0].portraitAt })
            for (moment, pending) in byMoment.sorted(by: { $0.key < $1.key }) {
                try Task.checkCancellation()
                let boxes: [(key: String, box: VideoPersonRecord.PortraitBox)] = pending.compactMap { index in
                    guard let json = entries[index].portraitJSON,
                          let box = try? JSONDecoder().decode(VideoPersonRecord.PortraitBox.self, from: Data(json.utf8)) else { return nil }
                    return (entries[index].key, box)
                }
                let faces = (try? await CenterStageService.faces(source: video.url, at: moment)) ?? []
                let snapped = PortraitBoxParsing.snapped(boxes: boxes, toFaces: faces)
                for index in pending {
                    let key = entries[index].key
                    guard let box = snapped[key], let json = entries[index].portraitJSON else {
                        log("Portrait box for \(key): no face to snap to at \(moment.timecode); keeping the model's box")
                        if let json = entries[index].portraitJSON,
                           let box = try? JSONDecoder().decode(VideoPersonRecord.PortraitBox.self, from: Data(json.utf8)) {
                            let marker = PersonMarker(id: 0, videoID: video.id, atTime: moment,
                                                      x: box.x, y: box.y, width: box.w, height: box.h)
                            let ranges = entries[index].rangesJSON
                                .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [[String: Double]] } ?? []
                            let onScreen = ranges.compactMap { range -> ClosedRange<Double>? in
                                guard let start = range["start"], let end = range["end"], end > start else { return nil }
                                return start...end
                            }
                            if let found = await PortraitMoment.faceFrame(url: video.url, marker: marker, duration: duration,
                                                                          ranges: onScreen), found.time != moment {
                                log("Portrait for \(key): no face at \(moment.timecode), using \(found.time.timecode)")
                                entries[index].portraitAt = found.time
                            }
                        }
                        continue
                    }
                    var metadata = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:]
                    metadata["x"] = box.x; metadata["y"] = box.y; metadata["w"] = box.w; metadata["h"] = box.h
                    entries[index].portraitJSON = String(decoding: try JSONSerialization.data(withJSONObject: metadata), as: UTF8.self)
                    log("Portrait box for \(key) snapped to the face seen at \(moment.timecode)")
                }
            }
        }

        for entry in entries {
            try Task.checkCancellation()
            try await database.upsertPerson(key: entry.key, descriptor: entry.descriptor)
        }
        for (person, corrected) in corrections {
            try Task.checkCancellation()
            try await database.renamePerson(id: person.id, name: corrected)
            log("Fixed spelling: \"\(person.name)\" → \"\(corrected)\"")
        }
        let idsByKey = Dictionary(uniqueKeysWithValues:
            ((try? await database.fetchPeople()) ?? []).map { ($0.key, $0.id) })
        try Task.checkCancellation()
        let fallback = VIPRules.fallback(videoType: video.type, people: entries.map {
            ($0.key, $0.descriptor, knownByKey[$0.key]?.category)
        }, talkShare: talkShare)
        if entries.contains(where: { $0.vip == nil }) {
            let keys = entries.filter { $0.vip == nil && fallback.contains($0.key) }.map(\.key).sorted()
            log("VIP (rules): \(keys.isEmpty ? "none" : keys.joined(separator: ", "))")
        }
        try await database.replaceVideoPeople(videoID: video.id, vipEntries: entries.compactMap { entry in
            let judgement = VIPRules.judgement(modelValue: entry.vip, key: entry.key, fallback: fallback)
            return idsByKey[entry.key].map {
                ($0, entry.portraitAt, entry.portraitJSON, entry.rangesJSON, judgement.vip, judgement.source)
            }
        }, provenance: response.provenance)
        log("People: \(entries.count) found in \(video.filename)")
        let roster = try await database.fetchVideoPeople(videoID: video.id)
        if remapIfNeeded, video.isPresent, let summary = try await database.speakerNamingSummaries()[video.id],
           SpeakerClusterNaming.needsRemap(namedKeys: summary.seenKeys, rosterBefore: rosterBefore,
                                            rosterAfter: Set(roster.map(\.key)), verdict: summary.verdict) {
            try Task.checkCancellation()
            log("\(video.filename): naming speakers after the People pass — "
                + (summary.verdict.isSuspicious ? summary.verdict.reason : "the roster changed."))
            if let remapSpeakers {
                try await remapSpeakers()
            } else {
                // Service-only callers have no store; use the same engine.
                try await PodcastAnalysisService.mapSpeakers(video: video, database: database,
                                                              holdSeconds: speakerHoldSeconds, log: log)
            }
        }
        let suggestedFilename = (object["suggested_filename"] as? String)
            .flatMap { Self.sanitizedFilenameSuggestion($0, currentFilename: video.filename) }
        return (roster, suggestedFilename, suggestedNames)
    }

    // MARK: - Trim suggestion

    /// Skim ~24 sparse frames across the whole video and propose the section
    /// worth analyzing — screen-recording chrome, menus, replays, and dead
    /// air trimmed off before the expensive dense pass spends tokens on them.
    func suggestTrim(video: VideoRecord, provider: String? = nil, model: String? = nil,
                     log: @escaping @Sendable (String) -> Void, useLocal: Bool = false,
                     detectors: VideoDetectors? = nil) async throws
        -> (start: Double, end: Double, reason: String, provenance: AIProvenance) {
        try video.requirePresent()
        try Task.checkCancellation()
        guard FFmpeg.isAvailable else { throw FFmpegError.toolNotFound("ffmpeg") }
        let duration = video.duration > 0 ? video.duration : await FFmpeg.duration(of: video.url)
        if useLocal && !video.filename.hasPrefix("Screen Recording") && !video.filename.hasPrefix("ScreenRecording") {
            do {
                let signals: VideoDetectors
                if let detectors { signals = detectors } else { signals = try await FFmpeg.detectors(of: video.url, duration: duration) }
                if let range = signals.contentWindow(duration: duration) {
                    log("Trim answered by ffmpeg black/freeze detection")
                    return (range.lowerBound, range.upperBound,
                            range == 0...duration ? "no static or black sections found" : "leading/trailing black or frozen sections",
                            .local(technique: "ffmpeg-blackdetect-freezedetect"))
                }
            } catch is CancellationError { throw CancellationError() } catch { }
        }
        log("Trim detection unsure or disabled — asking the model")
        let frames = await extractFrames(url: video.url, start: 0, end: duration,
                                         interval: max(2, duration / 24), log: log)
        guard !frames.isEmpty else {
            throw FFmpegError.commandFailed(tool: "frame extraction", exitCode: 1,
                                            stderr: "no frames could be extracted from \(video.filename)")
        }
        let prompt = """
        You are deciding which SECTION of a \(String(format: "%.0f", duration))s video ("\(video.filename)") is worth a detailed AI analysis. The frames below are sparse samples labeled with their timestamps.

        Find the window holding the actual content — the footage itself. EXCLUDE from the window: app/menu chrome at the start or end of a screen recording, title cards, long static shots of nothing happening, end screens, and trailing dead air. Broadcast replays inside the content still count as content.

        Return ONLY a JSON object:
        {"start": <seconds>, "end": <seconds>, "reason": "<at most 15 words on what was cut off>"}
        When the whole video is content, return the full range with reason "all content".
        """
        let response = try await ai.call(prompt: prompt, task: .trim, frames: frames,
                                         model: model, provider: provider,
                                         timeout: 180, log: log)
        guard let object = AIResponseParser.jsonObject(from: response.text),
              let rawStart = (object["start"] as? NSNumber)?.doubleValue,
              let rawEnd = (object["end"] as? NSNumber)?.doubleValue else {
            throw AIError.unusableResponse("The trim suggestion couldn't be read from the model's reply.")
        }
        let start = min(max(0, rawStart), duration)
        let end = min(max(start, rawEnd), duration)
        guard end - start >= 3 else {
            throw AIError.unusableResponse("The model proposed a window under 3 seconds — ignored.")
        }
        let reason = (object["reason"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (start, end, reason, response.provenance)
    }

    /// Portrait AIFrames for a list of markers, labeled by index.
    private func withPortraits(url: URL, duration: Double, markers: [PersonMarker],
                               label: (Int) -> String) async -> [AIFrame] {
        let timestamps = markers.map { min(max(0, $0.atTime), max(0, duration - 0.1)) }
        let jpegFrames = await ThumbnailService.jpegFrames(url: url, at: timestamps)
        return zip(markers.indices, zip(markers, jpegFrames)).compactMap { index, pair in
            guard let data = pair.1,
                  let portrait = Self.markerPortrait(from: data, marker: pair.0) else { return nil }
            return AIFrame(jpeg: portrait, label: label(index))
        }
    }

    // MARK: - Fight scoring pass

    nonisolated static func fightScorePrompt(domain: String, windowStart: Double, windowEnd: Double,
                                         roster: [VideoPersonRecord], hasReferences: Bool,
                                         corrections: [FightCorrectionRecord] = [], lessons: [String] = [],
                                         motionHints: [String] = []) -> String {
        let fighters = roster.isEmpty
            ? "  (nobody identified yet — use \"unknown\" for every event)"
            : roster.map { person in
                "  - key \"\(person.key)\": \(person.displayName) — \(person.descriptor)"
            }.joined(separator: "\n")
        let actions = FightScoring.actionPoints
            .filter { $0.action != "takedown" }
            .map { "  - \"\($0.action)\" — \($0.label)" }
            .joined(separator: "\n")
        let referenceNote = hasReferences
            ? "\nA cropped REFERENCE image of each fighter is attached first (labeled \"FIGHTER REFERENCE — <name> (key ...)\"). Study each fighter's kit — shorts color/pattern, waistband text, gloves, tattoos, hair, build — and use it to tell them apart in the action frames. Fighters move around the cage and switch sides between frames; identify them by their KIT and body, never by which side of the frame they are on.\n"
            : ""
        let motionNote = motionHints.isEmpty ? "" : """

        MOTION TRACKING: a body tracker measured the fighters' limbs at ten stills a second. It found a hand or foot moving fast toward the other fighter at these times. It cannot see contact, misses some strikes and also fires on feints, so treat each as a place to look closely, never as an event by itself:
        \(motionHints.map { "  - " + $0 }.joined(separator: "\n"))

        """
        return """
        You are scoring the FIGHT ACTION in a \(domain) video and attributing every action to the correct fighter. The footage from \(String(format: "%.1f", windowStart))s to \(String(format: "%.1f", windowEnd))s is shown as stills: four a second while the fighters are in reach, one a second while they stand apart. Each image is a sheet of consecutive stills, read left to right then top to bottom. Every still carries its timestamp in its top left corner, and the image label lists them in the same order. Read the stills as a film strip: a limb chambered in one still, extended into the opponent in the next and withdrawn in the one after is ONE strike.
        \(referenceNote)
        FIGHTERS — attribute every event to one of these keys:
        \(fighters)
        \(FightCorrections.promptNotes(for: (windowStart, windowEnd), corrections: corrections, roster: roster) ?? "")\(motionNote)

        Go through the stills in order and log EVERY scoring action as its own event. A minute of stand-up fighting normally holds 10 to 30 strikes; three or four events for a busy window means most of it was skipped. Action types:
        \(actions)

        WHAT COUNTS:
        - A strike is any punch, jab, kick, leg kick, knee or elbow that reaches the opponent's head, body or legs. A jab counts. A low kick counts. A blow that lands on the arms or guard counts. Short strikes inside a clinch count.
        - For every strike (strike, significant_strike, ground_strike, hurt, knockdown) also say what it was:
          "technique": punch, kick, knee or elbow.
          "limb": left or right, the ATTACKER'S own left or right arm or leg.
          "target": head, body or legs, where it landed on the opponent.
          "side": left or right, the half of the still the ATTACKER stands in at contact.
          Leave any of these null when the stills do not show it.
        - A takedown attempt is a level change or shot at the legs or hips, a body lock, a trip or throw from the clinch, or driving the opponent to the fence while working for the legs or a lift. A plain collar tie or over-under clinch with nobody trying to bring the other down is not one.

        ATTRIBUTION (this is the most important part — get the fighter right):
        - "fighter" is the key of the fighter who PERFORMS/LANDS the action — the one throwing the strike, completing the takedown, or attempting the submission. The OTHER fighter is the one receiving it; never credit the action to the fighter getting hit.
        - Identify the performer by their kit and body (see the references), tracing which fighter's arm/leg/hips initiate the action across the surrounding frames. Read jab/cross/kick origin, who is on top in grappling, who has back control.
        - For a "knockdown" or "hurt", the fighter is the one who LANDED the blow, not the one who fell or is hurt.
        - A "takedown" or "reversal" is credited to the fighter who completes it (ends up in control), not the one taken down.
        - When you genuinely cannot tell which of the two threw it, use "unknown" — but prefer a confident attribution using the kit references. Do not default to "unknown" out of laziness, and do not guess randomly between the two.

        ATTEMPT SEQUENCES (scoring v2):
        - Emit takedown_attempt, never takedown: at_time is entry, end_time is resolution or last observed frame,
          target_key is the OTHER fighter, outcome is completed, defended, or unresolved. Never report an attempt as an instant.
        - completed requires the opponent's hips/back on the mat with the attacker on top or in dominant control.
          A later reversal or escape does not undo completion. defended ends on the feet and free.
          unresolved means the window ends mid-attempt or the resolution is not visible. A continuing chain is ONE attempt.
        - Examples: sprawled single leg = defended; completed double leg then scramble up = completed plus a separate
          reversal if the opponent gains control; window ends in a fence clinch = unresolved.
        - submission_attempt: at_time is committed entry/locked hold, end_time is resolution or last observed frame,
          target_key, outcome, and detail from: rear-naked choke, guillotine, arm triangle, triangle, D'Arce/anaconda,
          armbar, kimura, americana, heel hook, kneebar, ankle lock, other choke, other lock, unknown.
        - Submission completed requires a tap, unconscious defender or referee stoppage during the hold and ends the fight.
          defended means escape, release or loss of the hold; unresolved means resolution is not visible.
          A hold transition is ONE attempt with the final hold in detail. A release and fresh entry more than 3 s later is new.
        - Examples: guillotine released on a standing pass = defended; rear-naked choke with a tap = completed;
          mounted triangle into armbar at window end = ONE unresolved attempt, detail armbar.
        - significant_strike, hurt and knockdown REPLACE strike for the same physical blow; never log both.

        \(FightCorrections.lessonsBlock(lessons))
        OTHER RULES:
        - Only log actions you can SEE in the stills, but do not hold back: every blow of a combination is its own event with its own at_time, and both fighters' blows in an exchange are logged. The same blow visible in two or three consecutive stills is ONE event, at the still where it connects.
        - A strike that clearly misses or falls short is not logged. When contact is likely but hidden by a body or the camera angle, log it as "strike".
        - Skip officials, coaches, and crowd shots. Skip broadcast replays of an action you already logged.
        - "at_time" is the timestamp stamped on the still where the action connects or begins, within the window above.
        - An empty list is a valid answer for a lull with no scoring action.
        - When a round card or clock identifies the round, include round_ranges with round, start_time and end_time
          for the observed source-time span of that round. Do not guess unseen boundaries or extrapolate beyond this window.

        Return ONLY a JSON object, no markdown fences:
        {"events": [{"at_time": <seconds>, "fighter": "<key>", "action": "<action>", "end_time": <seconds or null>, "target_key": "<other key>", "outcome": "<completed|defended|unresolved or null>", "detail": "<hold or null>", "technique": "<punch|kick|knee|elbow or null>", "limb": "<left|right or null>", "target": "<head|body|legs or null>", "side": "<left|right or null>"}], "round_ranges": [{"round": <number>, "start_time": <seconds>, "end_time": <seconds>}]}
        """
    }

    /// Dedicated fight-scoring pass: four stills a second over the fight
    /// scenes only (`FightSampling`), the model logs point events per fighter, code
    /// assigns the weights and replaces the video's event list. The pace
    /// graph and per-fighter score lines render from these events. Returns
    /// the number of events saved.
    func scoreFightAction(video: VideoRecord, profile: BrandProfile,
                          database: Database, provider: String? = nil, model: String? = nil, runKey: String? = nil,
                          retryScope: FightCorrections.RetryScope? = nil,
                          log: @escaping @Sendable (String) -> Void) async throws -> Int {
        try await FightWorkCoordinator.shared.withClaim(key: .init(database: database, videoID: video.id)) {
            try await self.scoreFightActionClaimed(video: video, profile: profile, database: database,
                provider: provider, model: model, runKey: runKey, retryScope: retryScope, log: log)
        }
    }

    /// The claim includes end-of-pass marking; it must not claim a second time.
    private func scoreFightActionClaimed(video: VideoRecord, profile: BrandProfile,
                                         database: Database, provider: String?, model: String?, runKey: String?,
                                         retryScope: FightCorrections.RetryScope?,
                                         log: @escaping @Sendable (String) -> Void) async throws -> Int {
        let scenes: [SceneRecord]
        if let runKey { scenes = try await database.fetchScenes(videoID: video.id, runKey: runKey) }
        else { scenes = try await database.fetchScenes(videoID: video.id, scope: .active) }
        // Only footage typed fight/recap gets the pass — anything else
        // (including untyped) shouldn't burn a dense AI pass, and the UI
        // only shows the graph for fight footage. Read the row fresh: the
        // caller's record predates this run's inference. Checked before the
        // pass row exists: a skipped video gets no receipt, so a later
        // change to Fight reads "Not scored", not a stale cancellation.
        let storedType = ((try? await database.video(id: video.id)) ?? nil)?.type
        let currentType = AnalysisRequestContext.current?.videoType.flatMap(VideoType.init(rawValue:)) ?? storedType
        guard currentType?.supportsFightFeatures == true else {
            log("\(video.filename): \(currentType?.label ?? "untyped") video — skipping the fight scoring pass (set the Type to Fight to score it)")
            if retryScope != nil { throw AIError.notConfigured("Set the video type to Fight before retrying scoring.") }
            return 0
        }
        let pass = try await database.startAnalysisPass(videoID: video.id, pass: .fightScore,
                                                         version: AnalysisPipeline.fightScorePass, runKey: runKey)
        // Set once the receipt carries its final note, which the catch keeps.
        var passFinished = false
        do {
            let generation = try await database.fightEventGeneration(videoID: video.id)
            let corrections = retryScope == nil ? [] : try await database.fetchFightCorrections(videoID: video.id)
            let lessons = FightCorrections.enabledLessons(try await database.fetchFightScoringLessons())
            try video.requirePresent()
            guard FFmpeg.isAvailable else { throw FFmpegError.toolNotFound("ffmpeg") }
            let fightTags = SmartSampling.actionTags
            let targets = scenes
                .filter { $0.videoID == video.id && $0.tags.contains(where: fightTags.contains) }
                .sorted { $0.startTime < $1.startTime }
            let ranges = FightSampling.scoredRanges(actionRanges: targets.map { ($0.startTime, $0.endTime) },
                                                    type: currentType, duration: video.duration)
            guard !ranges.isEmpty else {
                if retryScope != nil { throw AIError.notConfigured("No fight-action footage is available to retry.") }
                try Task.checkCancellation()
                guard try await database.replaceFightEventRecords(videoID: video.id, events: [], expectedGeneration: generation) else {
                    throw CancellationError()
                }
                try await database.finishAnalysisPass(pass, status: .completed,
                                                     note: FightSampling.coverageNote("No fight-action scenes", ranges: []))
                return 0
            }
            // Cut into scoring windows that keep each call inside the image budget.
            let windows = FightSampling.windows(ranges)
            // The video's roster carries the portrait boxes needed for the
            // visual attribution references.
            let roster = (try? await database.fetchVideoPeople(videoID: video.id)) ?? []
            let validKeys = Set(roster.map(\.key))
            // Resolve either the key or the fighter's display name (the model
            // sometimes answers with the name) to a canonical key.
            var keyByName: [String: String] = [:]
            for person in roster where !person.name.isEmpty {
                keyByName[person.name.lowercased()] = person.key
            }
            // One cropped reference image per fighter, so the model can tell
            // them apart by kit/build instead of guessing from a text descriptor.
            let referenceFrames = await fighterReferenceFrames(url: video.url, roster: roster)
            if roster.isEmpty {
                log("\(video.filename): no identified fighters — scoring action but leaving it unattributed. Detect and name the fighters (People) for per-fighter momentum.")
            } else {
                log("Attributing action to \(roster.count) fighter(s): \(roster.map(\.displayName).joined(separator: ", "))"
                    + (referenceFrames.count == roster.count ? " (with visual references)"
                       : " (\(referenceFrames.count) visual reference(s))"))
            }

            // The fighter tracker's strike candidates, when the fighter model
            // is on (docs/Fighter-Tracking-Plan.md, phase 4).
            let tracking = FighterPose.active == .fighterModel ? FightTrackingContext(
                fighters: (try? await FighterTracking.roster(database: database, videoID: video.id)) ?? [],
                fixes: (try? await database.fetchFighterBindings(videoID: video.id).map(\.fix)) ?? [],
                aspect: video.width > 0 && video.height > 0 ? CGFloat(video.width) / CGFloat(video.height) : 16.0 / 9) : nil
            let url = video.url, videoID = video.id, filename = video.filename
            let domain = profile.effectiveDomain
            let windowCount = windows.count
            var scored = try await BoundedConcurrency.map(windows, limit: FightSampling.concurrency) { index, window in
                try Task.checkCancellation()
                return try await self.scoreFightWindow(
                    url: url, videoID: videoID, window: window, position: "\(index + 1)/\(windowCount)",
                    domain: domain, roster: roster, referenceFrames: referenceFrames,
                    validKeys: validKeys, keyByName: keyByName, model: model, provider: provider,
                    corrections: corrections, lessons: lessons, tracking: tracking, log: log)
            }
            // A window that timed out or came back unreadable gets one more
            // try, alone, once the others are done. Not when every window
            // failed: that is the provider, not the window.
            let failed = scored.indices.filter { scored[$0].status == .failed }
            if failed.count < windows.count {
                for index in failed {
                    try Task.checkCancellation()
                    log("Scoring window \(index + 1)/\(windowCount) again…")
                    scored[index] = try await scoreFightWindow(
                        url: url, videoID: videoID, window: windows[index], position: "\(index + 1)/\(windowCount)",
                        domain: domain, roster: roster, referenceFrames: referenceFrames,
                        validKeys: validKeys, keyByName: keyByName, model: model, provider: provider,
                        corrections: corrections, lessons: lessons, tracking: tracking, log: log)
                }
            }
            var events: [FightEventRecord] = []
            var roundRanges: [FightRoundRange] = []
            var failedWindows = 0
            var emptyWindows = 0
            // Windows that produced nothing usable keep the events saved before.
            var unscored: [FightSampling.Range] = []
            var successful: [(range: FightSampling.Range, events: [FightEventRecord])] = []
            // The model that answered the (last) scoring window — stamped on
            // every event row.
            var scoringProvenance: AIProvenance?
            var sparseSeconds = 0.0
            for (window, result) in zip(windows, scored) {
                switch result.status {
                case .scored:
                    successful.append((window, result.events))
                    roundRanges += result.rounds
                    scoringProvenance = result.provenance ?? scoringProvenance
                    sparseSeconds += result.sparseSeconds
                case .failed:
                    failedWindows += 1
                    unscored.append(window)
                case .noFrames:
                    emptyWindows += 1
                    unscored.append(window)
                }
            }
            if sparseSeconds >= 1 {
                log(String(format: "%@: fighters out of reach for %.0f s — sampled once a second there", filename, sparseSeconds))
            }
            events = StrikeStatsSummary.attemptSequences(StrikeStatsSummary.takedownContinuations(successful))
                .sorted { $0.time < $1.time }
            for index in events.indices {
                events[index].provider = scoringProvenance?.provider
                events[index].model = scoringProvenance?.model
            }
            try Task.checkCancellation()
            let summary = (retryScope == nil ? "" : "Whole-fight retry: ") + "\(windows.count) window(s), \(events.count) event(s)"
                + (failedWindows > 0 ? ", \(failedWindows) failed" : "")
                + (emptyWindows > 0 ? ", \(emptyWindows) without frames" : "")
            // Every window failing is a failed pass, not a completed pass with
            // no action: the saved events stay as they were.
            if failedWindows + emptyWindows >= windows.count {
                try await database.finishAnalysisPass(pass, status: .failed, note: summary)
                passFinished = true
                log("\(video.filename): fight scoring failed in every window — the earlier events are kept")
                // Thrown for every caller: a standalone Re-score must not end
                // as a silent success. Multi-stage callers catch and log it.
                throw AIError.notConfigured(retryScope != nil
                    ? "Retry failed in every window; the earlier actions were kept."
                    : "Fight scoring failed in every window; the earlier actions were kept.")
            }
            if !unscored.isEmpty {
                let earlier = FightSampling.retainedEvents(try await database.fetchFightEvents(videoID: video.id),
                                                           unscored: unscored)
                events = (events + earlier).sorted { $0.time < $1.time }
            }
            guard let saved = try await database.replaceFightEventRecordsReturningGeneration(videoID: video.id, events: events,
                                                              expectedGeneration: generation,
                                                              roundRanges: StrikeStatsScope.merged(roundRanges),
                                                              kept: unscored) else {
                throw CancellationError()
            }
            // Replacement reapplies the local reviews. Mark and report those
            // saved actions, including changed attribution, technique and time.
            events = try await database.fetchFightEvents(videoID: video.id)
            try await database.finishAnalysisPass(pass, status: unscored.isEmpty ? .completed : .failed,
                note: FightSampling.coverageNote(summary, ranges: successful.map(\.range)))
            passFinished = true
            // Save where each strike's limb and impact are, for the player
            // and for reels. Losing this never fails the scoring pass.
            // The events and the pass result are committed from here on:
            // stopping now only leaves some strikes unmarked (they are marked
            // the first time they are played), and never undoes the scoring.
            do {
                let highlights = await StrikeHighlightFinder.records(url: video.url, videoID: video.id,
                                                                     events: events, duration: video.duration)
                if (try? await database.saveStrikeHighlights(videoID: video.id, highlights, generation: saved,
                                                             replacing: true, expectedEvents: events)) == true, !highlights.isEmpty {
                    log("\(video.filename): limb and impact marked on \(highlights.count { $0.track != nil }) of \(highlights.count) strike(s)"
                        + (Task.isCancelled ? " before stopping" : ""))
                }
            }
            let attributed = events.count { !$0.fighterKey.isEmpty }
            let share = events.isEmpty ? 0 : Int(Double(attributed) / Double(events.count) * 100)
            log("\(video.filename): fight action scored — \(events.count) event(s), "
                + "\(attributed) attributed to a fighter (\(share)%)")
            if !events.isEmpty, share < 60, !roster.isEmpty {
                log("Low attribution rate — the fighters may look too similar at this sampling; naming them and adding clearer person markers helps.")
            }
            return events.count
        } catch {
            if !passFinished {
                try? await database.finishAnalysisPass(pass, status: error is CancellationError ? .cancelled : .failed,
                                                       note: error.localizedDescription)
            }
            throw error
        }
    }

    /// What one scoring window produced.
    private struct FightWindowScore: Sendable {
        enum Status: Sendable { case scored, failed, noFrames }
        var status: Status
        var events: [FightEventRecord] = []
        var rounds: [FightRoundRange] = []
        var provenance: AIProvenance?
        var sparseSeconds = 0.0
    }

    /// What the fighter tracker needs to find strike candidates in a window.
    nonisolated struct FightTrackingContext: Sendable {
        var fighters: [FighterTracks.Fighter]
        var fixes: [FighterTracks.Fix]
        var aspect: CGFloat
    }

    /// Score one window: read the fighters' distance, sample it, ask the
    /// model. Only cancellation throws; any other failure is a `.failed`
    /// window so the remaining windows still run.
    private func scoreFightWindow(url: URL, videoID: Int64, window: FightSampling.Range, position: String,
                                  domain: String, roster: [VideoPersonRecord], referenceFrames: [AIFrame],
                                  validKeys: Set<String>, keyByName: [String: String],
                                  model: String?, provider: String?,
                                  corrections: [FightCorrectionRecord], lessons: [String],
                                  tracking: FightTrackingContext? = nil,
                                  log: @escaping @Sendable (String) -> Void) async throws -> FightWindowScore {
        let probes = try await FightFrameSheets.probes(url: url, window: window)
        let far = FightSampling.farRanges(probes: probes.readings,
                                          minimumRun: probes.tracked ? FightSampling.trackedFarRun : FightSampling.minFarRun)
        let sheets = FightSampling.sheets(FightSampling.timestamps(window: window, far: far))
        let extraction = await FightFrameSheets.frames(url: url, sheets: sheets, cached: probes.stills)
        try Task.checkCancellation()
        guard extraction.isComplete else {
            log("Scoring window \(position) has incomplete frames — keeping its earlier events")
            ErrorLog.record("Fight scoring window \(position)", "Incomplete frames; the earlier events were kept.")
            return FightWindowScore(status: .failed)
        }
        let frames = extraction.frames
        log(String(format: "Scoring fight action %@ [%.1fs–%.1fs]: %d stills on %d sheets…",
                   position, window.start, window.end, sheets.reduce(0) { $0 + $1.count }, frames.count))
        var hints: [String] = []
        if let tracking {
            hints = await StrikeCandidates.hints(url: url, range: window.start...max(window.start, window.end),
                                                 fighters: tracking.fighters, fixes: tracking.fixes, aspect: tracking.aspect)
            try Task.checkCancellation()
            if !hints.isEmpty { log("Window \(position): \(hints.count) strike candidate(s) from fighter tracking") }
        }
        let prompt = Self.fightScorePrompt(domain: domain, windowStart: window.start, windowEnd: window.end,
                                           roster: roster, hasReferences: !referenceFrames.isEmpty,
                                           corrections: corrections, lessons: lessons, motionHints: hints)
        do {
            let response = try await callThinningFrames(prompt: prompt, auxiliary: referenceFrames,
                                                        sampled: frames, model: model, provider: provider, log: log)
            guard let object = AIResponseParser.jsonObject(from: response.text),
                  let raw = object["events"] as? [[String: Any]] else {
                log("Scoring window \(position) returned no usable events JSON — continuing")
                ErrorLog.record("Fight scoring window \(position)", "No usable events JSON.")
                return FightWindowScore(status: .failed)
            }
            let parsed = raw.compactMap {
                FightAttemptParser.parse($0, videoID: videoID, start: window.start, end: window.end,
                                         validKeys: validKeys, keyByName: keyByName)
            }
            if parsed.count < raw.count {
                log("Skipped \(raw.count - parsed.count) malformed event(s) in window \(position)")
            }
            return FightWindowScore(
                status: .scored, events: parsed,
                rounds: StrikeStatsScope.parseRanges(object["round_ranges"], start: window.start, end: window.end),
                provenance: response.provenance,
                sparseSeconds: FightSampling.sparseSeconds(window: window, far: far))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log("Fight scoring window \(position) failed (\(error)) — continuing")
            ErrorLog.record("Fight scoring window \(position)", error.localizedDescription)
            return FightWindowScore(status: .failed)
        }
    }

    /// One cropped reference image per identified fighter (from their stored
    /// portrait box), attached to every scoring call so the model attributes
    /// action by kit/build rather than a text description alone.
    private func fighterReferenceFrames(url: URL,
                                        roster: [VideoPersonRecord]) async -> [AIFrame] {
        let references = roster.compactMap { person in
            person.portraitBox.map { (person: person, box: $0) }
        }
        let jpegFrames = await ThumbnailService.jpegFrames(
            url: url, at: references.map { max(0, $0.person.portraitAt) })
        return zip(references, jpegFrames).compactMap { reference, jpeg in
            guard let jpeg,
                  let crop = Self.boxPortrait(from: jpeg, box: reference.box) else { return nil }
            return AIFrame(jpeg: crop,
                           label: "FIGHTER REFERENCE — \(reference.person.displayName) (key \"\(reference.person.key)\")")
        }
    }

    // MARK: - Taste rubric distillation

    private static func tasteRubricPrompt(domain: String, label: String,
                                          existingRubric: String,
                                          categories: [TasteCategory],
                                          performance: String) -> String {
        let existing = existingRubric.trimmingCharacters(in: .whitespacesAndNewlines)
        let categoryList = categories.isEmpty ? "None yet — this reel founds the first category." :
            categories.map { category in
                "- key \"\(category.key)\" (\(category.label)), studied \(category.studiedCount) reel(s):\n"
                    + (category.rubric.isEmpty ? "  (no rubric yet)" :
                        category.rubric.split(separator: "\n").map { "  \($0)" }.joined(separator: "\n"))
            }.joined(separator: "\n")
        return """
        You are studying a reference reel ("\(label)")\(domain.isEmpty ? "" : " from the \(domain) domain"). The user hand-picked it because its moments are exactly what they want detected in their own raw footage.
        \(performance.isEmpty ? "" : "\nPERFORMANCE: \(performance) — weight the patterns of well-performing reels more heavily.\n")
        FIRST, classify this reel into a VIDEO TYPE category. Existing categories with their current rubrics:
        \(categoryList)

        STRONGLY prefer an existing category — create a new one ONLY when this reel is clearly a different kind of video (e.g. an interview when only fight-highlight exists). A new category needs a kebab-case key and a short Title Case label.

        THEN, from the frames, work out what makes this reel's kept moments worth keeping — the visible action, framing, intensity, reactions, and pacing that distinguish its shots. Return the UPDATED rubric FOR THE CHOSEN CATEGORY (merge with that category's current rubric above).
        \(existing.isEmpty ? "" : "\nThe user's general rubric (context only — do not return it):\n\(existing)\n")
        Rules for the rubric:
        - 5–12 bullet lines starting with "- ", each concrete and visually checkable in raw footage (e.g. "- a strike visibly landing with the opponent reacting", never "- exciting moments")
        - Merge with the chosen category's current rubric: keep rules this reel still supports, sharpen wording, add what it newly teaches, and only drop an existing rule when this reel contradicts it
        - Describe what to LOOK FOR in unedited footage — ignore the reel's editing, captions, emojis, music, and graphics

        Also pick up to 4 of the attached frames that best EXEMPLIFY the rubric — the clearest "this is a keeper moment" images (skip title cards, transitions, and graphics-heavy frames).

        Return ONLY a JSON object, no markdown fences, of the form:
        {"category": "<existing key, or a new kebab-case key>", "category_label": "<short Title Case label>", "rubric": "<the bullet lines joined by newlines>", "exemplar_frames": [<the chosen frames' timestamps in seconds, from their labels>]}
        """
    }

    /// Study one exemplar reel and merge what it teaches into the profile's
    /// taste rubric — the editable "what a keeper moment looks like" rules
    /// that ride into every analysis and wizard plan. Returns the updated
    /// rubric text plus the frames the model picked as the clearest visual
    /// examples of it (few-shot images for future analysis calls).
    func distillTasteRubric(video url: URL, label: String, existingRubric: String,
                            categories: [TasteCategory] = [],
                            performance: String = "",
                            domain: String,
                            provider: String? = nil, model: String? = nil,
                            log: @escaping @Sendable (String) -> Void) async throws
        -> (categoryKey: String, categoryLabel: String, rubric: String,
            exemplarFrames: [(time: Double, jpeg: Data)]) {
        guard FFmpeg.isAvailable else { throw FFmpegError.toolNotFound("ffmpeg") }
        let duration = await FFmpeg.duration(of: url)
        guard duration > 0 else {
            throw FFmpegError.commandFailed(tool: "ffprobe", exitCode: 1,
                                            stderr: "could not read the exemplar's duration")
        }
        // Dense enough to catch every cut of a short reel, capped for cost.
        let timestamps = Self.frameTimestamps(duration: duration,
                                              interval: max(0.5, duration / 40))
        let frames = await extractFrames(url: url, timestamps: timestamps, log: log)
        guard !frames.isEmpty else {
            throw FFmpegError.commandFailed(tool: "frame extraction", exitCode: 1,
                                            stderr: "no frames could be extracted from the exemplar")
        }
        log("Studying \(label) (\(frames.count) frames)…")
        let prompt = Self.tasteRubricPrompt(domain: domain, label: label,
                                            existingRubric: existingRubric,
                                            categories: categories,
                                            performance: performance)
        let response = try await callThinningFrames(prompt: prompt, auxiliary: [], sampled: frames,
                                                    model: model, provider: provider, log: log)

        var rubric = ""
        var pickedTimes: [Double] = []
        var categoryKey = "general"
        var categoryLabel = "General"
        if let object = AIResponseParser.jsonObject(from: response.text) {
            rubric = (object["rubric"] as? String ?? "")
            pickedTimes = (object["exemplar_frames"] as? [Any] ?? [])
                .compactMap { ($0 as? NSNumber)?.doubleValue }
            if let raw = (object["category"] as? String)?.lowercased() {
                let key = raw.map { $0.isLetter || $0.isNumber ? $0 : "-" }
                    .reduce(into: "") { result, character in
                        if character != "-" || result.last != "-" { result.append(character) }
                    }
                    .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                if !key.isEmpty { categoryKey = key }
            }
            // A near-match to an existing key snaps onto it — the model
            // occasionally pluralizes or re-words its own category names.
            if let existing = categories.first(where: {
                $0.key == categoryKey || $0.key.hasPrefix(categoryKey) || categoryKey.hasPrefix($0.key)
            }) {
                categoryKey = existing.key
                categoryLabel = existing.label
            } else if let label = (object["category_label"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                categoryLabel = label
            } else {
                categoryLabel = categoryKey.split(separator: "-")
                    .map { $0.capitalized }.joined(separator: " ")
            }
        }
        if rubric.isEmpty {
            // Older-style plain-text answer: the whole response is the rubric.
            rubric = response.text.replacingOccurrences(of: "```", with: "")
        }
        rubric = rubric.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rubric.isEmpty else { throw AIError.emptyResponse("taste rubric") }
        log("Classified as \(categoryLabel) (\(categoryKey))")

        // Resolve each picked timestamp back to the nearest extracted frame
        // (the labels are "%.1fs", so parse them for the match).
        var exemplarFrames: [(time: Double, jpeg: Data)] = []
        let labeled: [(time: Double, jpeg: Data)] = frames.compactMap { frame in
            Double(frame.label.dropLast()).map { ($0, frame.jpeg) }
        }
        for picked in pickedTimes.prefix(4) {
            guard let nearest = labeled.min(by: { abs($0.time - picked) < abs($1.time - picked) }),
                  abs(nearest.time - picked) < 3,
                  !exemplarFrames.contains(where: { $0.time == nearest.time }) else { continue }
            exemplarFrames.append(nearest)
        }
        return (categoryKey, categoryLabel, rubric, exemplarFrames)
    }

    // MARK: - Analysis

    /// Full visual analysis of one video. If the video was analyzed before
    /// and only new tags were added to the schema, runs the cheaper
    /// incremental pass instead. Returns the id of the analyze batch the
    /// results were stored under (nil when the pass was skipped) plus the
    /// people first detected in this pass, for the end-of-run review sheet,
    /// and a proposed replacement filename when the current one looks
    /// auto-generated (nil otherwise).
    @discardableResult
    func analyzeVisual(video: VideoRecord,
                       profile: BrandProfile,
                       database: Database,
                       runName: String,
                       provider: String? = nil,
                       model: String? = nil,
                       instructions: String = "",
                       notes: [VideoNote] = [],
                       knownPeople: [PersonRecord] = [],
                       personMarkers: [PersonMarker] = [],
                       detectPeople: Bool = true,
                       autoZoomUnframed: Bool = false,
                       breakdownTags: [String] = [],
                       centerStagePaths: Bool = false,
                       centerStageCamera: String = "balanced",
                       trimRange: (start: Double, end: Double)? = nil,
                       sampleInterval: Double? = nil,
                       smartSampling: Bool = false,
                       cuts: [Double]? = nil,
                       force: Bool = false,
                       checkpointing: AnalysisCheckpointing? = nil,
                       log: @escaping @Sendable (String) -> Void,
                       progress: @escaping @Sendable (Double, String) -> Void) async throws
        -> (runID: Int64?, newPeople: [DetectedNewPerson], suggestedFilename: String?) {
        try video.requirePresent()
        return try await AIRunCapture.context.withValue(AIRunCapture.current ?? AIRunCapture()) {
        // Where an interrupted run got to: the whole-video answer and every
        // finished window are reused, and each new piece is written as it
        // lands so the next resume starts from here.
        let saveCheckpoint: @Sendable (AnalysisCheckpoint.VisualState) async -> Void = checkpointing?.save ?? { @Sendable _ in }
        let recorder = AnalysisCheckpointRecorder(state: checkpointing?.resume ?? AnalysisCheckpoint.VisualState(),
                                                  save: saveCheckpoint)
        let resumedWide = await recorder.state.wide
        guard FFmpeg.isAvailable else { throw FFmpegError.toolNotFound("ffmpeg") }
        let tags = profile.effectiveTags
        var allTags = Set(tags.values.flatMap { $0 })
        // The taste system adds synthetic highlight tags for matching
        // moments — generic plus one per learned video type.
        if !profile.tasteRubric.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            allTags.insert("highlight")
        }
        for category in profile.tasteCategories
        where !category.rubric.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            allTags.insert("highlight")
            allTags.insert("highlight:\(category.key)")
        }
        let domain = profile.effectiveDomain
        let duration = video.duration > 0 ? video.duration : await FFmpeg.duration(of: video.url)

        // One-shot trim: frames are sampled, the model is instructed, and
        // every returned range is clamped inside this window only.
        let window: (start: Double, end: Double)? = trimRange.flatMap { range in
            let start = max(0, range.start)
            let end = min(duration, range.end)
            return end > start ? (start, end) : nil
        }
        let clampStart = window?.start ?? 0
        let clampEnd = window?.end ?? duration
        var instructions = instructions
        if let window {
            let windowLine = String(
                format: "ANALYZE ONLY the section from %.1fs to %.1fs — frames are sampled only there. Every time range you return must fall inside this window; ignore the rest of the video entirely.",
                window.start, window.end)
            instructions = instructions.isEmpty ? windowLine : windowLine + "\n" + instructions
            log(String(format: "%@: analyzing only %.1fs–%.1fs",
                       video.filename, window.start, window.end))
        }

        let alreadyAnalyzed = try await database.analyzedTags(videoID: video.id)
        let newTags = allTags.subtracting(alreadyAnalyzed)
        // A forced re-run always does the full pass, ignoring what was
        // analyzed before (the caller decides whether old scenes survive).
        let isIncremental = !force && video.visualAnalyzedAt != nil && !alreadyAnalyzed.isEmpty
        if !force && isIncremental && newTags.isEmpty {
            log("\(video.filename): all tags already analyzed — skipping")
            return (nil, [], nil)
        }

        // Video-native input: when Gemini is the resolved provider and the
        // whole file is a reasonable upload, it watches the actual video —
        // motion, impacts, and audio — instead of sampled stills. Trimmed
        // runs stay frames-only so timestamps remain unambiguous, and any
        // fallback provider gets a lazily extracted still grid.
        var nativeVideo: URL?
        let resolved = await ai.resolveProviderModel(task: "analysis",
                                                     provider: provider, model: model)
        if resolved.provider == "gemini", window == nil {
            let size = ((try? FileManager.default.attributesOfItem(atPath: video.url.path))?[.size]
                as? NSNumber)?.int64Value ?? .max
            if size <= 300 * 1024 * 1024 {
                nativeVideo = video.url
                log("Attaching the video natively — Gemini reads motion and audio directly")
            }
        }

        let frameSource = AnalysisFrameSource {
            log("Extracting frames from \(video.filename)...")
            let frames = await self.extractFrames(url: video.url, start: clampStart, end: clampEnd,
                                                   interval: sampleInterval, log: log)
            try Task.checkCancellation()
            guard !frames.isEmpty else {
                // Every decoder path came back empty. Say why the source was
                // unreadable: a Drive-backed file can be mid-transfer or leased
                // out for offload, which the frame APIs only report as "no frame".
                let reason = await Self.unreadableSourceReason(video.url)
                throw FFmpegError.commandFailed(tool: "frame extraction", exitCode: 1,
                                                stderr: "no frames could be extracted from \(video.filename) (\(reason))")
            }
            return frames
        }
        progress(0.05, nativeVideo == nil ? "extracting frames" : "preparing video references")
        let frames: [AIFrame]
        if nativeVideo == nil, resumedWide == nil {
            frames = try await frameSource.frames()
        } else {
            frames = []
        }

        // Each note also sends the exact frame the user paused on when
        // writing it — the sampled grid can miss that moment, and deictic
        // notes ("this guy") are unresolvable without it.
        var referenceFrames: [AIFrame] = []
        if !notes.isEmpty {
            let timestamps = notes.map { min(max(0, $0.atTime), max(0, duration - 0.1)) }
            let jpegFrames = await ThumbnailService.jpegFrames(
                url: video.url, at: timestamps, maxDimension: CGFloat(AnalysisImageBudget.longestEdge))
            referenceFrames = zip(notes, jpegFrames).compactMap { note, jpeg in
                jpeg.map { AIFrame(jpeg: $0, label: String(format: "REFERENCE for note at %.1fs", note.atTime)) }
            }
            if !referenceFrames.isEmpty {
                log("Attached \(referenceFrames.count) reference frame(s) for the video notes")
            }
        }

        // User-drawn identity boxes become ground-truth portraits: each
        // marker's crop shows exactly who the user says it is, so the model
        // stops guessing at people recognition.
        let peopleByID = Dictionary(uniqueKeysWithValues: knownPeople.map { ($0.id, $0) })
        let ignoreMarkers = personMarkers.filter(\.ignored)
        let namedMarkers: [(marker: PersonMarker, person: PersonRecord)] = detectPeople
            ? personMarkers.compactMap { marker in
                guard !marker.ignored else { return nil }
                return marker.personID.flatMap { peopleByID[$0] }.map { (marker, $0) }
            }
            : []
        // Ignore markers: the boxed people must be excluded everywhere. The
        // AI sees their portraits so it never registers or tags them; the
        // same crops feed Center Stage as negative references.
        var ignoreFrames: [AIFrame] = []
        if !ignoreMarkers.isEmpty {
            let timestamps = ignoreMarkers.map { min(max(0, $0.atTime), max(0, duration - 0.1)) }
            let jpegFrames = await ThumbnailService.jpegFrames(url: video.url, at: timestamps)
            ignoreFrames = zip(ignoreMarkers, jpegFrames).compactMap { marker, jpeg in
                guard let jpeg,
                      let portrait = Self.markerPortrait(from: jpeg, marker: marker) else { return nil }
                return AIFrame(jpeg: portrait,
                               label: String(format: "IGNORE MARKER at %.1fs", marker.atTime))
            }
            if !ignoreFrames.isEmpty {
                log("Attached \(ignoreFrames.count) ignore marker(s) — these people are excluded")
            }
        }

        // Few-shot taste examples: frames from the user's exemplar reels —
        // the general library plus a couple per learned video type.
        var tasteFrames: [AIFrame] = []
        let hasTaste = !profile.tasteRubric.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || profile.tasteCategories.contains {
                !$0.rubric.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        if hasTaste {
            var entries: [(path: String, label: String)] = profile.tasteExemplarFrames
                .prefix(4).map { ($0, "TASTE EXAMPLE") }
            for category in profile.tasteCategories {
                entries += category.exemplarFrames.suffix(2)
                    .map { ($0, "TASTE EXAMPLE (\(category.label))") }
            }
            for (index, entry) in entries.prefix(8).enumerated() {
                let url = URL(fileURLWithPath: (entry.path as NSString).expandingTildeInPath)
                if let data = try? Data(contentsOf: url) {
                    tasteFrames.append(AIFrame(jpeg: data,
                                               label: "\(entry.label) \(index + 1) — a keeper moment"))
                }
            }
            if !tasteFrames.isEmpty {
                log("Attached \(tasteFrames.count) taste example frame(s)")
            }
        }

        var markerFrames: [AIFrame] = []
        if !namedMarkers.isEmpty {
            let timestamps = namedMarkers.map { min(max(0, $0.marker.atTime), max(0, duration - 0.1)) }
            let jpegFrames = await ThumbnailService.jpegFrames(url: video.url, at: timestamps)
            markerFrames = zip(namedMarkers, jpegFrames).compactMap { entry, jpeg in
                guard let jpeg,
                      let portrait = Self.markerPortrait(from: jpeg, marker: entry.marker) else { return nil }
                return AIFrame(jpeg: portrait,
                               label: String(format: "PERSON MARKER: %@ at %.1fs",
                                             entry.person.displayName, entry.marker.atTime))
            }
            if !markerFrames.isEmpty {
                log("Attached \(markerFrames.count) person marker portrait(s): "
                    + namedMarkers.map(\.person.displayName).joined(separator: ", "))
            }
        }

        let prompt: String
        let tagsToRecord: [String]
        if isIncremental {
            prompt = Self.incrementalPrompt(domain: domain, duration: duration, newTags: Array(newTags),
                                            instructions: instructions, notes: notes,
                                            notesHaveReferenceFrames: !referenceFrames.isEmpty)
            tagsToRecord = Array(newTags)
            progress(0.25, "tagging \(newTags.count) new tags")
            if resumedWide == nil {
                log(nativeVideo == nil ? "Extracted \(frames.count) frames, checking \(newTags.count) new tags..."
                    : "Checking \(newTags.count) new tags from native video...")
            }
        } else {
            prompt = Self.fullAnalysisPrompt(domain: domain, duration: duration, tags: tags,
                                             instructions: instructions, notes: notes,
                                             notesHaveReferenceFrames: !referenceFrames.isEmpty,
                                             knownPeople: detectPeople ? knownPeople : nil,
                                             markers: namedMarkers,
                                             filename: video.filename,
                                             tasteRubric: profile.tasteRubric,
                                             tasteCategories: profile.tasteCategories,
                                             tasteExampleCount: tasteFrames.count,
                                             ignoreCount: ignoreFrames.count)
            tagsToRecord = Array(allTags)
            progress(0.25, nativeVideo == nil ? "tagging (\(frames.count) frames)" : "tagging native video")
            if resumedWide == nil {
                log(nativeVideo == nil ? "Extracted \(frames.count) frames, sending for full analysis..."
                    : "Sending native video for full analysis...")
            }
        }

        // Structured child: overlaps the remote wait and is cancelled on scope exit.
        async let sourceLoudness = Self.cachedLoudnessCurve(url: video.url)
        let sampledEvidence = SampledFrameCache.current ?? SampledFrameCache()
        var cleanTags: [String: [(start: Double, end: Double)]] = [:]
        var detectedPeople: [(key: String, description: String,
                              suggestedName: String?, correctedName: String?,
                              firstSeen: (start: Double, end: Double))] = []
        var outcome: (method: String, winner: String?, loser: String?, event: String?, round: Int?)?
        var suggestedFilename: String?
        let inferredType: VideoType?
        var cleanMoments: [(at: Double, note: String, dialog: String?)] = []
        var sequences: [(start: Double, end: Double, narrative: String, score: Double)] = []
        // The provider that actually answered (after any failover) is the
        // batch's provenance.
        let attribution: (provider: String, model: String?)
        // Whether the whole-video answer really came from the video file:
        // a failover or a too-long retry sends stills instead.
        var wideUsedNativeVideo = nativeVideo != nil
        if let wide = resumedWide {
            log("Resuming \(video.filename): the whole-video pass is already done — reusing its answer")
            wideUsedNativeVideo = wide.usedNativeVideo ?? wideUsedNativeVideo
            progress(0.3, "resuming")
            cleanTags = AnalysisCheckpoint.Range.decode(wide.tags)
            cleanMoments = wide.moments.map(\.tuple)
            sequences = wide.sequences.map(\.tuple)
            detectedPeople = wide.people.map {
                (key: $0.key, description: $0.description, suggestedName: $0.suggestedName,
                 correctedName: $0.correctedName, firstSeen: $0.firstSeen.tuple)
            }
            outcome = wide.outcome.map {
                (method: $0.method, winner: $0.winner, loser: $0.loser, event: $0.event, round: $0.round)
            }
            suggestedFilename = wide.suggestedFilename
            inferredType = wide.inferredType.flatMap(VideoType.init(rawValue:))
            attribution = (wide.provider ?? provider ?? "", wide.model)
        } else {
        let response = try await callThinningFrames(
            prompt: prompt,
            auxiliary: referenceFrames + markerFrames + ignoreFrames + tasteFrames,
            sampled: frames,
            video: nativeVideo, lazySampled: nativeVideo == nil ? nil : frameSource,
            model: model, provider: provider,
            progress: { count in progress(0.25, "tagging (\(count) frames)") },
            heartbeat: { status in progress(0.25, "tagging · " + status) }, log: log)
        guard let object = AIResponseParser.jsonObject(from: response.text) else {
            throw AIError.emptyResponse("analysis (unparseable JSON)")
        }

        // Clamp + validate ranges against the tag vocabulary.
        if let rawTags = object["tags"] as? [String: Any] {
            for (tag, value) in rawTags {
                guard allTags.contains(tag), let ranges = value as? [[String: Any]] else { continue }
                var clean: [(Double, Double)] = []
                for range in ranges {
                    let start = max(clampStart, ((range["start"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
                    let end = min(clampEnd, ((range["end"] as? NSNumber)?.doubleValue ?? duration).rounded(toPlaces: 1))
                    if end > start { clean.append((start, end)) }
                }
                if !clean.isEmpty { cleanTags[tag] = clean }
            }
        }

        // People breakdown: each detected person becomes a registry upsert
        // plus "person:<key>" tag ranges (searchable exactly like other tags).
        if detectPeople, !isIncremental, let rawPeople = object["people"] as? [[String: Any]] {
            var seenKeys = Set<String>()
            for entry in rawPeople {
                let rawKey = (entry["key"] as? String ?? "").lowercased()
                var key = rawKey.map { $0.isLetter || $0.isNumber ? $0 : "-" }
                    .reduce(into: "") { result, character in
                        if character != "-" || result.last != "-" { result.append(character) }
                    }
                    .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                if key.isEmpty { key = "person-\(seenKeys.count + 1)" }
                guard !seenKeys.contains(key) else { continue }
                seenKeys.insert(key)
                let description = (entry["description"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let suggestedName = (entry["suggested_name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let correctedName = (entry["corrected_name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                var clean: [(Double, Double)] = []
                for range in entry["ranges"] as? [[String: Any]] ?? [] {
                    let start = max(clampStart, ((range["start"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
                    let end = min(clampEnd, ((range["end"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
                    if end > start { clean.append((start, end)) }
                }
                guard !clean.isEmpty else { continue }
                detectedPeople.append((key, description,
                                       suggestedName?.isEmpty == false ? suggestedName : nil,
                                       correctedName?.isEmpty == false ? correctedName : nil,
                                       clean[0]))
                cleanTags["person:\(key)", default: []].append(contentsOf: clean)
            }
        }

        // Fight result, when the model saw one — winner/loser keys validated
        // against the people it just reported.
        if detectPeople, !isIncremental, let raw = object["outcome"] as? [String: Any],
           let method = (raw["method"] as? String)?.lowercased(),
           ["ko", "tko", "submission", "decision", "draw", "no-contest"].contains(method) {
            let reportedKeys = Set(detectedPeople.map(\.key)).union(knownPeople.map(\.key))
            func validKey(_ value: Any?) -> String? {
                guard let key = (value as? String)?.lowercased(), reportedKeys.contains(key) else { return nil }
                return key
            }
            let event = (raw["event"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let round = (raw["round"] as? NSNumber)?.intValue
            outcome = (method, validKey(raw["winner_key"]), validKey(raw["loser_key"]),
                       event?.isEmpty == false ? event : nil,
                       round.flatMap { (1...12).contains($0) ? $0 : nil })
        }

        // Filename proposal: offered for auto-generated-looking names and
        // for descriptive names with a misspelled person/event (the prompt
        // gates it), sanitized here so it is always usable as a file name.
        // One per analysis — the full pass only.
        if !isIncremental, let raw = object["suggested_filename"] as? String {
            suggestedFilename = Self.sanitizedFilenameSuggestion(raw, currentFilename: video.filename)
        }

        // Whole-video classification — steers fight-only features and the
        // wizard. Saved further down, and only when the row has no type yet.
        inferredType = isIncremental ? nil
            : (object["video_type"] as? String).flatMap(VideoType.parse)

        if let rawMoments = object["moments"] as? [[String: Any]] {
            for moment in rawMoments {
                let at = ((moment["at"] as? NSNumber)?.doubleValue ?? -1).rounded(toPlaces: 1)
                guard at >= clampStart, at <= clampEnd else { continue }
                cleanMoments.append((at, moment["note"] as? String ?? "", moment["dialog"] as? String))
            }
        }

        // Sequence understanding: the beat-by-beat story + entertainment
        // score per range, attached to the matching scenes after saving.
        for entry in object["sequences"] as? [[String: Any]] ?? [] {
            let start = max(clampStart, ((entry["start"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
            let end = min(clampEnd, ((entry["end"] as? NSNumber)?.doubleValue ?? 0).rounded(toPlaces: 1))
            let narrative = (entry["narrative"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard end > start, !narrative.isEmpty else { continue }
            let score = min(10, max(0, (entry["score"] as? NSNumber)?.doubleValue ?? 5))
            sequences.append((start, end, narrative, score))
        }
        attribution = (response.provider, response.model)
        let wide = AnalysisCheckpoint.Wide(
            tags: AnalysisCheckpoint.Range.encode(cleanTags),
            moments: cleanMoments.map { AnalysisCheckpoint.Moment($0) },
            sequences: sequences.map { AnalysisCheckpoint.Sequence($0) },
            people: detectedPeople.map {
                AnalysisCheckpoint.Person(key: $0.key, description: $0.description, suggestedName: $0.suggestedName,
                                          correctedName: $0.correctedName, firstSeen: AnalysisCheckpoint.Range($0.firstSeen))
            },
            outcome: outcome.map {
                AnalysisCheckpoint.Outcome(method: $0.method, winner: $0.winner, loser: $0.loser, event: $0.event, round: $0.round)
            },
            suggestedFilename: suggestedFilename, inferredType: inferredType?.rawValue,
            provider: response.provider, model: response.model, usedNativeVideo: response.usedNativeVideo)
        wideUsedNativeVideo = response.usedNativeVideo
        await recorder.record { $0.wide = wide }
        }
        // Smart Sampling — the coarse map. Long files get 5-minute windows
        // sampled every 15 s, in parallel, on top of the 30-frame pass above
        // (which still owns people, the outcome and the video type). A native
        // request that fell back to stills counts as stills: those are sparse.
        var activity: [(window: (start: Double, end: Double), score: Double)] = []
        let smart = smartSampling && !isIncremental
            && SmartSampling.appliesTo(duration: duration, customInterval: sampleInterval,
                                       trimmed: window != nil, nativeVideo: wideUsedNativeVideo)
        if smart {
            let coarse = SmartSampling.coarseWindows(duration: duration)
            log("Smart Sampling: mapping \(coarse.count) section(s), one frame every \(Int(SmartSampling.coarseInterval))s…")
            let doneCoarse = await recorder.state.coarse
            if !doneCoarse.isEmpty {
                log("Resuming: \(doneCoarse.count) of \(coarse.count) section(s) were mapped before the stop")
            }
            let maps = try await coarseMapPass(url: video.url, windows: coarse, domain: domain, tags: tags,
                                               allTags: allTags, instructions: instructions,
                                               provider: provider, model: model,
                                               recorder: recorder,
                                               log: log, progress: progress)
            let before = cleanTags.values.reduce(0) { $0 + $1.count }
            for map in maps {
                cleanTags = SmartSampling.merge(existing: cleanTags, incoming: map.tags)
                sequences.append(contentsOf: map.sequences)
                cleanMoments.append(contentsOf: map.moments)
                activity.append((map.window, map.activity))
            }
            let added = cleanTags.values.reduce(0) { $0 + $1.count } - before
            log("Smart Sampling: \(added) range(s) added from the coarse map")
        }

        // Dense pass windows. Classic: the user's breakdown-tag scenes, one
        // window each. Smart Sampling: those plus wherever the map or the
        // tags show action, unioned and chunked so nothing is examined twice.
        var manualWindows: [(start: Double, end: Double)] = []
        var seenWindows = Set<String>()
        for (tag, ranges) in cleanTags where breakdownTags.contains(tag) {
            for range in ranges where range.end - range.start >= Self.minBreakdownDuration {
                if seenWindows.insert("\(range.start)-\(range.end)").inserted {
                    manualWindows.append(range)
                }
            }
        }
        // Coarse scenes that may become parents of dense sub-scenes.
        var coarseParents = manualWindows
        var windows = manualWindows
        if smart {
            // The stored type wins over this run's inference, as it does when saving.
            let type = video.type ?? inferredType
            if SmartSampling.skipsDensePass(type) {
                log("Smart Sampling: \(type?.label ?? "talk") footage — "
                    + (manualWindows.isEmpty ? "no dense pass needed" : "dense pass only for your breakdown tags"))
            } else {
                for (tag, ranges) in cleanTags where SmartSampling.actionTags.contains(tag) {
                    for range in ranges where range.end - range.start >= Self.minBreakdownDuration
                        && seenWindows.insert("\(range.start)-\(range.end)").inserted {
                        coarseParents.append(range)
                    }
                }
            }
            windows = SmartSampling.denseWindows(tagRanges: cleanTags, activity: activity,
                                                 cuts: cuts ?? [], type: type, manual: manualWindows)
        }
        windows.sort { $0.start < $1.start }
        // Sub-ranges the dense pass adds; only these get linked under a parent.
        var denseRanges = Set<String>()

        // Dense second pass: each window is re-examined frame-by-frame and
        // split into its individual actions (combos, exchanges). Windows run
        // in parallel; their sub-ranges join the coarse ranges before anything
        // is saved, so the batch lands granular scenes — with people,
        // portrait-fit, and crop suggestions applied per sub-scene like any other.
        if !windows.isEmpty {
            log("Breaking down \(windows.count) window(s)"
                + (breakdownTags.isEmpty ? "" : " tagged \(breakdownTags.joined(separator: ", "))") + "…")
            typealias Breakdown = (tags: [String: [(start: Double, end: Double)]],
                                   sequences: [(start: Double, end: Double, narrative: String, score: Double)])
            let doneDense = await recorder.state.dense
            if !doneDense.isEmpty {
                log("Resuming: \(doneDense.count) window(s) were broken down before the stop")
            }
            let subs = try await BoundedConcurrency.map(windows, limit: SmartSampling.denseConcurrency) { index, window -> Breakdown in
                try Task.checkCancellation()
                if let saved = doneDense.first(where: { $0.window.matches(window) }) {
                    return (AnalysisCheckpoint.Range.decode(saved.tags), saved.sequences.map(\.tuple))
                }
                progress(0.88 + 0.06 * Double(index) / Double(windows.count), "breaking down scenes")
                do {
                    let sub = try await self.breakdownScene(url: video.url, window: window,
                                                            domain: domain, tags: tags, allTags: allTags,
                                                            instructions: instructions,
                                                            provider: provider, model: model, log: log)
                    let result = AnalysisCheckpoint.WindowResult(
                        window: AnalysisCheckpoint.Range(window), tags: AnalysisCheckpoint.Range.encode(sub.tags),
                        sequences: sub.sequences.map { AnalysisCheckpoint.Sequence($0) })
                    await recorder.record { $0.dense.append(result) }
                    return sub
                } catch is CancellationError {
                    throw CancellationError()
                } catch where Self.isSkippableWindowError(error) {
                    log(String(format: "Breakdown of %.1f–%.1fs failed — keeping the scene whole",
                               window.start, window.end))
                    return ([:], [])
                } catch {
                    if await self.leavesOut(window, after: error, provider: provider, model: model, recorder: recorder, log: log) {
                        return ([:], [])
                    }
                    log(String(format: "Breakdown of %.1f–%.1fs failed — %@. Stopping here; Analyze again to resume.",
                               window.start, window.end, error.localizedDescription))
                    throw error
                }
            }
            for (window, sub) in zip(windows, subs) {
                guard !sub.tags.isEmpty else {
                    log(String(format: "No distinct actions found in %.1f–%.1fs — keeping the scene whole",
                               window.start, window.end))
                    continue
                }
                // Hierarchical: the coarse scene is KEPT, its actions land
                // inside it and get linked as children after saving — the
                // planner can pick the whole story or its beats.
                // People whose ranges overlap the window ride along onto
                // each overlapping sub-range, so sub-scenes keep their
                // people chips (and the wizard's people filter).
                let personTags = cleanTags.filter { $0.key.hasPrefix("person:") }
                var distinct = Set<String>()
                for (tag, ranges) in sub.tags {
                    cleanTags[tag, default: []].append(contentsOf: ranges)
                    for range in ranges {
                        distinct.insert("\(range.start)-\(range.end)")
                        denseRanges.insert("\(range.start)-\(range.end)")
                        for (personTag, personRanges) in personTags
                            where personRanges.contains(where: { $0.start < range.end && range.start < $0.end }) {
                            cleanTags[personTag, default: []].append((range.start, range.end))
                        }
                    }
                }
                sequences.append(contentsOf: sub.sequences)
                log(String(format: "Window %.1f–%.1fs kept, %d action scene(s) added inside it",
                           window.start, window.end, distinct.count))
            }
        }

        progress(0.95, "saving")
        log("Got \(cleanTags.count) tags, \(cleanMoments.count) moments")
        var newPeople: [DetectedNewPerson] = []
        if !detectedPeople.isEmpty {
            let known = Set(knownPeople.map(\.key))
            let namesByKey = Dictionary(uniqueKeysWithValues: knownPeople.map { ($0.key, $0.displayName) })
            let new = detectedPeople.filter { !known.contains($0.key) }
            let summary = detectedPeople.map { person in
                let sceneCount = cleanTags["person:\(person.key)"]?.count ?? 0
                let name = known.contains(person.key)
                    ? (namesByKey[person.key] ?? person.key)
                    : "NEW: \(person.suggestedName ?? person.key)"
                return "\(name) (\(sceneCount) scene\(sceneCount == 1 ? "" : "s"))"
            }.joined(separator: ", ")
            log("People: \(detectedPeople.count) detected"
                + (new.isEmpty ? "" : " (\(new.count) new)")
                + " — \(summary)")
            for person in detectedPeople {
                try await database.upsertPerson(key: person.key, descriptor: person.description)
            }
            // Spelling fixes for known, already-named people: the model
            // flagged a registered name it can see is misspelled (broadcast
            // graphics, the fighter's standard spelling). Only near-identical
            // names are accepted, so a "correction" can never swap in a
            // different person; unnamed people go through the review sheet
            // via suggested_name instead.
            let knownByKey = Dictionary(uniqueKeysWithValues: knownPeople.map { ($0.key, $0) })
            for person in detectedPeople {
                guard let correction = person.correctedName,
                      let existing = knownByKey[person.key],
                      !existing.name.isEmpty,
                      correction != existing.name,
                      Self.isSpellingFix(of: existing.name, candidate: correction) else { continue }
                try await database.renamePerson(id: existing.id, name: correction)
                log("Fixed spelling: \"\(existing.name)\" → \"\(correction)\"")
            }
            // Known-but-unnamed people whose name the model lifted from
            // on-screen graphics/filename join the review too, so "Unnamed
            // person N" finally gets its chyron name confirmed.
            let unnamedKnown = Set(knownPeople.filter { $0.name.isEmpty }.map(\.key))
            let reviewable = detectedPeople.filter { person in
                !known.contains(person.key)
                    || (unnamedKnown.contains(person.key) && person.suggestedName != nil)
            }
            newPeople = reviewable.map { person in
                DetectedNewPerson(key: person.key, descriptor: person.description,
                                  suggestedName: person.suggestedName,
                                  videoURL: video.url, videoFilename: video.filename,
                                  sampleTime: (person.firstSeen.start + person.firstSeen.end) / 2)
            }
        }
        // Notes live on the video and can change later — snapshot the set
        // this run actually used so the batch info stays truthful.
        let noteSnapshot = notes
            .sorted { $0.atTime < $1.atTime }
            .map { AnalysisRunNote(at: $0.atTime, note: $0.note) }
        let notesJSON = (try? JSONEncoder().encode(noteSnapshot))
            .flatMap { String(data: $0, encoding: .utf8) }
        try Task.checkCancellation()
        let runID = try await database.saveAnalysis(videoID: video.id,
                                                    runName: runName,
                                                    instructions: instructions,
                                                    sampleInterval: sampleInterval,
                                                    notesJSON: notesJSON,
                                                    tagRanges: cleanTags,
                                                    moments: cleanMoments,
                                                    analyzedTags: tagsToRecord,
                                                    provider: attribution.provider,
                                                    model: attribution.model,
                                                    mode: "visual",
                                                    settings: Self.runSettings(AnalysisRunSettings(instructions: instructions, sampleInterval: sampleInterval ?? 0,
                                                        detectPeople: detectPeople, autoZoomUnframed: autoZoomUnframed, breakdownTags: breakdownTags,
                                                        smartSampling: smart,
                                                        trimRange: trimRange.map { [$0.start, $0.end] }, notes: noteSnapshot,
                                                        provider: provider, model: model, videoPath: video.path, sourceProfile: profile.profileName,
                                                        modelPrompts: AIRunCapture.current?.prompts ?? [:])),
                                                    roles: [AIRole(role: "Tagging", provenance: AIProvenance(provider: attribution.provider, model: attribution.model, task: "analysis", at: Date(), fellBack: provider != nil && provider != attribution.provider))])
        await checkpointing?.saved?(runID, newPeople, suggestedFilename)

        // A type already on the row wins — it's either the user's manual
        // pick or an earlier inference; re-analysis never flips it.
        if let inferredType {
            if let current = try? await database.video(id: video.id), current.videoType == nil {
                try? await database.setVideoType(id: video.id, type: inferredType.rawValue)
                log("\(video.filename): video type — \(inferredType.label)")
            }
            // The request was captured with the type unknown; the saved run
            // names the type now on the row so a repeat with it matches.
            if let request = AnalysisRequestContext.current, request.videoType == nil,
               let effective = ((try? await database.video(id: video.id)) ?? nil)?.type {
                try? await database.updateAnalysisRunRequest(id: runID, request: request.resolvingVideoType(effective))
            }
        }

        if let outcome {
            try? await database.saveFightOutcome(videoID: video.id, runID: runID,
                                                 method: outcome.method,
                                                 winnerKey: outcome.winner,
                                                 loserKey: outcome.loser,
                                                 event: outcome.event,
                                                 round: outcome.round)
            let names = Dictionary(uniqueKeysWithValues: knownPeople.map { ($0.key, $0.displayName) })
            let winner = outcome.winner.map { names[$0] ?? $0 } ?? "?"
            let loser = outcome.loser.map { names[$0] ?? $0 } ?? "?"
            log("Fight outcome: \(winner) beat \(loser) by \(outcome.method.uppercased())"
                + (outcome.round.map { " in round \($0)" } ?? "")
                + (outcome.event.map { " (\($0))" } ?? ""))
        }

        if let suggestedFilename {
            log("Filename looks auto-generated — suggesting \"\(suggestedFilename)\"")
        }

        // Sequence stories + entertainment scores land on their scenes;
        // breakdown actions link to their parent sequence; then crowd
        // loudness spikes boost the scores of the scenes they land in.
        let savedRanges = (try? await database.sceneRanges(runID: runID)) ?? []
        func savedSceneID(start: Double, end: Double, tolerance: Double = 0.3) -> Int64? {
            savedRanges.first { abs($0.start - start) <= tolerance && abs($0.end - end) <= tolerance }?.id
        }
        var scored: [Int64: Double] = [:]
        for sequence in sequences {
            guard let id = savedSceneID(start: sequence.start, end: sequence.end) else { continue }
            try? await database.setSceneNarrative(id, narrative: sequence.narrative,
                                                  score: sequence.score)
            scored[id] = sequence.score
        }
        if !sequences.isEmpty {
            log("Sequence stories: \(scored.count) scene(s) scored for entertainment")
        }
        // Dense sub-scenes link under the coarse scene that contains them,
        // whether the dense window was that scene itself or a chunk of it.
        if !denseRanges.isEmpty {
            for parent in coarseParents {
                guard let parentID = savedSceneID(start: parent.start, end: parent.end) else { continue }
                for range in savedRanges
                    where range.id != parentID
                        && denseRanges.contains("\(range.start)-\(range.end)")
                        && range.start >= parent.start - 0.05 && range.end <= parent.end + 0.05
                        && (range.end - range.start) < (parent.end - parent.start) - 0.05 {
                    try? await database.setSceneParent(range.id, parentID: parentID)
                }
            }
        }

        // Audio excitement: crowd/commentator loudness spikes lift the
        // scores of the scenes they land in — a knockdown that erupts the
        // arena outranks a quiet one. Pure ffmpeg RMS; no AI cost.
        if !scored.isEmpty {
            progress(0.96, "audio excitement")
            let curve = await sourceLoudness
            if curve.count > 4 {
                let median = curve.sorted()[curve.count / 2]
                var boosted = 0
                for (id, score) in scored {
                    guard let range = savedRanges.first(where: { $0.id == id }) else { continue }
                    let lower = max(0, Int(range.start))
                    let upper = min(curve.count - 1, Int(range.end) + 2)
                    guard upper >= lower, let peak = curve[lower...upper].max() else { continue }
                    let excitement = min(1, max(0, (peak - median) / 12))
                    guard excitement > 0.1 else { continue }
                    try? await database.setSceneScore(id, score: min(10, score + 1.5 * excitement),
                                                      excitement: excitement)
                    boosted += 1
                }
                if boosted > 0 {
                    log("Audio excitement boosted \(boosted) scene score(s)")
                }
            }
        }

        // Local portrait-fit pass on wide footage: score how well each new
        // scene's people fit a 9:16 crop, so the wizard can prefer moments
        // where nobody gets cut off, and record where the crop window should
        // sit to keep those people framed — the wizard and Builder read it as
        // each scene's default crop. Pure Vision — no AI cost.
        if video.wide {
            progress(0.97, "portrait fit")
            let ranges = (try? await database.sceneRanges(runID: runID)) ?? []
            var good = 0, poor = 0, crops = 0
            for range in ranges {
                try Task.checkCancellation()
                guard let result = await Self.portraitFit(url: video.url,
                                                          start: range.start, end: range.end,
                                                          videoWidth: video.width,
                                                          videoHeight: video.height, frameCache: sampledEvidence) else { continue }
                switch result.fit {
                case .fits:
                    try? await database.addSceneTag(sceneID: range.id, tag: "portrait-fit:good")
                    good += 1
                case .tooWide:
                    try? await database.addSceneTag(sceneID: range.id, tag: "portrait-fit:poor")
                    poor += 1
                case .noPeople:
                    break
                }
                // Even a too-wide scene crops best centered on its people —
                // but only when the user opted into auto-zooming unframed
                // scenes; the default leaves them letterboxed until the
                // framing pass (or the Builder) gives them a real crop.
                if autoZoomUnframed, let cropX = result.cropXFrac {
                    try? await database.setSceneCropX(range.id, fraction: cropX)
                    crops += 1
                }
            }
            if good + poor > 0 {
                log("Portrait fit: \(good) scene(s) crop-friendly for 9:16, \(poor) too spread out")
            }
            if crops > 0 {
                log("Recorded a people-centered 9:16 crop position for \(crops) scene(s)")
            }
        }

        // Optional Center Stage tracking pass (local, no AI cost): each wide
        // scene gets its virtual-camera path computed and stored, so the
        // Scenes preview can play the real moving crop and renders can skip
        // re-tracking. Scenes where people barely appear are tagged instead.
        if centerStagePaths && video.wide {
            progress(0.98, "center stage")
            let ranges = (try? await database.sceneRanges(runID: runID)) ?? []
            let centerStage = CenterStageService()
            let tuning = CenterStageService.Tuning.named(centerStageCamera)
            // User-drawn person markers make the camera identity-aware: only
            // detections matching a marked person's appearance are framed —
            // the referee stops dragging the crop.
            let focusPortraits = markerFrames.map(\.jpeg)
            let avoidPortraits = ignoreFrames.map(\.jpeg)
            if !focusPortraits.isEmpty {
                let names = Set(namedMarkers.map(\.person.displayName)).sorted()
                log("Center Stage: focusing only on \(names.joined(separator: ", "))")
            }
            if !avoidPortraits.isEmpty {
                log("Center Stage: excluding \(avoidPortraits.count) ignored person(s) from framing")
            }
            // User-framed camera hints: hard keyframes the path must pass
            // through, mapped into each scene's clip-relative time.
            let allHints = (try? await database.centerStageHints(videoID: video.id)) ?? []
            if !allHints.isEmpty {
                log("Center Stage: applying \(allHints.count) manual framing hint(s)")
            }
            var stored = 0, poor = 0
            for range in ranges {
                try Task.checkCancellation()
                let sceneHints = allHints
                    .filter { $0.atTime >= range.start - 0.25 && $0.atTime <= range.end + 0.25 }
                    .map { hint in
                        (time: min(max(0, hint.atTime - range.start), range.end - range.start),
                         crop: CGRect(x: hint.x, y: hint.y, width: hint.width, height: hint.height))
                    }
                do {
                    let trackingStarted = ContinuousClock.now
                    let result = try await centerStage.cameraPath(
                        source: video.url, start: range.start,
                        duration: range.end - range.start,
                        focusPortraits: focusPortraits,
                        avoidPortraits: avoidPortraits,
                        hints: sceneHints, tuning: tuning)
                    if result.trackedShare < 0.1 || result.keyframes.count < 2 {
                        try? await database.addSceneTag(sceneID: range.id, tag: "center-stage:poor")
                        poor += 1
                    } else {
                        let path = SceneCameraPath(camera: centerStageCamera,
                                                   keyframes: result.keyframes)
                        if let data = try? JSONEncoder().encode(path),
                           let json = String(data: data, encoding: .utf8) {
                            try? await database.setSceneCenterStagePath(
                                range.id, json: json, seconds: (ContinuousClock.now - trackingStarted).seconds)
                            stored += 1
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    poor += 1
                }
            }
            if stored + poor > 0 {
                log("Center Stage: camera paths recorded for \(stored) scene(s)"
                    + (poor > 0 ? ", \(poor) scene(s) track too poorly to reframe" : ""))
            }
        }
        progress(1.0, "done")
        try await database.updateAnalysisModels(id: runID)
        return (runID, newPeople, suggestedFilename)
        }
    }

    /// The detections that matter for framing: boxes nearly as tall as the
    /// biggest one (the main subjects), capped to the four largest. Drops
    /// peripheral people — cage-side crowd, staff, a referee at distance —
    /// whose small boxes drag the union wide and pull crops off the action.
    nonisolated static func primaryPeopleBoxes(_ boxes: [CGRect]) -> [CGRect] {
        guard let tallest = boxes.map(\.height).max(), tallest > 0 else { return boxes }
        let primaries = boxes.filter { $0.height >= tallest * 0.55 }
            .sorted { $0.width * $0.height > $1.width * $1.height }
            .prefix(4)
        return primaries.isEmpty ? boxes : Array(primaries)
    }

    @concurrent
    nonisolated static func cachedLoudnessCurve(url: URL) async -> [Double] {
        guard !Task.isCancelled else { return [] }
        let cache = SourceIdentityCache.shared
        guard let fingerprint = try? cache.fingerprint(of: url) else { return [] }
        let version = "loudness-v1-8000-rms"
        if let curve = cache.read([Double].self, fingerprint: fingerprint, version: version) { return curve }
        guard await FFmpeg.hasAudioStream(url), !Task.isCancelled else { return [] }
        let curve = await loudnessCurve(url: url)
        if !Task.isCancelled, !curve.isEmpty {
            cache.write(curve, fingerprint: fingerprint, version: version)
        }
        return curve
    }

    /// Per-second RMS loudness (dB) of the source audio — crowd and
    /// commentator spikes mark the exciting moments. Pure ffmpeg; empty on
    /// failure or silence.
    @concurrent
    nonisolated static func loudnessCurve(url: URL) async -> [Double] {
        guard let output = try? await FFmpeg.run([
            "-i", url.path, "-map", "a:0", "-vn",
            "-af", "aresample=8000,asetnsamples=8000,astats=metadata=1:reset=1,"
                + "ametadata=mode=print:key=lavfi.astats.Overall.RMS_level:file=-",
            "-f", "null", "-",
        ], timeout: 300, mediaResource: .decoding) else { return [] }
        return output.split(separator: "\n").compactMap { line -> Double? in
            guard let range = line.range(of: "RMS_level=") else { return nil }
            let value = Double(line[range.upperBound...].trimmingCharacters(in: .whitespaces))
            guard let value else { return -70 }
            return value.isFinite ? value : -70
        }
    }

    /// How a scene's people sit relative to a full-height 9:16 crop.
    nonisolated enum PortraitFit {
        case fits       // everyone fits within the crop width
        case tooWide    // people spread wider than the crop can hold
        case noPeople   // frames sampled fine, but nobody was detected
    }

    /// Whether the people in [start, end] sit close enough together for a
    /// full-height 9:16 crop to hold them all, plus where that crop window
    /// should sit to center them (same 0=left…1=right convention the
    /// Builder's crop slider and the renderers use). Samples three frames,
    /// unions the detected human boxes per frame, majority-votes; nil when
    /// no frame could be sampled at all (can't judge).
    @concurrent
    nonisolated static func portraitFit(url: URL, start: Double, end: Double,
                                        videoWidth: Int, videoHeight: Int,
                                        frameCache: SampledFrameCache? = nil) async
        -> (fit: PortraitFit, cropXFrac: Double?)? {
        guard videoWidth > 0, videoHeight > 0 else { return nil }
        // Fraction of the frame width a full-height 9:16 crop covers.
        let cropFraction = (9.0 / 16.0) * Double(videoHeight) / Double(videoWidth)
        let duration = end - start
        var good = 0, judged = 0, sampled = 0
        var centers: [Double] = []
        let fractions = [0.25, 0.5, 0.75]
        let cache = frameCache ?? SampledFrameCache.current ?? SampledFrameCache()
        // Detections are shared with the framing pass, which samples the
        // same three moments at the same size later in the run.
        let detected: [[CGRect]?]
        do {
            detected = try await cache.humanBoxes(url: url, at: fractions.map { start + duration * $0 },
                                                  maxDimension: 720)
        } catch { return nil }
        for raw in detected {
            guard let raw else { continue }
            sampled += 1
            let boxes = Self.primaryPeopleBoxes(raw)
            guard !boxes.isEmpty else { continue }
            judged += 1
            let union = boxes.dropFirst().reduce(boxes[0]) { $0.union($1) }
            centers.append(Double(union.midX))
            // 10% slack: the crop pans onto the action (auto-crop and Center
            // Stage alike), so near-fits still frame everyone.
            if Double(union.width) <= cropFraction * 1.1 { good += 1 }
        }
        guard sampled > 0 else { return nil }
        guard judged > 0 else { return (.noPeople, nil) }
        // Median people-center across the sampled frames (resists one bad
        // frame), converted from a frame-width fraction to the crop-window
        // position: offset = (center*W - cropW/2) / (W - cropW), clamped so
        // the window stays inside the frame.
        var cropXFrac: Double?
        if cropFraction < 1 {
            let center = centers.sorted()[centers.count / 2]
            cropXFrac = min(1, max(0, (center - cropFraction / 2) / (1 - cropFraction)))
        }
        return (good * 2 >= judged ? .fits : .tooWide, cropXFrac)
    }
}

nonisolated extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10.0, Double(places))
        return (self * factor).rounded() / factor
    }
}

extension Analyzer {
    /// Portrait crops for a video's person markers — ground-truth images of
    /// the people to focus on, for identity-aware Center Stage tracking.
    @concurrent
    nonisolated static func markerPortraits(url: URL, markers: [PersonMarker],
                                            duration: Double) async -> [Data] {
        let timestamps = markers.map { min(max(0, $0.atTime), max(0, duration - 0.1)) }
        let jpegFrames = await ThumbnailService.jpegFrames(url: url, at: timestamps)
        return zip(markers, jpegFrames).compactMap { marker, jpeg in
            jpeg.flatMap { Self.markerPortrait(from: $0, marker: marker) }
        }
    }

    /// Crop a frame to a marker's box (with breathing room) — the portrait
    /// the model gets as ground truth for that person.
    nonisolated static func markerPortrait(from data: Data, marker: PersonMarker) -> Data? {
        guard let image = NSImage(data: data),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = CGFloat(cg.width), height = CGFloat(cg.height)
        let pad = 0.2
        let rect = CGRect(x: (marker.x - marker.width * pad) * width,
                          y: (marker.y - marker.height * pad) * height,
                          width: marker.width * (1 + 2 * pad) * width,
                          height: marker.height * (1 + 2 * pad) * height)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !rect.isEmpty, let cropped = cg.cropping(to: rect) else { return nil }
        return NSBitmapImageRep(cgImage: cropped)
            .representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    /// Crop a person's portrait box (normalized top-left) out of a frame —
    /// the fight-scoring pass shows one per fighter as a visual attribution
    /// reference. Padded so the whole fighter (kit, build) is legible.
    nonisolated static func boxPortrait(from data: Data,
                                        box: VideoPersonRecord.PortraitBox) -> Data? {
        guard let image = NSImage(data: data),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = CGFloat(cg.width), height = CGFloat(cg.height)
        let pad = 0.15
        let rect = CGRect(x: (box.x - box.w * pad) * width,
                          y: (box.y - box.h * pad) * height,
                          width: box.w * (1 + 2 * pad) * width,
                          height: box.h * (1 + 2 * pad) * height)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !rect.isEmpty, let cropped = cg.cropping(to: rect) else { return nil }
        return NSBitmapImageRep(cgImage: cropped)
            .representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }
}
