import CoreGraphics
import Foundation
import NaturalLanguage

/// Rows that each fill the caption's width on their own: a row that is too
/// wide shrinks its small words first (but, for, them), then all of it. A
/// row that already fits keeps its size.
nonisolated enum CaptionRowFit {
    /// The smallest a small word gets next to its neighbours.
    static let smallWord: CGFloat = 0.68
    /// A row may be this much too wide before its last word moves to the next row.
    static let tightest: CGFloat = 0.76

    struct Row: Equatable, Sendable {
        var words: Range<Int>
        var scales: [CGFloat]
        /// Each word's width at its own scale.
        var widths: [CGFloat]
        var space: CGFloat
        var width: CGFloat
    }

    /// Scales for one row of words `widths` wide at full size.
    static func row(_ words: Range<Int>, widths: [CGFloat], small: Set<Int>, large: Set<Int> = [], space: CGFloat, available: CGFloat) -> Row {
        let gaps = space * CGFloat(max(0, words.count - 1))
        // A row of nothing but small words has none to spare, and next to an
        // enlarged word the others already read as small.
        let small = words.allSatisfy(small.contains) || words.contains(where: large.contains) ? [] : small
        let main = words.reduce(CGFloat(0)) { $0 + (small.contains($1) ? 0 : widths[$1]) }
        let minor = words.reduce(CGFloat(0)) { $0 + (small.contains($1) ? widths[$1] : 0) }
        let smallScale = minor > 0 ? min(1, max(smallWord, (available - main - gaps) / minor)) : 1
        let full = main + minor * smallScale + gaps
        let all = full > available ? available / full : 1
        let scales = words.map { (small.contains($0) ? smallScale : 1) * all }
        return Row(words: words, scales: scales, widths: zip(words, scales).map { widths[$0] * $1 }, space: space * all, width: full * all)
    }

    /// Breaks words into rows: as many to a row as fit at no less than
    /// `tightest`. `breaks` marks words that end their row.
    static func rows(widths: [CGFloat], small: Set<Int>, large: Set<Int> = [], space: CGFloat, available: CGFloat,
                     tightest: CGFloat = tightest, breaks: Set<Int> = []) -> [Row] {
        guard !widths.isEmpty, available > 0 else { return [] }
        func fit(_ words: Range<Int>) -> Row { row(words, widths: widths, small: small, large: large, space: space, available: available) }
        func share(_ words: Range<Int>) -> CGFloat {
            available / max(1, widths[words].reduce(0, +) + space * CGFloat(words.count - 1))
        }
        var result: [Row] = []
        var start = 0
        for index in widths.indices.dropFirst() where breaks.contains(index - 1) || share(start..<index + 1) < tightest {
            result.append(fit(start..<index))
            start = index
        }
        result.append(fit(start..<widths.count))
        return result
    }

    /// Words that carry little on their own.
    static func smallWords(in text: String, language: String = "") -> Set<Int> {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        if !language.isEmpty {
            tagger.setLanguage(NLLanguage(rawValue: String(language.prefix(2))), range: text.startIndex..<text.endIndex)
        }
        let minor: Set<NLTag> = [.pronoun, .determiner, .particle, .preposition, .conjunction, .adverb]
        return Set(tokens.indices.filter { index in
            let (tag, _) = tagger.tag(at: tokens[index].startIndex, unit: .word, scheme: .lexicalClass)
            return tag.map(minor.contains) ?? false
        })
    }
}
