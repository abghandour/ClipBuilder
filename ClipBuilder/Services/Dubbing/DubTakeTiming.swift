import Foundation

/// When each word of a dub voice is heard, for voices that came without
/// word times. Uses the on-device word aligner, so it covers the languages
/// that has and only when it is installed. Free.
nonisolated enum DubTakeTiming {
    @concurrent
    static func words(in audio: URL, source: DubTakeSource) async -> DubTakeAlignment? {
        guard WordTimingRules.speaksAlignerLanguage([source.language]), WordAlignerModel.isInstalled,
              let seconds = try? DubSynthesizer.fileDuration(of: audio), seconds > 0 else { return nil }
        let wave = FileManager.default.temporaryDirectory.appendingPathComponent("dub-timing-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wave) }
        do {
            try await FFmpeg.run(["-y", "-nostdin", "-i", audio.path, "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", wave.path],
                                 purpose: "time dub words")
            let words = spread(source.text, over: seconds)
            let timed = try await WordAligner.shared.retime(
                segments: [.init(start: 0, end: seconds, text: source.text, words: words)], audioURL: wave) { _ in }
            guard timed.aligned == words.count, let found = timed.segments.first?.words else { return nil }
            return DubTakeAlignment.made(words: found.map { ($0.word, $0.start, $0.end) })
        } catch {
            ErrorLog.record("Dub", "Could not time a voice's words: \(error.localizedDescription)")
            return nil
        }
    }

    private static func spread(_ text: String, over seconds: Double) -> [TranscriptWord] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let step = seconds / Double(max(1, words.count))
        return words.enumerated().map { .init(word: $1, start: Double($0) * step, end: Double($0 + 1) * step) }
    }
}

nonisolated extension DubTakeAlignment {
    /// These word times under `text`, when both have the same number of
    /// words: "&" read as "and" changes letters, not where the words are.
    func fitted(to text: String) -> DubTakeAlignment? {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let spans = DubTakeCutter.wordSpans(self)
        guard isValid, !words.isEmpty, words.count == spans.count else { return nil }
        return Self.made(words: zip(words, spans).map { ($0, $1.lowerBound, $1.upperBound) })
    }

    /// Letters spread evenly inside each word's own time. Words heard over
    /// each other start where the one before ends.
    static func made(words: [(word: String, start: Double, end: Double)]) -> DubTakeAlignment? {
        var made = DubTakeAlignment(characters: [], starts: [], ends: [])
        for (index, item) in words.enumerated() {
            let letters = item.word.map(String.init)
            guard !letters.isEmpty, item.end >= item.start else { return nil }
            let before = made.ends.last ?? item.start
            let start = max(before, item.start), end = max(start, item.end)
            if index > 0 {
                made.characters.append(" ")
                made.starts.append(before)
                made.ends.append(start)
            }
            let step = (end - start) / Double(letters.count)
            for (offset, letter) in letters.enumerated() {
                made.characters.append(letter)
                made.starts.append(min(end, start + Double(offset) * step))
                made.ends.append(offset == letters.count - 1 ? end : min(end, start + Double(offset + 1) * step))
            }
        }
        return made.isValid ? made : nil
    }
}
