import Foundation
import Testing
@testable import Clip_Builder

struct TeamOnboardingTests {
    private let code = UUID(uuidString: "3955A5D8-E9AA-4E1C-93A7-B79CDA51DC35")!

    @Test("Invite links round-trip through the page, the app schemes and a pasted message")
    func linksRoundTrip() throws {
        let invite = TeamInvite(code: code, email: "ana+team@example.com")
        let page = TeamOnboarding.pageLink(invite)
        #expect(page.absoluteString.hasPrefix("https://abghandour.github.io/ClipBuilder/join/#code=3955a5d8"))
        #expect(page.absoluteString.contains("ana%2Bteam@example.com"))
        #expect(TeamOnboarding.invite(from: page) == invite)
        #expect(TeamOnboarding.invite(from: TeamOnboarding.appLink(invite)) == invite)
        #expect(TeamOnboarding.invite(from: TeamOnboarding.appLink(invite, scheme: "clipbuilder-beta")) == invite)
        let message = TeamOnboarding.message(teamName: "Peace Grappler", invite: invite)
        #expect(TeamOnboarding.invite(from: message) == invite)
    }

    @Test("A bare code, a query link and an uppercase email are read; other links are not")
    func reading() {
        #expect(TeamOnboarding.invite(from: "  \(code.uuidString)\n") == TeamInvite(code: code, email: nil))
        let query = "https://abghandour.github.io/ClipBuilder/join/?code=\(code.uuidString)&email=Ana@Example.COM"
        #expect(TeamOnboarding.invite(from: query) == TeamInvite(code: code, email: "ana@example.com"))
        #expect(TeamOnboarding.invite(from: "clipbuilder://open?code=\(code.uuidString)") == nil)
        #expect(TeamOnboarding.invite(from: "mailto:someone@example.com") == nil)
        #expect(TeamOnboarding.invite(from: "not a code") == nil)
        // An email without "@" is dropped, the code kept.
        #expect(TeamOnboarding.invite(from: "clipbuilder://join?code=\(code.uuidString)&email=nobody") == TeamInvite(code: code, email: nil))
    }

    @Test("Destinations offer a new profile first, merge and share for an unattached profile")
    func destinations() {
        let team = UUID(), remote = UUID()
        let active = TeamOnboarding.LocalProfile(name: "Default")
        let options = TeamOnboarding.destinations(teamID: team, remote: remote, remoteName: "Peace Grappler",
                                                  active: active, profiles: [active])
        #expect(options == [.newProfile(name: "Peace Grappler"), .mergeInto(profileName: "Default"),
                            .shareAsNew(profileName: "Default")])
        // Already attached elsewhere: only a new profile.
        let attached = TeamOnboarding.LocalProfile(name: "Other", teamID: UUID(), profileID: UUID())
        #expect(TeamOnboarding.destinations(teamID: team, remote: remote, remoteName: "Peace Grappler",
                                            active: attached, profiles: [attached, active])
                == [.newProfile(name: "Peace Grappler")])
        // This Mac already has it: switch.
        let local = TeamOnboarding.LocalProfile(name: "PG", teamID: team, profileID: remote)
        #expect(TeamOnboarding.destinations(teamID: team, remote: remote, remoteName: "Peace Grappler",
                                            active: active, profiles: [active, local])
                == [.switchTo(profileName: "PG"), .shareAsNew(profileName: "Default")])
        // A team without a shared profile: the open one can become it.
        #expect(TeamOnboarding.destinations(teamID: team, remote: nil, remoteName: "X", active: active, profiles: [active])
                == [.shareAsNew(profileName: "Default")])
        #expect(TeamOnboarding.destinations(teamID: team, remote: nil, remoteName: "X", active: attached, profiles: []).isEmpty)
        // On this team but its first sync never uploaded the profile: open it to finish.
        let waiting = TeamOnboarding.LocalProfile(name: "PG", teamID: team, profileID: UUID())
        #expect(TeamOnboarding.destinations(teamID: team, remote: nil, remoteName: "X", active: waiting, profiles: [waiting])
                == [.switchTo(profileName: "PG")])
    }

    @Test("A new profile name never collides and drops path characters")
    func uniqueNames() {
        #expect(TeamOnboarding.uniqueProfileName("Peace Grappler", existing: ["Default"]) == "Peace Grappler")
        #expect(TeamOnboarding.uniqueProfileName("Peace Grappler", existing: ["peace grappler", "Peace Grappler 2"]) == "Peace Grappler 3")
        #expect(TeamOnboarding.uniqueProfileName("A/B:C", existing: []) == "A B C")
        #expect(TeamOnboarding.uniqueProfileName("  ", existing: []) == "Team profile")
        #expect(TeamOnboarding.uniqueProfileName("..", existing: []) == "Team profile")
        #expect(TeamOnboarding.uniqueProfileName(".hidden", existing: []) == "hidden")
        #expect(TeamOnboarding.uniqueProfileName("Data", existing: []) == "Team profile")
        // The local "A's" is stored as A_s.json, which "A_s" would reuse.
        #expect(TeamOnboarding.uniqueProfileName("A_s", existing: ["A's"]) == "A_s 2")
        #expect(TeamOnboarding.uniqueProfileName("Café ⚡", existing: []) == "Cafe")
    }

    @Test("Invite problems read in the user's terms")
    func problems() {
        #expect(TeamInviteStatus(status: "valid").problem == nil)
        #expect(TeamInviteStatus(status: "already_member").joined)
        #expect(TeamInviteStatus(status: "wrong_email", team_name: "PG", email_hint: "m•••@x.com").problem?
            .contains("is for m•••@x.com") == true)
        #expect(TeamInviteStatus(status: "used").problem?.contains("already used") == true)
        #expect(TeamInviteStatus(status: "bogus").problem?.contains("isn't recognised") == true)
        #expect(TeamLocalContent(recipes: 2, videos: 1).summary == "2 recipes, 1 video")
        #expect(TeamLocalContent(people: 3).summary == "3 people")
        #expect(TeamLocalContent().summary == nil)
    }

    @Test("Recipe counts read an array or its JSON text")
    func recipeCounts() {
        #expect(TeamSyncState.recipeCount(.array([.null, .null])) == 2)
        #expect(TeamSyncState.recipeCount(.string("[{\"id\":\"a\"}]")) == 1)
        #expect(TeamSyncState.recipeCount(nil) == 0)
    }

    @Test("Invite calls fall back on an older server and read the reasons on a new one")
    func inviteCalls() async throws {
        let team = UUID()
        let old = SupabaseClient(baseURL: URL(string: "https://sync.invalid")!, apiKey: "k", accessToken: "t") { request in
            let path = request.url!.path
            let status = path.hasSuffix("_v2") || path.contains("preview") || path.contains("functions") ? 404 : 200
            let body: Data = path.hasSuffix("redeem_invite") || path.hasSuffix("create_invite")
                ? Data("\"\(team.uuidString)\"".utf8) : Data("{}".utf8)
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        #expect(try await old.previewInvite(code: code) == nil)
        #expect(try await old.redeemInviteV2(code: code) == TeamInviteStatus(status: "joined", team_id: team))
        #expect(try await old.sendInviteEmail(teamID: team, email: "a@b.c") == nil)
        #expect(try await old.createInviteV2(teamID: team, email: "a@b.c").code == team)

        let new = SupabaseClient(baseURL: URL(string: "https://sync.invalid")!, apiKey: "k", accessToken: "t") { request in
            let json = #"{"status":"wrong_email","team_id":"\#(team.uuidString)","team_name":"PG","email_hint":"m•••@x.com"}"#
            return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let result = try await new.redeemInviteV2(code: code)
        #expect(result.status == "wrong_email")
        #expect(!result.joined)
    }

    @Test("Too many requests reads as a wait, not an HTTP code")
    func rateLimit() async {
        let client = SupabaseClient(baseURL: URL(string: "https://sync.invalid")!, apiKey: "k") { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: SyncError.rateLimited) { try await client.sendEmailCode(to: "a@b.c") }
    }
}
