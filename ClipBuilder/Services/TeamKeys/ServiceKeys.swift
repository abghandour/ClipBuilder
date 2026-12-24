import Foundation
import Security
import Synchronization

/// A paid service whose key a team can share (docs/Team-Keys-Plan.md). The
/// raw value is the server's name for it.
nonisolated enum SharedKeyService: String, CaseIterable, Codable, Sendable {
    case elevenLabs = "elevenlabs"
    case syncLabs = "synclabs"

    var label: String {
        switch self {
        case .elevenLabs: "ElevenLabs"
        case .syncLabs: "Sync Labs"
        }
    }
}

/// The team profile a shared key belongs to.
nonisolated struct ServiceKeyScope: Hashable, Sendable {
    let teamID: UUID
    let profileID: UUID

    init(teamID: UUID, profileID: UUID) {
        self.teamID = teamID
        self.profileID = profileID
    }

    /// Nil for a profile that is not on a team.
    init?(_ profile: BrandProfile) {
        guard let team = profile.teamID, let id = profile.profileID else { return nil }
        self.init(teamID: team, profileID: id)
    }
}

/// This Mac's copy of a team's shared keys, one keychain item per team
/// profile and service, so they work offline. The key is never written to
/// the profile file, the database or a log.
nonisolated struct SharedKeyStore: Sendable {
    /// The key with the server revision it came with.
    struct Stored: Codable, Equatable, Sendable {
        let key: String
        let revision: UUID
    }

    var api: KeychainAPI = .system

    private func item(_ service: SharedKeyService, _ scope: ServiceKeyScope) -> AppKeychain.Item {
        AppKeychain.Item(service: "com.clipbuilder.team-keys",
                         account: [scope.teamID.uuidString, scope.profileID.uuidString].joined(separator: "/").lowercased()
                            + "/" + service.rawValue, api: api)
    }

    func read(_ service: SharedKeyService, scope: ServiceKeyScope) throws(AppKeychain.Failure) -> Stored? {
        guard let data = try item(service, scope).read() else { return nil }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data) else {
            throw AppKeychain.Failure(status: errSecDecode)
        }
        return stored
    }

    /// `nil` removes it.
    func write(_ stored: Stored?, service: SharedKeyService, scope: ServiceKeyScope) throws {
        try item(service, scope).write(try stored.map { try JSONEncoder().encode($0) })
    }

    /// Every service is tried even when one fails; the first failure is thrown.
    func removeAll(scope: ServiceKeyScope) throws {
        var failure: Error?
        for service in SharedKeyService.allCases {
            do { try write(nil, service: service, scope: scope) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }
}

/// The key a paid service runs on: the open team profile's shared key, else
/// this Mac's own. Everything that calls ElevenLabs or Sync Labs reads it
/// here; `ElevenLabsKeychain` and `SyncLabsKeychain` hold the Mac's own key.
nonisolated enum ServiceKeys {
    /// A background job's profile, fixed when the job starts.
    struct Pin: Sendable { let scope: ServiceKeyScope? }

    @TaskLocal static var pin: Pin?
    private static let active = Mutex<ServiceKeyScope?>(nil)

    /// The profile keys are read for: the job's own, else the open one.
    static var scope: ServiceKeyScope? {
        if let pin { return pin.scope }
        return active.withLock { $0 }
    }

    /// - Returns: whether the scope changed.
    @discardableResult
    static func activate(_ scope: ServiceKeyScope?) -> Bool {
        active.withLock { current in
            defer { current = scope }
            return current != scope
        }
    }

    static func elevenLabs(api: KeychainAPI = .system) throws -> String? {
        do { if let key = try shared(.elevenLabs, api: api) { return key } }
        catch let failure as AppKeychain.Failure { throw ElevenLabsKeychain.StoreError(status: failure.status) }
        return try ElevenLabsKeychain(api: api).read()
    }

    static func syncLabs(api: KeychainAPI = .system) throws -> String? {
        do { if let key = try shared(.syncLabs, api: api) { return key } }
        catch let failure as AppKeychain.Failure { throw SyncLabsKeychain.StoreError(status: failure.status) }
        return try SyncLabsKeychain(api: api).read()
    }

    /// A shared key that cannot be read is an error, never a silent switch
    /// to the Mac's own key: that would bill another account.
    private static func shared(_ service: SharedKeyService, api: KeychainAPI) throws -> String? {
        guard let scope else { return nil }
        let key = try SharedKeyStore(api: api).read(service, scope: scope)?.key
        return key?.isEmpty == false ? key : nil
    }
}

/// One check of the server's shared keys against this Mac's copies.
nonisolated enum SharedKeyRefresh {
    enum Outcome: Equatable, Sendable {
        /// The server predates shared keys: nothing changed.
        case unsupported
        /// The signed-in account is not on the team: nothing changed here,
        /// the caller removes the copies.
        case notMember
        /// `writes`: what this Mac's copies need; a nil value is a removal.
        case member(role: String?, writes: [Write])
    }

    struct Write: Equatable, Sendable {
        let service: SharedKeyService
        let stored: SharedKeyStore.Stored?
    }

    /// The copies on this Mac by revision. A locked keychain is an error, not
    /// "none". A copy that can't be decoded gets a revision no server has, so
    /// the next check replaces or removes it.
    static func held(scope: ServiceKeyScope, store: SharedKeyStore = .init()) throws(AppKeychain.Failure) -> [SharedKeyService: UUID] {
        var result: [SharedKeyService: UUID] = [:]
        for service in SharedKeyService.allCases {
            do { result[service] = try store.read(service, scope: scope)?.revision } catch {
                guard error.status == errSecDecode else { throw error }
                result[service] = UUID()
            }
        }
        return result
    }

    /// Asks the server and fetches what changed, writing nothing: every key
    /// is here before the first is saved, and the caller can still drop the
    /// answer when something else happened meanwhile.
    @concurrent
    static func run(client: SupabaseClient, scope: ServiceKeyScope, held: [SharedKeyService: UUID]) async throws -> Outcome {
        guard let status = try await client.serviceKeyStatus(scope: scope) else { return .unsupported }
        guard status.member else { return .notMember }
        var writes: [Write] = []
        for change in SharedKeyChange.changes(server: status.revisions, stored: held) {
            switch change {
            case .fetch(let service): writes.append(.init(service: service, stored: try await client.serviceKey(service, scope: scope)))
            case .remove(let service): writes.append(.init(service: service, stored: nil))
            }
        }
        return .member(role: status.role, writes: writes)
    }
}

/// What a check of the server's shared keys means for this Mac's copies.
nonisolated enum SharedKeyChange: Equatable, Sendable {
    case fetch(SharedKeyService)
    case remove(SharedKeyService)

    static func changes(server: [SharedKeyService: UUID], stored: [SharedKeyService: UUID]) -> [SharedKeyChange] {
        SharedKeyService.allCases.compactMap { service in
            switch (server[service], stored[service]) {
            case (nil, nil): nil
            case (nil, _?): .remove(service)
            case (let remote?, let local): remote == local ? nil : .fetch(service)
            }
        }
    }
}
