import Foundation
import Testing
@testable import Clip_Builder

@Suite("Video type")
struct VideoTypeTests {
    @Test("Talking Head is a transcript-only type stored as talking_head")
    func talkingHeadCase() {
        #expect(VideoType.talkingHead.rawValue == "talking_head")
        #expect(VideoType.talkingHead.label == "Talking Head")
        #expect(VideoType.allCases.contains(.talkingHead))
        #expect(VideoType.talkingHead.transcriptOnly)
        #expect(!VideoType.talkingHead.usesPodcastPass)
        #expect(!VideoType.talkingHead.supportsFightFeatures)
        for type in VideoType.allCases where type != .talkingHead {
            #expect(!type.transcriptOnly)
        }
    }

    @Test("Parsing forgives case, spaces and hyphens")
    func parse() {
        #expect(VideoType.parse("talking_head") == .talkingHead)
        #expect(VideoType.parse("talking head") == .talkingHead)
        #expect(VideoType.parse("Talking-Head") == .talkingHead)
        #expect(VideoType.parse(" Interview ") == .interview)
        #expect(VideoType.parse("FIGHT") == .fight)
        #expect(VideoType.parse("documentary") == nil)
        #expect(VideoType.parse("") == nil)
    }

    @Test("The type prompt starts recordings under three minutes on Talking Head")
    func promptDefault() {
        #expect(VideoType.promptDefault(duration: 13.7) == .talkingHead)
        #expect(VideoType.promptDefault(duration: 179.9) == .talkingHead)
        #expect(VideoType.promptDefault(duration: 180) == nil)
        #expect(VideoType.promptDefault(duration: 600) == nil)
        #expect(VideoType.promptDefault(duration: 0) == nil)
    }

    @Test("Talking Head framing is Center Stage or Original, never speaker focus")
    func framing() {
        #expect(FramingMenu.allowed(type: .talkingHead) == [.centerStage, .original])
    }
}
