import Foundation

/// One Nano B-roll on the reel's clock (docs/Nano-BRoll-Redesign-Plan.md):
/// made by selecting words in the reel's own transcript, so it can run
/// across speakers and across the cut between passages. It lasts as long
/// as its trimmed footage: the words follow the footage. Stored as one
/// `BRollCut` per passage it touches (sharing `spanID`), which is what the
/// render reads.
nonisolated struct NanoReelBRoll: Equatable, Sendable, Identifiable {
    var id = UUID()
    /// Seconds into the reel.
    var start: Double
    var length: Double
    /// Seconds into the scene or video where the footage starts.
    var footageIn: Double
    var sceneID: Int64
    var videoID: Int64?
    var reason: String

    var end: Double { start + length }
    var footageOut: Double { footageIn + length }
    var range: ClosedRange<Double> { start...max(start, end) }
}

/// The reel's clock: passages back to back, in reel order.
nonisolated enum NanoReelClock {
    /// Where each passage starts in the reel.
    static func starts(_ clips: [NanoClip]) -> [Double] {
        var at = 0.0
        return clips.map { clip in
            defer { at += clip.duration }
            return at
        }
    }

    static func length(_ clips: [NanoClip]) -> Double { clips.reduce(0) { $0 + $1.duration } }

    /// The source time playing at `time` in the reel.
    static func sourceTime(_ time: Double, in clips: [NanoClip]) -> Double? {
        for (clip, start) in zip(clips, starts(clips)) where time < start + clip.duration + 1e-6 {
            return clip.start + max(0, time - start)
        }
        return nil
    }

    /// The parts of a reel range in each passage: its index, the source
    /// range there, and where that part starts in the reel.
    static func pieces(_ range: ClosedRange<Double>, in clips: [NanoClip])
        -> [(index: Int, source: ClosedRange<Double>, reelStart: Double)] {
        var result: [(Int, ClosedRange<Double>, Double)] = []
        for (index, (clip, start)) in zip(clips, starts(clips)).enumerated() {
            let lower = max(range.lowerBound, start), upper = min(range.upperBound, start + clip.duration)
            guard upper - lower > 1e-6 else { continue }
            result.append((index, (clip.start + lower - start)...(clip.start + upper - start), lower))
        }
        return result
    }
}

nonisolated enum NanoBRollRules {
    /// Shorter than this a B-roll is a flash, not a shot.
    static let minimumLength = 0.5
    /// A remnant under this is dropped.
    static let dropBelow = 0.2

    /// The passage holding all of `range` (source clock), if one does.
    static func passage(holding range: ClosedRange<Double>, in clips: [NanoClip]) -> NanoClip? {
        clips.first { $0.start <= range.lowerBound + 0.01 && range.upperBound <= $0.end + 0.01 }
    }

    /// Every B-roll in reel order, from the passages' stored pieces. Pieces
    /// of one B-roll join only where they meet on the reel and its footage
    /// runs on; a passage moved in between, or words taken out under it,
    /// leave separate B-rolls.
    static func reel(_ clips: [NanoClip]) -> [NanoReelBRoll] {
        var result: [NanoReelBRoll] = []
        /// The latest B-roll made from each span (or cut) id.
        var latest: [UUID: Int] = [:]
        var used: Set<UUID> = []
        for (clip, start) in zip(clips, NanoReelClock.starts(clips)) {
            for cut in (clip.brollCuts ?? []).sorted(by: { $0.start < $1.start }) {
                let key = cut.spanID ?? cut.id
                let at = start + cut.start - clip.start
                if let found = latest[key], abs(result[found].end - at) < 1e-3,
                   result[found].sceneID == cut.sceneID, result[found].videoID == cut.videoID,
                   abs(result[found].footageIn + result[found].length - cut.sceneOffset) < 1e-3 {
                    result[found].length += cut.end - cut.start
                    continue
                }
                var id = used.contains(key) ? cut.id : key
                if used.contains(id) { id = derived(id, at) }
                used.insert(id)
                latest[key] = result.count
                result.append(NanoReelBRoll(id: id, start: at, length: cut.end - cut.start, footageIn: cut.sceneOffset,
                                            sceneID: cut.sceneID, videoID: cut.videoID, reason: cut.reason))
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    /// A stable id for a second B-roll that would share `id`: the same
    /// passages give the same id every time they are read.
    private static func derived(_ id: UUID, _ at: Double) -> UUID {
        var bytes = id.uuid
        var salt = UInt64(bitPattern: Int64((at * 1000).rounded()))
        withUnsafeMutableBytes(of: &bytes) { raw in
            for offset in 0..<8 {
                raw[8 + offset] ^= UInt8(truncatingIfNeeded: salt)
                salt >>= 8
            }
            raw[0] ^= 0x5A
        }
        return UUID(uuid: bytes)
    }

    /// B-rolls numbered from 1 in reel order (B1, B2…), coloured by that number.
    static func numbered(_ clips: [NanoClip]) -> [(number: Int, broll: NanoReelBRoll)] {
        reel(clips).enumerated().map { ($0.offset + 1, $0.element) }
    }

    /// The passages with these B-rolls stored on them, each cut at the
    /// passage edges it crosses; the footage runs on across a cut.
    static func applying(_ brolls: [NanoReelBRoll], to clips: [NanoClip]) -> [NanoClip] {
        var cuts = Array(repeating: [BRollCut](), count: clips.count)
        for broll in brolls {
            let pieces = NanoReelClock.pieces(broll.range, in: clips)
            for (number, piece) in pieces.enumerated() {
                cuts[piece.index].append(BRollCut(
                    id: number == 0 ? broll.id : UUID(), start: piece.source.lowerBound, end: piece.source.upperBound,
                    sceneID: broll.sceneID, sceneOffset: broll.footageIn + piece.reelStart - broll.start,
                    reason: broll.reason, origin: .user, videoID: broll.videoID,
                    spanID: pieces.count > 1 ? broll.id : nil))
            }
        }
        return zip(clips, cuts).map { clip, cuts in
            var clip = clip
            clip.brollCuts = cuts.isEmpty ? nil : cuts.sorted { $0.start < $1.start }
            return clip
        }
    }

    /// `broll` put in, with whatever lay under it cut away: an older B-roll
    /// keeps its parts before and after (the later part plays on from where
    /// its footage would have been).
    static func placing(_ broll: NanoReelBRoll, among existing: [NanoReelBRoll]) -> [NanoReelBRoll] {
        var result: [NanoReelBRoll] = []
        for other in existing where other.id != broll.id {
            guard other.start < broll.end - 1e-6, other.end > broll.start + 1e-6 else { result.append(other); continue }
            if broll.start - other.start >= dropBelow {
                var before = other
                before.length = broll.start - other.start
                result.append(before)
            }
            if other.end - broll.end >= dropBelow {
                var after = other
                after.id = UUID()
                after.start = broll.end
                after.footageIn = other.footageIn + broll.end - other.start
                after.length = other.end - broll.end
                result.append(after)
            }
        }
        result.append(broll)
        return result.sorted { $0.start < $1.start }
    }

    /// A new B-roll over a reel `range`: it starts on the first selected
    /// word and lasts the selection, or less if the footage is shorter.
    static func made(over range: ClosedRange<Double>, reelLength: Double, footageLength: Double,
                     sceneID: Int64, videoID: Int64?, reason: String) -> NanoReelBRoll? {
        let start = max(0, range.lowerBound)
        let length = min(range.upperBound - start, max(0, footageLength), reelLength - start)
        guard length >= dropBelow else { return nil }
        return NanoReelBRoll(start: start, length: length, footageIn: 0, sceneID: sceneID, videoID: videoID,
                             reason: String(reason.prefix(80)))
    }

    /// `broll` trimmed to play its footage from `footageIn` to `footageOut`.
    /// Its start in the reel stays; its length is the footage's, at least
    /// the minimum and never past the reel's end.
    static func trimmed(_ broll: NanoReelBRoll, footageIn: Double, footageOut: Double,
                        footageLength: Double, reelLength: Double) -> NanoReelBRoll {
        let room = max(0, reelLength - broll.start)
        let shortest = min(minimumLength, room, footageLength)
        let lower = min(max(0, footageIn), max(0, footageLength - shortest))
        let upper = min(max(footageOut, lower + shortest), footageLength, lower + room)
        var result = broll
        result.footageIn = lower
        result.length = max(0, upper - lower)
        return result
    }

    /// The same place on other footage, from its start: shorter if the new
    /// footage is.
    static func replacing(_ broll: NanoReelBRoll, sceneID: Int64, videoID: Int64?, footageLength: Double) -> NanoReelBRoll {
        var result = broll
        result.sceneID = sceneID
        result.videoID = videoID
        result.footageIn = 0
        result.length = max(0, min(broll.length, footageLength))
        return result
    }

    /// Cuts kept consistent with their passages after any edit: clamped to
    /// the passage (a start moved later carries the footage with it), cut
    /// short at the next cut, and dropped when almost nothing is left.
    static func reconciled(_ clips: [NanoClip]) -> [NanoClip] {
        clips.map { clip in
            guard let cuts = clip.brollCuts else { return clip }
            let trimmed = BRollCutMapping.trimmed(cuts, to: clip.range).sorted { $0.start < $1.start }
            var kept: [BRollCut] = []
            for (index, cut) in trimmed.enumerated() {
                var cut = cut
                if let next = trimmed[safe: index + 1] { cut.end = min(cut.end, next.start) }
                if cut.end - cut.start >= dropBelow { kept.append(cut) }
            }
            var clip = clip
            clip.brollCuts = kept.isEmpty ? nil : kept
            return clip
        }
    }

    /// The words a range covers (any part of them), for its underline.
    static func coveredRange(_ range: ClosedRange<Double>, words: [TranscriptQATrim.Word]) -> ClosedRange<Double> {
        let touched = words.filter { $0.end > range.lowerBound + 1e-6 && $0.start < range.upperBound - 1e-6 }
        guard let first = touched.first, let last = touched.last else { return range }
        return min(first.start, range.lowerBound)...max(last.end, first.start)
    }
}

/// The reel's own transcript: the kept words of each passage, in reel
/// order, on the reel's clock. B-roll is made by selecting in it.
nonisolated enum NanoReelTranscript {
    static func make(_ clips: [NanoClip], source: TranscriptQATrim.Transcript) -> TranscriptQATrim.Transcript {
        var result = TranscriptQATrim.Transcript()
        for (clip, start) in zip(clips, NanoReelClock.starts(clips)) {
            let shift = start - clip.start
            /// Who spoke the passage's line before; a line naming nobody continues it.
            var previous: String?
            var isFirst = true
            for line in source.lines {
                let kept = line.words.filter { TranscriptQATrim.contains($0, in: clip.range) }
                guard !kept.isEmpty else { continue }
                var words: [TranscriptQATrim.Word] = []
                for word in kept {
                    let moved = TranscriptQATrim.Word(id: result.words.count, text: word.text,
                        start: max(start, word.start + shift), end: max(start, min(start + clip.duration, word.end + shift)))
                    result.words.append(moved)
                    words.append(moved)
                }
                let name = line.speaker ?? ""
                let speaker = name.isEmpty ? previous : name
                result.lines.append(TranscriptQATrim.Line(
                    id: result.lines.count, start: words[0].start, end: words.last!.end, speaker: speaker, words: words,
                    continuesSpeaker: !isFirst && speaker == previous))
                previous = speaker
                isFirst = false
            }
        }
        result.lineOfWord = Array(repeating: 0, count: result.words.count)
        for line in result.lines {
            for word in line.words { result.lineOfWord[word.id] = line.id }
        }
        return result
    }

    /// Which lines of `make`'s transcript each passage has, in reel order;
    /// empty for a passage without words.
    static func sections(_ clips: [NanoClip], source: TranscriptQATrim.Transcript) -> [Range<Int>] {
        var next = 0
        return clips.map { clip in
            let count = source.lines.count { $0.words.contains { TranscriptQATrim.contains($0, in: clip.range) } }
            defer { next += count }
            return next..<(next + count)
        }
    }
}

extension NanoBRollRules {
    /// The B-rolls lying on the passage with this id, numbered as in the reel.
    static func touching(_ clipID: UUID, in clips: [NanoClip]) -> [(number: Int, broll: NanoReelBRoll)] {
        guard let index = clips.firstIndex(where: { $0.id == clipID }) else { return [] }
        return numbered(clips).filter { item in
            NanoReelClock.pieces(item.broll.range, in: clips).contains { $0.index == index }
        }
    }

    /// The passages without the B-rolls lying on `clipID`.
    static func clearing(_ clipID: UUID, in clips: [NanoClip]) -> [NanoClip] {
        let gone = Set(touching(clipID, in: clips).map(\.broll.id))
        guard !gone.isEmpty else { return clips }
        return applying(reel(clips).filter { !gone.contains($0.id) }, to: clips)
    }
}

extension NanoDraft {
    /// Empty the reel: every passage and the B-rolls on them. One Undo step.
    @discardableResult mutating func removeAllPassages() -> Bool { replace(with: []) }

    /// Take a passage out; the B-rolls on it go too. One Undo step.
    @discardableResult mutating func removePassage(_ id: UUID) -> Bool {
        replace(with: NanoBRollRules.clearing(id, in: clips).filter { $0.id != id })
    }

    /// Move a passage `step` places; the B-rolls on it are removed, since
    /// the words around them change. One Undo step.
    @discardableResult mutating func movePassage(_ id: UUID, by step: Int) -> Bool {
        var next = NanoBRollRules.clearing(id, in: clips)
        guard let index = next.firstIndex(where: { $0.id == id }) else { return false }
        let target = min(next.count - 1, max(0, index + step))
        guard target != index else { return false }
        let clip = next.remove(at: index)
        next.insert(clip, at: target)
        return replace(with: next)
    }

    /// Put `broll` on the reel (new, or in place of the one with its id).
    @discardableResult mutating func setBRoll(_ broll: NanoReelBRoll) -> Bool {
        let others = NanoBRollRules.reel(clips).filter { $0.id != broll.id }
        return replace(with: NanoBRollRules.applying(NanoBRollRules.placing(broll, among: others), to: clips))
    }

    @discardableResult mutating func removeBRoll(_ id: UUID) -> Bool {
        replace(with: NanoBRollRules.applying(NanoBRollRules.reel(clips).filter { $0.id != id }, to: clips))
    }

    /// Take the words in `range` out of the reel: a passage shrinks at an
    /// end, or splits in two around words in its middle. Its B-rolls stay
    /// with the words they lie on.
    @discardableResult mutating func removeWords(_ range: ClosedRange<Double>) -> Bool {
        var next: [NanoClip] = []
        for clip in clips {
            guard range.lowerBound < clip.end - 1e-6, range.upperBound > clip.start + 1e-6 else { next.append(clip); continue }
            if range.lowerBound > clip.start + 1e-6 {
                var left = clip
                left.end = range.lowerBound
                next.append(left)
            }
            if range.upperBound < clip.end - 1e-6 {
                var right = clip
                if range.lowerBound > clip.start + 1e-6 {
                    right.id = UUID()
                    // Both halves keep the B-rolls on their words: the right
                    // half's pieces are B-rolls of their own.
                    right.brollCuts = right.brollCuts?.map { cut in
                        var cut = cut
                        cut.id = UUID()
                        return cut
                    }
                }
                right.start = range.upperBound
                next.append(right)
            }
        }
        return replace(with: next)
    }
}

/// What the B-roll sheet can pick from, in three tabs: scenes marked B-roll,
/// every active scene, and whole videos. This project only.
nonisolated struct NanoBRollLibrary: Sendable {
    enum Tab: String, CaseIterable, Identifiable, Sendable {
        case marked = "B-roll", scenes = "Scenes", sources = "Sources"
        var id: String { rawValue }
    }

    struct Item: Identifiable, Sendable {
        enum Footage: Sendable {
            case scene(SceneRecord)
            case video(VideoRecord)
        }
        var footage: Footage
        var name: String
        var detail: String
        var searchText: String
        var id: String {
            switch footage {
            case .scene(let scene): "scene:\(scene.id)"
            case .video(let video): "video:\(video.id)"
            }
        }
        var sceneID: Int64 { if case .scene(let scene) = footage { scene.id } else { 0 } }
        var videoID: Int64? { if case .video(let video) = footage { video.id } else { nil } }
        var isMarked: Bool { if case .scene(let scene) = footage { scene.isBRoll } else { false } }
        var length: Double {
            switch footage {
            case .scene(let scene): scene.duration
            case .video(let video): video.duration
            }
        }
        /// The file and the second its footage starts at.
        var url: URL? {
            switch footage {
            case .scene(let scene): scene.videoURL
            case .video(let video): video.path.map { URL(fileURLWithPath: $0) }
            }
        }
        var origin: Double { if case .scene(let scene) = footage { scene.startTime } else { 0 } }
        /// The same footage as a cut (scene id, or the video's).
        func matches(_ cut: BRollCut) -> Bool { cut.videoID.map { $0 == videoID } ?? (videoID == nil && cut.sceneID == sceneID) }
    }

    var scenes: [Item] = []
    var videos: [Item] = []

    func items(_ tab: Tab) -> [Item] {
        switch tab {
        case .marked: scenes.filter(\.isMarked)
        case .scenes: scenes
        case .sources: videos
        }
    }

    /// The item a cut plays, in any tab.
    func item(for cut: BRollCut) -> Item? { (scenes + videos).first { $0.matches(cut) } }
    func item(for broll: NanoReelBRoll) -> Item? {
        (scenes + videos).first { item in
            broll.videoID.map { item.videoID == $0 } ?? (item.videoID == nil && item.sceneID == broll.sceneID)
        }
    }

    @concurrent
    static func make(scenes: [SceneRecord], videos: [VideoRecord], people: [PersonRecord]) async -> NanoBRollLibrary {
        let catalog = await MiniBRollLibrary.catalog(scenes: scenes, people: people)
        let names = Dictionary(videos.map { ($0.id, $0.filename) }, uniquingKeysWith: { first, _ in first })
        return NanoBRollLibrary(
            scenes: catalog.map { item in
                let file = names[item.scene.videoID] ?? item.scene.videoFilename
                let at = "\(item.scene.startTime.timecode)–\(item.scene.endTime.timecode)"
                // A scene named after its file says where in the file it is.
                return Item(footage: .scene(item.scene), name: item.name,
                            detail: item.name == file ? at : "\(file) · \(at)", searchText: item.searchText)
            },
            videos: videos.filter { $0.duration.isFinite && $0.duration > 0 }.map { video in
                Item(footage: .video(video), name: video.filename, detail: "Whole video",
                     searchText: [video.filename, video.type?.rawValue ?? ""].joined(separator: " "))
            })
    }

    @concurrent
    static func search(_ items: [Item], query: String) async -> [Item] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return items.filter { item in terms.allSatisfy { item.searchText.localizedStandardContains($0) } }
    }
}

/// How long each person speaks in the reel, for the Passages tab: per
/// passage, each speaker turn's kept words from the first word's start to
/// the last word's end, cut to the passage. Pauses between turns count for
/// nobody. Most first; ties by name.
nonisolated enum NanoSpeakerTime {
    struct Entry: Equatable, Sendable {
        var name: String
        var seconds: Double
    }

    static func entries(_ clips: [NanoClip], source: TranscriptQATrim.Transcript) -> [Entry] {
        var seconds: [String: Double] = [:]
        for clip in clips {
            for line in source.lines {
                let kept = line.words.filter { TranscriptQATrim.contains($0, in: clip.range) }
                guard let first = kept.first, let last = kept.last else { continue }
                let span = min(clip.end, last.end) - max(clip.start, first.start)
                guard span > 0 else { continue }
                let name = line.speaker.flatMap { $0.isEmpty ? nil : $0 } ?? TranscriptSpeakers.unknownLabel
                seconds[name, default: 0] += span
            }
        }
        return seconds.map { Entry(name: $0.key, seconds: $0.value) }
            .sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.name < $1.name }
    }
}
