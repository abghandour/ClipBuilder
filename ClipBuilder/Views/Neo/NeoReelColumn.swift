import SwiftUI

/// Neo's right column: the reel's clips, its look, and the buttons that make it.
struct NeoReelColumn: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spaceL) {
                    clips
                    NeoLookPanel(video: video)
                    made
                }
                .padding(.trailing, Theme.spaceS)
            }
            NeoMakeBar(video: video)
        }
    }

    @ViewBuilder
    private var clips: some View {
        let neo = store.neo
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            HStack(spacing: Theme.spaceS) {
                Text("Reel").font(.headline)
                Text(summary).font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Button("Remove All") { store.neoEdit { $0.removeAll() } }
                    .buttonStyle(.borderlessHover).controlSize(.small).fixedSize()
                    .disabled(neo.draft.clips.isEmpty)
                    .help("Start over. Undo brings the clips back.")
            }
            if neo.draft.clips.isEmpty {
                Text("No clips yet. Drag across words in the transcript to add one.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            }
            ForEach(Array(neo.draft.clips.enumerated()), id: \.element.id) { index, clip in
                NeoClipRow(clip: clip, index: index, count: neo.draft.clips.count)
            }
        }
    }

    private var summary: String {
        let neo = store.neo
        let length = neo.draft.duration.timecode
        guard let target = neo.settings.targetSeconds else { return length }
        return "\(length) of \(target.timecode)"
    }

    @ViewBuilder
    private var made: some View {
        let neo = store.neo
        let finished = neo.finished.filter { $0.projectID == store.activeProjectID }
        if !finished.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                SectionLabel("Made here")
                ForEach(finished) { reel in
                    Button { store.neoWatch(reel.id) } label: {
                        Label("\(reel.rationale.flatMap { $0.isEmpty ? nil : $0 } ?? reel.filename) · \(reel.duration.timecode)",
                              systemImage: neo.watchingID == reel.id ? "play.circle.fill" : "play.circle")
                            .lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderlessHover)
                    .help("Watch this reel")
                }
            }
        }
    }
}

private struct NeoClipRow: View {
    @Environment(AppStore.self) private var store
    let clip: NeoClip
    let index: Int
    let count: Int
    @State private var targeted = false

    var body: some View {
        let neo = store.neo
        let selected = neo.selectedClipID == clip.id
        let label = NeoPlan.label(clip, words: neo.words, number: index + 1)
        HStack(alignment: .top, spacing: Theme.spaceS) {
            RoundedRectangle(cornerRadius: 2)
                .fill(RangeReviewPalette.bar(RangeReviewPalette.slot(index, family: .transcript)))
                .frame(width: 4)
            Text("\(index + 1)").font(.callout.monospacedDigit().weight(.semibold)).foregroundStyle(.secondary).fixedSize()
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
                Text("\(clip.start.timecode) · \(String(format: "%.1f", clip.duration)) s")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("Move Up", systemImage: "arrow.up") { store.neoEdit { $0.move(clip.id, by: -1) } }.disabled(index == 0)
                Button("Move Down", systemImage: "arrow.down") { store.neoEdit { $0.move(clip.id, by: 1) } }.disabled(index + 1 >= count)
                Button("Play", systemImage: "play") {
                    neo.playingClip = nil
                    neo.watchingID = nil
                    neo.showsLook = false
                    neo.playback.play(from: clip.start, until: clip.end)
                }
                Divider()
                Button("Remove", systemImage: "trash", role: .destructive) { store.neoEdit { $0.remove(clip.id) } }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Clip \(index + 1) actions").help("Move, play or remove this clip")
        }
        .padding(Theme.spaceS)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay {
            if selected || targeted || neo.playingClip == index {
                RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Color.accentColor, lineWidth: targeted ? 2 : 1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { store.neoSelect(clip.id) }
        .draggable(clip.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first.flatMap(UUID.init(uuidString:)) else { return false }
            store.neoEdit { $0.move(id, onto: clip.id) }
            return true
        } isTargeted: { targeted = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Clip \(index + 1): \(label)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { store.neoSelect(clip.id) }
    }
}

/// Generate, Rough Cut and Builder, and how the reel being made is getting on.
private struct NeoMakeBar: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    var body: some View {
        let neo = store.neo
        let queue = neo.queue.filter { $0.projectID == store.activeProjectID }
        let ready = neo.finished.first { $0.id == neo.readyID && $0.projectID == store.activeProjectID }
        let empty = neo.draft.clips.isEmpty
        let busy = store.isWizardBatchJobRunning(projectID: store.activeProjectID)
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            Divider()
            if let ready, neo.watchingID != ready.id {
                HStack(spacing: Theme.spaceS) {
                    Label("Your reel is ready", systemImage: "checkmark.circle.fill").font(.callout)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button("Watch") { store.neoWatch(ready.id) }.controlSize(.small).fixedSize()
                }
            }
            if store.isWizardRunning {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: Theme.spaceS) {
                        Text(neo.running == nil ? "Another reel is being made" : store.wizardStatus?.stage ?? "Making your reel")
                            .font(.callout).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                        Button("Stop") { store.cancelWizard() }.controlSize(.small).fixedSize()
                    }
                    ProgressView().progressViewStyle(.linear)
                    if let detail = store.wizardStatus?.detail, !detail.isEmpty, neo.running != nil {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
            }
            ForEach(queue) { request in
                HStack(spacing: Theme.spaceS) {
                    Label("Next: \(request.title)", systemImage: "clock").font(.caption).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button("Remove", systemImage: "xmark") { neo.queue.removeAll { $0.id == request.id } }
                        .labelStyle(.iconOnly).buttonStyle(.borderlessHover).help("Do not make this reel")
                }
            }
            if !queue.isEmpty, neo.running == nil, !store.isWizardRunning {
                Button("Make the Waiting Reels") { store.neoStartQueueWhenFree() }.controlSize(.small)
            }
            HStack(spacing: Theme.spaceS) {
                Button { store.neoMake(.render) } label: {
                    Text(store.isWizardRunning ? "Generate Next" : "Generate").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(empty || (busy && !store.isWizardRunning))
                .help(empty ? "Add a clip first" : store.isWizardRunning ? "Make this reel after the one being made" : "Make the reel")
                Button("Rough Cut", systemImage: "film") { store.neoMake(.roughCut) }
                    .labelStyle(.iconOnly)
                    .disabled(empty || busy || store.isWizardRunning)
                    .help("Rough Cut: check the framing in motion first")
                Button("Builder", systemImage: "hammer") { store.neoMake(.openInEditor) }
                    .labelStyle(.iconOnly)
                    .disabled(empty || busy || store.isWizardRunning)
                    .help("Open this reel as a timeline in the Builder")
            }
            .controlSize(.large).lineLimit(1)
        }
    }
}
