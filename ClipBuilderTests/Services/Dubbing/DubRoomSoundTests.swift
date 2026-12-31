import Accelerate
import AVFoundation
import Foundation
import Testing
@testable import Clip_Builder

/// "Keep room sound": the recording without its voices, under the dub.
@Suite("Dub room sound")
struct DubRoomSoundTests {
    private func noise(_ count: Int, seed: UInt64 = 7) -> [Float] {
        var state = seed
        return (0..<count).map { _ in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(state >> 33) / Double(1 << 31) - 0.5) * 0.2
        }
    }

    @Test func withoutAVoiceTheSoundIsLeftAsItIs() {
        let sound = noise(VoiceFilter.hop * 40), late = VoiceFilter.size - VoiceFilter.hop
        let made = VoiceFilter(gain: 1).process(sound, voice: [Float](repeating: 0, count: sound.count))
        #expect(made.count == sound.count)
        // Past the first window, which starts from silence.
        let worst = (VoiceFilter.size..<sound.count - late).map { abs(made[$0 + late] - sound[$0]) }.max()!
        #expect(worst < 0.001)
        // Nothing but the voice: nothing is left.
        let none = VoiceFilter(gain: 1).process(sound, voice: sound)
        #expect(vDSP.meanSquare(none) < vDSP.meanSquare(sound) / 1000)
    }

    @Test func theIsolationsDelayIsMeasured() throws {
        let folder = try TempDirectory()
        func file(_ name: String, _ samples: [Float], right: [Float]? = nil) throws -> AVAudioFile {
            let url = folder.url.appendingPathComponent(name)
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: DubRoomSound.rate, channels: right == nil ? 1 : 2))
            do {
                let written = try AVAudioFile(forWriting: url, settings: format.settings)
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
                buffer.frameLength = buffer.frameCapacity
                for index in samples.indices { buffer.floatChannelData![0][index] = samples[index] }
                for (index, sample) in (right ?? []).enumerated() { buffer.floatChannelData![1][index] = sample }
                try written.write(from: buffer)
            }
            return try AVAudioFile(forReading: url)
        }
        let sound = noise(48_000 * 5)
        let original = try file("original.caf", sound)
        #expect(try DubRoomSound.delay(of: file("late.caf", [Float](repeating: 0, count: 3665) + sound), in: original) == 3665)
        #expect(try DubRoomSound.delay(of: file("silent.caf", [Float](repeating: 0, count: sound.count)), in: original) == 0)
        // Said only at the end, and only on the right.
        let quiet = [Float](repeating: 0, count: sound.count), late = [Float](repeating: 0, count: 48_000 * 7 / 2) + noise(48_000 * 3 / 2, seed: 3)
        #expect(try DubRoomSound.delay(of: file("r-voice.caf", quiet, right: [Float](repeating: 0, count: 2704) + late.dropLast(2704)),
                                       in: file("r.caf", quiet, right: late)) == 2704)
    }

    @Test func aBurstIsHeldDownToTheRoom() {
        var levels = [Float](repeating: 0.01, count: 100)
        levels[50] = 0.5
        let gains = DubRoomSound.burstGains(levels)
        #expect(gains[50] * 0.5 < 0.04 && gains[48] == gains[50] && gains[52] == gains[50])
        #expect(gains[47] == 1 && gains[53] == 1)
        // A loud room is a room.
        #expect(DubRoomSound.burstGains([Float](repeating: 0.4, count: 50)).allSatisfy { $0 == 1 })
        #expect(DubRoomSound.burstGains([]).isEmpty)
    }

    @Test func theRoomPlaysWhereverTheOriginalIsReplaced() {
        var settings = DubSettings(language: "en", roomSound: true)
        #expect(settings.keepsRoom)
        let plain = DubMixer.overlayFilter(lines: [], settings: settings, hasRoom: true)
        #expect(plain.contains("[0:a]volume='0.0'") && plain.contains("[2:a]volume='1.0'") && plain.contains("amix=inputs=3"))
        let bumper = DubMixer.overlayFilter(lines: [], settings: settings, bumpers: [1..<2], hasRoom: true)
        #expect(bumper.contains("[2:a]volume='if(between(t\\,1"))
        // Off, or the original only lowered: as before.
        #expect(!DubMixer.overlayFilter(lines: [], settings: settings).contains("[2:a]"))
        settings.replaceOriginal = false
        #expect(!settings.keepsRoom)
    }

    /// Muted footage has no room to take, and a crossfade must not bring its speech back.
    @Test func bumpersKeepTheirSoundButNotTheFootagesSpeech() {
        var bumper = Fixtures.timelineClip(), clip = Fixtures.timelineClip()
        bumper.uid = UUID()
        bumper.bumper = true
        bumper.startTime = 0
        bumper.duration = 3
        clip.startTime = 2
        clip.duration = 4
        var document = Fixtures.timelineDocument(clips: [bumper, clip])
        document.dub = DubSettings(language: "en")
        document.dubLines = [DubLine(clipUID: clip.uid, speakerKey: "a", voice: "v", text: "Hi", sourceStart: 0, sourceEnd: 1, start: 3, duration: 1)]
        #expect(DubSourceEnvelope.replacesFootageBeforeAssembly(document))
        #expect(DubSourceEnvelope.bumpers(in: document) == [0..<3])
        document.dub?.roomSound = true
        #expect(!DubSourceEnvelope.replacesFootageBeforeAssembly(document))
        #expect(DubSourceEnvelope.bumpers(in: document) == [0..<2])
    }

    @Test func theSwitchTravelsWithTheRecipe() throws {
        var mini = MiniWizardSettings()
        mini.dubRoomSound = true
        #expect(mini.step2Options(base: WizardStep2Options()).dubRoomSound == nil)
        mini.dub = true
        mini.dubLanguage = "es"
        #expect(mini.step2Options(base: WizardStep2Options()).dubRoomSound == true)
        #expect(try JSONDecoder().decode(MiniWizardSettings.self, from: JSONEncoder().encode(mini)).dubRoomSound)
        #expect(WizardPresetBridge.wizardFields(from: mini)["dubRoomSound"] == .bool(true))
        #expect(RecipeFields.field("dubRoomSound").label == "Keep room sound")
        #expect(AISettingsPreferences.wizardKeys["dubRoomSound"] == "wizard.dubRoomSound")

        var options = WizardOptions()
        options.dubRoomSound = true
        #expect(try JSONDecoder().decode(WizardOptions.self, from: JSONEncoder().encode(options)).dubRoomSound == true)
        // Saved before the switch was there.
        #expect(try JSONDecoder().decode(DubSettings.self, from: JSONEncoder().encode(DubSettings(language: "en"))).keepsRoom == false)
        #expect(!NanoReelLanguages(roomSound: false).isEmpty)
        #expect(try JSONDecoder().decode(NanoReelLanguages.self, from: Data(#"{"added":[],"edits":{}}"#.utf8)).roomSound == nil)
    }

    /// Real isolation and a real mix: the voice goes, the room stays, the dub is over it.
    @Test(.enabled(if: FFmpeg.isAvailable && FileManager.default.isExecutableFile(atPath: "/usr/bin/say")))
    func aRecordingKeepsItsRoomUnderTheDub() async throws {
        let folder = try TempDirectory()
        func url(_ name: String) -> URL { folder.url.appendingPathComponent(name) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", url("speech.aiff").path, "The guard comes first, then you look for the sweep, and never the other way around."]
        try say.run()
        say.waitUntilExit()
        try #require(say.terminationStatus == 0 && DubTakeStore.hasAudio(url("speech.aiff")))
        // Speech from 2 s, over a steady room; silence before it.
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "color=black:s=320x180:r=30:d=8", "-i", url("speech.aiff").path,
            "-f", "lavfi", "-i", "anoisesrc=color=pink:amplitude=0.05:sample_rate=48000:duration=8:seed=3",
            "-filter_complex", "[1:a]aresample=48000,adelay=2000:all=1,apad[s];[s][2:a]amix=inputs=2:duration=shortest:normalize=0[a]",
            "-map", "0:v", "-map", "[a]", "-t", "8", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", url("source.mp4").path], timeout: 60)
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo:d=8", "-c:a", "pcm_f32le", url("track.caf").path], timeout: 60)

        func level(_ file: URL, _ span: Range<Double>) async throws -> Double {
            let wav = url("\(UUID().uuidString).caf")
            try await FFmpeg.run(["-y", "-i", file.path, "-vn", "-ac", "1", "-ar", "48000", "-c:a", "pcm_f32le", wav.path], timeout: 60)
            let audio = try AVAudioFile(forReading: wav)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
            try audio.read(into: buffer)
            let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
            return 10 * log10(Double(vDSP.meanSquare(samples[Int(span.lowerBound * 48_000)..<Int(span.upperBound * 48_000)])) + 1e-12)
        }
        for keeps in [true, false] {
            let output = url("dub-\(keeps).mp4")
            try await DubMixer.overlay(video: url("source.mp4"), track: url("track.caf"), lines: [],
                                       settings: DubSettings(language: "en", roomSound: keeps), output: output)
            let before = try await level(output, 0.3..<1.7), during = try await level(output, 2.5..<5)
            guard keeps else {
                #expect(before < -80 && during < -80)
                continue
            }
            #expect(abs(before - (try await level(url("source.mp4"), 0.3..<1.7))) < 4)
            #expect(during < (try await level(url("source.mp4"), 2.5..<5)) - 10)
            #expect(during > -80)
        }
        // Kept for the player: made once, and again when the file changes.
        let kept = try await DubRoomSound.kept(for: url("source.mp4"), directory: folder.url)
        #expect(try await DubRoomSound.kept(for: url("source.mp4"), directory: folder.url) == kept)
        let playing = try await NanoDubSound.item(picture: url("source.mp4"), lines: [], keepsRoom: true, directory: folder.url)
        #expect(playing.tracks.room.count == 1)
    }
}
