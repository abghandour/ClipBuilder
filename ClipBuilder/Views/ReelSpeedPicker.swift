import SwiftUI

/// How fast the finished reel plays (`ReelSpeed`): Express, the full wizard,
/// the recipe editor and the Builder.
struct ReelSpeedPicker: View {
    static let caption = "The whole reel, dubs included, at the same pitch. Dub lines already said fast to fit are not hurried more, and the music keeps its own tempo."
    @Binding var speed: Double?

    var body: some View {
        // One kept by a recipe that the menu does not list is still shown.
        let shown = ReelSpeed.valid(speed)
        Picker("Speed", selection: Binding(get: { shown }, set: { speed = $0 })) {
            Text(ReelSpeed.label(nil)).tag(Double?.none)
            ForEach(ReelSpeed.choices + (shown.map { ReelSpeed.choices.contains($0) ? [] : [$0] } ?? []), id: \.self) { choice in
                Text(ReelSpeed.label(choice)).tag(Double?.some(choice))
            }
        }
        .labelsHidden().pickerStyle(.menu)
        .lineLimit(1).fixedSize()
        .accessibilityLabel("Speed")
    }
}

/// Builder inspector section: the export a little faster.
struct ReelSpeedInspector: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        InspectorSection("Speed") {
            ReelSpeedPicker(speed: Binding(get: { ReelSpeed.valid(store.builder.document.reelSpeed?.speed) },
                                           set: { store.builder.setReelSpeed($0) }))
                .help(ReelSpeedPicker.caption)
            Text("Applies to exports. The timeline and previews stay at normal speed.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
    }
}
