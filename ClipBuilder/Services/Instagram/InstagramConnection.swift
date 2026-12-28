import Foundation

nonisolated struct InstagramConnection: Codable, Sendable, Identifiable, Equatable {
    var username: String
    var igUserID: String
    var tokenFlavor: String
    var tokenExpiresAt: Date?
    var tokenRefreshedAt: Date?
    /// Instagram refused the token at the last refresh.
    var refusedAt: Date?
    var id: String { igUserID }

    func needsReconnect(now: Date = Date()) -> Bool {
        refusedAt != nil || tokenExpiresAt.map { $0 <= now } ?? false
    }

    enum CodingKeys: String, CodingKey {
        case username
        case igUserID = "ig_user_id"
        case tokenFlavor = "token_flavor"
        case tokenExpiresAt = "token_expires_at"
        case tokenRefreshedAt = "token_refreshed_at"
        case refusedAt = "refused_at"
    }
}
