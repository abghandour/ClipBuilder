import SwiftUI

struct ProjectCardView: View {
    @Environment(AppStore.self) private var store
    let project: ProjectRecord
    let onOpen: () -> Void
    let onRename: () -> Void
    let onDuplicate: () -> Void
    let onArchive: () -> Void
    let onDelete: () -> Void
    let onDrop: ([URL]) -> Void

    var body: some View {
        // The card is one block: nothing hangs under its background.
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: Theme.spaceM) {
                    ProjectCardPictures(project: project)

                    Label(project.name, systemImage: project.isHome ? "house.fill" : "folder")
                        .font(.headline)
                        .foregroundStyle(project.isHome ? Theme.projectTint : .primary)
                        .lineLimit(2)

                    Text(project.sourceSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Theme.spaceM) {
                            ProjectCountLabel(count: project.sourceCount, noun: "source")
                            ProjectCountLabel(count: project.timelineCount, noun: "timeline")
                            ProjectCountLabel(count: project.outputCount, noun: "export")
                        }
                        VStack(alignment: .leading, spacing: Theme.spaceXS) {
                            ProjectCountLabel(count: project.sourceCount, noun: "source")
                            ProjectCountLabel(count: project.timelineCount, noun: "timeline")
                            ProjectCountLabel(count: project.outputCount, noun: "export")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    if let lastOpenedDate = project.lastOpenedDate {
                        Text("Opened \(lastOpenedDate.formatted(.relative(presentation: .named)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("Not opened yet")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(Theme.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Theme.cardRadius))
                .contentShape(.rect(cornerRadius: Theme.cardRadius))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                "\(project.name), \(project.sourceSummary), \(project.sourceCount) sources, \(project.timelineCount) timelines, \(project.outputCount) exports"
            )
        }
        // Outside the card's button, level with the "Opened" line.
        .overlay(alignment: .bottomTrailing) {
            if !project.isHome {
                Menu {
                    actions
                } label: {
                    Label("Project actions", systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Rename, duplicate, archive or delete this project")
                .accessibilityLabel("Actions for \(project.name)")
                .padding(Theme.cardPadding)
            }
        }
        .contextMenu {
            if project.isHome {
                Button("Open Home", systemImage: "house.fill", action: onOpen)
            } else {
                actions
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            onDrop(urls)
            return !urls.isEmpty
        }
    }

    @ViewBuilder
    private var actions: some View {
        Button("Rename…", systemImage: "pencil", action: onRename)
        Button("Duplicate", systemImage: "plus.square.on.square", action: onDuplicate)
        Button(
            project.archived ? "Restore" : "Archive",
            systemImage: project.archived ? "tray.and.arrow.up" : "archivebox",
            action: onArchive)
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive, action: onDelete)
    }
}

/// The card's picture strip: one to three frames share the same height, and
/// a project with nothing to draw says why.
private struct ProjectCardPictures: View {
    let project: ProjectRecord

    var body: some View {
        // The strip takes its height from the card's width; the frames are
        // drawn inside it, so a filled picture cannot widen the card.
        Color.clear
            .aspectRatio(3, contentMode: .fit)
            .overlay {
                if project.thumbnailPaths.isEmpty {
                    Rectangle().fill(.quaternary)
                        .overlay {
                            Label(project.sourceCount == 0 ? "No videos yet" : "Not on this Mac",
                                  systemImage: project.sourceCount == 0 ? "film" : "video.slash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .clipShape(.rect(cornerRadius: Theme.mediaRadius))
                } else {
                    HStack(spacing: Theme.spaceS) {
                        ForEach(project.thumbnailPaths, id: \.self) { path in
                            Color.clear
                                .overlay { VideoThumbnail(url: URL(fileURLWithPath: path), time: 0.5) }
                                .clipShape(.rect(cornerRadius: Theme.mediaRadius))
                        }
                    }
                }
            }
    }
}

private struct ProjectCountLabel: View {
    let count: Int
    let noun: String

    var body: some View {
        Text("^[\(count) \(noun)](inflect: true)")
    }
}
