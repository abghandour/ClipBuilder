import Foundation

/// One stretch of the recording in a Nano reel, in source seconds.
nonisolated struct NanoClip: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var start: Double
    var end: Double
    /// A fight moment's name; transcript clips are named by their words.
    var title: String?
    /// B-roll placed over this passage's words (`NanoBRollRules`), on the
    /// source clock. Optional: older saved reels have none.
    var brollCuts: [BRollCut]? = nil

    var range: ClosedRange<Double> { start...max(start, end) }
    var duration: Double { max(0, end - start) }
    var isPlayable: Bool { start.isFinite && end.isFinite && start >= 0 && end > start }
}

/// The reel being put together in Nano, with Undo and Redo.
nonisolated struct NanoDraft: Equatable, Sendable {
    private(set) var clips: [NanoClip]
    /// What each dub does differently, by language and passage.
    private(set) var edits: NanoLanguageEdits
    private(set) var undoStack: [Snapshot] = []
    private(set) var redoStack: [Snapshot] = []
    static let undoLimit = 100

    struct Snapshot: Equatable, Sendable {
        var clips: [NanoClip]
        var edits: NanoLanguageEdits
    }

    init(clips: [NanoClip] = [], edits: NanoLanguageEdits = [:]) {
        let playable = clips.filter(\.isPlayable)
        self.clips = playable
        self.edits = NanoLanguageCuts.pruned(edits, to: playable)
    }

    var snapshot: Snapshot { Snapshot(clips: clips, edits: edits) }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var duration: Double { clips.reduce(0) { $0 + $1.duration } }

    /// The clip's place in the reel, counted from 1.
    func number(of id: UUID) -> Int? { clips.firstIndex { $0.id == id }.map { $0 + 1 } }

    /// True when the change did anything; an unchanged list adds no Undo step.
    @discardableResult
    private mutating func set(_ next: [NanoClip]) -> Bool {
        let next = NanoBRollRules.reconciled(next.filter(\.isPlayable))
        return set(Snapshot(clips: next, edits: NanoLanguageCuts.pruned(edits, to: next)))
    }

    @discardableResult
    private mutating func set(_ next: Snapshot) -> Bool {
        guard next != snapshot else { return false }
        undoStack.append(snapshot)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
        redoStack = []
        clips = next.clips
        edits = next.edits
        return true
    }

    /// One dub's choice for a passage; nil makes it follow the original
    /// again. The original and the other languages stay. One Undo step.
    @discardableResult mutating func setEdit(_ edit: NanoPassageEdit?, for id: UUID, language: String) -> Bool {
        guard clips.contains(where: { $0.id == id }) else { return false }
        var next = snapshot
        next.edits[language, default: [:]][id] = edit
        next.edits = NanoLanguageCuts.pruned(next.edits, to: clips)
        return set(next)
    }

    @discardableResult mutating func add(_ clip: NanoClip) -> Bool { set(clips + [clip]) }

    @discardableResult mutating func remove(_ id: UUID) -> Bool { set(clips.filter { $0.id != id }) }

    @discardableResult mutating func removeAll() -> Bool { set([]) }

    /// Every clip at once (the AI's passages), as one Undo step.
    @discardableResult mutating func replace(with next: [NanoClip]) -> Bool { set(next) }

    @discardableResult mutating func trim(_ id: UUID, to range: ClosedRange<Double>) -> Bool {
        set(clips.map { clip in
            guard clip.id == id, range.upperBound > range.lowerBound else { return clip }
            var clip = clip
            clip.start = range.lowerBound
            clip.end = range.upperBound
            return clip
        })
    }

    /// `step` places later in the reel (negative: earlier), kept inside the list.
    @discardableResult mutating func move(_ id: UUID, by step: Int) -> Bool {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return false }
        var next = clips
        let clip = next.remove(at: index)
        next.insert(clip, at: min(next.count, max(0, index + step)))
        return set(next)
    }

    /// Put a dragged clip where another one is.
    @discardableResult mutating func move(_ id: UUID, onto target: UUID) -> Bool {
        guard id != target, let to = clips.firstIndex(where: { $0.id == target }),
              let from = clips.firstIndex(where: { $0.id == id }) else { return false }
        return move(id, by: to - from)
    }

    mutating func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(snapshot)
        clips = previous.clips
        edits = previous.edits
    }

    mutating func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(snapshot)
        clips = next.clips
        edits = next.edits
    }
}

/// A reel as it was when Generate, Rough Cut or Builder was pressed: later
/// edits of the draft do not reach it.
nonisolated struct NanoReelRequest: Identifiable, Sendable {
    var id = UUID()
    var projectID: Int64
    var video: VideoRecord
    var clips: [NanoClip]
    var settings: NanoSettings
    var title: String
    /// The headline as the Headline row shows it (the overlay's first text
    /// when the overlay has words); nil reads `settings.headline`.
    var headline: String?
    /// The languages to make; nil makes every language the settings ask
    /// for (`LanguageTarget.all`). Kept on the request so a queued Generate
    /// Next renders the languages chosen when it was queued.
    var targets: [LanguageTarget]? = nil
    /// The project's languages when the reel was asked for: a recipe set to
    /// Project's languages dubs into these, even if the project changes
    /// while the reel waits in the queue.
    var projectLanguages: ProjectLanguages? = nil
    /// Dub languages added to the recipe's for this reel.
    var addedLanguages: [String] = []
    /// The reel's own lip sync switches, by `NanoLanguagePick` key.
    var lipSync: [String: Bool] = [:]
    /// The reel's own room sound switch; nil follows the recipe.
    var roomSound: Bool? = nil
    var delivery: DubDeliveryChoice? = nil
    /// The reel's own speed, 1 for normal; nil follows the recipe.
    var speed: Double? = nil
    /// Each dub's own passages by `NanoLanguagePick` key, as they were
    /// checked: Try Again and a queued reel play the same ones. Nil lets the
    /// render move the ends to whole sentences itself (Talking Head).
    var passages: [String: [NanoClip]]? = nil
    /// The finished reel this one makes again, for the clips that missed lip sync.
    var retryOf: Int64? = nil
    /// Waiting in the queue, but only until the user asks: a Stop or a
    /// failure held it. Nothing starts it by itself.
    var held = false

    /// Marks this reel's saved selection as Nano's, so the Full wizard never lists it.
    var tag: String { NanoReelRequest.tagPrefix + id.uuidString }
    static let tagPrefix = "neo:"
}

/// The reels waiting to be made, of every project of the profile. Pure.
nonisolated enum NanoReelQueue {
    /// The next reel that may start by itself in the open project; another
    /// project's wait until the user is back in it.
    static func next(_ queue: [NanoReelRequest], projectID: Int64?) -> Int? {
        queue.firstIndex { $0.projectID == projectID && !$0.held }
    }

    /// Whether the project has reels that start by themselves.
    static func isWaiting(_ queue: [NanoReelRequest], projectID: Int64?) -> Bool { next(queue, projectID: projectID) != nil }

    /// How many start by themselves, one after another.
    static func starting(_ queue: [NanoReelRequest], projectID: Int64?) -> Int {
        queue.count { $0.projectID == projectID && !$0.held }
    }

    /// Holds the project's reels, or lets them go.
    static func holding(_ queue: [NanoReelRequest], projectID: Int64?, _ held: Bool) -> [NanoReelRequest] {
        queue.map { request in
            guard request.projectID == projectID else { return request }
            var request = request
            request.held = held
            return request
        }
    }

    /// Whether a reel is being made again: under way, or about to be.
    static func isRetrying(_ reelID: Int64, running: NanoReelRequest?, queue: [NanoReelRequest]) -> Bool {
        running?.retryOf == reelID || queue.contains { $0.retryOf == reelID && !$0.held }
    }
}

nonisolated enum NanoPlan {
    /// The reel's plan: its clips in order, joined by hard cuts.
    /// `sceneIDs` runs alongside `clips`.
    /// `languages` are the dubs' own passages; each keeps its original's scene.
    static func plan(clips: [NanoClip], sceneIDs: [Int64], name: String, headline: String?,
                     languages: [String: [NanoClip]]? = nil) -> WizardPlan {
        func piece(_ clip: NanoClip, _ sceneID: Int64) -> WizardPlanClip {
            var piece = WizardPlanClip(sceneID: sceneID, start: clip.start, end: clip.end)
            piece.brollCuts = clip.brollCuts
            return piece
        }
        let pieces = zip(clips, sceneIDs).map(piece)
        let scenes = Dictionary(zip(clips.map(\.id), sceneIDs), uniquingKeysWith: { first, _ in first })
        var plan = WizardPlan(targetDuration: clips.reduce(0) { $0 + $1.duration }, rationale: name,
                          musicName: nil, musicVolume: 0, clips: pieces,
                          transitions: Array(repeating: "cut", count: max(0, pieces.count - 1)), headline: headline)
        plan.languageClips = languages?.mapValues { own in
            own.compactMap { clip in scenes[clip.id].map { piece(clip, $0) } }
        }
        return plan
    }

    /// The reel's name: the headline, else the first clip's title or words.
    static func title(clips: [NanoClip], words: [TranscriptQATrim.Word], headline: String?) -> String {
        let headline = headline?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !headline.isEmpty { return headline }
        guard let first = clips.first else { return "Nano reel" }
        return label(first, words: words, number: 1, limit: 60)
    }

    static func label(_ clip: NanoClip, words: [TranscriptQATrim.Word], number: Int, limit: Int = 120) -> String {
        if let title = clip.title, !title.isEmpty { return title }
        let text = MiniWizardTranscriptRules.text(for: clip.range, words: words)
        return text.isEmpty ? "Clip \(number)" : MiniWizardTranscriptRules.title(text: text, number: number, limit: limit)
    }
}

/// The transcript row and stored word behind a word on screen, for fixing it
/// or changing who says it.
nonisolated enum NanoWords {
    static func row(at time: Double, rows: [TranscriptRow]) -> TranscriptRow? {
        rows.first { !$0.isTranslation && $0.startTime <= time + 0.0005 && time < $0.endTime }
    }

    /// Nil when the line's stored words do not match its text one for one:
    /// fixing by position would then touch the wrong word.
    static func wordID(for word: TranscriptQATrim.Word, rows: [TranscriptRow]) -> TranscriptWordRules.WordID? {
        for row in rows where !row.isTranslation && row.startTime <= word.end && word.start <= row.endTime {
            guard let stored = TranscriptWordRules.aligned(row) else { continue }
            if let index = stored.indices.first(where: {
                abs(stored[$0].start - word.start) < 0.0005 && abs(stored[$0].end - word.end) < 0.0005
                    && stored[$0].word.trimmingCharacters(in: .whitespacesAndNewlines) == word.text
            }) { return .init(rowID: row.id, index: index) }
        }
        return nil
    }

    /// How many words of the recording touch the range.
    static func count(in range: ClosedRange<Double>, words: [TranscriptQATrim.Word]) -> Int {
        words.count { TranscriptQATrim.contains($0, in: range) }
    }
}
