import SwiftUI

/// Beside the picture: the figures in the order they are drawn, what the
/// selected one looks like, and the timing of the whole drawing.
struct TelestratorInspector: View {
    @Bindable var editor: TelestratorEditor

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                TelestratorCard { TelestratorFigureList(editor: editor) }
                TelestratorCard { TelestratorFigureControls(editor: editor) }
                TelestratorCard { TelestratorTimingControls(editor: editor) }
                TelestratorCard { TelestratorCommentaryControls(editor: editor) }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .disabled(editor.isDragging || editor.isPlaying)
    }
}

struct TelestratorCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) { content }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
    }
}

/// A labelled control in the inspector: labels end on one column.
struct TelestratorRow<Control: View>: View {
    static var labelWidth: CGFloat { 80 }
    let label: String
    var alignment = VerticalAlignment.center
    @ViewBuilder let control: Control

    init(_ label: String, alignment: VerticalAlignment = .center, @ViewBuilder control: () -> Control) {
        self.label = label
        self.alignment = alignment
        self.control = control()
    }

    var body: some View {
        HStack(alignment: alignment, spacing: Theme.spaceS) {
            Text(label).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                .frame(width: Self.labelWidth, alignment: .trailing)
                .accessibilityHidden(true) // The control carries the label.
            control.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TelestratorFigureList: View {
    let editor: TelestratorEditor
    private static let rowHeight: CGFloat = 28

    var body: some View {
        HStack(spacing: Theme.spaceS) {
            SectionLabel("Figures, in drawing order")
            Spacer(minLength: 0)
            Button(action: editor.undo) {
                Label("Undo", systemImage: "arrow.uturn.backward").lineLimit(1).fixedSize()
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(editor.undoDrawing == nil)
            .help("Undo the last change")
            Button(role: .destructive, action: editor.clear) {
                Label("Clear All", systemImage: "trash").lineLimit(1).fixedSize()
            }
            .disabled(editor.drawing.figures.isEmpty)
            .help("Remove every figure from the picture. Undo brings them back.")
        }
        .controlSize(.small)
        if editor.drawing.figures.isEmpty {
            Text("Choose a tool above and drag on the picture to draw.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            // A List for its native drag to reorder; it is as tall as its rows
            // and the inspector scrolls, not the list.
            // Rows are keyed by the figure's own id, so a reorder moves a row and its selection.
            List(selection: Binding(get: { editor.selectedRowID }, set: { editor.selectRow($0) })) {
                ForEach(Array(zip(editor.rowIDs, editor.drawing.figures).enumerated()), id: \.element.0) { index, item in
                    row(index, item.1)
                        .tag(item.0)
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                        .listRowSeparator(.hidden)
                }
                .onMove { editor.move(from: $0, to: $1) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .environment(\.defaultMinListRowHeight, Self.rowHeight)
            .frame(height: CGFloat(editor.drawing.figures.count) * Self.rowHeight + 4)
            if editor.drawing.figures.count > 1 {
                Text("Drag a figure to change when it is drawn.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        if editor.atLimit {
            Text("12-figure limit reached. Delete a figure to draw another.")
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ index: Int, _ figure: Telestration.Figure) -> some View {
        let rgb = figure.color.components
        return HStack(spacing: Theme.spaceS) {
            Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text("\(index + 1)").font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary).frame(width: 14, alignment: .trailing)
            Circle().fill(Color(red: Double(rgb.red), green: Double(rgb.green), blue: Double(rgb.blue)))
                .overlay { Circle().strokeBorder(.black.opacity(0.4)) }
                .frame(width: 10, height: 10)
            Text(figure.label).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Button("Delete", systemImage: "trash", role: .destructive) { editor.delete(index) }
                .labelStyle(.iconOnly).buttonStyle(.borderlessHover).controlSize(.small)
                .help("Delete this figure")
        }
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .help("Drag to change the drawing order")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Figure \(index + 1), \(figure.color.rawValue) \(figure.label)")
        // Dragging is the pointer's way to reorder; these are the keyboard's and VoiceOver's.
        .accessibilityAction(named: "Draw earlier") { editor.move(index, by: -1) }
        .accessibilityAction(named: "Draw later") { editor.move(index, by: 1) }
        .accessibilityAction(named: "Delete") { editor.delete(index) }
        .contextMenu {
            Button("Draw Earlier", systemImage: "chevron.up") { editor.move(index, by: -1) }
                .disabled(index == 0)
            Button("Draw Later", systemImage: "chevron.down") { editor.move(index, by: 1) }
                .disabled(index == editor.drawing.figures.count - 1)
        }
    }
}

/// How the selected figure looks; with nothing selected, how the next one will.
struct TelestratorFigureControls: View {
    let editor: TelestratorEditor

    private var title: String {
        guard let index = editor.selected, let figure = editor.selectedFigure else { return "New figures" }
        return "Selected: \(index + 1). \(figure.kind.label)"
    }

    var body: some View {
        SectionLabel(title)
        TelestratorRow("Color") {
            HStack(spacing: 6) {
                ForEach(Telestration.Figure.Color.allCases, id: \.self) { color in
                    let rgb = color.components
                    Button { editor.setColor(color) } label: {
                        Circle()
                            .fill(Color(red: Double(rgb.red), green: Double(rgb.green), blue: Double(rgb.blue)))
                            .overlay { Circle().strokeBorder(.black.opacity(0.4)) }
                            .overlay {
                                if editor.color == color {
                                    Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(.black)
                                }
                            }
                            .frame(width: 20, height: 20)
                            .padding(2)
                            .overlay { if editor.color == color { Circle().strokeBorder(.primary, lineWidth: 1.5) } }
                    }
                    .buttonStyle(.borderlessHover)
                    .accessibilityLabel(color.rawValue.capitalized)
                    .accessibilityValue(editor.color == color ? "Selected" : "")
                    .help("\(color.rawValue.capitalized) stroke")
                }
            }
        }
        // An icon has no stroke to thicken.
        if !editor.showsSymbols { TelestratorRow("Thickness") {
            Picker("Thickness", selection: Binding(get: { editor.width }, set: { editor.setWidth($0) })) {
                ForEach(Array(Telestration.Figure.widths.enumerated()), id: \.offset) { index, width in
                    Text(["Thin", "Medium", "Thick"][index]).tag(width)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
        } }
        TelestratorRow("Look") {
            Picker("Look", selection: Binding(get: { editor.style }, set: { editor.setStyle($0) })) {
                ForEach(Telestration.Figure.Style.allCases, id: \.self) { style in
                    Text(style.rawValue.capitalized).tag(style)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
            .help("Flat is a solid colour with a dark edge. Neon glows.")
        }
        if editor.canCurve {
            TelestratorRow("Shape") {
                Picker("Shape", selection: Binding(get: { editor.showsCurved }, set: { editor.setCurved($0) })) {
                    Text("Straight").tag(false)
                    Text("Curved").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
                .help("A curved line or arrow bends through its middle handle. With Select, drag that handle on the picture to shape the curve.")
            }
        }
        if editor.canSetHead {
            TelestratorRow("Arrow head") {
                Toggle("Arrow head", isOn: Binding(get: { editor.showsHead }, set: { editor.setHead($0) }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .help("Ends the line with an arrow head")
            }
        }
        if editor.showsSymbols {
            TelestratorRow("Icon", alignment: .top) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 4), alignment: .leading, spacing: 4) {
                    ForEach(Telestration.Figure.symbols, id: \.self) { symbol in
                        Button { editor.setSymbol(symbol) } label: {
                            Image(systemName: symbol).frame(width: 18, height: 18)
                        }
                        .buttonStyle(.bordered)
                        .tint(editor.symbol == symbol ? .accentColor : .secondary)
                        .accessibilityLabel(Self.symbolLabel(symbol))
                        .accessibilityValue(editor.symbol == symbol ? "Selected" : "")
                        .help(Self.symbolLabel(symbol))
                    }
                }
            }
        }
        if editor.selected != nil {
            TelestratorRow("Stays on") {
                HStack(spacing: 6) {
                    Slider(value: Binding(get: { editor.selectedLinger }, set: { editor.setLinger($0) }),
                           in: 0...3, step: 0.1, onEditingChanged: editor.controlEditing)
                        .accessibilityLabel("Stays on after the drawing")
                        .accessibilityValue("\(editor.selectedLinger.formatted(.number.precision(.fractionLength(1)))) seconds")
                    Text("\(editor.selectedLinger.formatted(.number.precision(.fractionLength(1)))) s")
                        .monospacedDigit().lineLimit(1).fixedSize()
                        .frame(width: TelestratorTimingControls.valueWidth, alignment: .trailing)
                }
            }
            .help("Keeps this figure on screen while the picture moves again")
            Text(editor.drawing.motion == nil ? "Extra time this figure stays after the pause ends."
                 : "Extra time this figure stays after the others clear.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, TelestratorRow<EmptyView>.labelWidth + Theme.spaceS)
        }
    }

    private static func symbolLabel(_ symbol: String) -> String {
        switch symbol {
        case "brain": "Brain"
        case "eye": "Eye"
        case "exclamationmark.triangle": "Warning"
        case "bolt.fill": "Lightning"
        case "target": "Target"
        case "shield": "Shield"
        case "figure.boxing": "Boxer"
        default: "Repeat"
        }
    }
}
