import Foundation

/// Which speech goes to ElevenLabs for a clone: up to two minutes of the
/// person alone, from anywhere in their footage. Pure selection: no database,
/// media work, or network calls.
nonisolated enum VoiceCloneSampler {
    struct Sample: Sendable, Equatable {
        let videoID: Int64
        let start: Double
        let end: Double
        var duration: Double { end - start }
    }

    struct Selection: Sendable, Equatable {
        let ranges: [Sample]
        let reason: String?
        var seconds: Double { ranges.reduce(0) { $0 + $1.duration } }
    }

    static let target = 120.0
    /// Less than this is not enough to clone from.
    static let minimum = 10.0
    /// Below this, turns the speaker map is unsure of are used too.
    private static let enough = 30.0
    private static let sure = 0.6

    /// One video is used up before the next: a second room and microphone
    /// only blur the voice. `preferredVideoID` (the video being dubbed) comes
    /// first, then whichever has the most clear speech.
    static func select(personKey: String, name: String, turns: [SpeakerTurn], transcripts: [TranscriptRow],
                       preferredVideoID: Int64? = nil) -> Selection {
        let turnsByVideo = Dictionary(grouping: turns.filter {
            $0.start.isFinite && $0.end.isFinite && $0.end > max(0, $0.start)
        }, by: \.videoID)
        let rowsByVideo = Dictionary(grouping: transcripts.filter {
            !$0.isTranslation && $0.speakerKey != nil
                && $0.startTime.isFinite && $0.endTime.isFinite && $0.endTime > $0.startTime
        }, by: \.videoID)
        var clear: [Int64: [Range<Double>]] = [:]
        var unsure: [Int64: [Range<Double>]] = [:]
        for (id, videoTurns) in turnsByVideo {
            let rows = rowsByVideo[id] ?? []
            // Lines the user gave to this person are theirs, whatever the speaker map heard.
            let corrected = rows.filter { $0.speakerKey == personKey }.map { $0.startTime..<$0.endTime }
            // Unknown speakers also block: they are not proven to be this person.
            let others = subtracting(corrected, from: videoTurns.filter { $0.personKey != personKey }
                    .map { max(0, $0.start - 0.3)..<($0.end + 0.3) })
                + rows.filter { $0.speakerKey != personKey }.map { $0.startTime..<$0.endTime }
            let own = videoTurns.filter { $0.personKey == personKey }
            let sureSpans = subtracting(others, from: merged(corrected + own.filter { $0.confidence >= sure }
                .map { max(0, $0.start)..<$0.end }))
            clear[id] = sureSpans
            unsure[id] = subtracting(others + sureSpans, from: merged(own.filter { $0.confidence < sure }
                .map { max(0, $0.start)..<$0.end }))
        }
        func total(_ id: Int64) -> Double { (clear[id] ?? []).reduce(0) { $0 + length($1) } }
        let videoIDs = turnsByVideo.keys.sorted {
            if ($0 == preferredVideoID) != ($1 == preferredVideoID) { return $0 == preferredVideoID }
            let a = total($0), b = total($1)
            return a == b ? $0 < $1 : a > b
        }
        var selected: [Sample] = []
        var seconds = 0.0
        // Long stretches first; short answers only top up.
        func take(_ spans: [Int64: [Range<Double>]], pieces: [ClosedRange<Double>]) {
            for id in videoIDs {
                for lengths in pieces {
                    let candidates = (spans[id] ?? []).filter { lengths.contains(length($0)) }
                        .sorted { length($0) == length($1) ? $0.lowerBound < $1.lowerBound : length($0) > length($1) }
                    for span in candidates {
                        let remaining = target - seconds
                        guard remaining >= 1 else { return }
                        let sample = Sample(videoID: id, start: span.lowerBound,
                                            end: min(span.upperBound, span.lowerBound + remaining))
                        // A long stretch was already taken in the first pass.
                        guard !selected.contains(where: { $0.videoID == id && $0.start == sample.start }) else { continue }
                        selected.append(sample)
                        seconds += sample.duration
                    }
                }
            }
        }
        take(clear, pieces: [3...Double.greatestFiniteMagnitude, 1.5...3])
        if seconds < enough { take(unsure, pieces: [3...Double.greatestFiniteMagnitude]) }
        let order = Dictionary(uniqueKeysWithValues: videoIDs.enumerated().map { ($1, $0) })
        selected.sort { ($0.videoID == $1.videoID) ? $0.start < $1.start : (order[$0.videoID] ?? 0) < (order[$1.videoID] ?? 0) }
        let reason = seconds < minimum
            ? "Only \(Int(seconds.rounded(.down))) s of \(name) alone; analyze more of their footage or pick a voice."
            : nil
        return Selection(ranges: selected, reason: reason)
    }

    private static func length(_ range: Range<Double>) -> Double { range.upperBound - range.lowerBound }

    private static func merged(_ ranges: [Range<Double>]) -> [Range<Double>] {
        var result: [Range<Double>] = []
        for range in ranges.filter({ !$0.isEmpty }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    private static func subtracting(_ blocks: [Range<Double>], from ranges: [Range<Double>]) -> [Range<Double>] {
        var result = ranges
        for block in merged(blocks) {
            result = result.flatMap { range -> [Range<Double>] in
                guard range.overlaps(block) else { return [range] }
                var pieces: [Range<Double>] = []
                if range.lowerBound < block.lowerBound { pieces.append(range.lowerBound..<block.lowerBound) }
                if range.upperBound > block.upperBound { pieces.append(block.upperBound..<range.upperBound) }
                return pieces
            }
        }
        return result
    }
}
