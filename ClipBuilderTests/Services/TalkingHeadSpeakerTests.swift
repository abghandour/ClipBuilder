import Foundation
import Testing
@testable import Clip_Builder

@Suite("Talking Head speaker")
struct TalkingHeadSpeakerTests {
    private func person(_ id: Int64, _ key: String, hidden: Bool = false) -> PersonRecord {
        PersonRecord(id: id, key: key, name: key.capitalized, descriptor: "", hidden: hidden)
    }

    @Test("The profile's default speaker wins when they exist")
    func defaultWins() throws {
        let people = [person(1, "alice"), person(2, "bob")]
        let pick = try #require(TalkingHeadSpeaker.resolve(defaultKey: "bob", people: people))
        #expect(pick.person.key == "bob" && pick.chosen)
        #expect(TalkingHeadSpeaker.vipSource(chosen: pick.chosen) == "user")
    }

    @Test("Without a default the only non-hidden person is used")
    func onlyPerson() throws {
        let people = [person(1, "alice"), person(2, "crowd", hidden: true)]
        for key in [nil, "", "gone"] {
            let pick = try #require(TalkingHeadSpeaker.resolve(defaultKey: key, people: people))
            #expect(pick.person.key == "alice" && !pick.chosen)
        }
        #expect(TalkingHeadSpeaker.vipSource(chosen: false) == "rules")
    }

    @Test("Several people and no default leave the video unassigned")
    func ambiguous() {
        #expect(TalkingHeadSpeaker.resolve(defaultKey: nil, people: [person(1, "alice"), person(2, "bob")]) == nil)
        #expect(TalkingHeadSpeaker.resolve(defaultKey: "", people: []) == nil)
    }
}
