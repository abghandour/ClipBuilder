import Foundation

/// A dub line shorter than the original leaves the speaker moving in silence:
/// lip sync redraws the mouth, never the hands. So the voice is slowed a
/// little and its phrases are placed where the original says that part of the
/// line, which leaves the quiet in the pauses instead of all at the end.
///
/// The paced voice is a file of its own in the dubs cache, so the mix, the
/// captions and lip sync all hear the same thing (December 30, 2026).
nonisolated struct DubPacing: Codable, Sendable, Equatable {
    /// When the original speaks, in timeline seconds from the line's start;
    /// pauses shorter than `pause` belong to the speech.
    var spoken: [Range<Double>]
    /// Set when the voice was paced; nil when it plays as it was made.
    var made: Made?
    /// The clip's speed `spoken` was read at; nil at normal speed.
    var speed: Double?

    struct Piece: Codable, Sendable, Equatable {
        /// Seconds in the voice as it was made.
        var from: Double
        var to: Double
        /// Where the piece starts in the paced voice.
        var at: Double
    }

    struct Made: Codable, Sendable, Equatable {
        /// The voice as it was made: a leaf name in the dubs cache.
        var source: String
        var sourceSeconds: Double
        /// FFmpeg's atempo, below 1: slower.
        var tempo: Double
        var pieces: [Piece]

        /// What was done, the same on every Mac (the file's name is not).
        var identity: String {
            ([number(tempo)] + pieces.map { [$0.from, $0.to, $0.at].map(number).joined(separator: "-") }).joined(separator: "|")
        }
        private func number(_ value: Double) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value) }

        /// A moment of the voice as it was made, on the paced voice's clock.
        func clock(_ time: Double) -> Double {
            guard let piece = pieces.last(where: { $0.from <= time }) ?? pieces.first else { return time }
            return piece.at + (min(piece.to, max(piece.from, time)) - piece.from) / tempo
        }

        /// Whether every cut, the end too, leaves the words of a voice that
        /// speaks at `speech` whole.
        func cutsInPauses(of speech: [Range<Double>]) -> Bool {
            guard let last = pieces.last, (speech.last?.upperBound ?? 0) <= last.to + 0.02 else { return false }
            return pieces.dropFirst().allSatisfy { piece in
                !speech.contains { $0.lowerBound + 0.02 < piece.from && piece.from < $0.upperBound - 0.02 }
            }
        }

        var seconds: Double { pieces.last.map { $0.at + ($0.to - $0.from) / tempo } ?? 0 }
    }

    /// Slower than this is heard as slow.
    static let slowest = 0.9
    /// Less missing than this is not seen.
    static let noticeable = 0.35
    /// A gap between the original's words this long is a pause.
    static let pause = 0.35
    /// Speech this close to one of the original's pauses belongs beside it.
    static let nearPause = 0.6
    /// The most quiet added in one place, unless the original pauses longer.
    static let longestGap = 0.9
    /// Kept after the last sound.
    static let tail = 0.1

    /// From the original's words between `start` and `end` of the recording.
    init?(words: [TranscriptWord], start: Double, end: Double, speed: Double) {
        guard speed.isFinite, speed > 0, end > start else { return nil }
        var spoken: [Range<Double>] = []
        for word in words where (word.start + word.end) / 2 >= start && (word.start + word.end) / 2 < end {
            let from = (max(start, word.start) - start) / speed, to = (min(end, word.end) - start) / speed
            guard to > from else { continue }
            if let last = spoken.last, from - last.upperBound < Self.pause {
                spoken[spoken.count - 1] = last.lowerBound..<max(last.upperBound, to)
            } else {
                spoken.append(from..<to)
            }
        }
        guard !spoken.isEmpty else { return nil }
        self.init(spoken: spoken)
        self.speed = speed == 1 ? nil : speed
    }

    /// When the original speaks after its clip's speed was changed.
    func at(speed new: Double) -> DubPacing {
        let factor = (speed ?? 1) / new
        guard new.isFinite, new > 0, abs(factor - 1) > 0.0005 else { return self }
        var result = self
        result.spoken = spoken.map { $0.lowerBound * factor..<$0.upperBound * factor }
        result.speed = new == 1 ? nil : new
        return result
    }

    /// `lines` with when the original speaks in each.
    static func planned(_ lines: [DubLine], document: TimelineDocument, originals: [UUID: [TranscriptRow]]) -> [DubLine] {
        let speeds = Dictionary(document.videoTrack.map { ($0.uid, $0.effectiveSpeed) }, uniquingKeysWith: { first, _ in first })
        return lines.map { line in
            guard let source = line.takeSource, let original = originals[line.clipUID]?.first(where: {
                !$0.isTranslation && $0.videoID == source.videoID && ($0.transcriptionKey ?? "") == source.transcriptionKey
                    && abs($0.startTime - source.rowStart) < 0.02 && abs($0.endTime - source.rowEnd) < 0.02
            }) else { return line }
            var line = line
            line.pacing = DubPacing(words: DubClipPhrases.words(of: original), start: line.sourceStart, end: line.sourceEnd,
                                    speed: speeds[line.clipUID] ?? 1)
            return line
        }
    }

    /// Seconds the original speaks, its pauses left out.
    var voiced: Double { length(spoken) }

    init(spoken: [Range<Double>], made: Made? = nil) {
        self.spoken = spoken
        self.made = made
    }

    /// When the original stops speaking.
    var span: Double { spoken.last?.upperBound ?? 0 }

    /// How the voice is paced; nil when it lasts long enough as it is.
    /// `speech` is when the voice says something, `seconds` its whole length.
    func plan(speech: [Range<Double>], seconds: Double) -> (tempo: Double, pieces: [Piece])? {
        guard let last = speech.last, seconds.isFinite, seconds > 0, span.isFinite else { return nil }
        let heard = min(seconds, last.upperBound + Self.tail)
        guard heard < span - Self.noticeable else { return nil }
        // Speech against speech first: the original's pauses are kept as
        // pauses. Still short: slowed for the whole of its time.
        let voiced = length(speech), original = length(spoken)
        var best: (tempo: Double, pieces: [Piece])?
        for share in [speech.count > 1 && original > 0 ? max(voiced / original, heard / span) : 1, heard / span] {
            let tempo = (min(1, max(Self.slowest, share)) * 1000).rounded() / 1000
            let pieces = pieces(speech: speech, heard: heard, tempo: tempo)
            best = (tempo, pieces)
            if let end = pieces.last.map({ $0.at + ($0.to - $0.from) / tempo }), span - end <= Self.noticeable { break }
        }
        guard let best, best.tempo < 1 || best.pieces.count > 1 else { return nil }
        return best
    }

    private func length(_ ranges: [Range<Double>]) -> Double { ranges.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

    /// The voice cut in its own pauses, each piece moved to where the original
    /// has said as much of the line.
    private func pieces(speech: [Range<Double>], heard: Double, tempo: Double) -> [Piece] {
        let room = max(0, span - heard / tempo), total = length(speech)
        let longest = zip(spoken, spoken.dropFirst()).map { $1.lowerBound - $0.upperBound }.reduce(Self.longestGap, max)
        var shift = 0.0, said = 0.0
        var result: [Piece] = []
        for (index, phrase) in speech.enumerated() {
            let from = index == 0 ? 0 : (speech[index - 1].upperBound + phrase.lowerBound) / 2
            if index > 0 {
                let wanted = moment(said / total) - phrase.lowerBound / tempo
                let next = min(room, min(shift + longest, max(shift, wanted)))
                // Moved by less than is heard: the same piece goes on.
                if next - shift >= 0.05 {
                    shift = next
                    result[result.count - 1].to = from
                    result.append(Piece(from: from, to: heard, at: from / tempo + shift))
                }
            } else {
                result.append(Piece(from: 0, to: heard, at: 0))
            }
            said += phrase.upperBound - phrase.lowerBound
        }
        func rounded(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
        return result.map { Piece(from: rounded($0.from), to: rounded($0.to), at: rounded($0.at)) }
    }

    /// When the original has said this share of the line; near a pause, after
    /// it: another language never splits its words in the very same place.
    private func moment(_ share: Double) -> Double {
        var left = share * length(spoken)
        for (index, range) in spoken.enumerated() {
            let length = range.upperBound - range.lowerBound
            if index > 0, left < Self.nearPause { return range.lowerBound }
            if left < length - (index < spoken.count - 1 ? min(Self.nearPause, length / 2) : 1e-6) { return range.lowerBound + max(0, left) }
            left -= length
        }
        return span
    }

    // MARK: The file

    /// Paces `voice`; nil when it needs none.
    @concurrent
    static func render(_ voice: URL, _ pacing: DubPacing, in directory: URL) async throws -> (url: URL, pacing: DubPacing)? {
        guard let levels = DubCaptionTiming.levels(of: voice) else { return nil }
        let seconds = try DubSynthesizer.fileDuration(of: voice)
        guard let plan = pacing.plan(speech: DubCaptionTiming.speech(levels: levels, step: 0.01), seconds: seconds) else { return nil }
        let made = Made(source: voice.lastPathComponent, sourceSeconds: seconds, tempo: plan.tempo, pieces: plan.pieces)
        var paced = pacing
        paced.made = made
        return (try await render(voice, made, in: directory), paced)
    }

    /// The pacing of a line whose voice had to be made or fetched again. The
    /// cuts of another performance would fall inside its words.
    @concurrent
    static func restored(_ voice: URL, pacing: DubPacing?, in directory: URL) async throws -> (URL, DubPacing?) {
        guard var pacing, var made = pacing.made else { return (voice, pacing) }
        // A take's id does not tell: a take bought again has the same one.
        if abs(try DubSynthesizer.fileDuration(of: voice) - made.sourceSeconds) <= 0.05,
           let levels = DubCaptionTiming.levels(of: voice), made.cutsInPauses(of: DubCaptionTiming.speech(levels: levels, step: 0.01)) {
            made.source = voice.lastPathComponent
            pacing.made = made
            return (try await render(voice, made, in: directory), pacing)
        }
        if let again = try await render(voice, pacing, in: directory) { return (again.url, again.pacing) }
        pacing.made = nil
        return (voice, pacing)
    }

    /// The same pacing again, for a cleared cache. A file already there is used.
    @concurrent
    static func render(_ voice: URL, _ made: Made, in directory: URL) async throws -> URL {
        let output = directory.appendingPathComponent(DubTake.digest([voice.lastPathComponent, "paced", made.identity]) + ".caf")
        if DubTakeStore.hasAudio(output) { return output }
        let temporary = directory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await FFmpeg.run(arguments(input: voice, output: temporary, made: made),
                             timeout: SiriDubSynthesizer.timeout, purpose: "Pace dub line")
        try Task.checkCancellation()
        guard DubTakeStore.hasAudio(temporary) else { throw ScriptError.invalid("The paced dub line contains no audio.") }
        if !DubTakeStore.hasAudio(output) { try Data(contentsOf: temporary).write(to: output, options: .atomic) }
        return output
    }

    static func arguments(input: URL, output: URL, made: Made) -> [String] {
        let number = DubPlanning.number, count = made.pieces.count
        var filters = ["[0:a]aresample=48000,aformat=channel_layouts=mono,asplit=\(count)" + made.pieces.indices.map { "[i\($0)]" }.joined()]
        for (index, piece) in made.pieces.enumerated() {
            let length = piece.to - piece.from, fade = min(0.01, length / 4)
            // Cut in a pause; the fades hide what room tone is there.
            var chain = "[i\(index)]atrim=start=\(number(piece.from)):end=\(number(piece.to)),asetpts=PTS-STARTPTS"
            if index > 0 { chain += ",afade=t=in:st=0:d=\(number(fade))" }
            if index < count - 1 { chain += ",afade=t=out:st=\(number(length - fade)):d=\(number(fade))" }
            if made.tempo < 1 { chain += ",atempo=\(number(made.tempo))" }
            filters.append(chain + ",adelay=\(Int((piece.at * 48000).rounded()))S:all=1[o\(index)]")
        }
        filters.append(made.pieces.indices.map { "[o\($0)]" }.joined()
            + "amix=inputs=\(count):duration=longest:dropout_transition=0:normalize=0[out]")
        return ["-y", "-nostdin", "-i", input.path, "-filter_complex", filters.joined(separator: ";"), "-map", "[out]",
                "-ac", "1", "-ar", "48000", "-c:a", "pcm_f32le", "-f", "caf", output.path]
    }
}

nonisolated extension DubLine {
    /// The line with its voice as it was made, the way it was before pacing.
    var unpaced: DubLine {
        guard let made = pacing?.made else { return self }
        var line = self
        line.audio = made.source
        line.duration = made.sourceSeconds
        line.stretch = 1
        line.pacing?.made = nil
        return line
    }
}
