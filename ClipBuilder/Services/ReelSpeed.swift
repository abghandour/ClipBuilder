import Foundation

/// A finished reel, a little faster: picture and voices together, at the same
/// pitch, after the dub and lip sync and before the music
/// (docs/Reel-Speed-Plan.md). Never a clip's own speed: a clip with one cannot
/// read a lip sync take, and nothing paid may be bought again for this.
nonisolated struct ReelSpeed: Codable, Sendable, Equatable {
    /// What was asked for: the fastest anything becomes.
    var speed: Double
    /// What a finished file got, in the seconds it had before; nil until made.
    var pieces: [Piece]?

    struct Piece: Codable, Sendable, Equatable {
        var start: Double
        var end: Double
        var speed: Double
        var seconds: Double { (end - start) / speed }
    }

    static let choices = [1.05, 1.1, 1.15, 1.2]
    static let fastest = 1.2

    /// Nil for normal speed, and for anything that is not a speed.
    static func valid(_ speed: Double?) -> Double? {
        guard let speed, speed.isFinite, speed > 1.001 else { return nil }
        return min(fastest, speed)
    }

    static func label(_ speed: Double?) -> String {
        guard let speed = valid(speed) else { return "Normal" }
        return speed.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US"))) + "×"
    }

    // MARK: The rule

    /// A stretch this short is not sped up by itself between slower ones.
    static let shortest = 1.5
    /// Quiet this long between two lines belongs to neither.
    static let quiet = 3.0
    /// How long a change inside one shot takes, and in how many steps.
    static let ease = 0.5
    static let steps = 4

    /// How much faster a dub line may still become: one said faster than
    /// normal to fit its time gets only what is left up to `speed`.
    static func allowed(_ line: DubLine, speed: Double) -> Double {
        let said = max(0.1, line.rate) * max(1, line.stretch) * (line.pacing?.made?.tempo ?? 1)
        return line.tight ? 1 : min(speed, max(1, speed / said))
    }

    /// How fast each part of a reel of `duration` seconds plays. `cuts` is
    /// where the shot changes, `normal` what keeps its own speed.
    static func pieces(duration: Double, speed: Double, lines: [DubLine] = [], cuts: [Double] = [],
                       normal: [Range<Double>] = []) -> [Piece] {
        guard duration.isFinite, duration > 0 else { return [] }
        guard let speed = valid(speed) else { return [Piece(start: 0, end: duration, speed: 1)] }
        func inside(_ start: Double, _ end: Double) -> Range<Double>? {
            let start = max(0, start), end = min(duration, end)
            return end - start > 0.001 ? start..<end : nil
        }
        let kept = normal.compactMap { inside($0.lowerBound, $0.upperBound) }
        let spoken = lines.compactMap { line in
            inside(line.start, line.start + line.duration).map { (range: $0, speed: allowed(line, speed: speed)) }
        }
        let cuts = cuts + kept.flatMap { [$0.lowerBound, $0.upperBound] }
        func isCut(_ time: Double) -> Bool { cuts.contains { abs($0 - time) < 0.02 } }

        // Between two borders everything is alike: a line, two at once, or quiet.
        var borders: [Double] = []
        for time in ([0, duration] + (kept + spoken.map(\.range)).flatMap { [$0.lowerBound, $0.upperBound] }).sorted()
        where borders.last.map({ time - $0 > 0.001 }) ?? true { borders.append(time) }
        borders[borders.count - 1] = duration
        var parts: [(start: Double, end: Double, speed: Double?)] = zip(borders, borders.dropFirst()).map { start, end in
            let middle = (start + end) / 2
            if kept.contains(where: { $0.contains(middle) }) { return (start, end, 1) }
            return (start, end, spoken.filter { $0.range.contains(middle) }.map(\.speed).min())
        }
        // Quiet goes with what is said beside it, and the change falls in it:
        // at a cut when it holds one, else halfway.
        for index in parts.indices.reversed() where parts[index].speed == nil {
            let part = parts[index]
            func beside(_ other: Int) -> Double? {
                guard parts.indices.contains(other), !kept.contains(where: { $0.contains((parts[other].start + parts[other].end) / 2) }) else { return nil }
                return parts[other].speed
            }
            guard part.end - part.start < quiet, let near = beside(index - 1) ?? beside(index + 1) else {
                parts[index].speed = speed
                continue
            }
            let before = beside(index - 1) ?? near, after = beside(index + 1) ?? near
            let at = cuts.first { $0 > part.start && $0 < part.end } ?? (part.start + part.end) / 2
            parts.replaceSubrange(index...index, with: [(part.start, at, before), (at, part.end, after)])
        }
        var made = joined(parts.map { Piece(start: $0.start, end: $0.end, speed: $0.speed ?? speed) }, isCut: isCut)
        // A short burst of speed inside a shot is only restless.
        while let index = made.indices.first(where: { index in
            let piece = made[index], slower = neighbours(of: index, in: made, isCut: isCut)
            return piece.end - piece.start < shortest && !slower.isEmpty && slower.allSatisfy { $0 < piece.speed }
        }) {
            made[index].speed = neighbours(of: index, in: made, isCut: isCut).max() ?? 1
            made = joined(made, isCut: isCut)
        }
        return eased(made, isCut: isCut)
    }

    private static func neighbours(of index: Int, in pieces: [Piece], isCut: (Double) -> Bool) -> [Double] {
        (index > 0 && !isCut(pieces[index].start) ? [pieces[index - 1].speed] : [])
            + (index + 1 < pieces.count && !isCut(pieces[index].end) ? [pieces[index + 1].speed] : [])
    }

    /// Neighbours nobody can tell apart become one, at the slower speed.
    private static func joined(_ pieces: [Piece], isCut: (Double) -> Bool) -> [Piece] {
        var result: [Piece] = []
        for piece in pieces where piece.end - piece.start > 0.0005 {
            if let last = result.last, abs(last.speed - piece.speed) < (isCut(piece.start) ? 0.0005 : 0.02) {
                result[result.count - 1].end = piece.end
                result[result.count - 1].speed = min(last.speed, piece.speed)
            } else { result.append(piece) }
        }
        return result
    }

    /// Inside a shot a change takes a moment, always out of the faster side:
    /// the slower one is a line that must not be hurried.
    private static func eased(_ pieces: [Piece], isCut: (Double) -> Bool) -> [Piece] {
        func ramp(_ index: Int, _ other: Int, at border: Double) -> (seconds: Double, from: Double)? {
            guard pieces.indices.contains(other), !isCut(border), pieces[index].speed - pieces[other].speed >= 0.02 else { return nil }
            return (min(ease, (pieces[index].end - pieces[index].start) / 2), pieces[other].speed)
        }
        return pieces.indices.flatMap { index -> [Piece] in
            let piece = pieces[index]
            let head = ramp(index, index - 1, at: piece.start), tail = ramp(index, index + 1, at: piece.end)
            var result: [Piece] = []
            func add(_ ramp: (seconds: Double, from: Double), at start: Double, rising: Bool) {
                let length = ramp.seconds / Double(steps)
                for step in 0..<steps {
                    let share = (Double(rising ? step : steps - 1 - step) + 0.5) / Double(steps)
                    result.append(Piece(start: start + Double(step) * length, end: start + Double(step + 1) * length,
                                        speed: ramp.from + (piece.speed - ramp.from) * share))
                }
            }
            if let head { add(head, at: piece.start, rising: true) }
            let from = piece.start + (head?.seconds ?? 0), to = piece.end - (tail?.seconds ?? 0)
            if to - from > 0.0005 { result.append(Piece(start: from, end: to, speed: piece.speed)) }
            if let tail { add(tail, at: piece.end - tail.seconds, rising: false) }
            return result
        }
    }

    /// For a timeline: `clock` turns its seconds into the assembled reel's.
    static func pieces(document: TimelineDocument, speed: Double, clock: RenderClock = .identity, duration: Double) -> [Piece] {
        let main = document.videoTrack.filter { $0.track == 0 && !$0.isCutaway }.sorted { $0.startTime < $1.startTime }
        func range(_ clip: TimelineClip) -> Range<Double> {
            let start = clock.map(clip.startTime)
            return start..<max(start, clock.map(clip.startTime + clip.duration, end: true))
        }
        let normal = main.filter { $0.bumper || $0.effectiveSpeed < 0.999 || WizardEngine.isWizardCard($0.videoFile ?? "") }.map(range)
        let cuts = zip(main, main.dropFirst()).filter { $0.originKey != $1.originKey }.map { range($1).lowerBound }
        // A line a pause interrupts goes on after it, as `DubMixer` plays it.
        let freezes = DubFreezes.intervals(in: document, clock: clock)
        let lines = document.dub?.enabled == true ? clock.map(document.dubLines ?? []) : []
        let dubbed = lines.flatMap { line -> [DubLine] in
            DubPauseRules.layout(line, freezes: freezes).segments.map { segment in
                var part = line
                part.start = segment.start
                part.duration = segment.duration
                return part
            }
        }
        return pieces(duration: duration, speed: speed, lines: dubbed, cuts: cuts, normal: DubFreezes.merged(normal))
    }

    // MARK: Time

    static func seconds(_ pieces: [Piece]) -> Double { pieces.reduce(0) { $0 + $1.seconds } }

    /// A moment of the reel at normal speed, in the faster one.
    static func map(_ time: Double, _ pieces: [Piece]) -> Double {
        var passed = 0.0
        for piece in pieces {
            if time < piece.end { return passed + max(0, time - piece.start) / piece.speed }
            passed += piece.seconds
        }
        return passed + max(0, time - (pieces.last?.end ?? 0))
    }

    /// The other way round.
    static func unmap(_ time: Double, _ pieces: [Piece]) -> Double {
        var passed = 0.0
        for piece in pieces {
            if time < passed + piece.seconds { return piece.start + max(0, time - passed) * piece.speed }
            passed += piece.seconds
        }
        return (pieces.last?.end ?? 0) + max(0, time - passed)
    }

    // MARK: The file

    /// FFmpeg's clock for the picture. Nested in halves: a long reel has
    /// more pieces than its parser goes deep.
    static func pictureFilter(_ pieces: [Piece]) -> String {
        var passed = 0.0
        let terms = pieces.map { piece in
            defer { passed += piece.seconds }
            return (end: piece.end, text: "\(number(passed))+(T-\(number(piece.start)))/\(number(piece.speed))")
        }
        func choose(_ terms: ArraySlice<(end: Double, text: String)>) -> String {
            guard terms.count > 1 else { return terms.first?.text ?? "T" }
            let half = terms.startIndex + terms.count / 2
            return "if(lt(T\\,\(number(terms[half - 1].end)))\\,\(choose(terms[..<half]))\\,\(choose(terms[half...])))"
        }
        return "setpts=PTS-STARTPTS,setpts=(\(choose(terms[...])))/TB"
    }

    private static func number(_ value: Double) -> String {
        String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    /// Writes `video` at the speeds of `pieces`, in one encode. The last
    /// picture is held until the sound ends.
    @concurrent
    static func render(_ video: URL, pieces: [Piece], output: URL) async throws {
        guard !pieces.isEmpty else { throw ScriptError.invalid("The reel has no length to change the speed of.") }
        let sound = output.deletingLastPathComponent().appendingPathComponent("speed-\(UUID().uuidString).pcm")
        defer { try? FileManager.default.removeItem(at: sound) }
        let raw = ["-f", "s16le", "-ar", "\(ReelSpeedSound.rate)", "-ac", "2"]
        let hasSound = await FFmpeg.hasAudioStream(video)
        if hasSound {
            // Sound that starts after the picture keeps its place.
            try await FFmpeg.run(["-y", "-i", video.path, "-map", "0:a:0", "-af", "aresample=async=1:first_pts=0"] + raw + [sound.path],
                                 timeout: 600, capture: .boundedStderrTail(), purpose: "reel sound")
            let heard = try Data(contentsOf: sound).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            let faster = try ReelSpeedSound.stretched(heard, pieces: pieces)
            try faster.withUnsafeBytes { try Data($0).write(to: sound) }
        }
        try await FFmpeg.run(["-y", "-i", video.path] + (hasSound ? raw + ["-i", sound.path] : [])
            + ["-filter_complex", "[0:v]\(pictureFilter(pieces)),fps=30,tpad=stop_mode=clone:stop_duration=1[v]", "-map", "[v]"]
            + (hasSound ? ["-map", "1:a"] : []) + ["-t", number(seconds(pieces))] + FFmpeg.encodeArgs + [output.path],
            timeout: 1800, capture: .boundedStderrTail(), purpose: "reel speed")
    }
}
