import SwiftUI

struct ProjectSidebarView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settings.selectedTab") private var settingsTab = "profile"
    @AppStorage("sidebar.instagramOpen") private var instagramOpen = true
    @AppStorage("sidebar.youTubeOpen") private var youTubeOpen = true

    private func isOpen(_ platform: ScheduledPost.Platform) -> Binding<Bool> {
        platform == .instagram ? $instagramOpen : $youTubeOpen
    }

    private func row(_ section: SidebarSection) -> some View {
        Label {
            Text(section.title)
        } icon: {
            Image(systemName: section.systemImage)
                .foregroundStyle(section.tint)
        }
        .padding(.leading, Theme.sidebarRowIndent)
        .badge(section.shortcutLabel.map { Text($0).monospaced() })
        .tag(section)
        .help(section.help)
        .accessibilityLabel(section.menuTitle)
    }

    @ViewBuilder
    private var socialRows: some View {
        if store.socialMenu.showsReport { row(.socialReport) }
        ForEach(store.socialMenu.groups) { group in
            DisclosureGroup(isExpanded: isOpen(group.platform)) {
                ForEach(group.sections) { row($0) }
            } label: {
                Label {
                    Text(group.platform.name)
                } icon: {
                    Image(systemName: group.platform.systemImage)
                        .foregroundStyle(group.platform == .instagram ? Theme.instagramTint : Theme.youTubeTint)
                }
                // Level with Social Report; the arrow sits in the margin.
                .padding(.leading, Theme.sidebarRowIndent)
            }
        }
        if store.socialMenu.canConnectMore, store.isSocialMenuReady {
            Button("Add Platform…", systemImage: "plus.circle") {
                settingsTab = "accounts"
                openSettings()
            }
            .buttonStyle(.borderlessHover)
            .lineLimit(1)
            .padding(.leading, Theme.sidebarRowIndent)
            .help("Connect Instagram or YouTube in Settings → Accounts")
        }
    }
    /// The project group's header: the current project's name, so the rows
    /// below read as "inside this project". One click opens All Projects,
    /// where projects are switched and created.
    private var projectHeader: some View {
        Button {
            store.showProjectsHome()
        } label: {
            // Same Label, icon and body font as the rows below, so the
            // project reads as the parent of those rows, not as a section
            // caption.
            Label {
                // Named on the Projects page too: the rows below open it.
                Text(store.activeProject?.name ?? "Choose a project…")
                    .bold()
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } icon: {
                Image(systemName: store.activeProject?.isHome == true ? "house.fill" : "folder")
                    .foregroundStyle(Theme.projectTint)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .textCase(nil)
        .font(.body)
        // Room between the project's name and the selected row's highlight.
        .padding(.bottom, Theme.spaceS)
        .help("Show all projects")
        .accessibilityHint("Shows all projects")
    }

    var body: some View {
        @Bindable var store = store
        VStack(spacing: Theme.spaceS) {
            List(
                selection: Binding(
                    get: { store.isShowingProjectsHome ? nil : store.selectedSection },
                    set: { section in
                        if let section {
                            if store.isShowingProjectsHome || section.projectDestination != store.selectedSection.projectDestination {
                                UITiming.sectionChanged(to: section.projectDestination.rawValue)
                            }
                            store.selectSection(section)
                        }
                    }
                )
            ) {
                Section {
                    ForEach(SidebarSection.projectSections) { section in
                        Label {
                            Text(section.title)
                        } icon: {
                            Image(systemName: section.systemImage)
                                .foregroundStyle(section.tint)
                        }
                        .padding(.leading, Theme.sidebarRowIndent)
                        .badge(section.shortcutLabel.map { Text($0).monospaced() })
                        .tag(section)
                        .disabled(store.activeProjectID == nil)
                        .help(section.help)
                    }
                } header: {
                    projectHeader
                }

                Section("Social") { socialRows }

                Section("Resources") {
                    row(.recipes)
                    ForEach(ResourceGroup.allCases) { group in
                        Label {
                            Text(group.title)
                        } icon: {
                            Image(systemName: group.systemImage).foregroundStyle(group.members[0].tint)
                        }
                        .padding(.leading, Theme.sidebarRowIndent)
                        .tag(group.member(selected: store.selectedSection, last: UserDefaults.standard.string(forKey: group.lastKey),
                                          hasProject: store.activeProjectID != nil))
                        .disabled(group == .files && store.activeProjectID == nil)
                        .help(group.help)
                    }
                }
            }
            .listStyle(.sidebar)
            // A page opened from elsewhere shows where it lives.
            .onChange(of: store.selectedSection) { _, section in
                if let platform = section.platform { isOpen(platform).wrappedValue = true }
            }
        }
        .padding(.horizontal, Theme.spaceS)
        .padding(.top, Theme.spaceS)
    }
}
