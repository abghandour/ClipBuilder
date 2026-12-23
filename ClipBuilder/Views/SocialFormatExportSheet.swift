import SwiftUI
import UniformTypeIdentifiers

/// Every way a finished reel leaves the app besides publishing: other
/// shapes, its subtitles, and stills. What is ticked goes to one folder in
/// one background run.
struct SocialFormatExportSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let video: GeneratedVideoRecord

    @State private var shapes: Set<SocialExportPlan.Shape> = Set(SocialExportPlan.Shape.allCases)
    @State private var subtitles: Set<ReelSubtitles.Format> = []
    @State private var stills = false

    private var count: Int { shapes.count + subtitles.count + (stills ? 1 : 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export Other Formats").font(.headline)
            Text(video.filename).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            GroupBox("Video") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(SocialExportPlan.Shape.allCases) { shape in
                        Toggle(shape.label, isOn: membership(shape, in: $shapes))
                    }
                    Text("The finished picture is scaled and cropped to fill each shape.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("Subtitles") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("SRT, for YouTube, Facebook and editors", isOn: membership(.srt, in: $subtitles))
                    Toggle("WebVTT, for websites", isOn: membership(.vtt, in: $subtitles))
                    Text("What is said in this reel, timed to its cuts, in the words the transcript has now.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("Carousel") {
                Toggle("5 stills, square", isOn: $stills)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss.callAsFunction)
                    .keyboardShortcut(.cancelAction)
                Button(count <= 1 ? "Export…" : "Export \(count) Formats…", action: export)
                    .keyboardShortcut(.defaultAction)
                    .disabled(count == 0)
                    .help(count == 0 ? "Tick at least one format" : "Choose a folder; the export runs in the background")
            }
        }
        .padding(Theme.spaceL)
        .frame(width: 460)
        .modalCloseButton { dismiss() }
        .appJobSetupPresentation()
    }

    private func membership<Value: Hashable>(_ value: Value, in set: Binding<Set<Value>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(value) },
                set: { if $0 { set.wrappedValue.insert(value) } else { set.wrappedValue.remove(value) } })
    }

    private func export() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        store.exportFormats(of: video, shapes: SocialExportPlan.Shape.allCases.filter(shapes.contains),
                            subtitles: ReelSubtitles.Format.allCases.filter(subtitles.contains), stills: stills, to: folder)
        dismiss()
    }
}
