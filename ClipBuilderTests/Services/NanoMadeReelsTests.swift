import Foundation
import Testing
@testable import Clip_Builder

/// What step 4 says is made already, and what lip sync still costs.
@Suite("Nano finished versions")
struct NanoMadeReelsTests {
    private let voice = ElevenLabsVoices.identifierPrefix + "clone"
    private let clip = NanoClip(start: 10, end: 20)

    private var row: TranscriptRow {
        TranscriptRow(id: 1, videoID: 1, language: "en", isTranslation: true, startTime: 10, endTime: 20, text: "I laugh today.",
                      originalText: nil, wordsJSON: nil, provider: nil, model: nil, speakerKey: "alice")
    }
    private var original: TranscriptRow {
        TranscriptRow(id: 2, videoID: 1, language: "pt", isTranslation: false, startTime: 10, endTime: 20, text: "Eu dou risada hoje.",
                      originalText: nil, wordsJSON: nil, provider: nil, model: nil)
    }

    private func source(_ change: (inout NanoMadeReels.Source) -> Void = { _ in }) -> NanoMadeReels.Source {
        var options = WizardOptions()
        options.dubLanguages = ["en-US"]
        options.lipSync = true
        options.sourceVideoPaths = ["/tmp/fixture.mp4"]
        var source = NanoMadeReels.Source(video: Fixtures.video(), options: options, headline: "Título", clips: [.native: [clip], .dub("en-US"): [clip]],
                                          profile: Fixtures.brand(), engine: .elevenLabs, voices: ["alice": voice],
                                          elevenLabs: ElevenLabsSettings(), lipSyncModel: .sync3, titles: ["Título"],
                                          titleTranslations: ["x": "y"])
        change(&source)
        return source
    }

    private func stored(_ rows: [TranscriptRow]) -> NanoMadeReels.Stored {
        .init(recording: "f", rows: rows, turns: [], roster: [], templates: [], layouts: [], titleTranslations: [:])
    }

    private func key(_ target: LanguageTarget, _ change: (inout NanoMadeReels.Source) -> Void = { _ in }) throws -> String {
        try NanoMadeReels.fingerprint(target, source(change), stored([row, original]))
    }

    @Test func theSameReelIsRecognizedAndAnyChangeIsNot() throws {
        let made = try key(.dub("en-US"))
        // Ids, the other languages and the recipe's version do not change this one.
        #expect(try key(.dub("en-US")) { source in
            source.clips[.dub("en-US")] = [NanoClip(start: 10, end: 20)]
            source.clips[.native] = nil
            source.options.dubLanguages = ["en-US", "es"]
            source.options.recipeVersion = 9
        } == made)
        #expect(try key(.native) != made)
        #expect(try key(.dub("en-US")) { $0.headline = "Outro" } != made)
        #expect(try key(.dub("en-US")) { $0.options.captionStyleID = UUID().uuidString } != made)
        #expect(try key(.dub("en-US")) { $0.profile.accentColor = "#ff0000" } != made)
        #expect(try key(.dub("en-US")) { $0.clips[.dub("en-US")] = [NanoClip(start: 10, end: 19)] } != made)
        #expect(try key(.dub("en-US")) { $0.lipSyncModel = .standard } != made)
        #expect(try key(.dub("en-US")) {
            $0.titleTranslations[DubOverlayTranslation.key(text: "Título", language: "en-US")] = "Title"
        } != made)
    }

    @Test func aFirstDubsNewTranslationIsNotAChangeButTheOriginalsWordsAre() throws {
        let made = try NanoMadeReels.fingerprint(.dub("en-US"), source(), stored([original]))
        #expect(try key(.dub("en-US")) == made)
        var corrected = original
        corrected.text = "Eu dou risada agora."
        #expect(try NanoMadeReels.fingerprint(.dub("en-US"), source(), stored([row, corrected])) != made)
    }

    /// Room sound makes another dub, never another original; off is as before it was there.
    @Test func roomSoundIsAnotherDubOnly() throws {
        #expect(try key(.dub("en-US")) { $0.options.dubRoomSound = true } != key(.dub("en-US")))
        #expect(try key(.dub("en-US")) { $0.options.dubRoomSound = false } == key(.dub("en-US")))
        #expect(try key(.native) { $0.options.dubRoomSound = true } == key(.native))
    }

    /// How a dub is said makes another one, only where the voice takes it.
    @Test func deliveryIsAnotherDubOnlyWithElevenV4() throws {
        func said(_ target: LanguageTarget, model: String, on: Bool) throws -> String {
            try key(target) { $0.engine = .elevenLabs; $0.elevenLabs.model = model; $0.options.dubExpressive = on; $0.options.dubContext = on }
        }
        #expect(try said(.dub("en-US"), model: "eleven_v4", on: true) != said(.dub("en-US"), model: "eleven_v4", on: false))
        #expect(try said(.dub("en-US"), model: "eleven_multilingual_v2", on: true) == said(.dub("en-US"), model: "eleven_multilingual_v2", on: false))
        #expect(try said(.native, model: "eleven_v4", on: true) == said(.native, model: "eleven_v4", on: false))
    }

    /// Switched off for this dub or off in the recipe: the same reel.
    @Test func lipSyncSwitchedOffIsAnotherReel() throws {
        let off = try key(.dub("en-US")) { $0.options.lipSyncOff = ["en"] }
        #expect(try off != key(.dub("en-US")))
        #expect(try off == key(.dub("en-US")) { $0.options.lipSync = nil })
        #expect(try key(.dub("en-US")) { $0.options.lipSyncOff = ["es"] } == key(.dub("en-US")))
    }

    /// Its dubs were made before: the original made alone cuts its fillers.
    @Test func anOriginalMadeAloneIsToldApart() throws {
        func made(_ withDub: Bool?, alone: Bool = false) throws -> String {
            try NanoMadeReels.fingerprint(.native, source {
                $0.options.removeFillerWords = true
                if alone { $0.clips[.dub("en-US")] = nil }
            }, stored([row, original]), withDub: withDub)
        }
        #expect(try made(false) == made(nil, alone: true))
        #expect(try made(false) != made(nil))
    }

    @Test func lipSyncChoicesDoNotTouchTheOriginal() throws {
        #expect(try key(.native) == key(.native) { $0.lipSyncModel = .standard; $0.engine = .mac; $0.options.lipSync = nil })
    }

    // MARK: The dub

    private func document(_ change: (inout TimelineDocument) -> Void = { _ in }) -> TimelineDocument {
        var piece = TimelineClip()
        piece.videoFile = "/tmp/fixture.mp4"
        piece.duration = 10
        piece.sourceStart = 10
        piece.sourceEnd = 20
        var line = DubLine(clipUID: piece.uid, speakerKey: "alice", voice: voice, text: "I laugh today.", sourceStart: 10, sourceEnd: 20,
                           start: 0, duration: 9)
        line.audio = "a.caf"
        line.takeID = "take"
        line.takeSource = DubTakeSource(videoID: 1, transcriptionKey: "", rowStart: 10, rowEnd: 20, language: "en", text: "I laugh today.")
        var document = TimelineDocument()
        document.videoTrack = [piece]
        document.dub = DubSettings(language: "en-US")
        document.dub?.enabled = true
        document.dubLines = [line]
        change(&document)
        return document
    }

    private func speech(_ change: (inout NanoMadeReels.Speech) -> Void = { _ in }) -> NanoMadeReels.Speech {
        let settings = ElevenLabsSettings()
        let take = DubTake(id: "take", source: DubTakeSource(videoID: 1, transcriptionKey: "", rowStart: 10, rowEnd: 20, language: "en", text: ""),
                           speakerKey: "alice", text: "I laugh today.", voice: voice, model: settings.model, settingsHash: DubTake.settingsHash(settings),
                           audioFile: "", alignment: nil, edited: false)
        var speech = NanoMadeReels.Speech(language: "en-US", rows: [row, original], voices: ["alice": voice], engine: .elevenLabs, elevenLabs: settings,
                                          takes: ["take": take], offered: [voice])
        change(&speech)
        return speech
    }

    @Test func aDubIsCurrentWhileItsWordsAndVoicesAre() {
        #expect(NanoMadeReels.speechIsCurrent(document(), speech()))
        #expect(!NanoMadeReels.speechIsCurrent(document(), speech { $0.rows[0].text = "I laughed." }))
        #expect(!NanoMadeReels.speechIsCurrent(document(), speech { $0.voices["alice"] = "elevenlabs:other" }))
        #expect(!NanoMadeReels.speechIsCurrent(document(), speech { $0.elevenLabs.model = "eleven_v9" }))
        #expect(!NanoMadeReels.speechIsCurrent(document(), speech { $0.engine = .mac }))
        #expect(!NanoMadeReels.speechIsCurrent(document { $0.dubLines = [] }, speech()))
    }

    /// The same words in another voice are another dub, and another lip sync.
    @Test func aLineSaidAgainIsNewSpeech() {
        func said(_ reading: String?) -> DubTakeAlignment { .init(characters: [], starts: [], ends: [], reading: reading) }
        let again = speech {
            $0.versions = [$0.takes["take"]!]
            $0.takes["take"]?.alignment = said("b")
        }
        #expect(!NanoMadeReels.speechIsCurrent(document(), again))
        #expect(NanoMadeReels.speechIsCurrent(document { $0.dubLines?[0].takeReading = "b" }, again))
        #expect(!NanoMadeReels.speechIsCurrent(document { $0.dubLines?[0].takeReading = "b" }, speech()))
    }

    /// Words changed in Nano make a dub stale; the dub that says them is current.
    @Test func wordsTheUserChangedAreNewSpeech() {
        let key = DubLineEdits.key(videoID: 1, rowStart: 10, rowEnd: 20, language: "en", cut: nil)
        let edited = speech { $0.takes["take"]?.text = "I laugh."; $0.lineEdits = [key: .init(text: "I laugh.", base: "I laugh today.")] }
        #expect(!NanoMadeReels.speechIsCurrent(document(), edited))
        // The paid take says something else by now: what it said before is gone.
        #expect(!NanoMadeReels.speechIsCurrent(document(), speech { $0.takes["take"]?.text = "Hi all." }))
        let made = document { $0.dubLines?[0].text = "I laugh."; $0.dubLines?[0].wordsEdit = "I laugh." }
        #expect(NanoMadeReels.speechIsCurrent(made, edited))
        #expect(!NanoMadeReels.speechIsCurrent(made, speech()))
    }

    /// Words corrected in Dub Review are what a dub says from then on.
    @Test func aDubReviewCorrectionIsNewSpeech() {
        let corrected = speech {
            $0.takes["take"]?.text = "I am laughing today."
            // Newest first: an older correction with another voice does not count.
            var older = $0.takes["take"]
            older?.id = "older"; older?.text = "I was laughing."
            $0.reviews = [$0.takes["take"], older].compactMap(\.self)
        }
        #expect(!NanoMadeReels.speechIsCurrent(document(), corrected))
        // The reel it was corrected in, and the next one.
        #expect(NanoMadeReels.speechIsCurrent(document { $0.dubLines?[0].text = "I am laughing today." }, corrected))
        #expect(NanoMadeReels.speechIsCurrent(document {
            $0.dubLines?[0].text = "I am laughing today."; $0.dubLines?[0].takeSource?.text = "I am laughing today."
        }, corrected))
    }

    @Test func anotherSpeakerEngineOrRegionIsNewSpeech() {
        #expect(!NanoMadeReels.speechIsCurrent(document(), speech { $0.rows[0].speakerKey = "bob" }))
        #expect(!NanoMadeReels.speechIsCurrent(document(), speech {
            $0.speakers = [.init(transcriptionKey: "", rowStart: 10, rowEnd: 20, language: "en", speakerKey: "bob")]
        }))
        #expect(!NanoMadeReels.speechIsCurrent(document(), speech { $0.language = "en-GB" }))
        let mac = document { $0.dubLines?[0].voice = "com.apple.voice.Ava"; $0.dubLines?[0].takeID = nil }
        #expect(NanoMadeReels.speechIsCurrent(mac, speech { $0.engine = .mac; $0.voices = [:] }))
        #expect(!NanoMadeReels.speechIsCurrent(mac, speech { $0.engine = .siri; $0.voices = [:] }))
    }

    @Test func regionsAndFillersAreTwoVersions() throws {
        func dub(_ code: String) throws -> String { try key(.dub(code)) { $0.clips = [.dub(code): [clip]] } }
        #expect(try dub("es-MX") != dub("es-ES"))
        let alone = try key(.native) { $0.options.removeFillerWords = true; $0.clips = [.native: [clip]] }
        #expect(try key(.native) { $0.options.removeFillerWords = true } != alone)
    }

    private func synced(_ document: TimelineDocument, _ speech: NanoMadeReels.Speech, model: LipSync.Model = .sync3) throws -> [ClosedRange<Double>] {
        let request = try #require(LipSyncTakes.requests(document: self.document(), sourcePath: { $0.videoFile }).first)
        let take = LipSyncTakes.Take(key: "k", sourcePath: "/tmp/fixture.mp4", sourceStart: 10, sourceEnd: 20, model: LipSync.Model.sync3.rawValue,
                                     created: .now, cues: request.cues, fingerprint: "f")
        // As it is read back: a saved reel's clips get new ids.
        let saved = try JSONDecoder().decode(TimelineDocument.self, from: JSONEncoder().encode(document))
        return NanoMadeReels.synced([take], lines: saved.dubLines ?? [], path: "/tmp/fixture.mp4", fingerprint: "f", model: model, speech: speech)
    }

    /// Titles, captions, overlays and music never ask for lip sync again.
    @Test func overlaysNeverAskForLipSyncAgain() throws {
        let bare = LipSyncTakes.requests(document: document(), sourcePath: { $0.videoFile })
        #expect(bare.count == 1)
        let dressed = document {
            var title = TextOverlayItem()
            title.text = "A new title"
            $0.textOverlays = [title]
            $0.captionStyleID = UUID().uuidString
            $0.captionPosition = "custom:0.5,0.2"
            $0.framingCamera = "static"
        }
        #expect(LipSyncTakes.requests(document: dressed, sourcePath: { $0.videoFile }) == bare)
        #expect(try synced(dressed, speech()) == [10...20])
    }

    @Test func onlyWhatIsNotSyncedIsOwed() throws {
        let ready = try synced(document(), speech())
        #expect(ready == [10...20])
        #expect(NanoMadeReels.owed([clip], synced: ready) == 0)
        #expect(NanoMadeReels.owed([clip, NanoClip(start: 30, end: 34)], synced: ready) == 4)
        #expect(NanoMadeReels.owed([NanoClip(start: 10, end: 18)], synced: ready) == 8)
        #expect(try synced(document(), speech(), model: .standard).isEmpty)
        #expect(try synced(document(), speech { $0.rows[0].text = "I laughed." }).isEmpty)
        #expect(try synced(document { $0.dubLines = [] }, speech()).isEmpty)
    }

    @Test func theCostSaysWhatIsSaved() {
        #expect(NanoLipSync.caption(owed: 19, total: 34).contains("15 seconds already lip-synced cost nothing"))
    }

    // MARK: Stored with the reel

    @Test func aReelKeepsItsFingerprintUntilItIsDeleted() async throws {
        let temp = try await TempDatabase()
        let project = try await temp.database.createProject(profileName: "One", name: "P")
        let id = try await temp.database.insertGeneratedVideo(path: "/tmp/r.mp4", duration: 1, timelineJSON: "{}", wizardProvider: nil,
            wizardModel: nil, projectID: project, settings: WizardRunSettings(options: WizardOptions()), language: "en-US")
        #expect(try await temp.database.generatedVideos(projectID: project, renderFingerprint: "abc").isEmpty)
        try await temp.database.saveRenderFingerprint("abc", generatedVideoID: id)
        let found = try await temp.database.generatedVideos(projectID: project, renderFingerprint: "abc")
        #expect(found.map(\.id) == [id])
        #expect(AISettingsJSON.decode(WizardRunSettings.self, found.first?.settingsJSON)?.renderFingerprint == "abc")
        #expect(try await temp.database.dubbedTimelines(language: "en-us") == ["{}"])
        try await temp.database.deleteGeneratedVideo(id: id)
        #expect(try await temp.database.generatedVideos(projectID: project, renderFingerprint: "abc").isEmpty)
    }
}
