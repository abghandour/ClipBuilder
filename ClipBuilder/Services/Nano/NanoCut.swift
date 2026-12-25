import Foundation

/// The words around the two ends of a selection: what the strip under the
/// transcript shows, so the cut can be judged without finding it in the text.
nonisolated struct NanoCut: Equatable, Sendable {
    /// The last words left out before the start.
    var before = ""
    /// The first words kept.
    var first = ""
    /// The last words kept.
    var last = ""
    /// The first words left out after the end.
    var after = ""
    /// How many words are kept.
    var count = 0

    init(_ range: ClosedRange<Double>, words: [TranscriptQATrim.Word], kept: Int = 3, left: Int = 3) {
        guard let start = words.firstIndex(where: { TranscriptQATrim.contains($0, in: range) }),
              let end = words.lastIndex(where: { TranscriptQATrim.contains($0, in: range) }) else { return }
        func text(_ slice: ArraySlice<TranscriptQATrim.Word>) -> String { slice.map(\.text).joined(separator: " ") }
        count = end - start + 1
        before = text(words[..<start].suffix(left))
        first = text(words[start...end].prefix(kept))
        last = text(words[start...end].suffix(kept))
        after = text(words[(end + 1)...].prefix(left))
    }
}
