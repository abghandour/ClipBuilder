import Foundation
import Testing
@testable import Clip_Builder

struct ClonedVoiceOriginTests {
    @Test func clonesMadeHereAreMarkedByLabelOrName() {
        let voices = ElevenLabsVoices.voices(from: [
            ElevenLabsVoice(voiceID: "a", name: "Alice (Clip Builder)", category: "cloned"),
            ElevenLabsVoice(voiceID: "b", name: "Renamed on the site", category: "cloned", labels: ["source": "clip-builder"]),
            ElevenLabsVoice(voiceID: "c", name: "Made on elevenlabs.io", category: "cloned"),
            ElevenLabsVoice(voiceID: "d", name: "Stock (Clip Builder)", category: "premade"),
        ], language: "en")
        let marked = Dictionary(uniqueKeysWithValues: voices.map { ($0.identifier, $0.madeInClipBuilder) })
        #expect(marked[ElevenLabsVoices.identifierPrefix + "a"] == true)
        #expect(marked[ElevenLabsVoices.identifierPrefix + "b"] == true)
        #expect(marked[ElevenLabsVoices.identifierPrefix + "c"] == false)
        #expect(marked[ElevenLabsVoices.identifierPrefix + "d"] == false)
    }

    @Test func deletingAVoiceForgetsEveryUseOfIt() {
        let identifier = ElevenLabsVoices.identifierPrefix + "v1"
        var editing = ProfileEditingDefaults()
        editing.voiceOwners = ["v1": "alice", "v2": "bob"]
        editing.clonedVoices = ["alice": "v1", "bob": "v2"]
        editing.dubVoices = ["alice": identifier, "carol": identifier, "bob": ElevenLabsVoices.identifierPrefix + "v2"]
        AppStore.forget(id: "v1", identifier: identifier, in: &editing)
        #expect(editing.voiceOwners == ["v2": "bob"])
        #expect(editing.clonedVoices == ["bob": "v2"])
        #expect(editing.dubVoices == ["bob": ElevenLabsVoices.identifierPrefix + "v2"])
    }
}
