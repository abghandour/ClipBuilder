import Foundation

/// Each profile's YouTube connection: a Google sign-in of its own, apart
/// from Drive's (docs/Scheduled-Posting-Plan.md).
@MainActor @Observable
final class YouTubeAccount {
    enum Status: Equatable {
        case notConfigured, disconnected
        case connected(YouTubeChannel, email: String)
        case reconnect(email: String)
    }

    private(set) var statuses: [String: Status] = [:]
    private(set) var connecting: Set<String> = []
    private(set) var problem: String?

    /// The profile's connection ended: what was read through it must go.
    @ObservationIgnored var onEnd: (String) -> Void = { _ in }
    @ObservationIgnored let auth: GoogleDriveAuth
    @ObservationIgnored private var signIns: [String: GoogleDriveSignIn] = [:]

    init(auth: GoogleDriveAuth = GoogleDriveAuth(
        credentials: DriveCredentialStores.store(service: "com.clipbuilder.youtube"), grant: .youTube)) {
        self.auth = auth
    }

    func channel(profile: String) -> YouTubeChannel? {
        if case .connected(let channel, _) = statuses[profile] { channel } else { nil }
    }

    func refresh(profile: String) async {
        await auth.reloadConfiguration()
        let saved = try? await auth.credential(profile: profile)
        statuses[profile] = switch await auth.state(profile: profile) {
        case .notConfigured: .notConfigured
        case .disconnected: .disconnected
        case .reconnect(let email): .reconnect(email: email)
        case .connected(let email): saved?.channel.map { .connected($0, email: email) } ?? .reconnect(email: email)
        }
        if channel(profile: profile) == nil { onEnd(profile) }
    }

    /// After a change that can touch every profile, such as another Google app.
    func refreshKnown(including profile: String) async {
        for name in Set(statuses.keys).union([profile]) { await refresh(profile: name) }
    }

    /// The profile is gone: a new one with its name must not inherit this.
    func forget(profile: String) async {
        cancelConnect(profile: profile)
        try? await auth.disconnect(profile: profile)
        statuses[profile] = nil
        onEnd(profile)
    }

    func connect(profile: String) {
        guard !connecting.contains(profile) else { return }
        connecting.insert(profile)
        problem = nil
        let signIn = GoogleDriveSignIn()
        signIns[profile] = signIn
        Task {
            defer {
                connecting.remove(profile)
                signIns[profile] = nil
            }
            do {
                await auth.reloadConfiguration()
                try await signIn.connect(auth: auth, profile: profile)
                let channel = try await YouTubeClient(auth: auth, profile: profile).channel()
                try await auth.setChannel(channel, profile: profile)
            } catch {
                problem = YouTubeError.from(error).userMessage
                // No channel, no connection: a next try may use another account.
                if error as? YouTubeError == .noChannel { try? await auth.disconnect(profile: profile) }
            }
            await refresh(profile: profile)
        }
    }

    func cancelConnect(profile: String) { signIns[profile]?.cancel() }

    func disconnect(profile: String) {
        problem = nil
        Task {
            do { try await auth.disconnect(profile: profile) } catch { problem = YouTubeError.from(error).userMessage }
            await refresh(profile: profile)
        }
    }
}
