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

    /// Why a stretch counts as this person speaking alone.
    enum Basis: Sendable, Equatable {
        /// The user gave these lines to the person.
        case setByHand
        /// The speaker map named the person with at least `sure` confidence.
        case sure
        /// The speaker map named the person, less sure; used only when little else is there.
        case unsure
    }

    /// One stretch of the person alone that a clone could use.
    struct Clip: Sendable, Equatable, Identifiable {
        let videoID: Int64
        let start: Double
        let end: Double
        let basis: Basis
        /// The speaker map's mean confidence over the stretch (1 for lines set by hand).
        let confidence: Double
        /// An edge was cut back because another or an unknown voice was close.
        let trimmed: Bool
        /// The transcript words under the stretch, for the list.
        let text: String
        /// The default pick takes this stretch (or its first `picked` seconds).
        let picked: Double
        /// Measured sound, when the video's audio quality was measured.
        var quality: VoiceAudioQuality.Clip? = nil
        var duration: Double { end - start }
        var id: String { "\(videoID)|\(start)" }
    }

    /// Every clean stretch of one video, in the order the list shows them.
    struct VideoClips: Sendable, Equatable, Identifiable {
        let videoID: Int64
        let clips: [Clip]
        var id: Int64 { videoID }
        /// Sure speech with no measured problem.
        var clearSeconds: Double {
            clips.filter { $0.basis != .unsure && $0.quality?.isPoor != true }.reduce(0) { $0 + $1.duration }
        }
        var pickedSeconds: Double { clips.reduce(0) { $0 + $1.picked } }
    }

    struct Candidates: Sendable, Equatable {
        /// Best video first: the one being dubbed, then the most clear speech.
        let videos: [VideoClips]
        let selection: Selection
    }

    /// One video gives this much: the default pick stays in that video.
    static let oneVideoEnough = 60.0

    private struct Spans {
        var clear: [Int64: [Range<Double>]] = [:]
        /// Clear stretches whose measured sound is poor: used only to top up.
        var poorClear: [Int64: [Range<Double>]] = [:]
        var unsure: [Int64: [Range<Double>]] = [:]
        var corrected: [Int64: [Range<Double>]] = [:]
        /// Other and unknown voices, with their margins: an edge on one was trimmed.
        var others: [Int64: [Range<Double>]] = [:]
        var own: [Int64: [SpeakerTurn]] = [:]
        var videoIDs: [Int64] = []
    }

    private static func spans(personKey: String, turns: [SpeakerTurn], transcripts: [TranscriptRow],
                              preferredVideoID: Int64?, quality: [Int64: VoiceAudioQuality.Profile]) -> Spans {
        let turnsByVideo = Dictionary(grouping: turns.filter {
            $0.start.isFinite && $0.end.isFinite && $0.end > max(0, $0.start)
        }, by: \.videoID)
        let rowsByVideo = Dictionary(grouping: transcripts.filter {
            !$0.isTranslation && $0.speakerKey != nil
                && $0.startTime.isFinite && $0.endTime.isFinite && $0.endTime > $0.startTime
        }, by: \.videoID)
        var result = Spans()
        // A video counts when the map named the person in it or the user gave them a line there.
        let ids = Set(turnsByVideo.keys).union(rowsByVideo.filter { $0.value.contains { $0.speakerKey == personKey } }.keys)
        for id in ids {
            let videoTurns = turnsByVideo[id] ?? []
            let rows = rowsByVideo[id] ?? []
            // Lines the user gave to this person are theirs, whatever the speaker map heard.
            let corrected = rows.filter { $0.speakerKey == personKey }.map { $0.startTime..<$0.endTime }
            // Unknown speakers also block: they are not proven to be this person.
            let others = subtracting(corrected, from: videoTurns.filter { $0.personKey != personKey }
                    .map { max(0, $0.start - 0.3)..<($0.end + 0.3) })
                + rows.filter { $0.speakerKey != personKey }.map { $0.startTime..<$0.endTime }
            let own = videoTurns.filter { $0.personKey == personKey }
            let sureSource = merged(corrected + own.filter { $0.confidence >= sure }.map { max(0, $0.start)..<$0.end })
            let sureSpans = subtracting(others, from: sureSource)
            let isPoor: (Range<Double>) -> Bool = { span in
                quality[id].flatMap { VoiceAudioQuality.clip($0, start: span.lowerBound, end: span.upperBound) }?.isPoor ?? false
            }
            result.clear[id] = sureSpans.filter { !isPoor($0) }
            result.poorClear[id] = sureSpans.filter(isPoor)
            let unsureSource = merged(own.filter { $0.confidence < sure }.map { max(0, $0.start)..<$0.end })
            result.unsure[id] = subtracting(others + sureSpans, from: unsureSource)
            result.corrected[id] = merged(corrected)
            result.others[id] = merged(others)
            result.own[id] = own
        }
        // Only stretches long enough to be used: a trimmed sliver ranks nothing.
        func total(_ spans: [Int64: [Range<Double>]], _ id: Int64) -> Double {
            (spans[id] ?? []).filter { length($0) >= 1.5 }.reduce(0) { $0 + length($1) }
        }
        // Clean speech first, then noisy sure speech, then unsure: when every
        // video is noisy the one with the most speech still leads alone.
        func rank(_ id: Int64) -> [Double] { [total(result.clear, id), total(result.poorClear, id), total(result.unsure, id)] }
        result.videoIDs = ids.sorted {
            if ($0 == preferredVideoID) != ($1 == preferredVideoID) { return $0 == preferredVideoID }
            let a = rank($0), b = rank($1)
            return a == b ? $0 < $1 : b.lexicographicallyPrecedes(a)
        }
        return result
    }

    /// One video is used up before the next: a second room and microphone
    /// only blur the voice, so once one video gives `oneVideoEnough` the
    /// pick stays there. `preferredVideoID` (the video being dubbed) comes
    /// first, then whichever has the most clear speech.
    static func select(personKey: String, name: String, turns: [SpeakerTurn], transcripts: [TranscriptRow],
                       preferredVideoID: Int64? = nil, quality: [Int64: VoiceAudioQuality.Profile] = [:]) -> Selection {
        let found = spans(personKey: personKey, turns: turns, transcripts: transcripts, preferredVideoID: preferredVideoID,
                          quality: quality)
        let videoIDs = found.videoIDs
        var selected: [Sample] = []
        var seconds = 0.0
        // Long stretches first; short answers only top up.
        func take(_ spans: [Int64: [Range<Double>]], pieces: [ClosedRange<Double>]) {
            for id in videoIDs {
                // Enough from the videos already used: no second room.
                if seconds >= oneVideoEnough, !selected.contains(where: { $0.videoID == id }) { return }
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
        take(found.clear, pieces: [3...Double.greatestFiniteMagnitude, 1.5...3])
        // Music, crowd or noise measured: only when little else is there.
        if seconds < enough { take(found.poorClear, pieces: [3...Double.greatestFiniteMagnitude, 1.5...3]) }
        if seconds < enough { take(found.unsure, pieces: [3...Double.greatestFiniteMagnitude]) }
        let order = Dictionary(uniqueKeysWithValues: videoIDs.enumerated().map { ($1, $0) })
        selected.sort { ($0.videoID == $1.videoID) ? $0.start < $1.start : (order[$0.videoID] ?? 0) < (order[$1.videoID] ?? 0) }
        let reason = seconds < minimum
            ? "Only \(Int(seconds.rounded(.down))) s of \(name) alone; analyze more of their footage or pick a voice."
            : nil
        return Selection(ranges: selected, reason: reason)
    }

    /// Every stretch a clone could use, per video, best video first, with
    /// the default pick marked. Within a video: lines set by hand, then sure,
    /// then unsure; longer first. Stretches under 1.5 s are left out.
    static func candidates(personKey: String, name: String, turns: [SpeakerTurn], transcripts: [TranscriptRow],
                           preferredVideoID: Int64? = nil, quality: [Int64: VoiceAudioQuality.Profile] = [:]) -> Candidates {
        let found = spans(personKey: personKey, turns: turns, transcripts: transcripts, preferredVideoID: preferredVideoID,
                          quality: quality)
        let selection = select(personKey: personKey, name: name, turns: turns, transcripts: transcripts,
                               preferredVideoID: preferredVideoID, quality: quality)
        let rowsByVideo = Dictionary(grouping: transcripts.filter { !$0.isTranslation }, by: \.videoID)
        let videos = found.videoIDs.compactMap { id -> VideoClips? in
            let others = found.others[id] ?? []
            let corrected = found.corrected[id] ?? []
            let own = found.own[id] ?? []
            func clip(_ span: Range<Double>, unsure: Bool) -> Clip {
                let byHand = !unsure && corrected.contains { $0.overlaps(span) && $0.lowerBound <= span.lowerBound + 0.05
                    && $0.upperBound >= span.upperBound - 0.05 }
                let under = own.filter { $0.start < span.upperBound && $0.end > span.lowerBound }
                let weight = under.reduce(0) { $0 + min($1.end, span.upperBound) - max($1.start, span.lowerBound) }
                let confidence = byHand ? 1 : weight > 0
                    ? under.reduce(0) { $0 + $1.confidence * (min($1.end, span.upperBound) - max($1.start, span.lowerBound)) } / weight
                    : 0
                let trimmed = others.contains {
                    abs($0.upperBound - span.lowerBound) < 0.01 || abs($0.lowerBound - span.upperBound) < 0.01
                }
                let text = (rowsByVideo[id] ?? []).filter { $0.startTime < span.upperBound && $0.endTime > span.lowerBound }
                    .sorted { $0.startTime < $1.startTime }.map { spoken(in: span, row: $0) }
                    .filter { !$0.isEmpty }.joined(separator: " ")
                let picked = selection.ranges.filter { $0.videoID == id && $0.start == span.lowerBound }
                    .reduce(0) { $0 + $1.duration }
                return Clip(videoID: id, start: span.lowerBound, end: span.upperBound,
                            basis: byHand ? .setByHand : unsure ? .unsure : .sure,
                            confidence: confidence, trimmed: trimmed, text: text, picked: picked,
                            quality: quality[id].flatMap { VoiceAudioQuality.clip($0, start: span.lowerBound, end: span.upperBound) })
            }
            let rank: (Basis) -> Int = { $0 == .setByHand ? 0 : $0 == .sure ? 1 : 2 }
            let clips = ((found.clear[id] ?? []).map { clip($0, unsure: false) }
                         + (found.poorClear[id] ?? []).map { clip($0, unsure: false) }
                         + (found.unsure[id] ?? []).map { clip($0, unsure: true) })
                .filter { $0.duration >= 1.5 }
                .sorted { a, b in
                    if rank(a.basis) != rank(b.basis) { return rank(a.basis) < rank(b.basis) }
                    let aPoor = a.quality?.isPoor ?? false, bPoor = b.quality?.isPoor ?? false
                    if aPoor != bPoor { return !aPoor }
                    return a.duration == b.duration ? a.start < b.start : a.duration > b.duration
                }
            return clips.isEmpty ? nil : VideoClips(videoID: id, clips: clips)
        }
        return Candidates(videos: videos, selection: selection)
    }

    /// The words of a line said inside the stretch; the whole line when it
    /// has no word timing.
    private static func spoken(in span: Range<Double>, row: TranscriptRow) -> String {
        guard let json = row.wordsJSON, let data = json.data(using: .utf8),
              let words = try? JSONDecoder().decode([TranscriptWord].self, from: data), !words.isEmpty else { return row.text }
        return words.filter { ($0.start + $0.end) / 2 >= span.lowerBound && ($0.start + $0.end) / 2 < span.upperBound }
            .map { $0.word.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    }

    /// Whether to suggest ElevenLabs' noise removal for footage of this
    /// type, and why; nil when the type says nothing.
    static func noiseSuggestion(for type: VideoType?) -> (on: Bool, why: String)? {
        switch type {
        case .fight, .training, .recap: (true, "On suggested: gym or crowd noise")
        case .interview, .podcast: (false, "Off suggested: \(type == .podcast ? "podcast" : "interview") audio")
        case .talkingHead: (false, "Off suggested: talking-head audio")
        case .screen, .other, nil: nil
        }
    }

    /// The clips the user ticked, in list order, cut to the two-minute target.
    static func selection(from clips: [Clip], name: String) -> Selection {
        var ranges: [Sample] = []
        var seconds = 0.0
        for clip in clips {
            let remaining = target - seconds
            guard remaining >= 1 else { break }
            let sample = Sample(videoID: clip.videoID, start: clip.start, end: min(clip.end, clip.start + remaining))
            ranges.append(sample)
            seconds += sample.duration
        }
        let reason = seconds < minimum
            ? "Only \(Int(seconds.rounded(.down))) s of \(name) picked; pick at least \(Int(minimum)) s."
            : nil
        return Selection(ranges: ranges, reason: reason)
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
