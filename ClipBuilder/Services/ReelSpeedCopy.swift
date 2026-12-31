import Foundation

/// A faster copy of a finished reel, beside it on disk and in Exports.
nonisolated enum ReelSpeedCopy {
    /// "reel.mp4" at 1.2 is "reel-1.2x.mp4", or "-2" after it when taken.
    static func destination(for url: URL, speed: Double) -> URL {
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent + "-" + ReelSpeed.label(speed).replacingOccurrences(of: "×", with: "x")
        var result = folder.appendingPathComponent(base + ".mp4"), counter = 2
        while FileManager.default.fileExists(atPath: result.path) {
            result = folder.appendingPathComponent("\(base)-\(counter).mp4")
            counter += 1
        }
        return result
    }

    @concurrent
    @discardableResult
    static func make(of video: GeneratedVideoRecord, document: TimelineDocument, speed: Double, known: [SceneRecord],
                     transitions: TransitionSettings, database: Database, log: @escaping @Sendable (String) -> Void) async throws -> Int64 {
        let lease = try await DriveMediaResolver.shared.acquire(video.url)
        defer { withExtendedLifetime(lease) {} }
        let unique = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let missing = Set(document.videoTrack.compactMap(\.sceneID)).subtracting(unique.keys)
        let scenes = Array(unique.values) + (missing.isEmpty ? [] : try await database.fetchScenes(ids: missing))
        // Dissolves overlap their neighbours, so the file runs ahead of the timeline.
        let clock = RenderContext.$transitions.withValue(transitions) {
            DubRenderWindow.assemblyClock(document: document, window: document, scenes: scenes, camera: "balanced", lower: 0)
        }
        let pieces = ReelSpeed.pieces(document: document, speed: speed, clock: clock, duration: await FFmpeg.duration(of: video.url))
        guard !pieces.isEmpty else { throw ScriptError.invalid("The reel's file could not be read.") }
        log("Making the \(ReelSpeed.label(speed)) copy…")
        // The folder may be gone when the reel itself comes from Drive.
        try FileManager.default.createDirectory(at: video.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let output = destination(for: video.url, speed: speed)
        var recorded = false
        defer { if !recorded { try? FileManager.default.removeItem(at: output) } }
        // At the reel's own size and quality, not the default ones.
        try await RenderContext.$settings.withValue(document.renderSettings) {
            try await ReelSpeed.render(video.url, pieces: pieces, output: output)
        }
        let duration = await FFmpeg.duration(of: output)
        try Task.checkCancellation()

        var copy = document
        copy.reelSpeed = ReelSpeed(speed: speed, pieces: pieces)
        let json = (try? JSONEncoder().encode(copy)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        // Its own settings, and not what "already made" finds for the reel it came from.
        var settings = AISettingsJSON.decode(WizardRunSettings.self, video.settingsJSON)
        settings?.options.reelSpeed = speed
        settings?.renderFingerprint = nil
        if settings?.builderDocumentJSON != nil { settings?.builderDocumentJSON = json }
        let id = try await database.insertGeneratedVideo(path: output.path, duration: (duration * 10).rounded() / 10, timelineJSON: json,
                                                         wizardProvider: nil, wizardModel: nil, projectID: video.projectID,
                                                         rationale: video.rationale, qualityJSON: video.qualityJSON,
                                                         planClipsJSON: video.planClipsJSON, settings: settings,
                                                         reviewFlagsJSON: video.reviewFlagsJSON, planJSON: video.planJSON, language: video.language)
        recorded = true
        if !video.caption.isEmpty {
            try await database.updateGeneratedCaption(id: id, caption: video.caption, provider: video.captionProvider, model: video.captionModel)
        }
        if let traits = try await database.fetchGeneratedTraits()[video.id] { try await database.saveGeneratedTraits(videoID: id, traits: traits) }
        log(String(format: "%.1fs is now %.1fs: %@", pieces.last?.end ?? 0, duration, output.lastPathComponent))
        return id
    }
}
