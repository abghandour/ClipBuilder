import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

struct LipSyncFacesTests {
    private func cue(_ offset: Double, _ seconds: Double, _ speaker: String?) -> LipSyncTakes.Cue {
        .init(audio: "\(offset).caf", offset: offset, stretch: 1, seconds: seconds, speaker: speaker)
    }
    private let host = LipSyncFaces.Seen(frame: 3, box: CGRect(x: 100, y: 40, width: 20, height: 30))
    private let guest = LipSyncFaces.Seen(frame: 10, box: CGRect(x: 10, y: 20, width: 40, height: 50))

    @Test func oneSpeakerIsPointedAt() throws {
        let detection = LipSyncFaces.detection(cues: [cue(0, 1, "host"), cue(1.5, 1, "host")],
                                               seen: ["host": [host], "guest": [guest]], frames: 45, framesPerSecond: 15)
        #expect(detection == .init(autoDetect: false, frameNumber: 3, coordinates: [110, 55]))
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(detection)) as? [String: Any])
        #expect(Set(json.keys) == ["auto_detect", "frame_number", "coordinates"])
    }

    @Test func twoSpeakersGetABoxOnEveryFrame() throws {
        let detection = LipSyncFaces.detection(cues: [cue(0.5, 0.5, "host"), cue(1, 1, "guest")],
                                               seen: ["host": [host], "guest": [guest]], frames: 30, framesPerSecond: 15)
        let boxes = try #require(detection.boundingBoxes)
        #expect(boxes.count == 30 && !detection.autoDetect && detection.coordinates == nil)
        #expect(boxes[0] == [100, 40, 120, 70] && boxes[14] == [100, 40, 120, 70] && boxes[15] == [10, 20, 50, 70])
    }

    @Test func anUnknownSpeakerOrFaceLeavesTheChoiceToSyncLabs() {
        let seen = ["host": [host]]
        #expect(LipSyncFaces.detection(cues: [cue(0, 1, nil)], seen: seen, frames: 30, framesPerSecond: 15) == .init())
        #expect(LipSyncFaces.detection(cues: [cue(0, 1, "host"), cue(1, 1, "guest")], seen: seen, frames: 30, framesPerSecond: 15) == .init())
        #expect(LipSyncFaces.detection(cues: [], seen: seen, frames: 30, framesPerSecond: 15) == .init())
    }

    @Test func samplesStayInsideTheClip() {
        let frames = LipSyncFaces.sampleFrames(speaker: "host", cues: [cue(0, 1, "host"), cue(1, 9, "host"), cue(0, 1, "guest")],
                                               frames: 30, framesPerSecond: 15)
        #expect(frames.first == 0 && frames.last == 29)
        #expect(LipSyncFaces.sampleFrames(speaker: "nobody", cues: [cue(0, 1, "host")], frames: 30, framesPerSecond: 15).isEmpty)
    }

    /// Takes made before the speaker was pointed out may have redrawn the wrong face.
    @Test func anOldTakeNeverServesANamedSpeaker() {
        let plain = LipSyncTakes.Request(sourcePath: "/v/a.mp4", sourceStart: 10, sourceEnd: 12, cues: [cue(0, 1, nil)])
        var named = plain
        named.cues[0].speaker = "host"
        func take(_ request: LipSyncTakes.Request) -> LipSyncTakes.Take {
            .init(key: "k", sourcePath: request.sourcePath, sourceStart: 10, sourceEnd: 12, model: "lipsync-2",
                  created: Date(timeIntervalSince1970: 0), cues: request.cues, fingerprint: "f")
        }
        #expect(LipSyncTakes.covering(named, fingerprint: "f", model: .standard, in: [take(plain)]) == nil)
        #expect(LipSyncTakes.covering(named, fingerprint: "f", model: .standard, in: [take(named)]) != nil)
        #expect(LipSyncTakes.covering(plain, fingerprint: "f", model: .standard, in: [take(plain)]) != nil)
        #expect(LipSyncTakes.key(plain, sourceFingerprint: "f", model: .standard) != LipSyncTakes.key(named, sourceFingerprint: "f", model: .standard))
    }
}
