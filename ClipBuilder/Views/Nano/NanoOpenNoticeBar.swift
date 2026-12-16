import SwiftUI

/// The one line Express or Full shows after loading Nano's reel, about what
/// it could not take (docs/Nano-Open-In-Plan.md), with a Dismiss.
struct NanoOpenNoticeBar: View {
    @Environment(AppStore.self) private var store
    let target: NanoOpenIn.Target

    var body: some View {
        if let notice = store.nanoOpenNotice, notice.target == target {
            HStack(spacing: Theme.spaceS) {
                Label(notice.text, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.orange)
                    .lineLimit(2).truncationMode(.tail)
                    .help(notice.text)
                Spacer(minLength: 0)
                Button("Dismiss") { store.nanoOpenNotice = nil }
                    .buttonStyle(.borderlessHover).controlSize(.small)
                    .lineLimit(1).fixedSize()
                    .help("Hide this note")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
