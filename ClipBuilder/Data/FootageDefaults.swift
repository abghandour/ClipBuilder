import Foundation

nonisolated struct FootageDefaults: Codable, Sendable, Hashable {
    var analysisMode = "visual"
    var language = ""
    var dubLanguage: String?
    /// Every language the profile dubs into (docs/Dub-Project-Languages-Plan.md,
    /// phase 0): projects without their own dub list, and recipes set to
    /// Project's languages, use it. `dubLanguage` stays its first entry for
    /// older builds; nil reads `dubLanguage` alone.
    var dubLanguages: [String]?
    /// `DubVoiceEngine` raw value; nil = Mac voices.
    var dubEngine: String?
    var vocabularyHint = ""

    enum CodingKeys: String, CodingKey {
        case analysisMode = "analysis_mode"
        case language
        case dubLanguage = "dub_language"
        case dubLanguages = "dub_languages"
        case dubEngine = "dub_engine"
        case vocabularyHint = "vocabulary_hint"
    }

    init() {}

    init(_ settings: AppSettings) {
        analysisMode = settings.analysisMode
        language = settings.transcribeLanguage
        vocabularyHint = settings.transcribeHint
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        analysisMode = try container.decodeIfPresent(String.self, forKey: .analysisMode) ?? "visual"
        language = try container.decodeIfPresent(String.self, forKey: .language) ?? ""
        dubLanguage = try container.decodeIfPresent(String.self, forKey: .dubLanguage)
        dubLanguages = try? container.decodeIfPresent([String].self, forKey: .dubLanguages)
        dubEngine = try container.decodeIfPresent(String.self, forKey: .dubEngine)
        vocabularyHint = try container.decodeIfPresent(String.self, forKey: .vocabularyHint) ?? ""
    }

    /// The profile's dub languages: the list, else the one language. Empty
    /// when the profile dubs into none.
    var profileDubLanguages: [String] {
        let list = LanguageTarget.cleaned(dubLanguages ?? [])
        return list.isEmpty ? LanguageTarget.cleaned([dubLanguage ?? ""]) : list
    }

    /// Sets the list and keeps `dubLanguage` as its first entry, so older
    /// builds and every reader of the single value still see one language.
    mutating func setDubLanguages(_ languages: [String]) {
        let list = LanguageTarget.cleaned(languages)
        dubLanguages = list.isEmpty ? nil : list
        dubLanguage = list.first
    }
}
