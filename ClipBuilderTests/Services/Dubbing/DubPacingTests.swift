import Foundation
import Testing
@testable import Clip_Builder

/// A dub line shorter than the original is slowed a little and its phrases
/// put where the original's are (December 30, 2026).
struct DubPacingTests {
    private func end(_ plan: (tempo: Double, pieces: [DubPacing.Piece])) -> Double {
        plan.pieces.last.map { $0.at + ($0.to - $0.from) / plan.tempo } ?? 0
    }

    @Test func theOriginalsPausesComeFromItsWords() throws {
        let words = [("a", 9.0, 9.9), ("b", 10.0, 10.5), ("c", 10.6, 11.0), ("d", 12.0, 13.0), ("e", 14.0, 15.0)].map {
            TranscriptWord(word: $0.0, start: $0.1, end: $0.2)
        }
        let pacing = try #require(DubPacing(words: words, start: 10, end: 13.5, speed: 1))
        #expect(pacing.spoken.map(\.lowerBound) == [0, 2] && pacing.spoken.map(\.upperBound) == [1, 3])
        #expect(pacing.voiced == 2 && pacing.span == 3)
        #expect(DubPacing(words: words, start: 10, end: 13.5, speed: 2)?.span == 1.5)
        #expect(DubPacing(words: words, start: 20, end: 30, speed: 1) == nil)
    }

    @Test func aVoiceThatLastsLongEnoughIsLeftAlone() {
        let pacing = DubPacing(spoken: [0..<5])
        #expect(pacing.plan(speech: [0..<4.7], seconds: 4.8) == nil)
        #expect(pacing.plan(speech: [0..<6], seconds: 6) == nil)
        #expect(pacing.plan(speech: [], seconds: 1) == nil)
    }

    @Test func oneShortPhraseIsSlowedAndNeverPastTheLimit() throws {
        let near = try #require(DubPacing(spoken: [0..<10]).plan(speech: [0..<9.4], seconds: 9.5))
        #expect(near.tempo == 0.95 && near.pieces.count == 1 && end(near) <= 10.001)
        let far = try #require(DubPacing(spoken: [0..<3.6]).plan(speech: [0..<2], seconds: 2.1))
        #expect(far.tempo == DubPacing.slowest && end(far) < 2.4)
    }

    @Test func phrasesGoWhereTheOriginalSaysThem() throws {
        // The original pauses for two seconds in the middle; the voice hardly does.
        let plan = try #require(DubPacing(spoken: [0..<3, 5..<8]).plan(speech: [0..<2.9, 3.1..<6], seconds: 6.1))
        #expect(plan.pieces.count == 2)
        let second = try #require(plan.pieces.last)
        // Its first sound, 0.1 s into the piece.
        #expect(abs(second.at + 0.1 / plan.tempo - 5) < 0.15)
        #expect(end(plan) <= 8.001 && end(plan) > 7.5)
    }

    /// However the speech falls, nothing overlaps or runs past the original.
    @Test func piecesNeverOverlapOrRunOver() {
        let originals: [[Range<Double>]] = [[0..<10], [0..<2, 3..<10], [1..<4, 4.5..<6, 9..<10.5], [0.2..<9.5, 10..<10.5]]
        let voices: [[Range<Double>]] = [[0..<4, 4.4..<8], [0..<1, 1.3..<2, 2.4..<7], [0..<3, 6..<9.9], [0..<8.5], [0..<1, 3..<4, 6..<7, 9..<9.8]]
        for original in originals {
            for voice in voices {
                let pacing = DubPacing(spoken: original)
                guard let plan = pacing.plan(speech: voice, seconds: voice.last!.upperBound + 0.05) else { continue }
                #expect(plan.tempo >= DubPacing.slowest && plan.tempo <= 1)
                #expect(end(plan) <= pacing.span + 0.005, "\(original) \(voice)")
                for (a, b) in zip(plan.pieces, plan.pieces.dropFirst()) {
                    #expect(a.to == b.from && b.at >= a.at + (a.to - a.from) / plan.tempo - 0.005)
                }
            }
        }
    }

    @Test func wordsAreFoundOnThePacedClock() {
        let made = DubPacing.Made(source: "a.caf", sourceSeconds: 4, tempo: 0.9, pieces: [.init(from: 0, to: 1.8, at: 0), .init(from: 1.8, to: 3.6, at: 3)])
        #expect(abs(made.clock(0.9) - 1) < 1e-9 && abs(made.clock(2.7) - 4) < 1e-9 && abs(made.seconds - 5) < 1e-9)
        #expect(made.clock(99) == made.seconds)
    }

    @Test func aChangedClipSpeedMovesTheOriginal() async throws {
        let pacing = DubPacing(spoken: [0..<1, 2..<3])
        #expect(pacing.at(speed: 2).spoken == [0..<0.5, 1..<1.5])
        #expect(pacing.at(speed: 2).at(speed: 1) == pacing && pacing.at(speed: 1) == pacing)
        var clip = TimelineClip()
        clip.videoFile = "/tmp/a.mp4"; clip.sourceStart = 0; clip.sourceEnd = 3; clip.duration = 1.5; clip.speed = 2
        var line = DubLine(clipUID: clip.uid, speakerKey: "a", voice: "v", text: "Hi", sourceStart: 0, sourceEnd: 3, start: 0, duration: 3)
        line.pacing = pacing
        var document = TimelineDocument()
        document.videoTrack = [clip]
        let reopened = await DubPreparation.reopening(document: document, scenes: [], settings: DubSettings(language: "en"),
                                                      lines: [line], speakerNames: [:])
        #expect(reopened.lines.first?.pacing == pacing.at(speed: 2))
    }

    @Test func lipSyncTellsPacedVoicesApartAndOldReelsStillRead() throws {
        var line = DubLine(clipUID: UUID(), speakerKey: "a", voice: "v", text: "Hi", sourceStart: 0, sourceEnd: 5, start: 0, duration: 4)
        line.takeID = "t"
        let plain = LipSyncTakes.identity(line)
        line.pacing = DubPacing(spoken: [0..<5])
        #expect(LipSyncTakes.identity(line) == plain)
        line.audio = "paced.caf"
        line.duration = 5
        line.pacing?.made = .init(source: "raw.caf", sourceSeconds: 4, tempo: 0.9, pieces: [.init(from: 0, to: 4, at: 0)])
        #expect(LipSyncTakes.identity(line) != plain)
        #expect(LipSyncTakes.identity(line.unpaced) == plain && line.unpaced.audio == "raw.caf" && line.unpaced.duration == 4)
        #expect(try JSONDecoder().decode(DubLine.self, from: JSONEncoder().encode(line)) == line)
    }

    /// A clip lip-synced before voices were paced is not paid for again.
    @Test func paidLipSyncIsKept() throws {
        var clip = TimelineClip()
        clip.videoFile = "/tmp/a.mp4"; clip.sourceStart = 10; clip.sourceEnd = 15; clip.duration = 5
        var line = DubLine(clipUID: clip.uid, speakerKey: "a", voice: "v", text: "Hi", sourceStart: 10, sourceEnd: 15, start: 0, duration: 5)
        line.takeID = "t"
        line.audio = "paced.caf"
        line.pacing = DubPacing(spoken: [0..<5], made: .init(source: "raw.caf", sourceSeconds: 4, tempo: 0.9, pieces: [.init(from: 0, to: 4, at: 0)]))
        var document = TimelineDocument()
        document.videoTrack = [clip]
        document.dub = DubSettings(language: "en")
        document.dubLines = [line]
        func take(_ lines: [DubLine]) throws -> LipSyncTakes.Take {
            var other = document
            other.dubLines = lines
            let request = try #require(LipSyncTakes.requests(document: other, sourcePath: { $0.videoFile }).first)
            return .init(key: "k", sourcePath: "/tmp/a.mp4", sourceStart: 10, sourceEnd: 15, model: LipSync.Model.sync3.rawValue,
                         created: .now, cues: request.cues, fingerprint: "f")
        }
        func kept(_ takes: [LipSyncTakes.Take], model: LipSync.Model = .sync3) -> [DubLine] {
            LipSyncTakes.keepingPaid(document, model: model, in: takes, fingerprint: { _ in "f" }, sourcePath: { $0.videoFile })
        }
        #expect(kept([]) == [line])
        #expect(kept([try take([line.unpaced])]) == [line.unpaced])
        #expect(kept([try take([line.unpaced]), try take([line])]) == [line])
        // Another clip with the very same words keeps its own voice.
        var second = clip
        second.uid = UUID(); second.sourceStart = 50; second.sourceEnd = 55; second.startTime = 5
        var said = line
        said.id = UUID(); said.clipUID = second.uid; said.sourceStart = 50; said.sourceEnd = 55; said.start = 5
        said.takeID = nil
        var first = line
        first.takeID = nil
        var both = document
        both.videoTrack = [clip, second]
        both.dubLines = [first, said]
        #expect(LipSyncTakes.keepingPaid(both, model: .sync3, in: [try take([first.unpaced])], fingerprint: { _ in "f" },
                                         sourcePath: { $0.videoFile }) == [first.unpaced, said])
        // Nor does a slow-motion replay of the same seconds, which is never lip-synced.
        second.sourceStart = 10; second.sourceEnd = 15; second.speed = 0.5; second.duration = 10
        said.sourceStart = 10; said.sourceEnd = 15
        both.videoTrack = [clip, second]
        both.dubLines = [first, said]
        #expect(LipSyncTakes.keepingPaid(both, model: .sync3, in: [try take([first.unpaced])], fingerprint: { _ in "f" },
                                         sourcePath: { $0.videoFile }) == [first.unpaced, said])
        // Another model is a new take anyway.
        #expect(kept([try take([line.unpaced])], model: .standard) == [line])
    }

    /// The real file: tones for speech, moved and slowed as planned.
    @Test(.enabled(if: FFmpeg.isAvailable)) func theVoiceIsWrittenAsPlanned() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let voice = folder.appendingPathComponent("voice.caf")
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "sine=frequency=300:sample_rate=48000:duration=5",
                              "-af", "volume=0:enable='between(t,2,2.4)+gt(t,4.4)'", "-ac", "1", "-c:a", "pcm_f32le", voice.path],
                             timeout: 60, purpose: "Test voice")
        let line = DubLine(clipUID: UUID(), speakerKey: "a", voice: "mac", text: "One. Two.", sourceStart: 0, sourceEnd: 6.5, start: 0, duration: 6.5)
        var paced = line
        paced.pacing = DubPacing(spoken: [0..<2.6, 3.9..<6.4])
        let speech = DubPreparation.Speech(voices: { _ in [] }, synthesize: { _, _, _ in voice },
                                           duration: { try DubSynthesizer.fileDuration(of: $0) })
        let result = try await DubPreparation.fit(paced, slot: 6.5, overlapping: false, speech: speech, directory: folder)
        let made = try #require(result.pacing?.made)
        #expect(made.source == "voice.caf" && result.rate == 1 && result.stretch == 1 && !result.tight)
        let output = folder.appendingPathComponent(try #require(result.audio))
        let heard = DubCaptionTiming.speech(levels: try #require(DubCaptionTiming.levels(of: output)), step: 0.01)
        #expect(heard.count == 2)
        #expect(abs(heard[1].lowerBound - 3.9) < 0.12, "\(heard)")
        #expect(abs(heard[1].upperBound - 6.3) < 0.35 && result.duration <= 6.55, "\(heard)")
        #expect(abs(heard[1].lowerBound - made.clock(2.4)) < 0.08)
        // What the line says is what the file lasts, or the next preview would change it.
        #expect(result.duration == (try DubSynthesizer.fileDuration(of: output)))
        // A cleared cache gives the same file back.
        try FileManager.default.removeItem(at: output)
        #expect(try await DubPacing.render(voice, made, in: folder).lastPathComponent == result.audio)
        // Another performance is paced anew, not cut where the first one was.
        let other = folder.appendingPathComponent("other.caf")
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "sine=frequency=300:sample_rate=48000:duration=4",
                              "-af", "volume=0:enable='between(t,1.6,2)+gt(t,3.6)'", "-ac", "1", "-c:a", "pcm_f32le", other.path],
                             timeout: 60, purpose: "Test voice")
        let (same, kept) = try await DubPacing.restored(voice, pacing: result.pacing, in: folder)
        #expect(same.lastPathComponent == result.audio && kept == result.pacing)
        let (anew, planned) = try await DubPacing.restored(other, pacing: result.pacing, in: folder)
        #expect(anew != other && planned?.made?.source == "other.caf" && planned?.made?.pieces.dropFirst().first.map { abs($0.from - 1.8) < 0.1 } == true)
        // Even one that lasts just as long.
        let twin = folder.appendingPathComponent("twin.caf")
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "sine=frequency=300:sample_rate=48000:duration=5",
                              "-af", "volume=0:enable='between(t,2.8,3.2)+gt(t,4.4)'", "-ac", "1", "-c:a", "pcm_f32le", twin.path],
                             timeout: 60, purpose: "Test voice")
        let (_, moved) = try await DubPacing.restored(twin, pacing: result.pacing, in: folder)
        #expect(moved?.made?.source == "twin.caf" && moved?.made?.identity != made.identity)
        // Nor may its end be cut.
        #expect(made.cutsInPauses(of: [0..<2, 2.4..<4.4]) && !made.cutsInPauses(of: [0..<2, 2.4..<4.9]))
        // A clip sped up since has less time than the original took.
        let sped = try await DubPreparation.fit(paced, slot: 5.2, overlapping: false, speech: speech, directory: folder)
        #expect(sped.audio == "voice.caf" && sped.stretch == 1 && !sped.tight)
        // Without the original's words nothing changes.
        let plain = try await DubPreparation.fit(line, slot: 6.5, overlapping: false, speech: speech, directory: folder)
        #expect(plain.audio == "voice.caf" && plain.pacing == nil)
    }
}
