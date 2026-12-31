import Foundation
import Testing
@testable import Clip_Builder

@Suite("Reel speed")
struct ReelSpeedTests {
    private func line(_ start: Double, _ duration: Double, rate: Double = 1, stretch: Double = 1, tight: Bool = false) -> DubLine {
        DubLine(clipUID: UUID(), speakerKey: "a", voice: "v", text: "words", sourceStart: start, sourceEnd: start + duration,
                start: start, duration: duration, rate: rate, stretch: stretch, tight: tight)
    }

    private func speed(at time: Double, _ pieces: [ReelSpeed.Piece]) -> Double {
        pieces.first { time >= $0.start && time < $0.end }?.speed ?? 0
    }

    private func isWhole(_ pieces: [ReelSpeed.Piece], _ duration: Double) -> Bool {
        abs((pieces.first?.start ?? 9)) < 1e-9 && abs((pieces.last?.end ?? 0) - duration) < 1e-9
            && zip(pieces, pieces.dropFirst()).allSatisfy { abs($0.end - $1.start) < 1e-9 }
    }

    @Test func onlySpeedsFromTheMenuCount() {
        #expect(ReelSpeed.valid(nil) == nil && ReelSpeed.valid(1) == nil && ReelSpeed.valid(0.8) == nil && ReelSpeed.valid(.nan) == nil)
        #expect(ReelSpeed.valid(1.3) == 1.2 && ReelSpeed.valid(1.15) == 1.15)
        #expect(ReelSpeed.label(nil) == "Normal" && ReelSpeed.label(1.2) == "1.2×" && ReelSpeed.label(1.05) == "1.05×")
    }

    @Test("the original, with no dub, plays at the chosen speed throughout")
    func original() {
        let pieces = ReelSpeed.pieces(duration: 34, speed: 1.2, cuts: [10, 20])
        #expect(pieces == [.init(start: 0, end: 34, speed: 1.2)])
        #expect(abs(ReelSpeed.seconds(pieces) - 34 / 1.2) < 1e-9)
        #expect(ReelSpeed.pieces(duration: 34, speed: 1).allSatisfy { $0.speed == 1 })
        #expect(ReelSpeed.pieces(duration: 0, speed: 1.2).isEmpty)
    }

    @Test("a rushed line gets only what is left, and no line is ever said faster than chosen or than it was")
    func rushed() {
        // A real English dub: said at 1.106, 1.29, 1.44, 1.01, 1.44 and 1.31 already.
        let lines = [line(0, 4, stretch: 1.106), line(4.2, 5, rate: 1.25, stretch: 1.032), line(9.5, 6, rate: 1.25, stretch: 1.15),
                     line(16, 5, stretch: 1.01), line(21.2, 5, rate: 1.25, stretch: 1.15), line(27, 6, rate: 1.25, stretch: 1.048)]
        for chosen in ReelSpeed.choices {
            let pieces = ReelSpeed.pieces(duration: 34, speed: chosen, lines: lines)
            #expect(isWhole(pieces, 34))
            #expect(pieces.allSatisfy { $0.speed >= 1 && $0.speed <= chosen + 1e-9 })
            for line in lines {
                let said = line.rate * line.stretch
                for step in 0..<20 {
                    let at = line.start + line.duration * (Double(step) + 0.5) / 20
                    #expect(said * speed(at: at, pieces) <= max(said, chosen) + 0.02)
                }
            }
        }
        let pieces = ReelSpeed.pieces(duration: 34, speed: 1.2, lines: lines)
        #expect(ReelSpeed.seconds(pieces) > 34 / 1.2 + 2 && ReelSpeed.seconds(pieces) < 34)
        #expect(speed(at: 18, pieces) > 1.15 && speed(at: 12, pieces) == 1)
    }

    @Test("a line that runs over is left alone, a slowed one takes the whole speed")
    func tightAndSlow() {
        #expect(ReelSpeed.allowed(line(0, 2, tight: true), speed: 1.2) == 1)
        #expect(ReelSpeed.allowed(line(0, 2, rate: 0.9), speed: 1.2) == 1.2)
    }

    @Test("bumpers and slow motion keep their own speed, to the frame")
    func kept() {
        let pieces = ReelSpeed.pieces(duration: 20, speed: 1.2, normal: [0..<3, 17..<20])
        #expect(pieces == [.init(start: 0, end: 3, speed: 1), .init(start: 3, end: 17, speed: 1.2), .init(start: 17, end: 20, speed: 1)])
    }

    @Test("a change falls on a cut between two lines, or is eased out of the faster one")
    func changes() {
        let lines = [line(0, 5), line(6, 5, rate: 1.25, stretch: 1.15)]
        let atCut = ReelSpeed.pieces(duration: 11, speed: 1.2, lines: lines, cuts: [5.7])
        #expect(atCut == [.init(start: 0, end: 5.7, speed: 1.2), .init(start: 5.7, end: 11, speed: 1)])
        let eased = ReelSpeed.pieces(duration: 11, speed: 1.2, lines: lines)
        #expect(isWhole(eased, 11) && eased.count == ReelSpeed.steps + 2)
        #expect(zip(eased, eased.dropFirst()).allSatisfy { $0.speed > $1.speed })
        #expect(eased.last == .init(start: 5.5, end: 11, speed: 1))
    }

    @Test("a short burst between rushed lines is not sped up, a long quiet is")
    func bursts() {
        let rushed = { self.line($0, 4, rate: 1.25, stretch: 1.15) }
        #expect(ReelSpeed.pieces(duration: 9.2, speed: 1.2, lines: [rushed(0), line(4.1, 1), rushed(5.2)]).allSatisfy { $0.speed == 1 })
        let quiet = ReelSpeed.pieces(duration: 14, speed: 1.2, lines: [rushed(0), rushed(10)])
        #expect(isWhole(quiet, 14) && speed(at: 7, quiet) == 1.2 && speed(at: 3.9, quiet) == 1 && speed(at: 10.1, quiet) == 1)
    }

    @Test func aMomentGoesThereAndBack() {
        let pieces = ReelSpeed.pieces(duration: 11, speed: 1.2, lines: [line(0, 5), line(6, 5, rate: 1.25, stretch: 1.15)])
        for time in stride(from: 0.0, through: 11, by: 0.37) {
            #expect(abs(ReelSpeed.unmap(ReelSpeed.map(time, pieces), pieces) - time) < 1e-9)
        }
        #expect(abs(ReelSpeed.map(11, pieces) - ReelSpeed.seconds(pieces)) < 1e-9)
        #expect(ReelSpeed.map(3, []) == 3 && ReelSpeed.unmap(3, []) == 3)
    }

    @Test("a timeline's bumpers, slow clips, cuts and lines are read from it")
    func document() {
        var intro = TimelineClip(), first = TimelineClip(), slow = TimelineClip(), last = TimelineClip()
        (intro.startTime, intro.duration, intro.bumper) = (0, 2, true)
        (first.startTime, first.duration) = (2, 5)
        (slow.startTime, slow.duration, slow.speed) = (7, 3, 0.5)
        (last.startTime, last.duration) = (10, 6)
        var document = TimelineDocument()
        document.videoTrack = [intro, first, slow, last]
        document.dub = DubSettings(language: "en")
        document.dubLines = [line(10, 6, rate: 1.25, stretch: 1.15)]
        let pieces = ReelSpeed.pieces(document: document, speed: 1.2, duration: 16)
        #expect(pieces == [.init(start: 0, end: 2, speed: 1), .init(start: 2, end: 7, speed: 1.2), .init(start: 7, end: 16, speed: 1)])
    }

    @Test func aRushedLineIsNotHurriedAfterAPauseEither() {
        var first = TimelineClip(), pause = TimelineClip(), last = TimelineClip()
        (first.startTime, first.duration) = (0, 5)
        (pause.startTime, pause.duration, pause.hold, pause.pauseGroup) = (5, 3, true, UUID())
        (last.startTime, last.duration) = (8, 12)
        var document = TimelineDocument()
        document.videoTrack = [first, pause, last]
        document.dub = DubSettings(language: "en")
        // Said from 3 to 5, then from 8 to 10.
        document.dubLines = [line(3, 4, rate: 1.25, stretch: 1.15)]
        let pieces = ReelSpeed.pieces(document: document, speed: 1.2, duration: 20)
        #expect(isWhole(pieces, 20))
        #expect([3.1, 4.9, 8.1, 9.9].map { speed(at: $0, pieces) } == [1, 1, 1, 1])
        #expect(speed(at: 18, pieces) == 1.2)
    }

    @Test func aTimelineKeepsItsSpeedAndOldOnesHaveNone() throws {
        var document = TimelineDocument()
        #expect(!String(decoding: try JSONEncoder().encode(document), as: UTF8.self).contains("reel_speed"))
        document.reelSpeed = ReelSpeed(speed: 1.1, pieces: [.init(start: 0, end: 2, speed: 1.1)])
        #expect(try JSONDecoder().decode(TimelineDocument.self, from: try JSONEncoder().encode(document)).reelSpeed == document.reelSpeed)
        var options = WizardOptions()
        let plain = try JSONEncoder().encode(options)
        #expect(!String(decoding: plain, as: UTF8.self).contains("reelSpeed"))
        options.reelSpeed = 1.15
        #expect(try JSONDecoder().decode(WizardOptions.self, from: try JSONEncoder().encode(options)).reelSpeed == 1.15)
        #expect(WizardOptions.merge(step1: options.step1, step2: options.step2).reelSpeed == 1.15)
    }

    /// A flash and a beep together every second: after four speeds and two
    /// eased changes each pair is where `map` says, still together.
    @Test func pictureAndSoundStayTogether() async throws {
        let folder = try TempDirectory()
        let source = folder.url.appendingPathComponent("source.mp4"), output = folder.url.appendingPathComponent("fast.mp4")
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "color=black:s=180x320:r=30:d=40", "-f", "lavfi", "-i",
                              "aevalsrc='if(lt(mod(t,1),0.2),0.5*sin(2*PI*440*t),0)':s=48000:d=40",
                              "-vf", "drawbox=c=white:t=fill:enable='lt(mod(t,1),0.2)'", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", "-shortest", source.path])
        let pieces = ReelSpeed.pieces(duration: 40, speed: 1.2, lines: [line(0, 9), line(10, 9, rate: 1.25, stretch: 1.15), line(20, 9, rate: 1.1), line(30, 9)], cuts: [29.5])
        #expect(Set(pieces.map(\.speed)).count > 3)
        try await ReelSpeed.render(source, pieces: pieces, output: output)
        #expect(abs(await FFmpeg.duration(of: output) - ReelSpeed.seconds(pieces)) < 0.06)

        let sound = folder.url.appendingPathComponent("a.raw"), picture = folder.url.appendingPathComponent("v.raw")
        try await FFmpeg.run(["-y", "-i", output.path, "-map", "0:a", "-ac", "1", "-ar", "8000", "-f", "s16le", sound.path])
        try await FFmpeg.run(["-y", "-i", output.path, "-map", "0:v", "-vf", "scale=2:2,format=gray", "-f", "rawvideo", picture.path])
        let samples = try Data(contentsOf: sound).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        let frames = Array(try Data(contentsOf: picture)).enumerated().filter { $0.offset % 4 == 0 }.map(\.element)
        for second in 1..<39 {
            let expected = ReelSpeed.map(Double(second), pieces)
            let from = Int((expected - 0.3) * 8000)
            let beep = try #require((from..<min(samples.count, from + 4800)).first { abs(Int(samples[$0])) > 3000 })
            #expect(abs(Double(beep) / 8000 - expected) < 0.06, "beep \(second): \(Double(beep) / 8000), expected \(expected)")
            let frame = Int(((expected - 0.3) * 30).rounded(.up))
            let flash = try #require((frame..<min(frames.count, frame + 18)).first { frames[$0] > 128 })
            #expect(abs(Double(flash) / 30 - expected) < 0.05, "flash \(second): \(Double(flash) / 30), expected \(expected)")
        }
    }

    /// One steady tone through every change: a seam would jump.
    @Test func theSoundHasNoSeams() async throws {
        let folder = try TempDirectory()
        let source = folder.url.appendingPathComponent("source.mp4"), output = folder.url.appendingPathComponent("fast.mp4")
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "color=black:s=180x320:r=30:d=12", "-f", "lavfi", "-i",
                              "aevalsrc='0.5*sin(2*PI*200*t)':s=48000:d=12", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", "-shortest", source.path])
        let pieces = ReelSpeed.pieces(duration: 12, speed: 1.2, lines: [line(0, 4), line(4, 4, rate: 1.25, stretch: 1.15), line(8, 4)], cuts: [8])
        try await ReelSpeed.render(source, pieces: pieces, output: output)
        let sound = folder.url.appendingPathComponent("a.raw")
        try await FFmpeg.run(["-y", "-i", output.path, "-map", "0:a", "-ac", "1", "-ar", "48000", "-f", "s16le", sound.path])
        let samples = try Data(contentsOf: sound).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.dropFirst(4800).dropLast(4800)
        // The tone itself moves about 430 from one sample to the next.
        let jump = zip(samples, samples.dropFirst()).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(jump > 200 && jump < 1200, "largest jump \(jump)")
    }

    @Test func aCopyIsNamedAfterItsSpeed() throws {
        let folder = try TempDirectory()
        let reel = folder.url.appendingPathComponent("reel-34s.mp4")
        let first = ReelSpeedCopy.destination(for: reel, speed: 1.2)
        #expect(first.lastPathComponent == "reel-34s-1.2x.mp4")
        try Data().write(to: first)
        #expect(ReelSpeedCopy.destination(for: reel, speed: 1.2).lastPathComponent == "reel-34s-1.2x-2.mp4")
    }

    @Test func subtitlesFollowTheFasterFile() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        try await temp.database.replaceTranscripts(videoID: id, transcriptionKey: "t", language: "en", isTranslation: false,
            segments: [.init(start: 0, end: 12, text: "alpha beta", words: [.init(word: "alpha", start: 1, end: 1.4), .init(word: "beta", start: 6, end: 6.4)])],
            provider: "test", model: "test")
        let scene = try #require(try await temp.database.fetchScenes().first { $0.videoID == id })
        var clip = TimelineClip()
        (clip.duration, clip.videoFile, clip.sourceStart) = (12, scene.videoPath, 0)
        var document = TimelineDocument()
        document.videoTrack = [clip]
        document.reelSpeed = ReelSpeed(speed: 1.2, pieces: ReelSpeed.pieces(duration: 12, speed: 1.2))
        let cues = try await ReelSubtitles.cues(document: document, scenes: [scene], duration: 10,
                                                transitions: ProfileEditingDefaults().transitions, database: temp.database)
        #expect(cues.map(\.text) == ["alpha", "beta"])
        #expect(abs((cues.first?.start ?? 0) - 1 / 1.2) < 0.01 && abs((cues.last?.start ?? 0) - 5) < 0.01)
    }
}
