import SwiftUI

/// The find field of a page's controls row: types to filter, clears with the x.
struct FindField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: Theme.spaceXS) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(prompt, text: $text).textFieldStyle(.plain).lineLimit(1)
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).fixedSize()
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        .frame(minWidth: 110, maxWidth: 240)
    }
}
