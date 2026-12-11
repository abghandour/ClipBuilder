import SwiftUI

struct VoiceCloneConsentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    /// What cloning again does to the clone there is now; nil for a first one.
    var replaces: String?
    let clone: (_ removeBackgroundNoise: Bool) -> Void
    @State private var permission = false
    @State private var removeNoise = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text(replaces == nil ? "Clone \(name)'s voice" : "Clone \(name)'s voice again").font(.headline)
            Text("Up to two minutes of \(name) speaking alone, from anywhere in their footage, will be sent to ElevenLabs. You can follow progress or stop from the job status row.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let replaces {
                Label(replaces, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Remove background noise", isOn: $removeNoise).toggleStyle(.checkbox)
                FormCaption("Turn on for music, crowd or traffic. On a clean recording it makes the voice worse.")
            }
            Toggle("I have permission from \(name) to clone their voice", isOn: $permission)
                .toggleStyle(.checkbox)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .lineLimit(1).fixedSize()
                Button(replaces == nil ? "Clone" : "Replace Clone") {
                    guard permission else { return }
                    clone(removeNoise)
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!permission).lineLimit(1).fixedSize()
            }
        }
        .padding(Theme.spaceL).frame(width: 440)
    }
}
