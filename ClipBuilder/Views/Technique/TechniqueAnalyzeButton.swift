import SwiftUI

/// The visible entry to technique analysis for one fight video: a button
/// whose popover asks what to analyse and how much to say, then starts the
/// background job. `range` is the clip or action the button sits beside.
struct TechniqueAnalyzeButton: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    var range: ClosedRange<Double>? = nil
    var iconOnly = false

    @State private var showing = false
    @State private var wholeVideo = false
    /// Empty: both fighters.
    @State private var focusKey = ""
    @State private var fighters: [VideoPersonRecord] = []
    @State private var saved: [TechniqueAnalysisRecord] = []
    @State private var opened: Opened?

    private struct Opened: Identifiable {
        let id: Int64
        let generation: Int
        let review: TechniqueReview
    }
    @AppStorage(TechniqueAnalysis.Depth.key) private var depthRaw = TechniqueAnalysis.Depth.brief.rawValue

    private var depth: TechniqueAnalysis.Depth { TechniqueAnalysis.Depth(rawValue: depthRaw) ?? .brief }
    private var running: Bool { store.isAnalyzingTechnique(videoID: video.id) }
    private var scope: TechniqueAnalysis.Scope {
        if let range, !wholeVideo { return .segment(range) }
        return .wholeVideo
    }
    /// The model this Mac's routing gives the task right now.
    private var routedModel: String {
        AIRoutingResolver.choice(task: "technique", local: store.effectiveAIConfig, team: nil).model
    }

    /// Who will answer, as a menu: the same setting as Settings, AI, saved
    /// at once. A small model gets a warning and a way back, because those
    /// write general commentary and put arrows beside the fighters.
    @ViewBuilder private var modelRow: some View {
        let small = TechniqueAnalysis.isSmallModel(routedModel)
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceS) {
                ModelPicker(title: "Model", task: "technique", selection: modelBinding, imageCapableOnly: true,
                            availableProviders: availableProviders)
                    .lineLimit(1)
                    .help("The provider and model that analyze technique. Same setting as Settings, AI, Task Routing.")
                if small {
                    Button("Use Recommended") { store.useRecommendedAIChoice(task: "technique") }
                        .lineLimit(1).fixedSize()
                        .help("Switch back to \(AICatalog.modelDisplayName(AICatalog.topRecommended(task: "technique").model)).")
                }
            }
            if small {
                Text("A small model writes general commentary and often draws beside the fighters.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { availableProviders = await ModelPicker.probeAvailability(ai: store.ai) }
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: {
                let choice = AIRoutingResolver.choice(task: "technique", local: store.effectiveAIConfig, team: nil)
                return ModelPicker.tag(provider: choice.provider, model: choice.model)
            },
            set: {
                let parsed = ModelPicker.parse($0)
                store.setTaskModel(task: "technique", provider: parsed.provider, model: parsed.model)
            })
    }

    @State private var availableProviders = Set(AICatalog.providers.map(\.key))
    private var calls: Int { store.techniqueWindows(video: video, scope: scope) }
    private var exchanges: Int { store.fightEvents[video.id]?.count ?? 0 }
    private var help: String {
        if running { return "Technique analysis is running for this video. Stop is in the status bar." }
        if !video.isLocal { return "This video is not on this Mac" }
        return "Have AI break down the technique in this footage as drawings with commentary"
    }

    var body: some View {
        Button { showing = true } label: {
            if iconOnly {
                Label("Analyze Technique", systemImage: "figure.kickboxing").labelStyle(.iconOnly)
            } else {
                Label(running ? "Analyzing…" : "Analyze Technique", systemImage: "figure.kickboxing")
            }
        }
        .lineLimit(1).fixedSize()
        .disabled(running || !video.isLocal)
        .help(help)
        .accessibilityLabel("Analyze Technique")
        .popover(isPresented: $showing, arrowEdge: .bottom) { form }
        .sheet(item: $opened) { opened in
            TechniqueReviewSheet(generation: opened.generation, review: opened.review)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text("Analyze Technique").font(.headline)
            if !saved.isEmpty {
                savedList
                Divider()
            }
            if let range {
                Picker("Footage", selection: $wholeVideo) {
                    Text("This clip: \(range.lowerBound.timecode) to \(range.upperBound.timecode)").tag(false)
                    Text("Whole video: \(exchanges) scored exchange(s)").tag(true)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            } else {
                Text("Whole video: \(exchanges) scored exchange(s)")
                    .font(.callout)
            }
            if !fighters.isEmpty {
                Picker("Fighter", selection: $focusKey) {
                    Text("Both").tag("")
                    ForEach(fighters) { Text($0.displayName).tag($0.key) }
                }
                .lineLimit(1).fixedSize()
            }
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Picker("Commentary", selection: $depthRaw) {
                    ForEach(TechniqueAnalysis.Depth.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Text(depth.help)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            modelRow
            Divider()
            HStack(alignment: .center, spacing: Theme.spaceM) {
                Text(calls > 0
                     ? "About \(calls) AI call(s), then two per moment found. Runs in the background. The result is saved and shared with the team; nothing is drawn on the video until you add it."
                     : "No scored exchanges to go by. Score the fight first, or analyze a clip.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Analyze") {
                    showing = false
                    store.startTechniqueAnalysis(video: video, scope: scope, focusKey: focusKey.isEmpty ? nil : focusKey,
                                                 depth: depth)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .lineLimit(1).fixedSize()
                .disabled(calls == 0)
            }
        }
        .padding(Theme.spaceL)
        .frame(width: 380)
        .task {
            guard let database = store.database else { return }
            fighters = (try? await database.fetchVideoPeople(videoID: video.id)) ?? []
            saved = await store.techniqueAnalyses(videoID: video.id)
        }
    }

    /// Analyses already made of this video, here or by a teammate: opening
    /// one costs no AI call.
    private var savedList: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            Text("Saved analyses").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(saved.prefix(5)) { record in
                HStack(spacing: Theme.spaceS) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title(record)).font(.callout).lineLimit(1).truncationMode(.middle)
                        Text(detail(record)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: Theme.spaceS)
                    Button("Open") {
                        showing = false
                        opened = Opened(id: record.id, generation: store.profileGeneration, review: record.review(video: video))
                    }
                    .lineLimit(1).fixedSize()
                    .help("Open this saved analysis without running AI again")
                }
            }
            if saved.count > 5 {
                Text("\(saved.count - 5) older not shown").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func title(_ record: TechniqueAnalysisRecord) -> String {
        let footage = record.range.map { "\($0.lowerBound.timecode) to \($0.upperBound.timecode)" } ?? "Whole video"
        return "\(footage) · \(record.stored.items.count) moment(s)"
    }

    private func detail(_ record: TechniqueAnalysisRecord) -> String {
        var parts = [record.depth.label,
                     Date(timeIntervalSince1970: record.createdAt).formatted(date: .abbreviated, time: .shortened)]
        if let key = record.focusKey, let fighter = fighters.first(where: { $0.key == key }) {
            parts.insert(fighter.displayName, at: 1)
        }
        return parts.joined(separator: " · ")
    }
}
