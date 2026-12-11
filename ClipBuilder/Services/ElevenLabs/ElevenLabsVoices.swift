import Foundation

nonisolated enum ElevenLabsVoices {
    static let identifierPrefix = "elevenlabs:"
    /// Appended to the person's name when the app uploads a clone.
    static let cloneNameSuffix = " (Clip Builder)"
    /// The account's own voices, where voices are added and cloned.
    static let manageURL = URL(string: "https://elevenlabs.io/app/voice-lab")!
    /// Settings posts this on the main actor after changing the key or checking the account.
    static let settingsChanged = Notification.Name("ElevenLabsSettingsChanged")
    static let supportedLanguages = [
        "en", "ja", "zh", "de", "hi", "fr", "ko", "pt", "it", "es", "id", "nl", "tr", "fil", "pl", "sv",
        "bg", "ro", "ar", "cs", "el", "fi", "hr", "ms", "sk", "da", "ta", "uk", "ru", "hu", "no", "vi",
    ]

    static func isElevenLabs(_ identifier: String) -> Bool { identifier.hasPrefix(identifierPrefix) }

    static func voiceID(_ identifier: String) -> String? {
        guard isElevenLabs(identifier) else { return nil }
        let id = String(identifier.dropFirst(identifierPrefix.count))
        return id.isEmpty ? nil : id
    }

    /// Clones made here carry a `source` label and a name suffix; either one
    /// says so, since someone may rename the voice on elevenlabs.io.
    static func madeInClipBuilder(_ voice: ElevenLabsVoice) -> Bool {
        voice.labels?["source"] == "clip-builder" || voice.name.hasSuffix(cloneNameSuffix)
    }

    static func voices(from voices: [ElevenLabsVoice], language: String) -> [DubSynthesizer.Voice] {
        DubSynthesizer.ranked(voices.map { voice in
            let gender: DubVoiceGender
            switch voice.labels?["gender"]?.lowercased() {
            case "male": gender = .male
            case "female": gender = .female
            default: gender = DubVoiceGender.inferred(voiceName: voice.name)
            }
            let cloned = ["cloned", "professional"].contains(voice.category ?? "")
            // Clones made here are uploaded as "Name (Clip Builder)" so they are
            // recognizable on elevenlabs.io; in the app "(cloned)" says enough.
            let name = cloned && voice.name.hasSuffix(cloneNameSuffix)
                ? String(voice.name.dropLast(cloneNameSuffix.count)) : voice.name
            return .init(identifier: identifierPrefix + voice.voiceID, language: language,
                         name: name + (cloned ? " (cloned)" : ""), quality: 3, gender: gender,
                         isCloned: cloned,
                         createdAt: cloned ? voice.createdAtUnix.map { Date(timeIntervalSince1970: TimeInterval($0)) } : nil,
                         madeInClipBuilder: cloned && madeInClipBuilder(voice))
        })
    }
}

/// Shares one fetch (including an in-flight fetch) across all pickers this launch.
/// Check and Manage explicitly refresh; changing or removing the key discards
/// the previous account's list on the next read. Failures are cached too.
actor ElevenLabsVoiceCache {
    static let shared = ElevenLabsVoiceCache()

    private let key: @Sendable () throws -> String?
    private let client: @Sendable (String) -> ElevenLabsClient
    private var cachedKey: String?
    private var fetch: Task<[ElevenLabsVoice], Error>?
    private var usageFetch: Task<[String: ElevenLabsVoiceUse]?, Never>?

    init(key: @escaping @Sendable () throws -> String? = { try ElevenLabsKeychain().read() },
         client: @escaping @Sendable (String) -> ElevenLabsClient = { ElevenLabsClient(apiKey: $0) }) {
        self.key = key
        self.client = client
    }

    func voices() async throws -> [ElevenLabsVoice] {
        let currentKey: String?
        do {
            currentKey = try key()
        } catch {
            invalidate()
            throw error
        }
        if currentKey != cachedKey { invalidate() }
        guard let currentKey, !currentKey.isEmpty else { throw ElevenLabsError.invalidKey }
        cachedKey = currentKey
        if let fetch { return try await fetch.value }
        let client = client(currentKey)
        let task = Task { try await client.voices() }
        fetch = task
        return try await task.value
    }

    /// How each voice was used in the account's last 1,000 generations, by
    /// voice id; fetched once with the same lifetime as the voice list. Only
    /// the picker's order and use counts hang on it, so a failure (a key
    /// without history access, no network) is an empty answer, not an error,
    /// and is not kept: the next picker asks again.
    func usage() async -> [String: ElevenLabsVoiceUse] {
        guard let currentKey = try? key(), !currentKey.isEmpty else {
            invalidate()
            return [:]
        }
        if currentKey != cachedKey {
            invalidate()
            cachedKey = currentKey
        }
        if let usageFetch { return await usageFetch.value ?? [:] }
        let client = client(currentKey)
        let task = Task<[String: ElevenLabsVoiceUse]?, Never> { try? await client.usage() }
        usageFetch = task
        let result = await task.value
        if result == nil, usageFetch == task { usageFetch = nil }
        // A refresh cancelled this fetch while it ran: answer from the one that replaces it.
        if result == nil, task.isCancelled, !Task.isCancelled { return await usage() }
        return result ?? [:]
    }

    @discardableResult
    func refresh() async throws -> [ElevenLabsVoice] {
        invalidate()
        return try await voices()
    }

    func invalidate() {
        fetch?.cancel()
        fetch = nil
        usageFetch?.cancel()
        usageFetch = nil
        cachedKey = nil
    }
}
