import SwiftUI

/// One frame of the reel with its look on. Like the wizard's placement
/// preview, but it shows only the caption of whoever is talking, not
/// samples for the others.
struct NeoStill: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let clip: NeoClip
    /// A scene of the video, set to the clip.
    let scene: SceneRecord
    let options: WizardOptions
    let time: Double
    @State private var model: WizardPreviewModel

    init(video: VideoRecord, clip: NeoClip, scene: SceneRecord, options: WizardOptions, time: Double, thumbnails: ThumbnailService) {
        self.video = video
        self.clip = clip
        self.scene = scene
        self.options = options
        // To the frame, about, so dragging the playhead does not reload for nothing.
        self.time = min(clip.end, max(clip.start, (time * 20).rounded() / 20))
        _model = State(initialValue: WizardPreviewModel(thumbnails: thumbnails))
    }

    private struct Key: Equatable {
        var picture: PreviewKey
        var range: ClosedRange<Double>
        var versions: [Int]
    }

    private func picture(revision: Int) -> PreviewKey {
        PreviewKey(options: options, scene: scene, profile: store.activeProfile, contentRevision: revision,
                   overlayTexts: options.fixedOverlayTexts ?? [], time: time)
    }

    private var versions: [Int] {
        [store.profileGeneration, store.transcriptCountsVersion, store.personTagFieldsVersion, store.videosVersion, store.scenesVersion]
    }

    var body: some View {
        Color.black
            .overlay {
                if let error = model.error {
                    Text(error).font(.caption).foregroundStyle(.white).multilineTextAlignment(.center).padding(Theme.spaceM)
                } else if let image = model.image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .accessibilityLabel("Still of the finished reel")
                }
            }
            .overlay {
                GeometryReader { geometry in
                    PlatformChromeLayer(size: geometry.size, safeAreaSettings: options.renderSettings.platformSafeArea, safeAreaOnly: nil)
                }
                .allowsHitTesting(false)
            }
            .overlay {
                if model.isRendering || model.isLoadingScene {
                    ProgressView().controlSize(.small).padding(Theme.spaceS)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Updating preview")
                }
            }
            .clipped()
            .task(id: Key(picture: picture(revision: 0), range: clip.range, versions: versions)) { await load() }
            .onDisappear { model.cancel() }
    }

    private func load() async {
        // A playhead being dragged, or a headline being typed.
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let profile = store.activeProfile
        model.setScenes([scene])
        await model.loadScene(scene, database: store.database, people: store.people, language: options.effectiveCaptionLanguage,
            tagStyleID: options.nameTagStyleID, profile: profile, options: options, range: clip.range, time: time,
            snapshotKey: "neo|\(video.id)|\(options.effectiveCaptionLanguage ?? "")|\(options.nameTagStyleID ?? "")|\(versions)")
        guard !Task.isCancelled, model.isSceneCurrent, let loaded = model.scene else { return }
        model.update(key: picture(revision: model.contentRevision)) {
            .init(scene: loaded, options: options, profile: profile, templates: model.templates, frameData: Data(), shownSpeakers: nil)
        }
    }
}
