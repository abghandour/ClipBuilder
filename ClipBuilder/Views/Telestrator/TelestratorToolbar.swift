import SwiftUI

/// The drawing tools, over the picture: one strip, the tool in hand filled.
/// What a figure looks like is set in the inspector beside the picture.
struct TelestratorToolbar: View {
    let editor: TelestratorEditor

    var body: some View {
        // Names beside the icons where they fit; icons alone in a narrow sheet.
        ViewThatFits(in: .horizontal) {
            strip(titles: true)
            strip(titles: false)
        }
        .padding(3)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .disabled(editor.isDragging || editor.isPlaying)
    }

    private func strip(titles: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(TelestratorEditor.Tool.allCases, id: \.self) { tool in
                let full = tool != .select && editor.atLimit
                TelestratorToolButton(tool: tool, selected: editor.tool == tool, showsTitle: titles) {
                    editor.choose(tool)
                }
                .disabled(full)
                .help(full ? "A drawing can contain at most 12 figures. Delete one to draw another." : tool.help)
                if tool == .select { Divider().frame(height: 16).padding(.horizontal, 2) }
            }
        }
    }
}

private struct TelestratorToolButton: View {
    let tool: TelestratorEditor.Tool
    let selected: Bool
    let showsTitle: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: tool.symbol).frame(width: 16)
                if showsTitle { Text(tool.label).lineLimit(1).fixedSize() }
            }
            .fontWeight(selected ? .semibold : .regular)
            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, showsTitle ? 9 : 7)
            .frame(maxWidth: .infinity, minHeight: 26)
            .background(selected ? AnyShapeStyle(Color.accentColor)
                        : hovering && enabled ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: Theme.mediaRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .accessibilityLabel(tool.label)
        .accessibilityValue(selected ? "Selected" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
