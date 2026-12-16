import SwiftUI

/// One snapshot of the reel a recipe makes. Draws the cached render when it
/// has landed, else the plain source frame (or a graphite swatch when there
/// is no footage), and asks the cache to render it in the background.
struct RecipePoster: View {
    @Environment(AppStore.self) private var store
    let recipe: VideoRecipe
    /// Which of the recipe's moments: "hook", "words" or "signature".
    var role = "hook"
    var source: RecipeSnapshotSource = .profile
    var runVideoIDs: Set<Int64> = []
    /// "Another Moment" re-rolls the picks.
    var seed = 0
    var showsTime = false
    /// Draw the first step of the recipe's preview (`RecipePreviewSteps`)
    /// on the footage anchor, so nothing stacks; false draws `role`'s
    /// busiest-moment still.
    var firstStep = true
    @State private var plain: NSImage?
    /// A frame of the reel the recipe was modelled on; shown instead of a render.
    @State private var sourced: NSImage?
    /// Planned in the task below when an input changes, never per redraw:
    /// picking a moment scans scenes and the key reads the file's size.
    @State private var request: RecipeSnapshotRequest?
    private let cache = RecipeSnapshotCache.shared

    /// What the planned request depends on; cheap to compare.
    private struct Inputs: Equatable {
        // What draws: not the name or description, which change per keystroke.
        var recipeID: String
        var version: Int
        var settings: [String: JSONSetting]
        var moments: [RecipeMoment]?
        var sourceReel: RecipeSourceReel?
        var role: String
        var source: RecipeSnapshotSource
        var runVideoIDs: Set<Int64>
        var seed: Int
        var firstStep: Bool
        var generation: Int
        var scenes: Int
        var videos: Int
        var people: Int
        var profileName: String
        var styles: RecipeSnapshotPlanner.Styles
        /// Scenes and layouts are the open project's.
        var projectID: Int64?
        /// Overlay templates edited on disk.
        var templates: UInt64
    }

    private var inputs: Inputs {
        Inputs(recipeID: recipe.id, version: recipe.version, settings: recipe.settings, moments: recipe.moments, sourceReel: recipe.sourceReel, role: role, source: source, runVideoIDs: runVideoIDs, seed: seed,
               firstStep: firstStep, generation: store.profileGeneration,
               scenes: store.scenesVersion, videos: store.videosVersion, people: store.people.count,
               profileName: store.activeProfile.profileName, styles: RecipeSnapshotPlanner.Styles(store.activeProfile),
               projectID: store.activeProjectID, templates: AssetCatalogChanges.shared.revision)
    }

    private func planned() -> RecipeSnapshotRequest? {
        let scenes = RecipeSnapshotPlanner.scenes(source: source, runVideoIDs: runVideoIDs, store: store)
        let moments = RecipeSnapshotPlanner.moments(for: recipe, scenes: scenes, store: store, seed: seed,
                                                    preferSaved: seed == 0)
        // The first moment is the footage anchor of the step preview.
        let pick = firstStep ? moments.first : moments.first { $0.0.role == role } ?? moments.first
        return pick.flatMap { RecipeSnapshotPlanner.requests(for: recipe, moments: [$0], store: store).first }
    }

    var body: some View {
        let slot = request.map { cache.slot($0.key) }
        // The swatch sets the size; images fill it from an overlay, so a frame
        // of another shape never widens the poster over its neighbours.
        Color(white: 0.11).overlay {
            ZStack {
            if let sourced {
                Image(nsImage: sourced).resizable().scaledToFill()
                    .accessibilityLabel("\(recipe.name), frame of the source reel")
            } else if let slot, let image = slot.image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
                    .accessibilityLabel("\(recipe.name), \(RecipeMoments.label(role)) snapshot")
            } else if let plain {
                Image(nsImage: plain).resizable().scaledToFill().opacity(0.85)
                    .accessibilityLabel("\(recipe.name), source frame")
            } else {
                Text(RecipeDescription.aspectWord(recipe.settings)).font(.caption2.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            if sourced == nil, slot?.pending == true {
                ProgressView().controlSize(.mini).padding(4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
            if sourced == nil, showsTime, let request {
                Text(request.step == nil ? "\(RecipeMoments.label(request.moment.role)) · \(Self.time(request.moment.time))"
                     : Self.time(request.moment.time))
                    .font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(4)
            }
            }
        }
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
        .task(id: inputs) {
            // The source reel's frame, on the recipe's own cards only: a
            // re-roll or a preview on this run's footage renders as before.
            if seed == 0, source != .run, let url = recipe.sourceReel?.frameURL(recipeID: recipe.id, role: role) {
                // Decoded from Data: the file is read now, not lazily at draw.
                let image = await Task.detached(priority: .utility) { () -> NSImage? in
                    (try? Data(contentsOf: url)).flatMap(NSImage.init(data:))
                }.value
                guard !Task.isCancelled else { return }
                sourced = image
                if image != nil { request = nil; plain = nil; return }
            } else {
                sourced = nil
            }
            let generation = store.profileGeneration
            let projectID = store.activeProjectID
            // A project or profile switch while planning: the anchor is the old one's footage.
            func current() -> Bool {
                !Task.isCancelled && generation == store.profileGeneration && projectID == store.activeProjectID
            }
            var next = planned()
            if firstStep, let anchor = next {
                let planned = await RecipeSnapshotPlanner.plannedSteps(settings: recipe.settings, profile: store.activeProfile)
                guard current() else { return }
                // The first step only, laid over the whole plan's length (an end card extends the overlays).
                next = planned.steps.first.flatMap { first in
                    RecipeSnapshotPlanner.stepRequests(for: recipe, anchor: (anchor.moment, anchor.scene), steps: [first],
                                                       length: planned.length, templateStamp: planned.templateStamp,
                                                       store: store).first
                }.map { request in
                    var request = request
                    request.step?.overlayLength = RecipePreviewSteps.overlayLength(steps: planned.steps, length: planned.length)
                    return request
                }
            }
            if next?.key != request?.key {
                // The old moment's frame must not sit under the new one's label.
                if next?.scene.videoURL != request?.scene.videoURL || next?.moment.time != request?.moment.time { plain = nil }
                request = next
            }
            guard let request = next else { plain = nil; return }
            cache.request([request], store: store)
            if cache.image(for: request.key) == nil,
               let data = await store.thumbnails.thumbnail(for: request.scene.videoURL, at: request.moment.time, maxDimension: 320),
               current(), self.request?.key == request.key {
                plain = NSImage(data: data)
            }
        }
    }

    /// The largest size at `aspect` (width / height) inside `box`.
    static func size(aspect: Double, fitting box: CGSize) -> CGSize {
        let aspect = max(0.1, aspect)
        if box.width / box.height > aspect { return CGSize(width: box.height * aspect, height: box.height) }
        return CGSize(width: box.width, height: box.width / aspect)
    }

    static func time(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
