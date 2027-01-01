import Foundation
import Observation

/// The AI Wizard's Nano tab: four steps from a video to a reel (Video ›
/// Recipe › Transcript › Preview), the reel being put together and what was
/// made from it. Its actions are in AppStore+Nano.
@Observable
final class NanoModel {
    /// Whose draft `draft` is. Saves go to this, never to what is open now.
    struct DraftKey: Equatable {
        var generation: Int
        var projectID: Int64
        var videoID: Int64
    }

    struct Content: Sendable {
        var rows: [TranscriptRow] = []
        var labels: [Int64: String] = [:]
        var roster: [VideoPersonRecord] = []
        var transcript = TranscriptQATrim.Transcript()
        var questions: [TranscriptQASections.Section] = []
        var doubts: [TranscriptWordRules.Doubt] = []
        /// The words with their times, for whole sentences in the dubs.
        var speech = DubClipExtension.Speech()
        /// Each dub language's words under the transcript's lines.
        var translations: [String: [Int: String]] = [:]
        /// Changes with every reading.
        var stamp = UUID()
    }

    // Steps (docs/Nano-Steps-Plan.md)
    var step: NanoStep = .video { didSet { if step > reached { reached = step } } }
    /// The furthest step opened since the video or the recipe last changed:
    /// the step bar opens any step up to it, so going back to look loses nothing.
    var reached: NanoStep = .video
    /// Step 1's search field.
    var videoSearch = ""
    /// The project's videos of other types, counted for step 1's line.
    var otherVideos: [(type: VideoType, count: Int)] = []
    /// The ones of them on this Mac: step 1 opens them in Express.
    var actionVideos: [VideoRecord] = []
    /// The spoken language's review state of each listed video.
    var spokenReview: [Int64: TranscriptReview.State] = [:]
    /// The open video's reel had never been saved when it was read: step 3
    /// fills it with the AI's passages.
    var draftIsNew = false
    /// The length picked for the open video in place of the recipe's; nil
    /// follows the recipe. Remembered per video (`NanoSettings.rememberLength`).
    var customLength: Double?
    /// What Suggest Passages and the length meter aim for; nil is any length.
    var targetSeconds: Double? { customLength ?? settings.targetSeconds }
    /// The Several Reels list is open.
    var severalShown = false
    /// The open video's topics, which title those reels.
    var severalTopics: [TopicRange] = []
    /// Why the last Suggest Again found nothing.
    var suggestError: String?
    /// Step 4's still: the clip shown and the time in it.
    var previewClipID: UUID?
    var previewTime: Double?

    // Sources
    var generation = -1
    /// Videos whose file is not on this Mac: shown with a Download button.
    var awayVideos: [VideoRecord] = []
    /// Interviews, podcasts, talking heads and untyped videos on this Mac.
    var videos: [VideoRecord] = []
    var sourcesProjectID: Int64?
    var sourcesError: String?
    var isLoadingSources = false
    /// The newest sources read; an older one finishing does not end the loading.
    @ObservationIgnored var sourcesLoad = 0
    var videoID: Int64?
    var video: VideoRecord? { videos.first { $0.id == videoID } }

    // The open video
    var content = Content()
    var contentVideoID: Int64?
    /// Why the open video could not be read.
    var contentError: String?
    var isLoadingContent = false
    /// Bumped to read the transcript again after a word or speaker changed.
    var contentRevision = 0
    /// The newest load of the content; earlier ones still running are void.
    @ObservationIgnored var contentLoad = 0

    /// After a failed read. The page's own task does it, so it stops like
    /// any other load when the video or its words change.
    func readContentAgain() {
        contentError = nil
        contentRevision += 1
    }

    // The reel
    var draft = NanoDraft()
    var draftKey: DraftKey?
    @ObservationIgnored var saveTask: Task<Void, Never>?
    var selectedClipID: UUID?
    /// The words picked or being dragged over, before they are a clip.
    var wordRange: ClosedRange<Double>?
    /// `wordRange` comes from a press on the words, not from its handles.
    var isSpanning = false
    /// The selected clip's ends while a handle is dragged.
    var trimRange: ClosedRange<Double>?
    /// Where the transcript opens when nothing is selected.
    var anchor = 0.0
    /// Bumped to scroll the transcript to the selection.
    var jump = 0

    // The look
    var settings = NanoSettings()
    var settingsProfile: String?
    /// The look before the last recipe was chosen.
    var settingsBefore: NanoSettings?

    // Making it
    var running: NanoReelRequest?
    var queue: [NanoReelRequest] = []
    var finished: [GeneratedVideoRecord] = []
    /// The video each finished reel was made from, by reel id.
    var finishedVideoIDs: [Int64: Int64] = [:]
    /// What each finished reel was made from, by reel id: Try Again makes it once more.
    var finishedRequests: [Int64: NanoReelRequest] = [:]
    /// The finished reel step 4 shows in place of the preview.
    var watchingID: Int64?
    /// A reel that finished while the user was working on something else.
    var readyID: Int64?
    @ObservationIgnored var madeReel = false
    /// Which versions are made as the reel is now, and what that was read for.
    var made: (key: AppStore.NanoMadeKey, found: NanoMadeReels.Found)?
    /// Changes when a finished reel's fingerprint is saved.
    var madeRevision = 0
    /// Starts the reels in `queue` that are not held, one by one.
    @ObservationIgnored var queueTask: Task<Void, Never>?

    let playback = PodcastHighlightTrimPlayback()
    @ObservationIgnored var loadedVideoPath: String?

    /// Words selected in the reel's own transcript (reel clock): what
    /// Add B-roll covers. `reelSpanning` while the drag is under way.
    var reelRange: ClosedRange<Double>?
    /// A passage removal or move waiting for the user to accept losing
    /// the B-roll on it.
    var passageChange: NanoPassageChange?
    var reelSpanning = false
    /// The B-roll sheet on screen, if any.
    var brollSheet: NanoBRollSheetRequest?
    /// Step 4's Play: the rough cut asked for, the reel it was made from and
    /// whether it is on screen in place of the still.
    var roughCut: NanoRoughCut?
    var roughCutShown = false
    /// The B-roll whose words were clicked: the strip offers Edit,
    /// Change Scene and Remove.
    var selectedBRollID: UUID?
    /// Title slots the AI is writing now (0 is the title; -1 every slot).
    var writingTitle: Set<Int> = []
    var titleProblem: String?
    /// The mood or prompt Suggest Passages used last; its plain press reuses it.
    var passageDirection = NanoAIDirection.strongest
    /// What the AI found before for the open video, by mood, read from this
    /// transcription (`NanoPickRules`).
    var savedPicks: [NanoSavedPicks] = []
    @ObservationIgnored var transcriptID: String?
    /// Passages each mood has put in the reel since the video was opened:
    /// Suggest Again moves on to the others.
    @ObservationIgnored var shownPassages: [NanoMood: [ClosedRange<Double>]] = [:]
    /// The same for the title's write buttons.
    var titleDirection = NanoAIDirection.strongest
    /// Remembered dub translations of title words (`DubOverlayTranslation`'s
    /// file), keyed as it keys them; the Title section shows and edits them.
    var titleTranslations: [String: String] = [:]
    /// Languages the user switched off in step 4, for the open project's
    /// reels by video (saved in neo_reels.skipped_languages): "native" for
    /// the original, else the dub code, lowercased (NanoLanguagePick).
    var skippedLanguages: [Int64: Set<String>] = [:]
    /// Dub languages added to the recipe's, by video (NanoReelLanguages.added).
    var addedLanguages: [Int64: [String]] = [:]
    /// Lip sync switched for one reel's dubs, by video (NanoReelLanguages.lipSync).
    var lipSyncChoices: [Int64: [String: Bool]] = [:]
    /// Room sound switched for one reel's dubs, by video (NanoReelLanguages.roomSound).
    var roomSoundChoices: [Int64: Bool] = [:]
    /// How one reel's dubs are said, by video (NanoReelLanguages.delivery).
    var deliveryChoices: [Int64: DubDeliveryChoice] = [:]
    /// One reel's own speed, 1 for normal, by video (NanoReelLanguages.speed).
    var speedChoices: [Int64: Double] = [:]
    /// Versions already made that the user ticked to make once more.
    var makeAgain: Set<LanguageTarget> = []
    /// The language open in steps 3 and 4: a dub's code, or nil for the original.
    var language: String?
    /// What the AI said about passages, by `NanoPassageCheck.key`.
    var passageNotes: [String: NanoPassageCheck.Note] = [:]
    /// Why a language's last check failed, by `languageKey`.
    var checkProblems: [String: String] = [:]
    /// Why a dub says the transcript's translation: the AI's failed. By `languageKey`.
    var translateProblems: [String: String] = [:]
    /// Translate Again waiting for a yes: some lines were paid for.
    var translateAgain: NanoTranslateAgain?
    /// The passages being checked now, by `languageKey`.
    var checkingPassages: [String: Set<UUID>] = [:]
    /// Those of them whose words are still being translated.
    var translatingPassages: [String: Set<UUID>] = [:]
    /// Dub words the user changed, as `DubLineEdits` keeps them.
    var lineEdits: DubLineEdits.Stored = [:]
    /// Each dub's lines and voices as step 4 shows them, by its code.
    var voices: [String: (key: AppStore.NanoVoicesKey, listing: NanoVoices.Listing)] = [:]
    /// Changes when a voice was made or replaced.
    var voicesRevision = 0
    /// What the voices of a dub are made from.
    struct VoicesRun {
        var document: TimelineDocument
        var settings: DubSettings
        var words: [DubWord]
    }
    /// The running voices job of each dub, and what it has to go over once
    /// more because words changed meanwhile, by job.
    var voicesTokens: [String: UUID] = [:]
    var voicesAgain: [UUID: VoicesRun] = [:]
    /// The line of `voices` picked in step 4.
    var selectedLineID: String?
    /// The words open for editing on a passage's card, or a line of step 4.
    var wordsDraft: NanoWordsDraft?
    /// How often each title translation was changed here, by its key.
    @ObservationIgnored var titleEdits: [String: Int] = [:]
    /// Why Shorten or Lengthen to Fit failed, by language and passage (`shortenKey`).
    var shortenProblems: [String: String] = [:]
    nonisolated static func shortenKey(_ passage: UUID, language: String) -> String { "\(language.lowercased())|\(passage)" }
    @ObservationIgnored private var readings: [String: (key: ReadingKey, value: NanoLanguageReading)] = [:]

    private struct ReadingKey: Equatable {
        /// In full: es-MX and es-ES share their passages, not their words.
        var language: String?
        var clips: [NanoClip]
        var edits: [UUID: NanoPassageEdit]?
        var stamp: UUID
        var lineEdits: DubLineEdits.Stored
    }

    static func languageKey(_ language: String?) -> String {
        NanoLanguagePick.key(language.map { .dub($0) } ?? .native)
    }

    /// A language's passages, worked out again only when something they
    /// come from changed.
    func reading(_ language: String?) -> NanoLanguageReading {
        let code = Self.languageKey(language)
        let key = ReadingKey(language: language, clips: draft.clips, edits: language == nil ? nil : draft.edits[code], stamp: content.stamp,
                             lineEdits: language == nil ? [:] : lineEdits)
        if let known = readings[code], known.key == key { return known.value }
        let speech = content.speech
        let passages = language == nil
            ? draft.clips.map { NanoLanguagePassage(clip: $0, original: $0, state: .same) }
            : NanoLanguageCuts.passages(draft.clips, edits: key.edits, speech: speech)
        let meaning = NanoPassageCheck.meaningLanguage
        // The AI's own words are kept as edits too: only the user's may differ from the original.
        let typed = key.lineEdits.filter { $0.value.isTyped }
        let value = NanoLanguageReading(entries: passages.map { passage in
            let range = passage.clip.range
            let text = words.filter { TranscriptQATrim.contains($0, in: range) }.map(\.text).joined(separator: " ")
            let cut = NanoLanguageCuts.cutSentence(range, speech: speech)
            return .init(passage: passage, words: text,
                         key: NanoPassageCheck.key(range, language: language, meaning: meaning, original: text, rows: content.rows,
                                                   edits: key.lineEdits),
                         cutsStart: cut.start, cutsEnd: cut.end,
                         edited: language.map { !DubLineEdits.words(in: range, language: $0, rows: content.rows, edits: typed).isEmpty } ?? false)
        })
        readings[code] = (key, value)
        return value
    }

    /// The passages of the open language.
    var shownClips: [NanoClip] { language == nil ? draft.clips : reading(language).clips }

    /// Dub languages whose title is being translated now.
    var translatingTitle: Set<String> = []
    /// Of those, the ones whose title changed meanwhile: translated again after.
    @ObservationIgnored var retranslateTitle: Set<String> = []
    /// Playing reel words that span passages: the task stepping through them.
    @ObservationIgnored var reelPlayTask: Task<Void, Never>? { didSet { playsParts = reelPlayTask != nil } }
    /// Several parts are being played one after another, the gaps between them included.
    private(set) var playsParts = false
    @ObservationIgnored var reelPlayID = UUID()
    /// Typed title translations not yet written (debounced), with the file
    /// of the profile they were typed in.
    @ObservationIgnored var pendingTitleTranslations: (file: URL, entries: [DubOverlayTranslation.Entry])?
    @ObservationIgnored var titleSaveTask: Task<Void, Never>?

    /// Saves the dub words being typed, in the profile they were typed in.
    /// The error when that failed; they then stay open.
    @discardableResult
    func flushWords() -> (any Error)? {
        guard let draft = wordsDraft else { return nil }
        do {
            if !draft.changes.isEmpty { lineEdits = try DubLineEdits.save(draft.changes, file: draft.file) }
            wordsDraft = nil
            return nil
        } catch {
            ErrorLog.record("Dub words: could not save \(draft.changes.count)", error.localizedDescription)
            return error
        }
    }

    /// Writes typed translations now: before a render or a translation
    /// reads the file, and before another profile's state replaces this one.
    /// The error when the write failed; the words then stay pending.
    @discardableResult
    func flushTitleTranslations(recordError: Bool = true) -> (any Error)? {
        titleSaveTask?.cancel()
        titleSaveTask = nil
        guard let pending = pendingTitleTranslations else { return nil }
        do {
            try DubOverlayTranslation.rememberAll(pending.entries, file: pending.file)
            pendingTitleTranslations = nil
            return nil
        } catch {
            if recordError { ErrorLog.record("Title translations: could not save \(pending.entries.count)", error.localizedDescription) }
            return error
        }
    }
    /// The project's footage for B-roll: names in the reel column, the
    /// sheet's tabs. Loaded on the Transcript step.
    var brollLibrary = NanoBRollLibrary()
    var brollLibraryProjectID: Int64?

    var selectedClip: NanoClip? { shownClips.first { $0.id == selectedClipID } }
    var words: [TranscriptQATrim.Word] { content.transcript.words }
    var limits: ClosedRange<Double> { 0...max(0, video?.duration ?? 0) }

    /// What the transcript marks with its two handles.
    var markedRange: ClosedRange<Double> {
        wordRange ?? trimRange ?? selectedClip?.range ?? anchor...anchor
    }

    func forgetPicks() {
        savedPicks = []
        transcriptID = nil
        shownPassages = [:]
    }

    func clearSelection() {
        anchor = markedRange.lowerBound
        wordRange = nil
        trimRange = nil
        selectedClipID = nil
        selectedBRollID = nil
        isSpanning = false
        reelRange = nil
        reelSpanning = false
    }

    func reset(generation: Int) {
        flushTitleTranslations()
        flushWords()
        titleEdits = [:]
        // Another profile's words never stay pending into this one.
        pendingTitleTranslations = nil
        reelPlayTask?.cancel()
        reelPlayTask = nil
        selectedBRollID = nil
        passageChange = nil
        writingTitle = []
        titleProblem = nil
        translatingTitle = []
        retranslateTitle = []
        titleTranslations = [:]
        skippedLanguages = [:]
        addedLanguages = [:]
        lipSyncChoices = [:]
        roomSoundChoices = [:]
        deliveryChoices = [:]
        speedChoices = [:]
        makeAgain = []
        language = nil
        passageNotes = [:]
        checkProblems = [:]
        translateProblems = [:]
        translateAgain = nil
        checkingPassages = [:]
        translatingPassages = [:]
        lineEdits = [:]
        voices = [:]
        voicesTokens = [:]
        voicesAgain = [:]
        selectedLineID = nil
        wordsDraft = nil
        shortenProblems = [:]
        readings = [:]
        roughCut = nil
        roughCutShown = false
        brollLibrary = NanoBRollLibrary()
        brollLibraryProjectID = nil
        brollSheet = nil
        reelRange = nil
        reelSpanning = false
        playback.tearDown()
        loadedVideoPath = nil
        self.generation = generation
        videos = []
        awayVideos = []
        severalShown = false
        severalTopics = []
        sourcesProjectID = nil
        sourcesError = nil
        isLoadingSources = false
        sourcesLoad &+= 1
        videoID = nil
        content = Content()
        contentVideoID = nil
        contentError = nil
        isLoadingContent = false
        contentLoad &+= 1
        forgetPicks()
        draft = NanoDraft()
        draftKey = nil
        selectedClipID = nil
        wordRange = nil
        trimRange = nil
        anchor = 0
        settingsProfile = nil
        settingsBefore = nil
        running = nil
        queue = []
        queueTask?.cancel()
        queueTask = nil
        finished = []
        finishedVideoIDs = [:]
        finishedRequests = [:]
        made = nil
        watchingID = nil
        readyID = nil
        step = .video
        reached = .video
        videoSearch = ""
        otherVideos = []
        actionVideos = []
        spokenReview = [:]
        draftIsNew = false
        customLength = nil
        suggestError = nil
        previewClipID = nil
        previewTime = nil
    }
}

/// What the B-roll window opens for: a new B-roll over words of the reel
/// (reel clock), or a B-roll to adjust or put other footage on.
nonisolated struct NanoBRollSheetRequest: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case add(ClosedRange<Double>)
        case edit(UUID)
        case changeScene(UUID)
    }
    var id = UUID()
    var kind: Kind
}

/// Remove or move a passage that carries B-roll: asked first, since the
/// B-roll goes with it.
nonisolated struct NanoPassageChange: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case remove, move(Int) }
    var id = UUID()
    var clipID: UUID
    var kind: Kind
    var number: Int
    var brolls: [Int]
}

/// A rough cut of the reel being edited (step 4's Play), and what it was
/// made from: an edit since makes it stale.
struct NanoRoughCut: Equatable {
    struct Key: Equatable {
        var projectID: Int64
        var videoID: Int64
        var clips: [NanoClip]
        /// Without the title's words: a rough cut does not show them, so
        /// typing a title keeps it.
        var settings: NanoSettings
    }
    var key: Key
    var jobID: UUID
}
