import Foundation

/// Whose voice a clone is, from its name on ElevenLabs. An exact name is
/// known; anything looser ("Marcello S", "Prates") is a guess.
nonisolated enum VoiceOwner {
    struct Match: Equatable, Sendable {
        var personKey: String
        var isGuess: Bool
    }

    /// - Parameter heard: the person the clone's own sample sounds like, if any.
    static func find(title: String, people: [(key: String, name: String)], heard: String? = nil) -> Match? {
        let named = people.filter { $0.name != "Unnamed person" }
        let voice = words(title)
        guard !voice.isEmpty else { return heard.map { Match(personKey: $0, isGuess: true) } }
        if let exact = named.first(where: { words($0.name) == voice }) { return Match(personKey: exact.key, isGuess: false) }
        let close = named.filter { resembles(voice, words($0.name)) }
        if let heard {
            let heardName = named.first { $0.key == heard }.map { words($0.name) }
            // The name and the sound agree: that is the person.
            let agrees = close.contains { $0.key == heard || words($0.name) == heardName }
            return Match(personKey: heard, isGuess: !agrees)
        }
        // Two different people fit: no telling which.
        guard let first = close.first, Set(close.map { words($0.name) }).count == 1 else { return nil }
        return Match(personKey: first.key, isGuess: true)
    }

    private static func resembles(_ voice: [String], _ person: [String]) -> Bool {
        // "Prates", "Marcello" for a full name.
        if voice.count == 1 { return voice[0].count >= 3 && person.contains(voice[0]) }
        // "Alice Pereira podcast".
        if person.count >= 2, voice.count > person.count { return Array(voice.prefix(person.count)) == person }
        // "Marcello S", "Alice Per".
        return voice.count <= person.count && voice[0] == person[0]
            && zip(voice, person).allSatisfy { $1.hasPrefix($0) }
    }

    private static func words(_ name: String) -> [String] {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
