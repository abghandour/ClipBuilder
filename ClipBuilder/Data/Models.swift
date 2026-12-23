import Foundation

/// Row models mirroring the ClipBuilder SQLite schema (one DB per profile).
/// Field names track the Python app's columns so existing databases open
/// unchanged.

nonisolated struct VideoRecord: Identifiable, Sendable, Hashable {
    var id: Int64
    var hash: String
    var filename: String
    var path: String?
    var duration: Double
    var width: Int
    var height: Int
    var wide: Bool
    var createdDate: Date { VideoCreationDates.parse(createdAt ?? discoveredAt) ?? .distantPast }
    var discoveredAt: String?
    var createdAt: String? = nil
    var analyzedAt: String?
    var visualAnalyzedAt: String?
    var speechAnalyzedAt: String?
    var visualAnalyzerProvider: String?
    var visualAnalyzerModel: String?
    var speechAnalyzerProvider: String?
    var speechAnalyzerModel: String?
    /// When the people-only pass last ran — the gate tag detection requires.
    var peopleDetectedAt: String?
    /// The model that detected this video's people roster.
    var peopleProvider: String? = nil
    var peopleModel: String? = nil
    /// Seconds the people pass and the speech pass took, when recorded.
    var peopleSeconds: Double? = nil
    var speechSeconds: Double? = nil
    /// The model that proposed the current filename; nil = named by hand.
    var namingProvider: String? = nil
    var namingModel: String? = nil
    /// VideoType raw value; nil until the analyzer infers it or the user
    /// picks one in the Analyze table.
    var videoType: String?
    /// BCP-47 locale id the footage is spoken in ("pt-BR"); nil = unknown.
    var language: String? = nil
    /// `VideoLanguage.Source` raw value: user, transcript or detected.
    var languageSource: String? = nil
    /// Podcast layout metadata populated by the sparse Vision pass.
    var podcastLayout: String? = nil
    var podcastSeamX: Double? = nil
    var podcastLayoutConfidence: Double? = nil
    /// Grid layouts: the tiles (JSON array of PodcastTile).
    var podcastTilesJSON: String? = nil
    var podcastTiles: [PodcastTile] {
        guard let data = podcastTilesJSON?.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([PodcastTile].self, from: data)) ?? []
    }

    /// Manual choices only; missing local targets are preserved during sync.
    var activeRunKey: String? = nil
    var activeTranscriptionKey: String? = nil
    var driveFileID: String? = nil
    var driveLink: String? = nil
    var driveOffloaded: Bool = false
    var driveShared: Bool = false

    var sourceAvailable: Bool? = nil
    var locallyDownloaded: Bool? = nil
    var isPresent: Bool { path != nil && (sourceAvailable ?? (driveFileID != nil || FootageAvailability.isPresent(path: path))) }
    /// The file is on this Mac. `isPresent` also admits a Drive copy that
    /// media actions fetch on demand; lists outside Sources show only this.
    var isLocal: Bool { path != nil && (locallyDownloaded ?? FootageAvailability.isLocal(path: path)) }
    /// On Drive but not on this Mac: Sources lists it with a Download action.
    var isDriveOnly: Bool { !isLocal && driveFileID != nil }
    /// Neither here nor on Drive: nothing can show or use it.
    var isReachable: Bool { isLocal || driveFileID != nil }

    static let notPresentReason = "Not on this Mac"

    /// Legacy media views take a URL. A missing row gets an inert, absolute URL
    /// rather than resolving an empty path to the application's working folder.
    /// Media actions must check isPresent before using it.
    var url: URL { URL(fileURLWithPath: path ?? "/.clipbuilder-unavailable/\(id)") }

    func requirePresent() throws {
        guard isPresent else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "\(filename): Not on this Mac. Download or import the source file first."]) }
    }

    var type: VideoType? { videoType.flatMap(VideoType.init(rawValue:)) }

    /// Who ran the latest visual analysis pass.
    var visualAnalysisProvenance: AIProvenance? {
        AIProvenance(provider: visualAnalyzerProvider, model: visualAnalyzerModel,
                     task: "analysis", sqliteDate: visualAnalyzedAt)
    }

    /// Who detected the people roster.
    var peopleProvenance: AIProvenance? {
        var provenance = AIProvenance(provider: peopleProvider, model: peopleModel,
                                      task: "people", sqliteDate: peopleDetectedAt)
        provenance?.duration = peopleSeconds
        return provenance
    }

    /// Who proposed the current filename (nil = renamed by hand or never).
    var namingProvenance: AIProvenance? {
        AIProvenance(provider: namingProvider, model: namingModel, task: "naming")
    }
}

/// What kind of footage a source video is. The analyzer infers it during the
/// visual pass (never overwriting a value that's already set); the user can
/// change it in the Analyze table's Type column. Fight-only features — the
/// fight-scoring pass and fan-reaction research — skip videos that are known
/// not to show a fight, and the wizard planner sees the type per scene.
nonisolated enum VideoType: String, CaseIterable, Sendable {
    case fight
    case training
    case interview
    case podcast
    case recap
    case screen
    /// A short clip of one person speaking straight to camera. Analysis
    /// only transcribes it.
    case talkingHead = "talking_head"
    case other

    var label: String {
        switch self {
        case .fight: "Fight"
        case .training: "Training"
        case .interview: "Interview"
        case .podcast: "Podcast"
        case .recap: "Fight Recap"
        case .screen: "Screen recording"
        case .talkingHead: "Talking Head"
        case .other: "Other"
        }
    }

    /// Analysis only transcribes this type: no checkpoint, scenes, people
    /// pass or fight scoring.
    var transcriptOnly: Bool { self == .talkingHead }

    /// A type as a model or a person writes it: case, spaces and hyphens
    /// are forgiven, so "Talking Head" and "talking-head" both read as
    /// `.talkingHead`.
    static func parse(_ raw: String) -> VideoType? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
        return VideoType(rawValue: normalized)
    }

    /// Recordings shorter than this start on Talking Head in the
    /// pre-analysis type prompt instead of "Let analysis guess".
    static let talkingHeadPromptMaxDuration: Double = 180

    /// The type the pre-analysis prompt starts on; nil = let analysis guess.
    static func promptDefault(duration: Double) -> VideoType? {
        duration > 0 && duration < talkingHeadPromptMaxDuration ? .talkingHead : nil
    }

    /// Fight scoring and fan-reaction research only make sense for footage
    /// showing an actual bout — a recap still does.
    var supportsFightFeatures: Bool { self == .fight || self == .recap }

    /// The talking is commentary over the picture: the people on screen are
    /// not assumed to be the ones speaking.
    var voicesAreCommentary: Bool { self == .fight || self == .recap }

    /// Transcript-first analysis with speaker turns and Q&A exchanges.
    var usesPodcastPass: Bool { self == .podcast || self == .interview }
}

/// What role a person plays in the footage — the People screen groups and
/// filters by it. User-assigned; nil until they pick one.
nonisolated enum PersonCategory: String, CaseIterable, Sendable, Codable, Hashable {
    case fighter, trainer, press, official, fan, staff, other

    var label: String {
        switch self {
        case .fighter: "Fighter"
        case .trainer: "Trainer"
        case .press: "Press"
        case .official: "Official"
        case .fan: "Fan"
        case .staff: "Staff"
        case .other: "Other"
        }
    }

    var pluralLabel: String {
        switch self {
        case .fighter: "Fighters"
        case .trainer: "Trainers"
        case .press: "Press"
        case .official: "Officials"
        case .fan: "Fans"
        case .staff: "Staff"
        case .other: "Other"
        }
    }

    var systemImage: String {
        switch self {
        case .fighter: "figure.boxing"
        case .trainer: "figure.cross.training"
        case .press: "mic"
        case .official: "flag.checkered"
        case .fan: "hands.clap"
        case .staff: "person.badge.key"
        case .other: "person"
        }
    }
}

/// A distinct person the analyzer detected across the profile's footage.
/// Identity is the AI-assigned `key` (matched visually across videos via the
/// descriptor); the user gives them a real name in the People section.
nonisolated struct PersonRecord: Identifiable, Sendable, Hashable {
    var id: Int64
    var key: String
    var name: String
    var descriptor: String
    /// Tucked into the People screen's Hidden bucket — identity untouched,
    /// so detection still reuses the key and scene tags stay.
    var hidden: Bool = false
    /// Hand-picked avatar override: the frame (video + time) plus the
    /// normalized face box (top-left origin). Nil = automatic (marker
    /// portrait, else the first scene's largest face).
    var avatarVideoID: Int64? = nil
    var avatarTime: Double? = nil
    var avatarBoxJSON: String? = nil
    /// The role the user filed this person under; nil = not categorized yet.
    var category: PersonCategory? = nil
    /// Where this person's name tag sits (a `NameTagPlanner.Corner` raw
    /// value), chosen in the people editor; nil follows the run's position.
    var tagPosition: String? = nil

    var avatarBox: VideoPersonRecord.PortraitBox? {
        avatarBoxJSON?.data(using: .utf8)
            .flatMap { try? JSONDecoder().decode(VideoPersonRecord.PortraitBox.self, from: $0) }
    }

    /// The scene tag the analyzer records for footage featuring this person.
    var tag: String { "person:\(key)" }

    /// The name the user confirmed; else the name the analyzer read when it
    /// minted the key ("marcello-spinelli" → "Marcello Spinelli"), so an
    /// unconfirmed person is still called what the footage calls them;
    /// else "Unnamed person" for a key that carries no name.
    var displayName: String {
        if !name.isEmpty { return name }
        return keyName ?? "Unnamed person"
    }

    /// True until the user confirms or types a name.
    var isUnnamed: Bool { name.isEmpty }

    /// What a name tag calls this person: the confirmed name, else the name
    /// the analyzer read when it minted the key ("tanner-boser"), which is
    /// what the people editor and the People screen already show. nil for a
    /// generic key ("person-2") or a descriptive one with a counter in it
    /// ("fighter-1-primary"), which is no name to burn into a video.
    var tagName: String? {
        if !name.isEmpty { return name }
        guard let keyName, !key.split(separator: "-").contains(where: { $0.allSatisfy(\.isNumber) }) else { return nil }
        return keyName
    }

    /// Still waiting on the user: no confirmed name yet. The People screen
    /// files these under Unknown until a name is confirmed.
    var needsConfirmation: Bool { isUnnamed }

    /// The key read as a name, nil for generic keys ("person-2", "speaker-1").
    var keyName: String? { Self.keyName(key) }

    nonisolated static func keyName(_ key: String) -> String? {
        let words = key.split(separator: "-").map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty, words.contains(where: { $0.contains { $0.isLetter } }) else { return nil }
        let generic: Set<String> = ["person", "speaker", "unknown", "guest", "host", "man", "woman", "fighter"]
        if words.count <= 2, let first = words.first?.lowercased(), generic.contains(first),
           words.dropFirst().allSatisfy({ $0.allSatisfy(\.isNumber) }) {
            return nil
        }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

/// A person first detected during the current analysis run — queued for the
/// end-of-run review sheet where the user names them or folds them into an
/// existing identity.
nonisolated struct DetectedNewPerson: Identifiable, Sendable, Hashable, Codable {
    var key: String
    var descriptor: String
    /// Name the analyzer lifted from the video filename, offered as a pre-fill.
    var suggestedName: String?
    var videoURL: URL
    var videoFilename: String
    /// Midpoint of the person's first visible range — the review sheet's frame.
    var sampleTime: Double

    var id: String { key }
}

/// Payload for the end-of-analysis people review sheet: everyone the run
/// detected that wasn't already in the registry.
nonisolated struct PeopleReviewRequest: Identifiable, Sendable {
    let id = UUID()
    var people: [DetectedNewPerson]
}

/// The result the analyzer extracted from a video: who beat whom, how, and
/// (when visible) at which event. Drives the wizard's result headlines and
/// captions for fight-recap reels.
nonisolated struct FightOutcome: Identifiable, Sendable, Hashable {
    var id: Int64
    var videoID: Int64
    var runID: Int64
    /// "ko", "tko", "submission", "decision", "draw", "no-contest".
    var method: String
    /// Person keys from the registry; nil when the analyzer couldn't tell.
    var winnerKey: String?
    var loserKey: String?
    /// Event name if visible in broadcast graphics (e.g. "UFC 330").
    var event: String?
    /// Round number when the fight clock's round indicator was readable
    /// (e.g. "R5" → 5).
    var round: Int?
}

/// One end-of-analysis filename proposal: the analyzer judged the current
/// name auto-generated (screen-recording default, IMG_…, hex) and built a
/// descriptive one from the content — people, event, round.
nonisolated struct RenameSuggestion: Identifiable, Sendable, Hashable {
    var videoID: Int64
    var currentFilename: String
    var suggestedName: String
    /// The model that proposed the name — stamped on the video when applied.
    var provenance: AIProvenance? = nil

    var id: Int64 { videoID }
}

/// Payload for the end-of-analysis rename review sheet.
nonisolated struct RenameReviewRequest: Identifiable, Sendable {
    let id = UUID()
    var suggestions: [RenameSuggestion]
}

/// One scored fight action from the fight-scoring pass: a timestamped event
/// attributed to a fighter, worth points. The pace graph and the per-fighter
/// "who is winning" lines both derive from these rows.
nonisolated struct FightEventRecord: Identifiable, Sendable, Hashable, Codable {
    var id: Int64
    var videoID: Int64
    var time: Double
    /// Person key from the registry; "" when the model couldn't attribute.
    var fighterKey: String
    var action: String
    var points: Double
    /// The model that logged this event.
    var provider: String? = nil
    var model: String? = nil

    var targetKey: String? = nil
    var endTime: Double? = nil
    var outcome: String? = nil
    var detail: String? = nil
    var scoringVersion: Int? = nil
    var generation: Int64? = nil

    var provenance: AIProvenance? {
        AIProvenance(provider: provider, model: model, task: "analysis")
    }
}

/// Where one scored strike's limb and impact are in the picture, saved with
/// the video so the player and reel generation read it instead of finding
/// it again. Matches its event by video, time and fighter. `track` is nil
/// when the poses never showed the strike.
nonisolated struct StrikeHighlightRecord: Sendable, Equatable {
    var videoID: Int64
    var time: Double
    var fighterKey: String
    var track: StrikeHighlightRules.Track?

    func matches(time: Double, fighterKey: String) -> Bool {
        abs(self.time - time) < 0.001 && self.fighterKey == fighterKey
    }

    /// Where Pause on contact freezes for this strike: the tracked moment
    /// of impact, or the scorer's stamp (a still up to about a quarter of a
    /// second from contact) when no limb could be tracked. A pause needs
    /// only a time, so a strike the pose detector cannot read still pauses.
    var pauseTime: Double { track?.contact ?? time }
}

/// The point system for scored fight actions — MMA-judging-flavored weights.
/// Points are stored on each event, so re-weighting only affects new passes.
nonisolated enum FightScoring {
    static let actionPoints: [(action: String, points: Double, label: String)] = [
        ("strike", 1, "Strike landed"),
        ("significant_strike", 2, "Significant strike"),
        ("ground_strike", 1, "Ground strike"),
        ("knockdown", 8, "Knockdown"),
        ("hurt", 5, "Opponent hurt/wobbled"),
        ("takedown", 4, "Takedown"),
        ("takedown_attempt", 0, "Takedown attempt"),
        ("submission_attempt", 5, "Submission attempt"),
        ("dominant_position", 3, "Dominant position gained"),
        ("reversal", 2, "Reversal/sweep"),
    ]

    static func points(for action: String, outcome: String? = nil) -> Double {
        if action == "takedown_attempt" { return outcome == "completed" ? 4 : 0 }
        return actionPoints.first { $0.action == action }?.points ?? 1
    }

    static var actionKeys: [String] { actionPoints.map(\.action) }
}

/// Web-crawled fan-reaction research for one video's fight — saved as video
/// metadata from the Analyze page. `summaryJSON` is the model-distilled,
/// user-editable story the wizards inject into planning and captions.
nonisolated struct FightResearchRecord: Identifiable, Sendable, Hashable {
    var id: Int64
    var videoID: Int64
    /// User-confirmed fight identity, e.g. "Jan Blachowicz vs Carlos Ulberg".
    var fightLabel: String
    var event: String
    var fightDate: String
    /// Story JSON: fight, sentiment, talking_points, controversy,
    /// story{angle, arc, hook_line, overlay_lines}.
    var summaryJSON: String
    /// JSON array of the sources the crawler actually fetched.
    var sourcesJSON: String
    var researchedAt: Date?
    var provider: String?
    var model: String?

    var provenance: AIProvenance? {
        var provenance = AIProvenance(provider: provider, model: model, task: "fight_research", at: researchedAt)
        provenance?.technique = summary["technique"] as? String
        return provenance
    }

    var summary: [String: Any] {
        summaryJSON.data(using: .utf8)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    var sources: [String] {
        sourcesJSON.data(using: .utf8)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String] } ?? []
    }

    /// Overlay-text candidates (hook first) for the wizards' suggestions.
    var overlayLines: [String] {
        guard let story = summary["story"] as? [String: Any] else { return [] }
        var lines: [String] = []
        if let hook = story["hook_line"] as? String, !hook.isEmpty { lines.append(hook) }
        for line in story["overlay_lines"] as? [String] ?? [] where !line.isEmpty {
            if !lines.contains(line) { lines.append(line) }
        }
        return lines
    }
}

/// A user note anchored at a timestamp in a source video — injected into
/// that video's analysis prompt as highest-priority guidance.
nonisolated struct VideoNote: Identifiable, Sendable, Hashable {
    var id: Int64
    var videoID: Int64
    var atTime: Double
    var note: String
    /// Set on AI-written notes (saved soundbites); nil = the user's own.
    var provider: String? = nil
    var model: String? = nil

    var provenance: AIProvenance? {
        AIProvenance(provider: provider, model: model, task: "soundbites")
    }
}

/// A user-drawn box identifying one person at one moment of a video —
/// ground truth handed to the analyzer so people recognition stops guessing.
/// Coordinates are normalized (0–1) in display space, top-left origin.
/// One person the people-only pass found in a specific video, with the
/// portrait box its roster avatar is cropped from.
/// People-pass evidence in source seconds. Empty ranges mean present somewhere in the video.
nonisolated struct VideoPersonRanges: Sendable, Equatable {
    var key: String
    var name: String
    var ranges: [ScriptTimeRange]
}

nonisolated struct VideoPersonRecord: Identifiable, Sendable, Hashable {
    var videoID: Int64
    var personID: Int64
    var key: String
    var name: String
    var descriptor: String
    var portraitAt: Double
    var portraitBox: PortraitBox?
    var ranges: [ClosedRange<Double>] = []

    var vip: Bool?
    var vipSource: String?
    var vipReason: String?

    var isVIP: Bool { vip == true }
    var id: Int64 { personID }
    var displayName: String { name.isEmpty ? key : name }

    /// Normalized top-left box around the person at `portraitAt`.
    nonisolated struct PortraitBox: Codable, Sendable, Hashable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
    }
}

/// A user-framed Center Stage keyframe: "at this moment, frame it exactly
/// here." Normalized top-left display coordinates; a hard hint the camera
/// path passes through, overriding tracking around its timestamp.
nonisolated struct CameraHint: Identifiable, Sendable, Hashable {
    var id: Int64
    var videoID: Int64
    var atTime: Double
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

nonisolated struct PersonMarker: Identifiable, Sendable, Hashable {
    var id: Int64
    var videoID: Int64
    var atTime: Double
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    /// nil until the user picks who the box marks.
    var personID: Int64?
    /// The boxed person must be EXCLUDED for the whole video: never framed
    /// by Center Stage and never registered/tagged by the analyzer.
    var ignored = false
}

/// One analysis pass over a video: when it ran, the instructions and notes
/// context it used, and which model produced it. Scenes belong to a batch,
/// so re-analyzing a video adds a new batch alongside the old one.
nonisolated struct AnalysisRun: Identifiable, Sendable, Hashable {
    var requestHash: String? = nil
    var requestJSON: String? = nil
    var runKey: String? = nil
    var id: Int64
    var videoID: Int64
    var name: String
    var instructions: String
    var provider: String?
    var model: String?
    /// Whether this batch's analyze run produced (or kept) a transcript.
    var hasTranscript: Bool
    /// Seconds between sampled frames; 0 = automatic (1–3s by length).
    var sampleInterval: Double
    /// Snapshot of the video's timestamped notes at analysis time
    /// ([AnalysisRunNote] JSON); nil for batches that predate note snapshots.
    var notesJSON: String?
    var createdAt: String?
    // Denormalized from the joined videos row for display.
    var videoFilename: String
    var videoPath: String
    var sceneCount: Int
    var settingsJSON: String? = nil
    var modelsJSON: String? = nil

    var sourceAvailable: Bool? = nil
    var isPresent: Bool { sourceAvailable ?? FootageAvailability.isPresent(path: videoPath) }
    /// The source file is on this Mac; lists outside Sources show only these.
    var isLocal: Bool { FootageAvailability.isLocal(path: videoPath) }
    var videoURL: URL { URL(fileURLWithPath: videoPath.isEmpty ? "/.clipbuilder-unavailable/\(videoID)" : videoPath) }

    /// Who analyzed this batch.
    var provenance: AIProvenance? {
        AIProvenance(provider: provider, model: model, task: "analysis", sqliteDate: createdAt)
    }

    /// Decoded note snapshot; nil when this batch predates note snapshots.
    var noteSnapshot: [AnalysisRunNote]? {
        guard let data = notesJSON?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([AnalysisRunNote].self, from: data)
    }
}

/// One timestamped note as recorded on an analyze batch.
nonisolated struct AnalysisRunNote: Codable, Sendable, Hashable {
    var at: Double
    var note: String
}

nonisolated struct SceneRecord: Identifiable, Sendable, Hashable {
    var id: Int64
    var videoID: Int64
    var runID: Int64?
    /// Effective range: curation edits already substituted in.
    var startTime: Double
    var endTime: Double
    /// The range analysis originally detected — the editor's reset target.
    var originalStart: Double = 0
    var originalEnd: Double = 0
    /// The AI that favorited it; nil = the user's own pick.
    var favoriteProvider: String? = nil
    var favoriteModel: String? = nil
    /// The analyzer's beat-by-beat story of the sequence.
    var narrative: String?
    /// Entertainment score 0–10 (escalation-aware, audio-excitement boosted).
    var score: Double?
    /// Crowd-loudness excitement 0–1 measured from the source audio.
    var excitement: Double?
    /// Set on breakdown actions: the sequence scene they were cut from.
    var parentSceneID: Int64?
    /// The user hand-picked this scene as the best of its stack of
    /// near-simultaneous scenes — it overrides the AI's pick on top.
    var stackChoice: Bool = false
    var excluded: Bool
    var ignored: Bool
    var favorite: Bool
    var cropXFrac: Double?
    var freeCropsJSON: String?
    var centerStagePathJSON: String?
    var modelsJSON: String? = nil
    var tags: [String]
    var gradeAverage: Double?
    var gradeCount: Int
    /// The most recent grade the user gave this scene — drives the filled
    /// thumbs on scene cards so graded scenes are tellable from ungraded.
    var lastGrade: Int?
    // Denormalized from the joined videos row for display/rendering.
    var videoPath: String
    var videoFilename: String
    var videoDuration: Double
    var videoWidth: Int = 0
    var videoHeight: Int = 0
    var wide: Bool

    var duration: Double { endTime - startTime }
    var isBRoll: Bool { tags.contains("b-roll") }
    var sourceAvailable: Bool? = nil
    var isPresent: Bool { sourceAvailable ?? FootageAvailability.isPresent(path: videoPath) }
    /// The source file is on this Mac; lists outside Sources show only these.
    var isLocal: Bool { FootageAvailability.isLocal(path: videoPath) }
    var videoURL: URL { URL(fileURLWithPath: videoPath.isEmpty ? "/.clipbuilder-unavailable/\(videoID)" : videoPath) }

    /// Who selected this favorite, when it was proposed by AI.
    var favoriteProvenance: AIProvenance? {
        guard favorite else { return nil }
        return AIProvenance(provider: favoriteProvider, model: favoriteModel, task: "curate")
    }

    /// Center Stage paths are computed on-device by Apple Vision tracking.
    var framingProvenance: AIProvenance? {
        centerStagePathJSON == nil ? nil : .appleVision(task: "framing")
    }

    /// Decoded Center Stage camera path recorded during analysis; nil when
    /// the scene wasn't tracked (or tracked poorly).
    var centerStagePath: SceneCameraPath? {
        guard let data = centerStagePathJSON?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SceneCameraPath.self, from: data)
    }
}

/// One Center Stage camera keyframe: the crop rect normalized to the source
/// frame (top-left origin), at a time relative to the scene start.
nonisolated struct CameraPathKeyframe: Codable, Sendable, Hashable {
    var t: Double
    var x: Double
    var y: Double
    var w: Double
    var h: Double
}

/// A scene's stored Center Stage camera path, with the camera preset it was
/// computed with — a render only reuses it when the presets match.
nonisolated struct SceneCameraPath: Codable, Sendable, Hashable {
    var camera: String
    var keyframes: [CameraPathKeyframe]
}

nonisolated struct MomentRecord: Identifiable, Sendable, Hashable {
    var id: Int64
    var videoID: Int64
    var atTime: Double
    var note: String
    var dialog: String?
}

nonisolated struct TranscriptionSet: Identifiable, Sendable, Hashable {
    var id: String
    var createdAt: String
    var model: String?
    var provider: String? = nil
    var language: String? = nil
    var segmentCount = 0
    var hasTranslations = false
    var editedCount = 0
    var isActive = false
    var isPinned = false
    /// The user's name for the set; nil until they give one.
    var name: String? = nil
}

nonisolated struct TranscriptRow: Identifiable, Sendable, Hashable, Codable {
    var id: Int64
    var videoID: Int64
    var language: String
    var isTranslation: Bool
    var startTime: Double
    var endTime: Double
    var text: String
    var originalText: String?
    var wordsJSON: String?
    var originalWordsJSON: String? = nil
    var provider: String?
    var model: String?
    var technique: String? = nil
    var seconds: Double? = nil
    /// Who says this line, as the user set it: nil = whoever the speaker
    /// turns say, "" = nobody known (Unknown), else a person key.
    var speakerKey: String? = nil
    var transcriptionKey: String? = nil
    var transcriptionCreatedAt: String? = nil

    var speaker: SpeakerAttribution {
        get { SpeakerAttribution(stored: speakerKey) }
        set { speakerKey = newValue.stored }
    }

    /// A transcript line's speaker as the user set it.
    nonisolated enum SpeakerAttribution: Sendable, Hashable {
        /// Follow the speaker turns (the default).
        case automatic
        /// The user said nobody the app knows says this.
        case unknown
        case person(key: String)

        init(stored: String?) {
            switch stored {
            case nil: self = .automatic
            case "": self = .unknown
            case let key?: self = .person(key: key)
            }
        }

        var stored: String? {
            switch self {
            case .automatic: nil
            case .unknown: ""
            case .person(let key): key
            }
        }
    }

    var provenance: AIProvenance? {
        var provenance = AIProvenance(provider: provider, model: model, task: "transcribe")
        provenance?.technique = technique
        provenance?.duration = seconds
        return provenance
    }
}

nonisolated struct GeneratedVideoRecord: Identifiable, Sendable, Hashable {
    var favorite = false
    var id: Int64
    var path: String
    var duration: Double
    var timelineJSON: String
    var caption: String
    var generatedAt: String?
    var wizardProvider: String?
    var wizardModel: String?
    var captionProvider: String?
    var captionModel: String?
    var rationale: String?
    var batchID: String?
    /// Deterministic post-render checks. Nil only for videos created before
    /// the quality gate shipped.
    var qualityJSON: String?
    /// The AI critic's review of the rendered reel (score, issues, notes,
    /// regenerate recommendation). Nil when the critique loop was off or the
    /// video predates it.
    var critiqueJSON: String?
    /// The validated plan's clips with the model's per-clip "reason" —
    /// [{clip_index, scene_id, start, end, speed, reason}]. Nil for videos
    /// generated before reasons were kept.
    var planClipsJSON: String?
    /// Graph media id after this locally generated video is published.
    var instagramMediaID: String?
    /// Joined from the matching Instagram media row when insights arrive.
    var instagramStats: IGStats?
    /// How the published reel actually did among the account's reels — the
    /// ReelPerformance quality and the share of reels it beat — recorded
    /// once insights land. The ground truth the critic's forecast is
    /// calibrated against.
    var audienceScore: Double? = nil
    var audiencePercentile: Int? = nil
    /// Cover-frame time (AI-proposed or user-picked) for the Library card's
    /// thumbnail; nil falls back to a near-start frame.
    var coverTime: Double? = nil
    /// The model that ranked the cover frame; nil = picked by hand.
    var coverProvider: String? = nil
    var coverModel: String? = nil
    /// Project that owns this output. Nil is possible only for a project
    /// whose database row was deleted while its file was kept.
    var projectID: Int64? = nil

    var driveFileID: String? = nil
    var driveLink: String? = nil
    var driveOffloaded: Bool = false
    var driveShared: Bool = false
    var settingsJSON: String? = nil
    var modelsJSON: String? = nil

    var selectionTakeID: Int64? = nil
    /// Moments the pipeline was unsure about ([ReviewFlag] JSON); nil for
    /// videos rendered before review flags or with nothing to review.
    var reviewFlagsJSON: String? = nil
    /// Shared by the renders of one hook comparison (the original and its
    /// alternative openings); nil for every other video.
    var variantGroupID: String? = nil
    /// The opening this render tried ("Original", or the AI's label).
    var hookLabel: String? = nil
    /// The full WizardPlan JSON this render used; nil for renders before
    /// highlight history and for Builder renders.
    var planJSON: String? = nil
    /// The language this version speaks: a dub code, or the original's
    /// spoken language. Nil for renders of a run without a dub.
    var language: String? = nil
    /// Shared by the language versions of one reel (original first); nil
    /// for every render of a run without a dub.
    var languageGroupID: String? = nil

    var url: URL { URL(fileURLWithPath: path) }
    var filename: String { url.lastPathComponent }

    var reviewFlags: [ReviewFlag] { ReviewFlagBuilder.decode(reviewFlagsJSON) }

    var planProvenance: AIProvenance? {
        AIProvenance(provider: wizardProvider, model: wizardModel, task: "wizard",
                     sqliteDate: generatedAt)
    }

    var captionProvenance: AIProvenance? {
        guard !caption.isEmpty else { return nil }
        return AIProvenance(provider: captionProvider, model: captionModel, task: "captions",
                            sqliteDate: generatedAt)
    }

    var critiqueProvenance: AIProvenance? {
        guard let critique else { return nil }
        return AIProvenance(provider: critique.provider, model: critique.model, task: "critique",
                            sqliteDate: generatedAt)
    }

    var coverProvenance: AIProvenance? {
        guard coverTime != nil else { return nil }
        return AIProvenance(provider: coverProvider, model: coverModel, task: "cover")
    }

    /// clip index → the model's stated reason for picking that clip.
    var planClipReasons: [Int: String] {
        Self.clipReasons(fromPlanClipsJSON: planClipsJSON)
    }

    static func clipReasons(fromPlanClipsJSON json: String?) -> [Int: String] {
        guard let data = json?.data(using: .utf8),
              let clips = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [:] }
        var reasons: [Int: String] = [:]
        for clip in clips {
            if let index = (clip["clip_index"] as? NSNumber)?.intValue,
               let reason = clip["reason"] as? String, !reason.isEmpty {
                reasons[index] = reason
            }
        }
        return reasons
    }

    var qualityReport: ReelQualityReport? {
        guard let qualityJSON, let data = qualityJSON.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ReelQualityReport.self, from: data)
    }

    var critique: ReelCritique? {
        guard let critiqueJSON, let data = critiqueJSON.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ReelCritique.self, from: data)
    }

    var performanceScore: Double? {
        instagramStats.map(ReelPerformance.score)
    }
}

/// A published Wizard reel with enough Graph insights to become a training
/// signal. It privileges saves and shares relative to reach over raw views.
nonisolated struct GeneratedPerformanceRecord: Sendable, Hashable {
    var filename: String
    var duration: Double
    var rationale: String?
    var stats: IGStats
}

nonisolated struct WizardResearchRecord: Sendable {
    var id: Int64
    var topic: String
    var resultJSON: String
    var researchedAt: Date?
    var provider: String?
    var model: String?

    var provenance: AIProvenance? {
        AIProvenance(provider: provider, model: model, task: "research", at: researchedAt)
    }
}

nonisolated struct FeedbackRecord: Identifiable, Sendable, Hashable {
    var id: Int64
    var generatedVideoID: Int64
    var feedback: String
    var createdAt: String?
    var videoPath: String?
    var videoDuration: Double?
}

/// Structured review of one generated video: whole-video verdict plus
/// per-dimension thumbs ("hook"/"pacing"/"music"/"scenes" → 1 or -1).
nonisolated struct GenerationReview: Sendable, Hashable {
    var generatedVideoID: Int64
    var verdict: Int              // 1 liked, -1 disliked, 0 unset
    var dimensions: [String: Int]
    var note: String
    var createdAt: String?

    static let dimensionKeys = ["hook", "pacing", "music", "scenes"]
}

nonisolated struct ClipReview: Sendable, Hashable {
    var clipIndex: Int
    var sceneID: Int64?
    var verdict: Int              // 1 or -1
    var reasons: [String]

    static let negativeReasons = ["wrong scene", "too long", "too short",
                                  "bad transition", "text overlay off", "wrong position"]
}

/// A review joined with its video's name and plan rationale — what the
/// wizard prompt and the lessons distiller consume.
nonisolated struct ReviewSummary: Sendable {
    var review: GenerationReview
    var clips: [ClipReview]
    var videoFilename: String
    var rationale: String?
    var videoDeleted: Bool
    /// clip index → the planner's stated reason for that pick, so feedback
    /// can be correlated with the model's intent.
    var clipReasons: [Int: String] = [:]
}

/// A generated reel the user approved (thumbs-up review), with its plan
/// shape — the wizard's positive exemplars ("replicate the shape, not the
/// scenes").
nonisolated struct WinningRecipeRecord: Sendable {
    var filename: String
    var duration: Double
    var rationale: String?
    var planClipsJSON: String?
    var stats: IGStats?
}

/// One A/B choice between two variations of the same wizard run.
nonisolated struct PreferenceRecord: Identifiable, Sendable, Hashable {
    var id: Int64
    var chosenRationale: String
    var rejectedRationale: String
    var createdAt: String?
    /// Hook labels when the pick was between hook variants of one timeline.
    var chosenLabel: String? = nil
    var rejectedLabel: String? = nil
}

/// A distilled style rule the wizard applies to every future generation.
/// Pinned lessons are user-authored hard constraints; unpinned ones are
/// machine-distilled and replaced by the next distillation pass.
nonisolated struct WizardLesson: Identifiable, Sendable, Hashable {
    var learnedID: String = ""
    var updatedAt: String? = nil
    var id: Int64
    var text: String
    var pinned: Bool
    var evidence: String
    /// The model that distilled it; nil = user-written.
    var provider: String? = nil
    var model: String? = nil
    var createdAt: String? = nil

    var provenance: AIProvenance? {
        AIProvenance(provider: provider, model: model, task: "distill", sqliteDate: createdAt)
    }
}

/// Variations from one wizard run, presented side by side for an A/B pick.
nonisolated struct ComparisonBatch: Identifiable, Sendable, Hashable {
    var id: String                // the shared batch_id
    var videos: [GeneratedVideoRecord]
}

/// One clip of a generated video's timeline resolved for the review panel:
/// which source footage played at that position.
nonisolated struct ReviewableClip: Identifiable, Sendable, Hashable {
    var index: Int
    var sceneID: Int64?
    var videoFile: String
    var start: Double
    var end: Double
    /// Playback speed (0.5 = slow-motion replay); screen time stretches.
    var speed: Double = 1
    /// Where the clip starts in the reel, when the timeline says (Builder
    /// documents); flat wizard timelines play their clips back to back.
    var timelineStart: Double? = nil

    var id: Int { index }
    var duration: Double { (end - start) / speed }
    var url: URL { URL(fileURLWithPath: videoFile) }
}

extension GeneratedVideoRecord {
    /// Clips from either stored timeline format: the wizard's flat array
    /// ([{"type": "clip", ...}]) or the Builder's TimelineDocument object.
    var reviewableClips: [ReviewableClip] { reviewableClips(scenes: [:]) }

    /// Scene-backed clips stored whole carry only their scene id; `scenes`
    /// supplies their file and range.
    func reviewableClips(scenes: [Int64: SceneRecord]) -> [ReviewableClip] {
        guard let data = timelineJSON.data(using: .utf8) else { return [] }
        if let flat = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return flat.filter { $0["type"] as? String == "clip" }.enumerated().map { index, clip in
                ReviewableClip(index: index,
                               sceneID: (clip["id"] as? NSNumber)?.int64Value,
                               videoFile: clip["video_file"] as? String ?? "",
                               start: (clip["start"] as? NSNumber)?.doubleValue ?? 0,
                               end: (clip["end"] as? NSNumber)?.doubleValue ?? 0)
            }
        }
        guard let document = try? JSONDecoder().decode(TimelineDocument.self, from: data) else { return [] }
        return document.videoTrack.sorted { $0.startTime < $1.startTime }.enumerated().map { index, clip in
            let scene = clip.sceneID.flatMap { scenes[$0] }
            let start = clip.sourceStart ?? scene?.startTime ?? 0
            let span = clip.sourceSpan > 0 ? clip.sourceSpan : (scene.map { $0.endTime - $0.startTime } ?? 0)
            return ReviewableClip(index: index,
                                  sceneID: clip.sceneID,
                                  videoFile: clip.videoFile ?? scene?.videoPath ?? "",
                                  start: start,
                                  end: clip.sourceEnd ?? start + span,
                                  speed: clip.effectiveSpeed,
                                  timelineStart: clip.startTime)
        }
    }
}

/// One transcript segment as produced by a transcription provider (matches
/// the Python cache JSON: {start, end, text, words: [{word, start, end}]}).
nonisolated struct TranscriptSegment: Codable, Sendable {
    var start: Double
    var end: Double
    var text: String
    var words: [TranscriptWord]?
}

nonisolated struct TranscriptWord: Codable, Sendable, Equatable {
    var word: String
    var start: Double
    var end: Double
    /// Recognizer confidence; absent for legacy, translated and edited
    /// tokens. Exactly 1 means the user marked the word right.
    var confidence: Double? = nil
    /// What Proofread thinks was said instead; cleared when the word is
    /// fixed, marked right or edited.
    var suggestion: TranscriptWordSuggestion? = nil
    /// nil = automatic; none, primary or alternate override this caption page.
    var emphasis: String? = nil
}

nonisolated struct TranscriptWordSuggestion: Codable, Sendable, Equatable {
    var to: String
    var reason: String
}

/// One-hop snapshot of the library tables the main window keeps in memory.
nonisolated struct TranscriptFact: Equatable, Sendable {
    var language: String
    var spokenSeconds: Double
    /// The active set's key: a run made from another set is outdated.
    var transcriptionKey: String = ""
}

nonisolated struct LibrarySnapshot: Sendable {
    var videos: [VideoRecord]
    var scenes: [SceneRecord]
    var historyScenes: [SceneRecord] = []
    var referencedScenes: [SceneRecord] = []
    var sceneReferences: [AnalysisRunReference] = []
    var analysisRuns: [AnalysisRun]
    var people: [PersonRecord]
    var generatedVideos: [GeneratedVideoRecord]
    var feedback: [FeedbackRecord]
    var lessons: [WizardLesson]
    var fightResearch: [FightResearchRecord]
    var analysisPasses: [AnalysisPassRecord] = []
    var fightEvents: [FightEventRecord]
    /// People the people pass found per video (distinct roster entries),
    /// present before any tag analysis has run.
    var videoPeopleCounts: [Int64: Int] = [:]
    /// Rows in each video's active transcript, including transcribe-only videos.
    var transcriptCounts: [Int64: Int] = [:]
    /// Language and spoken seconds of each video's active original transcript.
    var transcriptFacts: [Int64: TranscriptFact] = [:]
    var speakerNamingSummaries: [Int64: SpeakerClusterNaming.Summary] = [:]
    /// Analyses that started and did not finish, by video.
    var analysisCheckpoints: [Int64: AnalysisCheckpoint] = [:]
}
