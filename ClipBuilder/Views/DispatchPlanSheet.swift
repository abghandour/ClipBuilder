import AVKit
import SwiftUI

/// Which user action a dispatch plan gates.
enum DispatchOperation: String {
    case analyze
    case generate

    var title: String {
        switch self {
        case .analyze: return "Model plan for analysis"
        case .generate: return "Model plan for generation"
        }
    }

    /// AI-dispatched stages, in pipeline order.
    var aiTasks: [String] {
        switch self {
        // Tagging, the people pass, and the transcript-first grouping of a
        // podcast or interview each route on their own task, so each can
        // run on a different model.
        case .analyze: return ["analysis", "people", "exchanges"]
        // "research" is gone: the wizard now plans from the built-in MMA
        // playbook instead of an AI research call.
        case .generate: return ["wizard", "captions", "parse"]
        }
    }

    /// Stages that run on-device — shown for transparency, nothing to pick.
    /// (Analysis transcription has its own toggle + pickers in the sheet.)
    var localStages: [(label: String, detail: String)] {
        switch self {
        case .analyze:
            return [("Scene detection", "derived from the analysis tags — local")]
        case .generate:
            return [("Video assembly", "ffmpeg — runs on this Mac")]
        }
    }
}

/// An operation waiting for its model plan to be confirmed.
struct PendingDispatch: Identifiable {
    let id = UUID()
    var operation: DispatchOperation
    /// The videos an analysis run targets — drives the per-video notes panel.
    var videos: [VideoRecord] = []
    var run: () -> Void
}

/// The smart dispatcher's pre-flight sheet: which model handles each stage
/// of the operation, editable, with a "remember" checkbox that mutes the
/// prompt for this operation type (reset from Settings → AI).
struct DispatchPlanSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let operation: DispatchOperation
    var videos: [VideoRecord] = []
    let onStart: () -> Void

    private var showsNotesPanel: Bool { operation == .analyze && !videos.isEmpty }

    /// task → "provider|model" (Picker-friendly composite tag).
    @State private var choices: [String: String] = [:]
    @State private var remember = false
    // Optimistic until the async CLI check lands, so the sheet never blocks.
    @State private var availableProviders = Set(AICatalog.providers.map(\.key))

    /// Analyze runs in stages: teach identities first, then tag scenes, then
    /// (for footage that isn't already 9:16) frame them for portrait output.
    enum AnalyzeTab {
        case people
        case tags
        case framing
    }

    @State private var analyzeTab: AnalyzeTab = .people

    // Analysis-only options; persisted so muted runs keep the last values.
    @AppStorage("analysis.instructions") private var instructions = ""
    @AppStorage("analysis.sampleInterval") private var sampleInterval = 0.0   // 0 = automatic
    @AppStorage("analysis.autoBreakdown") private var autoBreakdown = false
    @AppStorage("analysis.smartSampling") private var smartSampling = true
    /// Comma-joined tags whose scenes get the breakdown pass — AppStorage
    /// can't hold a Set directly.
    @AppStorage("analysis.breakdownTags") private var breakdownTagsRaw = ""
    @AppStorage("analysis.detectPeople") private var detectPeople = true
    @AppStorage("analysis.includeTranscript") private var includeTranscript = false
    // Framing pass options: one static rect per scene by default, framed:
    // people tags on, unframed scenes letterboxed (no auto-zoom).
    @AppStorage("analysis.framingCamera") private var framingCamera = FramingService.staticCamera
    @AppStorage("analysis.framingTagPeople") private var framingTagPeople = true
    @AppStorage("analysis.autoZoomUnframed") private var autoZoomUnframed = false
    // One engine today; persisted so future engines slot in without a rekey.
    @AppStorage("analysis.transcribeEngine") private var transcribeEngine = "apple"
    @State private var savedPrompts: [SavedPrompt] = []
    @State private var showSavePrompt = false
    @State private var showManagePrompts = false
    @State private var savePromptName = ""
    @State private var showAdvancedAnalysisOptions = false
    @State private var showFramingOptions = false
    // Per-run trim (single video only) — deliberately NOT persisted: a
    // leftover range must never silently apply to another video.
    @State private var trimStart = 0.0
    @State private var trimEnd = 0.0
    // Roster selection (single video only) — also per-run, like the trim:
    // checked people can become a hard "must all be present" scene filter.
    @State private var selectedPeopleKeys: Set<String> = []
    @State private var requirePeople = false
    // Shared with the notes panel: it owns playback and draws the marker
    // boxes; the People column hosts Add Person and the marker list.
    @State private var panelVideoIndex = 0
    @State private var panelPlayer: AVPlayer?
    @State private var panelMarkers: [PersonMarker] = []
    @State private var pendingNewPersonMarker: PersonMarker?
    @State private var newPersonName = ""
    /// Set by Start. Closing the sheet any other way drops a batch's
    /// restored options ("Edit & Re-run Analysis…") so they cannot leak into
    /// the next ordinary Analyze of the same video.
    @State private var started = false

    private static let samplingChoices: [(label: String, value: Double)] = [
        ("Automatic (1–3s by length)", 0),
        ("Every 0.5s", 0.5), ("Every 1s", 1), ("Every 2s", 2),
        ("Every 3s", 3), ("Every 5s", 5), ("Every 10s", 10),
    ]

    /// The gate: every targeted video must have had people detection before
    /// tag detection may run. Read from the live store so a just-finished
    /// detect run counts immediately.
    private func peopleDone(_ video: VideoRecord) -> Bool {
        (store.videos.first { $0.id == video.id } ?? video).peopleDetectedAt != nil
    }

    private var peopleGateSatisfied: Bool {
        videos.allSatisfy(peopleDone)
    }

    /// Framing only applies to footage that isn't already 9:16 — vertical
    /// video needs no crop window.
    private var framingApplies: Bool {
        guard let video = panelVideo, video.width > 0, video.height > 0 else { return false }
        let aspect = Double(video.width) / Double(video.height)
        let vertical = 9.0 / 16.0
        return abs(aspect - vertical) / vertical > 0.02
    }

    /// Framing operates on detected scenes — tag detection must have run.
    private var framingScenes: [SceneRecord] {
        guard let video = panelVideo else { return [] }
        return store.scenes.filter { $0.videoID == video.id && !$0.excluded }
    }

    /// The video the notes panel is showing — marker controls target it.
    private var panelVideo: VideoRecord? {
        videos.isEmpty ? nil : videos[min(panelVideoIndex, videos.count - 1)]
    }

    /// The picker's LIVE model choice for a task — the people pass honors
    /// its own immediately (Start persists the analysis one for tagging).
    private func liveChoice(for task: String) -> (provider: String?, model: String?) {
        let tag = choices[task] ?? recommendedTag(for: task)
        let parts = tag.split(separator: "|", maxSplits: 1)
        guard parts.count == 2 else { return (nil, nil) }
        return (String(parts[0]), String(parts[1]))
    }
    private var analysisChoice: (provider: String?, model: String?) { liveChoice(for: "analysis") }

    private func markerColor(_ marker: PersonMarker) -> Color {
        MarkerPalette.color(at: panelMarkers.firstIndex { $0.id == marker.id } ?? 0,
                            ignored: marker.ignored)
    }

    private func markerPersonName(_ marker: PersonMarker) -> String? {
        if marker.ignored { return "Ignored" }
        return marker.personID.flatMap { id in store.people.first { $0.id == id }?.displayName }
    }

    private var copiedAnalysis: Binding<AnalysisRunSettings> {
        Binding(get: {
            AnalysisRunSettings(instructions: instructions, sampleInterval: sampleInterval,
                includeTranscript: includeTranscript, language: store.transcriptionLanguage(), detectPeople: detectPeople,
                autoZoomUnframed: autoZoomUnframed, breakdownTags: breakdownTagsRaw.split(separator: ",").map(String.init),
                smartSampling: smartSampling,
                trimRange: [trimStart, trimEnd], notes: AISettingsJSON.decode([AnalysisRunNote].self, UserDefaults.standard.string(forKey: "analysis.pastedNotes")) ?? [], provider: analysisChoice.provider, model: analysisChoice.model,
                videoPath: videos.count == 1 ? videos.first?.path : nil, sourcePeople: Array(selectedPeopleKeys), sourceProfile: store.activeProfile.profileName)
        }, set: { value in
            instructions = value.instructions; sampleInterval = value.sampleInterval
            includeTranscript = value.includeTranscript
            detectPeople = value.detectPeople
            autoZoomUnframed = value.autoZoomUnframed
            breakdownTagsRaw = value.breakdownTags.joined(separator: ","); autoBreakdown = !value.breakdownTags.isEmpty
            if let smart = value.smartSampling { smartSampling = smart }
            if let range = value.trimRange, range.count == 2 { trimStart = range[0]; trimEnd = range[1] }
            else { trimStart = 0; trimEnd = videos.first?.duration ?? 0 }
            if let provider = value.provider { choices["analysis"] = "\(provider)|\(value.model ?? "")" }
            else { choices.removeValue(forKey: "analysis") }
            selectedPeopleKeys = Set(value.sourcePeople); requirePeople = !value.sourcePeople.isEmpty

        })
    }

    var body: some View {
        VStack(spacing: 0) {
            if operation == .analyze {
                AIPasteSettingsBar(kind: .analysis, analysis: copiedAnalysis).padding()
                Toggle("Detect people during analysis", isOn: $detectPeople).padding(.horizontal)
            }
            if operation == .analyze {
                Picker("Analysis step", selection: $analyzeTab) {
                    Text("1. Identify people").tag(AnalyzeTab.people)
                    Text("2. Tag scenes").tag(AnalyzeTab.tags)
                    if framingApplies {
                        Text("3. Frame scenes").tag(AnalyzeTab.framing)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Analysis step")
                .frame(maxWidth: framingApplies ? 520 : 380)
                .padding(.top, 12)
                Text(analysisStepSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }
            HStack(alignment: .top, spacing: 0) {
                if operation == .analyze && analyzeTab == .people {
                    peopleColumn
                        .frame(width: 460)
                } else if operation == .analyze && analyzeTab == .framing {
                    framingColumn
                        .frame(width: 460)
                } else {
                    planColumn
                        .frame(width: 460)
                }
                if showsNotesPanel {
                    Divider()
                    VideoNotesPanel(videos: videos,
                                    mode: analyzeTab == .people ? .people
                                        : analyzeTab == .framing ? .framing : .tags,
                                    trimStart: $trimStart, trimEnd: $trimEnd,
                                    selectedPeopleKeys: $selectedPeopleKeys,
                                    requirePeople: $requirePeople,
                                    selectedIndex: $panelVideoIndex,
                                    player: $panelPlayer,
                                    markers: $panelMarkers)
                        .frame(width: 520)
                }
            }
        }
        .modalCloseButton { dismiss() }
        .appJobSetupPresentation()
        .task {
            availableProviders = await ModelPicker.probeAvailability(ai: store.ai)
            seedChoices()

        }
        .onDisappear {
            guard !started, operation == .analyze else { return }
            store.dropRestoredAnalysisRequests(for: videos.map(\.id))
        }
        .onAppear {
            if let video = videos.first, videos.count == 1, let request = store.restoredAnalysisRequests[video.id] {
                selectedPeopleKeys = Set(request.plan.requiredPeopleKeys)
                requirePeople = !selectedPeopleKeys.isEmpty
                trimStart = request.plan.trimRange?.first ?? 0
                trimEnd = request.plan.trimRange?.last ?? video.duration
            }
            seedChoices()
            savedPrompts = PromptStore.load()
            // Land on the tab with work left: identities first, tags once
            // every video has them.
            if operation == .analyze {
                analyzeTab = peopleGateSatisfied ? .tags : .people
            }
        }
        .alert("Save Prompt", isPresented: $showSavePrompt) {
            TextField("Name", text: $savePromptName)
            Button("Save") {
                let name = savePromptName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                savedPrompts = PromptStore.upsert(name: name, text: instructions)
                savePromptName = ""
            }
            Button("Cancel", role: .cancel) { savePromptName = "" }
        } message: {
            Text("Saving with an existing prompt's name updates that prompt.")
        }
        .sheet(isPresented: $showManagePrompts) {
            ManagePromptsSheet(prompts: $savedPrompts) { instructions = $0 }
        }
        .alert("New Person", isPresented: Binding(
            get: { pendingNewPersonMarker != nil },
            set: { if !$0 { pendingNewPersonMarker = nil; newPersonName = "" } })
        ) {
            TextField("Name", text: $newPersonName)
            Button("Create") {
                let name = newPersonName.trimmingCharacters(in: .whitespacesAndNewlines)
                if var marker = pendingNewPersonMarker, !name.isEmpty {
                    Task {
                        if let person = await store.createPerson(named: name) {
                            marker.personID = person.id
                            panelMarkers = await store.updatePersonMarker(marker)
                        }
                    }
                }
                pendingNewPersonMarker = nil
                newPersonName = ""
            }
            Button("Cancel", role: .cancel) {
                pendingNewPersonMarker = nil
                newPersonName = ""
            }
        } message: {
            Text("The person is added to the People section and this marker teaches the analyzer their face.")
        }
    }

    private var analysisStepSummary: String {
        switch analyzeTab {
        case .people:
            return "Identify people first. Scene tagging unlocks when every selected video is ready."
        case .tags:
            return "Describe the scenes in the selected footage. Framing is optional afterward."
        case .framing:
            return "Create saved Center Stage framing for wide footage."
        }
    }

    /// Drop a fresh box at the paused moment, centered-ish so it's easy to
    /// grab and fit around a person over the player on the right.
    private func addPersonMarker() {
        guard let panelPlayer, let video = panelVideo else { return }
        panelPlayer.pause()
        let seconds = panelPlayer.currentTime().seconds
        let atTime = seconds.isFinite ? max(0, (seconds * 10).rounded() / 10) : 0
        Task {
            panelMarkers = await store.addPersonMarker(videoID: video.id, at: atTime,
                                                       x: 0.35, y: 0.2, width: 0.3, height: 0.55)
        }
    }

    /// One marker: color swatch, seek-to timecode, person dropdown, delete.
    @ViewBuilder
    private func markerRow(_ marker: PersonMarker) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(markerColor(marker))
                .frame(width: 10, height: 10)
            Button {
                panelPlayer?.pause()
                panelPlayer?.seek(to: CMTime(seconds: marker.atTime, preferredTimescale: 600))
            } label: {
                Text(marker.atTime.timecode)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tint)
            }
            .buttonStyle(.borderlessHover)
            .help("Jump the player to this marker's moment")

            Menu(markerPersonName(marker) ?? "Who is this?") {
                ForEach(store.people) { person in
                    Button(person.displayName) {
                        var updated = marker
                        updated.personID = person.id
                        let wasIgnored = updated.ignored
                        updated.ignored = false
                        Task {
                            panelMarkers = await store.updatePersonMarker(updated)
                            if wasIgnored, let video = panelVideo {
                                store.markerIgnoreChanged(videoID: video.id)
                            }
                        }
                    }
                }
                if !store.people.isEmpty { Divider() }
                Button("New Person…") {
                    pendingNewPersonMarker = marker
                }
                Divider()
                Button(marker.ignored ? "Stop Ignoring" : "Ignore — exclude from the whole video") {
                    var updated = marker
                    updated.ignored = !marker.ignored
                    if updated.ignored { updated.personID = nil }
                    Task {
                        panelMarkers = await store.updatePersonMarker(updated)
                        if let video = panelVideo {
                            store.markerIgnoreChanged(videoID: video.id)
                        }
                    }
                }
                .help("The boxed person (e.g. a referee) is never framed by Center Stage and never registered or tagged by analysis — applied to this entire video")
            }
            .controlSize(.small)
            .fixedSize()

            Spacer()

            Button("Delete Marker", systemImage: "trash") {
                Task { panelMarkers = await store.deletePersonMarker(marker) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderlessHover)
            .controlSize(.small)
            .help("Delete this person marker")
        }
    }

    /// People Detection tab: per-video status + run buttons. Tagging stays
    /// locked until every targeted video has been through this.
    private var peopleColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("People detection")
                    .font(.headline)
                Text("Teach the system who is who: box and name people on the right, then run detection. Tag detection unlocks once every video here has been through it — scene tags always carry the people present.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()

            Form {
                // People detection routes on its own task, so it can use a
                // different model from tagging; runs here honor it immediately.
                ModelPicker(title: AICatalog.taskLabels["people"] ?? "people",
                            task: "people", selection: binding(for: "people"),
                            imageCapableOnly: true,
                            availableProviders: availableProviders)
                ForEach(videos) { video in
                    let done = peopleDone(video)
                    HStack {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(done ? Color.green : Color.secondary)
                        Text(video.filename)
                            .lineLimit(1)
                        Spacer()
                    }
                }
                if store.isDetectingPeople {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Detecting people…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: CGFloat(videos.count + 2) * 44 + 40)

            // Marker controls for the video showing on the right: the boxes
            // themselves are drawn (and dragged) over the player there.
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Button {
                        addPersonMarker()
                    } label: {
                        Label("Add Person", systemImage: "person.crop.rectangle.badge.plus")
                    }
                    .help("Pauses the video and drops a colored box at this moment — drag and resize it around one person on the right, then name them here. Markers are ground truth for people recognition.")
                    Spacer()
                }
                if panelMarkers.isEmpty {
                    Text("No markers yet — pause on someone and click Add Person.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(panelMarkers) { marker in
                                markerRow(marker)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal)

            Spacer(minLength: 0)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button(peopleGateSatisfied ? "Detect People Again" : "Detect People") {
                    let choice = liveChoice(for: "people")
                    // Re-running once everything is done redoes every video;
                    // otherwise only the pending ones burn model calls.
                    let targets = peopleGateSatisfied ? videos : videos.filter { !peopleDone($0) }
                    // The run is the app's, not the sheet's: it continues in
                    // the background (status bar, analysis log) and the sheet
                    // closes so the app stays usable. Reopening Analyze lands
                    // on Tags once every video has a roster.
                    store.detectPeople(in: targets, provider: choice.provider, model: choice.model)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isDetectingPeople)
                .help("Watch each video and record who appears where, using your markers as ground truth. Runs in the background: this window closes, the status bar shows progress, and tag detection unlocks once every video has been through it")
            }
            .padding()
        }
    }

    /// Everything Center Stage: how scenes get their 9:16 framing (static
    /// rect or moving camera), and whether the people inside the framing are
    /// tagged for later filtering. Local passes only — no AI cost.
    private var framingColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Framing detection")
                    .font(.headline)
                Text("Create saved Center Stage framing for detected scenes. Add a pin on the right only when you need to override the automatic framing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()

            Form {
                LabeledContent("Scenes") {
                    if framingScenes.isEmpty {
                        Text("none yet — run tag detection first")
                            .foregroundStyle(.orange)
                    } else {
                        let framed = framingScenes.count(where: { $0.centerStagePathJSON != nil })
                        Text("\(framed) of \(framingScenes.count) framed")
                        .foregroundStyle(.secondary)
                    }
                }
                DisclosureGroup("Framing options", isExpanded: $showFramingOptions) {
                    Picker("Camera movement", selection: $framingCamera) {
                        Text("Static (one rect per scene)").tag(FramingService.staticCamera)
                        Text("Smooth").tag("smooth")
                        Text("Balanced").tag("balanced")
                        Text("Fast action").tag("fast")
                    }
                    .help("Static picks one fixed 9:16 rectangle per scene. The other presets track the people and move the camera through the scene.")
                    Toggle("Tag people inside the framing", isOn: $framingTagPeople)
                    Toggle("Auto-zoom scenes without framing", isOn: $autoZoomUnframed)
                }
                if store.isDetectingFraming {
                    HStack(spacing: 6) {
                        ProgressView(value: store.framingProgress)
                        Text("Framing…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)

            Spacer(minLength: 0)

            HStack {
                Spacer()
                Button("Close") { dismiss() }
                Button(framingScenes.contains(where: { $0.centerStagePathJSON != nil })
                       ? "Refresh Center Stage" : "Create Center Stage") {
                    guard let video = panelVideo else { return }
                    let camera = framingCamera
                    let tagPeople = framingTagPeople
                    Task {
                        await store.detectFraming(video: video, camera: camera,
                                                  tagFramedPeople: tagPeople)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isDetectingFraming || framingScenes.isEmpty)
            }
            .padding()
        }
    }

    private var planColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(operation.title)
                    .font(.headline)
                Text("Ready to tag scenes with the recommended model and automatic sampling. Change the plan only when you need a different result.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()

            Form {
                if operation == .analyze {
                    LabeledContent("Plan") {
                        Text("Recommended model · automatic sampling")
                            .foregroundStyle(.secondary)
                    }
                    DisclosureGroup("Advanced analysis options", isExpanded: $showAdvancedAnalysisOptions) {
                        ForEach(operation.aiTasks, id: \.self) { task in
                            // Tagging and people detection send frames:
                            // only providers that take images are offered.
                            ModelPicker(title: AICatalog.taskLabels[task] ?? task,
                                        task: task, selection: binding(for: task),
                                        imageCapableOnly: task == "analysis" || task == "people",
                                        availableProviders: availableProviders)
                                .help(Self.taskHelp[task] ?? "")
                        }
                        Text("Video analysis tags the footage (and attributes people inside that same call). People detection is the Identify people step. Podcast exchanges groups a podcast or interview transcript into question-and-answer scenes; who is speaking is worked out on this Mac. These choices become the defaults in Settings ▸ AI ▸ Task Routing. Exchanges run for videos typed Podcast or Interview; other types get visual analysis.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if analysisChoice.provider == "gemini" {
                            Text("Gemini watches the video natively when the file is under 300 MB and no section is trimmed; otherwise sampled frames are sent.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Picker("Frame sampling", selection: $sampleInterval) {
                            ForEach(Self.samplingChoices, id: \.value) { choice in
                                Text(choice.label).tag(choice.value)
                            }
                        }
                        Toggle("Smart Sampling", isOn: $smartSampling)
                            .help("Files over \(Int(SmartSampling.minDuration / 60)) minutes are mapped in \(Int(SmartSampling.windowSeconds / 60))-minute sections sampled every \(Int(SmartSampling.coarseInterval))s, then only the action gets a frame-by-frame pass. Podcasts and interviews skip the dense pass.")
                        if smartSampling {
                            Text("Long files: a quick map of every section first, then a close look only where the action is. Talk formats stop after the map.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Toggle("Break down tagged scenes into sub-scenes", isOn: $autoBreakdown)
                        if autoBreakdown {
                            breakdownTagRows
                        }
                        transcriptionRows
                    }
                } else {
                    ForEach(operation.aiTasks, id: \.self) { task in
                        ModelPicker(title: AICatalog.taskLabels[task] ?? task,
                                    task: task, selection: binding(for: task),
                                    availableProviders: availableProviders)
                    }
                }
                ForEach(operation.localStages, id: \.label) { stage in
                    LabeledContent(stage.label) {
                        Text(stage.detail)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: CGFloat(operation.localStages.count + 2) * 44 + 60
                   + (operation == .analyze && showAdvancedAnalysisOptions
                      ? (includeTranscript ? 176 : 88) + (autoBreakdown ? 160 : 0) + (smartSampling ? 72 : 44) + 132
                      : 0))

            if operation == .analyze && showAdvancedAnalysisOptions {
                instructionsSection
                    .padding(.horizontal)
            }

            VStack(alignment: .leading, spacing: 10) {
                // Analysis always shows this plan — remembering applies to
                // generation only.
                if operation == .generate {
                    Toggle("Remember these choices and don't ask again", isOn: $remember)
                    Text("You can reset the dispatcher's choices and re-enable this prompt in Settings → AI.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                if operation == .analyze && !peopleGateSatisfied {
                    Label("Run people detection first — every video needs it before tag detection.",
                          systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                    Button(operation == .analyze ? "Analyze Scenes" : "Generate Video") { start() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        // Analyze would not start while another run is going.
                        .disabled(operation == .analyze && (!peopleGateSatisfied || store.isAnalyzing))
                }
            }
            .padding()
        }
    }

    /// The trim range to hand to the run; nil when the handles still span
    /// the whole video (= no trim).
    private var trimRange: (start: Double, end: Double)? {
        // Fine-trim is a single-video concept — the engine ignores it on
        // multi-video runs, so don't persist one that would never apply.
        guard videos.count == 1, let video = videos.first, trimEnd > trimStart else { return nil }
        if trimStart <= 0.05, trimEnd >= video.duration - 0.05 { return nil }
        return (max(0, trimStart), min(video.duration, trimEnd))
    }

    private var selectedBreakdownTags: Set<String> {
        Set(breakdownTagsRaw.split(separator: ",").map(String.init))
    }

    private func breakdownBinding(for tag: String) -> Binding<Bool> {
        Binding(get: { selectedBreakdownTags.contains(tag) },
                set: { on in
                    var tags = selectedBreakdownTags
                    if on { tags.insert(tag) } else { tags.remove(tag) }
                    breakdownTagsRaw = tags.sorted().joined(separator: ",")
                })
    }

    /// Which tags mark a scene for the breakdown pass, from the profile's
    /// tag vocabulary. The picks persist between runs.
    @ViewBuilder
    private var breakdownTagRows: some View {
        let vocabulary = Array(Set(store.activeProfile.effectiveTags.values.flatMap { $0 })).sorted()
        if vocabulary.isEmpty {
            Text("This profile has no tag vocabulary yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(vocabulary, id: \.self) { tag in
                        Toggle(tag, isOn: breakdownBinding(for: tag))
                            .toggleStyle(.checkbox)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 120)
            Text("Scenes at least \(Int(Analyzer.minBreakdownDuration))s long carrying any checked tag are broken down into their individual actions.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Optional per-run transcription: one engine today (Apple's on-device
    /// SpeechAnalyzer), using the active project's resolved languages.
    @ViewBuilder
    private var transcriptionRows: some View {
        Toggle("Include transcript", isOn: $includeTranscript)
            .help("Transcribe each video's audio after tagging. Videos that already have a transcript reuse it.")
        if includeTranscript {
            Picker("Transcription model", selection: $transcribeEngine) {
                Text("Apple SpeechAnalyzer — runs on this Mac").tag("apple")
            }
            LabeledContent("Language", value: store.transcriptionLanguage().isEmpty ? "Auto-detect (project languages)" : DubLanguageChoices.name(store.transcriptionLanguage()))
            Text("Change spoken languages using Languages on the project or Sources page.")
                .font(.caption).foregroundStyle(.secondary)
            // The transcript tools' automatic parts, decided here as well
            // as in Settings (the same stored values).
            Picker("Detected cuts", selection: cleanupCutPolicyBinding) {
                ForEach(CleanupCutPolicy.allCases) { policy in
                    Text(policy.label).tag(policy)
                }
            }
            .help(store.editingDefaults.podcast.cleanupCutPolicy.help)
            Picker("Translate captions", selection: autoTranslateBinding) {
                Text("Only when asked").tag("")
                Text("Português (Brasil)").tag("pt-BR")
                Text("English (United States)").tag("en-US")
            }
            .help("Translate the transcript to this language on the Mac as soon as it lands")
        }
    }

    private var cleanupCutPolicyBinding: Binding<CleanupCutPolicy> {
        store.editingBinding(\.podcast.cleanupCutPolicy)
    }

    private var autoTranslateBinding: Binding<String> {
        store.editingBinding(\.podcast.autoTranslateLanguage)
    }

    /// Named people from the registry — quick-insert hard filters into
    /// the instructions without retyping names.
    private var namedPeople: [PersonRecord] {
        store.people.filter { !$0.name.isEmpty }
    }

    private func appendInstruction(_ line: String) {
        instructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? line
            : instructions.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" + line
    }

    /// Optional footage context injected into the analysis prompt as
    /// highest-priority guidance, with a named history for reuse.
    private var instructionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                // Not `SectionLabel`: that one is fixed-size, and with the two
                // menus beside it the row outgrew the 460 pt column, which then
                // centred its widest child and pushed the whole plan off the
                // sheet's left edge.
                Text("Generic instructions — apply to every video (optional)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                Spacer(minLength: Theme.spaceS)
                if !namedPeople.isEmpty {
                    Menu("People") {
                        ForEach(namedPeople) { person in
                            Menu(person.name) {
                                Button("Only include scenes with \(person.name)") {
                                    appendInstruction("Only include scenes featuring \"\(person.name)\" — omit every range where they are not clearly present.")
                                }
                                Button("Focus on \(person.name)") {
                                    appendInstruction("Focus on \"\(person.name)\" — prioritize moments where they are the main action.")
                                }
                            }
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .help("Insert an instruction referencing a person from the People section")
                }
                Menu("History") {
                    ForEach(savedPrompts) { prompt in
                        Button(prompt.name) { instructions = prompt.text }
                    }
                    if !savedPrompts.isEmpty { Divider() }
                    Button("Save Current As…") { showSavePrompt = true }
                        .disabled(instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Manage Prompts…") { showManagePrompts = true }
                        .disabled(savedPrompts.isEmpty)
                }
                .controlSize(.small)
                .fixedSize()
            }
            TextEditor(text: $instructions)
                .font(.body)
                .frame(height: 64)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            Text("Context the model can't see — e.g. “focus on the athlete in black”, “this is a seminar recording; tag technique demos”. Applies to every analysis run until cleared.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Choices

    private func binding(for task: String) -> Binding<String> {
        Binding(get: { choices[task] ?? recommendedTag(for: task) },
                set: { choices[task] = $0 })
    }

    /// What automatic dispatch would run — used to pre-seed the pickers.
    private func recommendedTag(for task: String) -> String {
        ModelPicker.bestAvailableTag(for: task, available: availableProviders)
    }

    /// Current effective choice: local override, then team recommendation,
    /// otherwise the available catalog recommendation.
    private func seedChoices() {
        guard choices.isEmpty else { return }
        let config = store.effectiveAIConfig
        for task in operation.aiTasks {
            if videos.count == 1, let id = videos.first?.id,
               let route = store.restoredAnalysisRequests[id]?.routing[task]?.first {
                choices[task] = "\(route.provider)|\(route.model ?? "")"
            } else if let provider = config.tasks[task] {
                let model = config.taskModels[task]
                    ?? config.providers[provider]?.model
                    ?? AICatalog.provider(provider)?.defaultModel ?? ""
                choices[task] = "\(provider)|\(model)"
            } else {
                choices[task] = recommendedTag(for: task)
            }
        }
    }

    /// What each model choice on the Tag scenes step is used for.
    static let taskHelp: [String: String] = [
        "analysis": "Tags the footage; people seen in those frames are attributed in the same call.",
        "people": "The Identify people step: who appears where, with portraits. Also used when Detect People runs on its own.",
        "exchanges": "Podcasts and interviews: groups the transcript into question-and-answer scenes with a title and a summary each. Who is speaking is tracked on this Mac, no model involved.",
    ]

    private func start() {
        // One-shot hand-off: the analyze run consumes and clears these.
        if let range = trimRange {
            UserDefaults.standard.set(range.start, forKey: "analysis.trimStart")
            UserDefaults.standard.set(range.end, forKey: "analysis.trimEnd")
        } else {
            UserDefaults.standard.removeObject(forKey: "analysis.trimStart")
            UserDefaults.standard.removeObject(forKey: "analysis.trimEnd")
        }
        if requirePeople, !selectedPeopleKeys.isEmpty {
            UserDefaults.standard.set(selectedPeopleKeys.sorted().joined(separator: ","),
                                      forKey: "analysis.requiredPeople")
        } else {
            UserDefaults.standard.removeObject(forKey: "analysis.requiredPeople")
        }
        for task in operation.aiTasks {
            let tag = choices[task] ?? recommendedTag(for: task)
            let parts = tag.split(separator: "|", maxSplits: 1)
            guard parts.count == 2 else { continue }
            store.settings.ai.tasks[task] = String(parts[0])
            store.settings.ai.taskModels[task] = String(parts[1])
            if videos.count == 1, let id = videos.first?.id, var request = store.restoredAnalysisRequests[id] {
                let route = AnalysisRequest.Route(provider: String(parts[0]), model: String(parts[1]))
                request.routing[task] = [route] + (request.routing[task] ?? []).filter { $0.provider != route.provider }
                store.restoredAnalysisRequests[id] = request
            }
        }
        if remember, !store.settings.ai.mutedDispatchPlans.contains(operation.rawValue) {
            store.settings.ai.mutedDispatchPlans.append(operation.rawValue)
        }
        store.saveSettings()
        started = true
        dismiss()
        onStart()
    }
}

/// Edit the saved analysis prompts: rename inline, load one into the
/// editor, or delete. Changes persist immediately.
private struct ManagePromptsSheet: View {
    @Binding var prompts: [SavedPrompt]
    let onLoad: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Saved Prompts")
                .font(.headline)
                .padding()
            List {
                ForEach($prompts) { $prompt in
                    HStack {
                        TextField("Name", text: $prompt.name)
                            .textFieldStyle(.plain)
                            .onSubmit { PromptStore.save(prompts) }
                        Spacer()
                        Button("Load") {
                            onLoad(prompt.text)
                            dismiss()
                        }
                        .controlSize(.small)
                        Button("Delete Prompt", systemImage: "trash") {
                            prompts.removeAll { $0.id == prompt.id }
                            PromptStore.save(prompts)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderlessHover)
                        .controlSize(.small)
                        .help("Delete this saved prompt")
                    }
                    .help(prompt.text)
                }
            }
            .frame(minHeight: 180)
            HStack {
                Spacer()
                Button("Done") {
                    PromptStore.save(prompts)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 380)
        .modalCloseButton { dismiss() }
    }
}

/// Per-video, timestamped notes: scrub the footage, pause anywhere, and
/// note what the analyzer should know about that moment. Notes persist on
/// the video until deleted and are injected into its analysis prompt.
private struct VideoNotesPanel: View {
    /// Which analyze tab drives the panel: People (markers + roster), Tags
    /// (section trim, required people, notes), or Framing (the adjustable
    /// 9:16 camera rectangle + pinned hints).
    enum PanelMode {
        case people
        case tags
        case framing
    }

    @Environment(AppStore.self) private var store
    let videos: [VideoRecord]
    var mode: PanelMode = .tags
    /// Section-to-analyze trim selector, rendered under the video so
    /// scrubbing it drives this panel's player. Defaults to the full video.
    @Binding var trimStart: Double
    @Binding var trimEnd: Double
    /// Roster checks + the "everyone checked must be in every scene" flag.
    @Binding var selectedPeopleKeys: Set<String>
    @Binding var requirePeople: Bool
    // Shared with the sheet's People column, which hosts the Add Person
    // button and marker list while this panel draws the boxes.
    @Binding var selectedIndex: Int
    @Binding var player: AVPlayer?
    @Binding var markers: [PersonMarker]

    @State private var notes: [VideoNote] = []
    @State private var noteText = ""
    /// AI trim suggestion in flight / its outcome line under the slider.
    private var trimJob: AppJob? { store.jobs.latest(.suggestTrim, subjectID: String(video.id)) }
    private var isSuggestingTrim: Bool { trimJob?.status == .running }
    @State private var trimSuggestionNote: String?
    @State private var trimSuggestionProvenance: AIProvenance?
    @State private var clock = PlaybackClock()
    @State private var timeObserver: Any?
    @State private var sectionEndObserver: Any?
    @State private var isPlayingSection = false
    @AppStorage(PlaybackSpeed.key) private var speed = 1.0
    @State private var videoPeople: [VideoPersonRecord] = []
    @State private var loudness: [Double] = []
    // Framing mode: pinned hints plus the live computed suggestion for the
    // paused frame — dragging either pins a hard hint at that moment.
    @State private var framingHints: [CameraHint] = []
    @State private var suggestionCrop: CGRect?
    @State private var suggestionDraft: CGRect?
    @State private var focusPortraits: [Data] = []
    @State private var avoidPortraits: [Data] = []
    /// The video the panel last loaded; roster checks reset only when the
    /// panel switches away from it, never on first load (which would wipe
    /// people restored from a saved request or prompt).
    @State private var loadedVideoID: VideoRecord.ID?

    private var video: VideoRecord {
        videos[min(selectedIndex, videos.count - 1)]
    }

    private func markerColor(_ marker: PersonMarker) -> Color {
        MarkerPalette.color(at: markers.firstIndex { $0.id == marker.id } ?? 0,
                            ignored: marker.ignored)
    }

    private func markerPersonName(_ marker: PersonMarker) -> String? {
        if marker.ignored { return "Ignored" }
        return marker.personID.flatMap { id in store.people.first { $0.id == id }?.displayName }
    }

    /// Markers anchored near the current playback moment — the ones drawn
    /// over the video and editable right now.
    private func visibleMarkers(at currentTime: Double) -> [PersonMarker] {
        markers.filter { abs($0.atTime - currentTime) < 0.5 }
    }

    private var modeCaption: String {
        switch mode {
        case .people:
            "Scrub the video, pause on someone, and box them with Add Person — name them (or mark them Ignored). These identities are ground truth for detection and tagging."
        case .tags:
            "Pause anywhere and describe what matters at that moment — each note is anchored to the paused timestamp and guides this video's analysis. Notes stay on the video until you delete them."
        case .framing:
            "Pause anywhere — the rectangle shows the 9:16 framing Center Stage would pick for that frame. Drag or resize it to pin the framing there; pins are hard hints the framing pass obeys exactly."
        }
    }

    /// Normalized width per unit height that keeps a crop 9:16 in pixels.
    private var widthPerHeight: Double {
        (9.0 / 16.0) * Double(max(1, video.height)) / Double(max(1, video.width))
    }

    /// Suggestion recompute key: paused moment (rounded), hint edits, video.
    private var suggestionKey: String {
        // Portraits and hint geometry are inputs too — a suggestion computed
        // before the portraits loaded must rerun once they arrive.
        let hintShape = framingHints.map { "\($0.atTime)@\($0.x),\($0.y),\($0.width),\($0.height)" }.joined(separator: ";")
        return "\(video.id)|\(hintShape)|\(mode == .framing)|\(focusPortraits.count)|\(avoidPortraits.count)"
    }

    // MARK: - People roster (people-only pass)

    /// Everyone the people pass found in this video. People mode shows the
    /// roster with a run/re-run button; tags mode turns the avatars into
    /// check toggles feeding the "everyone must be present" scene filter.
    @ViewBuilder
    private var peopleRoster: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("People in this video")
                    .font(.caption.weight(.medium))
                Spacer()
                if mode == .people, store.isDetectingPeople {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            if videoPeople.isEmpty {
                Text(mode == .people
                     ? "Run Detect on the left to build this video's roster."
                     : "No roster yet — run detection on the People Detection tab first.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(videoPeople) { entry in
                            personChip(entry)
                        }
                    }
                    .padding(.vertical, 2)
                }
                if mode == .tags {
                    Toggle("Only keep scenes where every checked person is present (>50% of their body visible)",
                           isOn: $requirePeople)
                        .font(.caption)
                        .disabled(selectedPeopleKeys.isEmpty)
                        .help("A hard filter for this run: the analysis omits every time range where any checked person is absent or mostly hidden")
                }
            }
        }
    }

    private func personChip(_ entry: VideoPersonRecord) -> some View {
        let isSelected = mode == .tags && selectedPeopleKeys.contains(entry.key)
        return Button {
            guard mode == .tags else { return }
            if isSelected {
                selectedPeopleKeys.remove(entry.key)
            } else {
                selectedPeopleKeys.insert(entry.key)
            }
        } label: {
            VStack(spacing: Theme.spaceXS) {
                VideoPersonAvatar(record: entry, videoURL: video.url, size: 44)
                    .contextMenu { VIPContextMenu(entry: entry) }
                    .overlay {
                        Circle()
                            .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2.5)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 14))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .background(Circle().fill(.background))
                        }
                    }
                Text(entry.displayName)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 58)
        }
        .buttonStyle(.plain)
        .help(entry.descriptor.isEmpty ? entry.displayName : "\(entry.displayName) — \(entry.descriptor)")
    }

    // MARK: - Section trim playback

    /// Dragging a trim handle parks the player on that anchor's frame. A
    /// small tolerance keeps mid-drag seeks cheap (near-keyframe) — exact
    /// seeks per drag tick stutter on long-GOP sources.
    private func scrub(to time: Double) {
        guard let player else { return }
        if isPlayingSection {
            stopSectionPlayback()
        } else {
            player.pause()
        }
        let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    /// Play exactly [trimStart, trimEnd] in the panel's player, stopping on
    /// the end boundary.
    private func playSection() {
        guard let player, trimEnd > trimStart else { return }
        stopSectionPlayback()
        sectionEndObserver = player.addBoundaryTimeObserver(
            forTimes: [NSValue(time: CMTime(seconds: trimEnd, preferredTimescale: 600))],
            queue: .main) {
            Task { @MainActor in stopSectionPlayback() }
        }
        player.seek(to: CMTime(seconds: trimStart, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            player.play()
        }
        isPlayingSection = true
    }

    private func stopSectionPlayback() {
        if let sectionEndObserver, let player {
            player.removeTimeObserver(sectionEndObserver)
        }
        sectionEndObserver = nil
        if isPlayingSection {
            player?.pause()
            isPlayingSection = false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(mode == .people ? "Who is who" : "Video notes")
                .font(.headline)
            Text(modeCaption)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(video.filename)
                .font(.caption.weight(.medium))
                .lineLimit(1)

            PlayerView(player: player)
                .frame(maxWidth: .infinity)
                .frame(height: 380)
                .background(.black, in: RoundedRectangle(cornerRadius: Theme.mediaRadius))
                .overlay {
                    // Identity boxes near the current moment, drawn in the
                    // video's letterboxed display rect and editable in place.
                    if mode == .people {
                        GeometryReader { geo in
                          ClockReader(clock: clock) { currentTime in
                            let videoRect = AVMakeRect(
                                aspectRatio: CGSize(width: max(1, video.width), height: max(1, video.height)),
                                insideRect: CGRect(origin: .zero, size: geo.size))
                            ForEach(visibleMarkers(at: currentTime)) { marker in
                                PersonMarkerBox(marker: marker,
                                                color: markerColor(marker),
                                                name: markerPersonName(marker),
                                                videoRect: videoRect) { updated in
                                    if let index = markers.firstIndex(where: { $0.id == updated.id }) {
                                        markers[index] = updated
                                    }
                                } onCommit: { updated in
                                    Task { markers = await store.updatePersonMarker(updated) }
                                }
                            }
                          }
                        }
                    }
                    // The framing rectangle at the paused moment: a nearby
                    // pinned hint (editable) or the live suggestion — drag
                    // either to pin the framing as a hard hint.
                    if mode == .framing {
                        GeometryReader { geo in
                          ClockReader(clock: clock) { currentTime in
                            let videoRect = AVMakeRect(
                                aspectRatio: CGSize(width: max(1, video.width), height: max(1, video.height)),
                                insideRect: CGRect(origin: .zero, size: geo.size))
                            if let hint = framingHints.first(where: { abs($0.atTime - currentTime) < 0.5 }) {
                                CameraFrameBox(rect: CGRect(x: hint.x, y: hint.y,
                                                            width: hint.width, height: hint.height),
                                               color: .orange, label: "Pinned framing",
                                               videoRect: videoRect,
                                               widthPerHeight: widthPerHeight) { updated in
                                    if let index = framingHints.firstIndex(where: { $0.id == hint.id }) {
                                        framingHints[index].x = updated.minX
                                        framingHints[index].y = updated.minY
                                        framingHints[index].width = updated.width
                                        framingHints[index].height = updated.height
                                    }
                                } onCommit: { updated in
                                    var changed = hint
                                    changed.x = updated.minX
                                    changed.y = updated.minY
                                    changed.width = updated.width
                                    changed.height = updated.height
                                    Task { framingHints = await store.updateCameraHint(changed) }
                                }
                            } else if let crop = suggestionDraft ?? suggestionCrop {
                                CameraFrameBox(rect: crop, color: .cyan,
                                               label: "Framing — drag to pin",
                                               videoRect: videoRect,
                                               widthPerHeight: widthPerHeight) { updated in
                                    suggestionDraft = updated
                                } onCommit: { updated in
                                    let time = currentTime
                                    suggestionDraft = nil
                                    Task {
                                        framingHints = await store.addCameraHint(videoID: video.id,
                                                                                 at: time, rect: updated)
                                    }
                                }
                            }
                          }
                        }
                    }
                }

            if mode == .tags {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Section to analyze")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Button {
                            suggestTrim()
                        } label: {
                            if isSuggestingTrim {
                                Label("Suggesting…", systemImage: "sparkles")
                            } else {
                                Label("Suggest Trim", systemImage: "sparkles")
                            }
                        }
                        .controlSize(.small)
                        .disabled(isSuggestingTrim)
                        .help("AI skims sparse frames across the whole video and sets the slider to the section worth analyzing — recording chrome, title cards, and dead air trimmed off. Cheap: ~24 frames, one call.")
                        Button {
                            if isPlayingSection {
                                stopSectionPlayback()
                            } else {
                                playSection()
                            }
                        } label: {
                            Label(isPlayingSection ? "Stop" : "Play Section",
                                  systemImage: isPlayingSection ? "stop.fill" : "play.fill")
                        }
                        .controlSize(.small)
                        .help("Play just the selected section in the player above")
                        PlaybackSpeedControl(rate: $speed)
                            .disabled(player == nil)
                            .onChange(of: speed) { _, speed in player?.setReviewSpeed(speed) }
                    }
                    VideoTrimSlider(url: video.url, duration: video.duration,
                                    start: $trimStart, end: $trimEnd,
                                    loudness: loudness) { time in
                        scrub(to: time)
                    }
                    if let trimJob, trimJob.status == .running {
                        HStack {
                            Text(trimJob.statusLine).font(.caption).lineLimit(1)
                            Button("Stop") { store.jobs.cancel(trimJob.id) }
                        }
                    }
                    if let trimSuggestionNote {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if let trimSuggestionProvenance {
                                AIInfoButton(provenance: trimSuggestionProvenance,
                                                role: "Suggested by", size: 11)
                            }
                            Text(trimSuggestionNote)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                .onAppear {
                    if trimEnd <= trimStart {
                        trimStart = 0
                        trimEnd = video.duration
                    }
                }
                .task(id: "\(video.id)|loudness") {
                    // Always recompute for the video shown; guarding on
                    // "already loaded" kept the previous video's curve.
                    loudness = []
                    loudness = await Analyzer.loudnessCurve(url: video.url)
                }
                // A trim range belongs to the video it was set on.
                .onChange(of: video.id) {
                    trimStart = 0
                    trimEnd = video.duration
                }
            }

            peopleRoster

            if mode == .people {
                ClockReader(clock: clock) { currentTime in
                    Text(visibleMarkers(at: currentTime).isEmpty && !markers.isEmpty
                         ? "\(markers.count) marker(s) on this video — use the list on the left to jump to one."
                         : "Drag a box around one person; resize from the corner dot. Add and manage markers on the left.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            if mode == .tags {
                HStack {
                    TextField("Note for the current moment…", text: $noteText)
                        .onSubmit(addNote)
                    Button("Add", action: addNote)
                        .disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("Pauses the video and saves the note anchored at the current playback time")
                }
            }

            if mode == .framing {
                if framingHints.isEmpty {
                    Text("No pinned framings yet — pause and drag the rectangle to pin one.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(framingHints) { hint in
                                HStack(spacing: 6) {
                                    Button {
                                        player?.seek(to: CMTime(seconds: hint.atTime,
                                                                preferredTimescale: 600))
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "camera.viewfinder")
                                                .foregroundStyle(.orange)
                                            Text(hint.atTime.timecode)
                                                .font(.caption.monospacedDigit())
                                            Spacer(minLength: 0)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderlessHover)
                                    .help("Jump the player to this pinned framing")
                                    Button("Delete Framing Hint", systemImage: "trash") {
                                        Task { framingHints = await store.deleteCameraHint(hint) }
                                    }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderlessHover)
                                    .controlSize(.small)
                                    .help("Delete this pinned framing")
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 150)
                }
            } else if mode == .people {
                EmptyView()
            } else if notes.isEmpty {
                Text("No notes for this video yet.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(notes) { note in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                // The whole row is the seek target; only the
                                // trash can is a separate control.
                                Button {
                                    player?.seek(to: CMTime(seconds: note.atTime,
                                                            preferredTimescale: 600))
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(note.atTime.timecode)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.tint)
                                        if let provenance = note.provenance {
                                            AIInfoButton(provenance: provenance,
                                                            role: "Written by", size: 11)
                                        }
                                        Text(note.note)
                                            .font(.caption)
                                            .multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderlessHover)
                                .help("Jump the player to this note's moment")
                                Button("Delete Note", systemImage: "trash") {
                                    Task { notes = await store.deleteVideoNote(note) }
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderlessHover)
                                .controlSize(.small)
                                .help("Delete this note")
                            }
                        }
                    }
                }
                .frame(maxHeight: 150)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .onChange(of: trimJob?.result, initial: true) { applyTrimSuggestion() }
        .task(id: video.id) {
            if let previous = loadedVideoID, previous != video.id {
                selectedPeopleKeys = []
            }
            loadedVideoID = video.id
            if let timeObserver, let player {
                player.removeTimeObserver(timeObserver)
                self.timeObserver = nil
            }
            stopSectionPlayback()
            player?.pause()
            guard await DrivePlayback.prepare(video.url) else { return }
            guard let asset = try? await DriveLocalAsset.make(video.url) else { return }
            let newPlayer = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            newPlayer.setReviewSpeed(speed)
            player = newPlayer
            clock.time = 0
            let clock = clock
            timeObserver = newPlayer.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                queue: .main) { time in
                Task { @MainActor in clock.update(time.seconds) }
            }
            notes = await store.videoNotes(for: video.id)
            markers = await store.personMarkers(for: video.id)
            videoPeople = await store.videoPeople(for: video.id)
            framingHints = await store.centerStageHints(for: video.id)
            await reloadFramingPortraits()
        }
        // Live framing suggestion for the paused frame — same tracker the
        // pass uses, so what's shown is what a run would pick.
        .background {
            ClockKeyedTask(clock: clock, extra: suggestionKey) { time in
                suggestionDraft = nil
                guard mode == .framing, (player?.rate ?? 0) == 0 else {
                    suggestionCrop = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                suggestionCrop = await CenterStageService.stillFrameCrop(
                    source: video.url, at: time,
                    focusPortraits: focusPortraits,
                    avoidPortraits: avoidPortraits)
            }
        }
        // The People tab's detect run rebuilt the roster — pick it up when
        // switching to the Tags tab.
        .task(id: mode == .tags) {
            videoPeople = await store.videoPeople(for: video.id)
        }
        // A detect run kicked off from the sheet's People column finished —
        // refresh this video's roster.
        .onChange(of: store.isDetectingPeople) { _, running in
            if !running {
                Task { videoPeople = await store.videoPeople(for: video.id) }
            }
        }
        .onDisappear {
            if let timeObserver, let player {
                player.removeTimeObserver(timeObserver)
                self.timeObserver = nil
            }
            stopSectionPlayback()
            player?.pause()
            player = nil
        }
    }

    /// AI skim of the whole video → the trim slider jumps to the proposed
    /// content window, with the model's reason (or the error) shown under it.
    private func suggestTrim() {
        store.startTrimSuggestion(video: video)
    }

    private func applyTrimSuggestion() {
        guard case let .trim(start, end, reason, provenance) = trimJob?.result else { return }
        trimStart = start
        trimEnd = end
        trimSuggestionProvenance = provenance
        trimSuggestionNote = reason.isEmpty ? "AI trim: \(start.timecode)–\(end.timecode)"
            : "AI trim: \(start.timecode)–\(end.timecode) — \(reason)"
    }

    private func addNote() {
        let text = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let player else { return }
        player.pause()
        let seconds = player.currentTime().seconds
        let atTime = seconds.isFinite ? max(0, (seconds * 10).rounded() / 10) : 0
        noteText = ""
        Task { notes = await store.addVideoNote(videoID: video.id, at: atTime, text: text) }
    }

    /// Person-marker portraits make the framing suggestion identity-aware —
    /// the rectangle frames the named people, never referees or staff.
    private func reloadFramingPortraits() async {
        let markers = await store.personMarkers(for: video.id)
        let named = markers.filter { $0.personID != nil && !$0.ignored }
        let ignored = markers.filter(\.ignored)
        focusPortraits = named.isEmpty ? []
            : await Analyzer.markerPortraits(url: video.url, markers: named,
                                             duration: video.duration)
        avoidPortraits = ignored.isEmpty ? []
            : await Analyzer.markerPortraits(url: video.url, markers: ignored,
                                             duration: video.duration)
    }
}

/// One editable identity box over the video: drag the body to move, drag the
/// bottom-right dot to resize. Coordinates stay normalized to the video's
/// display rect, so they survive any player size.
/// Round avatar for a roster entry, cropped from the portrait box the
/// people pass picked for them. Falls back to initials.
/// A person as this video's roster lists them. The picture is the one the
/// People screen shows (the hand-picked avatar first), so the same person
/// looks the same everywhere; only a roster entry with no People record
/// falls back to the portrait the people pass cropped from this video.
struct VideoPersonAvatar: View {
    @Environment(AppStore.self) private var store
    let record: VideoPersonRecord
    let videoURL: URL
    var size: CGFloat = 44

    @State private var image: NSImage?
    @State private var loadedID: Int64?

    private var initials: String {
        record.displayName.split(separator: " ").prefix(2)
            .compactMap(\.first).map(String.init).joined()
    }

    var body: some View {
        Group {
            if let person = store.people.first(where: { $0.id == record.personID }) {
                PersonFaceAvatar(person: person, size: size)
            } else {
                rosterPortrait
            }
        }
        .overlay(alignment: .topTrailing) {
            if record.isVIP {
                // A small badge mostly outside the circle, so the face stays clear.
                Image(systemName: "star.fill")
                    .font(.system(size: max(7, size * 0.18)))
                    .foregroundStyle(.yellow)
                    .padding(1)
                    .background(.background, in: Circle())
                    .offset(x: size * 0.3, y: -size * 0.08)
                    .accessibilityLabel("VIP")
            }
        }
    }

    private var rosterPortrait: some View {
        ZStack {
            if let image {
                Color.clear
                    .overlay {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    }
            } else {
                Circle()
                    .fill(.quaternary)
                Text(initials.isEmpty ? "?" : initials)
                    .font(.system(size: size * 0.36, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: record.personID) {
            guard loadedID != record.personID else { return }
            loadedID = record.personID
            image = nil
            guard let box = record.portraitBox else { return }
            let marker = PersonMarker(id: 0, videoID: record.videoID,
                                      atTime: record.portraitAt,
                                      x: box.x, y: box.y, width: box.w, height: box.h)
            // The portrait box is the whole person; the circle wants the
            // head, so the face inside the box is found and zoomed on.
            let avatar = await PersonFaceAvatar.markedAvatar(url: videoURL, marker: marker)
            guard !Task.isCancelled else { return }
            image = avatar
        }
    }
}

/// Draggable, corner-resizable camera-framing rectangle over the video
/// (9:16 locked): shows where Center Stage points at this moment; adjusting
/// it pins the framing as a hard hint.
struct CameraFrameBox: View {
    var rect: CGRect          // normalized top-left display coords
    let color: Color
    let label: String
    let videoRect: CGRect
    /// Normalized width per unit height that keeps the crop 9:16 in pixels.
    let widthPerHeight: Double
    /// Set to let the keyboard and VoiceOver move and resize the box.
    var onNudge: ((CGRect) -> Void)? = nil
    let onChange: (CGRect) -> Void
    let onCommit: (CGRect) -> Void
    @FocusState private var focused: Bool

    /// Rect at gesture start — deltas apply against this.
    @State private var gestureStart: CGRect?

    private var boxRect: CGRect {
        CGRect(x: videoRect.minX + rect.minX * videoRect.width,
               y: videoRect.minY + rect.minY * videoRect.height,
               width: rect.width * videoRect.width,
               height: rect.height * videoRect.height)
    }

    var body: some View {
        let box = boxRect
        ZStack(alignment: .bottomTrailing) {
            Rectangle()
                .strokeBorder(color, lineWidth: 3)
                .background(color.opacity(0.22))
                .contentShape(Rectangle())
                .gesture(moveGesture)
            Circle()
                .fill(color)
                .frame(width: 13, height: 13)
                .contentShape(Circle().inset(by: -8))
                .gesture(resizeGesture)
                .offset(x: 5, y: 5)
        }
        .overlay(alignment: .topLeading) {
            Text(label)
                .font(.caption2.bold())
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(color, in: RoundedRectangle(cornerRadius: 3))
                .foregroundStyle(.black)
                .offset(y: -16)
        }
        .frame(width: box.width, height: box.height)
        .modifier(FrameBoxKeys(rect: rect, label: label, widthPerHeight: widthPerHeight,
                               focused: $focused, onNudge: onNudge))
        .position(x: box.midX, y: box.midY)
    }

    private var moveGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                if onNudge != nil { focused = true }
                let start = gestureStart ?? rect
                gestureStart = start
                var updated = start
                updated.origin.x = min(max(0, start.minX + value.translation.width / videoRect.width),
                                       1 - start.width)
                updated.origin.y = min(max(0, start.minY + value.translation.height / videoRect.height),
                                       1 - start.height)
                onChange(updated)
            }
            .onEnded { _ in
                gestureStart = nil
                onCommit(rect)
            }
    }

    private var resizeGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                let start = gestureStart ?? rect
                gestureStart = start
                // Corner resize, 9:16 locked: height drives width.
                let maxHeight = min(1.0, 1.0 / max(0.0001, widthPerHeight))
                let height = min(max(0.12, start.height + value.translation.height / videoRect.height),
                                 maxHeight)
                let width = height * widthPerHeight
                var updated = CGRect(x: start.minX, y: start.minY, width: width, height: height)
                updated.origin.x = min(max(0, updated.minX), 1 - width)
                updated.origin.y = min(max(0, updated.minY), 1 - height)
                onChange(updated)
            }
            .onEnded { _ in
                gestureStart = nil
                onCommit(rect)
            }
    }
}

/// Keyboard and VoiceOver control of a `CameraFrameBox`: arrows move it
/// (⇧ further), + and − resize it.
private struct FrameBoxKeys: ViewModifier {
    let rect: CGRect
    let label: String
    let widthPerHeight: Double
    var focused: FocusState<Bool>.Binding
    let onNudge: ((CGRect) -> Void)?

    func body(content: Content) -> some View {
        if let onNudge {
            let nudge = { (move: FrameBoxNudge, large: Bool) in
                onNudge(move.applied(to: rect, large: large, widthPerHeight: widthPerHeight))
            }
            content
                .focusable(interactions: .edit)
                .focused(focused)
                .simultaneousGesture(TapGesture().onEnded { focused.wrappedValue = true })
                .onKeyPress(phases: [.down, .repeat]) { press in
                    guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
                    let move: FrameBoxNudge
                    switch press.key {
                    case .leftArrow: move = .left
                    case .rightArrow: move = .right
                    case .upArrow: move = .up
                    case .downArrow: move = .down
                    // "+" is ⇧= on most keyboards, so ⇧ says nothing here.
                    case "+", "=": nudge(.larger, false); return .handled
                    case "-", "_": nudge(.smaller, false); return .handled
                    default: return .ignored
                    }
                    nudge(move, press.modifiers.contains(.shift))
                    return .handled
                }
                .help("Drag to frame, or click and use the arrow keys (⇧ moves further, + and − resize)")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityValue("\(Int((rect.midX * 100).rounded()))% across, \(Int((rect.midY * 100).rounded()))% down, \(Int((rect.height * 100).rounded()))% of the height")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: nudge(.larger, true)
                    case .decrement: nudge(.smaller, true)
                    @unknown default: break
                    }
                }
                .accessibilityAction(named: "Move Left") { nudge(.left, true) }
                .accessibilityAction(named: "Move Right") { nudge(.right, true) }
                .accessibilityAction(named: "Move Up") { nudge(.up, true) }
                .accessibilityAction(named: "Move Down") { nudge(.down, true) }
        } else {
            content
        }
    }
}

private struct PersonMarkerBox: View {
    let marker: PersonMarker
    let color: Color
    let name: String?
    let videoRect: CGRect
    let onChange: (PersonMarker) -> Void
    let onCommit: (PersonMarker) -> Void

    /// Marker state at gesture start — deltas apply against this.
    @State private var gestureStart: PersonMarker?

    private var boxRect: CGRect {
        CGRect(x: videoRect.minX + marker.x * videoRect.width,
               y: videoRect.minY + marker.y * videoRect.height,
               width: marker.width * videoRect.width,
               height: marker.height * videoRect.height)
    }

    var body: some View {
        let rect = boxRect
        ZStack(alignment: .bottomTrailing) {
            Rectangle()
                .strokeBorder(color, lineWidth: 2.5)
                .background(color.opacity(0.12))
                .contentShape(Rectangle())
                .gesture(moveGesture)
            Circle()
                .fill(color)
                .frame(width: 13, height: 13)
                .contentShape(Circle().inset(by: -8))
                .gesture(resizeGesture)
                .offset(x: 5, y: 5)
        }
        .overlay(alignment: .topLeading) {
            Text(name ?? "who?")
                .font(.caption2.bold())
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(color, in: RoundedRectangle(cornerRadius: 3))
                .foregroundStyle(.black)
                .offset(y: -16)
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
    }

    private var moveGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                let start = gestureStart ?? marker
                gestureStart = start
                var updated = start
                updated.x = min(max(0, start.x + value.translation.width / videoRect.width),
                                1 - start.width)
                updated.y = min(max(0, start.y + value.translation.height / videoRect.height),
                                1 - start.height)
                onChange(updated)
            }
            .onEnded { _ in
                gestureStart = nil
                onCommit(marker)
            }
    }

    private var resizeGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                let start = gestureStart ?? marker
                gestureStart = start
                var updated = start
                updated.width = min(max(0.04, start.width + value.translation.width / videoRect.width),
                                    1 - start.x)
                updated.height = min(max(0.04, start.height + value.translation.height / videoRect.height),
                                     1 - start.y)
                onChange(updated)
            }
            .onEnded { _ in
                gestureStart = nil
                onCommit(marker)
            }
    }
}

/// iPhone-Photos-style trim scrubber: a thumbnail filmstrip with draggable
/// start/end handles bounding the section to analyze. Dragging the middle
/// slides the whole selection; `onScrub` reports the anchor being dragged
/// so a player can follow it. Times ride under the strip and update live.
struct VideoTrimSlider: View {
    let url: URL
    /// Seconds of source the strip spans (the window size, not necessarily
    /// the whole file).
    let duration: Double
    @Binding var start: Double
    @Binding var end: Double
    /// Per-second crowd loudness (dB) — drawn as a sparkline so the loud
    /// moments are findable while trimming. Empty = no sparkline.
    var loudness: [Double] = []
    /// Fight-action pace per bucket across the strip's window (from the
    /// scored fight events) — drawn as a red sparkline so the trim can chase
    /// the action peaks. Empty = no sparkline.
    var pace: [Double] = []
    /// Absolute source time of the strip's left edge — the strip windows
    /// [timeOffset, timeOffset + duration]. The start/end bindings stay in
    /// absolute source seconds. 0 = the strip spans from the file's start.
    var timeOffset: Double = 0
    /// Draw a vertical tick every N seconds over the filmstrip (fine-grain
    /// windows use 0.5s); nil = no ticks.
    var tickInterval: Double? = nil
    /// Absolute source times to mark on the strip (the B-roll picker marks
    /// the cuts of the footage the window will cover). When non-empty these
    /// replace the periodic ticks.
    var markers: [Double] = []
    /// Draw a ruler of tick marks under the filmstrip every N seconds, with
    /// a taller mark on every second one; nil = no ruler.
    var rulerInterval: Double? = nil
    /// Smallest selectable span in seconds.
    var minimumSpan: Double = 1.0
    /// Hide the start/selected/end caption row (when a second strip nearby
    /// already shows the same numbers).
    var showsTimes: Bool = true
    /// Filmstrip height — the fine-trim loupe uses a taller strip than the
    /// full-clip one so the magnified view reads as the bigger surface.
    var stripHeight: CGFloat = 44
    var onScrub: ((Double) -> Void)?
    /// Called once when a handle or middle drag is released (and after a
    /// keyboard adjustment) — for callers that defer expensive work until
    /// the selection settles.
    var onDragEnded: (() -> Void)?

    /// Selection start + span captured when a middle drag begins.
    @State private var moveAnchor: (start: Double, span: Double)?

    static let handleWidth: CGFloat = 14
    private static let thumbnailCount = 8

    /// Where the selection frame and the two handles draw. The start handle
    /// always sits to the left of the end handle: a selection narrower than
    /// two handles (half a second on a three-minute strip is a pixel) is
    /// shown as a two-handle-wide frame centred on it, clamped to the strip,
    /// instead of the start handle spilling past the end handle.
    nonisolated struct HandleLayout: Equatable {
        var frameX: CGFloat
        var frameWidth: CGFloat
        var startHandleX: CGFloat
        var endHandleX: CGFloat
    }
    nonisolated static func handleLayout(startX: CGFloat, endX: CGFloat, width: CGFloat) -> HandleLayout {
        let minimum = handleWidth * 2
        let lower = min(startX, endX)
        let upper = max(startX, endX)
        var frameWidth = max(upper - lower, minimum)
        var frameX = lower
        if upper - lower < minimum {
            frameX = (lower + upper) / 2 - minimum / 2
        }
        if width > 0 {
            frameWidth = min(frameWidth, max(width, minimum))
            frameX = min(max(0, frameX), max(0, width - frameWidth))
        }
        return HandleLayout(frameX: frameX, frameWidth: frameWidth,
                            startHandleX: frameX, endHandleX: frameX + frameWidth - handleWidth)
    }
    /// Gestures measure in this fixed strip space — measuring in the moving
    /// handles' own space feeds the drag back into itself and jitters.
    private static let stripSpace = "videoTrimStrip"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let startX = x(for: start, width: width)
                let endX = x(for: end, width: width)
                let handles = Self.handleLayout(startX: startX, endX: endX, width: width)
                ZStack(alignment: .topLeading) {
                    filmstrip(width: width)
                    if !markers.isEmpty, duration > 0 {
                        Path { path in
                            for marker in markers {
                                let fraction = (marker - timeOffset) / duration
                                guard fraction > 0.001, fraction < 0.999 else { continue }
                                let markerX = width * CGFloat(fraction)
                                path.move(to: CGPoint(x: markerX, y: 0))
                                path.addLine(to: CGPoint(x: markerX, y: stripHeight))
                            }
                        }
                        .stroke(.cyan.opacity(0.9), style: StrokeStyle(lineWidth: 2, dash: [3, 2]))
                        .allowsHitTesting(false)
                        .help("A cut in the footage underneath")
                    } else if let tickInterval, tickInterval > 0, duration > 0 {
                        Path { path in
                            var t = tickInterval
                            while t < duration - 0.01 {
                                let tickX = width * CGFloat(t / duration)
                                path.move(to: CGPoint(x: tickX, y: 0))
                                path.addLine(to: CGPoint(x: tickX, y: stripHeight))
                                t += tickInterval
                            }
                        }
                        .stroke(.white.opacity(0.35), lineWidth: 1)
                        .allowsHitTesting(false)
                    }
                    // Dim what's outside the selection.
                    Rectangle()
                        .fill(.black.opacity(0.55))
                        .frame(width: max(0, startX), height: stripHeight)
                    Rectangle()
                        .fill(.black.opacity(0.55))
                        .frame(width: max(0, width - endX), height: stripHeight)
                        .offset(x: endX)
                    // Selection frame.
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(.yellow, lineWidth: 3)
                        .frame(width: handles.frameWidth, height: stripHeight)
                        .offset(x: handles.frameX)
                        .allowsHitTesting(false)
                    // Middle drag: slide the whole selection, span unchanged.
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .frame(width: max(0, handles.frameWidth - Self.handleWidth * 2),
                               height: stripHeight)
                        .offset(x: handles.frameX + Self.handleWidth)
                        .help("Drag to move the selection without changing its length")
                        .gesture(DragGesture(coordinateSpace: .named(Self.stripSpace))
                            .onChanged { value in
                                let anchor = moveAnchor ?? (start, end - start)
                                moveAnchor = anchor
                                let shift = duration > 0 && width > 0
                                    ? Double(value.translation.width / width) * duration : 0
                                let newStart = min(max(timeOffset, anchor.start + shift),
                                                   max(timeOffset, timeOffset + duration - anchor.span))
                                start = newStart
                                end = newStart + anchor.span
                                onScrub?(newStart)
                            }
                            .onEnded { _ in
                                moveAnchor = nil
                                onDragEnded?()
                            })
                    handle(icon: "chevron.compact.left")
                        .offset(x: handles.startHandleX)
                        .gesture(DragGesture(minimumDistance: 0,
                                             coordinateSpace: .named(Self.stripSpace))
                            .onChanged { value in
                                let t = time(forX: value.location.x, width: width)
                                start = min(max(timeOffset, t), end - minimumSpan)
                                onScrub?(start)
                            }
                            .onEnded { _ in onDragEnded?() })
                        // Drag-only handles are unreachable for assistive
                        // tech — expose each as an adjustable element.
                        .accessibilityElement()
                        .accessibilityLabel("Trim start")
                        .accessibilityValue(start.timecode)
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: start = min(start + 0.5, end - minimumSpan)
                            case .decrement: start = max(timeOffset, start - 0.5)
                            @unknown default: break
                            }
                            onScrub?(start)
                            onDragEnded?()
                        }
                    handle(icon: "chevron.compact.right")
                        .offset(x: handles.endHandleX)
                        .gesture(DragGesture(minimumDistance: 0,
                                             coordinateSpace: .named(Self.stripSpace))
                            .onChanged { value in
                                let t = time(forX: value.location.x, width: width)
                                end = max(min(timeOffset + duration, t), start + minimumSpan)
                                onScrub?(end)
                            }
                            .onEnded { _ in onDragEnded?() })
                        .accessibilityElement()
                        .accessibilityLabel("Trim end")
                        .accessibilityValue(end.timecode)
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: end = min(timeOffset + duration, end + 0.5)
                            case .decrement: end = max(end - 0.5, start + minimumSpan)
                            @unknown default: break
                            }
                            onScrub?(end)
                            onDragEnded?()
                        }
                }
                .coordinateSpace(name: Self.stripSpace)
            }
            .frame(height: stripHeight)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            if let rulerInterval, rulerInterval > 0, duration > 0 {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    Path { path in
                        var t = 0.0
                        var index = 0
                        while t <= duration + 0.001 {
                            let x = width * CGFloat(t / duration)
                            path.move(to: CGPoint(x: x, y: 0))
                            // Every second mark is taller, so the ruler
                            // reads at a glance without labels.
                            path.addLine(to: CGPoint(x: x, y: index.isMultiple(of: 2) ? 8 : 4))
                            index += 1
                            t += rulerInterval
                        }
                    }
                    .stroke(.secondary.opacity(0.8), lineWidth: 1)
                }
                .frame(height: 8)
                .help(String(format: "Tick marks every %.1fs", rulerInterval))
            }
            if loudness.count > 4 {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    let sorted = loudness.sorted()
                    let low = sorted[sorted.count / 2]
                    let high = max(sorted.last ?? low + 6, low + 6)
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 12))
                        for (index, value) in loudness.enumerated() {
                            let x = width * CGFloat(index) / CGFloat(max(1, loudness.count - 1))
                            let normalized = max(0, min(1, (value - low) / (high - low)))
                            path.addLine(to: CGPoint(x: x, y: 12 * (1 - CGFloat(normalized))))
                        }
                    }
                    .stroke(.orange.opacity(0.8), lineWidth: 1)
                }
                .frame(height: 12)
                .help("Crowd loudness — the spikes are where the arena reacted")
            }
            if pace.count > 1 {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    let peak = max(1, pace.max() ?? 1)
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 12))
                        for (index, value) in pace.enumerated() {
                            let x = width * CGFloat(index) / CGFloat(max(1, pace.count - 1))
                            path.addLine(to: CGPoint(x: x, y: 12 * (1 - CGFloat(value / peak))))
                        }
                    }
                    .stroke(.red.opacity(0.8), lineWidth: 1)
                }
                .frame(height: 12)
                .help("Fight action pace — the spikes are where the points were scored")
            }
            if showsTimes {
                HStack {
                    Text(start.timecode)
                    Spacer()
                    Text(String(format: "%.1fs selected", max(0, end - start)))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(end.timecode)
                }
                .font(.caption.monospacedDigit())
            }
        }
    }

    private func x(for time: Double, width: CGFloat) -> CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(0, (time - timeOffset) / duration), 1)) * width
    }

    private func time(forX x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return timeOffset + Double(min(max(0, x / width), 1)) * duration
    }

    private func filmstrip(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<Self.thumbnailCount, id: \.self) { index in
                VideoThumbnail(url: url,
                               time: timeOffset + duration * (Double(index) + 0.5) / Double(Self.thumbnailCount),
                               cornerRadius: 0)
                    .frame(width: width / CGFloat(Self.thumbnailCount),
                           height: stripHeight)
                    .clipped()
            }
        }
    }

    private func handle(icon: String) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: icon.hasSuffix("left") ? 4 : 0,
                               bottomLeadingRadius: icon.hasSuffix("left") ? 4 : 0,
                               bottomTrailingRadius: icon.hasSuffix("left") ? 0 : 4,
                               topTrailingRadius: icon.hasSuffix("left") ? 0 : 4)
            .fill(.yellow)
            .frame(width: Self.handleWidth, height: stripHeight)
            .overlay {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.black)
            }
            .contentShape(Rectangle().inset(by: -8))
    }
}

/// Right-click on a roster avatar: flag or unflag the person as a VIP in this video.
struct VIPContextMenu: View {
    @Environment(AppStore.self) private var store
    let entry: VideoPersonRecord

    var body: some View {
        Button(entry.isVIP ? "Remove VIP" : "Add VIP", systemImage: entry.isVIP ? "star.slash" : "star") {
            Task { _ = await store.setVideoPersonVIP(videoID: entry.videoID, personID: entry.personID, vip: !entry.isVIP) }
        }
    }
}
