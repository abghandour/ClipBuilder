import Foundation
import Testing
@testable import Clip_Builder

struct WizardDubTests {
    /// User rule 2026-12-15: captions are in the language heard in each
    /// version. `captionLanguage` is stored for older settings only.
    @Test func effectiveCaptionLanguageIgnoresCaptionLanguage() {
        var options = WizardOptions()
        options.captionLanguage = "en"
        #expect(options.effectiveCaptionLanguage == nil)
        #expect(options.previewCaptionLanguage == nil)
        options.dubLanguage = "  "
        #expect(options.effectiveCaptionLanguage == nil)
        options.captionLanguage = "fr"
        options.dubLanguage = "es"
        #expect(options.effectiveCaptionLanguage == "es")
        #expect(options.previewCaptionLanguage == nil, "previews show the original reel")
    }

    @Test func expressEnglishCaptionsDoNotTranslate() {
        var settings = MiniWizardSettings()
        settings.captions = true
        settings.englishCaptions = true
        var base = WizardOptions()
        base.captionLanguage = "en"
        let step2 = settings.step2Options(base: base.step2)
        #expect(step2.addCaptions == true && step2.captionLanguage == nil)
        let options = settings.previewOptions(profile: BrandProfile(name: "T"), base: base)
        #expect(options.addCaptions && options.captionLanguage == nil)
        #expect(options.effectiveCaptionLanguage == nil && options.previewCaptionLanguage == nil)
        #expect(settings.voiceCaptionLanguage == nil)
    }

    @Test func captionsAlwaysFollowTheDubLanguage() throws {
        var options = WizardOptions()
        #expect(options.effectiveCaptionLanguage == nil)
        options.captionLanguage = "en"
        #expect(options.effectiveCaptionLanguage == nil, "a stored caption language never translates the original")
        options.dubLanguage = ""
        #expect(options.effectiveCaptionLanguage == nil)
        options.dubLanguage = "pt-BR"
        #expect(options.effectiveCaptionLanguage == "pt-BR")
        let step = try JSONDecoder().decode(WizardStep2Options.self, from: JSONEncoder().encode(options.step2))
        #expect(step.dubLanguage == "pt-BR")
        #expect(WizardOptions.merge(step1: options.step1, step2: step).dubLanguage == "pt-BR")
        #expect(try JSONDecoder().decode(WizardStep2Options.self, from: Data("{}".utf8)).dubLanguage == nil)
    }

    @Test func preparedCompositorDocumentKeepsReviewedAbsoluteDubTimes() {
        var document = Fixtures.timelineDocument()
        document.dub = .init(language: "pt-BR")
        document.dubLines = [.init(clipUID: UUID(), speakerKey: "unknown", voice: "stub", text: "Olá",
                                  sourceStart: 2, sourceEnd: 3, start: 0.5, duration: 1)]
        let prepared = WizardEngine.preparedDocument(from: document,
            clipURLs: [URL(fileURLWithPath: "/tmp/extracted.mp4")], transitions: [])
        #expect(prepared.dub == document.dub && prepared.dubLines == document.dubLines)
    }

    @Test func dubLinesBelongToTheirCutNotTheirFile() throws {
        // Cut 0: two pieces of one origin on different feed files.
        var feedA = Fixtures.timelineClip(duration: 3, startTime: 0)
        feedA.videoFile = "/feed-a.mp4"
        feedA.originKey = "cut-0"
        var feedB = Fixtures.timelineClip(duration: 2, startTime: 3)
        feedB.videoFile = "/feed-b.mp4"
        feedB.originKey = "cut-0"
        // Cut 1: a slow replay of the same range of feed A.
        var replay = Fixtures.timelineClip(duration: 6, startTime: 5)
        replay.videoFile = "/feed-a.mp4"
        replay.originKey = "cut-1"
        var document = Fixtures.timelineDocument(clips: [feedA, feedB, replay])
        func line(_ clip: TimelineClip, _ text: String) -> DubLine {
            DubLine(clipUID: clip.uid, speakerKey: "unknown", voice: "stub", text: text,
                    sourceStart: 10, sourceEnd: 11, start: clip.startTime, duration: 1)
        }
        document.dubLines = [line(feedA, "a"), line(feedB, "b"), line(replay, "slow")]
        let byCut = try #require(WizardEngine.dubLinesByCut(document: document, cutCount: 2))
        #expect(byCut[0].map(\.text) == ["a", "b"])
        #expect(byCut[1].map(\.text) == ["slow"])
        #expect(WizardEngine.dubLinesByCut(document: document, cutCount: 3) == nil)
    }

    @Test func languageChoicesPutBrazilianPortugueseAndEnglishFirst() {
        let codes = DubLanguageChoices.languages(voices: [.init(identifier: "fr", language: "fr-FR", name: "French")])
        #expect(codes == ["pt-BR", "en-US", "fr-FR"])
        #expect(DubLanguageChoices.languages(voices: []).prefix(2) == ["pt-BR", "en-US"])
    }
}

extension WizardDubTests {
    @Test func enginePreparesCaptionTranslationInDubLanguage() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        let scene = try #require(try await temp.database.fetchScenes(includeExcluded: true).first)
        try await temp.database.replaceTranscripts(videoID: videoID, transcriptionKey: "caption-dub", language: "en",
            isTranslation: false, segments: [.init(start: 0, end: 2, text: "Hello", words: nil)], provider: "fixture", model: nil)
        let stub = CaptionTranslationStub()
        let engine = WizardEngine(ai: stub.service(), render: RenderEngine(), translateCaptions: { id, rows, target, database in
            #expect(target == "pt-BR")
            try await database.replaceTranscripts(videoID: id, transcriptionKey: "caption-dub", language: target,
                isTranslation: true, segments: rows.map { .init(start: $0.startTime, end: $0.endTime, text: "Olá", words: nil) },
                provider: "fixture", model: nil)
            return rows.count
        })
        var options = WizardOptions(); options.addCaptions = true; options.dubLanguage = "pt-BR"
        try await engine.prepareCaptionTranslations(plan: Fixtures.plan(clips: [Fixtures.planClip(sceneID: scene.id, start: 0, end: 2)]),
            options: options, sceneMap: [scene.id: scene], database: temp.database, emit: { _ in })
        #expect(try await temp.database.hasTranscriptTranslation(videoID: videoID, language: "pt-BR"))
        #expect(stub.calls().isEmpty)
    }
}
