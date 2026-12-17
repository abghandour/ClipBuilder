import SwiftUI

/// "Avoid text and faces" (docs/Text-Avoidance-Plan.md): each text element
/// has its own switch, in a row under that element's settings; the allowed
/// overlap is one row for the recipe. Rows hide their controls' labels, so
/// these controls carry no visible text of their own.
struct TextAvoidanceToggle: View {
    let kind: TextAvoidanceOptions.Kind
    @Binding var values: TextAvoidanceValues

    var body: some View {
        Toggle("\(TextAvoidanceOptions.label(kind)): avoid text and faces", isOn: Binding(
            get: { values.isOn(kind) }, set: { values.set(kind, $0) }))
            .help("\(TextAvoidanceOptions.label(kind)) move just enough not to cover other text or a face")
    }
}

struct TextAvoidanceTolerance: View {
    @Binding var values: TextAvoidanceValues

    var body: some View {
        HStack(spacing: Theme.spaceS) {
            Stepper("Allowed overlap", value: Binding(get: { values.tolerance }, set: { values.toleranceSeconds = $0 == TextAvoidanceOptions.defaultTolerance ? nil : $0 }),
                    in: TextAvoidanceOptions.toleranceRange, step: 0.5)
                .labelsHidden().fixedSize()
                .accessibilityValue(String(format: "%.1f seconds", values.tolerance))
            Text(String(format: "%.1f s", values.tolerance))
                .monospacedDigit().lineLimit(1).fixedSize()
                .accessibilityHidden(true)
        }
        .help("How long text may cover other text or a face before it moves")
    }
}

enum TextAvoidanceCopy {
    static let rowLabel = "Avoid text and faces"
    static let caption = "Text with Avoid text and faces on moves just enough not to cover other text or a face. A clash shorter than the allowed overlap is left alone. When two clash, the one that appears later moves."
}
