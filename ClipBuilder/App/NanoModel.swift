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
    }

    // Steps (docs/Nano-Steps-Plan.md)
    var step: NanoStep = .video
    /// Step 1's search field and All / Ready switch.
    var videoSearch = ""
    var readyOnly = false
    /// The project's videos of other types, counted for step 1's line.
    var otherVideos: [(type: VideoType, count: Int)] = []
    /// The spoken language's review state of each listed video.
    var spokenReview: [Int64: TranscriptReview.State] = [:]
    /// The open video's reel had never been saved when it was read: step 3
    /// fills it with the AI's passages.
    var draftIsNew = false
    /// Why the last Suggest Again found nothing.
    var suggestError: String?
    /// Step 4's still: the clip shown and the time in it.
    var previewClipID: UUID?
    var previewTime: Double?

    // Sources
    var generation = -1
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

    // The reel
    var draft = NanoDraft()
    var draftKey: DraftKey?
    @ObservationIgnored var saveTask: Task<Void, Never>?
    var selectedClipID: UUID?
    /// The words picked or being dragged over, before they are a clip.
    var wordRange: ClosedRange<Double>?
    /// `wordRange` comes from a press on the words, not from its handles.
    @ObservationIgnored var isSpanning = false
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
    /// The finished reel step 4 shows in place of the preview.
    var watchingID: Int64?
    /// A reel that finished while the user was working on something else.
    var readyID: Int64?
    @ObservationIgnored var madeReel = false

    let playback = PodcastHighlightTrimPlayback()
    @ObservationIgnored var loadedVideoPath: String?
    /// Play Clips: the place in the reel that is playing.
    var playingClip: Int?

    var selectedClip: NanoClip? { draft.clips.first { $0.id == selectedClipID } }
    var words: [TranscriptQATrim.Word] { content.transcript.words }
    var limits: ClosedRange<Double> { 0...max(0, video?.duration ?? 0) }

    /// What the transcript marks with its two handles.
    var markedRange: ClosedRange<Double> {
        wordRange ?? trimRange ?? selectedClip?.range ?? anchor...anchor
    }

    func clearSelection() {
        anchor = markedRange.lowerBound
        wordRange = nil
        trimRange = nil
        selectedClipID = nil
        isSpanning = false
    }

    func reset(generation: Int) {
        playback.tearDown()
        loadedVideoPath = nil
        self.generation = generation
        videos = []
        sourcesProjectID = nil
        sourcesError = nil
        isLoadingSources = false
        sourcesLoad &+= 1
        videoID = nil
        content = Content()
        contentVideoID = nil
        contentError = nil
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
        finished = []
        finishedVideoIDs = [:]
        watchingID = nil
        readyID = nil
        playingClip = nil
        step = .video
        videoSearch = ""
        readyOnly = false
        otherVideos = []
        spokenReview = [:]
        draftIsNew = false
        suggestError = nil
        previewClipID = nil
        previewTime = nil
    }
}
