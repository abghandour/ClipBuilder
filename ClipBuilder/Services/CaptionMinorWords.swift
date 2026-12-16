import Foundation
import NaturalLanguage

/// Words that carry little on their own ("and", "is", "of", "them"): row
/// fitting shrinks them first, and a style with `minorWordScale` draws
/// them smaller. One classifier for both, so a page wraps the way it is
/// drawn.
nonisolated enum CaptionMinorWords {
    /// Lexical classes that read as connecting words.
    static let classes: Set<NLTag> = [.pronoun, .determiner, .particle, .preposition, .conjunction, .adverb]

    /// Per-language corrections to the tagger, by two-letter code. `always`
    /// adds words it files elsewhere (the verb "is"); `never` keeps words
    /// that carry the sentence ("not", "never") at full size.
    struct Overrides: Sendable {
        var always: Set<String> = []
        var never: Set<String> = []
    }

    static let overrides: [String: Overrides] = [
        "en": Overrides(
            always: ["is", "are", "was", "were", "be", "been", "am", "it's", "that's", "i'm", "you're", "we're", "they're",
                     "the", "a", "an", "and", "or", "but", "so", "of", "to", "in", "on", "at", "for", "with", "by", "from",
                     "as", "if", "then", "than", "just", "i", "you", "he", "she", "it", "we", "they", "me", "him", "her",
                     "us", "them", "my", "your", "his", "its", "our", "their", "this", "that", "these", "those"],
            never: ["not", "no", "never", "nothing", "nobody", "nowhere", "only", "very", "really", "always", "too",
                    "again", "now", "here", "there", "today", "tonight", "tomorrow", "yesterday", "first", "last"]),
        "es": Overrides(
            always: ["el", "la", "los", "las", "un", "una", "y", "o", "de", "del", "a", "al", "en", "que", "es", "con",
                     "por", "para", "se", "lo", "le", "les", "mi", "tu", "su", "yo", "me", "te", "nos"],
            never: ["no", "nunca", "nada", "nadie", "jamás", "muy", "solo", "siempre", "ahora", "hoy"]),
        "pt": Overrides(
            always: ["o", "a", "os", "as", "um", "uma", "e", "ou", "de", "do", "da", "dos", "das", "em", "no", "na",
                     "que", "é", "com", "por", "para", "se", "eu", "me", "te", "meu", "seu", "sua"],
            never: ["não", "nunca", "nada", "ninguém", "muito", "só", "sempre", "agora", "hoje"]),
        "fr": Overrides(
            always: ["le", "la", "les", "un", "une", "des", "et", "ou", "de", "du", "à", "au", "aux", "en", "que",
                     "est", "avec", "pour", "par", "se", "je", "tu", "il", "elle", "on", "nous", "vous", "ils", "me", "te"],
            never: ["ne", "pas", "jamais", "rien", "personne", "très", "seulement", "toujours", "maintenant"]),
        "de": Overrides(
            always: ["der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "und", "oder", "von", "zu",
                     "in", "im", "an", "am", "auf", "mit", "für", "ist", "sind", "war", "ich", "du", "er", "sie", "es", "wir"],
            never: ["nicht", "kein", "keine", "nie", "niemals", "nichts", "sehr", "nur", "immer", "jetzt", "heute"]),
    ]

    /// The bare word: lowercased, without surrounding punctuation.
    static func normalized(_ token: some StringProtocol) -> String {
        token.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols))
            .replacingOccurrences(of: "’", with: "'")
    }

    /// Indices of the minor words among the page's whitespace-separated words.
    static func indices(in text: String, language: String = "") -> Set<Int> {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty else { return [] }
        let code = String(language.prefix(2)).lowercased()
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        if !code.isEmpty {
            tagger.setLanguage(NLLanguage(rawValue: code), range: text.startIndex..<text.endIndex)
        }
        let corrections = overrides[code.isEmpty ? "en" : code]
        return Set(tokens.indices.filter { index in
            let word = normalized(tokens[index])
            // A bare number or symbol is never minor.
            guard word.contains(where: \.isLetter) else { return false }
            if let corrections {
                if corrections.never.contains(word) { return false }
                if corrections.always.contains(word) { return true }
            }
            let (tag, _) = tagger.tag(at: tokens[index].startIndex, unit: .word, scheme: .lexicalClass)
            return tag.map(classes.contains) ?? false
        })
    }

    /// The minor words a page draws smaller, sorted: none when the style
    /// keeps one size, and never a word marked for emphasis.
    static func scaled(in text: String, language: String = "", style: CaptionStyle, emphasis: [Int] = []) -> [Int] {
        guard style.resolvedMinorWordScale != nil else { return [] }
        let marked = style.resolvedEmphasis == "none" ? Set<Int>() : Set(emphasis)
        return indices(in: text, language: language).subtracting(marked).sorted()
    }
}
