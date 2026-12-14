import Foundation
import Testing
@testable import Clip_Builder

struct VoiceAudioQualityTests {
    /// Speech at -20 dB with pauses at -50 dB: 3 pause frames in every 10.
    private func speech(_ frames: Int) -> [Float] { (0..<frames).map { $0 % 10 < 3 ? -50 : -20 } }

    private func profile(rms: [Float], windows: [VoiceAudioQuality.Profile.Window] = []) -> VoiceAudioQuality.Profile {
        .init(step: 0.1, rms: rms, windows: windows)
    }

    @Test func cleanSpeechHasItsPausesAsTheFloor() throws {
        let clip = try #require(VoiceAudioQuality.clip(profile(rms: speech(100)), start: 0, end: 10))
        #expect(clip.snr == 30)
        #expect(clip.problems.isEmpty)
    }

    @Test func musicCrowdAndNoiseAreNamed() throws {
        let loud = VoiceAudioQuality.Profile.Window(start: 0, end: 10, music: 0.8, crowd: 0.5)
        let clip = try #require(VoiceAudioQuality.clip(profile(rms: Array(repeating: -30, count: 100), windows: [loud]),
                                                       start: 0, end: 10))
        #expect(clip.problems == ["Music under speech", "Crowd noise", "Noisy, 0 dB"])
        #expect(clip.isPoor)
    }

    @Test func aWindowCountsByHowMuchOfTheClipItCovers() throws {
        // A jingle in 0-3 s touches a clip at 2.95-5.95 s for 50 ms only.
        let windows = [VoiceAudioQuality.Profile.Window(start: 0, end: 3, music: 1, crowd: 0),
                       VoiceAudioQuality.Profile.Window(start: 3, end: 6, music: 0, crowd: 0)]
        let clip = try #require(VoiceAudioQuality.clip(profile(rms: speech(100), windows: windows), start: 2.95, end: 5.95))
        #expect(clip.music < 0.05)
        #expect(clip.problems.isEmpty)
    }

    @Test func aStretchOutsideTheMeasurementHasNoQuality() {
        #expect(VoiceAudioQuality.clip(profile(rms: speech(100)), start: 20, end: 30) == nil)
        #expect(VoiceAudioQuality.clip(profile(rms: speech(100)), start: .nan, end: 5) == nil)
    }

    @Test func theNoiseSuggestionFollowsMostOfWhatIsSent() {
        let clean = VoiceAudioQuality.Clip(snr: 30, music: 0, crowd: 0)
        let crowd = VoiceAudioQuality.Clip(snr: 30, music: 0, crowd: 0.6)
        let music = VoiceAudioQuality.Clip(snr: 30, music: 0.7, crowd: 0)
        #expect(VoiceAudioQuality.noiseSuggestion([(clean, 80), (crowd, 20)])?.on == false)
        #expect(VoiceAudioQuality.noiseSuggestion([(clean, 20), (crowd, 80)])?.why == "On suggested: crowd noise measured")
        // Noisy in two ways, neither alone most of it: still on.
        #expect(VoiceAudioQuality.noiseSuggestion([(music, 40), (crowd, 35), (clean, 25)])?.on == true)
        #expect(VoiceAudioQuality.noiseSuggestion([]) == nil)
    }

    @Test func levelsAreReadPerFrameBlock() {
        let output = """
        frame:0    pts:0       pts_time:0
        lavfi.astats.Overall.RMS_level=-26.2
        frame:1    pts:1600    pts_time:0.1
        lavfi.astats.Overall.RMS_level=-inf
        frame:2    pts:3200    pts_time:0.2
        """
        #expect(VoiceAudioQuality.parseLevels(output) == [-26.2, -90, -90])
    }

    @Test func noisyStretchesOnlyTopUpTheClonesPick() {
        let turns = [SpeakerTurn(videoID: 1, start: 0, end: 40, cluster: 0, confidence: 0.9, personKey: "alice"),
                     SpeakerTurn(videoID: 1, start: 50, end: 90, cluster: 0, confidence: 0.9, personKey: "alice")]
        // 0-40 s is flat noise, 50-90 s clean speech.
        let quality = [Int64(1): profile(rms: Array(repeating: -30, count: 400) + speech(500))]
        let picked = VoiceCloneSampler.select(personKey: "alice", name: "Alice", turns: turns, transcripts: [], quality: quality)
        #expect(picked.ranges == [.init(videoID: 1, start: 50, end: 90)])
        let listed = VoiceCloneSampler.candidates(personKey: "alice", name: "Alice", turns: turns, transcripts: [], quality: quality)
        #expect(listed.videos[0].clips.map(\.start) == [50, 0])
        #expect(listed.videos[0].clips[1].quality?.problems == ["Noisy, 0 dB"])
        #expect(listed.videos[0].clearSeconds == 40)
        // Without measurements both are used, as before.
        #expect(VoiceCloneSampler.select(personKey: "alice", name: "Alice", turns: turns, transcripts: []).seconds == 80)
    }

    @Test func whenEveryVideoIsNoisyTheOneWithMoreSpeechLeadsAlone() {
        let turns = [SpeakerTurn(videoID: 1, start: 0, end: 5, cluster: 0, confidence: 0.9, personKey: "alice"),
                     SpeakerTurn(videoID: 2, start: 0, end: 90, cluster: 0, confidence: 0.9, personKey: "alice")]
        let noisy = profile(rms: Array(repeating: -30, count: 900))
        let picked = VoiceCloneSampler.select(personKey: "alice", name: "Alice", turns: turns, transcripts: [],
                                              quality: [1: noisy, 2: noisy])
        #expect(picked.ranges.map(\.videoID) == [2])
    }
}
