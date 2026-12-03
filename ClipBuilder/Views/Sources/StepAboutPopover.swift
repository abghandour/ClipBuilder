import SwiftUI

/// What one analysis step does, what it needs and what its result is for.
/// Opened from the step's name in the Analysis checklist.
struct StepAboutPopover: View {
    let title: String
    let about: FileStepSummary.Kind.About
    /// The file's own state for this step; empty leaves the line out.
    let status: String

    init(row: FileStepSummary.Row) {
        title = row.title
        about = row.kind.about
        status = row.detail.isEmpty ? "" : "\(row.state.label). \(row.detail)"
    }

    init(title: String, about: FileStepSummary.Kind.About, status: String) {
        self.title = title
        self.about = about
        self.status = status
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text(title)
                .font(.headline)
            Text(about.does)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Theme.spaceM, verticalSpacing: Theme.spaceS) {
                if let needs = about.needs { fact("Needs", needs) }
                fact("Used for", about.usedFor)
                fact("Runs on", about.runsOn)
                if !status.isEmpty { fact("This file", status) }
            }
        }
        .padding()
        .frame(width: 360, alignment: .leading)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).fixedSize()
            Text(value)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
