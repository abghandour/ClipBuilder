import SwiftUI

/// Shown on a platform's pages while its sign-in no longer works.
struct SocialReconnectNotice: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settings.selectedTab") private var settingsTab = "profile"
    let platform: ScheduledPost.Platform
    /// Space around it, only while there is something to say.
    var inset: CGFloat = 0

    private var text: String? {
        switch platform {
        case .instagram:
            let names = store.instagramAccountsToReconnect
            return names.isEmpty ? nil : "Instagram asks you to connect \(names.map { "@\($0)" }.joined(separator: ", ")) again. Nothing new can be posted or fetched until then."
        case .youtube:
            guard case .reconnect(let email) = store.youTube.statuses[store.activeProfile.profileName] else { return nil }
            return "Google asks you to sign in again as \(email). Nothing new can be posted or fetched until then."
        }
    }

    var body: some View {
        if let text {
            HStack(spacing: Theme.spaceM) {
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    // Free to wrap, it is a tall column at the narrowest
                    // width, and that becomes the window's minimum height.
                    .lineLimit(2)
                    .help(text)
                Spacer(minLength: Theme.spaceS)
                Button("Reconnect…") {
                    settingsTab = platform == .instagram ? "instagram" : "publishing"
                    openSettings()
                }
                    .lineLimit(1).fixedSize()
            }
            .padding(Theme.cardPadding)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            .padding([.horizontal, .top], inset)
        }
    }
}
