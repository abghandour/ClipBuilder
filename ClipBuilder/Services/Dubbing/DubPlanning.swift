import Foundation

/// Source rows and turns are keyed by clip UID so repeated scenes and sources
/// cannot borrow another video's transcript. Callers resolve scene-only clips'
/// sourceStart/sourceEnd before planning, just as the renderer does.
nonisolated enum DubPlanning {
    /// The source range whose speech a clip plays; nil for a clip the dub skips.
    static func spokenRange(_ clip: TimelineClip, in document: TimelineDocument) -> Range<Double>? {
        guard clip.hold != true, !clip.muted, !clip.bumper, !clip.isCutaway, clip.duration > 0,
              !(document.trackSettings.indices.contains(clip.track) && document.trackSettings[clip.track].muted)
        else { return nil }
        let speed = clip.speed ?? 1
        guard speed.isFinite, speed > 0, let start = clip.sourceStart, start.isFinite else { return nil }
        let end = min(clip.sourceEnd ?? (start + clip.duration * speed), start + clip.duration * speed)
        return end > start ? start..<end : nil
    }

    /// `phrases` are the lines a clip cuts (`DubClipPhrases`), with the words to say.
    static func lines(document: TimelineDocument, rows: [UUID: [TranscriptRow]],
                      turns: [UUID: [SpeakerTurn]], settings: DubSettings,
                      phrases: DubClipPhrases.Found = [:]) -> [DubLine] {
        let freezes = DubFreezes.intervals(in: document)
        var result: [DubLine] = []
        for clip in document.videoTrack {
            guard let range = spokenRange(clip, in: document) else { continue }
            let speed = clip.speed ?? 1, sourceStart = range.lowerBound, sourceEnd = range.upperBound
            for row in rows[clip.uid] ?? [] where row.isTranslation && row.language == settings.language {
                let start = max(sourceStart, row.startTime), end = min(sourceEnd, row.endTime)
                let span = row.endTime - row.startTime
                let phrase = phrases[clip.uid]?[row.id]
                // With no word times to go by, a row barely inside a clip
                // edge is dropped. A clip that sits
                // inside one long row (a transcript pick of a few words) keeps
                // the row: it covers most of the clip, so it is the clip's speech.
                guard span > 0, end > start,
                      phrase != nil || keeps(start..<end, of: row, in: range) else { continue }
                let text = phrase?.text ?? trimmedText(row, start: start, end: end)
                guard !text.isEmpty else { continue }
                let speaker = speaker(of: row, turns: turns[clip.uid] ?? [])
                result.append(DubLine(clipUID: clip.uid, speakerKey: speaker,
                    voice: settings.voices[speaker] ?? settings.voices["unknown"] ?? "", text: text,
                    sourceStart: start, sourceEnd: end,
                    start: clip.startTime + (start - sourceStart) / speed, duration: (end - start) / speed,
                    takeSource: DubTakeSource(videoID: row.videoID, transcriptionKey: row.transcriptionKey ?? "",
                        rowStart: row.startTime, rowEnd: row.endTime, language: row.language, text: row.text, wordsJSON: row.wordsJSON),
                    plannedText: text, plannedSpeaker: speaker, cut: phrase?.cut, wordsEdit: phrase?.edit,
                    wordsKey: DubLineEdits.key(row, phrase: phrase, start: start, end: end)))
            }
        }
        // Stable input order breaks ties; overlapping speakers keep both lines.
        result = result.enumerated().sorted {
            $0.element.start == $1.element.start ? $0.offset < $1.offset : $0.element.start < $1.element.start
        }.map(\.element)
        let motionStarts = result.map { DubFreezes.motionTime($0.start, freezes: freezes) }
        var furthest: Int?
        for index in result.indices {
            if let previous = furthest {
                let end = motionStarts[previous] + result[previous].duration
                if motionStarts[index] < end {
                    result[index].tight = true
                    result[previous].tight = true
                }
                if motionStarts[index] + result[index].duration > end { furthest = index }
            } else {
                furthest = index
            }
        }
        guard !freezes.isEmpty else { return result }
        return result.map { line in
            var line = line
            // Preserve the exact original start outside a freeze: a motion
            // round-trip can otherwise perturb old JSON by a floating ulp.
            if let freeze = freezes.first(where: { $0.contains(line.start) }) {
                line.start = freeze.upperBound
            }
            return line
        }
    }

    /// Whether enough of a line is heard in a clip (or in all the pieces of
    /// one) to be said, when no word times tell which words those are.
    static func keeps(_ heard: Range<Double>, of row: TranscriptRow, in clip: Range<Double>) -> Bool {
        let length = heard.upperBound - heard.lowerBound
        return length / (row.endTime - row.startTime) >= 0.4 - 1e-9 || length / (clip.upperBound - clip.lowerBound) >= 0.5 - 1e-9
    }

    /// Who says a line: the transcript's own answer, else the speaker turn at its middle.
    static func speaker(of row: TranscriptRow, turns: [SpeakerTurn]) -> String {
        switch row.speaker {
        case .person(let key): return key
        case .unknown: return "unknown"
        case .automatic:
            let midpoint = (row.startTime + row.endTime) / 2
            return turns.first { $0.videoID == row.videoID && $0.start <= midpoint && midpoint < $0.end }?.personKey ?? "unknown"
        }
    }

    static func trimmedText(_ row: TranscriptRow, start: Double, end: Double) -> String {
        guard start > row.startTime || end < row.endTime else {
            return row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let json = row.wordsJSON, let data = json.data(using: .utf8),
           let words = try? JSONDecoder().decode([TranscriptWord].self, from: data), !words.isEmpty {
            return words.filter { $0.start >= start && $0.end <= end }.map(\.word)
                .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Translations usually have no word times. Give each word an equal
        // portion of the row, then keep only whole words within the trim.
        let words = row.text.split(whereSeparator: \.isWhitespace)
        let span = row.endTime - row.startTime
        let lower = min(words.count, max(0, Int(ceil((start - row.startTime) / span * Double(words.count) - 1e-9))))
        let upper = min(words.count, max(lower, Int(floor((end - row.startTime) / span * Double(words.count) + 1e-9))))
        return words[lower..<upper].joined(separator: " ")
    }

    /// Analyses before the people pass leave speaker turns as voice clusters
    /// with no person key. Give each cluster a roster person, the longest
    /// talking cluster to the VIP (interviewees answer at length), the rest in
    /// talk order, so lines carry a name and their own voice. Clusters left
    /// over get a "speaker-N" key so distinct voices never share one dub voice.
    static func namingTurns(_ turns: [SpeakerTurn], roster: [VideoPersonRecord]) -> [SpeakerTurn] {
        let unnamed = turns.filter { $0.personKey == nil }
        guard !unnamed.isEmpty else { return turns }
        var talk: [Int: Double] = [:]
        for turn in unnamed { talk[turn.cluster, default: 0] += max(0, turn.end - turn.start) }
        let clusters = talk.keys.sorted { (talk[$0] ?? 0, $1) > (talk[$1] ?? 0, $0) }
        let taken = Set(turns.compactMap(\.personKey))
        let offCamera = Set(unnamed.filter { $0.resolvedSide == .offCamera }.map(\.cluster))
        let people = roster.filter { !$0.key.isEmpty && !taken.contains($0.key) }
            .enumerated().sorted { ($0.element.isVIP ? 0 : 1, $0.offset) < ($1.element.isVIP ? 0 : 1, $1.offset) }
            .map(\.element.key)
        var keys: [Int: String] = [:]
        for (index, cluster) in clusters.filter({ !offCamera.contains($0) }).enumerated() {
            keys[cluster] = index < people.count ? people[index] : "speaker-\(cluster + 1)"
        }
        for cluster in offCamera { keys[cluster] = "speaker-\(cluster + 1)" }
        return turns.map { turn in
            var named = turn
            if named.personKey == nil { named.personKey = keys[turn.cluster] }
            return named
        }
    }

    /// Captions for a dubbed clip follow the spoken dub, not the source
    /// transcript's timing: each line's caption spans exactly its audible
    /// duration (in source seconds at the clip's speed), so the word reveal
    /// keeps pace with the voice. Lines are keyed by the clip's source range.
    /// `words` are the lines' own word clocks (`DubCaptionTiming`), in seconds
    /// from each line's start. `includingStarted` keeps a line already being
    /// spoken where the range begins, until the next one starts.
    static func captionSegments(lines: [DubLine], sourceStart: Double, sourceEnd: Double, speed: Double,
                                words: [UUID: [TranscriptWord]] = [:],
                                includingStarted: Bool = false) -> [TranscriptSegment] {
        guard speed.isFinite, speed > 0 else { return [] }
        let first = sourceStart - 0.01
        let spoken = lines.filter { $0.duration > 0 && $0.sourceStart < sourceEnd }
            .sorted { $0.sourceStart < $1.sourceStart }
        let next = spoken.first { $0.sourceStart >= first }?.sourceStart ?? .infinity
        var seen: Set<String> = []
        return spoken.compactMap { line in
            var end = line.sourceStart + line.duration * speed
            if line.sourceStart < first {
                end = min(end, next)
                guard includingStarted, end > sourceStart else { return nil }
            }
            // A moment the reel plays twice brings its line twice.
            guard seen.insert("\(line.sourceStart)|\(line.text)").inserted else { return nil }
            let clock = words[line.id]?.map { word in
                var word = word
                word.start = line.sourceStart + word.start * speed
                word.end = line.sourceStart + word.end * speed
                return word
            }
            return TranscriptSegment(start: line.sourceStart, end: end, text: line.text, words: clock)
        }
    }

    /// What the review sheet calls a speaker key with no roster name.
    static func speakerLabel(_ key: String) -> String {
        if key == "unknown" { return "Unknown speaker" }
        if key.hasPrefix("speaker-"), let number = Int(key.dropFirst("speaker-".count)) { return "Speaker \(number)" }
        return key
    }

    static func slot(for line: DubLine, next: DubLine?, freezes: [Range<Double>] = []) -> Double {
        let span = max(0, line.duration)
        guard let next else { return span } // No known trailing silence.
        let silence = freezes.reduce(0.0) { total, freeze in
            total + max(0, min(next.start, freeze.upperBound) - max(line.start, freeze.lowerBound))
        }
        return span + min(0.6, max(0, next.start - line.start - span - silence))
    }

    static func fit(duration: Double, slot: Double) -> (rate: Double, stretch: Double, tight: Bool) {
        guard duration.isFinite, slot.isFinite, slot > 0 else { return (1.25, 1.15, true) }
        let ratio = max(1, duration / slot)
        let rate = min(1.25, ratio)
        let stretch = min(1.15, max(1, ratio / rate))
        return (rate, stretch, duration / rate / stretch > slot + 1e-9)
    }

    /// Attack before the line and release after it. Max combines envelopes
    /// without double-ducking overlapping speakers or briefly raising gaps
    /// where two ramps cross. Commas are escaped for FFmpeg's filter parser.
    static func duckExpression(lines: [DubLine], level: Double, ramp: Double, freezes: [Range<Double>] = []) -> String {
        duckExpression(envelopes: DubSourceEnvelope.ranges(lines: lines, ramp: ramp, freezes: freezes),
            level: level, ramp: ramp)
    }

    static func duckExpression(envelopes ranges: [DubSourceEnvelope.Envelope], level: Double, ramp: Double) -> String {
        let envelopes = ranges.map { range in
            let start = number(range.start), end = number(range.end)
            guard ramp > 0 else { return "between(t\\,\(start)\\,\(end))" }
            return "max(0\\,min(1\\,min((t-\(number(range.attack)))/\(number(range.rise))\\,(\(number(range.release))-t)/\(number(range.fall)))))"
        }
        guard !envelopes.isEmpty else { return "1.0" }
        return "1-\(number(1 - min(1, max(0, level))))*(\(balancedMax(envelopes[...])))"
    }

    /// Combines terms with `max()` as a balanced tree. A left fold nests one
    /// level per line and ffmpeg's expression parser rejects a few hundred
    /// levels deep ("Error when evaluating the volume expression"); a balanced
    /// tree stays about log2(n) deep.
    static func balancedMax(_ terms: ArraySlice<String>) -> String {
        if terms.count == 1 { return terms[terms.startIndex] }
        let middle = terms.startIndex + terms.count / 2
        return "max(\(balancedMax(terms[..<middle]))\\,\(balancedMax(terms[middle...])))"
    }

    static func number(_ value: Double) -> String {
        String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
