import AppKit
import SwiftUI

/// The app's icon on a cloned voice this app made, so it stands apart from
/// clones made on elevenlabs.io.
struct ClipBuilderVoiceMark: View {
    var size: CGFloat = 14

    var body: some View {
        Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage())
            .resizable().interpolation(.high)
            .frame(width: size, height: size)
            .help("Made in Clip Builder")
            .accessibilityLabel("Made in Clip Builder")
    }
}

/// A button that deletes a cloned voice from the ElevenLabs account, after a
/// modal alert says what that means.
struct DeleteClonedVoiceButton: View {
    let store: AppStore
    let choice: VoiceChoice
    @State private var confirming = false

    var body: some View {
        Button { confirming = true } label: {
            if store.isDeletingVoice(choice.id) {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "trash")
            }
        }
        .buttonStyle(.borderlessHover)
        .disabled(store.isDeletingVoice(choice.id))
        .accessibilityLabel("Delete \(choice.title)")
        .help("Delete \(choice.title) from your ElevenLabs account")
        .deleteClonedVoiceAlert(store: store, choice: Binding(get: { confirming ? choice : nil },
                                                               set: { confirming = $0 != nil }))
    }

    static func message(choice: VoiceChoice, team: Bool) -> String {
        var parts = ["This deletes the voice from your ElevenLabs account. It cannot be brought back."]
        if !choice.madeInClipBuilder { parts.append("It was not made in Clip Builder.") }
        parts.append(team ? "Anyone dubbed with it gets another voice next time, for everyone on your team."
                          : "Anyone dubbed with it gets another voice next time.")
        return parts.joined(separator: " ")
    }
}

extension View {
    /// The modal alert before a cloned voice is deleted from ElevenLabs; a
    /// non-nil `choice` shows it. For delete items in menus.
    func deleteClonedVoiceAlert(store: AppStore, choice: Binding<VoiceChoice?>) -> some View {
        alert("Delete \(choice.wrappedValue?.title ?? "this voice")?",
              isPresented: Binding(get: { choice.wrappedValue != nil }, set: { if !$0 { choice.wrappedValue = nil } }),
              presenting: choice.wrappedValue) { voice in
            Button("Delete", role: .destructive) { store.deleteClonedVoice(voice.id, title: voice.title) }
            Button("Cancel", role: .cancel) {}
        } message: { voice in
            Text(DeleteClonedVoiceButton.message(choice: voice, team: store.activeProfile.teamID != nil))
        }
    }
}
