import Foundation
import Observation

/// The AI Wizard's Neo tab: the open video, the reel being put together,
/// its look and what was made from it. Its actions are in AppStore+Neo.
@Observable
final class NeoModel {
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
        var moments: [FightMoment] = []
        var doubts: [TranscriptWordRules.Doubt] = []
    }

    // Sources
    var generation = -1
    var videos: [VideoRecord] = []
    var sourcesProjectID: Int64?
    var sourcesError: String?
    var isLoadingSources = false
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
    var draft = NeoDraft()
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
    var settings = NeoSettings()
    var settingsProfile: String?
    /// The look before the last recipe was chosen.
    var settingsBefore: NeoSettings?

    // Making it
    var running: NeoReelRequest?
    var queue: [NeoReelRequest] = []
    var finished: [GeneratedVideoRecord] = []
    /// The finished reel on show in place of the recording.
    var watchingID: Int64?
    /// The middle column shows the still preview, which has nothing to play.
    var showsLook = false
    /// A reel that finished while the user was working on something else.
    var readyID: Int64?
    @ObservationIgnored var madeReel = false

    let playback = PodcastHighlightTrimPlayback()
    @ObservationIgnored var loadedVideoPath: String?
    /// Play Clips: the place in the reel that is playing.
    var playingClip: Int?

    var selectedClip: NeoClip? { draft.clips.first { $0.id == selectedClipID } }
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
        videoID = nil
        content = Content()
        contentVideoID = nil
        contentError = nil
        draft = NeoDraft()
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
        watchingID = nil
        readyID = nil
        playingClip = nil
    }
}
