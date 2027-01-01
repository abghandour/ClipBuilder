import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What the app needs before the first reel, with the fix beside each part
/// (docs/First-Run-Setup-Plan.md).
struct SetupSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var model = ProviderStatusModel()
    @State private var probed = false

    @State private var missingTools: [String] = []

    /// Tools this sheet can install by itself, the recommended one first.
    private static let installable = ["claude", "codex", "antigravity"].filter(ProviderCLIInstaller.canInstall)

    private var binaries: [String: String] {
        Dictionary(uniqueKeysWithValues: AICatalog.providers.map { provider in
            let configured = store.settings.ai.providers[provider.key]?.bin
            return (provider.key, configured.flatMap { $0.isEmpty ? nil : $0 } ?? provider.bin)
        })
    }

    private var setup: FirstRunSetup {
        .make(signedInTools: model.items.count { $0.state == .signedIn }, profileName: store.activeProfile.profileName,
              brandName: store.activeProfile.brandName, logoPath: store.activeProfile.logoPath,
              accentColor: store.activeProfile.accentColor, videos: store.videos.count)
    }

    var body: some View {
        @Bindable var store = store
        let done = setup.done
        VStack(alignment: .leading, spacing: Theme.spaceL) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set Up Clip Builder").font(.title2.bold())
                Text("Three things before your first reel. You can come back from Help › Set Up Clip Builder.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !store.teamSync.attached { team }
            step("AI tools", done: done.contains(.aiTools),
                 detail: "Finding scenes, planning reels and writing captions run through an AI tool you are signed in to. One is enough.") {
                tools
            }
            if !missingTools.isEmpty || store.isInstallingTools {
                step("Video tools", done: false, detail: "Clip Builder reads and makes videos with \(missingTools.isEmpty ? "ffmpeg" : missingTools.joined(separator: " and ")).") {
                    if store.isInstallingTools {
                        HStack(spacing: Theme.spaceS) {
                            ProgressView().controlSize(.small)
                            Text("Installing. It can take a few minutes.").foregroundStyle(.secondary).lineLimit(1)
                        }
                    } else {
                        Button("Install") { store.installMissingTools() }.fixedSize()
                    }
                }
            }
            step("Brand kit", done: done.contains(.brandKit),
                 detail: "Used by headlines, watermarks and end cards. Saved with the “\(store.activeProfile.profileName)” profile.") {
                Grid(alignment: .leading, horizontalSpacing: Theme.spaceM, verticalSpacing: Theme.spaceS) {
                    GridRow {
                        Text("Brand name").gridColumnAlignment(.trailing)
                        TextField("Brand name", text: $store.activeProfile.brandName, prompt: Text("Shown on headlines"))
                            .labelsHidden().textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Logo")
                        HStack(spacing: Theme.spaceS) {
                            if !store.activeProfile.logoPath.isEmpty {
                                Text((store.activeProfile.logoPath as NSString).lastPathComponent)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Button(store.activeProfile.logoPath.isEmpty ? "Choose Logo…" : "Change…", action: chooseLogo)
                                .fixedSize().help("A PNG with a transparent background works best")
                        }
                    }
                    GridRow {
                        Text("Accent color")
                        TextField("Accent color", text: $store.activeProfile.accentColor, prompt: Text("#E31B23"))
                            .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 110)
                    }
                }
            }
            step("First video", done: done.contains(.footage),
                 detail: "A podcast, a fight, an interview: anything to cut reels from.") {
                Button(done.contains(.footage) ? "Open Sources" : "Add a Video in Sources") {
                    store.selectSection(.sources)
                    dismiss()
                }
                .fixedSize()
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.spaceL)
        .frame(width: 520)
        .modalCloseButton { dismiss() }
        // Settings saves when it closes; here every edit is saved by itself.
        .onChange(of: [store.activeProfile.brandName, store.activeProfile.logoPath, store.activeProfile.accentColor]) {
            store.scheduleActiveProfileSave()
        }
        .task {
            await model.refresh(binaries: binaries, force: true)
            probed = true
            missingTools = await Task.detached { ToolInstaller.missingTools }.value
        }
        .onChange(of: store.isInstallingTools) { _, installing in
            guard !installing else { return }
            Task { missingTools = await Task.detached { ToolInstaller.missingTools }.value }
        }
        .onChange(of: store.installingProviderCLIs) { _, installing in
            guard installing.isEmpty else { return }
            Task { await model.refresh(binaries: binaries, force: true) }
        }
        // Back from installing a tool or signing in elsewhere.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh(binaries: binaries, force: true) }
        }
    }

    @ViewBuilder
    private var tools: some View {
        if !probed {
            HStack(spacing: Theme.spaceS) {
                ProgressView().controlSize(.small)
                Text("Looking for AI tools on this Mac…").foregroundStyle(.secondary)
            }
        } else if model.items.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                Text("None found on this Mac. Install one here, then sign in to it.").lineLimit(2)
                ForEach(Self.installable, id: \.self) { key in
                    HStack(spacing: Theme.spaceS) {
                        Text(AICatalog.provider(key)?.label ?? key).lineLimit(1)
                        Spacer(minLength: Theme.spaceM)
                        if store.installingProviderCLIs.contains(key) {
                            ProgressView().controlSize(.small)
                            Text("Installing…").foregroundStyle(.secondary).lineLimit(1)
                        } else {
                            Button("Install") { store.installProviderCLI(key) }
                                .controlSize(.small).fixedSize()
                                .help("Downloads and installs it on this Mac. It can take a few minutes.")
                        }
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.items) { item in
                    HStack(spacing: Theme.spaceS) {
                        Circle().fill(item.color).frame(width: 7, height: 7)
                        Text("\(item.label): \(item.statusLabel)").lineLimit(1)
                        Spacer(minLength: Theme.spaceM)
                        if item.canSignIn {
                            Button("Sign In…") {
                                store.setupSignIn = item.id
                                dismiss()
                            }
                            .controlSize(.small).fixedSize()
                        }
                    }
                }
            }
        }
    }

    /// Most people set up a Mac for a team that already has all of this.
    private var team: some View {
        HStack(spacing: Theme.spaceM) {
            Image(systemName: "person.2.fill").foregroundStyle(Color.accentColor).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Is your team already using Clip Builder?").font(.headline).lineLimit(1)
                Text("Joining brings its brand, recipes, people and videos to this Mac.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: Theme.spaceS)
            Button("Join a Team…") {
                dismiss()
                store.teamSync.openJoin(inSettings: false)
            }
            .buttonStyle(.borderedProminent).lineLimit(1).fixedSize()
        }
        .padding(Theme.spaceM)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
    }

    private func step(_ title: String, done: Bool, detail: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: Theme.spaceM) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? Color.green : Color.secondary)
                .accessibilityLabel(done ? "Done" : "Not yet")
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .jpeg, .image]
        if panel.runModal() == .OK, let url = panel.url { store.activeProfile.logoPath = url.path }
    }
}

/// Presents setup over the main window: from the Help menu, and by itself on
/// a new install. Signing in uses the app's own sheets, so setup closes for
/// them and returns after.
struct SetupPresentation: ViewModifier {
    /// Another sheet or alert is up: setup waits for the next launch.
    let blocked: Bool
    @Environment(AppStore.self) private var store
    @AppStorage(FirstRunSetup.seenKey) private var seen = false

    func body(content: Content) -> some View {
        @Bindable var store = store
        content
            .sheet(isPresented: $store.showSetup, onDismiss: {
                guard let provider = store.setupSignIn else { return }
                store.setupSignIn = nil
                store.setupReturns = true
                store.openProviderSignIn(provider)
            }) { SetupSheet() }
            // Once the first project has loaded, so an empty list is a fact.
            .onChange(of: store.activeProjectID != nil && !store.isLoadingProject, initial: true) { _, ready in
                guard ready, !blocked, !BugReporting.isTestHost,
                      FirstRunSetup.opensByItself(seen: seen, videos: store.videos.count, projects: store.projects.count,
                                                  inTeam: store.isTeamAttachedProfile) else { return }
                seen = true
                store.showSetup = true
            }
    }
}
