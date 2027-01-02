import SwiftUI

struct ProjectWorkspaceDetail: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        ProjectWorkspacePages()
            // Retain pages within this workspace, never across projects or profiles.
            .id("\(store.profileGeneration):\(store.activeProjectID ?? -1)")
    }
}

private struct ProjectWorkspacePages: View {
    @Environment(AppStore.self) private var store
    @State private var visited: Set<SidebarSection> = []
    @FocusState private var focusedPage: SidebarSection?
    /// The page whose controls stay enabled. Trails `destination` until the
    /// page left has given up the keyboard (see `pageChanged`).
    @State private var enabledPage: SidebarSection?
    @State private var paneFocus = WorkspacePaneFocus()

    private var destination: SidebarSection { store.selectedSection.projectDestination }
    private var showsProject: Bool { !store.isShowingProjectsHome && store.activeProjectID != nil }

    /// Every project destination stays mounted once visited: memory is spent
    /// so switching back never rebuilds the page or reruns its appear-time work.
    private static let retainedDestinations: [SidebarSection] = [
        .sources, .scenes, .wizard, .timelines, .outputs, .people, .socialReport, .instagram, .instagramReports, .instagramSchedule,
        .youTubePosts, .youTubeReports, .youTubeSchedule,
        .screenCrops, .effects, .looks, .recipes, .bumpers, .text, .images, .music
    ]

    var body: some View {
        VStack(spacing: 0) {
            if showsProject, let group = ResourceGroup.containing(destination) {
                Picker(group.title, selection: Binding(get: { destination }, set: { store.selectSection($0) })) {
                    ForEach(group.members) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .padding(.vertical, Theme.spaceS)
                .frame(maxWidth: .infinity)
                Divider()
            }
            pages
        }
    }

    private var pages: some View {
        ZStack {
            ForEach(Self.retainedDestinations, id: \.self) { section in
                if visited.contains(section) || (showsProject && destination == section) {
                    retained(section) { WorkspacePage(section: section) }
                }
            }
            otherPage
        }
        .background(WorkspacePaneAnchor(focus: paneFocus))
        .onChange(of: destination, initial: true) { _, _ in pageChanged() }
        .onChange(of: store.isShowingProjectsHome) { _, _ in pageChanged() }
    }

    private func retained<Content: View>(_ section: SidebarSection,
                                         @ViewBuilder content: () -> Content) -> some View {
        let visible = showsProject && destination == section
        return content()
            .environment(\.workspacePageVisible, visible)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .disabled(!visible && enabledPage != section)
            .accessibilityHidden(!visible)
            .focusable(visible)
            .focusEffectDisabled()
            .focused($focusedPage, equals: section)
            .focusSection()
    }

    private func pageChanged() {
        let section = destination
        let projectID = store.activeProjectID
        let generation = store.profileGeneration
        if showsProject { visited.insert(section) }
        if let group = ResourceGroup.containing(section) { UserDefaults.standard.set(section.rawValue, forKey: group.lastKey) }
        // AppKit looks for the next key view when the focused button is
        // disabled. During a SwiftUI update that search re-enters the update
        // and never returns, so the keyboard is released before the page
        // left is disabled.
        paneFocus.release()
        enabledPage = showsProject ? section : nil
        focusedPage = nil
        // Let visibility and the destination's layout update before closing the signpost.
        DispatchQueue.main.async {
            guard destination == section, store.activeProjectID == projectID,
                  store.profileGeneration == generation else { return }
            if showsProject && Self.retainedDestinations.contains(section) {
                focusedPage = section
            }
            UITiming.responseReady(screen: "Sidebar", what: section.rawValue)
        }
    }

    @ViewBuilder
    private var otherPage: some View {
        if destination == .text, !store.isShowingProjectsHome, store.activeProjectID == nil {
            TextLooksView(tab: TextLooksTab.tab(for: store.selectedSection) ?? TextLooksTab.remembered())
                .id(store.activeProfile.profileName)
        } else if destination == .recipes, !store.isShowingProjectsHome, store.activeProjectID == nil {
            // Recipes are profile-wide: no project needs to be open.
            RecipesView().id(store.activeProfile.profileName)
        } else if store.selectedSection == .learned && !store.isShowingProjectsHome {
            LearnedPreferencesView()
        } else if !showsProject {
            ProjectsHomeView()
        } else if destination == .projects {
            ProjectsHomeView()
        }
    }
}

/// One page, by its name alone. Built inside the workspace's own body, every
/// visited page was made anew on each switch and drew itself again, hidden
/// or not; behind this view a page follows only what it reads.
private struct WorkspacePage: View {
    @Environment(AppStore.self) private var store
    let section: SidebarSection

    @ViewBuilder
    var body: some View {
        switch section {
        case .sources: AnalyzeView()
        case .scenes: ProjectScenesView()
        case .wizard: WizardHostView()
        case .timelines:
            if store.openTimelineID == nil {
                TimelinesView()
            } else {
                BuilderView()
            }
        case .outputs: LibraryView()
        case .people: PeopleView()
        case .instagram: InstagramView(tab: .posts)
        case .instagramReports: InstagramView(tab: .reports)
        case .instagramSchedule: ScheduleView(platform: .instagram)
        case .youTubePosts: YouTubePostsView()
        case .youTubeReports: YouTubeReportsView()
        case .youTubeSchedule: ScheduleView(platform: .youtube)
        case .socialReport: SocialReportView()
        case .screenCrops: ScreenCropsView()
        case .effects: TransitionsView()
        case .looks: LooksView()
        case .recipes: RecipesView()
        case .bumpers: AssetBrowserView(kind: .bumpers)
        case .text:
            TextLooksView(tab: TextLooksTab.tab(for: store.selectedSection) ?? TextLooksTab.remembered())
                .id(store.activeProfile.profileName)
        case .images: AssetBrowserView(kind: .images)
        case .music: AssetBrowserView(kind: .music)
        default: EmptyView()
        }
    }
}
