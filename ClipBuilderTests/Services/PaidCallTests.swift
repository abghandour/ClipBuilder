import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

@Suite("Paid work is never lost or bought twice")
struct PaidCallTests {
    @Test func stopWaitsForAPaidAnswer() async throws {
        let saved = Mutex(false)
        let task = Task {
            try await PaidCall.finish {
                try await Task.sleep(for: .milliseconds(150))
                saved.withLock { $0 = true }
            }
        }
        try await Task.sleep(for: .milliseconds(40))
        task.cancel()
        try await task.value
        #expect(saved.withLock { $0 })
    }

    @Test func aPaidAnswerThatNeverComesIsGivenUp() async throws {
        let task = Task { try await PaidCall.finish(grace: .milliseconds(50)) { try await Task.sleep(for: .seconds(60)) } }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func aStoppedJobBuysNothing() async {
        let bought = Mutex(false)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await PaidCall.finish { bought.withLock { $0 = true } }
        }
        _ = await task.result
        #expect(!bought.withLock { $0 })
    }

    @Test func oneHolderPerKeyAndAStoppedWaiterLeaves() async throws {
        let lock = KeyedLock()
        try await lock.acquire("a")
        try await lock.acquire("b")
        let stopped = Task { try await lock.acquire("a") }
        let next = Task { try await lock.acquire("a") }
        try await Task.sleep(for: .milliseconds(30))
        stopped.cancel()
        await #expect(throws: CancellationError.self) { try await stopped.value }
        await lock.release("a")
        try await next.value
        await lock.release("a")
        try await lock.acquire("a")
    }

    @Test func theQuestionNamesThePrice() {
        let kind = PaidAgain.Kind.lipSync(clips: 2, cost: "about $1.20")
        #expect(PaidAgain.title(kind).contains("2 clips"))
        #expect(PaidAgain.message(kind, reason: "Offline.").contains("about $1.20"))
        #expect(!PaidAgain.Kind.unusableLipSync(cost: "").canTryAgain && kind.canTryAgain)
    }

    @Test func wordsTypedHereStayAndTheTeamsOwnAreReplaced() throws {
        let temp = try TempDirectory()
        let file = temp.url.appendingPathComponent("dub_line_edits.json")
        func edit(_ text: String, ai: Bool = false) -> DubLineEdits.Edit { .init(text: text, base: "b", translated: ai ? text : nil) }
        let soon = Date() + 60
        try DubLineEdits.save(["typed": edit("mine"), "ai": edit("machine", ai: true), "gone": edit("x")], file: file)
        try DubLineEdits.save(["gone": nil], file: file)
        try DubLineEdits.receive(["typed": .init(edit: edit("theirs"), at: soon), "ai": .init(edit: edit("theirs"), at: soon),
                                  "new": .init(edit: edit("theirs"), at: soon), "gone": .init(edit: edit("x"), at: Date() - 60)], file: file)
        #expect(DubLineEdits.load(file) == ["typed": edit("mine"), "ai": edit("theirs"), "new": edit("theirs")])
        // What came from the team follows the team, and goes with it.
        try DubLineEdits.receive(["new": .init(edit: nil, at: soon + 1), "typed": .init(edit: nil, at: soon + 1)], file: file)
        #expect(DubLineEdits.load(file) == ["typed": edit("mine"), "ai": edit("theirs")])
    }

    @Test func theTeamsModelsReachThisMac() throws {
        var ai = AIConfig()
        ai.elevenLabs = ElevenLabsSettings(model: "eleven_v4", stability: 0.3, similarity: 0.8, concurrency: 5)
        let team = TeamDubModels(ai)
        let adopted = team.applied(to: AIConfig())
        #expect(adopted.elevenLabs?.model == "eleven_v4" && adopted.elevenLabs?.stability == 0.3)
        #expect(adopted.elevenLabs?.concurrency == ElevenLabsSettings().concurrency)
        var unknown = team
        unknown.lipSync = "sync-99"
        #expect(unknown.applied(to: ai).lipSync?.model == ai.lipSync?.model)
        let routing = ProfileAIRouting(tasks: ["wizard": "claude"])
        #expect(try JSONDecoder().decode(ProfileAIRouting.self, from: Data(#"{"tasks":{"wizard":"claude"}}"#.utf8)) == routing)
    }

    @Test func dubWordsOfBothMacsSurviveTheFirstShare() throws {
        var mine = Fixtures.brand()
        mine.dubWords = [DubWord(term: "raspagem", says: ["en": "sweep"]), DubWord(term: "guarda", says: ["en": "my guard"])]
        var theirs = mine
        theirs.dubWords = nil
        let baseline = try TeamProfileDocument.encode(theirs)
        theirs.dubWords = [DubWord(term: "Guarda", says: ["en": "guard"])]
        let result = try TeamProfileDocument.adopting(TeamProfileDocument.encode(theirs), into: mine, baseline: baseline)
        #expect(result.profile.dubWords?.map(\.term) == ["Guarda", "raspagem"] && !result.replacedLocalEdits)
        // A teammate on an older build never clears the list.
        #expect(try TeamProfileDocument.adopting(baseline, into: mine, baseline: baseline).profile.dubWords == mine.dubWords)
    }

    @Test func voicesPlayTheirFreeSampleFirst() {
        #expect(VoicePreview.caption(hasSamples: true, saysPhrase: false, note: "Uses credits.").contains("free"))
        #expect(VoicePreview.caption(hasSamples: true, saysPhrase: true, note: "Uses credits.").contains("Uses credits."))
        var voice = ElevenLabsVoice(voiceID: "v", name: "V")
        #expect(VoiceSampleCache.sample(of: "elevenlabs:v", in: [voice]) == nil)
        voice.previewURL = "https://example.com/v.mp3"
        #expect(VoiceSampleCache.sample(of: "elevenlabs:v", in: [voice]) != nil)
        #expect(VoiceSampleCache.sample(of: "com.apple.voice", in: [voice]) == nil)
    }
}
