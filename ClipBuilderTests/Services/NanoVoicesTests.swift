import AVFoundation
import Foundation
import Testing
@testable import Clip_Builder

/// Step 4's list of a dub's lines: what is marked, what it costs, and that
/// looking never buys.
@Suite("Nano voices")
struct NanoVoicesTests {
    private func voiced(seconds: Double, rate: Double = 1, stretch: Double = 1, spoken: [Range<Double>] = []) -> DubLine {
        var line = DubLine(clipUID: UUID(), speakerKey: "alice", voice: "v", text: "So", sourceStart: 0, sourceEnd: 6, start: 0, duration: seconds)
        line.audio = "a.caf"
        line.rate = rate
        line.stretch = stretch
        line.pacing = spoken.isEmpty ? nil : DubPacing(spoken: spoken)
        return line
    }

    @Test func linesAreMarkedByHowTheySound() {
        func found(_ line: DubLine, slot: Double = 6, overlapping: Bool = false) -> NanoVoices.Problem? {
            NanoVoices.problem(line, slot: slot, overlapping: overlapping)
        }
        #expect(found(voiced(seconds: 6, spoken: [0..<6])) == nil)
        #expect(found(voiced(seconds: 4.5, spoken: [0..<6])) == .quiet(1.5))
        // Under a second is a breath.
        #expect(found(voiced(seconds: 5.2, spoken: [0..<6])) == nil)
        // The clip goes on, but the speaker had stopped.
        #expect(found(voiced(seconds: 4, spoken: [0..<4])) == nil)
        // A voice that has to hurry a little is fine.
        #expect(found(voiced(seconds: 6, rate: 1.2)) == nil)
        guard case .rushed(let share)? = found(voiced(seconds: 6, rate: 1.25, stretch: 1.1)) else { Issue.record("not rushed"); return }
        #expect(abs(share - 0.375) < 0.001)
        guard case .over(let seconds)? = found(voiced(seconds: 7, rate: 1.25, stretch: 1.15)) else { Issue.record("not over"); return }
        #expect(abs(seconds - 1) < 0.001)
        #expect(found(voiced(seconds: 7), overlapping: true) == nil)
        var none = voiced(seconds: 2, spoken: [0..<6])
        none.audio = nil
        #expect(found(none) == nil)
        #expect(NanoVoices.message(.quiet(1.31), speaker: "Alice Pereira") == "Alice keeps talking for 1.3 s after this line ends.")
        #expect(NanoVoices.credits(1) == "about 1 credit" && NanoVoices.credits(35) == "about 35 credits")
    }

    /// New words are judged by the voice that says them, not by the estimate.
    @Test func theEditorKnowsTheVoicesPace() {
        let text = String(repeating: "stopped ", count: 14)
        let estimate = NanoPassageCheck.estimatedSeconds(text)
        var line = voiced(seconds: estimate * 0.6)
        line.text = text
        #expect(abs(NanoVoices.pace(line) - 0.6) < 0.001)
        // Sped up to fit: its own pace is slower than what is heard.
        line.rate = 1.25
        #expect(abs(NanoVoices.pace(line) - 0.75) < 0.001)
        let words = NanoDubWords.Line(id: "a", text: text, base: text, original: "", seconds: estimate / 1.35, pace: 0.6)
        #expect(NanoDubWords.fit(text, in: words.seconds) != .fits && words.fit(text) == .fits)
        line.text = "So"
        #expect(NanoVoices.pace(line) == 1)
    }

    @Test func voicesThatOverlapGetTracksOfTheirOwn() {
        func line(_ start: Double, _ seconds: Double) -> DubLine {
            var line = voiced(seconds: seconds)
            line.start = start
            return line
        }
        #expect(NanoDubSound.tracks([line(0, 2), line(1, 3), line(2, 1), line(4, 1)]) == [0, 1, 0, 0])
        #expect(NanoDubSound.tracks([]).isEmpty)
        let tracks = NanoDubSound.Tracks(original: [2], dub: [3, 4])
        func volumes(_ mix: AVAudioMix) -> [Float] {
            mix.inputParameters.map { parameters in
                var start: Float = -1, end: Float = -1
                _ = parameters.getVolumeRamp(for: .zero, startVolume: &start, endVolume: &end, timeRange: nil)
                return start
            }
        }
        #expect(volumes(NanoDubSound.mix(tracks, hearsDub: true)) == [0, 1, 1])
        #expect(volumes(NanoDubSound.mix(tracks, hearsDub: false)) == [1, 0, 0])
    }

    /// The voices land where the lines start, silence before them.
    @Test(.enabled(if: FFmpeg.isAvailable)) func theDubIsLaidAtItsLines() async throws {
        let folder = try TempDirectory()
        try await FFmpeg.run(["-y", "-nostdin", "-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-ar", "48000", "-ac", "1",
                              folder.url.appendingPathComponent("a.caf").path])
        var first = voiced(seconds: 1), second = voiced(seconds: 1 / 1.1, stretch: 1.1)
        first.start = 0.5
        second.start = 2
        let made = try await NanoDubSound.item(picture: nil, lines: [second, first], directory: folder.url)
        #expect(made.tracks.dub.count == 1 && made.tracks.original.isEmpty)
        let asset = made.item.asset
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let sounds = try await track.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping.target)
        #expect(sounds.count == 2)
        #expect(zip(sounds.map(\.start.seconds), [0.5, 2]).allSatisfy { abs($0 - $1) < 0.01 })
        #expect(abs(sounds[1].duration.seconds - 1 / 1.1) < 0.01)
    }

    // MARK: Reading

    private func source(_ video: VideoRecord, rows: [TranscriptRow], settings: DubSettings) -> NanoVoices.Source {
        NanoVoices.Source(clips: [NanoClip(start: 0, end: 4)], video: video, language: "en", rows: rows, edits: [:], settings: settings)
    }

    private func speech(voice: String) -> DubPreparation.Speech {
        // Any speaking here would be a purchase.
        DubPreparation.Speech(voices: { _ in [.init(identifier: voice, language: "en", name: "Alice's clone")] },
                              synthesize: { _, _, _ in Issue.record("spoke while only looking"); throw CancellationError() },
                              duration: { try DubSynthesizer.fileDuration(of: $0) },
                              synthesizeDraft: { _, _, _ in Issue.record("bought a draft while only looking"); throw CancellationError() })
    }

    private func response(_ folder: URL, text: String, frequency: Int = 440) async throws -> Data {
        let audio = folder.appendingPathComponent(UUID().uuidString + ".mp3")
        defer { try? FileManager.default.removeItem(at: audio) }
        try await FFmpeg.run(["-y", "-nostdin", "-f", "lavfi", "-i", "sine=frequency=\(frequency):duration=4", "-c:a", "libmp3lame", audio.path])
        return try JSONSerialization.data(withJSONObject: ["audio_base64": try Data(contentsOf: audio).base64EncodedString()])
    }

    @Test(.enabled(if: FFmpeg.isAvailable)) func lookingNeverBuysAndSaysWhatIsLeft() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let video = try #require(try await temp.database.fetchVideos().first { $0.id == id })
        let voice = "elevenlabs:fixture", text = "one two three four"
        let rows = [
            TranscriptRow(id: 1, videoID: id, language: "pt", isTranslation: false, startTime: 0, endTime: 4, text: "um dois três quatro"),
            TranscriptRow(id: 2, videoID: id, language: "en", isTranslation: true, startTime: 0, endTime: 4, text: text),
        ]
        let settings = DubSettings(language: "en", voices: ["unknown": voice], engine: .elevenLabs)
        let stub = ElevenLabsTransportStub([(200, try await response(temp.directory.url, text: text)),
                                            (200, try await response(temp.directory.url, text: text, frequency: 880))])
        let store = DubTakeStore(settings: { ElevenLabsSettings() }, client: { stub.client() })
        let cache = temp.directory.url.appendingPathComponent("derived")
        func read(_ rows: [TranscriptRow]) async throws -> NanoVoices.Listing {
            try await NanoVoices.read(source(video, rows: rows, settings: settings), speech: speech(voice: voice), database: temp.database,
                                      takeStore: store, directory: cache)
        }
        let before = try await read(rows)
        #expect(before.lines.map(\.text) == [text] && before.missing == 1 && !before.isReady && before.voices == ["Alice's clone"])
        #expect(before.credits == text.count && before.lines[0].credits == text.count && before.lines[0].words != nil)
        #expect(await stub.requests.isEmpty)

        // Its words are there, not translated: they are shown, with a rough price.
        let untranslated = try await read([rows[0]])
        #expect(untranslated.lines.map(\.isTranslated) == [false] && untranslated.lines[0].text == "um dois três quatro" && untranslated.credits > 0)

        // Generate's own line, bought, is the voice the list finds.
        let document = NanoDubWords.document([NanoClip(start: 0, end: 4)], path: video.path)
        let clip = document.videoTrack[0].uid
        var line = try #require(DubPlanning.lines(document: document, rows: [clip: [rows[1]]], turns: [:], settings: settings).first)
        line.voice = voice
        let first = try #require(try await store.audio(for: line, database: temp.database, directory: cache)).line
        #expect(first.takeReading == nil)
        let ready = try await read(rows)
        #expect(ready.isReady && ready.credits == 0 && ready.lines[0].voice?.takeID == first.takeID && ready.lines[0].readings.count == 1)

        // Said again: paid once more, the first voice kept, and free to go back to.
        let again = try #require(try await store.audio(for: line, database: temp.database, directory: cache, again: true)).line
        #expect(await stub.requests.count == 2)
        #expect(again.takeID == first.takeID && again.takeReading != nil)
        #expect(LipSyncTakes.identity(again) != LipSyncTakes.identity(first))
        let two = try await read(rows)
        #expect(two.lines[0].readings.count == 2 && two.lines[0].reading == 1 && two.lines[0].voice?.takeReading == again.takeReading)
        #expect(two.lines[0].voice?.audio != ready.lines[0].voice?.audio)

        // A voice that came from a teammate has no kept copy here: both are still offered.
        try await temp.database.forgetKeptVoices(reading: again.takeReading)
        let shared = try await read(rows)
        #expect(shared.lines[0].readings.count == 2 && shared.lines[0].reading == 1)

        // A document made with the first voice finds that one, and changes nothing.
        let old = try #require(try await store.audio(for: line, database: temp.database, directory: cache, reuseOnly: true, reading: .some(nil)))
        #expect(old.line.takeReading == nil)
        #expect(try await temp.database.fetchDubTakes(videoID: id).first?.alignment?.reading == again.takeReading)

        try await store.use(two.lines[0].readings[0], database: temp.database)
        let back = try await read(rows)
        #expect(back.lines[0].reading == 0 && back.lines[0].readings.count == 2 && back.lines[0].voice?.takeReading == nil)
        let used = try #require(try await store.audio(for: line, database: temp.database, directory: cache)).line
        #expect(LipSyncTakes.identity(used) == LipSyncTakes.identity(first))
        #expect(await stub.requests.count == 2)
    }

    private func paidLine(_ id: Int64, _ text: String, start: Double = 0, end: Double = 4) -> DubLine {
        var line = DubLine(clipUID: UUID(), speakerKey: "unknown", voice: "elevenlabs:fixture", text: text, sourceStart: start, sourceEnd: end,
                           start: 0, duration: end - start)
        line.takeSource = DubTakeSource(videoID: id, transcriptionKey: "", rowStart: 0, rowEnd: 4, language: "en", text: text)
        return line
    }

    /// An older timeline played again finds its own voice and leaves the words said now alone.
    @Test(.enabled(if: FFmpeg.isAvailable)) func anOlderDocumentNeverChangesTheLinesVoice() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let stub = ElevenLabsTransportStub([(200, try await response(temp.directory.url, text: "First")),
                                            (200, try await response(temp.directory.url, text: "First", frequency: 880)),
                                            (200, try await response(temp.directory.url, text: "Second", frequency: 660))])
        let store = DubTakeStore(settings: { ElevenLabsSettings() }, client: { stub.client() })
        let cache = temp.directory.url.appendingPathComponent("derived"), old = paidLine(id, "First")
        let first = try #require(try await store.audio(for: old, database: temp.database, directory: cache))
        let again = try #require(try await store.audio(for: old, database: temp.database, directory: cache, again: true))
        _ = try await store.audio(for: paidLine(id, "Second"), database: temp.database, directory: cache)
        for looking in [true, false] {
            let found = try #require(try await store.audio(for: old, database: temp.database, directory: cache, reuseOnly: looking, reading: .some(nil)))
            #expect(found.line.takeReading == nil)
            let other = try #require(try await store.audio(for: old, database: temp.database, directory: cache, reuseOnly: looking,
                                                           reading: .some(again.line.takeReading)))
            #expect(other.line.takeReading == again.line.takeReading && other.url != found.url)
            #expect(try Data(contentsOf: found.url) == Data(contentsOf: first.url))
        }
        #expect(try await temp.database.fetchDubTakes(videoID: id).map(\.text) == ["Second"])
        #expect(await stub.requests.count == 3)
    }

    /// Made on another Mac, or before voices were kept: what the old words need
    /// is bought beside the line's voice, once.
    @Test(.enabled(if: FFmpeg.isAvailable)) func wordsAnOlderDocumentNeedsAreMadeAside() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let stub = ElevenLabsTransportStub([(200, try await response(temp.directory.url, text: "Second")),
                                            (200, try await response(temp.directory.url, text: "First", frequency: 880))])
        let store = DubTakeStore(settings: { ElevenLabsSettings() }, client: { stub.client() })
        let cache = temp.directory.url.appendingPathComponent("derived")
        _ = try await store.audio(for: paidLine(id, "Second"), database: temp.database, directory: cache)
        let before = try await temp.database.fetchDubTakes(videoID: id)
        let old = try #require(try await store.audio(for: paidLine(id, "First"), database: temp.database, directory: cache, reading: .some(nil)))
        let again = try #require(try await store.audio(for: paidLine(id, "First"), database: temp.database, directory: cache, reading: .some(nil)))
        #expect(old.url == again.url && DubTakeStore.hasAudio(old.url))
        #expect(try await temp.database.fetchDubTakes(videoID: id) == before)
        #expect(await stub.requests.count == 2)
    }

    /// The render fills empty titles; typed ones win, saved before or after it.
    @Test func aRendersTitleNeverReplacesATypedOne() throws {
        let folder = try TempDirectory()
        let file = folder.url.appendingPathComponent("titles.json")
        func entry(_ original: String, _ text: String) -> DubOverlayTranslation.Entry { .init(original: original, language: "es", text: text) }
        let typedEarlier = entry("Fight", "Mi pelea")
        try DubOverlayTranslation.rememberAll([entry("Champion", "El campeón")], file: file)
        try DubOverlayTranslation.rememberAll([entry("Champion", "Campeón"), entry("Fight", "Pelea"), entry("New", "Nuevo")], file: file, filling: true)
        #expect(DubOverlayTranslation.remembered(texts: ["Champion", "Fight", "New"], language: "es", in: DubOverlayTranslation.load(file))
            == ["El campeón", "Pelea", "Nuevo"])
        try DubOverlayTranslation.rememberAll([typedEarlier], file: file)
        #expect(DubOverlayTranslation.remembered(texts: ["Fight"], language: "es", in: DubOverlayTranslation.load(file)) == ["Mi pelea"])
    }

    /// Said again without word times, part of a line could not be cut: the voice there was stays.
    @Test(.enabled(if: FFmpeg.isAvailable)) func aPartSaidAgainWithoutTimesKeepsItsVoice() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let stub = ElevenLabsTransportStub([(200, try await response(temp.directory.url, text: "one two")),
                                            (200, try await response(temp.directory.url, text: "one two", frequency: 880))])
        let store = DubTakeStore(settings: { ElevenLabsSettings() }, client: { stub.client() })
        let cache = temp.directory.url.appendingPathComponent("derived")
        _ = try await store.audio(for: paidLine(id, "one two"), database: temp.database, directory: cache)
        let before = try await temp.database.fetchDubTakes(videoID: id)
        var part = paidLine(id, "two", start: 2)
        part.takeSource?.text = "one two"
        await #expect(throws: (any Error).self) {
            _ = try await store.audio(for: part, database: temp.database, directory: cache, again: true)
        }
        #expect(try await temp.database.fetchDubTakes(videoID: id) == before)
    }

    /// The AI's words are still there to go back to while the transcript's are said.
    @Test func theAIsWordsSurviveTheTranscripts() {
        let edit = DubLineEdits.Edit(text: "AI", base: "T", translated: "AI", usesTranscript: true)
        #expect(!edit.isTyped && !edit.isTranslation)
        #expect(DubLineEdits.current("k", translation: "T", in: ["k": edit]) == nil)
        #expect(DubLineEdits.kept("k", translation: "T", in: ["k": edit]) == "AI")
        #expect(DubLineEdits.kept("k", translation: "Another", in: ["k": edit]) == nil)
        let line = NanoDubWords.Line(id: "k", text: "T", base: "T", original: "", seconds: 2, kept: "AI")
        var draft = NanoWordsDraft(passage: UUID(), language: "en", file: URL(fileURLWithPath: "/tmp/none"), lines: [line])
        draft.texts["k"] = "Mine"
        #expect(draft.changes["k"]??.translated == "AI")
    }

    /// A take saved before voices could be said again reads as the first one.
    @Test func earlierClocksDecode() throws {
        let json = #"{"characters":["a"],"character_start_times_seconds":[0],"character_end_times_seconds":[1]}"#
        let clock = try JSONDecoder().decode(DubTakeAlignment.self, from: Data(json.utf8))
        #expect(clock.isValid && clock.reading == nil)
        // One that only names its voice is no clock.
        #expect(!DubTakeAlignment(characters: [], starts: [], ends: [], reading: "x").isValid)
    }
}

private extension Database {
    func forgetKeptVoices(reading: String?) throws {
        try connection.execute("DELETE FROM dub_take_versions WHERE alignment_json LIKE ?", [.text("%\(reading ?? "none")%")])
    }
}
