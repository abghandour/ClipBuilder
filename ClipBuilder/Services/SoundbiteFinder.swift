import Foundation

/// Soundbite finder: reads a video's transcript and surfaces the most
/// quotable self-contained moments — the lines worth building an interview
/// or recap reel around — each with a suggested overlay line.
nonisolated enum SoundbiteFinder {

    struct Soundbite: Identifiable, Sendable, Hashable {
        var start: Double
        var end: Double
        var quote: String
        var overlayLine: String
        var reason: String

        var id: Double { start }
    }

    /// Transcript budget per call (about 10k tokens): most interviews fit
    /// whole; a longer one is sampled across its whole length.
    static let maxTranscriptChars = 40000
    /// A long transcript is read as this many stretches spread over the video.
    static let sampleWindows = 12

    /// The transcript lines the model reads. All of them when they fit the
    /// budget; otherwise the timeline is cut into `windows` equal parts and
    /// each part gives a run of consecutive lines from its start (a part that
    /// needs less leaves its share to the later ones), with a marker where
    /// lines are left out. `sampled` says whether anything was left out.
    static func transcriptLines(_ rows: [TranscriptRow], budget: Int = maxTranscriptChars,
                                windows: Int = sampleWindows) -> (lines: [String], sampled: Bool) {
        let rows = rows.sorted { $0.startTime < $1.startTime }
        var all = rows.map { String(format: "[%.1f–%.1f] %@", $0.startTime, $0.endTime, $0.text) }
        guard all.reduce(0, { $0 + $1.count + 1 }) > budget, let first = rows.first else { return (all, false) }
        let lastEnd = rows.map(\.endTime).max() ?? first.endTime
        let windows = max(1, windows)
        let span = max(lastEnd - first.startTime, 0.001)
        let part = span / Double(windows)
        // Row indices per part, by start time.
        var parts = Array(repeating: [Int](), count: windows)
        for (index, row) in rows.enumerated() {
            let slot = min(windows - 1, Int((row.startTime - first.startTime) / part))
            parts[slot].append(index)
        }
        var kept: [Int] = []
        var left = budget
        for (slot, indices) in parts.enumerated() {
            let share = left / (windows - slot)
            var used = 0
            for index in indices {
                let cost = all[index].count + 1
                if used + cost > share {
                    // A part never comes back empty for one long line: its
                    // start is cut to the share.
                    if used == 0, share > 1 {
                        all[index] = String(all[index].prefix(share - 1))
                        kept.append(index)
                        used = share
                    }
                    break
                }
                kept.append(index)
                used += cost
            }
            left -= used
        }
        var lines: [String] = []
        var previous: Int?
        for index in kept {
            if let previous, index > previous + 1 {
                lines.append(String(format: "[… %.0f–%.0f s left out to fit; the talk goes on …]",
                                    rows[previous].endTime, rows[index].startTime))
            }
            lines.append(all[index])
            previous = index
        }
        if let previous, previous < rows.count - 1 {
            lines.append(String(format: "[… %.0f–%.0f s left out to fit …]", rows[previous].endTime, lastEnd))
        }
        return (lines, true)
    }

    /// `direction`: what the user asked for (a mood or their own words), or nil.
    /// `target`: the reel's length in seconds, when there is one. `avoiding`:
    /// stretches already in the reel (Suggest Again), to be replaced by others.
    static func prompt(video: VideoRecord, transcript: [TranscriptRow], direction: String? = nil,
                       target: Double? = nil, avoiding: [ClosedRange<Double>] = [], rules: [String] = []) -> String {
        prompt(video: video, lines: transcriptLines(transcript), direction: direction, target: target, avoiding: avoiding, rules: rules)
    }

    /// The prompt and whether the transcript was sampled, built off the main actor.
    @concurrent
    static func preparedPrompt(video: VideoRecord, transcript: [TranscriptRow], direction: String?,
                               target: Double?, avoiding: [ClosedRange<Double>], rules: [String] = []) async -> (prompt: String, sampled: Bool) {
        let lines = transcriptLines(transcript)
        return (prompt(video: video, lines: lines, direction: direction, target: target, avoiding: avoiding, rules: rules), lines.sampled)
    }

    static func prompt(video: VideoRecord, lines transcript: (lines: [String], sampled: Bool), direction: String?,
                       target: Double?, avoiding: [ClosedRange<Double>], rules: [String] = []) -> String {
        let (lines, sampled) = transcript
        return """
        You are mining a \(Int(video.duration))s video's transcript for SOUNDBITES — the short, self-contained spoken moments a short-form reel could be built around: a bold claim, a raw emotion, a sharp insight, a funny line, a quotable answer.

        ## TRANSCRIPT of "\(video.filename)" (each line is [start–end] in seconds\(sampled ? "; the video is long, so stretches from across all of it are shown" : ""))
        \(lines.joined(separator: "\n"))

        \(direction.map { "## WHAT THIS REEL IS AFTER\n\($0)\nThis decides the pick: a moment that fits it beats a stronger moment that does not. Among the moments that fit, prefer the strongest.\n\n" } ?? "")\(PostRules.section(rules))\(avoidSection(avoiding))## OUTPUT
        Pick 5–8 soundbites, RANKED BEST FIRST: the first one is the one you would open the reel with. \(lengthLine(target)) Each must stand on its own without setup and start and end at natural sentence boundaries. Return ONLY a JSON object:
        {"soundbites": [{"start": <seconds>, "end": <seconds>, "quote": "<the words, verbatim from the transcript>", "overlay_line": "<a punchy on-screen caption for it, at most 8 words>", "why": "<at most 12 words on why it lands>"}]}
        Fewer is fine when the material is thin; never invent words the transcript doesn't contain.
        """
    }

    /// Find All Moods' transcript budget: its model reads far more than the
    /// quick one, and the answer is kept, so long interviews go in whole.
    static let allMoodsTranscriptChars = 100_000

    /// Every mood in one call.
    @concurrent
    static func allMoodsPrompt(video: VideoRecord, transcript: [TranscriptRow], target: Double?, rules: [String] = []) async -> (prompt: String, sampled: Bool) {
        let (lines, sampled) = transcriptLines(transcript, budget: allMoodsTranscriptChars)
        let moods = NanoMood.allCases
            .map { "- \($0.rawValue): \($0.passages ?? "Pick the strongest moments of the whole video, whatever their mood.")" }
        let lists = NanoMood.allCases.dropFirst().map { "\"\($0.rawValue)\": [...]" }.joined(separator: ", ")
        return ("""
        You are mining a \(Int(video.duration))s video's transcript for SOUNDBITES — the short, self-contained spoken moments a short-form reel could be built around: a bold claim, a raw emotion, a sharp insight, a funny line, a quotable answer.

        ## TRANSCRIPT of "\(video.filename)" (each line is [start–end] in seconds\(sampled ? "; the video is long, so stretches from across all of it are shown" : ""))
        \(lines.joined(separator: "\n"))

        ## MOODS
        \(moods.joined(separator: "\n"))

        For each mood on its own, go through the whole transcript again: a moment that fits the mood beats a stronger moment that does not. The same moment may appear under several moods when it truly fits each.

        \(PostRules.section(rules))## OUTPUT
        For every mood pick up to 6 soundbites, RANKED BEST FIRST: the first one is the one you would open that mood's reel with. \(lengthLine(target)) Each must stand on its own without setup and start and end at natural sentence boundaries. Return ONLY a JSON object with one list per mood:
        {"\(NanoMood.allCases[0].rawValue)": [{"start": <seconds>, "end": <seconds>, "quote": "<the words, verbatim from the transcript>"}], \(lists)}
        Fewer, or an empty list, is right when the video has little of a mood; never invent words the transcript doesn't contain.
        """, sampled)
    }

    /// The moods the model answered for, best first in each; a mood it left
    /// out is missing, one it found nothing for is empty.
    static func parseMoods(_ response: String, duration: Double) -> [NanoMood: [Soundbite]] {
        guard let object = AIResponseParser.jsonObject(from: response) else { return [:] }
        return NanoMood.allCases.reduce(into: [:]) { result, mood in
            guard let raw = object[mood.rawValue] as? [[String: Any]] else { return }
            result[mood] = soundbites(raw, duration: duration)
        }
    }

    /// The reel's length decides how long each soundbite should be.
    static func lengthLine(_ target: Double?) -> String {
        guard let target, target > 0 else { return "Each runs roughly 5–25 seconds." }
        let seconds = Int(target.rounded())
        return "The reel runs about \(seconds) seconds, so the best one alone should fill most of it: aim for \(max(4, seconds / 2))–\(max(8, Int(Double(seconds) * 1.2))) seconds each."
    }

    /// Suggest Again: what the reel holds now, so the model offers something else.
    static func avoidSection(_ avoiding: [ClosedRange<Double>]) -> String {
        guard !avoiding.isEmpty else { return "" }
        let spans = avoiding.map { String(format: "[%.1f–%.1f]", $0.lowerBound, $0.upperBound) }.joined(separator: ", ")
        return "## ALREADY USED\nThe reel already has \(spans). The user asked for different moments: pick from elsewhere in the transcript, and do not overlap these.\n\n"
    }

    /// The soundbites in the model's order (best first); sort by `start` to show them in video order.
    static func parse(_ response: String, duration: Double) -> [Soundbite] {
        guard let object = AIResponseParser.jsonObject(from: response),
              let raw = object["soundbites"] as? [[String: Any]] else { return [] }
        return soundbites(raw, duration: duration)
    }

    private static func soundbites(_ raw: [[String: Any]], duration: Double) -> [Soundbite] {
        raw.compactMap { entry in
            let start = (entry["start"] as? NSNumber)?.doubleValue ?? -1
            let end = (entry["end"] as? NSNumber)?.doubleValue ?? -1
            guard start >= 0, end > start, start < duration,
                  let quote = (entry["quote"] as? String)?
                      .trimmingCharacters(in: .whitespacesAndNewlines), !quote.isEmpty
            else { return nil }
            return Soundbite(start: start, end: min(end, duration),
                             quote: quote,
                             overlayLine: (entry["overlay_line"] as? String)?
                                 .trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                             reason: (entry["why"] as? String)?
                                 .trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        }
    }
}
