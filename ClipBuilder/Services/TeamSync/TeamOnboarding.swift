import Foundation

/// An invite as it reaches this Mac: from a link, a pasted message, or the
/// list of invites waiting for the signed-in address (docs/Team-Join-Plan.md).
nonisolated struct TeamInvite: Equatable, Sendable {
    var code: UUID
    /// The address the invite was made for, when the link carries it. An
    /// invite works only for that address.
    var email: String?
}

/// Where a team's shared profile goes on this Mac. The Join sheet asks each
/// time (decided 2026-12-18).
nonisolated enum TeamJoinDestination: Equatable, Sendable, Hashable {
    /// Another local profile is already attached to this team profile.
    case switchTo(profileName: String)
    /// A new local profile that downloads the team's (the default).
    case newProfile(name: String)
    /// The open profile: the team's profile document, recipes included,
    /// replaces its own, and its library is shared with the team.
    case mergeInto(profileName: String)
    /// The open profile becomes a new shared profile of the team (a team
    /// with none yet, or a member adding another brand).
    case shareAsNew(profileName: String)
}

/// What a local profile holds, so the merge choice can say what it shares.
nonisolated struct TeamLocalContent: Equatable, Sendable {
    var recipes = 0
    var videos = 0
    var projects = 0
    var people = 0

    var isEmpty: Bool { recipes == 0 && videos == 0 && projects == 0 && people == 0 }

    /// "2 recipes, 1 video", or nil when empty.
    var summary: String? {
        let parts = [(recipes, "recipe"), (videos, "video"), (projects, "project"), (people, "person")]
            .filter { $0.0 > 0 }
            .map { count, noun in "\(count) \(count == 1 ? noun : noun == "person" ? "people" : noun + "s")" }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

nonisolated enum TeamOnboarding {
    /// The page invite emails link to: Gmail and some chat apps drop links
    /// to custom schemes, so the email links here and the page opens the app.
    static let joinPage = URL(string: "https://abghandour.github.io/ClipBuilder/join/")!
    static let schemes: Set<String> = ["clipbuilder", "clipbuilder-beta"]

    // MARK: Links

    /// The join page link for an invite: code and email in the fragment,
    /// which browsers never send to a server.
    static func pageLink(_ invite: TeamInvite) -> URL {
        var components = URLComponents(url: joinPage, resolvingAgainstBaseURL: false)!
        components.percentEncodedFragment = query(invite)
        return components.url!
    }

    /// The link that opens the app directly.
    static func appLink(_ invite: TeamInvite, scheme: String = "clipbuilder") -> URL {
        URL(string: "\(scheme)://join?\(query(invite))")!
    }

    private static func query(_ invite: TeamInvite) -> String {
        var text = "code=\(invite.code.uuidString.lowercased())"
        if let email = invite.email { text += "&email=\(encode(email))" }
        return text
    }

    /// Percent-encodes everything but unreserved characters and "@", so a
    /// "+" in an address survives every query parser.
    static func encode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~@")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// The text an inviter sends by hand when the server could not email it.
    static func message(teamName: String, invite: TeamInvite) -> String {
        let address = invite.email.map { " (\($0))" } ?? ""
        return """
        You're invited to join \(teamName) in Clip Builder\(address).

        Open this link on your Mac: \(pageLink(invite).absoluteString)

        Or, in Clip Builder, choose Join Team and paste this code: \(invite.code.uuidString.lowercased())
        Sign in with the address this invite was sent to. The invite expires in 7 days.
        """
    }

    // MARK: Reading

    /// Reads an invite from a clipbuilder:// or clipbuilder-beta:// link, the
    /// join page's link (code and email in its fragment or query), a bare
    /// code, or a pasted message holding any of those.
    static func invite(from text: String) -> TeamInvite? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil, !trimmed.contains(where: \.isWhitespace) {
            // One link: an invite link or nothing, never a code read out of another link.
            return invite(from: url)
        }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"'"))
        for word in trimmed.components(separatedBy: separators) where word.contains("://") {
            let cleaned = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:()[]"))
            if let url = URL(string: cleaned), let invite = invite(from: url) { return invite }
        }
        return firstUUID(in: trimmed).map { TeamInvite(code: $0, email: nil) }
    }

    static func invite(from url: URL) -> TeamInvite? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if schemes.contains(scheme) {
            guard url.host?.lowercased() == "join" else { return nil }
        } else if scheme == "https" {
            guard url.path.lowercased().contains("join") else { return nil }
        } else {
            return nil
        }
        var items = components?.queryItems ?? []
        if let fragment = components?.percentEncodedFragment,
           let fromFragment = URLComponents(string: "?" + fragment)?.queryItems {
            items += fromFragment
        }
        guard let code = items.first(where: { $0.name == "code" })?.value.flatMap(UUID.init(uuidString:)) else {
            return nil
        }
        let email = items.first(where: { $0.name == "email" })?.value
            .map { TeamSignIn.email($0) }.flatMap { $0.contains("@") ? $0 : nil }
        return TeamInvite(code: code, email: email)
    }

    static func firstUUID(in text: String) -> UUID? {
        let pattern = #/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/#
        return text.firstMatch(of: pattern).flatMap { UUID(uuidString: String($0.output)) }
    }

    // MARK: Destinations

    /// A local profile as the destination rules see it.
    struct LocalProfile: Equatable, Sendable {
        var name: String
        var teamID: UUID?
        var profileID: UUID?
    }

    /// The choices for a team's shared profile, the recommended one first.
    /// - Parameters:
    ///   - remote: the shared profile chosen, or nil when the team has none.
    ///   - remoteName: its brand name, for a new local profile's name.
    static func destinations(teamID: UUID, remote: UUID?, remoteName: String, active: LocalProfile,
                             profiles: [LocalProfile]) -> [TeamJoinDestination] {
        let activeAttached = active.teamID != nil
        guard let remote else {
            // A team with no shared profile yet: the open one can become it,
            // or it is that team's profile still waiting for its first sync.
            if active.teamID == teamID { return [.switchTo(profileName: active.name)] }
            if let local = profiles.first(where: { $0.teamID == teamID }) {
                return [.switchTo(profileName: local.name)] + (activeAttached ? [] : [.shareAsNew(profileName: active.name)])
            }
            return activeAttached ? [] : [.shareAsNew(profileName: active.name)]
        }
        if let local = profiles.first(where: { $0.teamID == teamID && $0.profileID == remote }) {
            // That shared profile is here already; the open one can still be
            // shared as another brand of the team.
            return [.switchTo(profileName: local.name)] + (activeAttached ? [] : [.shareAsNew(profileName: active.name)])
        }
        let fresh = TeamJoinDestination.newProfile(name: uniqueProfileName(remoteName, existing: profiles.map(\.name)))
        if activeAttached { return [fresh] }
        return [fresh, .mergeInto(profileName: active.name), .shareAsNew(profileName: active.name)]
    }

    /// `base`, or `base 2`, `base 3`… when a profile already has the name
    /// (any case). Only characters a profile's file name keeps survive, so
    /// the name is its own file and folder name: no `..`, no leading dot,
    /// and two names never share one file.
    static func uniqueProfileName(_ base: String, existing: [String]) -> String {
        let folded = base.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        let kept = String(folded.map { $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) ? $0 : " " })
        let cleaned = kept.split(separator: " ").joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        // `data` is the folder that holds every profile's database.
        let name = cleaned.isEmpty || cleaned.lowercased() == "data" ? "Team profile" : cleaned
        let taken = Set(existing.map { ProfileStore.sanitize($0).lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        var index = 2
        while taken.contains("\(name) \(index)".lowercased()) { index += 1 }
        return "\(name) \(index)"
    }
}

// MARK: - Server replies

/// `preview_invite` and `redeem_invite_v2`.
nonisolated struct TeamInviteStatus: Decodable, Equatable, Sendable {
    var status: String
    var team_id: UUID?
    var team_name: String?
    var email_hint: String?

    var joined: Bool { status == "joined" || status == "already_member" }

    /// Why an invite cannot be used, in the user's terms; nil when it can.
    var problem: String? {
        let team = team_name.map { " to \($0)" } ?? ""
        return switch status {
        case "valid", "joined", "already_member": nil
        case "expired": "This invite\(team) has expired. Ask a teammate to send a new one."
        case "used": "This invite\(team) was already used. If that was you on another Mac, sign in with the same email."
        case "revoked": "This invite\(team) was cancelled. Ask a teammate to send a new one."
        case "wrong_email": "This invite\(team) is for \(email_hint ?? "another address"). Sign out and sign in with that address."
        case "unconfirmed": "Confirm your email address first: sign in with the code we email you."
        default: "This invite code isn't recognised. Check that you pasted the whole link or code."
        }
    }
}

/// `my_pending_invites`.
nonisolated struct TeamPendingInvite: Decodable, Equatable, Sendable, Identifiable {
    var code: UUID
    var team_id: UUID
    var team_name: String
    var expires_at: String?
    var invited_by: String?
    var id: UUID { code }
}

/// `team_pending_invites`.
nonisolated struct TeamSentInvite: Decodable, Equatable, Sendable, Identifiable {
    var id: UUID
    var email: String
    var code: UUID
    var expires_at: String?
    var email_sent_at: String?
}

/// `create_invite_v2` and the send-team-invite function.
nonisolated struct TeamInviteCreation: Decodable, Equatable, Sendable {
    var status: String
    var id: UUID?
    var code: UUID?
    var email: String?
    var email_sent: Bool?
    var error: String?
}
