import SwiftUI
import AppKit

/// Scene browser for the Builder: find an analyzed scene, then drag it onto
/// the timeline or add it at the playhead.
struct ClipBrowserPane: View {
    @Environment(AppStore.self) private var store

    @Binding var selectedTab: String
    let wizardModel: WizardSheetModel?
    let discardWizard: () -> Void
    let openWizardPicker: (BuilderWizardPickerRequest) -> Void
    var scriptTools: BuilderScriptTools? = nil

    @State private var searchText = ""
    @State private var tagFilter: String?
    @State private var favoritesOnly = false
    @State private var orientation = OrientationFilter.all
    @State private var batchFilter: Int64?
    @State private var durationFilter = DurationFilter.any
    @State private var playingScene: SceneRecord?
    /// How aggressively near-simultaneous takes collapse into one card —
    /// shared app-wide with every other scene surface.
    @AppStorage(SceneStacks.levelKey) private var stackLevelRaw = SceneStackLevel.standard.rawValue
    /// Card whose stack picker popover is open (via badge or context menu).
    @State private var stackPickerSceneID: Int64?

    enum OrientationFilter: String, CaseIterable {
        case all = "All"
        case vertical = "Vertical"
        case wide = "Wide"
    }

    /// Upper bound on scene length; nil = unbounded.
    enum DurationFilter: String, CaseIterable {
        case any = "Any length"
        case under5 = "< 5s"
        case under15 = "< 15s"
        case under30 = "< 30s"

        var maxSeconds: Double? {
            switch self {
            case .any: return nil
            case .under5: return 5
            case .under15: return 15
            case .under30: return 30
            }
        }
    }

    /// Every filter except the tag itself — the tag menu's counts are computed
    /// over exactly these scenes, so they stay truthful as search and the
    /// batch/duration/orientation/favorites filters change.
    private func passesNonTagFilters(_ scene: SceneRecord) -> Bool {
        if scene.excluded { return false }
        if favoritesOnly && !scene.favorite { return false }
        if orientation == .wide && !scene.wide { return false }
        if orientation == .vertical && scene.wide { return false }
        if let batchFilter, scene.runID != batchFilter { return false }
        if let maxSeconds = durationFilter.maxSeconds, scene.duration >= maxSeconds { return false }
        return true
    }

    private struct FilterKey: Equatable {
        var scenesVersion: Int
        var searchText: String
        var tagFilter: String?
        var favoritesOnly: Bool
        var orientation: OrientationFilter
        var batchFilter: Int64?
        var durationFilter: DurationFilter
        var stackLevel: String
    }

    @State private var gridMemo = MemoBox<FilterKey, (scenes: [SceneRecord], stacks: [Int64: [SceneRecord]])>()
    @State private var tagsMemo = MemoBox<FilterKey, [(tag: String, count: Int)]>()

    private var filterKey: FilterKey {
        FilterKey(scenesVersion: store.scenesVersion, searchText: searchText, tagFilter: tagFilter,
                  favoritesOnly: favoritesOnly,
                  orientation: orientation, batchFilter: batchFilter, durationFilter: durationFilter,
                  stackLevel: stackLevelRaw)
    }

    private func matchesSearch(_ scene: SceneRecord) -> Bool {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return scene.videoFilename.localizedCaseInsensitiveContains(needle)
            || scene.tags.contains { $0.localizedCaseInsensitiveContains(needle) }
            || (scene.narrative?.localizedCaseInsensitiveContains(needle) ?? false)
    }

    private var filteredScenes: [SceneRecord] {
        store.scenes.filter { scene in
            passesNonTagFilters(scene)
                && matchesSearch(scene)
                && (tagFilter.map { scene.tags.contains($0) } ?? true)
        }
    }

    /// The grid's cards plus, for every card fronting a stack of takes of
    /// the same moment, the whole stack behind it (best take first).
    private var gridContents: (scenes: [SceneRecord], stacks: [Int64: [SceneRecord]]) {
        gridMemo(filterKey) {
            var scenes: [SceneRecord] = []
            var stacks: [Int64: [SceneRecord]] = [:]
            for stack in SceneStacks.group(filteredScenes, level: .from(stackLevelRaw)) {
                scenes.append(stack[0])
                if stack.count > 1 { stacks[stack[0].id] = stack }
            }
            return (scenes, stacks)
        }
    }

    /// Tags with at least one matching scene, with their scene counts. The
    /// active tag stays listed even when its count drops to zero, so the
    /// picker's selection never dangles.
    private var tagCounts: [(tag: String, count: Int)] {
        tagsMemo(filterKey) {
            var counts: [String: Int] = [:]
            for scene in store.scenes where passesNonTagFilters(scene) && matchesSearch(scene) {
                for tag in Set(scene.tags) { counts[tag, default: 0] += 1 }
            }
            if let tagFilter, counts[tagFilter] == nil { counts[tagFilter] = 0 }
            return counts.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        }
    }

    /// Analyze batches that actually hold scenes, newest first.
    private var batches: [AnalyzeBatchFilterList.Batch] {
        store.localAnalysisRuns
            .filter { $0.sceneCount > 0 }
            .sorted { $0.id > $1.id }
            .map { .init(id: $0.id, name: $0.name, count: $0.sceneCount) }
    }

    private var activeFilterCount: Int {
        [tagFilter != nil,
         favoritesOnly,
         orientation != .all,
         batchFilter != nil,
         durationFilter != .any,
         SceneStackLevel.from(stackLevelRaw) != .standard].filter { $0 }.count
    }

    private var hasActiveFilters: Bool {
        activeFilterCount > 0
    }

    /// The exchange title under a podcast or interview scene card: the
    /// narrative's title, else its first line.
    private func talkTitle(for scene: SceneRecord) -> String? {
        let type = store.videos.first { $0.id == scene.videoID }?.type
        guard scene.isTalk(videoType: type), let narrative = scene.narrative else { return nil }
        let blurb = SceneBlurb.fromNarrative(narrative)
        return blurb.title ?? blurb.text
    }

    nonisolated static func restoredTab(_ value: String) -> String {
        ["scenes", "files", "wizard", "scripts"].contains(value) ? value : "scenes"
    }

    @State private var fileSearch = ""
    @State private var playingVideo: VideoRecord?
    @AppStorage("builder.recipe.markTalker") private var markTalker = false

    /// Whole source files the timeline can use: the project's analyzed
    /// videos, so their scenes' framing can follow the camera. Analyzed
    /// means what the Sources table's check mark means: an analysis batch
    /// or scenes exist (a podcast pass stamps the speech date, not the
    /// visual one).
    private var analyzedVideos: [VideoRecord] {
        let needle = fileSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let analyzed = Set(store.analysisRuns.map(\.videoID)).union(store.scenes.map(\.videoID))
        return store.localVideos
            .filter { analyzed.contains($0.id) && $0.duration > 0 }
            .filter { needle.isEmpty || $0.filename.localizedCaseInsensitiveContains(needle) }
            .sorted { $0.filename.localizedCaseInsensitiveCompare($1.filename) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Saved scripts open from the AI Wizard; its tab stays lit for them.
            Picker("Browser", selection: Binding(get: { selectedTab == "scripts" ? "wizard" : selectedTab }, set: { selectedTab = $0 })) {
                Text("Scenes").tag("scenes")
                Text("Files").tag("files")
                Text("AI Wizard").tag("wizard")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Scenes or whole files to add, or the AI Wizard")
            .padding(Theme.spaceS)
            Divider()
            if selectedTab == "wizard" {
                if let wizardModel {
                    HStack {
                        Spacer()
                        Button("Saved Scripts", systemImage: "scroll") { selectedTab = "scripts" }
                            .buttonStyle(.borderlessHover).controlSize(.small).lineLimit(1)
                            .help("Edits you saved to run again")
                    }
                    .padding(.horizontal, Theme.spaceS).padding(.top, Theme.spaceXS)
                    BuilderWizardPanel(model: wizardModel, discard: discardWizard,
                                       openPicker: openWizardPicker)
                } else {
                    Text("Open a timeline to use the Wizard.")
                        .foregroundStyle(.secondary)
                        .padding(Theme.spaceM)
                }
            } else if selectedTab == "scripts" {
                if let wizardModel {
                    HStack {
                        Button("AI Wizard", systemImage: "chevron.left") { selectedTab = "wizard" }
                            .buttonStyle(.borderlessHover).controlSize(.small).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, Theme.spaceS).padding(.top, Theme.spaceXS)
                    BuilderScriptsPanel(model: wizardModel, selectedTab: $selectedTab, tools: scriptTools)
                } else {
                    Text("Open a timeline to use saved scripts.").foregroundStyle(.secondary)
                }
            } else if selectedTab == "files" {
                filesContent
            } else {
                scenesContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var scenesContent: some View {
        VStack(spacing: 0) {
            VStack(spacing: Theme.spaceS) {
                HStack(spacing: Theme.spaceS) {
                    TextField("Search scenes", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                    Menu {
                        Section("Analyze batch") {
                            Button("All Analyze Batches") { batchFilter = nil }
                            ForEach(batches) { batch in
                                Button("\(batch.name) (\(batch.count))") { batchFilter = batch.id }
                            }
                        }

                        Section("Tag") {
                            Button("All Tags") { tagFilter = nil }
                            ForEach(tagCounts, id: \.tag) { entry in
                                Button("\(entry.tag) (\(entry.count))") { tagFilter = entry.tag }
                            }
                        }

                        Picker("Orientation", selection: $orientation) {
                            ForEach(OrientationFilter.allCases, id: \.self) { choice in
                                Text(choice.rawValue).tag(choice)
                            }
                        }
                        Picker("Length", selection: $durationFilter) {
                            ForEach(DurationFilter.allCases, id: \.self) { choice in
                                Text(choice.rawValue).tag(choice)
                            }
                        }
                        Toggle("Favorites only", isOn: $favoritesOnly)
                        Picker("Group similar scenes", selection: $stackLevelRaw) {
                            ForEach(SceneStackLevel.allCases) { level in
                                Text(level.label).tag(level.rawValue)
                            }
                        }

                        if hasActiveFilters {
                            Divider()
                            Button("Clear Filters") { clearFilters() }
                        }
                    } label: {
                        Label(activeFilterCount > 0 ? "Filters (\(activeFilterCount))" : "Filters",
                              systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .help("Filter scenes by batch, tag, format, length, favorite status, or similar takes")
                }

                if hasActiveFilters {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Theme.spaceXS) {
                            if let tagFilter { filterChip(tagFilter) { self.tagFilter = nil } }
                            if favoritesOnly { filterChip("Favorites") { favoritesOnly = false } }
                            if orientation != .all { filterChip(orientation.rawValue) { orientation = .all } }
                            if durationFilter != .any { filterChip(durationFilter.rawValue) { durationFilter = .any } }
                            if let batchFilter,
                               let batch = batches.first(where: { $0.id == batchFilter }) {
                                filterChip(batch.name) { self.batchFilter = nil }
                            }
                            if SceneStackLevel.from(stackLevelRaw) != .standard {
                                filterChip("Grouping: \(SceneStackLevel.from(stackLevelRaw).label)") {
                                    stackLevelRaw = SceneStackLevel.standard.rawValue
                                }
                            }
                            Button("Clear", action: clearFilters)
                                .controlSize(.mini)
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
            .padding(Theme.spaceM)

            Divider()

            let contents = gridContents
            if contents.scenes.isEmpty {
                ContentUnavailableView("No Scenes", systemImage: "square.grid.3x3",
                                       description: Text("Analyze source videos, then drag scenes onto the timeline."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8, alignment: .top)],
                              spacing: 8) {
                        ForEach(contents.scenes) { scene in
                            let stack = contents.stacks[scene.id]
                            BrowserSceneCard(scene: scene,
                                             onAdd: { store.builder.addScene(scene, at: store.builder.playhead) },
                                             onPlay: { playingScene = scene },
                                             onCompose: { recipe in
                                                 store.composeScene(scene, recipe: recipe, highlightTalker: markTalker)
                                             },
                                             markTalker: $markTalker,
                                             stackMembers: stack,
                                             onPickFromStack: stack != nil
                                                 ? { stackPickerSceneID = scene.id } : nil,
                                             driveMedia: store.videos.first { $0.id == scene.videoID && $0.driveFileID != nil }?.driveMedia,
                                             talkTitle: talkTitle(for: scene),
                                             poster: scene.posterFrame(videoType: store.videos.first { $0.id == scene.videoID }?.type))
                                .popover(isPresented: Binding(
                                    get: { stackPickerSceneID == scene.id },
                                    set: { if !$0 { stackPickerSceneID = nil } })
                                ) {
                                    if let stack {
                                        SceneStackPicker(members: stack,
                                                         onPick: { pick in
                                                             stackPickerSceneID = nil
                                                             store.chooseStackBest(pick, among: stack)
                                                         },
                                                         onPreview: { playingScene = $0 })
                                    }
                                }
                        }
                    }
                    .padding(Theme.spaceM)
                }
            }
        }
        .sheet(item: $playingScene) { scene in
            PlayerSheet(url: scene.videoURL, transcriptVideoID: scene.videoID,
                        title: "\(scene.videoFilename) \(scene.startTime.timecode)–\(scene.endTime.timecode)",
                        startTime: scene.startTime,
                        endTime: scene.endTime,
                        onMarkAsBRoll: { start, end in
                            let model = store.builder
                            let outcome = model.addCutaway(source: .scene(scene), at: model.playhead,
                                                           track: model.focusedTrack ?? 0,
                                                           duration: end - start, sourceStart: start)
                            // Silence would look like a broken key; say what happened.
                            return outcome.message(at: model.playhead)
                        })
        }
    }

    /// Whole analyzed source files: drag one onto a track or press + to add
    /// it at the playhead as one clip from start to end.
    private var filesContent: some View {
        VStack(spacing: 0) {
            TextField("Search files", text: $fileSearch)
                .textFieldStyle(.roundedBorder)
                .padding(Theme.spaceM)
            Divider()
            let videos = analyzedVideos
            if videos.isEmpty {
                ContentUnavailableView("No Analyzed Files", systemImage: "film.stack",
                                       description: Text(fileSearch.isEmpty
                                           ? "Analyze source videos, then drag a whole file onto the timeline."
                                           : "No analyzed file matches the search."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8, alignment: .top)],
                              spacing: 8) {
                        ForEach(videos) { video in
                            BrowserFileCard(video: video,
                                            sceneCount: store.scenes.filter { $0.videoID == video.id && !$0.excluded }.count,
                                            onAdd: { store.builder.addVideo(video, at: store.builder.playhead) },
                                            onPlay: { playingVideo = video },
                                            onCompose: { recipe in
                                                store.composeVideo(video, recipe: recipe, highlightTalker: markTalker)
                                            },
                                            markTalker: $markTalker,
                                            driveMedia: video.driveFileID != nil ? video.driveMedia : nil)
                        }
                    }
                    .padding(Theme.spaceM)
                }
            }
        }
        .sheet(item: $playingVideo) { video in
            PlayerSheet(url: video.url, title: video.filename, startTime: 0, endTime: video.duration,
                        onMarkAsBRoll: { start, end in
                            let model = store.builder
                            let outcome = model.addCutaway(source: .file(url: video.url, duration: video.duration),
                                                           at: model.playhead, track: model.focusedTrack ?? 0,
                                                           duration: end - start, sourceStart: start)
                            return outcome.message(at: model.playhead)
                        })
        }
    }

    private func clearFilters() {
        tagFilter = nil
        favoritesOnly = false
        orientation = .all
        batchFilter = nil
        durationFilter = .any
        stackLevelRaw = SceneStackLevel.standard.rawValue
    }

    private func filterChip(_ title: String, clear: @escaping () -> Void) -> some View {
        Button(action: clear) {
            Label(title, systemImage: "xmark")
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .help("Remove \(title) filter")
    }
}

/// The ghost that follows the pointer while a scene is dragged: the card's
/// own frame (from the thumbnail cache, since a preview is snapshotted the
/// moment the drag starts) with its duration.
struct SceneDragPreview: View {
    let scene: SceneRecord

    var body: some View {
        ZStack {
            if let frame = VideoThumbnail.cachedFrame(url: scene.videoURL, time: (scene.startTime + scene.endTime) / 2) {
                Image(nsImage: frame)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(.quaternary)
                Image(systemName: "film")
                    .font(.title)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 81, height: 144)
        .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
        .overlay(alignment: .bottomLeading) {
            DurationBadge(seconds: scene.duration)
        }
        .overlay {
            RoundedRectangle(cornerRadius: Theme.mediaRadius).strokeBorder(Color.accentColor, lineWidth: 2)
        }
        .opacity(0.85)
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        .accessibilityLabel("Dragging \(scene.duration.timecode) scene")
    }
}

/// The ghost that follows the pointer while a whole file is dragged.
struct FileDragPreview: View {
    let video: VideoRecord

    var body: some View {
        ZStack {
            if let frame = VideoThumbnail.cachedFrame(url: video.url, time: video.duration / 2) {
                Image(nsImage: frame).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(.quaternary)
                Image(systemName: "film").font(.title).foregroundStyle(.secondary)
            }
        }
        .frame(width: 144, height: 81)
        .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
        .overlay(alignment: .bottomLeading) { DurationBadge(seconds: video.duration) }
        .overlay { RoundedRectangle(cornerRadius: Theme.mediaRadius).strokeBorder(Color.accentColor, lineWidth: 2) }
        .opacity(0.85)
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        .accessibilityLabel("Dragging \(video.filename)")
    }
}

/// A whole analyzed source file. The drag payload is "file:<id>"; the
/// timeline adds the file from start to end as one main clip.
struct BrowserFileCard: View {
    let video: VideoRecord
    let sceneCount: Int
    let onAdd: () -> Void
    let onPlay: () -> Void
    /// Lay the whole file out by a recipe at the playhead.
    var onCompose: ((CropRecipe.Kind) -> Void)? = nil
    var markTalker: Binding<Bool>? = nil
    /// The file's Drive copy, shown as a cloud glyph at the end of the name row.
    var driveMedia: DriveMedia? = nil

    private var detail: String {
        var parts = [video.duration.timecode]
        if let type = video.type { parts.append(type.label) }
        parts.append(sceneCount == 1 ? "1 scene" : "\(sceneCount) scenes")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            VideoThumbnail(url: video.url, time: video.duration / 2)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    Color.clear
                        .contentShape(Rectangle())
                        .draggable(TimelineDropPayload.file(video.id)) { FileDragPreview(video: video) }
                        .simultaneousGesture(TapGesture(count: 2).onEnded { onPlay() })
                        .padding(.vertical, 18)
                }
                .overlay(alignment: .bottomLeading) {
                    DurationBadge(seconds: video.duration)
                }
                .overlay(alignment: .bottomTrailing) {
                    CardAddButton(onAdd: onAdd, onCompose: onCompose, markTalker: markTalker,
                                  addHelp: "Add the whole file to the timeline at the playhead, or lay it out by a crop recipe")
                        .padding(Theme.spaceXS)
                }
            HStack(spacing: Theme.spaceXS) {
                Text(video.filename)
                    .font(.caption)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let driveMedia {
                    DriveMediaMenu(media: [driveMedia], compact: true).font(.caption)
                }
            }
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .help(video.filename)
        .contextMenu {
            Button("Add to Timeline") { onAdd() }
            if let onCompose {
                Menu("Compose As") { RecipeMenuItems(onCompose: onCompose, markTalker: markTalker) }
            }
            Button("Play") { onPlay() }
        }
    }
}

/// The crop recipes, each with what it does, and the talker mark toggle.
struct RecipeMenuItems: View {
    let onCompose: (CropRecipe.Kind) -> Void
    var markTalker: Binding<Bool>?

    var body: some View {
        ForEach(CropRecipe.Kind.allCases, id: \.self) { kind in
            Button {
                onCompose(kind)
            } label: {
                Text(kind.name)
                Text(kind.summary)
            }
        }
        if let markTalker {
            Divider()
            Toggle("Mark the Talker", isOn: markTalker)
        }
    }
}

/// The card's plus button: "Add to Timeline" first, then the crop recipes
/// and the talker mark. A card without recipes keeps a plain button.
struct CardAddButton: View {
    let onAdd: () -> Void
    var onCompose: ((CropRecipe.Kind) -> Void)?
    var markTalker: Binding<Bool>?
    var addHelp: String

    private var icon: some View {
        Label("Add to timeline", systemImage: "plus.circle.fill")
            .font(.system(size: 16))
            .foregroundStyle(.white, Color.accentColor)
            .labelStyle(.iconOnly)
    }

    var body: some View {
        if let onCompose {
            Menu {
                Button("Add to Timeline", action: onAdd)
                Divider()
                Section("Compose As") {
                    RecipeMenuItems(onCompose: onCompose, markTalker: markTalker)
                }
            } label: {
                icon
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(addHelp)
        } else {
            Button(action: onAdd) { icon }
                .buttonStyle(.plain)
                .help(addHelp)
        }
    }
}

/// Compact draggable scene card. The drag payload is "scene:<id>", which the
/// timeline lanes decode in their drop destinations.
struct BrowserSceneCard: View {
    let scene: SceneRecord
    let onAdd: () -> Void
    let onPlay: () -> Void
    /// Lay the scene out by a crop recipe at the playhead.
    var onCompose: ((CropRecipe.Kind) -> Void)? = nil
    var markTalker: Binding<Bool>? = nil
    /// Set when this card fronts a stack of near-simultaneous takes (2+
    /// members, this scene first) — draws the stack badge.
    var stackMembers: [SceneRecord]?
    /// Opens the stack picker (badge click or context menu — long-press is
    /// taken by dragging here).
    var onPickFromStack: (() -> Void)?
    /// The file's Drive copy, shown as a cloud glyph at the end of the name row.
    var driveMedia: DriveMedia? = nil
    /// The exchange's title for podcast and interview scenes.
    var talkTitle: String? = nil
    /// The frame and crop the card shows: the speaker at the start of talk footage.
    var poster: (time: Double, window: FreeCropRect?)? = nil
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            VideoThumbnail(url: scene.videoURL, time: poster?.time ?? (scene.startTime + scene.endTime) / 2,
                           window: poster?.window)
                .aspectRatio(9 / 16, contentMode: .fit)
                // What the scene is about, while hovered; under every control.
                .sceneBlurbPanel(scene, hovering: hovering)
                // The drag handle covers the middle of the thumbnail but
                // stays clear of the corner controls: the AppKit drag
                // session captures every left-click inside its frame (z
                // order notwithstanding), which used to make the stack
                // badge and + unclickable. Double-click to play rides on
                // the same handle.
                .overlay {
                    Color.clear
                        .contentShape(Rectangle())
                        // The payload is an autoclosure: SwiftUI evaluates
                        // it when the drag begins, so the Option key is read
                        // at that moment and not when this view was built.
                        .draggable({
                            TimelineDropPayload.scene(
                                scene.id, cutaway: NSEvent.modifierFlags.contains(.option))
                        }()) {
                            // The handle itself is clear, so without this the
                            // drag image would be empty: a ghost of the card.
                            SceneDragPreview(scene: scene)
                        }
                        .simultaneousGesture(TapGesture(count: 2).onEnded { onPlay() })
                        .padding(.vertical, 28)
                }
                .overlay(alignment: .bottomLeading) {
                    DurationBadge(seconds: scene.duration)
                }
                .overlay(alignment: .topLeading) {
                    if let score = scene.score {
                        ScoreBadge(score: score, compact: true)
                            .padding(Theme.spaceXS)
                            .help(ScoreBadge.help(score, narrative: scene.narrative))
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let stackMembers, stackMembers.count > 1 {
                        SceneStackBadge(count: stackMembers.count,
                                        userPicked: scene.stackChoice,
                                        compact: true,
                                        action: onPickFromStack)
                            .padding(Theme.spaceXS)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    CardAddButton(onAdd: onAdd, onCompose: onCompose, markTalker: markTalker,
                                  addHelp: "Add to the timeline at the playhead, or lay the scene out by a crop recipe")
                        .padding(Theme.spaceXS)
                }
                .onHover { hovering = $0 }
            HStack(spacing: Theme.spaceXS) {
                Text(scene.videoFilename)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let driveMedia {
                    DriveMediaMenu(media: [driveMedia], compact: true).font(.caption)
                }
            }
            // Talk footage says what the exchange is about, always.
            if let title = talkTitle {
                Text(title)
                    .font(.caption2)
                    .lineLimit(1)
                    .help(scene.narrative ?? title)
            }
        }
        .contextMenu {
            Button("Add to Timeline") { onAdd() }
            if let onCompose {
                Menu("Compose As") { RecipeMenuItems(onCompose: onCompose, markTalker: markTalker) }
            }
            Button("Play") { onPlay() }
            if let onPickFromStack, let stackMembers {
                Button("Choose Best of \(stackMembers.count) Similar Scenes…") {
                    onPickFromStack()
                }
            }
        }
    }
}
