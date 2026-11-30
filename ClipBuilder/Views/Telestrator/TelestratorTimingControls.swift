import Foundation
import SwiftUI

/// The timing of the whole drawing: what the picture does under it, how fast
/// each figure is drawn, how long the finished drawing holds.
struct TelestratorTimingControls: View {
    static var valueWidth: CGFloat { 46 }
    @Bindable var editor: TelestratorEditor

    var body: some View {
        SectionLabel("Timing, whole drawing")
        if editor.allowsMotion {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Text("Picture while drawing").foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    .accessibilityHidden(true)
                Picker("Picture while drawing", selection: Binding(get: { editor.drawing.motion },
                                                                   set: { editor.setMotion($0) })) {
                    Text(TelestrationPlayback.label(nil)).tag(Double?.none)
                    ForEach(Telestration.motionRates, id: \.self) { rate in
                        Text(rate == 1 ? "Normal" : TelestrationPlayback.label(rate)).tag(Double?.some(rate))
                    }
                }
                .pickerStyle(.segmented).labelsHidden()
                .frame(maxWidth: .infinity)
                .help("Paused freezes the picture while the figures are drawn. A speed keeps it moving under them, slowed to that share of the clip's speed.")
            }
        }
        TelestratorRow("Draw each in") {
            HStack(spacing: 6) {
                Slider(value: $editor.drawing.drawSpeed, in: 0.15...2, step: 0.05,
                       onEditingChanged: editor.controlEditing)
                    .accessibilityLabel("Drawing speed, seconds per figure")
                Text("\(editor.drawing.drawSpeed, format: .number.precision(.fractionLength(2))) s")
                    .monospacedDigit().lineLimit(1).fixedSize()
                    .frame(width: Self.valueWidth, alignment: .trailing)
            }
            .help("How long each figure takes to draw")
        }
        TelestratorRow("Then hold") {
            HStack(spacing: 6) {
                Slider(value: $editor.drawing.stay, in: 0.5...max(Telestration.sliderStay, editor.drawing.stay), step: 0.1,
                       onEditingChanged: editor.controlEditing)
                    .accessibilityLabel("Stays for, seconds")
                Text("\(editor.drawing.stay, format: .number.precision(.fractionLength(1))) s")
                    .monospacedDigit().lineLimit(1).fixedSize()
                    .frame(width: Self.valueWidth, alignment: .trailing)
            }
            .help("How long the finished drawing stays before it fades")
        }
        Divider()
        summary
    }

    /// What the reel does at this moment.
    @ViewBuilder private var summary: some View {
        let length = editor.drawing.duration.formatted(.number.precision(.fractionLength(2)))
        let span = editor.drawing.sourceSpan.formatted(.number.precision(.fractionLength(2)))
        Group {
            if let motion = editor.drawing.motion {
                if editor.motionFits {
                    Label("In the reel: \(length) s at \(motion >= 1 ? "normal speed" : TelestrationPlayback.label(motion) + " speed"), using \(span) s of footage.",
                          systemImage: "clock")
                        .foregroundStyle(.secondary)
                } else {
                    Label("Needs \(span) s of footage after this moment, the clip has \(editor.footageRoom, format: .number.precision(.fractionLength(2))) s: the picture will pause instead.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } else {
                Label("In the reel: the picture pauses for \(length) s.", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout).monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
    }
}
