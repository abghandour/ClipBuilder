import Testing
@testable import Clip_Builder

struct VoiceOwnerTests {
    private let people = [(key: "marcello", name: "Marcello Spinelli"), (key: "carlos", name: "Carlos Prates"),
                          (key: "carlos-2", name: "Carlos Prates"), (key: "johnny", name: "Johnny Walker"),
                          (key: "alice", name: "Alice Pereira"), (key: "alice-2", name: "Alice Souza"),
                          (key: "x", name: "Unnamed person")]
    private func find(_ title: String, heard: String? = nil) -> String? {
        VoiceOwner.find(title: title, people: people, heard: heard).map { $0.personKey + ($0.isGuess ? "?" : "") }
    }

    @Test func aFullNameIsCertainAndAShortenedOneIsAGuess() {
        #expect(find("marcello spinelli") == "marcello")
        #expect(find("Marcello S") == "marcello?")
        #expect(find("Prates") == "carlos?")
        #expect(find("Alice Pereira podcast") == "alice?")
    }

    @Test func strangersAndTiesMatchNobody() {
        for title in ["John", "Adam Stone", "Untitled voice", "Alice", "Unnamed person", "M", "Marcello Souza", ""] {
            #expect(find(title) == nil, "\(title)")
        }
    }

    @Test func theSoundNamesAnUntitledVoiceAndConfirmsAShortName() {
        #expect(find("Untitled voice", heard: "johnny") == "johnny?")
        #expect(find("Marcello S", heard: "marcello") == "marcello")
        #expect(find("Prates", heard: "carlos-2") == "carlos-2")
        #expect(find("Marcello S", heard: "johnny") == "johnny?")
    }

    @Test func whatTheUserAssignedWins() {
        func owner(_ owners: [String: String]) -> VoiceChoice? {
            VoicePickerRules.sections(
                voices: [.init(identifier: "elevenlabs:v", language: "en", name: "Marcello Spinelli (cloned)", isCloned: true)],
                clones: ["marcello": "v"], people: people, owners: owners).cloned.first
        }
        #expect(owner([:])?.personKey == "marcello")
        #expect(owner(["v": "johnny"])?.personKey == "johnny" && owner(["v": "johnny"])?.personIsGuess == false)
        #expect(owner(["v": ""])?.personKey == nil)
        #expect(owner(["v": "merged-away"])?.personKey == "marcello")
    }

    @Test func aSoundMatchMustBeClearlyAhead() {
        func match(_ key: String, _ score: Double) -> VoiceLookalike { .init(speakerKey: key, score: score) }
        #expect(VoiceLookalikes.clearMatch([match("a", 0.7), match("b", 0.65)], names: ["a": "A", "b": "B"]) == nil)
        #expect(VoiceLookalikes.clearMatch([match("a", 0.7), match("b", 0.65)], names: ["a": "A", "b": "A"]) == "a")
        #expect(VoiceLookalikes.clearMatch([match("a", 0.7)], names: ["a": "A"]) == "a")
    }

    @Test func theStandardPreviewPhraseNamesTheBrand() {
        #expect(VoicePreview.standardPhrase(brand: "Peace Grappler") == "Hello from Peace Grappler")
        #expect(VoicePreview.phraseKey(profileName: "A") != VoicePreview.phraseKey(profileName: "B"))
    }
}
