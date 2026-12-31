import Foundation

nonisolated enum DubLanguageChoices {
    static let defaultLanguage = "pt-BR"

    static func languages(voices: [DubSynthesizer.Voice], selected: String? = nil,
                          engine: DubVoiceEngine? = nil) -> [String] {
        let first = ["pt-BR", "en-US"]
        let elevenLabs = engine == .elevenLabs
            || (engine == nil && voices.contains { ElevenLabsVoices.isElevenLabs($0.identifier) })
        var codes = Set(elevenLabs ? ElevenLabsVoices.supportedLanguages : voices.map(\.language))
        if let selected, !selected.isEmpty { codes.insert(selected) }
        let all = LanguageFamily.onePerLanguage(first + codes.subtracting(first).sorted(), keeping: [selected ?? ""] + first)
        // Portuguese and English stay at the top.
        return Array(all.prefix(2)) + all.dropFirst(2).sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
    }

    static func matches(_ code: String, requested: String) -> Bool {
        let requested = requested.replacingOccurrences(of: "_", with: "-").lowercased()
        return code.lowercased() == requested || (!requested.contains("-") && code.lowercased().hasPrefix(requested + "-"))
    }

    /// The voices for a language: those of its region, else of any region.
    /// Lists offer one version per language, so a Mac with only a British
    /// voice still has one for "en-US".
    static func speaking(_ requested: String, in voices: [DubSynthesizer.Voice]) -> [DubSynthesizer.Voice] {
        let exact = voices.filter { matches($0.language, requested: requested) }
        return exact.isEmpty ? voices.filter { LanguageFamily.same($0.language, requested) } : exact
    }

    /// "Portuguese": one version per language, so no region is shown.
    static func name(_ code: String) -> String { languageName(code) }

    /// "Portuguese (Brazil)", for steps in macOS's own settings, which list regions.
    static func regionName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    static func summary(_ code: String) -> String { "\(languageName(code)) dub" }

    /// Dubbed reels are captioned in the dub language.
    static func captionSummary(_ code: String) -> String { "\(languageName(code)) captions" }

    /// "Spanish dub", or "Spanish and Arabic dubs" for several.
    static func summary(_ codes: [String]) -> String {
        let names = codes.map(languageName)
        guard names.count > 1 else { return names.first.map { "\($0) dub" } ?? "Dub" }
        return ListFormatter.localizedString(byJoining: names) + " dubs"
    }

    /// Each version is captioned in its own language.
    static func captionSummary(_ codes: [String]) -> String {
        codes.count > 1 ? "Captions in each language" : captionSummary(codes.first ?? defaultLanguage)
    }

    /// The run summary's note on filler cuts in a run with a dub.
    static let fillerCutsOffNote = "Filler cuts are off because this run includes a dub"

    static func languageName(_ code: String) -> String {
        let language = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? code
        return Locale.current.localizedString(forLanguageCode: language) ?? code
    }

    @concurrent static func voices(engine: DubVoiceEngine? = nil,
                                   language: String = defaultLanguage,
                                   cache: ElevenLabsVoiceCache = .shared) async -> [DubSynthesizer.Voice] {
        switch engine ?? .mac {
        case .mac: DubSynthesizer.installedVoices()
        case .siri: await SiriDubVoices.readyVoices()
        case .elevenLabs:
            ElevenLabsVoices.voices(from: (try? await cache.voices()) ?? [], language: language)
        }
    }
}
