import Foundation

/// One approved post waiting for its time, or the record of one that went
/// out. Everything it needs is a snapshot taken when it was scheduled, so
/// later edits or deletions in the library never change it
/// (docs/Scheduled-Posting-Plan.md).
nonisolated struct ScheduledPost: Identifiable, Sendable, Hashable {
    enum Platform: String, Sendable, Hashable, CaseIterable, Identifiable {
        case instagram, youtube

        var id: String { rawValue }
        var name: String { self == .instagram ? "Instagram" : "YouTube" }
        var systemImage: String { self == .instagram ? "camera" : "play.rectangle" }
        /// Takes the video early and makes it public at the set time by
        /// itself, whether or not this Mac is awake.
        var publishesByItself: Bool { self == .youtube }
    }

    enum State: String, Sendable, Hashable {
        /// Waiting for `dueAt`, or for the next try of a failed upload.
        case scheduled
        /// Nothing is public yet: safe to start over.
        case uploading
        /// The publish call was made. Never repeated without the user.
        case publishing
        /// The platform has it and makes it public at `dueAt`.
        case handed
        case posted
        /// Stopped until the user decides; `attention` says why.
        case attention
        /// The user cancelled it and the platform is being told.
        case cancelling
        case cancelled
    }

    enum Attention: String, Sendable, Hashable {
        /// Its time passed by more than `PublishRules.lateWindow`.
        case missed
        case failed
        /// The platform's answer to the publish call never arrived.
        case unclear
        /// The queue was found in another folder or on another Mac.
        case moved
        case stopped
    }

    var id: String
    var platform: Platform
    var accountName: String
    /// The platform's own id: a handle can move to another account.
    var accountID: String
    var profileName: String
    /// Row in the profile's library, for its Published mark.
    var generatedVideoID: Int64?
    var title: String
    var caption: String
    var coverTime: Double?
    var shareToFeed: Bool
    var duration: Double
    var dueAt: Date
    var state: State = .scheduled
    var attention: Attention?
    var message: String?
    var attempts: Int = 0
    var nextAttemptAt: Date?
    /// The user chose to post it even though its time has passed.
    var lateApproved: Bool = false
    var containerID: String?
    var publishStartedAt: Date?
    var mediaID: String?
    var permalink: String?
    var postedAt: Date?
    /// The library row carries the Published mark.
    var recorded: Bool = false
    /// YouTube: the video's title there (`caption` is its description).
    var headline: String = ""
    var madeForKids: Bool = false
    /// Realistic AI-made or altered content, which YouTube labels.
    var altered: Bool = false

    /// Still going to post, or waiting on the user.
    var isOpen: Bool { state != .posted && state != .cancelled }
    var isRunning: Bool { state == .uploading || state == .publishing || state == .cancelling }
    /// Caption, time and Cancel are the user's until the upload starts.
    var isEditable: Bool { state == .scheduled || state == .attention || state == .handed }
    var accountLabel: String { platform == .instagram ? "@\(accountName)" : accountName }
}

nonisolated enum PublishRules {
    /// A post this late goes out on its own; a later one asks first.
    static let lateWindow: TimeInterval = 2 * 3600
    static let maxAttempts = 3
    static let captionLimit = 2200
    static let hashtagLimit = 30
    static let mentionLimit = 20
    static let durations: ClosedRange<Double> = 3...900
    static let sizeLimit: Int64 = 1_073_741_824

    enum Timing: Equatable, Sendable {
        case wait(until: Date)
        case due
        case missed
    }

    static func timing(_ post: ScheduledPost, now: Date) -> Timing {
        let start = post.platform.publishesByItself ? Date.distantPast : post.dueAt
        let ready = max(start, post.nextAttemptAt ?? start)
        if now < ready { return .wait(until: ready) }
        if !post.lateApproved, now.timeIntervalSince(post.dueAt) > lateWindow { return .missed }
        return .due
    }

    /// Wait before the next try, after `attempts` failures.
    static func retryDelay(attempts: Int) -> TimeInterval {
        attempts <= 1 ? 60 : 300
    }

    static func captionProblem(_ caption: String) -> String? {
        if caption.count > captionLimit { return "The caption is over \(captionLimit) characters." }
        if count(of: "#", in: caption) > hashtagLimit { return "Instagram accepts at most \(hashtagLimit) hashtags." }
        if count(of: "@", in: caption) > mentionLimit { return "Instagram accepts at most \(mentionLimit) @ mentions." }
        return nil
    }

    static func youTubeProblem(title: String, description: String) -> String? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return "YouTube needs a title." }
        if title.count > 100 { return "The YouTube title is over 100 characters." }
        if description.utf8.count > 5000 { return "The description is too long for YouTube." }
        if (title + description).contains(where: { $0 == "<" || $0 == ">" }) {
            return "YouTube does not accept < or > in the title or description."
        }
        return nil
    }

    /// The caption's first line without its hashtags, as a first title.
    static func youTubeTitle(from caption: String, fallback: String) -> String {
        let line = caption.split(whereSeparator: \.isNewline).lazy
            .map { $0.split(separator: " ").filter { !$0.hasPrefix("#") }.joined(separator: " ") }
            .first { !$0.isEmpty }
        return String((line ?? fallback).filter { $0 != "<" && $0 != ">" }.prefix(100))
    }

    /// Why this file cannot be posted, before anything is saved.
    static func fileProblem(duration: Double, size: Int64) -> String? {
        if size <= 0 { return "The video file is missing or empty." }
        if size > sizeLimit { return "The video is over 1 GB, the most Instagram accepts." }
        if !durations.contains(duration) { return "Instagram reels must be between 3 seconds and 15 minutes." }
        return nil
    }

    /// A Facebook Login token does not refresh by itself, so one that ends
    /// before the post is due would fail at the worst moment.
    static func tokenProblem(_ connection: InstagramConnection, dueAt: Date) -> String? {
        guard connection.tokenFlavor != InstagramTokenFlavor.instagram.rawValue,
              let expires = connection.tokenExpiresAt, expires <= dueAt else { return nil }
        return "The connection to @\(connection.username) expires before then. Reconnect it in Settings → Instagram."
    }

    /// The next time a "best time" slot comes round (1 = Monday, local time).
    static func nextDate(for slot: AccountBenchmarks.PostingSlot, after now: Date,
                         calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: DateComponents(hour: slot.hour, minute: 0, weekday: slot.weekday % 7 + 1),
                          matchingPolicy: .nextTime)
    }

    private static func count(of marker: Character, in text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).filter { $0.first == marker && $0.count > 1 }.count
    }
}
