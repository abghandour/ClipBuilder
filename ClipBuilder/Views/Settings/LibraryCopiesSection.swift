import SwiftUI

/// Settings › General: the daily copies of the open library, and the way back to one.
struct LibraryCopiesSection: View {
    @Environment(AppStore.self) private var store
    @State private var choosing = false
    @State private var chosen: LibraryCopies.Copy?

    private var copies: [LibraryCopies.Copy] { store.libraryCopies }

    var body: some View {
        Section {
            LabeledContent("Last copy") {
                HStack(spacing: Theme.spaceS) {
                    if store.isCopyingLibrary { ProgressView().controlSize(.small) }
                    Text(store.isCopyingLibrary ? "Copying…" : copies.first.map { Self.label($0) } ?? "None yet")
                        .foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
            }
            HStack {
                Button("Copy Now") { Task { await store.copyLibraryNow() } }
                Button("Go Back to a Copy…") { choosing = true }
                    .disabled(copies.isEmpty)
                    .popover(isPresented: $choosing, arrowEdge: .bottom) { list }
            }
            .disabled(store.isLibraryBusy)
            FormCaption("\(store.activeProfile.profileName) is copied once a day: footage list, transcripts, projects, recipes and settings. The last \(LibraryCopies.kept) days are kept. Videos and paid voices are not in a copy and stay where they are.")
        } header: {
            Text("Library Copies")
        }
        .task(id: store.profileGeneration) { await store.refreshLibraryCopies() }
        .confirmationDialog("Go back to \(chosen.map { Self.label($0) } ?? "this copy")?",
                            isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), titleVisibility: .visible, presenting: chosen) { copy in
            Button("Go Back", role: .destructive) { Task { await store.goBack(to: copy) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("What changed in \(store.activeProfile.profileName) since then is undone. A copy of how it is now is made first.")
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                ForEach(copies) { copy in
                    Button {
                        choosing = false
                        chosen = copy
                    } label: {
                        HStack {
                            Text(Self.label(copy)).lineLimit(1)
                            Spacer(minLength: Theme.spaceL)
                            Text(copy.bytes.formatted(.byteCount(style: .file))).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderlessHover)
                }
            }
            .padding(Theme.spaceM)
        }
        .frame(width: 380).frame(maxHeight: 320)
    }

    static func label(_ copy: LibraryCopies.Copy) -> String {
        let when = copy.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        return copy.reason.map { "\(when), \($0)" } ?? when
    }
}
