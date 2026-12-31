import CoreGraphics
import Foundation

/// How a transcript word panel lays out its turns. `standard` is Express and
/// Nano's reel column; the other two are Nano step 3's dense layouts, chosen
/// with the toggle beside the title.
nonisolated enum TranscriptWordLayout: String, CaseIterable, Sendable {
    /// Speaker, length and time on a row of their own above the words.
    case standard
    /// Speaker, length and time in a margin beside the words.
    case names
    /// The words in their speaker's colour, the initials in a circle where
    /// the speaker changes.
    case colors

    /// The two the toggle offers.
    static let dense: [TranscriptWordLayout] = [.names, .colors]
    static let key = "nano.transcriptLayout"

    /// What was remembered; anything else opens on Colors.
    static func remembered(_ raw: String) -> TranscriptWordLayout {
        TranscriptWordLayout(rawValue: raw).flatMap { dense.contains($0) ? $0 : nil } ?? .colors
    }

    var isDense: Bool { self != .standard }
    var title: String {
        switch self {
        case .standard: "Standard"
        case .names: "Names"
        case .colors: "Colors"
        }
    }

    /// Words per line. A dense line starts no row of its own, so a long
    /// answer wastes a part row less often with longer lines.
    static let denseLineWords = 120

    static let nameWidth: CGFloat = 62
    static let circleSize: CGFloat = 17
    /// The least room a whole turn takes: one row of words and a little air.
    static let shortTurnHeight: CGFloat = 20
    /// "59:59", or "1:59:59" in a recording over an hour.
    static func timeWidth(duration: Double) -> CGFloat { duration >= 3600 ? 46 : 34 }

    /// The margin left of the words, where a click takes the whole turn.
    func marginWidth(duration: Double) -> CGFloat {
        switch self {
        case .standard: 0
        case .names: 9 + Self.nameWidth + Self.timeWidth(duration: duration) + 8
        case .colors: Self.circleSize + 6
        }
    }
}

/// Selecting whole sentences and turns.
nonisolated enum TranscriptTurns {
    typealias Line = TranscriptQATrim.Line
    typealias Word = TranscriptQATrim.Word

    /// The words of the turn holding `line`: that line and every line
    /// continuing the same speaker around it.
    static func words(ofLine line: Int, in lines: [Line]) -> [Word] {
        guard lines.indices.contains(line) else { return [] }
        var first = line, last = line
        while first > 0, lines[first].continuesSpeaker { first -= 1 }
        while last + 1 < lines.count, lines[last + 1].continuesSpeaker { last += 1 }
        return lines[first...last].flatMap(\.words)
    }

    /// The sentence a word is in, never past its speaker's turn.
    static func sentence(around word: Int, in transcript: TranscriptQATrim.Transcript) -> [Word] {
        guard transcript.lineOfWord.indices.contains(word) else { return [] }
        let turn = words(ofLine: transcript.lineOfWord[word], in: transcript.lines)
        guard let at = turn.firstIndex(where: { $0.id == word }) else { return [] }
        var first = at, last = at
        while first > 0, !TranscriptQATrim.endsSentence(turn[first - 1].text) { first -= 1 }
        while last + 1 < turn.count, !TranscriptQATrim.endsSentence(turn[last].text) { last += 1 }
        return Array(turn[first...last])
    }

    /// From the first word's start to the last one's end; nil without timed words.
    static func range(_ words: [Word]) -> ClosedRange<Double>? {
        guard let start = words.map(\.start).min(), let end = words.map(\.end).max(), end > start else { return nil }
        return start...end
    }

    /// `range` grown (or cut) to reach `word`: the end on the word's side
    /// moves; inside the range the nearer end does.
    static func extending(_ range: ClosedRange<Double>, to word: Word) -> ClosedRange<Double> {
        if word.end >= range.upperBound { return range.lowerBound...max(range.lowerBound, word.end) }
        if word.start <= range.lowerBound { return word.start...range.upperBound }
        return TranscriptQATrim.nearestEdge(for: word, in: range) == .start
            ? word.start...range.upperBound : range.lowerBound...word.end
    }

    /// The line at a height, for the pointer in the margin: the word row
    /// there, else the nearest one.
    static func line(atY y: CGFloat, frames: [Int: CGRect], lineOfWord: [Int]) -> Int? {
        func distance(_ frame: CGRect) -> CGFloat { max(0, max(frame.minY - y, y - frame.maxY)) }
        let word = frames.min { a, b in
            let da = distance(a.value), db = distance(b.value)
            return da == db ? a.key < b.key : da < db
        }?.key
        return word.flatMap { lineOfWord.indices.contains($0) ? lineOfWord[$0] : nil }
    }
}

/// Speaker names shortened for a narrow column.
nonisolated enum SpeakerShortNames {
    /// "Marcello" for "Marcello Spinelli"; the whole name when another
    /// speaker shares the first one or it is numbered ("Speaker 2").
    static func short(_ name: String, among names: [String]) -> String {
        let parts = name.split(separator: " ")
        guard parts.count > 1, let first = parts.first, let last = parts.last, Int(last) == nil else { return name }
        let shared = names.contains { $0 != name && $0.split(separator: " ").first?.lowercased() == first.lowercased() }
        return shared ? name : String(first)
    }

    /// "MS", "S2"; one letter for a single name.
    static func initials(_ name: String) -> String {
        guard name != TranscriptSpeakers.unknownLabel else { return "?" }
        let parts = name.split(separator: " ").filter { $0.first?.isLetter == true || $0.first?.isNumber == true }
        guard let first = parts.first?.first else { return "?" }
        guard parts.count > 1, let last = parts.last?.first else { return String(first).uppercased() }
        return (String(first) + String(last)).uppercased()
    }
}
