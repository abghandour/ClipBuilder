import SwiftUI

/// The words of a drawing: the text shown over the paused picture, and the
/// sentence said as each figure is drawn. "Pace to the Script" times the
/// figures and the hold to the sentences.
struct TelestratorCommentaryControls: View {
    @Bindable var editor: TelestratorEditor
    @FocusState private var typing: Bool

    private var paced: Telestration { TelestrationScript.paced(editor.drawing) }

    var body: some View {
        HStack(spacing: Theme.spaceS) {
            SectionLabel("Commentary")
            Spacer(minLength: 0)
            Button {
                editor.remember()
                editor.drawing = paced
            } label: {
                Label("Pace to the Script", systemImage: "metronome").lineLimit(1).fixedSize()
            }
            .controlSize(.small)
            .disabled(!TelestrationScript.hasScript(editor.drawing) || paced == editor.drawing)
            .help("Start each figure when its sentence starts, and hold the drawing until the last word")
        }
        TelestratorRow("Kicker") {
            TextField("Two or three words", text: caption(\.kicker)).focused($typing)
                .accessibilityLabel("Kicker")
        }
        TelestratorRow("Line") {
            TextField("Shown over the paused picture", text: caption(\.line), axis: .vertical).focused($typing)
                .accessibilityLabel("Line")
        }
        if !editor.drawing.figures.isEmpty {
            Divider()
            Text("Said as each figure is drawn").foregroundStyle(.secondary).lineLimit(1)
            ForEach(Array(zip(editor.rowIDs, editor.drawing.figures.indices)), id: \.0) { _, index in
                figureRow(index)
            }
        }
        TelestratorRow("Closing", alignment: .firstTextBaseline) {
            TextField("Said after the last figure", text: Binding(get: { editor.drawing.summary ?? "" },
                                                                 set: { editor.drawing.summary = $0.isEmpty ? nil : $0 }),
                      axis: .vertical).focused($typing)
                .accessibilityLabel("Closing sentence")
        }
        // One undo step per visit to the fields, like a slider drag.
        .onChange(of: typing) { _, focused in editor.controlEditing(focused) }
        if TelestrationScript.hasScript(editor.drawing) {
            Text("About \(spokenSeconds, format: .number.precision(.fractionLength(1))) s to say, at an unhurried pace.")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var spokenSeconds: Double {
        (editor.drawing.figures.compactMap(\.say) + [editor.drawing.summary].compactMap { $0 })
            .reduce(0) { $0 + TelestrationScript.seconds(for: $1) }
    }

    @ViewBuilder private func figureRow(_ index: Int) -> some View {
        let figure = editor.drawing.figures[index]
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                Text("\(index + 1)").font(.caption.monospacedDigit().weight(.semibold))
                    .frame(width: 14, alignment: .trailing)
                TextField(figure.label, text: Binding(get: {
                    editor.drawing.figures.indices.contains(index) ? editor.drawing.figures[index].say ?? "" : ""
                }, set: { value in
                    guard editor.drawing.figures.indices.contains(index) else { return }
                    editor.drawing.figures[index].say = value.isEmpty ? nil : value
                }), axis: .vertical)
                .focused($typing)
                .accessibilityLabel("Sentence for figure \(index + 1), \(figure.label)")
            }
            HStack(spacing: 6) {
                Text("Wait").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    .frame(width: 14 + Theme.spaceS + 26, alignment: .trailing)
                Slider(value: Binding(get: {
                    editor.drawing.figures.indices.contains(index) ? editor.drawing.figures[index].waited : 0
                }, set: { value in
                    guard editor.drawing.figures.indices.contains(index) else { return }
                    editor.drawing.figures[index].wait = value >= 0.05 ? value : nil
                }), in: 0...max(8, figure.waited), step: 0.1, onEditingChanged: editor.controlEditing)
                    .controlSize(.mini)
                    .accessibilityLabel("Wait before figure \(index + 1), seconds")
                Text("\(figure.waited, format: .number.precision(.fractionLength(1))) s")
                    .font(.caption).monospacedDigit().lineLimit(1).fixedSize()
                    .frame(width: TelestratorTimingControls.valueWidth, alignment: .trailing)
            }
            .help("How long the picture waits before this figure starts drawing")
        }
    }

    private func caption(_ field: WritableKeyPath<Telestration.Caption, String?>) -> Binding<String> {
        Binding(get: { editor.drawing.caption?[keyPath: field] ?? "" }, set: { value in
            var caption = editor.drawing.caption ?? Telestration.Caption()
            caption[keyPath: field] = value.isEmpty ? nil : value
            editor.drawing.caption = caption.kicker == nil && caption.line == nil ? nil : caption
        })
    }
}
