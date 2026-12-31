import AVFoundation
import Foundation

/// When each word of a dubbed line is heard, so captions follow the dub and
/// not the original audio. Times are seconds from the line's first sound.
nonisolated enum DubCaptionTiming {
    /// The voice service's own clock: exact, when the take it came from still
    /// speaks this line's words.
    static func words(line: DubLine, take: DubTake) -> [TranscriptWord]? {
        guard let source = DubTakeStore.requestSource(line), let alignment = take.alignment, alignment.isValid,
              DubTakeCutter.normalized(take.text) == DubTakeCutter.normalized(source.text),
              DubTakeCutter.normalized(alignment.characters.joined()) == DubTakeCutter.normalized(take.text) else { return nil }
        let spoken = DubTakeCutter.wordSpans(alignment)
        let full = DubTakeStore.fullSpan(line, source: source)
        let range: Range<Int>? = full ? 0..<spoken.count
            : DubTakeCutter.wordRange(text: take.text, rowStart: source.rowStart, rowEnd: source.rowEnd,
                                      start: line.sourceStart, end: line.sourceEnd, words: source.words)
        let tokens = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
        let said = DubTakeCutter.normalized(take.text).split(separator: " ")
        guard let range, !range.isEmpty, range.upperBound <= spoken.count, spoken.count == said.count,
              said[range].joined(separator: " ") == DubTakeCutter.normalized(line.text),
              tokens.count == range.count else { return nil }
        // A partial take is cut where its first word starts; a whole one plays from the top.
        let origin = full ? 0 : spoken[range.lowerBound].lowerBound
        let pace = max(1, line.rate) * min(1.15, max(1, line.stretch))
        // A paced voice says its phrases later than the take does.
        func clock(_ time: Double) -> Double { (line.pacing?.made?.clock(max(0, time - origin))).map { $0 / min(1.15, max(1, line.stretch)) } ?? (time - origin) / pace }
        let words = zip(tokens, spoken[range]).map { token, span in
            TranscriptWord(word: token, start: max(0, clock(span.lowerBound)), end: max(0, clock(span.upperBound)))
        }
        // A re-recorded take whose clock outlasts the audio is not this audio.
        guard let last = words.last, last.end <= line.duration + 0.25 else { return nil }
        return words
    }

    /// An estimate from the audio alone, for voices with no clock of their
    /// own: the words share the time something is being said, by their length.
    static func words(text: String, speech: [Range<Double>]) -> [TranscriptWord]? {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let total = speech.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        guard !tokens.isEmpty, total > 0 else { return nil }
        let weights = tokens.map { Double($0.filter { $0.isLetter || $0.isNumber }.count) + 1.5 }
        let sum = weights.reduce(0, +)
        /// `spoken` seconds of speech into the line, on its clock. A word that
        /// starts at a pause starts after it; one that ends there ends before it.
        func clock(_ spoken: Double, end: Bool) -> Double {
            var left = spoken
            for (index, span) in speech.enumerated() {
                let length = span.upperBound - span.lowerBound
                if left < length - 1e-6 || (end && left <= length + 1e-6) || index == speech.count - 1 {
                    return span.lowerBound + min(length, max(0, left))
                }
                left -= length
            }
            return speech[speech.count - 1].upperBound
        }
        var spoken = 0.0
        return zip(tokens, weights).map { token, weight in
            let start = clock(spoken, end: false)
            spoken += weight / sum * total
            return TranscriptWord(word: token, start: start, end: max(start, clock(spoken, end: true)))
        }
    }

    /// The stretches of `levels` (one loudness per `step` seconds) that carry
    /// speech; pauses shorter than `pause` belong to it.
    static func speech(levels: [Float], step: Double, pause: Double = 0.15) -> [Range<Double>] {
        guard let peak = levels.max(), peak > 1e-4, step > 0 else { return [] }
        let floor = max(1e-4, peak * 0.04)
        var result: [Range<Double>] = []
        for (index, level) in levels.enumerated() where level >= floor {
            let start = Double(index) * step, end = Double(index + 1) * step
            if let last = result.last, start - last.upperBound < pause {
                result[result.count - 1] = last.lowerBound..<end
            } else {
                result.append(start..<end)
            }
        }
        return result.filter { $0.upperBound - $0.lowerBound >= 0.03 || result.count == 1 }
    }

    static func levels(of url: URL, step: Double = 0.01) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let frames = AVAudioFrameCount(max(1, file.processingFormat.sampleRate * step))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return nil }
        var levels: [Float] = []
        while file.framePosition < file.length {
            guard (try? file.read(into: buffer, frameCount: frames)) != nil, buffer.frameLength > 0,
                  let samples = buffer.floatChannelData?[0] else { break }
            var sum: Float = 0
            for index in 0..<Int(buffer.frameLength) { sum += samples[index * buffer.stride] * samples[index * buffer.stride] }
            levels.append((sum / Float(buffer.frameLength)).squareRoot())
        }
        return levels
    }

    /// Every line's word clock. A line with none is left out: its words share
    /// its duration evenly.
    @concurrent
    static func clocks(lines: [DubLine], database: Database,
                       directory: URL = DubSynthesizer.cacheDirectory) async -> [UUID: [TranscriptWord]] {
        var takes: [Int64: [DubTake]] = [:]
        var result: [UUID: [TranscriptWord]] = [:]
        for line in lines {
            if Task.isCancelled { break }
            if let id = line.takeID, let video = line.takeSource?.videoID {
                if takes[video] == nil {
                    takes[video] = ((try? await database.fetchDubTakes(videoID: video)) ?? [])
                        + ((try? await database.fetchDubTakeVersions(videoID: video)) ?? [])
                }
                if let words = (takes[video] ?? []).lazy.filter({ $0.id == id && $0.alignment?.reading == line.takeReading }).compactMap({ words(line: line, take: $0) }).first {
                    result[line.id] = words
                    continue
                }
            }
            guard let name = line.audio, name == URL(fileURLWithPath: name).lastPathComponent,
                  let levels = levels(of: directory.appendingPathComponent(name)) else { continue }
            let stretch = min(1.15, max(1, line.stretch))
            let speech = speech(levels: levels, step: 0.01).map { ($0.lowerBound / stretch)..<($0.upperBound / stretch) }
            if let words = words(text: line.text, speech: speech) { result[line.id] = words }
        }
        return result
    }
}

/// A dubbed document's lines as captions.
nonisolated struct DubCaptions: Sendable {
    private struct Entry: Sendable {
        var line: DubLine
        var file: String?
        /// Where the line is heard, pauses included.
        var heard: Range<Double>
    }

    private var entries: [Entry] = []
    private var clocks: [UUID: [TranscriptWord]] = [:]

    /// Each clip's footage, by its place in the document's video track.
    private(set) var files: [String?] = []

    /// Empty when the document is not dubbed, or its dub is switched off.
    @concurrent
    init(document: TimelineDocument, scenes: [SceneRecord], database: Database,
         directory: URL = DubSynthesizer.cacheDirectory) async {
        // A whole scene's clip is saved with no file or length of its own.
        let document = DubPreparation.resolvedDocument(document, scenes: scenes)
        files = document.videoTrack.map(\.videoFile)
        guard document.dub?.enabled == true, let lines = document.dubLines, !lines.isEmpty else { return }
        let owners = Dictionary(document.videoTrack.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        let freezes = DubFreezes.intervals(in: document)
        for line in lines where line.duration > 0 {
            // Clip identities do not survive a reload; the line's time does.
            var placed = line
            placed.start = max(0, line.start)
            guard let owner = owners[line.clipUID] ?? DubPreparation.playbackClip(for: placed, document: document),
                  owner.hold != true, !owner.muted else { continue }
            let end = max(line.start, DubPauseRules.layout(line, freezes: freezes).end)
            entries.append(Entry(line: line, file: owner.videoFile, heard: line.start..<end))
        }
        clocks = await DubCaptionTiming.clocks(lines: entries.map(\.line), database: database, directory: directory)
    }

    /// The lines heard while `file` plays in `timeline`, on its source clock.
    func segments(file: String?, timeline: Range<Double>, sourceStart: Double, sourceEnd: Double,
                  speed: Double) -> [TranscriptSegment] {
        DubPlanning.captionSegments(lines: heard(file: file, timeline: timeline), sourceStart: sourceStart,
                                    sourceEnd: sourceEnd, speed: speed, words: clocks, includingStarted: true)
    }

    /// Every line's words once, and when each line is being said, in the
    /// finished file: placed as the renderer mixes them, so a line plays on
    /// unbroken over joins and past its own clip, and waits for freezes.
    func assembled(document: TimelineDocument, clock: RenderClock) -> (words: [TranscriptWord], spoken: [Range<Double>]) {
        let freezes = DubFreezes.intervals(in: document, clock: clock)
        var words: [TranscriptWord] = []
        var spoken: [Range<Double>] = []
        for line in clock.map(entries.map(\.line)) {
            let layout = DubPauseRules.layout(line, freezes: freezes)
            spoken.append(line.start..<max(line.start, layout.end))
            func time(_ audio: Double, end: Bool) -> Double {
                guard let segment = layout.segments.last(where: { end ? $0.audioStart < audio : $0.audioStart <= audio })
                    ?? layout.segments.first else { return line.start + audio }
                return segment.start + max(0, audio - segment.audioStart)
            }
            let said = clocks[line.id] ?? ReelSubtitles.words([.init(start: 0, end: line.duration, text: line.text, words: nil)])
            words += said.map { word in
                let start = time(word.start, end: false)
                return TranscriptWord(word: word.word, start: start, end: max(start, time(word.end, end: true)))
            }
        }
        return (words, spoken)
    }

    func speaks(file: String?, timeline: Range<Double>) -> Bool { !heard(file: file, timeline: timeline).isEmpty }

    private func heard(file: String?, timeline: Range<Double>) -> [DubLine] {
        entries.filter { $0.file == file && $0.heard.lowerBound < timeline.upperBound + 0.01
            && $0.heard.upperBound > timeline.lowerBound - 0.01 }.map(\.line)
    }
}
