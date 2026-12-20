import Foundation
import Testing
@testable import Clip_Builder

struct TeamSyncTitlebarModeTests {
    @Test func joinUntilAttachedThenSignInThenSync() {
        #expect(TeamSyncTitlebarMode.current(configured: false, attached: false, signedIn: false) == .hidden)
        #expect(TeamSyncTitlebarMode.current(configured: true, attached: false, signedIn: true) == .join)
        #expect(TeamSyncTitlebarMode.current(configured: true, attached: true, signedIn: false) == .signIn)
        #expect(TeamSyncTitlebarMode.current(configured: false, attached: true, signedIn: false) == .signIn)
        #expect(TeamSyncTitlebarMode.current(configured: true, attached: true, signedIn: true) == .sync)
    }

    @Test func hiddenJoinPromptsHideOnlyTheJoinButton() {
        #expect(TeamSyncTitlebarMode.current(configured: true, attached: false, signedIn: false, joinPromptsHidden: true) == .hidden)
        // An attached profile that lost its sign-in still asks to sign in.
        #expect(TeamSyncTitlebarMode.current(configured: true, attached: true, signedIn: false, joinPromptsHidden: true) == .signIn)
    }

    @Test func storedSessionMarkerIsPerServerAndNeverReadsTheKeychain() throws {
        let defaults = try #require(UserDefaults(suiteName: "TeamSyncTitlebarModeTests.\(UUID().uuidString)"))
        #expect(!TeamSyncSession.hasStoredSession(url: "https://a.supabase.co", defaults: defaults))
        defaults.set(true, forKey: TeamSyncSession.markerKey(url: "https://a.supabase.co"))
        #expect(TeamSyncSession.hasStoredSession(url: "https://a.supabase.co", defaults: defaults))
        #expect(!TeamSyncSession.hasStoredSession(url: "https://b.supabase.co", defaults: defaults))
    }
}
