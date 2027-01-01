import Foundation

nonisolated struct YouTubeChannel: Codable, Equatable, Sendable {
    var id: String
    var title: String
}

nonisolated enum YouTubeError: LocalizedError, Equatable {
    case notConfigured, reconnect, offline, noChannel, otherChannel, unexpected
    /// The Analytics API is off in the Google project, or the sign-in does
    /// not cover it. Posting is not affected.
    case analyticsOff, analyticsNotAllowed
    case api(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "YouTube isn't available in this copy of Clip Builder."
        case .reconnect: "Reconnect YouTube in Settings → Accounts."
        case .offline: "YouTube could not be reached."
        case .noChannel: "This Google account has no YouTube channel. Create one on YouTube, then connect again."
        case .otherChannel: "This profile is now connected to a different YouTube channel."
        case .analyticsOff: "YouTube Analytics is switched off for Clip Builder's Google project. Turn on the YouTube Analytics API in the Google Cloud console, then refresh."
        case .analyticsNotAllowed: "This YouTube sign-in does not cover reports. Posting still works."
        case .unexpected: "YouTube gave an answer Clip Builder does not understand."
        case .api(let message): "YouTube: \(message)"
        }
    }

    static func from(_ error: any Error) -> any Error {
        switch error as? GoogleDriveError {
        case .notConfigured: YouTubeError.notConfigured
        case .reconnect, .keychain: YouTubeError.reconnect
        case .offline, .server: YouTubeError.offline
        case .invalidResponse: YouTubeError.unexpected
        default: error
        }
    }
}

/// The few YouTube Data API calls scheduled posting needs, for one
/// profile's connection. A video is always uploaded private; `update`
/// decides when it is seen.
nonisolated struct YouTubeClient: Sendable {
    struct Details: Sendable, Equatable {
        var title: String
        var description: String
        var madeForKids: Bool
        var altered: Bool
    }

    enum Visibility: Sendable, Equatable {
        case unlisted, isPrivate, isPublic
        case scheduled(Date)
    }

    let auth: GoogleDriveAuth
    let profile: String
    var transport: any DriveTransport = URLSessionDriveTransport()
    var chunkSize = 8 * 1024 * 1024
    var retryPause: Duration = .seconds(3)

    func channel() async throws -> YouTubeChannel {
        let answer = try await call("GET", "channels", query: ["part": "snippet", "mine": "true"])
        guard let item = (answer["items"] as? [[String: Any]])?.first, let id = item["id"] as? String else {
            throw YouTubeError.noChannel
        }
        return YouTubeChannel(id: id, title: (item["snippet"] as? [String: Any])?["title"] as? String ?? id)
    }

    /// Nil when the video no longer exists.
    func visibility(_ id: String) async throws -> Visibility? {
        try await video(id, parts: "status").map { Self.visibility($0["status"] as? [String: Any] ?? [:]) }
    }

    /// With the text and answers it has there, to tell whether an edit arrived.
    /// `altered` is nil when YouTube leaves that answer out, as it may.
    func shown(_ id: String) async throws -> (visibility: Visibility, title: String, description: String,
                                              madeForKids: Bool, altered: Bool?)? {
        guard let video = try await video(id, parts: "snippet,status") else { return nil }
        let snippet = video["snippet"] as? [String: Any] ?? [:], status = video["status"] as? [String: Any] ?? [:]
        return (Self.visibility(status), snippet["title"] as? String ?? "", snippet["description"] as? String ?? "",
                status["selfDeclaredMadeForKids"] as? Bool ?? false, status["containsSyntheticMedia"] as? Bool)
    }

    /// Changes only what is given, and returns the visibility YouTube
    /// confirms, or nil when the video no longer exists. A video that is
    /// already public is never hidden again. Reading the video right after a
    /// change can still show it as it was (seen 2026-12-27), so trust this
    /// answer, and make changes that belong together in one call.
    func update(_ id: String, details: Details? = nil, visibility: Visibility) async throws -> Visibility? {
        // Without new details the text stays out of it: a read that lags
        // would otherwise put an earlier title back.
        let parts = details == nil ? "status" : "snippet,status"
        guard let video = try await video(id, parts: parts) else { return nil }
        if details == nil, (video["status"] as? [String: Any])?["privacyStatus"] as? String == "public" { return .isPublic }
        // YouTube resets every writable field that an update leaves out.
        func writable(_ part: String, _ keys: [String]) -> [String: Any] {
            (video[part] as? [String: Any] ?? [:]).filter { keys.contains($0.key) }
        }
        var snippet = writable("snippet", ["title", "description", "categoryId", "tags", "defaultLanguage",
                                           "defaultAudioLanguage"])
        var status = writable("status", ["privacyStatus", "publishAt", "license", "embeddable", "publicStatsViewable",
                                         "selfDeclaredMadeForKids", "containsSyntheticMedia"])
        if let details {
            snippet["title"] = details.title
            snippet["description"] = details.description
            status["selfDeclaredMadeForKids"] = details.madeForKids
            status["containsSyntheticMedia"] = details.altered
        }
        if status["privacyStatus"] as? String != "public" {
            status["publishAt"] = nil
            switch visibility {
            case .isPublic: status["privacyStatus"] = "public"
            case .unlisted: status["privacyStatus"] = "unlisted"
            case .isPrivate: status["privacyStatus"] = "private"
            case .scheduled(let date):
                status["privacyStatus"] = "private"
                status["publishAt"] = date.ISO8601Format()
            }
        }
        let answer = try await call("PUT", "videos", query: ["part": parts],
                                    body: details == nil ? ["id": id, "status": status]
                                        : ["id": id, "snippet": snippet, "status": status])
        guard let confirmed = answer["status"] as? [String: Any] else { throw YouTubeError.unexpected }
        return Self.visibility(confirmed)
    }

    /// Uploads in pieces and picks up after a dropped connection.
    func upload(_ file: URL, details: Details, progress: @Sendable (Double) -> Void) async throws -> String {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw YouTubeError.api("The video file is missing or empty.") }
        var start = URLRequest(url: Self.url("https://www.googleapis.com/upload/youtube/v3/videos",
                                             ["uploadType": "resumable", "part": "snippet,status"]))
        start.httpMethod = "POST"
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue("\(size)", forHTTPHeaderField: "X-Upload-Content-Length")
        start.setValue("video/mp4", forHTTPHeaderField: "X-Upload-Content-Type")
        start.httpBody = try JSONSerialization.data(withJSONObject: [
            "snippet": ["title": details.title, "description": details.description, "categoryId": "22"],
            "status": ["privacyStatus": "private", "selfDeclaredMadeForKids": details.madeForKids,
                       "containsSyntheticMedia": details.altered],
        ])
        let (_, response) = try await send(start)
        guard let location = response.value(forHTTPHeaderField: "Location"), let session = URL(string: location),
              session.scheme == "https", session.host?.hasSuffix(".googleapis.com") == true else {
            throw YouTubeError.unexpected
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset: Int64 = 0
        var failures = 0
        var asking = false
        while true {
            try Task.checkCancellation()
            var request = URLRequest(url: session)
            request.httpMethod = "PUT"
            if asking {
                request.setValue("bytes */\(size)", forHTTPHeaderField: "Content-Range")
            } else {
                try handle.seek(toOffset: UInt64(offset))
                let data = try handle.read(upToCount: Int(min(Int64(chunkSize), size - offset))) ?? Data()
                guard !data.isEmpty else { throw YouTubeError.unexpected }
                request.httpBody = data
                request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
                request.setValue("bytes \(offset)-\(offset + Int64(data.count) - 1)/\(size)",
                                 forHTTPHeaderField: "Content-Range")
            }
            do {
                let (data, response) = try await send(request, allowing: [308])
                if response.statusCode != 308 {
                    guard let id = try Self.object(data)["id"] as? String else { throw YouTubeError.unexpected }
                    progress(1)
                    return id
                }
                let next = response.value(forHTTPHeaderField: "Range")
                    .flatMap { $0.split(separator: "-").last }.flatMap { Int64($0) }.map { $0 + 1 } ?? 0
                guard next < size else { throw YouTubeError.unexpected }
                if next > offset {
                    failures = 0
                } else if !asking {
                    // Took a piece and kept none of it: not forever.
                    failures += 1
                    guard failures < 5 else { throw YouTubeError.offline }
                    try await Task.sleep(for: retryPause)
                }
                offset = next
                asking = false
                progress(Double(offset) / Double(size))
            } catch YouTubeError.offline where failures < 5 {
                failures += 1
                asking = true
                try await Task.sleep(for: retryPause)
            }
        }
    }

    // MARK: - Requests

    private func video(_ id: String, parts: String) async throws -> [String: Any]? {
        let answer = try await call("GET", "videos", query: ["part": parts, "id": id])
        guard let items = answer["items"] as? [[String: Any]] else { throw YouTubeError.unexpected }
        return items.first
    }

    func call(_ method: String, _ path: String, query: [String: String], body: [String: Any]? = nil,
              base: String = "https://www.googleapis.com/youtube/v3/") async throws -> [String: Any] {
        var request = URLRequest(url: Self.url(base + path, query))
        request.httpMethod = method
        if let body {
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try Self.object(await send(request).0)
    }

    private func send(_ request: URLRequest, allowing: Set<Int> = []) async throws -> (Data, HTTPURLResponse) {
        do {
            var request = request
            request.setValue("Bearer \(try await auth.accessToken(profile: profile))", forHTTPHeaderField: "Authorization")
            let (data, response) = try await transport.send(request)
            let code = response.statusCode
            if (200..<300).contains(code) || allowing.contains(code) { return (data, response) }
            if code == 401 {
                await auth.invalidate(profile: profile)
                throw YouTubeError.reconnect
            }
            if code >= 500 { throw YouTubeError.offline }
            let error = (try? Self.object(data))?["error"] as? [String: Any]
            if code == 403, request.url?.host == "youtubeanalytics.googleapis.com" {
                let reasons = "\(error?["errors"] ?? "") \(error?["details"] ?? "")"
                if reasons.contains("accessNotConfigured") || reasons.contains("SERVICE_DISABLED") { throw YouTubeError.analyticsOff }
                if reasons.contains("insufficientPermissions") || reasons.contains("SCOPE_INSUFFICIENT") { throw YouTubeError.analyticsNotAllowed }
            }
            let message = (error?["message"] as? String ?? "The request was refused (\(code)).")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            throw YouTubeError.api(message)
        } catch {
            throw YouTubeError.from(error)
        }
    }

    static func visibility(_ status: [String: Any]) -> Visibility {
        switch status["privacyStatus"] as? String {
        case "public": return .isPublic
        case "unlisted": return .unlisted
        default:
            guard let text = status["publishAt"] as? String else { return .isPrivate }
            let date = (try? Date(text, strategy: .iso8601))
                ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            return date.map(Visibility.scheduled) ?? .isPrivate
        }
    }

    private static func url(_ base: String, _ query: [String: String]) -> URL {
        var parts = URLComponents(string: base)!
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return parts.url!
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YouTubeError.unexpected
        }
        return object
    }
}

/// YouTube: a private upload right away, then a publishing time that
/// YouTube keeps by itself. `containerID` is the video's id.
nonisolated struct YouTubePublishTarget: PublishTarget {
    let auth: GoogleDriveAuth
    var transport: any DriveTransport = URLSessionDriveTransport()
    var now: @Sendable () -> Date = { Date() }
    /// Setting a publishing time twice changes nothing.
    var publishIsRepeatable: Bool { true }

    private func client(_ post: ScheduledPost) async throws -> YouTubeClient {
        await auth.reloadConfiguration()
        guard let saved = try? await auth.credential(profile: post.profileName) else { throw YouTubeError.reconnect }
        let client = YouTubeClient(auth: auth, profile: post.profileName, transport: transport)
        var channel = saved.channel
        if channel == nil {
            // The sign-in worked but the line dropped before this was read.
            let found = try await client.channel()
            try await auth.setChannel(found, profile: post.profileName)
            channel = found
        }
        guard channel?.id == post.accountID else { throw YouTubeError.otherChannel }
        return client
    }

    private func details(_ post: ScheduledPost) -> YouTubeClient.Details {
        .init(title: post.headline, description: post.caption, madeForKids: post.madeForKids, altered: post.altered)
    }

    static func link(_ id: String) -> String { "https://www.youtube.com/watch?v=\(id)" }

    func prepare(_ post: ScheduledPost, video: URL, log: @escaping @Sendable (String) -> Void) async throws -> String {
        let client = try await client(post)
        if let id = post.containerID {
            if try await client.visibility(id) != nil { return id }
        }
        log("Uploading to YouTube…")
        return try await client.upload(video, details: details(post)) { fraction in
            log("Uploading to YouTube… \(Int(fraction * 100))%")
        }
    }

    func publish(_ post: ScheduledPost, containerID: String,
                 log: @escaping @Sendable (String) -> Void) async throws -> PublishedPost {
        let client = try await client(post)
        let holds = post.dueAt > now().addingTimeInterval(60)
        log(holds ? "Setting the publishing time on YouTube…" : "Publishing on YouTube…")
        let confirmed = try await client.update(containerID, details: details(post),
                                                visibility: holds ? .scheduled(post.dueAt) : .isPublic)
        guard let result = Self.result(containerID, confirmed) else {
            throw YouTubeError.api("The video did not keep its publishing setting.")
        }
        return result
    }

    func find(_ post: ScheduledPost, containerID: String) async throws -> PublishedPost? {
        Self.result(containerID, try await client(post).visibility(containerID))
    }

    /// A video still waiting must carry this post's time and text: after a
    /// refused edit it keeps the earlier ones.
    func confirm(_ post: ScheduledPost, containerID: String) async throws -> PublishedPost? {
        guard let shown = try await client(post).shown(containerID) else { return nil }
        if case .scheduled(let date) = shown.visibility {
            func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
            // Post Now asked for public at once, so still waiting is not a
            // yes. YouTube may leave out the altered answer; a label that
            // cannot be confirmed goes to the user, never silently missing.
            guard abs(date.timeIntervalSince(post.dueAt)) <= 1,
                  !post.lateApproved, date > now(),
                  trimmed(shown.title) == trimmed(post.headline), trimmed(shown.description) == trimmed(post.caption),
                  shown.madeForKids == post.madeForKids, (shown.altered ?? false) == post.altered else { return nil }
        }
        return Self.result(containerID, shown.visibility)
    }

    private static func result(_ id: String, _ visibility: YouTubeClient.Visibility?) -> PublishedPost? {
        switch visibility {
        case .isPublic: PublishedPost(mediaID: id, permalink: link(id))
        case .scheduled(let date): PublishedPost(mediaID: id, permalink: link(id), publishAt: date)
        case .isPrivate, .unlisted, nil: nil
        }
    }

    func withdraw(_ post: ScheduledPost, containerID: String) async throws -> Bool {
        try await client(post).update(containerID, visibility: .isPrivate) != .isPublic
    }
}
