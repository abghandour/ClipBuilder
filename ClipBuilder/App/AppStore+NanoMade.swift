import Foundation

/// Step 4: which languages are already made as the reel is now, and what
/// lip sync still costs (`NanoMadeReels`).
extension AppStore {
    /// What the answer depends on. Anything that reads the stores again
    /// (a word, a template, a finished reel) changes it.
    struct NanoMadeKey: Equatable {
        var generation: Int
        var projectID: Int64?
        var videoID: Int64
        var clips: [LanguageTarget: [NanoClip]]
        var settings: NanoSettings
        var added: [String]
        var languages: ProjectLanguages
        var profile: BrandProfile
        var titles: [String: String]
        var words: DubLineEdits.Stored
        var transcript: UUID
        var transcripts: Int
        var templates: UInt64
        var elevenLabs: ElevenLabsSettings
        var lipSync: LipSync.Model
        var reels: [Int64]
        var revision: Int
    }

    func nanoMadeKey(_ video: VideoRecord, picked: [LanguageTarget]) -> NanoMadeKey {
        NanoMadeKey(generation: profileGeneration, projectID: activeProjectID, videoID: video.id,
                    clips: nanoClips(for: picked), settings: nano.settings, added: nano.addedLanguages[video.id] ?? [],
                    languages: projectLanguages, profile: activeProfile, titles: nano.titleTranslations, words: nano.lineEdits,
                    transcript: nano.content.stamp, transcripts: transcriptCountsVersion,
                    templates: AssetCatalogChanges.shared.revision, elevenLabs: settings.ai.elevenLabs ?? ElevenLabsSettings(),
                    lipSync: LipSync.model(settings.ai.lipSync?.model), reels: generatedVideos.map(\.id), revision: nano.madeRevision)
    }

    private func nanoClips(for targets: [LanguageTarget]) -> [LanguageTarget: [NanoClip]] {
        Dictionary(targets.map { ($0, nano.reading($0.dubLanguage).clips) }, uniquingKeysWith: { first, _ in first })
    }

    private func nanoMadeSource(_ video: VideoRecord, settings nanoSettings: NanoSettings, options: WizardOptions, headline: String?,
                                clips: [LanguageTarget: [NanoClip]]) -> NanoMadeReels.Source {
        NanoMadeReels.Source(video: video, options: options, headline: headline, clips: clips, profile: activeProfile,
                             engine: dubEngine, voices: editingDefaults.dubVoices ?? [:],
                             elevenLabs: settings.ai.elevenLabs ?? ElevenLabsSettings(),
                             lipSyncModel: LipSync.model(settings.ai.lipSync?.model),
                             titles: DubOverlayTranslation.translates(options) ? nanoSettings.titleOriginals(design: nanoOverlayDesign(nanoSettings)) : [],
                             titleTranslations: nano.titleTranslations, lineEdits: nano.lineEdits)
    }

    private func nanoOverlayDesign(_ settings: NanoSettings) -> [String] {
        guard settings.bool("fixedOverlayEnabled"),
              let template = OverlayTextFill.template(named: settings.string("fixedOverlayTemplate"), in: OverlayTemplateStore.list())
        else { return [] }
        return WizardFixedOverlay.dynamicTexts(in: template.composition)
    }

    /// Reads which versions are made already, a moment after the last edit.
    func nanoFindMade(_ video: VideoRecord, key: NanoMadeKey) async {
        guard let database, let projectID = activeProjectID, nano.contentVideoID == video.id else { return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        // A title translation just cleared must not come back from the file.
        nano.flushTitleTranslations()
        var options = nanoOptions(nano.settings, video: video)
        options.projectID = projectID
        options.voiceOverBedLevel = nil
        let source = nanoMadeSource(video, settings: nano.settings, options: options, headline: nanoHeadline, clips: key.clips)
        do {
            let found = try await NanoMadeReels.find(source, projectID: projectID, database: database)
            guard !Task.isCancelled, key.generation == profileGeneration else { return }
            nano.made = (key, found)
        } catch {
            guard !Task.isCancelled else { return }
            ErrorLog.record("Nano: could not look for finished versions", error.localizedDescription)
        }
    }

    /// The versions made as the reel is now; none while that is being read.
    func nanoMadeReels(_ key: NanoMadeKey) -> [LanguageTarget: GeneratedVideoRecord] {
        guard let made = nano.made, made.key == key else { return [:] }
        return made.found.reels
    }

    /// Seconds of lip sync still to pay for in all of `dubs`; nil until known.
    /// A title or look being edited does not change it.
    /// `languages` narrows it to those dubs.
    func nanoLipSyncOwed(_ key: NanoMadeKey, languages: [LanguageTarget]? = nil) -> Double? {
        guard let made = nano.made, made.key.generation == key.generation, made.key.videoID == key.videoID, made.key.clips == key.clips,
              made.key.lipSync == key.lipSync, made.key.elevenLabs == key.elevenLabs, made.key.transcript == key.transcript, made.key.words == key.words,
              made.key.profile.editing == key.profile.editing, !made.found.owed.isEmpty else { return nil }
        guard let languages else { return made.found.owed.values.reduce(0, +) }
        let owed = languages.filter(\.isDub).map { made.found.owed[$0] }
        return owed.contains(nil) ? nil : owed.compactMap(\.self).reduce(0, +)
    }

    func nanoWatchMade(_ reel: GeneratedVideoRecord, video: VideoRecord) {
        if !nano.finished.contains(where: { $0.id == reel.id }) {
            // Its other languages come along, for the switch above the player.
            let group = generatedVideos.filter { $0.id != reel.id && reel.languageGroupID != nil && $0.languageGroupID == reel.languageGroupID }
            nano.finished = [reel] + group + nano.finished.filter { known in !group.contains { $0.id == known.id } }
            for made in [reel] + group { nano.finishedVideoIDs[made.id] = video.id }
        }
        nanoWatch(reel.id)
    }

    // MARK: Remembering what a reel was made from

    /// Taken when the reel starts, so an edit made while it renders counts as one.
    func nanoMadeSnapshot(_ request: NanoReelRequest, options: WizardOptions) -> NanoMadeSnapshot? {
        guard let database else { return nil }
        let targets = request.targets ?? nanoLanguageTargets(options, video: request.video)
        let clips = Dictionary(targets.map { ($0, request.passages?[NanoLanguagePick.key($0)] ?? request.clips) },
                               uniquingKeysWith: { first, _ in first })
        let source = nanoMadeSource(request.video, settings: request.settings, options: options, headline: request.headline, clips: clips)
        return NanoMadeSnapshot(source: source, stored: Task { try? await NanoMadeReels.stored(source, database: database) },
                                database: database, generation: profileGeneration, titleEdits: nano.titleEdits)
    }

    func nanoRememberMade(_ reels: [GeneratedVideoRecord], _ snapshot: NanoMadeSnapshot) async {
        // Told again once the critique is in; the first time says it all.
        let reels = reels.filter { snapshot.remembered.insert($0.id).inserted }
        guard !reels.isEmpty, var stored = await snapshot.stored.value else { return }
        let database = snapshot.database
        let file = DubOverlayTranslation.file(database: database.path)
        // The title's words as the render left them: translated by it, or
        // changed in its Dub Review.
        stored.titleTranslations = await Task.detached { DubOverlayTranslation.load(file) }.value
        // With another profile open, nothing tells which title edits came since.
        let titleEdits = snapshot.generation == profileGeneration ? nano.titleEdits : nil
        var source = snapshot.source
        source.titleTranslations = [:]
        for reel in reels {
            let dub = source.clips.keys.first { target in
                target.dubLanguage.map { LanguageTarget.sameCode($0, reel.language ?? "") } ?? false
            }
            let target = dub ?? .native
            // A title typed over while the reel rendered is not the one it shows.
            if let language = target.dubLanguage, source.titles.contains(where: {
                let title = DubOverlayTranslation.key(text: $0, language: language)
                return titleEdits == nil || titleEdits?[title] != snapshot.titleEdits[title]
            }) { continue }
            guard source.clips[target] != nil, let key = try? NanoMadeReels.fingerprint(target, source, stored) else { continue }
            do { try await database.saveRenderFingerprint(key, generatedVideoID: reel.id) }
            catch { ErrorLog.record("Nano: could not remember what a reel was made from", error.localizedDescription) }
        }
        guard snapshot.generation == profileGeneration else { return }
        // The title words the render translated show in step 4.
        nanoLoadTitleTranslations()
        nano.madeRevision += 1
    }
}

final class NanoMadeSnapshot {
    let source: NanoMadeReels.Source
    let stored: Task<NanoMadeReels.Stored?, Never>
    /// The profile the reel belongs to, whichever is open when it is done.
    let database: Database
    let generation: Int
    let titleEdits: [String: Int]
    var remembered: Set<Int64> = []

    init(source: NanoMadeReels.Source, stored: Task<NanoMadeReels.Stored?, Never>, database: Database, generation: Int, titleEdits: [String: Int]) {
        self.source = source
        self.stored = stored
        self.database = database
        self.generation = generation
        self.titleEdits = titleEdits
    }
}
