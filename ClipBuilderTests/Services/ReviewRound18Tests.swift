import Foundation
import Testing
@testable import Clip_Builder

/// Fixes from the 2026-12-17 review of the uncommitted work: Nano B-roll
/// pieces, animated overlays moved clear of faces, emptied title
/// translations, the wizard's stored avoidance and voice-over in recipes.
@Suite("Review round 18 fixes")
struct ReviewRound18Tests {
    private func broll(_ start: Double, _ length: Double, in footageIn: Double = 0) -> NanoReelBRoll {
        NanoReelBRoll(start: start, length: length, footageIn: footageIn, sceneID: 7, videoID: nil, reason: "words")
    }

    @Test func aPassageMovedIntoASpanningBRollSplitsIt() {
        // A 10–20 (reel 0–10), B 40–45 (reel 10–15), C 60–70: B1 spans A and B.
        let a = NanoClip(start: 10, end: 20), b = NanoClip(start: 40, end: 45), c = NanoClip(start: 60, end: 70)
        let across = broll(7, 6)
        let stored = NanoBRollRules.applying([across], to: [a, b, c])
        // C dropped between A and B: the two pieces no longer meet on the reel.
        let moved = [stored[0], stored[2], stored[1]]
        let read = NanoBRollRules.reel(moved)
        #expect(read.count == 2)
        #expect(read[0].id == across.id && read[0].range == 7...10)
        #expect(read[1].id != across.id && read[1].start == 20 && read[1].footageIn == 3)
        // C itself carries none, so moving it asks about nothing.
        #expect(NanoBRollRules.touching(c.id, in: moved).isEmpty)
        // Read again, the second one keeps its id.
        #expect(NanoBRollRules.reel(moved).map(\.id) == read.map(\.id))
    }

    @Test func wordsTakenOutUnderABRollLeaveTwoBRolls() {
        var clip = NanoClip(start: 10, end: 20)
        clip.brollCuts = [BRollCut(start: 12, end: 18, sceneID: 7, sceneOffset: 0, reason: "w", origin: .user)]
        var draft = NanoDraft(clips: [clip])
        draft.removeWords(14...16)
        let left = draft.clips[0].brollCuts ?? [], right = draft.clips[1].brollCuts ?? []
        #expect(left.count == 1 && right.count == 1 && left[0].id != right[0].id)
        let read = NanoBRollRules.reel(draft.clips)
        #expect(read.count == 2)
        #expect(read[1].footageIn == 4)
        // Setting the first leaves the second's footage where it was.
        draft.setBRoll(read[0])
        #expect(NanoBRollRules.reel(draft.clips).last?.footageIn == 4)
    }

    @Test func otherFootageNeverRunsPastItsEnd() {
        let shorter = NanoBRollRules.replacing(broll(2, 4), sceneID: 9, videoID: nil, footageLength: 0.1)
        #expect(shorter.length == 0.1)
    }

    @Test func aSpeakersSecondLineContinuesTheirFirst() {
        let words = (0..<6).map { TranscriptQATrim.Word(id: $0, text: "w\($0)", start: Double($0), end: Double($0) + 0.8) }
        var source = TranscriptQATrim.Transcript()
        source.words = words
        source.lines = [TranscriptQATrim.Line(id: 0, start: 0, end: 3, speaker: "Ana", words: Array(words[0..<3])),
                        TranscriptQATrim.Line(id: 1, start: 3, end: 6, speaker: "Ana", words: Array(words[3...]))]
        let reel = NanoReelTranscript.make([NanoClip(start: 0, end: 6)], source: source)
        #expect(reel.lines.map(\.continuesSpeaker) == [false, true])
    }

    @Test func animatedOverlaysSettleWhereAvoidanceMovedThem() {
        let png = URL(fileURLWithPath: "/tmp/x.png")
        var filters: [String] = []
        RenderBurnIns.append([RenderEngine.ClipOverlay(png: png, x: 0, y: -140, animation: "slide_up"),
                              RenderEngine.ClipOverlay(png: png, x: 60, y: 0, animation: "slide_left")],
                             duration: 4, offset: 0, firstInput: 1, previous: "[v]", output: "[out]", filters: &filters)
        #expect(filters.contains { $0.contains("y='-140+if(") })
        #expect(filters.contains { $0.contains("x='60+if(") })
        // Unmoved pictures draw as before.
        var plain: [String] = []
        RenderBurnIns.append([RenderEngine.ClipOverlay(png: png, x: 0, y: 0, animation: "pop")],
                             duration: 4, offset: 0, firstInput: 1, previous: "[v]", output: "[out]", filters: &plain)
        #expect(plain.contains { $0.contains("y='if(") })
    }

    @Test func anEmptiedTranslationIsForgotten() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dub-texts-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try DubOverlayTranslation.remember(originals: ["Hello"], translations: ["Olá"], language: "pt", file: file)
        #expect(DubOverlayTranslation.remembered(texts: ["Hello"], language: "pt", in: DubOverlayTranslation.load(file)) == ["Olá"])
        try DubOverlayTranslation.remember(originals: ["Hello"], translations: ["  "], language: "pt", file: file)
        #expect(DubOverlayTranslation.load(file).isEmpty)
        // A blank one stored by an older build counts as missing too.
        let key = DubOverlayTranslation.key(text: "Hello", language: "pt")
        #expect(DubOverlayTranslation.remembered(texts: ["Hello"], language: "pt", in: [key: ""]) == nil)
        #expect(NanoLanguagePick.translated("Hello", into: LanguageTarget.dub("pt"), lookup: { _, _ in "" }) == "Hello")
    }

    @Test func theWizardsAvoidanceSwitchesWinOverAPastedSnapshot() throws {
        let suite = "ReviewRound18.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: TextAvoidanceOptions.defaultsKey("avoidNameTags"))
        defaults.set(TextAvoidanceOptions.defaultTolerance, forKey: TextAvoidanceOptions.defaultsKey("avoidToleranceSeconds"))
        var options = WizardOptions()
        // A pasted snapshot stating every switch.
        options.avoidCaptions = true
        options.avoidNameTags = true
        options.avoidToleranceSeconds = 1
        WizardExpressExtras.apply(to: &options, defaults: defaults)
        #expect(options.avoidNameTags == false)
        #expect(options.avoidCaptions == nil && options.avoidToleranceSeconds == nil)
    }

    @Test func voiceOverAtItsDefaultsIsNoRecipeValue() {
        var settings = MiniWizardSettings()
        settings.voiceOverLevel = VoiceOverMixer.defaultBedLevel
        settings.voiceOverInclude = true
        let fields = WizardPresetBridge.wizardFields(from: settings)
        #expect(fields["voiceOverLevel"] == .null && fields["voiceOverInclude"] == .null)
        // Kept in a recipe, so applying it puts the default back.
        let kept = VideoRecipes.recipeFields(fields)
        #expect(kept["voiceOverLevel"] == .null && kept["voiceOverInclude"] == .null)
        // Unknown (never mirrored from the profile): left out, so it round-trips.
        #expect(WizardPresetBridge.wizardFields(from: MiniWizardSettings())["voiceOverLevel"] == nil)
        // A reverted hand change (null) reads as the default.
        let read = WizardPresetBridge.miniSettings(from: ["voiceOverLevel": .null, "voiceOverInclude": .null])
        #expect(read.voiceOverLevel == VoiceOverMixer.defaultBedLevel && read.voiceOverInclude == true)
    }

    @Test func aSpeakerSetBackToTheRunStyleOverridesTheProfile() {
        let styles = CaptionSpeakerOrder.styles(slots: ["speaker1": CaptionSpeakerOrder.runStyle], ordinals: ["ana": 1])
        #expect(styles == ["ana": CaptionSpeakerOrder.runStyle])
        var profile = Fixtures.brand(name: "P")
        let named = NamedCaptionStyle(name: "Big", style: CaptionStyle())
        profile.captionStyles = [named]
        profile.personCaptionStyles = ["ana": named.id.uuidString]
        #expect(profile.speakerCaptionStyles(runStyleID: nil, overrides: styles).isEmpty)
    }

    @Test func aSourceFaceTrackMergesWhatOthersSaved() async throws {
        let database = try await TempDatabase()
        let video = try await database.database.registerVideo(
            hash: "faces", filename: "a.mp4", path: "/a.mp4", duration: 10, width: 1, height: 1, wide: false)
        let first = SourceFaceTrack.Piece(samples: [.init(t: 1, f: [])], range: 0...2)
        let second = SourceFaceTrack.Piece(samples: [.init(t: 9, f: [])], range: 8...10)
        _ = try await database.database.mergeSourceFaceTrack([first], videoID: video, fingerprint: "f")
        let merged = try await database.database.mergeSourceFaceTrack([second], videoID: video, fingerprint: "f")
        #expect(merged.coveredRanges == [0...2, 8...10])
        #expect(SourceFaceTrack.joined([3...5, 0...2, 1...4]) == [0...5])
    }

    @Test func typedTranslationsAreWrittenToTheirOwnProfilesFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nano-titles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fileA = folder.appendingPathComponent("a.json"), fileB = folder.appendingPathComponent("b.json")
        let model = NanoModel()
        model.pendingTitleTranslations = (fileA, [.init(original: "Hi", language: "es", text: "Hola")])
        // A profile switch writes what was typed, to the file it was typed for.
        model.reset(generation: 2)
        #expect(model.pendingTitleTranslations == nil)
        #expect(DubOverlayTranslation.remembered(texts: ["Hi"], language: "es", in: DubOverlayTranslation.load(fileA)) == ["Hola"])
        #expect(DubOverlayTranslation.load(fileB).isEmpty)
        // One read and one write for many entries; the last for a slot wins.
        try DubOverlayTranslation.rememberAll([.init(original: "Hi", language: "fr", text: "Salut"),
                                               .init(original: "Hi", language: "fr", text: "Bonjour"),
                                               .init(original: "Hi", language: "es", text: "")], file: fileA)
        let stored = DubOverlayTranslation.load(fileA)
        #expect(stored[DubOverlayTranslation.key(text: "Hi", language: "fr")] == "Bonjour")
        #expect(stored[DubOverlayTranslation.key(text: "Hi", language: "es")] == nil)
    }

    @Test func aLateWriteNeverReplacesNewerWords() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dub-seq-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        // "H" was typed first; its save was overtaken by "Hi".
        let older = DubOverlayTranslation.Entry(original: "Hi", language: "es", text: "H")
        let newer = DubOverlayTranslation.Entry(original: "Hi", language: "es", text: "Hola")
        try DubOverlayTranslation.rememberAll([newer], file: file)
        try DubOverlayTranslation.rememberAll([older], file: file)
        #expect(DubOverlayTranslation.remembered(texts: ["Hi"], language: "es", in: DubOverlayTranslation.load(file)) == ["Hola"])
    }
}
