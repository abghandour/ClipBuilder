import SwiftUI

/// Scene browser + rating: source files on the left, scene cards on the
/// right with favorite/grade voting and transcripts.
struct ScenesView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.workspacePageVisible) private var pageVisible
    @State private var favoritesOnly = false

    @State private var selectedRunIDs: Set<Int64> = []
    @State private var tagFilter: String?
    @State private var showHidden = false
    @State private var searchText = ""
    @State private var transcriptVideo: VideoRecord?
    /// Filters the Analyze Batches column by batch or video name.
    @State private var batchNameQuery = ""
    @State private var renamingRun: AnalysisRun?
    @State private var renameText = ""
    @State private var deletingRuns: [AnalysisRun] = []
    @State private var infoRun: AnalysisRun?
    /// Two or more batches of one video to put side by side.
    @State private var compareRequest: CompareRequest?

    struct CompareRequest: Identifiable {
        let id = UUID()
        var runs: [AnalysisRun]
        var video: VideoRecord
    }
    @State private var showGenerateSheet = false
    @State private var editingScene: SceneRecord?
    @State private var sortByScore = false
    @State private var minScore = 0.0
    @State private var showSequenceParts = false
    /// How aggressively near-simultaneous takes collapse into one card —
    /// shared app-wide with every other scene surface.
    @AppStorage(SceneStacks.levelKey) private var stackLevelRaw = SceneStackLevel.standard.rawValue
    /// Card whose stack picker popover is open (long-press a stacked card).
    @State private var stackPickerID: Int64?
    @State private var showAskSheet = false
    @State private var showAIFavorites = false
    /// Active AI search: the query plus its ranked scene ids — the grid
    /// narrows to these (rank order) until cleared from the banner.
    @State private var aiMatches: (query: String, ids: [Int64], provenance: AIProvenance)?

    private var stackLevel: SceneStackLevel { .from(stackLevelRaw) }

    // Grid selection: click selects, ⌘-click toggles, ⇧-click extends, and
    // the keyboard drives the whole triage loop (arrows move, Space
    // previews, ⏎ edits, G/B grade, F favorite, H hide).
    @State private var selectedSceneIDs: Set<Int64> = []
    @State private var selectionAnchorID: Int64?
    /// Columns currently laid out by the adaptive grid — keeps ↑/↓ movement
    /// honest at any window width.
    @State private var gridColumns = 1
    /// Scene playing in the Space-bar quick preview.
    @State private var previewScene: SceneRecord?
    @FocusState private var gridFocused: Bool

    /// Sentinel tag for the "All Batches" row — Set-based selection can't
    /// hold a nil the way the old single-selection did.
    private static let allBatchesID: Int64 = -1

    /// The batches to filter by; nil = show everything (nothing selected,
    /// or "All Batches" is part of the selection).
    private var runFilter: Set<Int64>? {
        if selectedRunIDs.contains(Self.allBatchesID) { return nil }
        if selectedRunIDs.isEmpty { return store.activeRunIDs }
        return SceneBatchFilter.runIDs(for: selectedRunIDs, runs: filterRuns, now: Date())
    }

    /// Batches with what the built-in rows (Recent, Interviews, Podcasts,
    /// Fights) match on: when they were analyzed and their video's type.
    private var filterRuns: [SceneBatchFilter.Run] {
        let types = Dictionary(store.videos.map { ($0.id, $0.type) }, uniquingKeysWith: { first, _ in first })
        return store.localAnalysisRuns.map { run in
            SceneBatchFilter.Run(id: run.id, analyzedAt: Database.parseSQLiteDate(run.createdAt),
                                 videoType: types[run.videoID] ?? nil)
        }
    }

    /// Scene count of the batches a built-in row matches.
    private func sceneCount(for filter: SceneBatchFilter) -> Int {
        let ids = SceneBatchFilter.runIDs(for: [filter.id], runs: filterRuns, now: Date())
        return store.localAnalysisRuns.reduce(0) { $0 + (ids.contains($1.id) ? $1.sceneCount : 0) }
    }

    private var selectedRuns: [AnalysisRun] {
        store.analysisRuns.filter { selectedRunIDs.contains($0.id) }
    }

    /// Exactly one real batch selected → its info button shows.
    private var selectedRun: AnalysisRun? {
        let runs = selectedRuns
        return runs.count == 1 ? runs[0] : nil
    }

    /// Two or more selected batches of the same video → they can be compared.
    private var comparableRuns: [AnalysisRun]? {
        let runs = selectedRuns
        guard runs.count >= 2, let videoID = runs.first?.videoID,
              runs.allSatisfy({ $0.videoID == videoID }) else { return nil }
        return runs
    }

    private func compare(_ runs: [AnalysisRun]) {
        guard let video = store.videos.first(where: { $0.id == runs[0].videoID }) else { return }
        compareRequest = CompareRequest(runs: runs, video: video)
    }

    /// The grid's contents after filters and collapses: the visible cards,
    /// plus every stacked card's full member list (best take first).
    private struct GridContents {
        var scenes: [SceneRecord] = []
        /// Top-card scene id → the whole stack behind it. Only real stacks
        /// (2+ members) are listed; every other card is a plain scene.
        var stacks: [Int64: [SceneRecord]] = [:]
    }

    /// Everything `gridContents` depends on; the memo recomputes only when
    /// one of these changes (a click that only moves selection doesn't).
    private struct GridKey: Equatable {
        var scenesVersion: Int
        var searchText: String
        var runFilter: Set<Int64>?
        var showHidden: Bool
        var tagFilter: String?
        var minScore: Double
        var aiMatchIDs: [Int64]?
        var showSequenceParts: Bool
        var stackLevel: SceneStackLevel
        var sortByScore: Bool
        var favoritesOnly: Bool
    }

    @State private var gridMemo = MemoBox<GridKey, GridContents>()

    private var gridContents: GridContents {
        let key = GridKey(scenesVersion: store.scenesVersion, searchText: searchText,
                          runFilter: runFilter, showHidden: showHidden, tagFilter: tagFilter,
                          minScore: minScore, aiMatchIDs: aiMatches?.ids,
                          showSequenceParts: showSequenceParts, stackLevel: stackLevel,
                          sortByScore: sortByScore, favoritesOnly: favoritesOnly)
        return gridMemo(key) { computeGridContents() }
    }

    private func computeGridContents() -> GridContents {
        let needle = searchText.lowercased()
        let runFilter = runFilter
        var result = store.historyScenes.filter { scene in
            if favoritesOnly && !scene.favorite { return false }
            if let runFilter, !(scene.runID.map(runFilter.contains) ?? false) { return false }
            if !showHidden && scene.excluded { return false }
            if let tagFilter, !scene.tags.contains(tagFilter) { return false }
            if minScore > 0, (scene.score ?? -1) < minScore { return false }
            if !needle.isEmpty {
                let haystack = (scene.videoFilename + " " + scene.tags.joined(separator: " ")).lowercased()
                if !haystack.contains(needle) { return false }
            }
            return true
        }
        // An active AI search narrows to its matches on top of the filters.
        if let aiMatches {
            let allowed = Set(aiMatches.ids)
            result = result.filter { allowed.contains($0.id) }
        }
        // Broken-down sequences show as ONE card by default — their action
        // beats collapse under the parent unless explicitly shown.
        // Podcast chapters are containers, not sequences: their exchanges
        // stay on show beside them.
        if !showSequenceParts {
            let visibleIDs = Set(result.map(\.id))
            let chapterIDs = Set(result.filter { $0.tags.contains("chapter") }.map(\.id))
            result = result.filter { scene in
                guard let parent = scene.parentSceneID, !chapterIDs.contains(parent) else { return true }
                return !visibleIDs.contains(parent)
            }
        }
        // Takes of the same moment collapse behind their best one — the
        // user's remembered pick when they made one, otherwise the AI's.
        var contents = GridContents()
        for stack in SceneStacks.group(result, level: stackLevel) {
            contents.scenes.append(stack[0])
            if stack.count > 1 { contents.stacks[stack[0].id] = stack }
        }
        if sortByScore {
            contents.scenes.sort { ($0.score ?? -1) > ($1.score ?? -1) }
        } else if let aiMatches {
            // Best match first, the way the model ranked them.
            let rank = Dictionary(uniqueKeysWithValues:
                aiMatches.ids.enumerated().map { ($1, $0) })
            contents.scenes.sort { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }
        }
        return contents
    }

    /// Scenes the AI search runs against: the current batch scope, hidden
    /// scenes excluded — grid filters like tags deliberately don't narrow
    /// the query's reach.
    private var searchCandidates: [SceneRecord] {
        // A chosen batch may be a superseded one, which only history holds.
        guard let runFilter else { return store.scenes.filter { !$0.excluded } }
        return store.historyScenes.filter { scene in
            (scene.runID.map(runFilter.contains) ?? false) && !scene.excluded
        }
    }

    /// The AI Favorites pool: non-favorite cards currently in view (stack tops
    /// only). A multi-selection narrows the judging to just those cards.
    private var favoriteCandidates: [SceneRecord] {
        let pool = gridContents.scenes.filter { !$0.favorite && !$0.excluded }
        let selected = pool.filter { selectedSceneIDs.contains($0.id) }
        return selected.count >= 2 ? selected : pool
    }

    @State private var tagMemo = MemoBox<Int, [String]>()

    private var allTags: [String] {
        tagMemo(store.scenesVersion) { Set(store.historyScenes.flatMap(\.tags)).sorted() }
    }

    /// Any non-default grid filter — fills the toolbar Filter icon.
    private var filtersActive: Bool {
        tagFilter != nil || sortByScore || minScore > 0 || showSequenceParts || showHidden
    }

    /// The displayed scenes as a Generate Video source. A person: filter
    /// (or framed: — the person inside the 9:16 framing) becomes the
    /// Wizard's source-people pick; any other tag rides as a content-tag
    /// constraint.
    private var generateSource: GenerateVideoSource {
        var personKeys: Set<String> = []
        var tags: [String] = []
        if let tagFilter {
            if tagFilter.hasPrefix("person:") {
                personKeys = [String(tagFilter.dropFirst("person:".count))]
            } else if tagFilter.hasPrefix("framed:") {
                personKeys = [String(tagFilter.dropFirst("framed:".count))]
            } else {
                tags = [tagFilter]
            }
        }
        return .scenes(gridContents.scenes, personKeys: personKeys, tags: tags)
    }

    var body: some View {
        // Filter once per body pass — the subtitle and grid share the result.
        let contents = gridContents
        let filtered = contents.scenes
        // Takes tucked behind stack cards, so the subtitle can say how many
        // scenes the grouped grid really covers.
        let stackedAway = contents.stacks.values.reduce(0) { $0 + $1.count - 1 }
        HSplitView {
            fileList
                .rememberedPaneWidth("pane.scenes.batches", min: 220, initial: 260, max: 340)
                .frame(maxHeight: .infinity)
            VStack(spacing: 0) {
                if let aiMatches {
                    aiSearchBanner(aiMatches)
                    Divider()
                }
                if hasFilterChips {
                    filterChipRow
                    Divider()
                }
                let selection = orderedSelection(in: filtered)
                if selection.count > 1 {
                    selectionBar(selection, in: filtered)
                    Divider()
                }
                sceneGrid(contents)
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenTitle("Scenes", subtitle: selectedSceneIDs.count > 1 ? "\(selectedSceneIDs.count) of \(filtered.count) scenes selected" : favoritesOnly ? "\(filtered.count) favorite scenes" : stackedAway > 0 ? "\(filtered.count) moments — \(filtered.count + stackedAway) scenes" : "\(filtered.count) scenes")
        .askAI(ScenesAssistant(), pageState: assistantState(contents))
        .onAssistantCommand("scenes.") { runAssistantCommand($0, contents: contents) }
        .background {
            if pageVisible {
                Color.clear.searchable(text: $searchText, prompt: "Filter by file or tag")
            }
        }
        .toolbar {
            if pageVisible {
                ToolbarItem {
                    Toggle("Favorites", isOn: $favoritesOnly)
                        .toggleStyle(.button)
                        .help("Show only favorite scenes")
                }
                if let run = selectedRun {
                    ToolbarItem {
                        Button {
                            infoRun = run
                        } label: {
                            ToolbarBubbleLabel(text: "Analyze Batch Info", systemImage: "info.circle")
                        }
                        .help("All parameters and instructions used for this analyze batch")
                    }
                }
                if let runs = comparableRuns {
                    ToolbarItem {
                        Button {
                            compare(runs)
                        } label: {
                            ToolbarBubbleLabel(text: "Compare \(runs.count) Batches", systemImage: "rectangle.split.2x1")
                        }
                        .help("Put the selected analyze batches side by side: where they cut scenes, what each found, blind grading of the scenes only one found, and Keep or Merge")
                    }
                }
                ToolbarItem {
                    Button {
                        showAskSheet = true
                    } label: {
                        ToolbarBubbleLabel(text: "Ask", systemImage: "sparkle.magnifyingglass")
                    }
                    .disabled(searchCandidates.isEmpty)
                    .help("Describe a moment in plain language — the AI reads every scene's story, tags, and people and filters the grid to the matches, best first")
                }
                ToolbarItem {
                    Menu {
                        Picker("Tag", selection: $tagFilter) {
                            Text("All Tags").tag(String?.none)
                            ForEach(allTags.filter { !isPersonTag($0) }, id: \.self) { tag in
                                Text(tag).tag(String?.some(tag))
                            }
                        }
                        .pickerStyle(.menu)
                        let personTags = allTags.filter(isPersonTag)
                        if !personTags.isEmpty {
                            Picker("Person", selection: $tagFilter) {
                                Text("Anyone").tag(String?.none)
                                ForEach(personTags.sorted { tagLabel($0) < tagLabel($1) }, id: \.self) { tag in
                                    Text(tagLabel(tag)).tag(String?.some(tag))
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        Picker("Order", selection: $sortByScore) {
                            Label("By time", systemImage: "clock").tag(false)
                            Label("Top scored", systemImage: "star").tag(true)
                        }
                        Picker("Minimum score", selection: $minScore) {
                            Text("All scores").tag(0.0)
                            Text("Score ≥ 5").tag(5.0)
                            Text("Score ≥ 7").tag(7.0)
                        }
                        Divider()
                        SceneStackLevelPicker()
                        Toggle("Show Sequence Actions", isOn: $showSequenceParts)
                        Toggle("Show Hidden Scenes", isOn: $showHidden)
                        if filtersActive {
                            Divider()
                            Button("Reset Filters", action: clearFilters)
                        }
                    } label: {
                        ToolbarBubbleLabel(
                            text: "Filter",
                            systemImage: filtersActive ? "line.3.horizontal.decrease.circle.fill"
                                                       : "line.3.horizontal.decrease.circle")
                    }
                    .help("Filter and order the grid: tag, entertainment score, similar-scene grouping, sequence actions, hidden scenes. The icon fills when a filter is active.")
                }
                ToolbarItem {
                    Button {
                        showAIFavorites = true
                    } label: {
                        ToolbarBubbleLabel(text: "AI Favorites", systemImage: "checkmark.seal")
                    }
                    .disabled(favoriteCandidates.isEmpty)
                    .help("The AI judges the non-favorite scenes in view against your taste rubric and grading history and proposes keepers for the Favorites — every pick reviewed before applying. Select 2+ scenes to judge just those.")
                }
                ToolbarItem {
                    Button {
                        showGenerateSheet = true
                    } label: {
                        ToolbarBubbleLabel(text: "Generate Video", systemImage: "wand.and.stars")
                    }
                    .disabled(filtered.isEmpty)
                    .help("Describe a video to create from the displayed scenes — the current analyze batch, tag, and search filters carry into the AI Wizard")
                }
            }
        }
        .sheet(isPresented: $showGenerateSheet) {
            GenerateVideoSheet(source: generateSource)
        }
        .sheet(isPresented: $showAskSheet) {
            SceneSearchSheet(candidates: searchCandidates,
                context: SceneSearchContext(runIDs: selectedRunIDs, tag: tagFilter, text: searchText,
                    minimumScore: minScore, showHidden: showHidden, favoritesOnly: favoritesOnly))
        }
        .sheet(isPresented: $showAIFavorites) {
            AIFavoritesSheet(candidates: favoriteCandidates)
        }
        .sheet(item: $transcriptVideo) { video in
            TranscriptSheet(video: video)
        }
        .sheet(item: $infoRun) { run in
            BatchInfoSheet(run: run)
        }
        .sheet(item: $compareRequest) { request in
            CompareBatchesSheet(runs: request.runs, video: request.video)
        }
        .sheet(item: $editingScene) { scene in
            SceneEditSheet(sceneID: scene.id)
        }
        .sheet(item: $previewScene) { scene in
            PlayerSheet(url: scene.videoURL, transcriptVideoID: scene.videoID,
                        title: "\(scene.videoFilename)  \(scene.startTime.timecode)–\(scene.endTime.timecode)",
                        startTime: scene.startTime, endTime: scene.endTime)
        }
        .onAppear { restoreProjectState() }
        .onChange(of: store.activeRunIDs) { old, new in
            if selectedRunIDs.isEmpty || selectedRunIDs == old { selectedRunIDs = new }
        }
        .onChange(of: store.projectStateVersion) { aiMatches = nil; restoreProjectState(); applySearchResult() }
        .onChange(of: searchJob, initial: true) { applySearchResult() }
        .onChange(of: persistedSceneState) { saveProjectState() }
    }

    // MARK: - Ask AI

    /// What Ask AI reads from this page (ScenesAssistant): the grid's
    /// filters, sort, selection and counts.
    private func assistantState(_ contents: GridContents) -> AssistantPageState {
        let scenes = store.scenes
        return AssistantPageState(
            counts: ["scenes": scenes.count, "visible": contents.scenes.count,
                     "favorites": scenes.count(where: \.favorite), "scored": scenes.count { $0.score != nil },
                     "hidden": scenes.count(where: \.excluded), "selected": selectedSceneIDs.count,
                     "batches": selectedRunIDs.count, "favoriteCandidates": favoriteCandidates.count],
            flags: ["favoritesOnly": favoritesOnly, "showHidden": showHidden, "sortByScore": sortByScore,
                    "filtersActive": filtersActive, "aiSearch": aiMatches != nil],
            values: ["tag": tagFilter ?? "", "search": searchText],
            selection: contents.scenes.filter { selectedSceneIDs.contains($0.id) }
                .map { "\($0.videoFilename) \($0.startTime.timecode)" })
    }

    private func runAssistantCommand(_ command: AssistantCommand, contents: GridContents) {
        // "Sort by score and clear the filters": Clear runs first so the
        // answer's settings patch is what stays, not wiped by the clear.
        if command.actionID == "scenes.filters.clear" {
            clearFilters()
            applyAssistantSettings(command.settings)
            return
        }
        // Otherwise the patch lands before the action, which then sees it.
        applyAssistantSettings(command.settings)
        switch command.actionID {
        case "scenes.favorites.ai": if !favoriteCandidates.isEmpty { showAIFavorites = true }
        case "scenes.search":
            if let query = command.text, !query.isEmpty, !searchCandidates.isEmpty {
                SceneSearchSheet.start(query: query, candidates: searchCandidates,
                    context: SceneSearchContext(runIDs: selectedRunIDs, tag: tagFilter, text: searchText,
                        minimumScore: minScore, showHidden: showHidden, favoritesOnly: favoritesOnly),
                    provider: nil, model: nil, store: store)
            } else {
                showAskSheet = true
            }
        case "scenes.sort.score": sortByScore = true
        case "scenes.generate": if !contents.scenes.isEmpty { showGenerateSheet = true }
        default: break
        }
    }

    /// Ask AI settings patch (ScenesAssistant.settings).
    private func applyAssistantSettings(_ settings: [String: String]?) {
        for (key, value) in settings ?? [:] {
            switch key {
            case "favoritesOnly": favoritesOnly = value == AssistantSetting.true
            case "sortByScore": sortByScore = value == AssistantSetting.true
            case "tagFilter": tagFilter = value == ScenesAssistant.anyTag || value.isEmpty ? nil : value
            case "searchText": searchText = value
            default: break
            }
        }
    }

    /// Ask AI "Clear filters": every grid filter and the score sort off.
    private func clearFilters() {
        tagFilter = nil
        sortByScore = false
        minScore = 0
        showSequenceParts = false
        showHidden = false
        favoritesOnly = false
        searchText = ""
        aiMatches = nil
    }

    private var searchJob: AppJob? {
        store.jobs.latestFinished(.sceneSearch, projectID: store.activeProjectID)
    }

    private func applySearchResult() {
        guard !store.isLoadingProject, let job = searchJob, !job.reviewed,
              case let .sceneSearch(query, ids, provenance, context) = job.result else { return }
        selectedRunIDs = context.runIDs
        tagFilter = context.tag
        searchText = context.text
        minScore = context.minimumScore
        showHidden = context.showHidden
        favoritesOnly = context.favoritesOnly
        aiMatches = (query, ids, provenance ?? .local(technique: "keyword-match"))
        selectedSceneIDs = []
        store.jobs.markReviewed(job.id)
    }

    /// Strip above the grid while an AI search filters it — says what was
    /// asked and clears back to the full grid.
    private func aiSearchBanner(_ match: (query: String, ids: [Int64], provenance: AIProvenance)) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle.magnifyingglass")
                .foregroundStyle(.secondary)
            Text("AI search: “\(match.query)”")
                .font(.callout)
                .lineLimit(1)
            AIInfoButton(provenance: match.provenance, style: .model, role: "Ranked by")
            Spacer()
            Button("Clear") { aiMatches = nil }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var fileList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Filter by name", text: $batchNameQuery)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1)
                if !batchNameQuery.isEmpty {
                    Button("Clear name filter", systemImage: "xmark.circle.fill") {
                        batchNameQuery = ""
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .help("Show only the Analyze Batches whose name or video name contains this text")
            Divider()
            batchList
        }
    }

    /// Batches matching the name filter; every batch when it is empty.
    private var filteredRuns: [AnalysisRun] {
        let query = batchNameQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.localAnalysisRuns }
        return store.localAnalysisRuns.filter { run in
            run.name.localizedStandardContains(query)
                || run.videoURL.lastPathComponent.localizedStandardContains(query)
        }
    }

    private var batchList: some View {
        List(selection: $selectedRunIDs) {
            Section("Analyze Batches") {
                HStack {
                    Image(systemName: "square.grid.3x3")
                        .frame(width: 20)
                    Text("All batches (\(store.localAnalysisRuns.count))")
                    Spacer()
                    Text("\(store.historyScenes.count)")
                        .foregroundStyle(.secondary)
                }
                .tag(Self.allBatchesID)
                ForEach(SceneBatchFilter.allCases, id: \.self) { filter in
                    HStack {
                        Image(systemName: filter.systemImage)
                            .frame(width: 20)
                        Text(filter.title)
                        Spacer()
                        Text("\(sceneCount(for: filter))")
                            .foregroundStyle(.secondary)
                    }
                    .tag(filter.id)
                    .help(filter.help)
                }
                if filteredRuns.isEmpty {
                    Text("No batches match \u{201C}\(batchNameQuery)\u{201D}")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .selectionDisabled()
                }
                ForEach(filteredRuns) { run in
                    HStack {
                        Image(systemName: "sparkles.rectangle.stack")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading) {
                            Text(run.name)
                                .lineLimit(2)
                            if store.activeRunIDs.contains(run.id) {
                                Text("Active · \(store.activeLayer(videoID: run.videoID).reason)")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            if !run.instructions.isEmpty {
                                Text(run.instructions)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        AIInfoButton(run: run)
                        Text("\(run.sceneCount)")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                    }
                    .tag(run.id)
                    .help(batchTooltip(run))
                    .contextMenu {
                        Button("Analyze Batch Info…") {
                            infoRun = run
                        }
                        Button("Rename…") {
                            renameText = run.name
                            renamingRun = run
                        }
                        Button("Delete Analyze Batch…", role: .destructive) {
                            store.prepareBatchDeletion { deletingRuns = [run] }
                        }
                        // Right-clicking inside a multi-selection offers the
                        // whole selection; Delete (⌫) does the same.
                        if selectedRunIDs.contains(run.id), selectedRuns.count > 1 {
                            Button("Delete \(selectedRuns.count) Selected Analyze Batches…", role: .destructive) {
                                store.prepareBatchDeletion { deletingRuns = selectedRuns }
                            }
                        }
                        if selectedRunIDs.contains(run.id), let runs = comparableRuns {
                            Divider()
                            Button("Compare \(runs.count) Selected Analyze Batches…") { compare(runs) }
                        } else if let sibling = store.analysisRuns.first(where: { $0.videoID == run.videoID && $0.id != run.id }) {
                            Divider()
                            Button("Compare with \"\(sibling.name)\"…") { compare([run, sibling]) }
                        }
                        Divider()
                        Button("Transcript…") {
                            transcriptVideo = store.videos.first { $0.id == run.videoID }
                        }
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([run.videoURL])
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onDeleteCommand {
            let runs = selectedRuns
            if !runs.isEmpty { store.prepareBatchDeletion { deletingRuns = runs } }
        }
        .alert("Rename Analyze Batch", isPresented: Binding(
            get: { renamingRun != nil },
            set: { if !$0 { renamingRun = nil } })
        ) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let run = renamingRun { store.renameAnalysisRun(run, to: renameText) }
                renamingRun = nil
            }
            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) { renamingRun = nil }
        }
        .confirmationDialog(
            deletingRuns.count == 1
                ? "Delete “\(deletingRuns.first?.name ?? "")”?"
                : "Delete \(deletingRuns.count) analyze batches?",
            isPresented: Binding(get: { !deletingRuns.isEmpty },
                                 set: { if !$0 { deletingRuns = [] } })
        ) {
            Button(deletingRuns.count == 1 ? "Delete Analyze Batch" : "Delete \(deletingRuns.count) Analyze Batches",
                   role: .destructive) {
                for run in deletingRuns {
                    selectedRunIDs.remove(run.id)
                    store.deleteAnalysisRun(run)
                }
                deletingRuns = []
            }
            Button("Cancel", role: .cancel) { deletingRuns = [] }
        } message: {
            Text(store.batchDeletionMessage(deletingRuns))
        }
    }

    private func batchTooltip(_ run: AnalysisRun) -> String {
        var lines = ["Analyzed \(run.createdAt ?? "—")"]
        if let provenance = run.provenance { lines.append("Model: \(provenance.shortLabel)") }
        if !run.instructions.isEmpty { lines.append("Instructions: \(run.instructions)") }
        return lines.joined(separator: "\n")
    }

    /// Whether the chosen batch rows hold any scene at all, before filters.
    private var selectionHasScenes: Bool {
        guard let runFilter else { return !store.historyScenes.isEmpty }
        return store.historyScenes.contains { $0.runID.map(runFilter.contains) ?? false }
    }

    private func sceneGrid(_ contents: GridContents) -> some View {
        let filtered = contents.scenes
        return Group {
            if filtered.isEmpty && store.historyScenes.isEmpty {
                ContentUnavailableView {
                    Label("No Scenes Yet", systemImage: "square.grid.3x3")
                } description: {
                    Text("Run analysis on your source videos to detect scenes.")
                } actions: {
                    Button("Open Sources") { store.requestedSection = .analyze }
                        .buttonStyle(.borderedProminent)
                }
            } else if filtered.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Scenes", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text(selectionHasScenes
                         ? "The search or filters hide every scene in these batches."
                         : "The selected batches have no scenes.")
                } actions: {
                    Button("Clear Filters") {
                        clearFilters()
                        // Batch rows with no scenes give way to the active batches.
                        if !selectionHasScenes { selectedRunIDs = store.activeRunIDs }
                    }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: Theme.spaceM, alignment: .top)], spacing: Theme.spaceM) {
                            ForEach(filtered) { scene in
                                gridCard(scene, in: contents)
                                    .id(scene.id)
                            }
                        }
                        .padding()
                        .scrollTargetLayout()
                        // Column count feeds ↑/↓ keyboard movement.
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                            gridColumns = max(1, Int((width - 32 + Theme.spaceM) / (180 + Theme.spaceM)))
                        }
                    }
                    .scrollPosition(id: Binding(
                        get: { store.sceneScrollID },
                        set: { store.sceneScrollID = $0 }
                    ))
                    .focusable()
                    // The system ring would wrap the whole scroll view; this
                    // thinner one still tells the grid's keys (⌫ hides
                    // scenes) from the batch list's (⌫ deletes a batch).
                    .focusEffectDisabled()
                    .overlay {
                        if gridFocused {
                            RoundedRectangle(cornerRadius: Theme.cardRadius)
                                .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 2)
                                .padding(2)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .focused($gridFocused)
                    .onMoveCommand { direction in
                        moveSelection(direction, in: filtered, proxy: proxy)
                    }
                    .onExitCommand {
                        selectedSceneIDs = []
                        selectionAnchorID = nil
                    }
                    .onDeleteCommand {
                        bulkSetHidden(in: filtered)
                    }
                    .onKeyPress(phases: .down) { press in
                        handleKey(press, in: filtered)
                    }
                }
            }
        }
    }

    private struct PersistedSceneState: Equatable {
        var runSelection: Set<Int64>
        var sceneSelection: Set<Int64>
        var tagFilter: String?
        var searchText: String
        var showHidden: Bool
        var sortByScore: Bool
        var minimumScore: Double
        var showSequenceParts: Bool
        var favoritesOnly: Bool
    }

    private var persistedSceneState: PersistedSceneState {
        PersistedSceneState(
            runSelection: selectedRunIDs,
            sceneSelection: selectedSceneIDs,
            tagFilter: tagFilter,
            searchText: searchText,
            showHidden: showHidden,
            sortByScore: sortByScore,
            minimumScore: minScore,
            showSequenceParts: showSequenceParts,
            favoritesOnly: favoritesOnly
        )
    }

    private func saveProjectState() {
        // While a project loads, the local state is the previous project's.
        guard !store.isLoadingProject else { return }
        store.sceneRunSelection = selectedRunIDs
        store.sceneSelection = selectedSceneIDs
        store.sceneTagFilter = tagFilter
        store.sceneSearchText = searchText
        store.sceneShowHidden = showHidden
        store.sceneSortByScore = sortByScore
        store.sceneMinimumScore = minScore
        store.sceneShowSequenceParts = showSequenceParts
        store.sceneFavoritesOnly = favoritesOnly
    }

    private func restoreProjectState() {
        let builtIn = Set(SceneBatchFilter.allCases.map(\.id)).union([Self.allBatchesID])
        selectedRunIDs = store.sceneRunSelection.intersection(Set(store.analysisRuns.map(\.id)).union(builtIn))
        // Recent is the default view of the Scenes screen. When the remembered
        // or default rows match no scenes (footage analyzed more than three
        // days ago), the project's active batches show instead of an empty grid.
        if selectedRunIDs.isEmpty { selectedRunIDs = [SceneBatchFilter.recent.id] }
        if !selectionHasScenes { selectedRunIDs = store.activeRunIDs }
        selectedSceneIDs = store.sceneSelection.intersection(Set(store.historyScenes.map(\.id)))
        selectionAnchorID = selectedSceneIDs.first
        tagFilter = store.sceneTagFilter
        searchText = store.sceneSearchText
        showHidden = store.sceneShowHidden
        sortByScore = store.sceneSortByScore
        minScore = store.sceneMinimumScore
        showSequenceParts = store.sceneShowSequenceParts
        favoritesOnly = store.sceneFavoritesOnly
    }

    /// One selectable grid cell: the card, its selection ring, and the
    /// click-to-select handling (⌘ toggles, ⇧ extends from the anchor).
    /// Cards fronting a stack also carry the long-press → picker popover.
    private func gridCard(_ scene: SceneRecord, in contents: GridContents) -> some View {
        let filtered = contents.scenes
        let stack = contents.stacks[scene.id]
        return SceneCard(scene: scene,
                  onTranscript: {
                      transcriptVideo = store.videos.first { $0.id == scene.videoID }
                  },
                  onEdit: { if scene.isPresent { editingScene = scene } },
                  bulkActions: selectedSceneIDs.count > 1 && selectedSceneIDs.contains(scene.id)
                      ? SceneBulkActions(
                            count: selectedSceneIDs.count,
                            grade: { score in bulkGrade(score, in: filtered) },
                            favorite: { bulkToggleFavorite(in: filtered) },
                            hide: { bulkSetHidden(in: filtered) },
                            addToBuilder: { bulkAddToBuilder(in: filtered) })
                      : nil,
                  stackMembers: stack,
                  onPickFromStack: stack != nil ? { stackPickerID = scene.id } : nil)
            .overlay {
                if selectedSceneIDs.contains(scene.id) {
                    RoundedRectangle(cornerRadius: Theme.cardRadius)
                        .strokeBorder(Color.accentColor, lineWidth: 2.5)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                handleCardClick(scene, in: filtered)
            }
            .onLongPressGesture(minimumDuration: 0.35) {
                if stack != nil { stackPickerID = scene.id }
            }
            .popover(isPresented: Binding(
                get: { stackPickerID == scene.id },
                set: { if !$0 { stackPickerID = nil } })
            ) {
                if let stack {
                    SceneStackPicker(members: stack,
                                     onPick: { pick in
                                         stackPickerID = nil
                                         store.chooseStackBest(pick, among: stack)
                                     },
                                     onPreview: { if $0.isPresent { previewScene = $0 } })
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(selectedSceneIDs.contains(scene.id) ? .isSelected : [])
            .accessibilityLabel("Select scene from \(scene.videoFilename), \(scene.startTime.timecode) to \(scene.endTime.timecode)")
            .accessibilityValue(selectedSceneIDs.contains(scene.id) ? "Selected" : "Not selected")
            .accessibilityAction(named: "Select Scene") {
                handleCardClick(scene, in: filtered)
            }
            .accessibilityActions {
                if stack != nil {
                    Button("Choose Similar Scene") { stackPickerID = scene.id }
                }
            }
    }

    // MARK: - Grid selection & keyboard triage

    /// The selection in the grid's display order.
    private func orderedSelection(in filtered: [SceneRecord]) -> [SceneRecord] {
        filtered.filter { selectedSceneIDs.contains($0.id) }
    }

    private func handleCardClick(_ scene: SceneRecord, in filtered: [SceneRecord]) {
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.command) {
            if selectedSceneIDs.contains(scene.id) {
                selectedSceneIDs.remove(scene.id)
            } else {
                selectedSceneIDs.insert(scene.id)
                selectionAnchorID = scene.id
            }
        } else if modifiers.contains(.shift), let anchor = selectionAnchorID,
                  let anchorIndex = filtered.firstIndex(where: { $0.id == anchor }),
                  let clickedIndex = filtered.firstIndex(where: { $0.id == scene.id }) {
            let range = min(anchorIndex, clickedIndex)...max(anchorIndex, clickedIndex)
            selectedSceneIDs = Set(filtered[range].map(\.id))
        } else {
            selectedSceneIDs = [scene.id]
            selectionAnchorID = scene.id
        }
        gridFocused = true
    }

    private func moveSelection(_ direction: MoveCommandDirection,
                               in filtered: [SceneRecord], proxy: ScrollViewProxy) {
        guard !filtered.isEmpty else { return }
        let current = selectionAnchorID.flatMap { id in
            filtered.firstIndex(where: { $0.id == id })
        }
        var next: Int
        switch (current, direction) {
        case (nil, _): next = 0
        case (let index?, .left): next = max(0, index - 1)
        case (let index?, .right): next = min(filtered.count - 1, index + 1)
        case (let index?, .up): next = index - gridColumns >= 0 ? index - gridColumns : index
        case (let index?, .down): next = index + gridColumns < filtered.count ? index + gridColumns : index
        @unknown default: return
        }
        let target = filtered[next]
        if NSEvent.modifierFlags.contains(.shift), let index = current {
            // ⇧-arrows extend from the current position; the anchor moves so
            // repeated presses keep growing the run.
            let range = min(index, next)...max(index, next)
            selectedSceneIDs.formUnion(filtered[range].map(\.id))
        } else {
            selectedSceneIDs = [target.id]
        }
        selectionAnchorID = target.id
        withAnimation { proxy.scrollTo(target.id) }
    }

    /// Grid keys: Space previews, ⏎ opens the Edit Scene workbench, G/5 grades
    /// good, B/1 grades bad, F favorites, ⌘A selects all.
    private func handleKey(_ press: KeyPress, in filtered: [SceneRecord]) -> KeyPress.Result {
        let selection = orderedSelection(in: filtered)
        if press.modifiers.contains(.command) {
            if press.characters == "a" {
                selectedSceneIDs = Set(filtered.map(\.id))
                selectionAnchorID = filtered.last?.id
                return .handled
            }
            return .ignored
        }
        switch press.characters {
        case " ":
            guard let scene = selection.last ?? selection.first else { return .ignored }
            guard scene.isPresent else { store.presentError(VideoRecord.notPresentReason); return .handled }
            previewScene = scene
            return .handled
        case "\r":
            guard selection.count == 1, let scene = selection.first else { return .ignored }
            guard scene.isPresent else { store.presentError(VideoRecord.notPresentReason); return .handled }
            editingScene = scene
            return .handled
        case "g", "5":
            guard !selection.isEmpty else { return .ignored }
            bulkGrade(5, in: filtered)
            return .handled
        case "b", "1":
            guard !selection.isEmpty else { return .ignored }
            bulkGrade(1, in: filtered)
            return .handled
        case "f":
            guard !selection.isEmpty else { return .ignored }
            bulkToggleFavorite(in: filtered)
            return .handled
        case "h":
            guard !selection.isEmpty else { return .ignored }
            bulkSetHidden(in: filtered)
            return .handled
        default:
            return .ignored
        }
    }

    private func bulkGrade(_ score: Int?, in filtered: [SceneRecord]) {
        let selection = orderedSelection(in: filtered)
        guard selection.allSatisfy(\.isPresent) else { store.presentError(VideoRecord.notPresentReason); return }
        guard !selection.isEmpty else { return }
        if selection.count == 1, let scene = selection.first {
            store.grade(scene, score: score)
        } else {
            store.gradeScenes(selection, score: score)
        }
    }

    private func bulkToggleFavorite(in filtered: [SceneRecord]) {
        // "Make it so" semantics: any non-favorite → favorite all.
        let selection = orderedSelection(in: filtered)
        guard selection.allSatisfy(\.isPresent) else { store.presentError(VideoRecord.notPresentReason); return }
        let makeFavorite = selection.contains { !$0.favorite }
        let changed = selection.filter { $0.favorite != makeFavorite }
        if changed.count == 1, let scene = changed.first {
            store.toggleFavorite(scene)
        } else {
            store.setScenesFavorite(changed, favorite: makeFavorite)
        }
    }

    private func bulkSetHidden(in filtered: [SceneRecord]) {
        let selection = orderedSelection(in: filtered)
        guard selection.allSatisfy(\.isPresent) else { store.presentError(VideoRecord.notPresentReason); return }
        let hide = selection.contains { !$0.excluded }
        let changed = selection.filter { $0.excluded != hide }
        if changed.count == 1, let scene = changed.first {
            store.setExcluded(scene, excluded: hide)
        } else {
            store.setScenesExcluded(changed, excluded: hide)
        }
    }

    private func bulkAddToBuilder(in filtered: [SceneRecord]) {
        store.addScenesToBuilder(orderedSelection(in: filtered))
    }

    /// "Make it so": any unmarked scene in the selection → mark them all.
    private func bulkSetBRoll(in filtered: [SceneRecord]) {
        let selection = orderedSelection(in: filtered)
        guard selection.allSatisfy(\.isPresent) else { store.presentError(VideoRecord.notPresentReason); return }
        let mark = selection.contains { !$0.isBRoll }
        store.setScenesBRoll(selection.filter { $0.isBRoll != mark }, isBRoll: mark)
    }

    // MARK: - Selection bar and filter chips

    /// Bulk actions for a multi-selection, in view whenever 2+ cards are
    /// selected, so none of them hides behind the context menu or a key.
    private func selectionBar(_ selection: [SceneRecord], in filtered: [SceneRecord]) -> some View {
        let allFavorite = selection.allSatisfy(\.favorite)
        let allHidden = selection.allSatisfy(\.excluded)
        let allBRoll = selection.allSatisfy(\.isBRoll)
        return HStack(spacing: Theme.spaceS) {
            Text("\(selection.count) selected")
                .font(.callout.weight(.semibold))
                .lineLimit(1).fixedSize()
            Divider().frame(height: 16)
            Button(allFavorite ? "Unfavorite" : "Favorite",
                   systemImage: allFavorite ? "heart.slash" : "heart") { bulkToggleFavorite(in: filtered) }
                .help(allFavorite ? "Remove the selected scenes from Favorites (F)" : "Add the selected scenes to Favorites (F)")
            Button("Good", systemImage: "hand.thumbsup") { bulkGrade(5, in: filtered) }
                .help("Grade the selected scenes good (G)")
            Button("Bad", systemImage: "hand.thumbsdown") { bulkGrade(1, in: filtered) }
                .help("Grade the selected scenes bad (B)")
            Button("Clear Grade", systemImage: "hand.raised.slash") { bulkGrade(nil, in: filtered) }
                .help("Remove the grade from the selected scenes")
            Button(allHidden ? "Unhide" : "Hide",
                   systemImage: allHidden ? "eye" : "eye.slash") { bulkSetHidden(in: filtered) }
                .help(allHidden ? "Unhide the selected scenes (H)" : "Hide the selected scenes (H)")
            Button(allBRoll ? "Remove B-roll" : "B-roll",
                   systemImage: allBRoll ? "rectangle.fill.on.rectangle.fill" : "rectangle.on.rectangle") {
                bulkSetBRoll(in: filtered)
            }
            .help(allBRoll ? "Remove the B-roll mark from the selected scenes" : "Mark the selected scenes as B-roll")
            Button("Add to Builder", systemImage: "hammer") { bulkAddToBuilder(in: filtered) }
                .help("Add the selected scenes to the open Builder timeline")
            Spacer(minLength: 0)
            Button("Deselect") {
                selectedSceneIDs = []
                selectionAnchorID = nil
            }
            .help("Clear the selection (Esc)")
        }
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
        .buttonStyle(.borderlessHover)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var hasFilterChips: Bool {
        favoritesOnly || tagFilter != nil || minScore > 0 || sortByScore
            || showSequenceParts || showHidden || !searchText.isEmpty
    }

    /// The active grid filters, each removable on its own.
    private var filterChipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.spaceXS) {
                if favoritesOnly { filterChip("Favorites") { favoritesOnly = false } }
                if !searchText.isEmpty { filterChip("\u{201C}\(searchText)\u{201D}") { searchText = "" } }
                if let tagFilter { filterChip(tagLabel(tagFilter)) { self.tagFilter = nil } }
                if minScore > 0 { filterChip("Score ≥ \(Int(minScore))") { minScore = 0 } }
                if sortByScore { filterChip("Top scored first") { sortByScore = false } }
                if showSequenceParts { filterChip("Sequence actions shown") { showSequenceParts = false } }
                if showHidden { filterChip("Hidden scenes shown") { showHidden = false } }
                Button("Clear All", action: clearFilters)
                    .controlSize(.mini)
                    .help("Turn every grid filter off")
            }
            .padding(.vertical, 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    private func filterChip(_ title: String, clear: @escaping () -> Void) -> some View {
        Button(action: clear) {
            Label(title, systemImage: "xmark")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .help("Remove the \(title) filter")
    }

    private func isPersonTag(_ tag: String) -> Bool {
        tag.hasPrefix("person:") || tag.hasPrefix("framed:")
    }

    /// A tag as people read it: person: and framed: tags show the person's name.
    private func tagLabel(_ tag: String) -> String {
        for prefix in ["person:", "framed:"] where tag.hasPrefix(prefix) {
            let name = store.people.first { $0.tag == "person:" + tag.dropFirst(prefix.count) }?.displayName
                ?? String(tag.dropFirst(prefix.count))
            return prefix == "framed:" ? "\(name) (framed)" : name
        }
        return tag
    }
}

/// Everything an analyze batch ran with — the model, sampling, transcript
/// choice, and instructions — plus a shortcut to re-run the analysis with
/// those options loaded for editing.
private struct BatchInfoSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let run: AnalysisRun

    /// Notes shown for the batch: its snapshot when recorded, else the
    /// video's current notes (older batches didn't snapshot them).
    @State private var notes: [AnalysisRunNote] = []
    @State private var notesAreFallback = false

    private var samplingLabel: String {
        run.sampleInterval > 0
            ? String(format: "Every %gs", run.sampleInterval)
            : "Automatic (1–3s by length)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(run.name)
                .font(.headline)
                .padding()

            Form {
                LabeledContent("Source video", value: run.videoFilename)
                LabeledContent("Analyzed", value: run.createdAt ?? "—")
                LabeledContent("Model") {
                    AIInfoButton(run: run)
                }
                LabeledContent("Frame sampling", value: samplingLabel)
                LabeledContent("Transcript included", value: run.hasTranscript ? "Yes" : "No")
                LabeledContent("Scenes", value: "\(run.sceneCount)")
                Section("Instructions") {
                    if run.instructions.isEmpty {
                        Text("None")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(run.instructions)
                            .textSelection(.enabled)
                    }
                }
                Section("Video notes") {
                    if notes.isEmpty {
                        Text("None")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(notes, id: \.self) { note in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(note.at.timecode)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(note.note)
                                    .textSelection(.enabled)
                            }
                        }
                        if notesAreFallback {
                            Text("This analyze batch predates note snapshots — showing the video's current notes, which may differ from what the run used.")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Button("Edit & Re-run Analysis…") {
                    dismiss()
                    store.reanalyzeBatch(run)
                }
                .help("Opens Sources with this analyze batch's options loaded into the model plan — adjust anything, then start. The result lands in a new analyze batch.")
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 440)
        .frame(minHeight: 360)
        .modalCloseButton { dismiss() }
        .task {
            if let snapshot = run.noteSnapshot {
                notes = snapshot
            } else {
                notes = await store.videoNotes(for: run.videoID)
                    .map { AnalysisRunNote(at: $0.atTime, note: $0.note) }
                notesAreFallback = !notes.isEmpty
            }
        }
    }
}

/// Actions a SceneCard offers in its context menu when it's part of a
/// multi-selection — supplied by the grid, which owns the selection.
struct SceneBulkActions {
    var count: Int
    /// nil clears the grade.
    var grade: (Int?) -> Void
    var favorite: () -> Void
    var hide: () -> Void
    var addToBuilder: () -> Void
}

struct SceneCard: View {
    @Environment(AppStore.self) private var store
    let scene: SceneRecord
    let onTranscript: () -> Void
    /// Opens the Edit Scene workbench modal (framing and trim).
    var onEdit: (() -> Void)?
    /// Present when the card sits inside a multi-selection.
    var bulkActions: SceneBulkActions?
    /// Set when this card fronts a stack of near-simultaneous takes (2+
    /// members, this scene first) — draws the stack badge and deck chrome.
    var stackMembers: [SceneRecord]?
    /// Opens the stack picker (also reachable by long-pressing the card).
    var onPickFromStack: (() -> Void)?
    @State private var hovering = false

    /// Actions broken out of this scene (it's a sequence when > 0).
    private var childCount: Int {
        store.historyScenes.count(where: { $0.parentSceneID == scene.id })
    }

    /// Takes hidden behind this card (0 when it isn't a stack).
    private var stackedCount: Int {
        max(0, (stackMembers?.count ?? 0) - 1)
    }

    /// The user's grade fills the matching thumb (good is 4 and up, bad 2 and down).
    private var gradedGood: Bool { (scene.lastGrade ?? 0) >= 4 }
    private var gradedBad: Bool { scene.lastGrade.map { $0 <= 2 } ?? false }

    var body: some View {
        if scene.isPresent {
            presentCard
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label("Not on this Mac", systemImage: "video.slash")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                Text(scene.videoFilename).font(.caption).lineLimit(1)
                Text("\(scene.startTime.timecode)–\(scene.endTime.timecode)").font(.caption.monospacedDigit())
                SceneTagLine(tags: scene.tags)
                if let narrative = scene.narrative { Text(narrative).font(.caption).textSelection(.enabled) }
                Button("Transcript", systemImage: "text.quote", action: onTranscript)
                    .lineLimit(1).fixedSize()
                if let video = store.videos.first(where: { $0.id == scene.videoID }) {
                    MissingFootageDownloadButton(video: video)
                }
            }
            .padding(Theme.spaceS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        }
    }

    private var presentCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            SceneInlinePlayer(scene: scene)
                .aspectRatio(9 / 16, contentMode: .fit)
                .sceneBlurbPanel(scene, hovering: hovering)
                .overlay(alignment: .bottomTrailing) {
                    DurationBadge(seconds: scene.duration)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 4) {
                        if let score = scene.score {
                            // Hit-testable so the tooltip shows; a click on a
                            // badge does not start the preview.
                            ScoreBadge(score: score)
                                .help(scene.narrative ?? "Entertainment score")
                        }
                        AIInfoButton(size: 11, plated: true, scene: scene)
                    }
                    .padding(6)
                }
                .overlay(alignment: .topTrailing) {
                    VStack(alignment: .trailing, spacing: 4) {
                        if scene.wide {
                            WideBadge()
                        }
                        if childCount > 0 {
                            Text("SEQ · \(childCount)")
                                .font(.badge)
                                .padding(3)
                                .background(.purple.opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.chipRadius))
                                .foregroundStyle(.white)
                                .help("A sequence broken into \(childCount) action scene(s) — show them with the Sequence Actions toggle in the Filter menu")
                        }
                        if stackedCount > 0 {
                            SceneStackBadge(count: stackedCount + 1,
                                            userPicked: scene.stackChoice,
                                            action: onPickFromStack)
                        }
                    }
                    .padding(6)
                }
                .overlay(alignment: .bottomLeading) {
                    if (scene.excitement ?? 0) >= 0.35 {
                        Image(systemName: "speaker.wave.3.fill")
                            .font(.caption2)
                            .padding(4)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(.orange)
                            .padding(6)
                            .help("The crowd reacted here — audio excitement boosted this scene's score")
                    }
                }
                .opacity(scene.excluded ? 0.4 : 1)
                .onHover { hovering = $0 }

            Text("\(scene.videoFilename)  \(scene.startTime.timecode)–\(scene.endTime.timecode)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if scene.parentSceneID != nil {
                Text("↳ part of a sequence")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if !scene.tags.isEmpty {
                SceneTagLine(tags: scene.tags)
            }

            if let narrative = scene.narrative {
                Text(narrative)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(narrative)
            }

            HStack(spacing: 8) {
                Button(scene.favorite ? "Unfavorite" : "Favorite",
                       systemImage: scene.favorite ? "heart.fill" : "heart") {
                    store.toggleFavorite(scene)
                }
                .foregroundStyle(scene.favorite ? .red : .secondary)
                .help(scene.favoriteProvenance.map { "Favorited by \($0.provider == "claude" ? "Claude Code" : $0.brand.label)" }
                      ?? (scene.favorite ? "Remove from Favorites (F)" : "Add to Favorites (F)"))
                Button("Edit Scene", systemImage: "slider.horizontal.3") { onEdit?() }
                    .help("Edit this scene's trim and framing (Return)")
                Spacer()
                Button(gradedGood ? "Clear Good Grade" : "Good Scene",
                       systemImage: gradedGood ? "hand.thumbsup.fill" : "hand.thumbsup") {
                    store.grade(scene, score: gradedGood ? nil : 5)
                }
                .foregroundStyle(gradedGood ? .green : .secondary)
                .help(gradedGood ? "Graded good. Click to clear the grade" : "Grade this scene good (G)")
                Button(gradedBad ? "Clear Bad Grade" : "Bad Scene",
                       systemImage: gradedBad ? "hand.thumbsdown.fill" : "hand.thumbsdown") {
                    store.grade(scene, score: gradedBad ? nil : 1)
                }
                .foregroundStyle(gradedBad ? .red : .secondary)
                .help(gradedBad ? "Graded bad. Click to clear the grade" : "Grade this scene bad (B)")
                Button("Transcript", systemImage: "text.quote") { onTranscript() }
                    .help("Show this scene's transcript")
                Button(scene.excluded ? "Unhide Scene" : "Hide Scene",
                       systemImage: scene.excluded ? "eye" : "eye.slash") {
                    store.setExcluded(scene, excluded: !scene.excluded)
                }
                .help("Hide or unhide this scene (H)")
                Button(scene.isBRoll ? "Remove B-roll Mark" : "Mark as B-roll",
                       systemImage: scene.isBRoll ? "rectangle.fill.on.rectangle.fill" : "rectangle.on.rectangle") {
                    store.setSceneBRoll(scene, isBRoll: !scene.isBRoll)
                }
                .foregroundStyle(scene.isBRoll ? .orange : .secondary)
                .help(scene.isBRoll ? "Marked as B-roll. Click to remove the mark" : "Mark this scene as B-roll")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderlessHover)
            .controlSize(.small)
        }
        .padding(Theme.spaceS)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .sceneStackDeck(count: stackedCount + 1)
        .contextMenu {
            if let bulk = bulkActions {
                Section("\(bulk.count) Selected Scenes") {
                    Button("Grade Good") { bulk.grade(5) }
                    Button("Grade Bad") { bulk.grade(1) }
                    Button("Clear Grade") { bulk.grade(nil) }
                    Button("Favorite / Unfavorite") { bulk.favorite() }
                        .help("Toggle Favorites for the selected scenes (F)")
                    Button("Hide / Unhide") { bulk.hide() }
                    Button("Add to Builder") { bulk.addToBuilder() }
                }
                Divider()
            }
            if let onPickFromStack {
                Button("Choose Best of \(stackedCount + 1) Similar Scenes…") {
                    onPickFromStack()
                }
                Divider()
            }
            Button(scene.favorite ? "Unfavorite" : "Favorite") { store.toggleFavorite(scene) }
                .help("Toggle this scene's favorite mark (F)")
            Button("Edit Scene") { onEdit?() }
                .help("Edit this scene's trim and framing (Return)")
            Button("Add to Builder") {
                store.addScenesToBuilder([scene])
            }
            Button(scene.isBRoll ? "Remove B-roll Mark" : "Mark as B-roll") {
                store.setSceneBRoll(scene, isBRoll: !scene.isBRoll)
            }
        }
    }
}
