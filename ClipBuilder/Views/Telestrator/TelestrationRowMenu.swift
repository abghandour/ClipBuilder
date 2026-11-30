import Foundation
import SwiftUI

/// What a control needs to know and do about a clip's drawings.
struct TelestrationDrawings {
    var available: Bool
    var named: Bool
    var opening: Bool
    var sources: [TelestrationSource]
    fileprivate var drawingOf: (TelestrationSource) -> TelestrationRecord?
    fileprivate var isLocal: (TelestrationSource) -> Bool
    fileprivate var openSource: (TelestrationSource) -> Void
    fileprivate var deleteRecord: (TelestrationRecord) -> Void

    func drawing(_ source: TelestrationSource) -> TelestrationRecord? { drawingOf(source) }
    func local(_ source: TelestrationSource) -> Bool { isLocal(source) }
    var hasDrawing: Bool { sources.contains { drawing($0) != nil } }
    var anyLocal: Bool { sources.contains(where: local) }
    func tooShort(_ source: TelestrationSource) -> Bool {
        source.range.upperBound - source.range.lowerBound < 2 * StrikeFreezeRules.minimumPiece
    }
    /// Whether a first drawing can be started on this picture.
    func canAdd(_ source: TelestrationSource) -> Bool { drawing(source) == nil && local(source) && !tooShort(source) }
    /// Opens the picture's drawing, or a new one when it has none.
    func open(_ source: TelestrationSource) { openSource(source) }
    func delete(_ record: TelestrationRecord) { deleteRecord(record) }
}

/// A clip's drawing: each picture a clip shows carries one drawing or none.
/// Loads them (cancellable, never starting a render) and opens the editor;
/// `TelestrationRowMenu` and `telestrationContextMenu` draw from it.
private struct TelestrationDrawingsReader<Content: View>: View {
    @Environment(AppStore.self) private var store
    @Environment(\.requestTelestration) private var present
    let videoID: Int64
    let videoURL: URL
    let range: ClosedRange<Double>
    var areaName: String? = nil
    var companions: [TelestrationSource] = []
    @ViewBuilder let content: (TelestrationDrawings) -> Content
    @State private var records: [Int64: [TelestrationRecord]] = [:]
    @State private var opening = false
    @State private var openingTask: Task<Void, Never>?

    private var model: TelestrationDrawings {
        TelestrationDrawings(available: present != nil, named: !companions.isEmpty, opening: opening, sources: sources,
                             drawingOf: drawing, isLocal: local, openSource: { open(drawing($0), on: $0) },
                             deleteRecord: delete)
    }
    var sources: [TelestrationSource] {
        // Keep distinct areas even when they show the same file and range.
        var seen = Set<TelestrationSource>()
        return ([.init(videoID: videoID, videoURL: videoURL, name: videoURL.lastPathComponent, range: range, areaName: areaName)] + companions)
            .filter { source in
                seen.insert(TelestrationSource(videoID: source.videoID, videoURL: source.videoURL, name: "", range: source.range, areaName: source.areaName)).inserted
            }
    }
    func local(_ source: TelestrationSource) -> Bool {
        store.videos.first { $0.id == source.videoID }?.isLocal ?? FootageAvailability.isLocal(path: source.videoURL.path)
    }
    /// The picture's drawing. A clip saved with several before one was the
    /// rule shows its earliest.
    func drawing(_ source: TelestrationSource) -> TelestrationRecord? {
        (records[source.videoID] ?? []).filter { source.range.contains($0.drawing.time) }
            .min { $0.drawing.time < $1.drawing.time }
    }
    private struct LoadKey: Equatable {
        var profile: Int
        var revision: Int
        var sources: [TelestrationSource]
    }

    var body: some View {
        content(model)
            .onDisappear { openingTask?.cancel(); openingTask = nil; opening = false }
            .task(id: LoadKey(profile: store.profileGeneration, revision: store.telestrationRevision, sources: sources)) {
                records = [:]
                guard let database = store.database else { return }
                do {
                    let loaded = try await database.fetchTelestrations(videoIDs: Array(Set(sources.map(\.videoID))))
                    guard !Task.isCancelled else { return }
                    records = loaded
                } catch { ErrorLog.record("Drawings", error.localizedDescription) }
            }
    }

    func delete(_ record: TelestrationRecord) {
        guard !opening else { return }
        opening = true
        openingTask = Task {
            defer { opening = false }
            if let error = await store.deleteTelestration(id: record.id) { failed(error) }
        }
    }

    private func open(_ existing: TelestrationRecord?, on source: TelestrationSource) {
        guard local(source), !opening else { return }
        opening = true
        let generation = store.profileGeneration
        openingTask = Task {
            defer { opening = false }
            // Shared with the Reel player; applies the source's preferred transform.
            guard let aspect = await KeptClipsPlayer.displayAspect(of: source.videoURL) else {
                guard !Task.isCancelled, generation == store.profileGeneration else { return }
                failed("Could not read this video's picture size.")
                return
            }
            let duration = await FFmpeg.duration(of: source.videoURL)
            guard !Task.isCancelled, generation == store.profileGeneration, duration > 0 else { return }
            present?(TelestratorRequest(videoURL: source.videoURL, videoID: source.videoID, duration: duration,
                aspect: aspect, range: TelestratorRequest.drawable(source.range, keeping: existing?.drawing.time),
                clipRange: source.range,
                initialTime: existing?.drawing.time ?? TelestratorRequest.initialTime(source.range),
                existing: existing, profileGeneration: generation))
        }
    }

    private func failed(_ message: String) {
        ErrorLog.record("Drawings", message)
        store.presentNotice("Drawing", message)
    }
}

/// A visible control for a clip's drawing. On a row it shows only where a
/// drawing exists and opens it; the list's own Draw button (`.toolbar`)
/// starts one on the selected clip, or opens the one it has.
struct TelestrationRowMenu: View {
    enum Style { case row, toolbar }

    let videoID: Int64
    let videoURL: URL
    let range: ClosedRange<Double>
    var areaName: String? = nil
    var companions: [TelestrationSource] = []
    var style = Style.row

    var body: some View {
        TelestrationDrawingsReader(videoID: videoID, videoURL: videoURL, range: range, areaName: areaName,
                                   companions: companions) { drawings in
            if drawings.available {
                Group {
                    switch style {
                    // The stack is there with no drawing too: it is what loads them.
                    case .row: ZStack { if drawings.hasDrawing { control(drawings, row: true) } }
                    case .toolbar: control(drawings, row: false)
                    }
                }
                .disabled(!drawings.anyLocal || drawings.opening)
            }
        }
    }

    /// One picture: a button. Several (a split screen): a menu naming each.
    @ViewBuilder
    private func control(_ drawings: TelestrationDrawings, row: Bool) -> some View {
        let label = Label(row ? "Drawing" : "Draw", systemImage: "pencil.tip").labelStyle(.iconOnly)
        let sources = drawings.sources
        if sources.count == 1, let source = sources.first {
            let exists = drawings.drawing(source) != nil
            Group {
                if row { Button { drawings.open(source) } label: { label }.buttonStyle(.borderlessHover) }
                else { Button { drawings.open(source) } label: { label } }
            }
            .fixedSize()
            .disabled(!exists && drawings.tooShort(source))
            .accessibilityLabel(exists ? "Open this clip's drawing" : "Draw on the selected clip")
            .help(!drawings.local(source) ? "The video must be on this Mac to draw on it"
                  : exists ? "Open this clip's drawing to change it"
                  : drawings.tooShort(source) ? "This clip is under half a second: too short to draw on"
                  : "Draw on the selected clip: pause or slow the picture and draw on it")
        } else {
            let menu = Menu {
                ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                    if let record = drawings.drawing(source) {
                        Button { drawings.open(source) } label: {
                            Text("Edit drawing on \(source.menuName)").lineLimit(1).fixedSize()
                        }
                        .disabled(!drawings.local(source))
                        Button(role: .destructive) { drawings.delete(record) } label: {
                            Text("Delete drawing on \(source.menuName)").lineLimit(1).fixedSize()
                        }
                    } else {
                        Button { drawings.open(source) } label: {
                            Text("Add drawing on \(source.menuName)").lineLimit(1).fixedSize()
                        }
                        .disabled(!drawings.canAdd(source))
                    }
                }
            } label: { label }
            Group {
                if row { menu.menuStyle(.borderlessButton) } else { menu.menuStyle(.button) }
            }
            .menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(row ? "This clip's drawings" : "Draw on the selected clip")
            .help(drawings.anyLocal ? "Choose the picture to draw on, or open its drawing"
                  : "The video must be on this Mac to draw on it")
        }
    }
}

/// A row's right-click menu with the clip's drawing in it: "Add Drawing" where
/// the picture has none and can take one, "Edit Drawing" where it has one,
/// then the row's own items.
private struct TelestrationContextMenu<Items: View>: ViewModifier {
    let videoID: Int64
    let videoURL: URL
    let range: ClosedRange<Double>
    var areaName: String?
    var companions: [TelestrationSource]
    var enabled: Bool
    @ViewBuilder let items: () -> Items

    func body(content: Content) -> some View {
        TelestrationDrawingsReader(videoID: videoID, videoURL: videoURL, range: range, areaName: areaName,
                                   companions: companions) { drawings in
            content.contextMenu {
                if enabled, drawings.available {
                    ForEach(Array(drawings.sources.enumerated()), id: \.offset) { _, source in
                        if drawings.drawing(source) != nil {
                            if drawings.local(source) {
                                Button(drawings.named ? "Edit Drawing on \(source.menuName)" : "Edit Drawing",
                                       systemImage: "pencil.tip") { drawings.open(source) }
                                    .disabled(drawings.opening)
                            }
                        } else if drawings.canAdd(source) {
                            Button(drawings.named ? "Add Drawing on \(source.menuName)" : "Add Drawing",
                                   systemImage: "pencil.tip") { drawings.open(source) }
                                .disabled(drawings.opening)
                        }
                    }
                }
                items()
            }
        }
    }
}

extension View {
    func telestrationContextMenu(videoID: Int64, videoURL: URL, range: ClosedRange<Double>, areaName: String? = nil,
                                 companions: [TelestrationSource] = [], enabled: Bool = true,
                                 @ViewBuilder items: @escaping () -> some View) -> some View {
        modifier(TelestrationContextMenu(videoID: videoID, videoURL: videoURL, range: range, areaName: areaName,
                                         companions: companions, enabled: enabled, items: items))
    }
}
