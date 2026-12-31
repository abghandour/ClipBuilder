import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

struct DubDeliveryTests {
    private let v4 = { () -> ElevenLabsSettings in var s = ElevenLabsSettings(); s.model = DubDefaults.elevenV4; return s }()

    private func line(_ text: String, videoID: Int64 = 1, row: Double = 0, seconds: Double = 4, speaker: String = "alice") -> DubLine {
        DubLine(clipUID: UUID(), speakerKey: speaker, voice: "elevenlabs:fixture", text: text, sourceStart: row, sourceEnd: row + seconds,
                start: row, duration: seconds,
                takeSource: DubTakeSource(videoID: videoID, transcriptionKey: "t", rowStart: row, rowEnd: row + seconds, language: "en-US", text: text))
    }

    private func asked(context: Bool = false, expressive: Bool = false) -> DubDelivery.Asked {
        .init(context: context, expressive: expressive, engine: .elevenLabs, model: DubDefaults.elevenV4)
    }

    @Test func onlyElevenV4TakesDirections() {
        #expect(DubDelivery.Asked(context: true, expressive: true, engine: .mac, model: DubDefaults.elevenV4).isPlain)
        #expect(DubDelivery.Asked(context: true, expressive: true, engine: .elevenLabs, model: "eleven_multilingual_v2").isPlain)
        var said = line("Hello.")
        said.delivery = DubDelivery(context: true)
        #expect(ElevenLabsSettings().saying(said) == ElevenLabsSettings())
        #expect(DubTake.settingsHash(v4.saying(said)) != DubTake.settingsHash(v4))
        #expect(DubTake.settingsHash(v4.saying(line("Hello."))) == DubTake.settingsHash(v4))
    }

    @Test func aLineHearsWhatIsSaidAroundIt() {
        let lines = DubDelivery.planned([line("First."), line("Question?", row: 4, speaker: "host"), line("Answer.", row: 8)],
                                        asked: asked(context: true), spoken: [:])
        #expect(lines.map(\.delivery?.before) == [nil, "First.", "First. Question?"])
        #expect(lines.map(\.delivery?.after) == ["Question? Answer.", "Answer.", nil])
        // Where it stands in the reel does not make it another voice.
        #expect(Set(lines.map { v4.saying($0).delivery }) == ["context"])
        #expect(DubDelivery.planned(lines, asked: .init(), spoken: [:]).allSatisfy { $0.delivery == nil })
        let long = String(repeating: "word ", count: 50)
        let far = DubDelivery.planned([line(long), line(long, row: 4), line("Now.", row: 8)], asked: asked(context: true), spoken: [:])
        #expect(far[2].delivery?.before == DubTakeCutter.normalized(long))
    }

    @Test func onlyKnownTagsAndNoChangedWords() {
        let text = "He's going to do it, you see?"
        func accepted(_ reply: String, sounds: Bool = true) -> String { DubDelivery.accepted(reply, for: text, allowsSounds: sounds) }
        #expect(accepted("[Laughs] He's going to do it, [curious] you see?") == "[laughs] He's going to do it, [curious] you see?")
        #expect(accepted("[laughs] He's going to do it, [curious] you see?", sounds: false) == "He's going to do it, [curious] you see?")
        #expect(accepted("[gunshot] He's going to do it, you see?") == text)
        #expect(accepted("[laughs] He is going to do it, you see?") == text)
        #expect(accepted("[laughs] He's going [sighs] to do it, [excited] you see?") == "[laughs] He's going [sighs] to do it, you see?")
        #expect(DubDelivery.accepted("[laughs] [inaudible] yes", for: "[inaudible] yes", allowsSounds: true) == "[inaudible] yes")
    }

    @Test func theVoicesClockLosesItsTags() {
        let said = "[laughs] He's in [sighs] now"
        let characters = said.map(String.init), starts = characters.indices.map(Double.init)
        let clean = DubDelivery.untagged(DubTakeAlignment(characters: characters, starts: starts, ends: starts.map { $0 + 1 }, reading: "a"))
        #expect(clean.isValid && clean.characters.joined() == "He's in now" && clean.reading == "a")
        // "now" is still when it was said.
        #expect(DubTakeCutter.wordSpans(clean).last?.lowerBound == Double(said.count - 3))
        #expect(DubDelivery.untagged("yes [laughs]") == "yes")
    }

    @Test func tagsForOtherWordsAreNotSaid() {
        var said = line("Hello there.")
        said.delivery = DubDelivery(expressive: true, spoken: "[laughs] Hello there.")
        #expect(v4.saying(said).delivery == "expressive" && !DubDelivery.matches(said, .init()) && DubDelivery.matches(said, asked(expressive: true)))
        #expect(said.delivery?.tags(for: said.text) == ["laughs"])
        said.text = "Goodbye."
        #expect(said.delivery?.tags(for: said.text) == [])
        #expect(v4.saying(said).delivery == nil && DubDelivery.isPending(said))
        // Reworded in a review, it is not the voice the switch would use.
        #expect(!DubDelivery.matches(said, asked(expressive: true)) && DubDelivery.matches(said, .init()))
        // None fits: it is the plain voice, whatever the switch says.
        said = line("Hello there.")
        said.delivery = DubDelivery(expressive: true, spoken: "Hello there.")
        #expect(v4.saying(said).delivery == nil && DubDelivery.matches(said, .init()) && DubDelivery.matches(said, asked(expressive: true)))
        #expect(!DubDelivery.matches(line("Hello there."), asked(expressive: true)))
    }

    @Test func theAIReadsEveryLineOnceAndLearnsWhereASoundFits() {
        let known = line("Known.", row: 4), tight = line(String(repeating: "many words here ", count: 12), row: 8, seconds: 2)
        let lines = DubDelivery.read([line("Hi."), known, tight, line("Hi.", row: 12)],
                                     stored: [DubDelivery.key("Known.", language: "en-US"): "Known."])
        #expect(lines.map(\.isKnown) == [false, true, false] && lines.map(\.allowsSounds) == [true, true, false])
        let prompt = DubDelivery.prompt(lines, names: ["alice": "Alice"])
        #expect(prompt.contains("1. [Alice] Hi.") && prompt.contains("-. [Alice] Known.") && prompt.contains("2. [Alice, no sounds]")
            && prompt.contains("exactly 2 entries"))
    }

    @Test func tagsAlreadyChosenStay() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("tags.json")
        _ = try DubDelivery.save(["a": "[laughs] a"], file: file)
        #expect(try DubDelivery.save(["a": "a", "b": "b"], file: file) == ["a": "[laughs] a", "b": "b"])
        #expect(DubDelivery.load(file).count == 2)
    }

    private func response(directory: URL, text: String) async throws -> Data {
        let audio = directory.appendingPathComponent(UUID().uuidString + ".mp3")
        defer { try? FileManager.default.removeItem(at: audio) }
        try await FFmpeg.run(["-y", "-nostdin", "-f", "lavfi", "-i", "sine=frequency=440:duration=4", "-c:a", "libmp3lame", audio.path])
        let places = text.indices.enumerated().map { Double($0.offset) * 0.1 }
        return try JSONSerialization.data(withJSONObject: ["audio_base64": try Data(contentsOf: audio).base64EncodedString(),
            "alignment": ["characters": text.map(String.init), "character_start_times_seconds": places,
                          "character_end_times_seconds": places.map { $0 + 0.1 }]] as [String: Any])
    }

    /// Plain, then directed, then plain again: two voices bought, both kept.
    @Test(.enabled(if: FFmpeg.isAvailable))
    func directionsAreSentAndGoingBackIsFree() async throws {
        let temp = try await TempDatabase(), folder = temp.directory.url
        let id = try await temp.seedVideo(), text = "So I lose anyway."
        let stub = ElevenLabsTransportStub([(200, try await response(directory: folder, text: text)),
                                            (200, try await response(directory: folder, text: "[laughs] " + text))])
        let v4 = v4
        let store = DubTakeStore(settings: { v4 }, client: { stub.client() })
        let cache = folder.appendingPathComponent("derived")
        let plain = line(text, videoID: id)
        func planned(_ spoken: DubDelivery.Stored) -> DubLine {
            DubDelivery.planned([line("Before.", videoID: id, row: 20), plain, line("After.", videoID: id, row: 30)],
                                asked: asked(context: true, expressive: true), spoken: spoken)[1]
        }
        func cost(_ line: DubLine) async throws -> Int {
            try await ElevenLabsDubUsage.estimate(lines: [line], voices: [:], database: temp.database, settings: v4, directory: cache).characters
        }
        let first = try #require(try await store.audio(for: plain, database: temp.database, directory: cache))
        // Not asked yet which tags: the plain voice there is does not count.
        let unasked = try await cost(planned([:])), again = try await cost(plain)
        #expect(unasked == text.count && again == 0)
        let silent = DubPreparation.Speech(voices: { _ in [] }, synthesize: { _, _, _ in throw ScriptError.invalid("No voice expected") }, duration: { _ in 1 })
        #expect(try await DubPreparation.made(planned([:]), slot: 5, overlapping: false, speech: silent, database: temp.database,
                                              takeStore: store, directory: cache) == nil)
        let directed = planned([DubDelivery.key(text, language: "en-US"): "[laughs] " + text])
        #expect(try await cost(directed) == text.count + 9)
        #expect(try await store.audio(for: directed, database: temp.database, directory: cache, reuseOnly: true) == nil)
        let second = try #require(try await store.audio(for: directed, database: temp.database, directory: cache))
        #expect(second.url != first.url && second.line.text == text && second.line.takeID != first.line.takeID)
        let both = try await (cost(directed), cost(plain))
        #expect(both.0 == 0 && both.1 == 0)
        #expect(try await store.audio(for: plain, database: temp.database, directory: cache)?.url == first.url)
        #expect(try await store.audio(for: directed, database: temp.database, directory: cache)?.url == second.url)

        let requests = await stub.requests
        #expect(requests.count == 2)
        let bodies = try requests.map { try JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any] ?? [:] }
        try #require(bodies.count == 2)
        #expect(bodies[0]["previous_text"] == nil && bodies[0]["text"] as? String == text)
        #expect(bodies[1]["text"] as? String == "[laughs] " + text && bodies[1]["model_id"] as? String == "eleven_v4")
        #expect(bodies[1]["previous_text"] as? String == "Before." && bodies[1]["next_text"] as? String == "After.")

        // Captions: the words alone, when they are said.
        let take = try #require(try await temp.database.fetchDubTakes(videoID: id).first { $0.id == second.line.takeID })
        #expect(take.text == text)
        var heard = second.line
        heard.duration = 4
        let words = try #require(DubCaptionTiming.words(line: heard, take: take))
        #expect(words.map(\.word) == ["So", "I", "lose", "anyway."] && abs(words[0].start - 0.9) < 0.001)
        // Another voice of the line is offered only among those said the same way.
        let kept = try await temp.database.fetchDubTakeVersions(videoID: id)
        let readings = await DubTakeStore.readings(of: directed, versions: kept, folder: await temp.database.dubTakesDirectory, settings: v4)
        #expect(readings.count == 1 && readings.first?.id == take.id)
    }

    /// New words get their own tags, and the lines around them hear them.
    @Test func linesAreDirectedAgainAfterAReview() async throws {
        var lines = [line("First."), line("Second.", row: 4)]
        lines[1].delivery = DubDelivery(context: true, expressive: true, before: "Old.", spoken: "[laughs] Old words.")
        let v4 = v4, settings = DubSettings(language: "en-US", engine: .elevenLabs, context: true, expressive: true)
        let made = try await DubPreparation.directed(lines, settings: settings, elevenLabs: v4, expressions: { lines in
            Dictionary(uniqueKeysWithValues: lines.map { (DubDelivery.key($0.text, language: "en-US"), "[sighs] " + $0.text) })
        }, log: { _ in })
        #expect(made[1].delivery == DubDelivery(context: true, expressive: true, before: "First.", spoken: "[sighs] Second."))
        // Tags a line came with, from a teammate, stay whatever this Mac would choose.
        let kept = try await DubPreparation.directed(made, settings: settings, elevenLabs: v4, expressions: { lines in
            #expect(DubDelivery.chosen(lines).count == 2)
            return Dictionary(uniqueKeysWithValues: lines.map { (DubDelivery.key($0.text, language: "en-US"), $0.text) })
        }, log: { _ in })
        #expect(kept == made)
        #expect(try await DubPreparation.directed(made, settings: settings, elevenLabs: .init(), expressions: nil, log: { _ in })
            .allSatisfy { $0.delivery == nil })
    }

    /// A plain voice in the cache is never passed off as a directed one.
    @Test func aPlainVoiceIsNotADirectedOne() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let speech = DubPreparation.Speech(voices: { _ in [] }, synthesize: { _, _, _ in URL(fileURLWithPath: "/tmp/plain.caf") },
                                           duration: { _ in 1 }, hasFinalAudio: { _, _ in true })
        let v4 = v4, store = DubTakeStore(settings: { v4 }, client: { throw ScriptError.invalid("No request expected") })
        let lines = DubDelivery.planned([line("Hello.", videoID: id)], asked: asked(context: true), spoken: [:])
        #expect(try await DubPreparation.made(lines[0], slot: 4, overlapping: false, speech: speech, database: temp.database,
                                              takeStore: store, directory: temp.directory.url) == nil)
        let unasked = DubDelivery.planned([line("Hello.", videoID: id)], asked: asked(expressive: true), spoken: [:])
        #expect(try await DubPreparation.made(unasked[0], slot: 4, overlapping: false, speech: speech, database: temp.database,
                                              takeStore: store, directory: temp.directory.url) == nil)
        // No tag fits it: the plain voice is its voice.
        let bare = DubDelivery.planned([line("Hello.", videoID: id)], asked: asked(expressive: true),
                                       spoken: [DubDelivery.key("Hello.", language: "en-US"): "Hello."])
        #expect(try await DubPreparation.made(bare[0], slot: 4, overlapping: false, speech: speech, database: temp.database,
                                              takeStore: store, directory: temp.directory.url) != nil)
        #expect(try await DubPreparation.made(line("Hello.", videoID: id), slot: 4, overlapping: false, speech: speech, database: temp.database,
                                              takeStore: store, directory: temp.directory.url) != nil)
    }
}
