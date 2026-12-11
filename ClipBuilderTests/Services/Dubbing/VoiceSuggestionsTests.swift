import Foundation
import Testing
@testable import Clip_Builder

struct VoiceSuggestionsTests {
    private let prefix = ElevenLabsVoices.identifierPrefix
    private var sections: VoicePickerRules.Sections {
        func voice(_ id: String, _ name: String, cloned: Bool = true) -> DubSynthesizer.Voice {
            .init(identifier: prefix + id, language: "en", name: name, quality: 3, gender: .male, isCloned: cloned)
        }
        return VoicePickerRules.sections(
            voices: [voice("ana", "Ana (cloned)"), voice("bo", "Bo (cloned)"), voice("bo2", "Bo (cloned)"),
                     voice("lib", "Deep Voice (cloned)"), voice("adam", "Adam", cloned: false)],
            clones: ["bo": "bo"], people: people)
    }
    private let people = [(key: "ana", name: "Ana"), (key: "bo", name: "Bo"), (key: "fighter-2", name: "bo"),
                          (key: "cy", name: "Cy"), (key: "x", name: "Unnamed person"), (key: "y", name: "Unnamed person")]

    private func suggest(_ speaker: String, accepted: [String: String] = [:], history: [DubVoiceUse] = [],
                         lookalikes: [VoiceLookalike] = []) -> [String] {
        let context = VoiceSuggestions.Context(people: people, clones: ["bo": "bo"],
            accepted: accepted.mapValues { prefix + $0 }, history: history, filenames: [2: "two.mp4"], currentVideoIDs: [1])
        return VoiceSuggestions.suggest(for: speaker, choices: sections.all, context: context, lookalikes: lookalikes)
            .map { "\($0.voice.dropFirst(prefix.count)): \($0.reason)" }
    }

    private func use(_ speaker: String, _ voice: String, video: Int64 = 2) -> DubVoiceUse {
        DubVoiceUse(speakerKey: speaker, voice: prefix + voice, videoID: video, spans: [0..<5])
    }

    @Test func theLastAcceptedVoiceLeadsThenTheirClones() {
        #expect(suggest("bo", accepted: ["bo": "lib"]) == ["lib: Dub voice for Bo", "bo: Cloned from Bo", "bo2: Cloned from Bo"])
        #expect(suggest("cy").isEmpty)
        #expect(suggest("cy", accepted: ["cy": "gone"]).isEmpty)
    }

    @Test func aVoiceUsedForThemInAnotherVideoIsSuggested() {
        #expect(suggest("cy", history: [use("cy", "lib")]) == ["lib: Used in two.mp4"])
        // Not from the video being dubbed, not a stock voice handed out automatically, not someone else's clone.
        #expect(suggest("cy", history: [use("cy", "lib", video: 1), use("cy", "adam"), use("cy", "ana")]).isEmpty)
    }

    @Test func onePersonFiledUnderTwoKeysSharesVoices() {
        #expect(suggest("fighter-2").first == "bo: Cloned from bo")
        #expect(suggest("x", accepted: ["y": "lib"]).isEmpty)
    }

    @Test func unnamedSpeakersLinkBySoundNeverByLabel() {
        let history = [use("speaker-1", "lib")]
        #expect(suggest("speaker-1", accepted: ["speaker-1": "lib"], history: history).isEmpty)
        #expect(suggest("speaker-3", history: history, lookalikes: [.init(speakerKey: "speaker-1", videoID: 2, score: 0.7)])
            == ["lib: Sounds like a speaker in two.mp4"])
        #expect(suggest("speaker-1", lookalikes: [.init(speakerKey: "ana", score: 0.6), .init(speakerKey: "bo", score: 0.8)])
            == ["bo: Sounds like Bo", "bo2: Sounds like Bo", "ana: Sounds like Ana"])
    }

    @Test func suggestedVoicesMoveUpAndAreNotRepeated() {
        let moved = sections.suggesting([.init(voice: prefix + "adam", reason: "Last used for Cy"), .init(voice: "gone", reason: "")])
        #expect(moved.suggested.map(\.title) == ["Adam"])
        #expect(moved.suggested.first?.suggestion == "Last used for Cy")
        #expect(moved.stock.isEmpty && moved.cloned.count == 4)
    }

    @Test func arrowsWalkTheSingleSuggestedColumn() {
        var sections = VoicePickerRules.Sections()
        func choices(_ ids: [String]) -> [VoiceChoice] {
            ids.map { VoiceChoice(id: $0, title: $0, detail: "", face: VoiceFace.make(name: "x", gender: .unknown)) }
        }
        sections.suggested = choices(["a", "b"])
        sections.cloned = choices(["c", "d"])
        #expect(VoicePickerRules.move(.down, from: "a", in: sections) == "b")
        #expect(VoicePickerRules.move(.down, from: "b", in: sections) == "c")
        // Clones are one column too.
        #expect(VoicePickerRules.move(.up, from: "d", in: sections) == "c")
        #expect(VoicePickerRules.move(.up, from: "c", in: sections) == "b")
    }

    @Test func voiceprintsNeedACloseMatchAndCountRepeatedSpeechOnce() {
        let known = [(match: VoiceLookalike(speakerKey: "a", score: 0), vector: [1.0, 0]),
                     (match: VoiceLookalike(speakerKey: "b", score: 0), vector: [0.0, 1])]
        #expect(VoiceLookalikes.matches([0.95, 0.3], known: known).map(\.speakerKey) == ["a"])
        let picked = VoiceLookalikes.picked([.init(videoID: 1, start: 0, end: 40), .init(videoID: 1, start: 0, end: 20),
                                             .init(videoID: 2, start: 0, end: 5)])
        #expect(picked == [.init(videoID: 1, start: 0, end: 30)])
    }
}
