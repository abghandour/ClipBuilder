import Foundation

/// The open profile's YouTube videos and reports: shown from the last read,
/// read again on Refresh. Erased when the connection ends.
@MainActor @Observable
final class YouTubeLibrary {
    private(set) var cache: YouTubeCache?
    private(set) var isLoading = false
    private(set) var loadingPeriods: Set<String> = []
    private(set) var problem: String?
    private(set) var reportProblem: String?

    /// Google refused the sign-in: the account must look at itself again,
    /// which also erases what is here.
    @ObservationIgnored var onRefused: (String) async -> Void = { _ in }
    @ObservationIgnored private let store: YouTubeCacheStore
    @ObservationIgnored private let client: (String) -> YouTubeClient
    @ObservationIgnored private(set) var profile: String?
    /// Raised by every erase and profile change: an answer that was on its
    /// way must not bring erased data back.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var swept = false
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var reading: [String: Task<Void, Never>] = [:]

    static let staleAfter: TimeInterval = 30 * 60

    init(store: YouTubeCacheStore, client: @escaping (String) -> YouTubeClient) {
        self.store = store
        self.client = client
    }

    /// Shows what is stored for `profile`, then reads again when it is old.
    /// The reading itself outlives the page that asked: another page may be
    /// waiting for the same answer.
    func open(profile: String, channelID: String) async {
        guard !Task.isCancelled else { return }
        if self.profile != profile {
            begin(profile)
            let started = epoch
            opening = Task {
                if !swept {
                    swept = true
                    await store.sweep()
                }
                let saved = await store.load(profile)
                guard started == epoch else { return }
                if let saved, saved.channel.id != channelID {
                    store.erase(profile)
                } else if cache == nil {
                    cache = saved
                }
            }
        }
        await opening?.value
        // Closed, or another profile's by now.
        guard self.profile == profile, !Task.isCancelled else { return }
        if let cache, cache.channel.id != channelID {
            erase(profile: profile)
            self.profile = profile
        }
        if cache.map({ Date().timeIntervalSince($0.fetchedAt) > Self.staleAfter }) ?? true { await refresh() }
    }

    /// The profile is no longer the open one. Its file stays.
    func close() { begin(nil) }

    func refresh() async {
        let asked = epoch
        // The stored reports are carried over, so they must be here first.
        await opening?.value
        guard asked == epoch, let profile else { return }
        if refreshing == nil {
            let started = epoch
            isLoading = true
            refreshing = Task {
                await read(profile, started)
                guard started == epoch else { return }
                isLoading = false
                refreshing = nil
            }
        }
        await refreshing?.value
    }

    private func read(_ profile: String, _ started: Int) async {
        do {
            let (channel, videos) = try await client(profile).library()
            guard started == epoch else { return }
            var fresh = YouTubeCache(channel: channel, videos: videos, fetchedAt: Date())
            if let old = cache, old.channel.id == channel.id { fresh.reports = old.reports }
            cache = fresh
            problem = nil
            await store.save(fresh, profile, ticket: store.ticket())
        } catch {
            guard started == epoch, !(error is CancellationError) else { return }
            problem = error.userMessage
            if error as? YouTubeError == .reconnect { await onRefused(profile) }
        }
    }

    func report(_ period: ReportPeriod) -> YouTubeReport? { cache?.reports[period.id] }

    func loadReport(_ period: ReportPeriod, force: Bool = false) async {
        guard let profile, let cache, !Task.isCancelled else { return }
        if reading[period.id] == nil {
            if !force, let saved = cache.reports[period.id],
               Date().timeIntervalSince(saved.fetchedAt) < Self.staleAfter { return }
            let started = epoch
            loadingPeriods.insert(period.id)
            reading[period.id] = Task {
                await read(period, profile, channelCreated: cache.channel.createdAt, started)
                guard started == epoch else { return }
                loadingPeriods.remove(period.id)
                reading[period.id] = nil
            }
        }
        await reading[period.id]?.value
    }

    private func read(_ period: ReportPeriod, _ profile: String, channelCreated: Date?, _ started: Int) async {
        do {
            let report = try await client(profile).report(period, channelCreated: channelCreated)
            guard started == epoch, var current = cache else { return }
            current.reports[period.id] = report
            cache = current
            reportProblem = nil
            await store.save(current, profile, ticket: store.ticket())
        } catch {
            guard started == epoch, !(error is CancellationError) else { return }
            reportProblem = error.userMessage
            if error as? YouTubeError == .reconnect { await onRefused(profile) }
        }
    }

    func erase(profile name: String) {
        store.erase(name)
        if name == profile { begin(nil) }
    }

    private func begin(_ name: String?) {
        epoch += 1
        profile = name
        cache = nil
        isLoading = false
        loadingPeriods = []
        problem = nil
        reportProblem = nil
        // Left to finish; the epoch keeps their answers out.
        opening = nil
        refreshing = nil
        reading = [:]
    }
}
