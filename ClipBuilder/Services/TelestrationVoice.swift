import Foundation

/// A generated voice for a drawing's script: each sentence becomes a voice
/// take inside the pause, starting when its figure starts, and the drawing
/// is paced to the length the voice actually took.
///
/// Voice takes belong to a reel's project, so the voice is made per reel.
/// A generated take is told from a recording by its id; the table has no
/// column for it. The id is random, so it means the same take on every Mac.
///
/// Pure: the synthesis and the files are the caller's.
nonisolated enum TelestrationVoice {
    static let idPrefix = "tts-"

    /// One sentence of the script, in the order it is said.
    nonisolated struct Sentence: Equatable, Sendable {
        var text: String
        /// The figure it is said with; nil for the closing sentence.
        var figure: Int?
    }

    /// One synthesized sentence: where its audio is and how long it runs.
    /// Nil where the voice failed; that sentence keeps its estimated length
    /// and gets no take.
    nonisolated struct Spoken: Equatable, Sendable {
        /// Leaf name inside the library's voice-takes folder.
        var file: String
        var duration: Double
    }

    static func isGenerated(_ take: VoiceTake) -> Bool { take.id.hasPrefix(idPrefix) }

    /// A generated take of the drawing at `time` on this video (within a
    /// millisecond). The caller's list is already one project's.
    static func belongs(_ take: VoiceTake, videoID: Int64, time: Double) -> Bool {
        isGenerated(take) && take.videoID == videoID && abs(take.sourceTime - time) <= 0.0005
    }

    static func sentences(of drawing: Telestration) -> [Sentence] {
        var sentences: [Sentence] = []
        for (index, figure) in drawing.figures.enumerated() {
            if let text = Telestration.spoken(figure.say) { sentences.append(Sentence(text: text, figure: index)) }
        }
        if let text = Telestration.spoken(drawing.summary) { sentences.append(Sentence(text: text, figure: nil)) }
        return sentences
    }

    /// A generated take whose sentence is no longer in the script as it was said.
    static func isStale(_ take: VoiceTake, drawing: Telestration) -> Bool {
        isGenerated(take) && !sentences(of: drawing).contains { $0.text == take.text }
    }

    /// The drawing paced to the voice, and the takes that say its script.
    /// `spoken` is in `sentences(of:)` order.
    static func plan(_ drawing: Telestration, spoken: [Spoken?], projectID: Int64, videoID: Int64,
                     language: String) -> (drawing: Telestration, takes: [VoiceTake]) {
        let tidy = TelestrationScript.tidied(drawing)
        let durations = spoken.map { $0?.duration ?? 0 }
        let paced = TelestrationScript.paced(tidy, durations: durations)
        var takes: [VoiceTake] = []
        for (index, cue) in TelestrationScript.cues(of: paced, durations: durations).enumerated() {
            guard let audio = spoken[safe: index] ?? nil, audio.duration > 0 else { continue }
            takes.append(VoiceTake(id: idPrefix + UUID().uuidString.lowercased(), projectID: projectID, videoID: videoID,
                                   sourceTime: paced.time, holdOffset: cue.start, occurrence: 0, reelTime: 0,
                                   duration: audio.duration, file: audio.file, language: language, text: cue.text,
                                   words: words(cue.text, duration: audio.duration), state: .done))
        }
        return (paced, takes)
    }

    /// Word clocks for a caption, spread by word length: a generated voice
    /// has no recognizer pass to time them.
    static func words(_ text: String, duration: Double) -> [TranscriptWord] {
        let parts = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
        let total = Double(parts.reduce(0) { $0 + $1.count })
        guard total > 0, duration > 0 else { return [] }
        var start = 0.0
        return parts.map { part in
            let end = min(duration, start + duration * Double(part.count) / total)
            defer { start = end }
            return TranscriptWord(word: part, start: start, end: end)
        }
    }
}
