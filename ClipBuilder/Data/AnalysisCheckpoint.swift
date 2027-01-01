import Foundation

/// Where an analysis of one video got to before it stopped — a Stop, a
/// crash, a dropped connection — so the next Analyze can carry on from
/// there instead of paying for every model call again. One row per video
/// in `analysis_checkpoints`, written as the run advances and deleted when
/// the video finishes. Everything a phase produced is kept verbatim, so a
/// resumed run lands the same scenes the uninterrupted one would have.
nonisolated struct AnalysisCheckpoint: Codable, Sendable, Equatable {
    var videoID: Int64
    var startedAt: Date
    var updatedAt: Date
    /// The analyze batch name the run was given, kept so the resumed run
    /// lands in the batch the user saw start.
    var runName: String
    /// The last stage the run reported ("mapping section 12 of 30").
    var stage: String = ""
    /// "tagging · 0:05" and "tagging · 0:10" are one stage: the clock after
    /// the dot is no reason to write the checkpoint again.
    static func isNewStage(_ stage: String, after last: String?) -> Bool {
        func name(_ stage: String) -> Substring { stage.components(separatedBy: " · ").first.map { $0[...] } ?? "" }
        return last.map { name($0) != name(stage) } ?? true
    }

    /// The last per-video progress fraction reported.
    var fraction: Double = 0
    /// What stopped the run, for the resume prompt; nil for a plain Stop.
    var lastError: String?
    /// The options the run started with — a resumed run keeps them.
    var plan: Plan
    var request: AnalysisRequest?
    /// The visual pass's finished pieces (non-podcast footage).
    var visual: VisualState?
    /// The podcast pass's finished pieces.
    var podcast: PodcastState?
    /// Set once the analyze batch is saved: the later stages only.
    var runID: Int64?
    var newPeople: [DetectedNewPerson] = []
    var suggestedFilename: String?
    /// The visual pipeline's people pass finished: the roster is in
    /// `video_people` and `newPeople` holds what it found. Optional so
    /// checkpoints written before the pass existed still decode.
    var peoplePassDone: Bool?
    var transcriptDone = false
    var fightScoringDone = false
    /// Parts of the video the finished run could not look at. Optional so
    /// older checkpoints still decode.
    var leftOut: [Range]?

    /// The batch is saved: drop the phase results, keep what was left out.
    mutating func dropPhaseResults() {
        leftOut = visual?.leftOut ?? leftOut
        visual = nil
    }

    /// "0:00–5:00 and 10:00–15:00 could not be analyzed", nil when all was.
    static func leftOutNote(_ ranges: [Range]?) -> String? {
        let parts = Set((ranges ?? []).map { "\(clock($0.start))–\(clock($0.end))" })
        guard !parts.isEmpty else { return nil }
        let ordered = (ranges ?? []).sorted { $0.start < $1.start }.map { "\(clock($0.start))–\(clock($0.end))" }
        var seen = Set<String>()
        return "\(ordered.filter { seen.insert($0).inserted }.formatted(.list(type: .and))) could not be analyzed"
    }

    private static func clock(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    var percent: Int { Int((fraction * 100).rounded()) }

    /// The run's settings, as the dispatch plan handed them over.
    struct Plan: Codable, Sendable, Equatable {
        var instructions = ""
        var sampleInterval: Double?
        var detectPeople = true
        var autoZoomUnframed = false
        var breakdownTags: [String] = []
        var trimRange: [Double]?
        var requiredPeopleKeys: [String] = []
        var pastedNotes: [AnalysisRunNote]?
        var smartSampling = true
        var includeTranscript = false
        var includeFightScoring = true
        var provider: String?
        var model: String?
    }

    struct Range: Codable, Sendable, Equatable {
        var start: Double
        var end: Double

        init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
        init(_ range: (start: Double, end: Double)) { start = range.start; end = range.end }
        var tuple: (start: Double, end: Double) { (start, end) }

        func matches(_ other: (start: Double, end: Double)) -> Bool {
            abs(start - other.start) < 0.01 && abs(end - other.end) < 0.01
        }
    }

    struct Sequence: Codable, Sendable, Equatable {
        var start: Double
        var end: Double
        var narrative: String
        var score: Double
    }

    struct Moment: Codable, Sendable, Equatable {
        var at: Double
        var note: String
        var dialog: String?
    }

    struct Person: Codable, Sendable, Equatable {
        var key: String
        var description: String
        var suggestedName: String?
        var correctedName: String?
        var firstSeen: Range
    }

    struct Outcome: Codable, Sendable, Equatable {
        var method: String
        var winner: String?
        var loser: String?
        var event: String?
        var round: Int?
    }

    /// The classic whole-video call's answer.
    struct Wide: Codable, Sendable, Equatable {
        var tags: [String: [Range]] = [:]
        var moments: [Moment] = []
        var sequences: [Sequence] = []
        var people: [Person] = []
        var outcome: Outcome?
        var suggestedFilename: String?
        var inferredType: String?
        /// The provider and model that actually answered.
        var provider: String?
        var model: String?
        /// The answer came from the video file, not stills. Nil in
        /// checkpoints saved before it was recorded.
        var usedNativeVideo: Bool?
    }

    /// One Smart Sampling window's answer (coarse map or dense breakdown).
    struct WindowResult: Codable, Sendable, Equatable {
        var window: Range
        var tags: [String: [Range]] = [:]
        var sequences: [Sequence] = []
        var moments: [Moment] = []
        var activity = 0.0
    }

    struct VisualState: Codable, Sendable, Equatable {
        var wide: Wide?
        var coarse: [WindowResult] = []
        var dense: [WindowResult] = []
        /// Windows whose call failed and stopped a run: failing again while
        /// the provider answers other questions leaves them out.
        var failed: [Range]?
        /// Windows the run goes on without, for the finished notice.
        var leftOut: [Range]?

        func coarseResult(for window: (start: Double, end: Double)) -> WindowResult? {
            coarse.first { $0.window.matches(window) }
        }

        func denseResult(for window: (start: Double, end: Double)) -> WindowResult? {
            dense.first { $0.window.matches(window) }
        }
    }

    struct PodcastState: Codable, Sendable, Equatable {
        /// The people pass finished: the roster is in `video_people`.
        var peopleDone = false
        var newPeople: [DetectedNewPerson] = []
        var suggestedFilename: String?
        var exchanges: [PodcastExchange]?
        var exchangesProvider: String?
        var exchangesModel: String?
        var transcriptionKey: String?
    }
}

// MARK: - Tuple bridges

/// The analyzer works in tuples; the checkpoint stores the same values.
nonisolated extension AnalysisCheckpoint.Range {
    static func encode(_ ranges: [String: [(start: Double, end: Double)]]) -> [String: [AnalysisCheckpoint.Range]] {
        ranges.mapValues { $0.map(AnalysisCheckpoint.Range.init) }
    }

    static func decode(_ ranges: [String: [AnalysisCheckpoint.Range]]) -> [String: [(start: Double, end: Double)]] {
        ranges.mapValues { $0.map(\.tuple) }
    }
}

nonisolated extension AnalysisCheckpoint.Sequence {
    init(_ sequence: (start: Double, end: Double, narrative: String, score: Double)) {
        self.init(start: sequence.start, end: sequence.end, narrative: sequence.narrative, score: sequence.score)
    }
    var tuple: (start: Double, end: Double, narrative: String, score: Double) { (start, end, narrative, score) }
}

nonisolated extension AnalysisCheckpoint.Moment {
    init(_ moment: (at: Double, note: String, dialog: String?)) {
        self.init(at: moment.at, note: moment.note, dialog: moment.dialog)
    }
    var tuple: (at: Double, note: String, dialog: String?) { (at, note, dialog) }
}

/// What the analyzer is handed to pick up an interrupted visual pass and
/// to report every finished piece as it lands.
nonisolated struct AnalysisCheckpointing: Sendable {
    var resume: AnalysisCheckpoint.VisualState?
    var save: @Sendable (AnalysisCheckpoint.VisualState) async -> Void
    /// Called once the batch is in the database, before the local post-passes:
    /// a stop during those must not leave a resume that saves it again.
    var saved: (@Sendable (_ runID: Int64, _ newPeople: [DetectedNewPerson], _ suggestedFilename: String?) async -> Void)? = nil
}

/// The podcast pass's counterpart.
nonisolated struct PodcastCheckpointing: Sendable {
    var resume: AnalysisCheckpoint.PodcastState?
    var save: @Sendable (AnalysisCheckpoint.PodcastState) async -> Void
}

/// Serializes checkpoint updates from parallel windows: each mutation is
/// applied and written before the next, so a later save never overwrites
/// an earlier one with an older snapshot.
actor AnalysisCheckpointRecorder<State: Sendable> {
    private(set) var state: State
    private let save: @Sendable (State) async -> Void

    init(state: State, save: @escaping @Sendable (State) async -> Void) {
        self.state = state
        self.save = save
    }

    func record(_ mutate: @Sendable (inout State) -> Void) async {
        mutate(&state)
        await save(state)
    }
}
