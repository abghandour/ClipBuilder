import Foundation

extension AppStore {
    @discardableResult
    func startCameraPath(sceneID: Int64, videoID: Int64, start: Double, end: Double, camera: String,
                         reportsFailure: Bool = true) -> UUID {
        let key = CameraPathJobKey(sceneID: sceneID, start: start, end: end, camera: camera)
        return jobs.start(.cameraPath, title: "Center Stage — Scene \(sceneID)", project: activeProject,
                   profileGeneration: profileGeneration, subjectID: key.subjectID, subjectGroupID: key.groupID,
                   reportsFailure: reportsFailure) { [self] log in
            log("Tracking the subject…")
            try await computeCameraPath(sceneID: sceneID, videoID: videoID, start: start, end: end, camera: camera)
            log("Camera path saved.")
            return nil
        }
    }

    func startSpeakerMapping(video: VideoRecord) {
        nameSpeakers(video: video)
    }

    /// Say who an unseen voice of this video is; nil takes the name back. The
    /// lines change at once; a job then learns the voice, so mapping the
    /// speakers again keeps the name and other videos recognise it.
    func nameVoice(video: VideoRecord, transcriptionKey: String, cluster: Int, person: PersonRecord?) async -> Bool {
        guard let database, !speakerMappingVideoIDs.contains(video.id) else { return false }
        let generation = profileGeneration
        do {
            let changed = try await database.nameVoice(videoID: video.id, transcriptionKey: transcriptionKey, cluster: cluster, person: person)
            let summaries = try await database.speakerNamingSummaries()
            guard generation == profileGeneration, self.database === database else { return false }
            speakerNamingSummaries = summaries
            invalidatePersonReferences(videoID: video.id)
            NotificationCenter.default.post(name: VoiceProfiles.didChange, object: nil)
            for key in changed {
                learnVoice(of: key, name: key == person?.key ? person?.displayName : people.first { $0.key == key }?.displayName,
                           video: video, transcriptionKey: transcriptionKey, database: database)
            }
            return true
        } catch {
            presentError("Could not name the voice", error)
            return false
        }
    }

    /// Learns a person's voice from every line of the video now given to
    /// them. The newest answer wins: it replaces a job still listening for
    /// the same person, and reads the lines itself.
    private func learnVoice(of key: String, name: String?, video: VideoRecord, transcriptionKey: String, database: Database) {
        guard video.isPresent else { return }
        let name = name ?? key
        jobs.start(.learnVoice, title: "Learn \(name)'s voice", project: activeProject, profileGeneration: profileGeneration,
                   subjectID: "\(video.id)-\(key)-\(UUID().uuidString)", subjectGroupID: "\(video.id)-\(key)") { log in
            // One person split into two voices is learned from both.
            let spoken = try await database.fetchSpeakerTurns(videoID: video.id, transcriptionKey: transcriptionKey)
                .filter { $0.tile == nil && $0.personKey == key }
            // The name was taken back before the job began.
            guard !spoken.isEmpty else { return nil }
            guard let profile = try await PodcastAnalysisService.learnNamedVoice(video: video, turns: spoken, personKey: key) else {
                log("Too little speech to learn \(name)'s voice. The name stays on these lines.")
                return nil
            }
            try Task.checkCancellation()
            // The answer may have changed while the audio was read.
            guard try await database.learnNamedVoice(profile, transcriptionKey: transcriptionKey,
                                                     clusters: Set(spoken.map(\.cluster))) else { return nil }
            NotificationCenter.default.post(name: VoiceProfiles.didChange, object: nil)
            log("Learned \(name)'s voice from \(profile.windows) windows of speech")
            return nil
        }
    }

    /// Other shapes, subtitles and stills of one finished reel, in one run.
    /// One format failing does not lose the ones already written.
    func exportFormats(of video: GeneratedVideoRecord, shapes: [SocialExportPlan.Shape], subtitles: [ReelSubtitles.Format],
                       stills: Bool, to folder: URL) {
        let database = database
        let known = scenes + referencedScenes + historyScenes
        var settings = activeProfile.defaultRenderSettings
        let transitions = editingDefaults.transitions
        let stem = video.url.deletingPathExtension().lastPathComponent
        let language = video.language ?? ""
        jobs.start(.socialExport, title: "Export formats — \(video.filename)", project: activeProject,
                   profileGeneration: profileGeneration) { [self] log in
            var written: [URL] = []
            var failures: [String] = []
            // The words first: they take a moment, the encodes take minutes.
            if !subtitles.isEmpty {
                do {
                    guard let database, let document = timelineDocument(of: video) else {
                        throw SocialExportPlan.Failure(message: "this reel's timeline couldn't be read")
                    }
                    let unique = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let cues = try await ReelSubtitles.cues(document: document, scenes: Array(unique.values), duration: video.duration,
                                                              transitions: transitions, database: database)
                    guard !cues.isEmpty else { throw SocialExportPlan.Failure(message: "nothing is said in this reel, or its video has no transcript") }
                    for format in subtitles {
                        let url = SocialExportPlan.destination(stem: stem, suffix: language, extension: format.rawValue, in: folder)
                        try ReelSubtitles.document(cues, format: format).write(to: url, atomically: true, encoding: .utf8)
                        written.append(url)
                    }
                    log("Wrote \(cues.count) subtitles")
                } catch {
                    try Task.checkCancellation()
                    failures.append("Subtitles: \(error.userMessage)")
                }
            }
            var lease: DriveMediaLease?
            if !shapes.isEmpty || stills {
                do { lease = try await DriveMediaResolver.shared.acquire(video.url) } catch {
                    // The subtitles already written still count.
                    try Task.checkCancellation()
                    failures.append("Video: \(error.userMessage)")
                }
            }
            if let lease {
                defer { withExtendedLifetime(lease) {} }
                for shape in shapes {
                    log("Exporting \(shape.label)…")
                    settings.preset = shape.preset
                    let url = SocialExportPlan.destination(stem: stem, suffix: shape.suffix, extension: "mp4", in: folder)
                    do {
                        try await SocialFormatExporter().exportVideo(source: video.url, settings: settings, destination: url)
                        written.append(url)
                    } catch {
                        // Half a file is not an export.
                        try? FileManager.default.removeItem(at: url)
                        try Task.checkCancellation()
                        failures.append("\(shape.label): \(error.userMessage)")
                    }
                }
                if stills {
                    log("Extracting carousel stills…")
                    let directory = SocialExportPlan.destination(stem: stem, suffix: "carousel", extension: "", in: folder)
                    do {
                        written += try await SocialFormatExporter().exportCarousel(source: video.url, duration: video.duration, directory: directory)
                    } catch {
                        try Task.checkCancellation()
                        failures.append("Stills: \(error.userMessage)")
                    }
                }
            }
            if !failures.isEmpty {
                let message = failures.joined(separator: "\n")
                if written.isEmpty { throw SocialExportPlan.Failure(message: message) }
                presentNotice("Some formats were not exported", message)
            }
            return .socialExport(urls: written)
        }
    }

    func startTrimSuggestion(video: VideoRecord) {
        jobs.start(.suggestTrim, title: "Suggest Trim — \(video.filename)", project: activeProject,
                   profileGeneration: profileGeneration, subjectID: String(video.id)) { [self] log in
            let suggestion = try await suggestTrim(for: video, log: log)
            return .trim(start: suggestion.start, end: suggestion.end, reason: suggestion.reason,
                         provenance: suggestion.provenance)
        }
    }

    func startModelEvaluation(_ item: ReelModelItem, adopting model: LearnedModelArtifact? = nil) {
        guard let destination = reelModelStore else { return }
        let profile = activeProfile.profileName
        jobs.start(.evaluateReelModel, title: "Evaluate \(item.rawValue)", project: nil,
                   profileGeneration: profileGeneration, subjectID: item.rawValue) { [self] log in
            if let model {
                let source = LearnedLibrary(profile: profile).directory.appendingPathComponent(model.contributor)
                    .appendingPathComponent("models/\(model.item.filename)-v\(model.version).\(model.item.artifactExtension)")
                try await AppJobWork.run { try model.adopt(from: source, to: destination) }
            }
            try Task.checkCancellation()
            log("Evaluating against this profile’s examples…")
            let report = try await evaluateReelModel(item)
            log(report.summary)
            return nil
        }
    }

    func startPublishingLessons() {
        let profile = activeProfile
        let benchmarks = igBenchmarks
        jobs.start(.publishLessons, title: "Publish AI Lessons", project: nil,
                   profileGeneration: profileGeneration, subjectID: profile.profileName) { [self] log in
            log("Publishing learned preferences…")
            try await googleDrive.publishLearned(profile: profile, benchmarks: benchmarks)
            log("Published AI Lessons.")
            return nil
        }
    }

    func startTranscriptAnalysis(video: VideoRecord) {
        guard let database else { return }
        let settings = podcastEditingSettings
        jobs.start(.transcriptAnalysis, title: "Analyze Transcript — \(video.filename)", project: activeProject,
                   profileGeneration: profileGeneration, subjectID: String(video.id)) { log in
            let original = try await database.fetchTranscripts(videoID: video.id).filter { !$0.isTranslation }
            let transcriptionKey = original.first?.transcriptionKey
            let people = try await database.fetchVideoPeople(videoID: video.id)
            let scenes = try await database.fetchScenes(includeExcluded: true).filter { $0.videoID == video.id }
            log("Finding topics, pauses, and filler…")
            let (features, proposals, topics) = try await AppJobWork.run {
                let segments = original.map { TranscriptSegment(start: $0.startTime, end: $0.endTime, text: $0.text, words: nil) }
                let result = TranscriptFeatureAnalyzer.analyze(
                    segments: segments, videoID: video.id, speakerKeys: people.map(\.key), mediaDuration: video.duration,
                    speakerHints: TranscriptFeatureAnalyzer.speakerHints(scenes: scenes, personKeys: people.map(\.key)),
                    deadAirThreshold: settings.deadAirSeconds, fillerRunThreshold: settings.fillerRunSeconds)
                try Task.checkCancellation()
                // Word-level filler, stutters, false starts and retakes from the timed words.
                let cleanup = TranscriptCleanupProposer.editProposals(rows: original, videoID: video.id,
                                                                      alongside: result.proposals)
                return (result.features, settings.cleanupCutPolicy.applied(to: result.proposals + cleanup),
                        TopicSegmenter.segment(result.features, videoID: video.id))
            }
            try Task.checkCancellation()
            try await database.replaceTranscriptFeatures(videoID: video.id, transcriptionKey: transcriptionKey, features: features, proposals: proposals)
            try await database.replaceTopicRanges(videoID: video.id, transcriptionKey: transcriptionKey, topics: topics)
            log("Created \(topics.count) topics and \(proposals.count) cleanup proposals.")
            return nil
        }
    }
}
