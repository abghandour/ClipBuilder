import SwiftUI

/// Settings › AI, under a service's key: whether the open profile's team
/// shares one, and the owner's controls for it (docs/Team-Keys-Plan.md).
/// Shows nothing for a profile that is not on a team.
struct TeamKeyRow: View {
    @Environment(AppStore.self) private var store
    let service: SharedKeyService
    /// The key in the field above: what Share sends.
    let key: String

    private enum Work { case share, stop }
    @State private var confirming: Work?
    @State private var result: String?

    private var team: TeamSyncState { store.teamSync }
    private var shared: Bool { team.sharedKeys[service] != nil }
    private var typed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        if team.attached {
            LabeledContent("Team key") {
                HStack(spacing: 8) {
                    Text(shared ? "Shared by your team" : "Not shared").foregroundStyle(.secondary)
                    if team.changingSharedKey { ProgressView().controlSize(.small).accessibilityLabel("Updating the team key") }
                    if team.isTeamOwner {
                        Button(shared ? "Replace…" : "Share with Team…") { confirming = .share }
                            .disabled(typed.isEmpty)
                        if shared { Button("Stop Sharing…") { confirming = .stop } }
                    }
                }
                .lineLimit(1).fixedSize()
                .disabled(team.changingSharedKey)
            }
            .confirmationDialog(confirming == .stop ? "Stop sharing the \(service.label) key?"
                                : "Share this \(service.label) key with the team?",
                                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                                presenting: confirming) { work in
                switch work {
                case .share: Button(shared ? "Replace Key" : "Share Key") { run(.share) }
                case .stop: Button("Stop Sharing", role: .destructive) { run(.stop) }
                }
            } message: { work in
                switch work {
                case .share:
                    Text("Everyone on \(store.activeProfile.profileName)'s team, and anyone who joins later, uses the key in the field above and its credits. It is stored encrypted on the team server.")
                case .stop:
                    Text("Teammates' Macs drop it at their next check and use their own key, if they have one. To cut off a key for good, delete it on the service's website too.")
                }
            }
            FormCaption(result ?? caption)
                .onChange(of: store.profileGeneration) { result = nil }
        }
    }

    private var caption: String {
        if team.removedFromTeam { return "This account is not on \(store.activeProfile.profileName)'s team." }
        if !team.signedIn { return "Sign in under Settings › Team to use the team's key." }
        if shared { return "\(store.activeProfile.profileName) uses the team's key, not the one saved on this Mac." }
        if team.isTeamOwner { return "Share the key above so everyone on \(store.activeProfile.profileName) can use it." }
        return "The team's owner can share a key with everyone on \(store.activeProfile.profileName)."
    }

    private func run(_ work: Work) {
        let key = typed
        let generation = store.profileGeneration
        result = nil
        Task {
            let text: String?
            do {
                switch work {
                case .share: try await team.shareKey(key, service: service); text = nil
                case .stop: try await team.stopSharingKey(service); text = nil
                }
            } catch is CancellationError { text = nil } catch { text = error.logged() }
            if generation == store.profileGeneration { result = text }
        }
    }
}
