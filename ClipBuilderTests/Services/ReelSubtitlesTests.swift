import Foundation
import Testing
@testable import Clip_Builder

@Suite("Reel subtitles")
struct ReelSubtitlesTests {
    private func word(_ text: String, _ start: Double, _ end: Double) -> TranscriptWord {
        TranscriptWord(word: text, start: start, end: end)
    }

    @Test("a cue ends at a pause, a sentence or two full lines, and never overlaps the next")
    func grouping() {
        let cues = ReelSubtitles.grouped([word("What", 0, 0.4), word("a", 0.4, 0.5), word("kick.", 0.5, 1.2),
                                          word("Huge", 1.3, 1.5), word("Wow", 3, 3.1)])
        #expect(cues.map(\.text) == ["What a kick.", "Huge", "Wow"])
        #expect(cues[1].start == 1.3 && cues[1].end == 2)
        #expect(zip(cues, cues.dropFirst()).allSatisfy { $0.end <= $1.start })
        let long = (0..<40).map { word("wordy", Double($0) * 0.1, Double($0) * 0.1 + 0.1) }
        #expect(ReelSubtitles.grouped(long).allSatisfy { $0.text.split(separator: "\n").count == 2 || $0.text.count <= 42 })
        #expect(ReelSubtitles.grouped(long).flatMap { $0.text.split(whereSeparator: \.isWhitespace) }.count == 40)
    }

    @Test("one video on two tracks says each word once, a repeated word stays")
    func tracks() {
        let line = [word("no", 0, 0.2), word("no", 0.3, 0.5)]
        #expect(ReelSubtitles.grouped(line + line).map(\.text) == ["no no"])
        // Two people at once share a cue instead of overlapping.
        let clash = ReelSubtitles.grouped([word("Stop.", 0, 2), word("Wait", 2.0, 2.02), word("now", 2.8, 3)])
        #expect(zip(clash, clash.dropFirst()).allSatisfy { $0.end <= $1.start && $0.end > $0.start })
    }

    @Test("both formats write their own clock and WebVTT escapes markup")
    func formats() {
        let cues = [ReelSubtitles.Cue(start: 1.5, end: 3.25, text: "R&B <3")]
        #expect(ReelSubtitles.document(cues, format: .srt) == "1\n00:00:01,500 --> 00:00:03,250\nR&B <3\n")
        #expect(ReelSubtitles.document(cues, format: .vtt) == "WEBVTT\n\n00:00:01.500 --> 00:00:03.250\nR&amp;B &lt;3\n")
    }

    @Test("a row without word times shares its span out")
    func untimed() {
        let words = ReelSubtitles.words([.init(start: 2, end: 4, text: "one two", words: nil)])
        #expect(words.map(\.word) == ["one", "two"])
        #expect(words.first?.start == 2 && abs((words.last?.end ?? 0) - 4) < 1e-9)
    }

    /// Two cuts of one video, the second at double speed: words land where
    /// the reel plays them, and what was cut out is not there.
    @Test func wordsFollowTheCuts() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let spoken = [word("alpha", 1, 1.4), word("beta", 5, 5.4), word("gamma", 11, 11.4)]
        try await temp.database.replaceTranscripts(videoID: id, transcriptionKey: "t", language: "en", isTranslation: false,
            segments: [.init(start: 0, end: 12, text: "alpha beta gamma", words: spoken)], provider: "test", model: "test")
        let scene = try #require(try await temp.database.fetchScenes().first { $0.videoID == id })
        func clip(start: Double, source: Double, duration: Double, speed: Double) -> TimelineClip {
            var clip = TimelineClip()
            clip.startTime = start
            clip.duration = duration
            clip.videoFile = scene.videoPath
            clip.sourceStart = source
            clip.speed = speed
            return clip
        }
        var document = TimelineDocument()
        document.videoTrack = [clip(start: 0, source: 0, duration: 3, speed: 1), clip(start: 3, source: 10, duration: 2, speed: 2)]
        let cues = try await ReelSubtitles.cues(document: document, scenes: [scene], duration: 5, transitions: ProfileEditingDefaults().transitions, database: temp.database)
        #expect(cues.map(\.text) == ["alpha", "gamma"])
        #expect(abs((cues.first?.start ?? 0) - 1) < 0.01 && abs((cues.last?.start ?? 0) - 3.5) < 0.01)

        // A dissolve overlaps the cuts, so the second plays earlier in the file.
        var transitions = ProfileEditingDefaults().transitions
        transitions.xfadeDuration = 0.5
        document.videoTrack[1].transIn = "dissolve"
        let joined = try await ReelSubtitles.cues(document: document, scenes: [scene], duration: 4.5, transitions: transitions, database: temp.database)
        #expect(abs((joined.last?.start ?? 0) - 3) < 0.01 && (joined.last?.end ?? 9) <= 4.5)
        // No scene names the file: the video itself does. Nothing is said past the end.
        let byPath = try await ReelSubtitles.cues(document: document, scenes: [], duration: 2, transitions: transitions, database: temp.database)
        #expect(byPath.map(\.text) == ["alpha"])
    }

    /// A dubbed line longer than its cut is heard to its end over the next
    /// clip, once and on time: elsewhere, continuing, a small jump, back, slower, faster.
    @Test func dubRunsPastItsCut() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        let scene = try #require(try await temp.database.fetchScenes().first { $0.videoID == id })
        func clip(start: Double, source: Double, speed: Double = 1) -> TimelineClip {
            var clip = TimelineClip()
            clip.startTime = start
            clip.duration = 3
            clip.videoFile = scene.videoPath
            clip.sourceStart = source
            clip.speed = speed
            return clip
        }
        var transitions = ProfileEditingDefaults().transitions
        transitions.xfadeDuration = 0.5
        // The voice plays on over a dissolve: same words, same times.
        for (next, speed, join) in [(10.0, 1.0, "cut"), (3, 1, "cut"), (3.2, 1, "cut"), (2, 1, "cut"), (3, 0.5, "cut"), (3, 2, "cut"), (10, 1, "dissolve")] {
            var document = TimelineDocument()
            document.videoTrack = [clip(start: 0, source: 0), clip(start: 3, source: next, speed: speed)]
            document.videoTrack[1].transIn = join
            document.dub = DubSettings(language: "es")
            let line = DubLine(clipUID: document.videoTrack[0].uid, speakerKey: "a", voice: "", text: "uno dos tres cuatro cinco",
                               sourceStart: 1, sourceEnd: 3, start: 1, duration: 2.6)
            document.dubLines = [line]
            let cues = try await ReelSubtitles.cues(document: document, scenes: [scene], duration: 6,
                                                    transitions: transitions, database: temp.database)
            #expect(cues.map { $0.text.replacingOccurrences(of: "\n", with: " ") }.joined(separator: " ") == "uno dos tres cuatro cinco")
            #expect(abs((cues.last?.end ?? 0) - 3.6) < 0.05)
        }
    }

    @Test("a folder export never replaces a file that is there")
    func destinations() {
        let folder = URL(fileURLWithPath: "/x"), taken: Set<String> = ["/x/reel-story.mp4", "/x/reel-story-2.mp4"]
        func name(_ suffix: String, _ ext: String) -> String {
            SocialExportPlan.destination(stem: "reel", suffix: suffix, extension: ext, in: folder, exists: { taken.contains($0.path) }).lastPathComponent
        }
        #expect(name("story", "mp4") == "reel-story-3.mp4")
        #expect(name("", "srt") == "reel.srt" && name("pt", "vtt") == "reel-pt.vtt" && name("carousel", "") == "reel-carousel")
    }
}
