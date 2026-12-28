import Foundation

/// The sidebar's Social group and which Instagram accounts this profile uses
/// (docs/Social-Menu-Plan.md).
extension AppStore {
    /// What is known right now, which may be before everything has loaded.
    var socialMenuNow: SocialMenu {
        let youTubeConnected = switch youTube.statuses[activeProfile.profileName] {
        case .connected, .reconnect: true
        case .notConfigured, .disconnected, nil: false
        }
        return SocialMenu(instagramFollowed: !igAccounts.isEmpty, instagramConnected: !instagramPublishAccounts.isEmpty,
                          youTubeConnected: youTubeConnected, waiting: Set(publishing.open.map(\.platform)))
    }

    /// The profile's accounts, its YouTube sign-in and the queue were read.
    var isSocialMenuReady: Bool {
        igAccountsGeneration == profileGeneration && youTube.statuses[activeProfile.profileName] != nil
            && (publishing.isLoaded || publishing.problem != nil)
    }

    /// Until everything is read the menu keeps what it showed, so rows do
    /// not blink on a profile switch and no page is left too early.
    func updateSocialMenu() {
        let now = socialMenuNow, ready = isSocialMenuReady
        if ready || settledSocialGeneration == nil, socialMenu != now { socialMenu = now }
        guard ready else { return }
        let opening = settledSocialGeneration != profileGeneration
        settledSocialGeneration = profileGeneration
        // Cancelling the last post must not pull its Schedule away.
        if opening || !selectedSection.isSchedule { settleSocialSection() }
    }

    /// Leaves a page whose platform is no longer listed. Also after a
    /// project brings back the page it was closed on.
    func settleSocialSection() {
        guard settledSocialGeneration == profileGeneration else { return }
        let settled = socialMenu.settled(selectedSection)
        if settled != selectedSection { selectedSection = settled }
    }

    func openSchedule(_ platform: ScheduledPost.Platform) { requestedSection = .schedule(platform) }

    // MARK: - Instagram accounts of this profile

    /// Accounts switched off for this profile stay stored but unseen.
    func shownInstagramAccounts(_ accounts: [IGAccountRecord]) -> [IGAccountRecord] {
        let hidden = Set(activeProfile.hiddenInstagramAccounts ?? [])
        return hidden.isEmpty ? accounts : accounts.filter { !hidden.contains($0.username.lowercased()) }
    }

    func usesInstagramAccount(_ username: String) -> Bool {
        igAccounts.contains { $0.username.caseInsensitiveCompare(username) == .orderedSame }
    }

    func setUsesInstagramAccount(_ username: String, _ uses: Bool) {
        if uses {
            addInstagramAccount(handle: username)
            return
        }
        let name = username.lowercased()
        activeProfile.hiddenInstagramAccounts = (activeProfile.hiddenInstagramAccounts ?? []).filter { $0 != name } + [name]
        saveActiveProfile()
        let selected = igSelectedAccountID
        igAccounts = shownInstagramAccounts(igAccounts)
        if !igAccounts.contains(where: { $0.id == selected }) { selectInstagramAccount(igAccounts.first?.id) }
        Task { await reloadIGBenchmarks() }
    }

    func showInstagramAccountAgain(_ username: String) {
        guard let hidden = activeProfile.hiddenInstagramAccounts, hidden.contains(username.lowercased()) else { return }
        activeProfile.hiddenInstagramAccounts = hidden.filter { $0 != username.lowercased() }
        saveActiveProfile()
    }

    /// Connected accounts of this profile whose token no longer works.
    var instagramAccountsToReconnect: [String] {
        instagramPublishAccounts.compactMap { settings.instagram.connection(for: $0.username) }
            .filter { $0.needsReconnect() }.map(\.username)
    }

    func noteInstagramAccess(_ username: String, refused: Bool, now: Date = Date()) {
        guard let index = settings.instagram.connections.firstIndex(where: {
            $0.username.caseInsensitiveCompare(username) == .orderedSame
        }), (settings.instagram.connections[index].refusedAt != nil) != refused else { return }
        settings.instagram.connections[index].refusedAt = refused ? now : nil
        saveSettings()
    }
}
