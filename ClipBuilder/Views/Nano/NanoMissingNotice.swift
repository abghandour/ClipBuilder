import SwiftUI

/// A finished reel that came out without its music, captions or titles, with
/// the button that makes it again.
struct NanoMissingNotice: View {
    let text: String
    var language: String?
    /// Nil when this page cannot make it (the app was reopened since).
    var again: (() -> Void)?
    var making = false
    var blocked = false

    var body: some View {
        HStack(spacing: Theme.spaceS) {
            Label(language.map { "\($0): \(text.prefix(1).lowercased() + text.dropFirst())" } ?? text, systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(.orange).lineLimit(2)
            Spacer(minLength: 0)
            if making {
                ProgressView().controlSize(.small)
                Text("Making it again…").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            } else if let again {
                Button("Make Again", action: again)
                    .controlSize(.small).lineLimit(1).fixedSize().disabled(blocked)
                    .help(blocked ? "Another job in this project is running. Try again when it is done."
                          : "Make this version again as a new reel. Voices and lip sync already paid for are reused.")
            }
        }
    }
}
