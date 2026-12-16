import SwiftUI

extension View {
    /// Fills an overlay's example words from the video by itself; words the
    /// user typed are left alone. Nil key: no overlay with words to fill.
    func fillsOverlayWords(_ key: OverlayWords.Key?, texts: [String], apply: @escaping ([String]) -> Void) -> some View {
        modifier(OverlayWordsFill(key: key, texts: texts, apply: apply))
    }
}

private struct OverlayWordsFill: ViewModifier {
    @Environment(AppStore.self) private var store
    let key: OverlayWords.Key?
    let texts: [String]
    let apply: ([String]) -> Void

    private struct Trigger: Equatable {
        var key: OverlayWords.Key?
        var texts: [String]
        var revision: Int
        var videos: Int
    }

    func body(content: Content) -> some View {
        content.task(id: Trigger(key: key, texts: texts, revision: store.overlayWords.revision, videos: store.videosVersion)) {
            guard let key else { return }
            switch OverlayWords.step(texts: texts, key: key, entries: OverlayWords.entries(profile: key.profile)) {
            case .none: break
            case .use(let words): apply(words)
            case .infer:
                guard !store.overlayWords.failed.contains(key) else { return }
                // Remembered words come back through `revision`.
                Task { await store.fillOverlayWords(key) }
            }
        }
    }
}

/// Under an overlay's word fields: writes them from the video again.
struct OverlayWordsButton: View {
    @Environment(AppStore.self) private var store
    let key: OverlayWords.Key
    let apply: ([String]) -> Void

    var body: some View {
        HStack(spacing: Theme.spaceS) {
            if store.overlayWords.running.contains(key) {
                ProgressView().controlSize(.small)
                Text("Reading the video…").foregroundStyle(.secondary).lineLimit(1).fixedSize()
            } else {
                Button("Fill from Video", systemImage: "sparkles") {
                    Task { if let words = await store.fillOverlayWords(key) { apply(words) } }
                }
                .controlSize(.small).lineLimit(1).fixedSize()
                .disabled(key.videoIDs.isEmpty)
                .help("Write these from the video: in an interview, the guest's name. Fill with AI… can also pick the template, timing and position.")
                if store.overlayWords.failed.contains(key) {
                    Text("The video does not say what goes here.")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }
}
