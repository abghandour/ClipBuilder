import Foundation
import Testing
@testable import Clip_Builder

@Suite("Mini Wizard memory")
struct MiniWizardMemoryTests {
    @Test func aDraggedFocusFrameIsNotRememberedForTheNextVideo() throws {
        let suite = "FocusFrameMemoryTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = MiniWizardSettings()
        settings.framing = Framing(subject: .speakerFocus, moves: .cuts)
        settings.framing.focusFrame = FreeCropRect(xFrac: 0.37, yFrac: 0, wFrac: 0.26, hFrac: 1)
        _ = settings.remember(profileName: "P", defaults: defaults)
        let restored = MiniWizardSettings.remembered(profile: Fixtures.brand(name: "P"), defaults: defaults)
        #expect(restored.framing.subject == .speakerFocus && restored.framing.moves == .cuts)
        #expect(restored.framing.focusFrame == nil)
        // Memory written by an earlier build still carries one: dropped on read.
        var withFrame = settings.framing
        withFrame.focusFrame = FreeCropRect(xFrac: 0.1, yFrac: 0.1, wFrac: 0.5, hFrac: 0.5)
        defaults.set(withFrame.joined, forKey: MiniWizardMemory.key(for: .framing, profileName: "P"))
        #expect(MiniWizardSettings.remembered(profile: Fixtures.brand(name: "P"), defaults: defaults).framing.focusFrame == nil)
    }

    @Test func framingMigratesOldMemoryOnceAndStaysProfileScoped() throws {
        let suite = "FramingMemoryTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func key(_ field: MiniWizardMemory.Field) -> String {
            MiniWizardMemory.key(for: field, profileName: "Old")
        }
        defaults.set("interview_focus", forKey: key(.cameraFocus))
        defaults.set(0.6, forKey: key(.interviewZoom))
        defaults.set(true, forKey: key(.interviewCuts))
        let converted = MiniWizardSettings.remembered(profile: Fixtures.brand(name: "Old"), defaults: defaults)
        #expect(converted.framing == Framing(subject: .speakerFocus, pullBack: 0.6, moves: .cuts))
        #expect(Framing.split(defaults.string(forKey: key(.framing))) == converted.framing)
        defaults.set("original", forKey: key(.cameraFocus))
        #expect(MiniWizardSettings.remembered(profile: Fixtures.brand(name: "Old"), defaults: defaults).framing == converted.framing)
        #expect(MiniWizardSettings.remembered(profile: Fixtures.brand(name: "New"), defaults: defaults).framing == Framing())
        defaults.set("{}", forKey: key(.framing))
        #expect(MiniWizardSettings.remembered(profile: Fixtures.brand(name: "Old"), defaults: defaults).framing == Framing())
    }

    @Test func everyAnswerHasAStableDistinctProfileKey() {
        let names: Set<String> = ["broll", "includeBRoll", "videoPath", "footageKind", "length", "quality", "preset", "framing", "cameraFocus", "interviewZoom",
            "interviewZoomMoves", "interviewCuts", "interviewPunchIn", "captions", "englishCaptions", "captionPosition", "speakerCaptionPositions", "captionStyleID", "introVideo", "outroVideo", "nameTags", "nameTagContent", "nameTagStyle", "nameTagStyleID", "nameTagPosition", "watermark", "outputMode",
            "overlay", "overlayTemplate", "overlayStart", "overlayDuration", "overlayTexts", "overlayPosition", "overlayEdits", "overlayAvoidOverlap", "introBumper", "outroBumper", "watermarkOverlay", "watermarkOpacity", "transition", "look",
                                  "removeFillerWords", "muteSourceAudio", "music", "musicTrack", "settingsTab", "safeAreaOnly", "safeAreaPlatforms",
                                  "dub", "dubLanguage", "dubLanguages", "dubLanguagesFrom", "lipSync", "dubRoomSound", "dubContext", "dubExpressive", "reelSpeed", "actionOverlays", "pauseOnContact", "pauseOnContactSeconds", "overlayTextLanguage",
                                  "speakerCaptionStyles", "aiModels", "textAvoidance", "nameTagPlacement", "watermarkPosition"]
        #expect(Set(MiniWizardMemory.Field.allCases.map(\.rawValue)) == names)
        for profile in ["First", "First.Second", "Profile with spaces", "عربي"] {
            let keys = MiniWizardMemory.Field.allCases.map { MiniWizardMemory.key(for: $0, profileName: profile) }
            #expect(Set(keys).count == names.count)
            for field in MiniWizardMemory.Field.allCases {
                let key = MiniWizardMemory.key(for: field, profileName: profile)
                #expect(key == "mini.\(profile).\(field.rawValue)")
                #expect(MiniWizardMemory.field(forKey: key, profileName: profile) == field)
                #expect(MiniWizardMemory.field(forKey: key, profileName: "Other") == nil)
            }
        }
        #expect(MiniWizardMemory.field(forKey: "mini.First.Second.length", profileName: "First") == nil)
        #expect(MiniWizardMemory.field(forKey: "mini.First.futureField", profileName: "First") == nil)
        #expect(MiniWizardMemory.field(forKey: "wizard.length", profileName: "First") == nil)
    }

    @Test func keptExchangesStartEmptyAndAreRememberedPerProfileAndVideo() throws {
        let name = "QAKept-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(MiniWizardMemory.qaKept(profileName: "A", videoID: 7, defaults: defaults).isEmpty)
        MiniWizardMemory.saveQAKept([3, 1], profileName: "A", videoID: 7, defaults: defaults)
        #expect(MiniWizardMemory.qaKept(profileName: "A", videoID: 7, defaults: defaults) == [1, 3])
        #expect(MiniWizardMemory.qaKept(profileName: "A", videoID: 8, defaults: defaults).isEmpty)
        #expect(MiniWizardMemory.qaKept(profileName: "B", videoID: 7, defaults: defaults).isEmpty)
        MiniWizardMemory.saveQAKept([], profileName: "A", videoID: 7, defaults: defaults)
        #expect(defaults.object(forKey: MiniWizardMemory.qaKeptKey(profileName: "A", videoID: 7)) == nil)
    }

    @Test func rememberedVideoMustStillBeAnalyzedAndInTheCurrentProjectList() throws {
        var video = Fixtures.video()
        video.analyzedAt = "2026-10-03"
        #expect(MiniWizardMemory.validatedVideoPath(try #require(video.path), videos: [video]) == video.path)
        #expect(MiniWizardMemory.validatedVideoPath(try #require(video.path), videos: []) == "")
        #expect(MiniWizardMemory.validatedVideoPath("/removed.mp4", videos: [video]) == "")
        #expect(MiniWizardMemory.validatedVideoPath("", videos: [video]) == "")
        var other = video
        other.path = "/another.mp4"
        #expect(MiniWizardMemory.validatedVideoPath(try #require(video.path), videos: [other]) == "")
        video.analyzedAt = nil
        #expect(MiniWizardMemory.validatedVideoPath(try #require(video.path), videos: [video, other]) == "")
    }

    @Test func allSettingsRestoreAcrossProfilesUsingTheSameKeyCatalog() throws {
        let suite = "MiniWizardMemoryTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var first = MiniWizardSettings()
        first.quality = .compact
        first.preset = .landscape4K
        first.framing = Framing(subject: .original, fit: .blurredFill, blur: 0.8)
        first.includeBRoll = false
        first.captions = true
        first.speakerCaptionPositions = ["speaker1": "top", "speaker2": "custom:0.5000,0.2500"]
        first.englishCaptions = true
        first.introVideo = true
        first.outroVideo = true
        first.introBumper = "Intros/open.mp4"
        first.outroBumper = "close.mp4"
        first.nameTags = true
        first.nameTagStyleID = UUID().uuidString
        first.watermark = false
        first.watermarkOverlay = "Main"
        first.watermarkOpacity = 0.25
        first.overlay = true
        first.overlayTemplate = "Lower third"
        first.overlayStart = 2.5
        first.overlayDuration = 4
        first.overlayTexts = ["Watch the full fight", ""]
        first.overlayPosition = "custom:0.2000,0.9000"
        first.nameTagPlacement = "custom:0.3000,0.8000"
        first.watermarkPosition = "custom:0.9000,0.1000"
        first.overlayEdits.place(.text(0), at: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.1))
        first.outputMode = .oneReel
        first.transition = "fade"
        first.muteSourceAudio = true
        first.music = true
        first.musicTrack = "Intros/hype.mp3"
        first.dub = true
        first.dubLanguage = "pt-BR"
        first.reelSpeed = 1.15
        first.speakerCaptionStyles = ["speaker1": UUID().uuidString]
        first.aiModels = ["framing": "claude|opus"]
        first.textAvoidance = TextAvoidanceValues(nameTags: false, toleranceSeconds: 2)
        let second = MiniWizardSettings()
        first.remember(profileName: "First", defaults: defaults)
        second.remember(profileName: "Second", defaults: defaults)
        for name in ["First", "Second"] {
            defaults.set("/\(name).mp4", forKey: MiniWizardMemory.key(for: .videoPath, profileName: name))
            defaults.set(MiniWizardFlow.FootageKind.qa.rawValue,
                         forKey: MiniWizardMemory.key(for: .footageKind, profileName: name))
            defaults.set(MiniWizardFlow.Length.fifteen.rawValue,
                         forKey: MiniWizardMemory.key(for: .length, profileName: name))
            for field in MiniWizardMemory.Field.allCases where ![.removeFillerWords, .cameraFocus, .interviewZoom, .interviewZoomMoves, .interviewCuts, .framing, .broll, .includeBRoll, .interviewPunchIn, .captionPosition, .speakerCaptionPositions, .captionStyleID, .nameTagContent, .nameTagStyle, .nameTagStyleID, .nameTagPosition, .overlayTemplate, .overlayDuration, .overlayPosition, .overlayEdits, .introBumper, .outroBumper, .watermarkOverlay, .watermarkOpacity, .musicTrack, .settingsTab, .safeAreaPlatforms, .dubLanguage, .dubLanguages, .dubLanguagesFrom, .actionOverlays, .pauseOnContact, .pauseOnContactSeconds, .overlayTextLanguage, .speakerCaptionStyles, .aiModels, .textAvoidance, .nameTagPlacement, .watermarkPosition, .reelSpeed].contains(field) {
                #expect(defaults.object(forKey: MiniWizardMemory.key(for: field, profileName: name)) != nil)
            }
        }
        #expect(Framing.split(defaults.string(forKey: MiniWizardMemory.key(for: .framing, profileName: "First"))) == first.framing)
        for name in ["First", "Second", "First"] {
            #expect(MiniWizardSettings.remembered(profile: Fixtures.brand(name: name), defaults: defaults)
                == (name == "First" ? first : second))
            #expect(defaults.string(forKey: MiniWizardMemory.key(for: .videoPath, profileName: name)) == "/\(name).mp4")
            #expect(defaults.string(forKey: MiniWizardMemory.key(for: .footageKind, profileName: name)) == "qa")
            #expect(defaults.string(forKey: MiniWizardMemory.key(for: .length, profileName: name)) == "15")
        }
    }
}

extension MiniWizardMemoryTests {
    @Test func brollBatchIdentitySurvivesRelaunchAndIsScopedToItsRun() throws {
        let suite = "MiniBRollMemoryTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = MiniWizardMemory.batchID(profileName: "A", projectID: 1, videoID: 2, kind: .qa, defaults: defaults)
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(MiniWizardMemory.batchID(profileName: "A", projectID: 1, videoID: 2, kind: .qa, defaults: reopened) == first)
        #expect(MiniWizardMemory.batchID(profileName: "B", projectID: 1, videoID: 2, kind: .qa, defaults: defaults) != first)
        #expect(MiniWizardMemory.batchID(profileName: "A", projectID: 3, videoID: 2, kind: .qa, defaults: defaults) != first)
        #expect(MiniWizardMemory.batchID(profileName: "A", projectID: 1, videoID: 2, kind: .transcript, defaults: defaults) != first)
    }
}
