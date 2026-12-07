import SwiftUI

/// Settings › AI › On-Device: what finds the fighters' bodies in fight
/// footage (strike highlights, fight scoring, technique drawings).
struct FighterBodyDetectorSection: View {
    @Environment(AppStore.self) private var store

    private var available: Bool { FighterPose.loadable }

    var body: some View {
        Section("Fight footage") {
            Picker("Body detector", selection: Binding(
                get: { FighterPose.Backend(setting: store.settings.ai.bodyDetector) },
                set: {
                    store.settings.ai.bodyDetector = $0 == .fighterModel ? nil : $0.rawValue
                    store.saveSettings()
                }
            )) {
                ForEach(FighterPose.Backend.allCases) { backend in
                    Text(backend.label).tag(backend)
                }
            }
            FormCaption(available
                ? "Finds both fighters and their joints for strike highlights, fight scoring and technique drawings. The fighter model finds both fighters in about 9 of 10 strike frames; Apple Vision in about half."
                : "The fighter model could not load on this Mac, so Apple Vision is used.")
        }
    }
}
