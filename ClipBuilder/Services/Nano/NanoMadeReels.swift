import Foundation

/// Which versions of the reel in Nano are already made as it is now, and how
/// much of the lip sync is already paid for. A finished version keeps a
/// fingerprint of everything that shaped it (`WizardRunSettings.renderFingerprint`);
/// its dubbed lines are compared with the transcript and voices of today,
/// since a first dub is translated while it is made.
nonisolated enum NanoMadeReels {
    static let version = "nano-reel-v1"

    /// The reel as step 4 shows it, or as Generate was asked to make it.
    struct Source: Sendable {
        var video: VideoRecord
        var options: WizardOptions
        var headline: String?
        var clips: [LanguageTarget: [NanoClip]]
        var profile: BrandProfile
        var engine: DubVoiceEngine
        var voices: [String: String]
        var elevenLabs: ElevenLabsSettings
        var lipSyncModel: LipSync.Model
        /// The title's words, and what is typed for them but may not be saved yet.
        var titles: [String]
        var titleTranslations: [String: String]
        /// Dub words the user changed.
        var lineEdits: DubLineEdits.Stored = [:]
    }

    // MARK: Fingerprint

    private struct Clip: Encodable {
        var start: Double
        var end: Double
        var broll: [BRoll]
    }
    /// Card and span ids change by themselves; only what is shown counts.
    private struct BRoll: Encodable {
        var start: Double
        var end: Double
        var sceneID: Int64
        var sceneOffset: Double
        var videoID: Int64?
    }
    private struct Line: Encodable {
        var start: Double
        var end: Double
        var text: String
        var words: String?
        var speaker: String?
    }
    private struct Turn: Encodable {
        var start: Double
        var end: Double
        var cluster: Int
        var side: PodcastSpeakerSide
        var person: String?
        var tile: Int?
    }
    private struct Person: Encodable {
        var key: String
        var name: String
        var portraitAt: Double
        var portraitBox: VideoPersonRecord.PortraitBox?
    }
    private struct Look: Encodable {
        var captions: CaptionStyle
        var captionStyles: [NamedCaptionStyle]?
        var personCaptionStyles: [String: String]?
        var tagStyle: TagStyle?
        var tagStyles: [NamedTagStyle]?
        var textStyles: [NamedTextStyle]?
        var brandName: String
        var logo: File?
        var accentColor: String
        var tagline: String
        var renderSettings: RenderSettings
        var pacing: EditPacing
        var musicVolume: Int?
        var transitions: TransitionSettings?
        var podcast: PodcastEditingPolicy?

        init(_ profile: BrandProfile) {
            captions = profile.captions
            captionStyles = profile.captionStyles
            personCaptionStyles = profile.personCaptionStyles
            tagStyle = profile.tagStyle
            tagStyles = profile.tagStyles
            textStyles = profile.textStyles
            brandName = profile.brandName
            logo = File(profile.logoPath)
            accentColor = profile.accentColor
            tagline = profile.tagline
            renderSettings = profile.defaultRenderSettings
            pacing = profile.defaultPacing
            musicVolume = profile.defaultMusicVolume
            transitions = profile.editing?.transitions
            podcast = profile.editing?.podcast
        }
    }
    private struct File: Encodable {
        var path: String
        var size: UInt64?
        var modified: Date?

        init?(_ path: String?) {
            guard let path, !path.isEmpty else { return nil }
            self.path = (path as NSString).expandingTildeInPath
            let attributes = try? FileManager.default.attributesOfItem(atPath: self.path)
            size = (attributes?[.size] as? NSNumber)?.uint64Value
            modified = attributes?[.modificationDate] as? Date
        }
    }
    private struct Template: Encodable {
        var name: String
        var composition: OverlayComposition
    }
    private struct Evidence: Encodable {
        var language: String
        var recording: String
        var layout: [String?]
        var clips: [Clip]
        var lines: [Line]
        var turns: [Turn]
        var people: [Person]
        var options: WizardOptions
        var headline: String?
        var titles: [String?]
        var templates: [Template]
        var layouts: [ScreenCropLayout]
        var files: [File]
        var look: Look
        var engine: String?
        var elevenLabs: [String]?
        var lipSyncModel: String?
        /// The original keeps its fillers when a dub is made with it.
        var keepsFillers: Bool?
    }

    /// What the stores hold, read once for every language.
    struct Stored: Sendable {
        var recording: String
        var rows: [TranscriptRow]
        var turns: [SpeakerTurn]
        var roster: [VideoPersonRecord]
        var templates: [OverlayTemplate]
        var layouts: [ScreenCropLayout]
        var titleTranslations: [String: String]
    }

    @concurrent
    static func stored(_ source: Source, database: Database) async throws -> Stored {
        Stored(recording: try SourceIdentityCache.shared.fingerprint(of: source.video.url),
               rows: try await database.fetchTranscripts(videoID: source.video.id),
               turns: try await database.fetchSpeakerTurns(videoID: source.video.id),
               roster: try await database.fetchVideoPeople(videoID: source.video.id),
               templates: OverlayTemplateStore.list(), layouts: ScreenCropStore.all(),
               titleTranslations: DubOverlayTranslation.load(DubOverlayTranslation.file(database: database.path)))
    }

    /// Everything one version is made from, except the dub's own words and
    /// voices (`speechIsCurrent`).
    /// `withDub`: whether a dub is made in the same run; nil asks the source.
    static func fingerprint(_ target: LanguageTarget, _ source: Source, _ stored: Stored, withDub: Bool? = nil) throws -> String {
        let clips = (source.clips[target] ?? []).filter(\.isPlayable)
        func played(_ start: Double, _ end: Double) -> Bool { clips.contains { $0.start < end && start < $0.end } }
        var options = source.options
        // Which languages are made together, and the recipe's name and
        // version, do not change this one; what the recipe sets is all here.
        options.dubLanguage = nil
        options.dubLanguages = nil
        options.dubLanguagesFrom = nil
        options.previewLanguage = nil
        options.recipeID = nil
        options.recipeVersion = nil
        options.placedBRoll = nil
        if !options.lipSyncs(target.dubLanguage) { options.lipSync = nil }
        options.lipSyncOff = nil
        // Under a dub only.
        if !target.isDub || options.dubRoomSound == false { options.dubRoomSound = nil }
        let asked = DubDelivery.Asked(context: options.dubContext, expressive: options.dubExpressive, engine: source.engine,
                                      model: source.elevenLabs.model)
        options.dubContext = target.isDub && asked.context ? true : nil
        options.dubExpressive = target.isDub && asked.expressive ? true : nil
        let named = Set([options.fixedOverlayTemplate, options.headlineOverlayTemplate, options.watermarkOverlayTemplate,
                         options.pinnedOverlayTemplate].compactMap { $0?.lowercased() })
        let video = source.video
        let typed = stored.titleTranslations.merging(source.titleTranslations) { $1 }
        let evidence = Evidence(
            // In full: a Mexican and a Spanish dub are two versions.
            language: target.dubLanguage?.lowercased() ?? NanoLanguagePick.key(target), recording: stored.recording,
            layout: [video.videoType, video.podcastLayout, video.podcastSeamX.map { String($0) }, video.podcastTilesJSON],
            clips: clips.map { clip in
                Clip(start: rounded(clip.start), end: rounded(clip.end), broll: (clip.brollCuts ?? []).map {
                    BRoll(start: rounded($0.start), end: rounded($0.end), sceneID: $0.sceneID, sceneOffset: rounded($0.sceneOffset),
                          videoID: $0.videoID)
                })
            },
            lines: stored.rows.filter { !$0.isTranslation && played($0.startTime, $0.endTime) }
                .sorted { ($0.startTime, $0.id) < ($1.startTime, $1.id) }
                .map { Line(start: $0.startTime, end: $0.endTime, text: $0.text, words: $0.wordsJSON, speaker: $0.speakerKey) },
            turns: stored.turns.filter { played($0.start, $0.end) }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
                .map { Turn(start: $0.start, end: $0.end, cluster: $0.cluster, side: $0.resolvedSide, person: $0.personKey, tile: $0.tile) },
            people: stored.roster.sorted { $0.key < $1.key }
                .map { Person(key: $0.key, name: $0.name, portraitAt: $0.portraitAt, portraitBox: $0.portraitBox) },
            options: options, headline: source.headline,
            titles: target.dubLanguage.map { language in
                source.titles.map { typed[DubOverlayTranslation.key(text: $0, language: language)] }
            } ?? [],
            templates: stored.templates.filter { named.contains($0.name.lowercased()) }.sorted { $0.name < $1.name }
                .map { Template(name: $0.name, composition: $0.composition) },
            layouts: stored.layouts,
            files: [options.introBumperPath, options.outroBumperPath].compactMap { File($0) },
            look: Look(source.profile),
            engine: target.isDub ? source.engine.rawValue : nil,
            elevenLabs: target.isDub && source.engine == .elevenLabs
                ? [source.elevenLabs.model, String(source.elevenLabs.stability), String(source.elevenLabs.similarity)] : nil,
            lipSyncModel: options.lipSync == true ? source.lipSyncModel.rawValue : nil,
            keepsFillers: !target.isDub && options.removeFillerWords == true
                && withDub ?? source.clips.keys.contains(where: \.isDub) ? true : nil)
        return try RenderSegmentCache.key(evidence, version: version)
    }

    private static func rounded(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }

    // MARK: The dub's words and voices

    /// What dubbed lines are compared with.
    struct Speech: Sendable {
        var language: String
        var rows: [TranscriptRow]
        var voices: [String: String]
        var engine: DubVoiceEngine
        var elevenLabs: ElevenLabsSettings
        var delivery = DubDelivery.Asked()
        /// Paid takes by id.
        var takes: [String: DubTake]
        /// Those other words have replaced since, still on this Mac.
        var versions: [DubTake] = []
        /// Those with words corrected in Dub Review, newest first.
        var reviews: [DubTake] = []
        /// The engine's voices for the language. A chosen Mac voice of another
        /// language is not used in this one, so it says nothing here.
        var offered: Set<String>
        var lineEdits: DubLineEdits.Stored = [:]
        var turns: [SpeakerTurn] = []
        var speakers: [DubSpeakerOverride] = []
    }

    /// The dub would say the same line today, in the voice its speaker has now.
    static func isCurrent(_ line: DubLine, _ speech: Speech) -> Bool {
        guard let source = line.takeSource else { return false }
        return speech.rows.translations(into: source.language).contains {
            ($0.transcriptionKey ?? "") == source.transcriptionKey
                && abs($0.startTime - source.rowStart) < 0.02 && abs($0.endTime - source.rowEnd) < 0.02
                && isCurrent(line, source: source, row: $0, speech)
        }
    }

    private static func isCurrent(_ line: DubLine, source: DubTakeSource, row: TranscriptRow, _ speech: Speech) -> Bool {
        func same(_ a: String, _ b: String) -> Bool { DubTakeCutter.normalized(a) == DubTakeCutter.normalized(b) }
        // The words the user gives it now are the ones it says.
        let edit = DubLineEdits.key(line).flatMap { DubLineEdits.current($0, translation: row.text, in: speech.lineEdits) }
        guard edit?.text == line.wordsEdit else { return false }
        var speaker = DubPlanning.speaker(of: row, turns: speech.turns)
        // Else those of an earlier Dub Review, as `DubTakeStore.applyingReviews` reads them.
        let reviewed = edit != nil ? [] : speech.reviews.filter {
            $0.source.transcriptionKey == source.transcriptionKey && $0.source.language == source.language
        }
        if let take = reviewed.first(where: { $0.source.rowStart == line.sourceStart && $0.source.rowEnd == line.sourceEnd }) {
            guard same(take.text, line.text) else { return false }
            speaker = take.speakerKey
        } else if let take = reviewed.first(where: { $0.source.rowStart == source.rowStart && $0.source.rowEnd == source.rowEnd }) {
            // A cut sentence keeps the words heard in its clip.
            let says = if let cut = line.cut {
                cut.isCut ? line.plannedText.map { same($0, line.text) } ?? true : same(line.text, take.text)
            } else {
                same(line.text, DubTakeCutter.text(take.text, rowStart: source.rowStart, rowEnd: source.rowEnd, start: line.sourceStart,
                                                   end: line.sourceEnd, words: same(row.text, take.text) ? source.words : nil))
            }
            guard says else { return false }
            speaker = take.speakerKey
        } else {
            // Words given in the review of that one reel are not remembered without a take.
            guard same(row.text, source.text), line.plannedText.map({ same($0, line.text) }) ?? true else { return false }
        }
        speaker = speech.speakers.first {
            $0.transcriptionKey == source.transcriptionKey && $0.language == source.language
                && $0.rowStart == source.rowStart && $0.rowEnd == source.rowEnd
        }?.speakerKey ?? speaker
        guard speaker == line.speakerKey else { return false }
        let engine: DubVoiceEngine = ElevenLabsVoices.isElevenLabs(line.voice) ? .elevenLabs : SiriDubVoices.isSiri(line.voice) ? .siri : .mac
        guard engine == speech.engine, engine != .elevenLabs || DubDelivery.matches(line, speech.delivery) else { return false }
        if let chosen = speech.voices[line.speakerKey], chosen != line.voice,
           speech.engine == .elevenLabs || speech.offered.contains(chosen) { return false }
        if let id = line.takeID {
            // Another ElevenLabs model or setting says it anew.
            guard let asked = DubTakeStore.requestSource(line),
                  let said = ([speech.takes[id]].compactMap { $0 } + speech.versions.filter { $0.id == id }).first(where: {
                      $0.model == speech.elevenLabs.model && $0.settingsHash == DubTake.settingsHash(speech.elevenLabs.saying(line))
                          // Its take may say other words by now.
                          && same($0.text, asked.text)
                  }),
                  // Said again since: another voice, though the words are the same.
                  said.alignment?.reading == line.takeReading else { return false }
        }
        return true
    }

    static func speechIsCurrent(_ document: TimelineDocument, _ speech: Speech) -> Bool {
        // The exact code: voices are made, and paid for, per region.
        func code(_ language: String) -> String { language.replacingOccurrences(of: "_", with: "-").lowercased() }
        guard let dub = document.dub, dub.enabled, code(dub.language) == code(speech.language),
              let lines = document.dubLines, !lines.isEmpty else { return false }
        return lines.allSatisfy { isCurrent($0, speech) }
    }

    // MARK: Lip sync

    /// The stretches of the recording whose lip sync is on this Mac and says
    /// what the dub would say today. `lines` are those of earlier reels: a
    /// take names the lines it holds, whatever reel they were in.
    static func synced(_ takes: [LipSyncTakes.Take], lines: [DubLine], path: String, fingerprint: String, model: LipSync.Model,
                       speech: Speech) -> [ClosedRange<Double>] {
        let path = URL(fileURLWithPath: path).standardizedFileURL.path
        var current: Set<String> = []
        for line in lines where isCurrent(line, speech) {
            if let spoken = LipSyncTakes.identity(line) ?? line.audio { current.insert(spoken) }
        }
        return takes.filter { take in
            take.fingerprint == fingerprint && take.model == model.rawValue && take.sourceEnd > take.sourceStart
                && URL(fileURLWithPath: take.sourcePath).standardizedFileURL.path == path
                && !take.cues.isEmpty && take.cues.allSatisfy { current.contains($0.spoken) }
        }.map { $0.sourceStart...$0.sourceEnd }
    }

    /// Seconds of `clips` still to pay for: a passage is free only when it
    /// was synced from start to end as it is, since other ends are other lines.
    static func owed(_ clips: [NanoClip], synced: [ClosedRange<Double>]) -> Double {
        clips.filter(\.isPlayable).filter { clip in
            !synced.contains { abs($0.lowerBound - clip.start) < 0.02 && abs($0.upperBound - clip.end) < 0.02 }
        }.reduce(0) { $0 + $1.duration }
    }

    // MARK: Looking

    struct Found: Sendable {
        /// The finished version of each language that is made as the reel is now.
        var reels: [LanguageTarget: GeneratedVideoRecord] = [:]
        /// Seconds of lip sync still to pay for, by dub, switched on or not.
        var owed: [LanguageTarget: Double] = [:]
        /// The stretches of the recording it is paid for.
        var synced: [LanguageTarget: [ClosedRange<Double>]] = [:]
    }

    @concurrent
    static func find(_ source: Source, projectID: Int64, database: Database) async throws -> Found {
        let stored = try await stored(source, database: database)
        var result = Found()
        let targets = source.clips.keys.filter { source.clips[$0]?.isEmpty == false }
        var takes: [String: DubTake] = [:]
        var reviews: [DubTake] = [], versions: [DubTake] = []
        var speakers: [DubSpeakerOverride] = []
        if targets.contains(where: \.isDub) {
            let all = try await database.fetchDubTakes(videoID: source.video.id)
            reviews = all.filter(\.edited)
            takes = Dictionary(all.map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
            versions = try await database.fetchDubTakeVersions(videoID: source.video.id)
            speakers = try await database.fetchDubSpeakerOverrides(videoID: source.video.id)
        }
        let turns = DubPlanning.namingTurns(stored.turns, roster: stored.roster)
        let path = source.video.path ?? ""
        let onDisk = targets.contains(where: \.isDub) ? LipSyncTakes.all() : []
        for target in targets {
            try Task.checkCancellation()
            let lipSync = source.options.lipSyncs(target.dubLanguage)
            var speech: Speech?
            if let language = target.dubLanguage {
                let offered: [String] = switch source.engine {
                case .mac: DubSynthesizer.installedVoices(language: language).map(\.identifier)
                case .siri: await SiriDubVoices.readyVoices(language: language).map(\.identifier)
                case .elevenLabs: Array(source.voices.values)
                }
                speech = Speech(language: language, rows: stored.rows, voices: source.voices, engine: source.engine,
                                elevenLabs: source.elevenLabs,
                                delivery: .init(context: source.options.dubContext, expressive: source.options.dubExpressive,
                                                engine: source.engine, model: source.elevenLabs.model),
                                takes: takes, versions: versions, reviews: reviews, offered: Set(offered), lineEdits: source.lineEdits,
                                turns: turns, speakers: speakers)
            }
            var made = try await database.generatedVideos(projectID: projectID, renderFingerprint: fingerprint(target, source, stored))
            // An original made on its own, since its dubs were made already.
            if !target.isDub, source.options.removeFillerWords == true, targets.count > 1 {
                made += try await database.generatedVideos(projectID: projectID,
                                                           renderFingerprint: fingerprint(target, source, stored, withDub: false))
            }
            result.reels[target] = made.first { reel in
                guard FileManager.default.fileExists(atPath: reel.path) else { return false }
                guard let speech else { return true }
                if lipSync, let report = quality(reel)?.lipSync, !report.isComplete, report.remedy != .nothing { return false }
                return document(reel.timelineJSON).map { speechIsCurrent($0, speech) } ?? false
            }
            guard let language = target.dubLanguage, let speech else { continue }
            var ranges: [ClosedRange<Double>] = []
            if !onDisk.isEmpty {
                let lines = try await database.dubbedTimelines(language: language).flatMap { document($0)?.dubLines ?? [] }
                ranges = synced(onDisk, lines: lines, path: path, fingerprint: stored.recording, model: source.lipSyncModel, speech: speech)
            }
            result.synced[target] = ranges
            result.owed[target] = owed(source.clips[target] ?? [], synced: ranges)
        }
        return result
    }

    private static func quality(_ reel: GeneratedVideoRecord) -> ReelQualityReport? {
        reel.qualityJSON.flatMap { try? JSONDecoder().decode(ReelQualityReport.self, from: Data($0.utf8)) }
    }

    private static func document(_ json: String) -> TimelineDocument? {
        try? JSONDecoder().decode(TimelineDocument.self, from: Data(json.utf8))
    }
}
