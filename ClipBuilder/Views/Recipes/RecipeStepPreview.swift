import SwiftUI

/// Footage of a reel already cut into passages (Nano step 4): its steps walk
/// the passages in order, drawn with the reel's own options and title.
/// Built off the main actor (its init encodes the options).
nonisolated struct RecipeStepReel: Equatable, Sendable {
    var videoID: Int64
    /// A scene of the video; each step sets it to its passage.
    var scene: SceneRecord
    var passages: [ClosedRange<Double>]
    var options: WizardOptions
    /// The options as stable text, for comparing and cache keys.
    var optionsKey: String
    var headline: String?

    init(videoID: Int64, scene: SceneRecord, passages: [ClosedRange<Double>], options: WizardOptions, headline: String?) {
        self.videoID = videoID
        self.scene = scene
        self.passages = passages
        self.options = options
        self.headline = headline
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        optionsKey = (try? encoder.encode(options)).map { RecipeSnapshotKey.stableHash(String(decoding: $0, as: UTF8.self)) } ?? ""
    }

    static func == (lhs: RecipeStepReel, rhs: RecipeStepReel) -> Bool {
        lhs.videoID == rhs.videoID && lhs.scene == rhs.scene && lhs.passages == rhs.passages
            && lhs.optionsKey == rhs.optionsKey && lhs.headline == rhs.headline
    }

    var length: Double { passages.reduce(0) { $0 + max(0, $1.upperBound - $1.lowerBound) } }
}

/// A recipe's preview as steps through the reel (docs/Recipe-Preview-Steps-Plan.md):
/// a big still of one look, Previous and Next beside it, a strip of every look
/// with its name (`RecipePreviewLooks`), and Another Moment.
struct RecipeStepPreview: View {
    @Environment(AppStore.self) private var store
    let recipe: VideoRecipe
    var source: RecipeSnapshotSource = .profile
    var runVideoIDs: Set<Int64> = []
    /// Draw a cut reel instead of the recipe on a moment of the footage.
    var reel: RecipeStepReel? = nil
    /// The box the big still fits in.
    var fitting = CGSize(width: 256, height: 300)
    /// The re-roll; nil keeps its own. Recipes reads it for Keep These Moments.
    var seed: Binding<Int>? = nil
    /// Controls placed after Another Moment.
    var extraControls: AnyView? = nil
    /// Draw the recipe on another part of the footage. Only where the moment
    /// is kept (Recipes) or the recipe is made.
    var anotherMoment = true
    /// Previous and Next beside the still; without them the strip and the
    /// arrow keys do it, and the still takes their room.
    var arrows = true
    /// The wizard the recipe runs in adds no automatic cutaways (Nano).
    var manualBRoll = false

    @State private var ownSeed = 0
    /// This preview's renders in the cache: a newer plan or closing drops the older ones.
    @State private var owner = UUID().uuidString
    @State private var steps: [RecipePreviewSteps.Step] = []
    @State private var requests: [RecipeSnapshotRequest] = []
    @State private var index = 0
    @State private var plain: NSImage?
    @State private var noFootage = false
    /// What `steps`, `requests` and `plain` were made for. Until a plan for
    /// the current `identity` lands they are another recipe's, reel's or
    /// profile's, and nothing of them is drawn or asked of the cache.
    @State private var plannedFor: Identity?
    @FocusState private var focused: Bool
    private let cache = RecipeSnapshotCache.shared

    private var currentSeed: Int { seed?.wrappedValue ?? ownSeed }

    private func setSeed(_ value: Int) {
        if let seed { seed.wrappedValue = value } else { ownSeed = value }
    }

    /// What the steps and their requests depend on; cheap to compare.
    private struct Inputs: Equatable {
        var recipeID: String
        var version: Int
        var settings: [String: JSONSetting]
        var moments: [RecipeMoment]?
        var source: RecipeSnapshotSource
        var runVideoIDs: Set<Int64>
        var seed: Int
        var reel: RecipeStepReel?
        var scenes: Int
        var videos: Int
        var people: Int
        var profileName: String
        var styles: RecipeSnapshotPlanner.Styles
        var projectID: Int64?
        var generation: Int
        /// Words, speakers and people a step draws (captions, name tags):
        /// counts, word fixes and speaker changes (`transcriptReviewsVersion`),
        /// and any person edit such as a rename (`peopleVersion`).
        var transcripts: Int
        var transcriptEdits: Int
        var tagFields: Int
        var videoPeople: Int
        /// Overlay templates edited on disk.
        var templates: UInt64
        /// Read after launch; the opening and closing clips are looks.
        var bumpers: [BumperAsset]
    }

    /// What the preview is of: another recipe, reel or profile starts over
    /// at the first step and the saved moment.
    private struct Identity: Equatable {
        var recipeID: String
        var reelVideoID: Int64?
        var profileName: String
        var projectID: Int64?
    }

    private var identity: Identity {
        Identity(recipeID: recipe.id, reelVideoID: reel?.videoID, profileName: store.activeProfile.profileName,
                 projectID: store.activeProjectID)
    }

    private var inputs: Inputs {
        Inputs(recipeID: recipe.id, version: recipe.version, settings: recipe.settings, moments: recipe.moments,
               source: source, runVideoIDs: runVideoIDs, seed: currentSeed, reel: reel,
               scenes: store.scenesVersion, videos: store.videosVersion, people: store.peopleVersion,
               profileName: store.activeProfile.profileName, styles: RecipeSnapshotPlanner.Styles(store.activeProfile),
               projectID: store.activeProjectID, generation: store.profileGeneration,
               transcripts: store.transcriptCountsVersion, transcriptEdits: store.transcriptReviewsVersion,
               tagFields: store.personTagFieldsVersion,
               videoPeople: store.videoPeopleVersion, templates: AssetCatalogChanges.shared.revision, bumpers: store.bumpers)
    }

    private var aspect: Double { reel?.options.renderSettings.aspectRatio ?? recipe.aspect }
    private var isCurrent: Bool { plannedFor == identity }
    private var shownSteps: [RecipePreviewSteps.Step] { isCurrent ? steps : [] }
    private var shownRequests: [RecipeSnapshotRequest] { isCurrent ? requests : [] }
    private var current: RecipeSnapshotRequest? { shownRequests.indices.contains(index) ? shownRequests[index] : nil }
    private var currentStep: RecipePreviewSteps.Step? { shownSteps.indices.contains(index) ? shownSteps[index] : nil }

    var body: some View {
        let size = RecipePoster.size(aspect: aspect, fitting: fitting)
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceXS) {
                if arrows {
                    Button { move(-1) } label: {
                        Image(systemName: "chevron.left").font(.title3).frame(width: 22, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderlessHover)
                    .disabled(index <= 0)
                    .opacity(shownSteps.count > 1 ? 1 : 0)
                    .help("Previous moment")
                    .accessibilityLabel("Previous moment")
                }
                RecipeStepStill(slot: current.map { cache.slot($0.key) }, plain: isCurrent ? plain : nil,
                                noFootage: isCurrent && noFootage,
                                label: currentStep?.name ?? recipe.name)
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { focused = true }
                if arrows {
                    Button { move(1) } label: {
                        Image(systemName: "chevron.right").font(.title3).frame(width: 22, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderlessHover)
                    .disabled(index >= shownSteps.count - 1)
                    .opacity(shownSteps.count > 1 ? 1 : 0)
                    .help("Next moment")
                    .accessibilityLabel("Next moment")
                }
            }
            .frame(maxWidth: .infinity)
            if shownSteps.count > 1 { strip }
            if (reel == nil && anotherMoment) || extraControls != nil {
                HStack(spacing: Theme.spaceS) {
                    if reel == nil, anotherMoment {
                        Button("Another Moment") { setSeed(currentSeed + 1) }.lineLimit(1).fixedSize()
                            .disabled(!isCurrent || noFootage)
                            .help("Show the recipe on another part of the footage")
                    }
                    if let extraControls { extraControls }
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(-1) ? .handled : .ignored }
        .onKeyPress(.rightArrow) { move(1) ? .handled : .ignored }
        .onChange(of: identity) { _, _ in
            // Nothing of the last recipe, reel or profile stays on screen or asked for.
            ownSeed = 0
            index = 0
            steps = []
            requests = []
            plain = nil
            noFootage = false
            plannedFor = nil
            cache.release(owner: owner)
        }
        .task(id: inputs) { await plan(for: inputs) }
        .task(id: current?.key) { await loadPlain() }
        .onDisappear { cache.release(owner: owner) }
    }

    /// A small still of every look with its name; a click shows it.
    private var strip: some View {
        let count = Double(max(1, shownSteps.count))
        let width = min(84, max(54, (max(240, fitting.width + (arrows ? 52 : 0)) - 6 * (count - 1)) / count))
        let thumb = RecipePoster.size(aspect: aspect, fitting: CGSize(width: width, height: 64))
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(Array(shownRequests.enumerated()), id: \.element.key) { offset, request in
                        let name = shownSteps.indices.contains(offset) ? shownSteps[offset].name : ""
                        Button { jump(to: offset) } label: {
                            VStack(spacing: 3) {
                                RecipeStepStill(slot: cache.slot(request.key), plain: nil, noFootage: false, label: name,
                                                compact: true)
                                    .frame(width: thumb.width, height: thumb.height)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: Theme.mediaRadius)
                                            .strokeBorder(offset == index ? Color.accentColor : Color.white.opacity(0.08),
                                                          lineWidth: offset == index ? 2 : 1)
                                    }
                                Text(name).font(.caption2).multilineTextAlignment(.center)
                                    .foregroundStyle(offset == index ? .primary : .secondary)
                                    .lineLimit(3).truncationMode(.tail)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(width: width)
                        }
                        .buttonStyle(.borderlessHover)
                        .help(name)
                        .accessibilityLabel(name)
                        .id(offset)
                    }
                }
                .padding(2)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onChange(of: index) { _, value in proxy.scrollTo(value) }
        }
    }

    @discardableResult
    private func move(_ delta: Int) -> Bool {
        let next = index + delta
        guard shownSteps.indices.contains(next) else { return false }
        jump(to: next)
        return true
    }

    private func jump(to value: Int) {
        guard value != index, shownSteps.indices.contains(value) else { return }
        index = value
        plain = nil
        requestRenders()
    }

    /// The current step first, then its neighbours, then the rest.
    private func requestRenders() {
        guard !requests.isEmpty else { return }
        let order = RecipePreviewSteps.renderOrder(count: requests.count, current: index)
        cache.request(order.map { requests[$0] }, store: store, urgent: true, owner: owner)
    }

    private func plan(for wanted: Inputs) async {
        let planIdentity = identity
        let profile = store.activeProfile
        let generation = store.profileGeneration
        // Re-checked after every wait: a newer input, a closed view or a
        // profile switch owns the preview now.
        func stale() -> Bool {
            Task.isCancelled || inputs != wanted || identity != planIdentity || store.profileGeneration != generation
        }
        if let reel {
            let length = max(0.1, reel.length)
            let first = reel.passages.first.map { $0.upperBound - $0.lowerBound }
            // An empty title: the render draws no headline card.
            let hasHeadline = !(reel.headline ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            // Each passage is a clip: the pause rules read which clip it falls in.
            let cuts = reel.passages.dropLast().reduce(into: [Double]()) { joins, passage in
                joins.append((joins.last ?? 0) + max(0, passage.upperBound - passage.lowerBound))
            }
            let library = store.bumpers
            let speech = await RecipeSnapshotPlanner.speech(videoID: reel.videoID, store: store)
            guard !stale() else { return }
            let planned = await RecipeSnapshotPlanner.plannedSteps(options: reel.options, profile: profile, length: length,
                                                                   firstClip: first, hasHeadline: hasHeadline, cuts: cuts,
                                                                   bumpers: .init(options: reel.options, library: library),
                                                                   place: .passages(reel.passages), speech: speech)
            guard !stale() else { return }
            noFootage = reel.passages.isEmpty
            plannedFor = planIdentity
            // The reel's words, speakers and people are drawn: a fix in step 3
            // renders again. These counters are this session's, so the
            // requests are memory only (`memoryOnly`).
            let content = "\(wanted.transcripts)|\(wanted.transcriptEdits)|\(wanted.tagFields)|\(wanted.videoPeople)|\(wanted.people)"
            apply(planned.steps, RecipeSnapshotPlanner.stepRequests(passages: reel.passages, scene: reel.scene,
                options: reel.options, recipeID: "nano-step-\(reel.videoID)", plan: planned, headline: reel.headline,
                contentStamp: content, store: store))
            return
        }
        let scenes = RecipeSnapshotPlanner.scenes(source: source, runVideoIDs: runVideoIDs, store: store)
        let moments = RecipeSnapshotPlanner.moments(for: recipe, scenes: scenes, store: store, seed: wanted.seed,
                                                    preferSaved: wanted.seed == 0)
        // The first moment is the footage anchor; the others are not used here.
        guard let anchor = moments.first else {
            noFootage = true
            plannedFor = planIdentity
            apply([], [])
            return
        }
        let library = store.bumpers
        let videoScenes = scenes.filter { $0.videoID == anchor.1.videoID }
        let speech = await RecipeSnapshotPlanner.speech(videoID: anchor.1.videoID, store: store)
        guard !stale() else { return }
        let planned = await RecipeSnapshotPlanner.plannedSteps(
            settings: recipe.settings, profile: profile, manualBRoll: manualBRoll, library: library,
            place: .video(time: anchor.0.time, scenes: videoScenes.filter { $0.endTime > $0.startTime }.map { $0.startTime...$0.endTime }),
            speech: speech)
        guard !stale() else { return }
        noFootage = false
        plannedFor = planIdentity
        apply(planned.steps, RecipeSnapshotPlanner.stepRequests(for: recipe, anchor: anchor, plan: planned, scenes: videoScenes, store: store))
    }

    private func apply(_ newSteps: [RecipePreviewSteps.Step], _ newRequests: [RecipeSnapshotRequest]) {
        let count = min(newSteps.count, newRequests.count)
        let shownKey = current?.key
        steps = Array(newSteps.prefix(count))
        requests = Array(newRequests.prefix(count))
        // Another Moment and an edit keep the step index where it can.
        index = min(max(0, index), max(0, count - 1))
        // The plain frame belongs to the step on screen: only a new one there
        // drops it (its task then loads the new frame).
        if current?.key != shownKey { plain = nil }
        if requests.isEmpty { cache.release(owner: owner) } else { requestRenders() }
    }

    /// The plain frame under a step that has not rendered yet.
    private func loadPlain() async {
        guard let request = current else { plain = nil; return }
        let key = request.key
        let generation = store.profileGeneration
        guard cache.image(for: key) == nil, request.step?.shows.contains(.endCard) != true, request.step?.bumperPath == nil else { return }
        let data = await store.thumbnails.thumbnail(for: request.scene.videoURL, at: request.moment.time, maxDimension: 320)
        guard !Task.isCancelled, current?.key == key, store.profileGeneration == generation else { return }
        plain = data.flatMap(NSImage.init(data:))
    }
}

/// One step's image: the render when it has landed, else the plain frame
/// (dimmed), else a swatch. Observes only its own slot.
private struct RecipeStepStill: View {
    let slot: RecipeSnapshotSlot?
    let plain: NSImage?
    let noFootage: Bool
    let label: String
    var compact = false

    var body: some View {
        Color(white: 0.11).overlay {
            ZStack {
                if let slot, let image = slot.image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .accessibilityLabel(label)
                } else if let plain {
                    Image(nsImage: plain).resizable().scaledToFill().opacity(0.85)
                        .accessibilityLabel("\(label), source frame")
                } else if noFootage, !compact {
                    Text("No footage to show this recipe on").font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(Theme.spaceS)
                }
                if slot?.pending == true {
                    ProgressView().controlSize(.mini).padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
        }
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
    }
}
