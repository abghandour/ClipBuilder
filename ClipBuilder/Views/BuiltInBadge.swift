import SwiftUI

/// Marks a recipe or look that came with Clip Builder, next to its name.
struct BuiltInBadge: View {
    var body: some View {
        Image(systemName: BuiltInItems.symbol)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize()
            .help(BuiltInItems.help)
            .accessibilityLabel(BuiltInItems.help)
    }
}
