import Foundation

extension SupabaseClient {
    func createTeam(name: String) async throws -> UUID {
        try await uuidRPC("create_team", body: ["name": .string(name)])
    }

    func createInvite(teamID: UUID, email: String) async throws -> UUID {
        try await uuidRPC("create_invite", body: ["team_id": .string(teamID.uuidString), "email": .string(email)])
    }

    func redeemInvite(code: UUID) async throws -> UUID {
        try await uuidRPC("redeem_invite", body: ["code": .string(code.uuidString)])
    }

    /// The invite's state, callable signed out. Nil on a server without
    /// the function (before the 2026-12-19 migration).
    func previewInvite(code: UUID) async throws -> TeamInviteStatus? {
        do {
            let data = try await request(path: "rest/v1/rpc/preview_invite", method: "POST",
                                         body: ["code": .string(code.uuidString)], quiet: [404])
            return try JSONDecoder().decode(TeamInviteStatus.self, from: data)
        } catch SyncError.http(404) { return nil }
    }

    /// Redeems an invite with the reason when it cannot; an older server
    /// falls back to `redeem_invite`, whose failures have no reason.
    func redeemInviteV2(code: UUID) async throws -> TeamInviteStatus {
        do {
            let data = try await request(path: "rest/v1/rpc/redeem_invite_v2", method: "POST",
                                         body: ["code": .string(code.uuidString)], quiet: [404])
            return try JSONDecoder().decode(TeamInviteStatus.self, from: data)
        } catch SyncError.http(404) {
            do {
                let team = try await redeemInvite(code: code)
                return TeamInviteStatus(status: "joined", team_id: team)
            } catch SyncError.http(400) {
                throw SyncError.invite("This invite didn't work: it may have expired or been used, or it is for another email address.")
            }
        }
    }

    /// Invites waiting for the signed-in user's address; none on an older server.
    func myPendingInvites() async throws -> [TeamPendingInvite] {
        do {
            let data = try await request(path: "rest/v1/rpc/my_pending_invites", method: "POST", body: [:], quiet: [404])
            return try JSONDecoder().decode([TeamPendingInvite].self, from: data)
        } catch SyncError.http(404) { return [] }
    }

    func teamPendingInvites(teamID: UUID) async throws -> [TeamSentInvite] {
        do {
            let data = try await request(path: "rest/v1/rpc/team_pending_invites", method: "POST",
                                         body: ["team_id": .string(teamID.uuidString)], quiet: [404])
            return try JSONDecoder().decode([TeamSentInvite].self, from: data)
        } catch SyncError.http(404) { return [] }
    }

    func createInviteV2(teamID: UUID, email: String) async throws -> TeamInviteCreation {
        do {
            let data = try await request(path: "rest/v1/rpc/create_invite_v2", method: "POST",
                                         body: ["team_id": .string(teamID.uuidString), "email": .string(email)], quiet: [404])
            return try JSONDecoder().decode(TeamInviteCreation.self, from: data)
        } catch SyncError.http(404) {
            let code = try await createInvite(teamID: teamID, email: email)
            return TeamInviteCreation(status: "created", code: code, email: email)
        }
    }

    func revokeInvite(id: UUID) async throws {
        _ = try await request(path: "rest/v1/rpc/revoke_invite", method: "POST", body: ["id": .string(id.uuidString)])
    }

    /// The send-team-invite Edge Function: creates the invite and emails the
    /// link. Nil when the function is not deployed, so the caller creates
    /// the invite itself and the user sends it.
    func sendInviteEmail(teamID: UUID, email: String) async throws -> TeamInviteCreation? {
        do {
            let data = try await request(path: "functions/v1/send-team-invite", method: "POST",
                                         body: ["team_id": .string(teamID.uuidString), "email": .string(email)],
                                         quiet: [404])
            return try JSONDecoder().decode(TeamInviteCreation.self, from: data)
        } catch SyncError.http(404) { return nil }
    }

    private func uuidRPC(_ name: String, body: SyncMapping.WireRow) async throws -> UUID {
        let data = try await request(path: "rest/v1/rpc/\(name)", method: "POST", body: body)
        return try JSONDecoder().decode(UUID.self, from: data)
    }

    func teams() async throws -> [TeamSyncTeam] {
        let data = try await request(path: "rest/v1/teams", query: [.init(name: "select", value: "id,name")])
        return try JSONDecoder().decode([TeamSyncTeam].self, from: data)
    }

    func profiles(teamID: UUID) async throws -> [SyncMapping.WireRow] {
        let data = try await request(path: "rest/v1/profile_documents", query: [
            .init(name: "team_id", value: "eq.\(teamID.uuidString)"), .init(name: "deleted_at", value: "is.null"),
            .init(name: "select", value: "profile_id,document_json")
        ])
        return try JSONDecoder().decode([SyncMapping.WireRow].self, from: data)
    }

    func members(teamID: UUID) async throws -> [TeamSyncMember] {
        let data = try await request(path: "rest/v1/rpc/team_members_with_email", method: "POST",
                                     body: ["team_id": .string(teamID.uuidString)])
        return try JSONDecoder().decode([TeamSyncMember].self, from: data)
    }
}

nonisolated struct TeamSyncTeam: Decodable, Sendable, Identifiable {
    let id: UUID
    let name: String
}

nonisolated struct TeamSyncMember: Decodable, Sendable, Identifiable {
    let user_id: UUID
    let email: String
    let role: String
    var id: UUID { user_id }
}

nonisolated struct TeamSyncProfile: Sendable, Identifiable, Equatable {
    let id: UUID
    let name: String
    /// Recipes in its shared document, so a choice reads "Peace Grappler · 12 recipes".
    var recipeCount = 0
}
