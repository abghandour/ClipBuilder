import Foundation

/// A finished reel's words as a subtitle file: what is heard, on the reel's
/// own clock, through its cuts, speed changes, freezes and dub.
nonisolated enum ReelSubtitles {
    enum Format: String, CaseIterable, Identifiable, Sendable {
        case srt, vtt
        var id: String { rawValue }
        var label: String { rawValue.uppercased() }
    }

    struct Cue: Equatable, Sendable {
        var start: Double
        var end: Double
        var text: String
    }

    /// Two lines of this many characters is what players show comfortably.
    static let lineLength = 42
    static let maximumSeconds = 6.0
    /// A silence this long ends the cue.
    static let gap = 0.7
    static let minimumSeconds = 0.7

    /// Every spoken stretch of the document, whether or not the reel burns
    /// captions in. Throws when a transcript cannot be read. `duration` is the
    /// finished file's: a scene re-cut longer since says nothing past it.
    @concurrent
    static func cues(document: TimelineDocument, scenes: [SceneRecord], duration: Double, transitions: TransitionSettings,
                     database: Database) async throws -> [Cue] {
        // Read at normal speed, and moved to where the faster file says it.
        let faster = document.reelSpeed?.pieces ?? []
        let duration = faster.isEmpty || duration <= 0 ? duration : ReelSpeed.unmap(duration, faster)
        // A clip kept by file is matched to its video even when no scene names it.
        let videos = try await database.videoIDsByPath()
        let known = Set(scenes.map(\.id))
        let missing = Set(document.videoTrack.compactMap(\.sceneID)).subtracting(known)
        let scenes = missing.isEmpty ? scenes : scenes + (try await database.fetchScenes(ids: missing))
        let clips = MultitrackRenderer.resolveClips(document: document, scenes: scenes).compactMap { clip -> MultitrackRenderer.ResolvedClip? in
            // Captions off is a look, not silence. A freeze is muted but belongs to its cut's clock.
            guard clip.captionsPosition != nil || !clip.muted || clip.hold else { return nil }
            var clip = clip
            clip.captionsPosition = "bottom"
            clip.videoID = clip.videoID ?? videos[clip.sourcePath]
            return clip
        }
        let dub = await DubCaptions(document: document, scenes: scenes, database: database)
        let language = MultitrackRenderer.captionLanguage(document)
        // Dissolves overlap their neighbours, so the file runs ahead of the timeline.
        let clock = RenderContext.$transitions.withValue(transitions) {
            DubRenderWindow.assemblyClock(document: document, window: document, scenes: scenes, camera: "balanced", lower: 0)
        }
        // Dubbed lines first, once each: a line can outlast its own cut.
        let (dubbed, spoken) = dub.assembled(document: document, clock: clock)
        var words = dubbed
        for cut in MultitrackRenderer.captionCuts(clips) {
            try Task.checkCancellation()
            let planned = cut.timing.plannedDuration
            guard planned > 1e-6, cut.speed > 0 else { continue }
            let file = dub.files.indices.contains(cut.documentIndex) ? dub.files[cut.documentIndex] : nil
            guard dub.segments(file: file, timeline: cut.start..<cut.end, sourceStart: cut.sourceStart,
                               sourceEnd: cut.sourceEnd, speed: cut.speed).isEmpty else { continue }
            let rows = FillerCutRules.captions(
                try await database.transcriptSegments(videoID: cut.videoID, start: cut.sourceStart, end: cut.sourceEnd, language: language),
                removing: FillerCutRules.skipped(document.appliedFillerSpans?[cut.videoID] ?? [],
                                                 playing: cut.sourceStart...cut.sourceEnd))
            words += Self.words(rows).compactMap { word in
                // A word cut off by more than half is not heard as that word.
                let middle = (word.start + word.end) / 2
                guard middle >= cut.sourceStart, middle < cut.sourceEnd else { return nil }
                func time(_ source: Double) -> Double {
                    cut.start + cut.timing.outputTime(min(planned, max(0, (source - cut.sourceStart) / cut.speed)))
                }
                // Under the end of a dubbed line from the cut before, the dub is what is said.
                let heard = clock.map(time(middle))
                guard !spoken.contains(where: { $0.contains(heard) }) else { return nil }
                var word = word
                (word.start, word.end) = (clock.map(time(word.start)), clock.map(time(word.end), end: true))
                return word
            }
        }
        return grouped(words).compactMap { cue in
            guard duration > 0 else {
                var cue = cue
                if !faster.isEmpty { (cue.start, cue.end) = (ReelSpeed.map(cue.start, faster), ReelSpeed.map(cue.end, faster)) }
                return cue
            }
            guard cue.start < duration - 0.05 else { return nil }
            var cue = cue
            cue.end = min(cue.end, duration)
            if !faster.isEmpty { (cue.start, cue.end) = (ReelSpeed.map(cue.start, faster), ReelSpeed.map(cue.end, faster)) }
            return cue
        }
    }

    /// The rows' words; a row without timings shares its span out by length.
    static func words(_ rows: [TranscriptSegment]) -> [TranscriptWord] {
        rows.flatMap { row -> [TranscriptWord] in
            if let words = row.words, !words.isEmpty { return words }
            let tokens = row.text.split(whereSeparator: \.isWhitespace).map(String.init)
            let total = Double(tokens.reduce(0) { $0 + $1.count + 1 })
            var at = row.start
            return tokens.map { token in
                let start = at
                at += (row.end - row.start) * Double(token.count + 1) / total
                return TranscriptWord(word: token, start: start, end: at)
            }
        }
    }

    static func grouped(_ words: [TranscriptWord]) -> [Cue] {
        var cues: [Cue] = []
        var run: [TranscriptWord] = []
        func text(_ words: [TranscriptWord]) -> String {
            words.map { $0.word.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        func close() {
            defer { run = [] }
            let line = text(run)
            guard let first = run.first, !line.isEmpty else { return }
            cues.append(Cue(start: first.start, end: run.map(\.end).max() ?? first.end, text: wrapped(line)))
        }
        // The same video on two tracks says each word once.
        var heard: [TranscriptWord] = []
        for word in words.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            if heard.suffix(8).contains(where: { $0.word == word.word && abs($0.start - word.start) < 0.05 }) { continue }
            heard.append(word)
        }
        for word in heard {
            if let last = run.last, let first = run.first {
                let sentence = last.word.trimmingCharacters(in: .whitespacesAndNewlines).last.map { ".?!…".contains($0) } ?? false
                if word.start - last.end >= gap || word.end - first.start > maximumSeconds
                    || text(run + [word]).count > lineLength * 2
                    || (sentence && last.end - first.start >= 1) { close() }
            }
            run.append(word)
        }
        close()
        // Two people at once, or speech sped up: too short a cue joins the next.
        var result: [Cue] = []
        for var cue in cues {
            if let last = result.last, cue.start - last.start < 0.05 {
                cue = Cue(start: last.start, end: max(last.end, cue.end),
                          text: wrapped((last.text + " " + cue.text).replacingOccurrences(of: "\n", with: " ")))
                result.removeLast()
            }
            result.append(cue)
        }
        // A flash of a cue stays up a little longer; cues never overlap.
        for index in result.indices {
            let next = index + 1 < result.count ? result[index + 1].start : .infinity
            result[index].end = min(max(result[index].end, result[index].start + minimumSeconds), next)
        }
        return result
    }

    /// Over one line's length, two lines broken at the word nearest the middle.
    static func wrapped(_ text: String) -> String {
        guard text.count > lineLength else { return text }
        let middle = text.count / 2
        let spaces = text.indices.filter { text[$0] == " " }
        guard let split = spaces.min(by: {
            abs(text.distance(from: text.startIndex, to: $0) - middle) < abs(text.distance(from: text.startIndex, to: $1) - middle)
        }) else { return text }
        return text[..<split] + "\n" + text[text.index(after: split)...]
    }

    static func document(_ cues: [Cue], format: Format) -> String {
        switch format {
        case .srt:
            cues.enumerated().map { index, cue in
                "\(index + 1)\n\(SubRipExport.time(cue.start)) --> \(SubRipExport.time(cue.end))\n\(cue.text)\n"
            }.joined(separator: "\n")
        case .vtt:
            // Markup characters are escaped; times use a point.
            "WEBVTT\n\n" + cues.map { cue in
                let text = cue.text.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                func time(_ seconds: Double) -> String { SubRipExport.time(seconds).replacingOccurrences(of: ",", with: ".") }
                return "\(time(cue.start)) --> \(time(cue.end))\n\(text)\n"
            }.joined(separator: "\n")
        }
    }
}
