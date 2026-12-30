import Foundation

/// A dub may run longer or shorter than the original (user rule 2026-12-29):
/// its clips end and start on whole sentences. The rest of a cut sentence is
/// added when it is short; a few leftover words of a long one are left out.
/// The original version keeps the cuts it was given.
nonisolated enum DubClipExtension {
    struct Result: Sendable {
        var plan: WizardPlan
        /// Clips that changed, and the seconds the reel gained (negative: lost).
        var clips = 0
        var seconds = 0.0
    }

    /// The most one side of a clip grows to finish a sentence.
    static let longest = 8.0
    /// The most speech left out when its sentence is too long to finish.
    static let leftover = 2.5
    /// What must remain of a clip that leaves words out.
    static let shortestClip = 1.5
    /// Quiet kept around the added words.
    static let padding = 0.15
    /// The most quiet added for a translation that outlasts the reel.
    static let longestRoom = 3.0

    struct Word: Sendable { var start: Double, end: Double, middle: Double }

    /// A video's spoken words with their times, read once from its lines.
    struct Speech: Sendable {
        fileprivate(set) var sentences: [[Word]] = []
        fileprivate(set) var words: [Word] = []

        init() {}
        init(_ rows: [TranscriptRow]) {
            sentences = rows.filter { !$0.isTranslation }.flatMap(DubClipExtension.sentences)
            words = sentences.flatMap { $0 }.sorted { $0.start < $1.start }
        }

        /// Whether an end of `range` falls inside a sentence the range plays.
        func cutsSentence(at time: Double, in range: ClosedRange<Double>) -> Bool {
            sentences.contains {
                DubClipExtension.cuts($0, at: time)
                    && DubClipExtension.heard($0, start: range.lowerBound, end: range.upperBound) >= DubClipPhrases.shortest
            }
        }
    }

    /// `originals` are each video's spoken lines; `sceneVideo` maps a clip's scene to its video.
    static func wholeSentences(_ plan: WizardPlan, sceneVideo: [Int64: Int64],
                               originals: [Int64: [TranscriptRow]]) -> Result {
        wholeSentences(plan, sceneVideo: sceneVideo, speech: originals.mapValues(Speech.init))
    }

    /// `keeping`: clips whose ends the user set; they stay.
    static func wholeSentences(_ plan: WizardPlan, sceneVideo: [Int64: Int64], speech: [Int64: Speech],
                               keeping: Set<Int> = []) -> Result {
        var result = Result(plan: plan)
        for index in plan.clips.indices where !keeping.contains(index) {
            let clip = result.plan.clips[index]
            guard adjustable(clip), let video = sceneVideo[clip.sceneID], let read = speech[video] else { continue }
            let spoken = read.sentences, all = read.words
            var start = clip.start, end = clip.end
            // Footage another clip of the reel plays is never played twice.
            func free(_ from: Double, _ to: Double) -> Bool {
                !result.plan.clips.indices.contains {
                    let other = result.plan.clips[$0]
                    return $0 != index && sceneVideo[other.sceneID] == video && other.start < to - 0.01 && other.end > from + 0.01
                }
            }
            if let sentence = spoken.first(where: { cuts($0, at: clip.end) && heard($0, in: clip) >= DubClipPhrases.shortest }),
               let first = sentence.first, let last = sentence.last {
                let next = all.first { $0.start >= last.end - 0.001 }?.start ?? .infinity
                let finished = max(last.end, min(last.end + padding, next))
                let before = all.last { $0.end <= first.start + 0.001 }?.end ?? 0
                let dropped = max(before, first.start - padding)
                if !free(clip.end, finished) {
                    // The reel goes on with this sentence, or shows it elsewhere.
                } else if finished - clip.end <= longest {
                    end = finished
                } else if clip.end - first.start <= leftover, dropped - clip.start >= shortestClip {
                    end = dropped
                }
            }
            if let sentence = spoken.first(where: { cuts($0, at: clip.start) && heard($0, in: clip) >= DubClipPhrases.shortest }),
               let first = sentence.first, let last = sentence.last {
                let before = all.last { $0.end <= first.start + 0.001 }?.end ?? 0
                let begun = max(0, min(first.start, max(first.start - padding, before)))
                let next = all.first { $0.start >= last.end - 0.001 }?.start ?? .infinity
                let dropped = min(next, last.end + padding)
                if !free(begun, clip.start) {
                    // The clip before says the start of it.
                } else if clip.start - begun <= longest {
                    start = begun
                } else if last.end - clip.start <= leftover, end - dropped >= shortestClip {
                    start = dropped
                }
            }
            guard abs(start - clip.start) > 0.01 || abs(end - clip.end) > 0.01 else { continue }
            result.plan.clips[index] = moved(clip, start: start, end: end)
            result.clips += 1
            result.seconds += ((end - start) - (clip.end - clip.start)) / clip.speed
        }
        return result
    }

    /// Room after the last clip for a translation that outlasts the reel:
    /// only the quiet before the next word, never new speech.
    static func room(_ seconds: Double, after plan: WizardPlan, sceneVideo: [Int64: Int64],
                     originals: [Int64: [TranscriptRow]], videoSeconds: [Int64: Double]) -> Result {
        var result = Result(plan: plan)
        guard seconds.isFinite, seconds > 0, let clip = plan.clips.last, adjustable(clip),
              let video = sceneVideo[clip.sceneID],
              // A video left out speaks the dub's language itself: what comes next there is heard.
              let rows = originals[video] else { return result }
        let next = rows.filter { !$0.isTranslation }.flatMap(sentences).flatMap { $0 }
            .filter { $0.middle >= clip.end }.map(\.start).min() ?? .infinity
        let end = min(clip.end + min(seconds, longestRoom) * clip.speed, next - 0.02, videoSeconds[video] ?? clip.end)
        guard end > clip.end + 0.05 else { return result }
        result.plan.clips[plan.clips.count - 1] = moved(clip, start: clip.start, end: end)
        result.clips = 1
        result.seconds = (end - clip.end) / clip.speed
        return result
    }

    /// Whether a sentence stops being heard, or starts, inside its words.
    fileprivate static func cuts(_ sentence: [Word], at time: Double) -> Bool {
        sentence.contains { $0.middle < time } && sentence.contains { $0.middle >= time }
    }

    /// Seconds of a sentence's words the clip plays: a clipped syllable is not speech.
    private static func heard(_ sentence: [Word], in clip: WizardPlanClip) -> Double {
        heard(sentence, start: clip.start, end: clip.end)
    }

    fileprivate static func heard(_ sentence: [Word], start: Double, end: Double) -> Double {
        let inside = sentence.filter { $0.middle >= start && $0.middle < end }
        guard let first = inside.first, let last = inside.last else { return 0 }
        return min(end, last.end) - max(start, first.start)
    }

    /// Several scenes in one block share a length, and a replay repeats another clip.
    private static func adjustable(_ clip: WizardPlanClip) -> Bool {
        clip.speed.isFinite && clip.speed > 0 && !clip.replay && clip.areaClips.isEmpty && clip.layout == nil
            && clip.start.isFinite && clip.end.isFinite && clip.end > clip.start
    }

    /// A clip on its new range, with what is timed from its start still on the same picture.
    private static func moved(_ clip: WizardPlanClip, start: Double, end: Double) -> WizardPlanClip {
        var result = clip
        result.start = start
        result.end = end
        let shift = (clip.start - start) / clip.speed, length = (end - start) / clip.speed
        result.speakerIntroductions = clip.speakerIntroductions.compactMap { item in
            var item = item
            item.startTime = max(0, item.startTime + shift)
            item.endTime = min(length, item.endTime + shift)
            return item.endTime > item.startTime ? item : nil
        }
        return result
    }

    /// A line's words, a group per sentence. A line without punctuation is one sentence.
    fileprivate static func sentences(_ row: TranscriptRow) -> [[Word]] {
        var result: [[Word]] = [[]]
        for word in DubClipPhrases.words(of: row) {
            result[result.count - 1].append(Word(start: word.start, end: word.end, middle: (word.start + word.end) / 2))
            if TranscriptQATrim.endsSentence(word.word) { result.append([]) }
        }
        return result.filter { !$0.isEmpty }
    }

    /// "English: 2 clips changed to keep whole sentences (4.3 s longer than the original)."
    static func message(_ result: Result, language: String) -> String {
        let clips = "\(result.clips) clip\(result.clips == 1 ? "" : "s")"
        return "\(language): \(clips) changed to keep whole sentences (\(difference(result.seconds)))"
    }

    static func difference(_ seconds: Double) -> String {
        let length = abs(seconds).formatted(.number.precision(.fractionLength(1)))
        if length == 0.0.formatted(.number.precision(.fractionLength(1))) { return "same length as the original" }
        return "\(length) s \(seconds > 0 ? "longer" : "shorter") than the original"
    }
}
