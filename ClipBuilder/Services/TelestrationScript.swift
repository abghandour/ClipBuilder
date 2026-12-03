import Foundation

/// The spoken script of a drawing and its sync with the figures.
///
/// A figure may carry a sentence (`Figure.say`) and the drawing a closing one
/// (`Telestration.summary`). The sync is `Figure.wait`: a figure starts when
/// its sentence starts, and the next one waits until that sentence is over.
/// `paced` sets the waits from the sentences' lengths, estimated from the
/// word count until a voice has been generated and measured after.
///
/// Pure, so it is tested without audio.
nonisolated enum TelestrationScript {
    nonisolated struct Cue: Equatable, Sendable {
        /// Seconds from the start of the pause.
        var start: Double
        var text: String
        /// The figure the sentence belongs to; nil for the summary.
        var figure: Int?
    }

    /// Unhurried commentary, as a generated voice reads it.
    static let wordsPerSecond = 2.6
    static let minimumSpoken = 0.8
    /// The breath between two sentences.
    static let gap = 0.15
    /// Silence after the last word before the drawing fades.
    static let tail = 0.3
    /// The stay of a paced drawing is never shorter than this.
    static let minimumStay = 1.0
    /// The render accepts a drawing no longer than this.
    static var limit: Double { StrikeFreezeRules.drawingHoldRange.upperBound }

    static func words(in text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    /// How long a sentence takes to say, before any voice exists.
    static func seconds(for text: String) -> Double {
        max(minimumSpoken, Double(words(in: text)) / wordsPerSecond)
    }

    static func hasScript(_ drawing: Telestration) -> Bool {
        drawing.summary != nil || drawing.figures.contains { $0.say != nil }
    }

    /// The sentences in the order they are said: each figure's, then the
    /// summary. `durations` are measured lengths in that same order.
    private static func sentences(of drawing: Telestration,
                                  durations: [Double]?) -> (figures: [Double?], summary: Double?) {
        var index = 0
        func length(_ text: String?) -> Double? {
            guard let text else { return nil }
            defer { index += 1 }
            if let durations, index < durations.count, durations[index].isFinite, durations[index] > 0 {
                return durations[index]
            }
            return seconds(for: text)
        }
        let figures = drawing.figures.map { length($0.say) }
        return (figures, length(drawing.summary))
    }

    /// The script with the second inside the pause at which each sentence
    /// starts. On a paced drawing every sentence starts with its figure.
    static func cues(of drawing: Telestration, durations: [Double]? = nil) -> [Cue] {
        let lengths = sentences(of: drawing, durations: durations)
        let starts = TelestrationRules.starts(of: drawing)
        var cues: [Cue] = [], spokenUntil = 0.0
        for (index, figure) in drawing.figures.enumerated() {
            guard let text = figure.say, let length = lengths.figures[index] else { continue }
            let start = max(starts[index], cues.isEmpty ? 0 : spokenUntil + gap)
            cues.append(Cue(start: start, text: text, figure: index))
            spokenUntil = start + length
        }
        if let text = drawing.summary, let length = lengths.summary {
            let drawn = drawing.waits + Double(drawing.figures.count) * drawing.drawSpeed
            let start = max(drawn, cues.isEmpty ? 0 : spokenUntil + gap)
            cues.append(Cue(start: start, text: text, figure: nil))
            spokenUntil = start + length
        }
        return cues
    }

    /// The drawing with its waits and stay set so that each figure begins
    /// with its sentence and the drawing stays until the last word is out.
    /// A drawing without a script loses its waits and keeps its stay.
    static func paced(_ drawing: Telestration, durations: [Double]? = nil) -> Telestration {
        var paced = drawing
        guard hasScript(drawing) else {
            for index in paced.figures.indices { paced.figures[index].wait = nil }
            return paced
        }
        let lengths = sentences(of: drawing, durations: durations)
        var spokenUntil: Double?, previousStart: Double?
        for index in paced.figures.indices {
            let earliest = previousStart.map { $0 + paced.drawSpeed } ?? 0
            let start = max(earliest, spokenUntil.map { $0 + gap } ?? 0)
            let wait = ((start - earliest) * 100).rounded() / 100
            paced.figures[index].wait = wait >= 0.01 ? min(Telestration.Figure.maximumWait, wait) : nil
            let actual = earliest + paced.figures[index].waited
            if let length = lengths.figures[index] { spokenUntil = actual + length }
            previousStart = actual
        }
        let drawn = previousStart.map { $0 + paced.drawSpeed } ?? 0
        var end = spokenUntil ?? 0
        if let length = lengths.summary { end = max(drawn, spokenUntil.map { $0 + gap } ?? 0) + length }
        let needed = max(minimumStay, end + tail - drawn)
        paced.stay = min(Telestration.maximumStay, (needed * 10).rounded(.up) / 10)
        return fitted(paced)
    }

    /// The drawing with its words as they are stored: trimmed, and absent
    /// when nothing is left. Fields hold what is typed until then.
    static func tidied(_ drawing: Telestration) -> Telestration {
        var tidy = drawing
        tidy.summary = Telestration.spoken(drawing.summary)
        for index in tidy.figures.indices { tidy.figures[index].say = Telestration.spoken(tidy.figures[index].say) }
        if let caption = drawing.caption {
            let trimmed = Telestration.Caption(kicker: Telestration.spoken(caption.kicker), line: Telestration.spoken(caption.line))
            tidy.caption = trimmed.isEmpty ? nil : trimmed
        }
        return tidy
    }

    /// Keeps a paced drawing inside the render limit: the stay gives way
    /// first, then every wait by the same share.
    static func fitted(_ drawing: Telestration) -> Telestration {
        var fitted = drawing
        var over = fitted.duration - limit
        guard over > 0 else { return fitted }
        let spare = max(0, fitted.stay - minimumStay)
        fitted.stay -= min(spare, over)
        over = fitted.duration - limit
        let waits = fitted.waits
        guard over > 0, waits > 0 else { return fitted }
        let share = max(0, (waits - over) / waits)
        for index in fitted.figures.indices {
            let wait = (fitted.figures[index].waited * share * 100).rounded(.down) / 100
            fitted.figures[index].wait = wait >= 0.01 ? wait : nil
        }
        return fitted
    }

    /// The script as plain text, one sentence a line.
    static func transcript(of drawing: Telestration) -> String {
        (drawing.figures.compactMap(\.say) + [drawing.summary].compactMap { $0 }).joined(separator: "\n")
    }
}
