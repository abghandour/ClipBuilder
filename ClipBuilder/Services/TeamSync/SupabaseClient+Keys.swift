import Foundation

/// The team's shared service keys and removing a member
/// (docs/Team-Keys-Plan.md, migration 20261224120000).
extension SupabaseClient {
    struct ServiceKeyStatus: Decodable, Equatable, Sendable {
        struct Key: Decodable, Equatable, Sendable {
            let service: String
            let revision: UUID
        }
        /// False when the signed-in account is not on the team.
        let member: Bool
        var role: String?
        let keys: [Key]

        /// Services this app knows; a newer server may name others.
        nonisolated var revisions: [SharedKeyService: UUID] {
            Dictionary(keys.compactMap { key in SharedKeyService(rawValue: key.service).map { ($0, key.revision) } },
                       uniquingKeysWith: { $1 })
        }
    }

    private func scopeBody(_ scope: ServiceKeyScope) -> SyncMapping.WireRow {
        ["team_id": .string(scope.teamID.uuidString.lowercased()),
         "profile_id": .string(scope.profileID.uuidString.lowercased())]
    }

    /// Which keys are shared, never the keys. Nil on a server without them.
    func serviceKeyStatus(scope: ServiceKeyScope) async throws -> ServiceKeyStatus? {
        do {
            let data = try await request(path: "rest/v1/rpc/team_service_key_status", method: "POST",
                                         body: scopeBody(scope), quiet: [404])
            return try JSONDecoder().decode(ServiceKeyStatus.self, from: data)
        } catch SyncError.http(404) { return nil }
    }

    /// Nil when it stopped being shared since the status was read.
    func serviceKey(_ service: SharedKeyService, scope: ServiceKeyScope) async throws -> SharedKeyStore.Stored? {
        var body = scopeBody(scope)
        body["service"] = .string(service.rawValue)
        let data = try await request(path: "rest/v1/rpc/team_service_key", method: "POST", body: body)
        return try JSONDecoder().decode(SharedKeyStore.Stored?.self, from: data)
    }

    /// The owner shares or replaces a key.
    func setServiceKey(_ key: String, service: SharedKeyService, scope: ServiceKeyScope) async throws -> SharedKeyStore.Stored {
        var body = scopeBody(scope)
        body["service"] = .string(service.rawValue)
        body["secret"] = .string(key)
        do {
            let data = try await request(path: "rest/v1/rpc/set_team_service_key", method: "POST", body: body, quiet: [404])
            return .init(key: key, revision: try JSONDecoder().decode(UUID.self, from: data))
        } catch SyncError.http(400) {
            throw SyncError.invite("The key wasn't shared. Check that it is a whole \(service.label) key, that you own the team, and that this profile has synced once.")
        } catch SyncError.http(404) {
            throw SyncError.invite("The team server can't share keys yet.")
        }
    }

    func deleteServiceKey(_ service: SharedKeyService, scope: ServiceKeyScope) async throws {
        var body = scopeBody(scope)
        body["service"] = .string(service.rawValue)
        _ = try await request(path: "rest/v1/rpc/delete_team_service_key", method: "POST", body: body)
    }

    func removeMember(teamID: UUID, userID: UUID) async throws {
        do {
            _ = try await request(path: "rest/v1/rpc/remove_team_member", method: "POST", body: [
                "team_id": .string(teamID.uuidString.lowercased()), "user_id": .string(userID.uuidString.lowercased())
            ], quiet: [404])
        } catch SyncError.http(400) {
            throw SyncError.invite("Only the team owner can remove someone, and the owner can't be removed.")
        } catch SyncError.http(404) {
            throw SyncError.invite("The team server can't remove members yet.")
        }
    }
}
