import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @State private var languageProject: ProjectRecord?
    @AppStorage("settings.selectedTab") private var selectedTab = "profile"
    @Environment(AppStore.self) private var store

    var body: some View {
        let place = SettingsTab.resolve(selectedTab)
        TabView(selection: Binding(get: { place.tab }, set: { selectedTab = $0.rawValue })) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                Group {
                    switch tab {
                    case .profile: ProfileSettingsTab()
                    case .taste: TastePages(page: place.page) { TasteSettingsTab() }
                    case .general: GeneralSettingsTab()
                    case .ai: AISettingsTab()
                    case .accounts: AccountsSettingsTab(page: place.page) { InstagramSettingsTab() }
                    case .paid: PaidSettingsTab()
                    case .team: TeamSettingsTab()
                    case .help: HelpSettingsTab()
                    }
                }
                .tabItem { Label(tab.title, systemImage: tab.symbol) }
                .tag(tab)
            }
        }
        .safeAreaInset(edge: .top) {
            if let project = store.activeProject {
                HStack {
                    Text("Project: \(project.name)").lineLimit(1).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Languages…", systemImage: "globe") { languageProject = project }
                        .lineLimit(1).fixedSize()
                }
                .padding(12)
            }
        }
        .sheet(item: $languageProject) { project in ProjectLanguagesSheet(project: project) }
        .sheet(item: Bindable(store).settingsAntigravitySignIn) { model in AntigravitySignInSheet(model: model) }
        .sheet(item: Bindable(store).settingsProviderSignIn) { model in ProviderSignInSheet(model: model) }
        .frame(minWidth: 700, idealWidth: 760, minHeight: 520, idealHeight: 640)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Label(place.tab == .accounts || place.tab == .team ? "Your connection is saved securely on this Mac" : "Changes save automatically", systemImage: "checkmark")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.bar)
        }
        // Fields edit the live store; closing the window persists the current
        // state, so there is one clear autosave contract across every tab.
        .onDisappear {
            store.saveSettings()
            store.saveActiveProfile()
        }
    }
}

// MARK: - Instagram

private struct InstagramSettingsTab: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var testResult: String?
    @State private var testing = false
    @State private var graphToken = ""
    @State private var showAdvancedFetching = false

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Primary Account") {
                TextField("Instagram handle", text: Binding(
                    get: { store.activeProfile.socials["instagram"]?.handle ?? "" },
                    set: { store.activeProfile.socials["instagram", default: SocialSlot()].handle = $0 }
                ), prompt: Text("@yourbrand"))
                Text("The profile's main handle — the default for benchmarks, the wizard and test fetches. Saved with the profile. Add the profile's other accounts on the Instagram screen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            InstagramAccountChoices()

            Section("Own Accounts (Graph API)") {
                ForEach(store.settings.instagram.connections) { connection in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            let expired = connection.needsReconnect()
                            Label("@\(connection.username)", systemImage: expired ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                                .foregroundStyle(expired ? .orange : .green)
                                .lineLimit(1)
                                .fixedSize(horizontal: false, vertical: true)
                            if expired {
                                Text("The sign-in has expired. Paste a new token below to reconnect.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if connection.tokenFlavor == "instagram" {
                                // PLAN-VERIFY: automatic refresh and the initial 60-day expiry await the token spike.
                                if let expiry = connection.tokenExpiresAt {
                                    Text("Instagram Login · refreshes automatically · expires \(expiry.formatted(.dateTime.month(.abbreviated).day()))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("Instagram Login · refreshes automatically · expiry unknown")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Text("Facebook Login · Page tokens never expire; User tokens must be extended manually")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(1)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Disconnect") { store.disconnectInstagram(connection) }
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                if !store.settings.instagram.isGraphConnected {
                    Text("No accounts connected yet. Connect as many as you need, one token per account; each one is listed here with its own Disconnect.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Reels for connected accounts fetch through the official API with full insights (reach, saves, shares, watch time). If a token expires or permissions change, paste a fresh token below to reconnect that account. Paste another account's token to add it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                SecureField("Access token", text: $graphToken,
                            prompt: Text("Long-lived Meta access token"))
                TextField("Meta app ID", text: $store.settings.instagram.metaAppID,
                          prompt: Text("Optional"))
                // With no token pasted, the button fetches one instead.
                let needsToken = graphToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button(store.isConnectingInstagram ? "Connecting…" : needsToken ? "Get Token…" : "Connect Account") {
                    if needsToken {
                        openURL(InstagramTokenPage.url(metaAppID: store.settings.instagram.metaAppID))
                    } else {
                        store.connectInstagram(token: graphToken)
                        graphToken = ""
                    }
                }
                .lineLimit(1)
                .fixedSize()
                .disabled(store.isConnectingInstagram)
                .help(needsToken ? "Opens the Meta dashboard page where the token is generated"
                                 : "Connects the account this token belongs to")
                Text("Get Token opens your Meta app's Instagram Login page in the browser: click Generate token next to the account, copy it, and paste it above. With a Meta app ID it opens that app directly; without one, your app list.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Paste a long-lived User token or the linked Facebook Page's own token from a Meta app. Include instagram_basic, instagram_manage_insights and pages_read_engagement; User tokens also need pages_show_list for account discovery. Add instagram_manage_comments for comment reports and instagram_content_publish to publish reels from the Library. The Page must link to your Instagram business/creator account. Stored in the Keychain, never in settings files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                // PLAN-VERIFY: confirm the dashboard's Generate token route and tester-invite labels.
                Text("Or use Instagram Login: in your Meta app's Instagram product, open API setup with Instagram login and add the account as an Instagram Tester. Accept the invite in the Instagram app under Settings → Apps and websites → Tester invites, then click Generate token in the Meta app and paste it here. Use a Business or Creator account. No Facebook Page needed. Include instagram_business_basic, instagram_business_manage_insights, instagram_business_manage_comments and instagram_business_content_publish for insights, comments and publishing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                DisclosureGroup("Advanced fetching and diagnostics", isExpanded: $showAdvancedFetching) {
                    Picker("Browser cookies", selection: $store.settings.instagram.cookieSource) {
                        Text("None (anonymous)").tag("none")
                        Text("Safari").tag("safari")
                        Text("Chrome").tag("chrome")
                        Text("Firefox").tag("firefox")
                        Text("cookies.txt file").tag("file")
                    }
                    if store.settings.instagram.cookieSource == "file" {
                        TextField("Cookies file path", text: $store.settings.instagram.cookieFilePath,
                                  prompt: Text("~/Downloads/instagram-cookies.txt"))
                    }
                    Stepper("Reels per fetch: \(store.settings.instagram.fetchLimit)",
                            value: $store.settings.instagram.fetchLimit, in: 4...24, step: 4)
                    Text("Use these only when ordinary Refresh needs troubleshooting. Browser cookies apply to public-web fetching and video downloads; the connected account uses the official API.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button(testing ? "Testing…" : "Test Fetch") {
                            runTestFetch()
                        }
                        .disabled(testing)
                        if let testResult {
                            Text(testResult)
                                .font(.caption)
                                .foregroundStyle(testResult.hasPrefix("OK") ? .green : .red)
                                .lineLimit(2)
                        }
                    }
                }
            }

        }
        .formStyle(.grouped)
    }

    private func runTestFetch() {
        testing = true
        testResult = nil
        let settings = store.settings.instagram
        let handle = store.activeProfile.socials["instagram"]?.handle
            .trimmingCharacters(in: CharacterSet(charactersIn: "@ ")) ?? ""
        let username = handle.isEmpty ? "instagram" : handle
        Task {
            do {
                let provider = InstagramWebProvider(settings: settings)
                let profile = try await provider.fetchProfile(username: username) { _ in }
                testResult = "OK — reached @\(profile.username)"
            } catch {
                testResult = "\(error)"
                ErrorLog.record("Instagram connection test", testResult ?? "\(error)")
            }
            testing = false
        }
    }
}

// MARK: - Profile

private struct ProfileSettingsTab: View {
    @Environment(AppStore.self) private var store
    @State private var newProfileName = ""
    @State private var showDeleteConfirmation = false
    @AppStorage("textLooks.openNamedStyles") private var openNamedStyles = false

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Profile") {
                Picker("Active profile", selection: Binding(
                    get: { store.activeProfile.profileName },
                    set: { store.switchProfile(named: $0) }
                )) {
                    ForEach(store.profiles) { profile in
                        Text(profile.profileName).tag(profile.profileName)
                    }
                }
                HStack {
                    TextField("New profile name", text: $newProfileName)
                    Button("Create") {
                        store.createProfile(named: newProfileName)
                        newProfileName = ""
                    }
                    .disabled(newProfileName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Button("Delete This Profile…", role: .destructive) {
                    showDeleteConfirmation = true
                }
                .disabled(store.activeProfile.profileName == "Default")
            }

            Section("Text styles") {
                Button("Open Named Text Styles", systemImage: "textformat") {
                    openNamedStyles = true
                    store.selectSection(.text)
                    store.isShowingProjectsHome = false
                    NSApp.keyWindow?.close()
                }.lineLimit(1).fixedSize()
                    .help(WizardFieldHelp.textDecor["sharedStyle"]!.tooltip)
            }
            Section("Brand") {
                TextField("Brand name", text: $store.activeProfile.brandName)
                TextField("Content domain", text: $store.activeProfile.contentDomain,
                          prompt: Text("MMA, cooking, travel…"))
            }

            Section("People") {
                let key = store.activeProfile.defaultSpeakerKey ?? ""
                let choices = store.people.filter { !$0.hidden || $0.key == key }
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                Picker("Talking Head speaker", selection: Binding(
                    get: { key },
                    // Cleared as "" so the clear syncs to teammates as an edit.
                    set: { store.activeProfile.defaultSpeakerKey = $0 }
                )) {
                    Text("Automatic").tag("")
                    if !key.isEmpty, !choices.contains(where: { $0.key == key }) {
                        Text("Missing person (\(key))").tag(key)
                    }
                    ForEach(choices) { person in
                        Text(person.name.isEmpty ? person.key : person.name).tag(person.key)
                    }
                }
                Text("Who speaks in a Talking Head video once it is transcribed. Automatic uses the profile's only person when there is exactly one; otherwise pick the speaker in the transcript. Saved with the profile.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Fight Research Sources") {
                ForEach(BrandProfile.knownBuzzSources, id: \.key) { source in
                    Toggle(source.label, isOn: Binding(
                        get: { store.activeProfile.buzzSources.contains(source.key) },
                        set: { enabled in
                            if enabled {
                                if !store.activeProfile.buzzSources.contains(source.key) {
                                    store.activeProfile.buzzSources.append(source.key)
                                }
                            } else {
                                store.activeProfile.buzzSources.removeAll { $0 == source.key }
                            }
                        }))
                }
                TextField("Extra sources", text: $store.activeProfile.buzzExtraSources,
                          prompt: Text("r/ufc, mmamania.com — comma-separated"))
                Text("Crawled with plain web requests (Reddit's public API, site-scoped search) when you run Fight Research from the Analyze page — no logins, which is why X and Instagram aren't offered. The distilled story is saved on the video and the wizards can build the reel's narrative and captions from it. Saved with the profile.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Brand Kit") {
                HStack {
                    TextField("Logo image (watermark + outro)", text: $store.activeProfile.logoPath,
                              prompt: Text("path to a PNG with transparency"))
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = false
                        panel.allowedContentTypes = [.png, .jpeg, .image]
                        if panel.runModal() == .OK, let url = panel.url {
                            store.activeProfile.logoPath = url.path
                        }
                    }
                }
                TextField("Accent color", text: $store.activeProfile.accentColor,
                          prompt: Text("#E31B23 — used by headlines and cards"))
                TextField("Tagline", text: $store.activeProfile.tagline,
                          prompt: Text("shown under the logo on the outro card"))
                CommaListField("Pinned hashtags", items: $store.activeProfile.hashtags,
                               prompt: Text("MMA, FightNight"))
                CommaListField("Caption languages", items: $store.activeProfile.captionLanguages,
                               lowercased: true,
                               prompt: Text("en, pt — one caption block per language"))
                Text("The brand kit drives the wizard's watermark, result headline, and outro card — the pieces that make every reel look like the channel.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ProfileDubLanguagesSection()

            Section("Default Output") {
                RenderSettingsControls(settings: $store.activeProfile.defaultRenderSettings)
                EditPacingControls(pacing: $store.activeProfile.defaultPacing)
                Toggle("Learn editing defaults from published results",
                       isOn: $store.activeProfile.useLearnedEditingDefaults)
                Text("The Wizard starts with this format. Builder timelines keep their own copy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            WizardBrandingDefaultsSection()

            Section("Folders") {
                folderRow(title: "Input folder", path: $store.activeProfile.sourceFolder)
                folderRow(title: "Output folder", path: $store.activeProfile.outputFolder)
            }

            Section("Tag Schema") {
                Text("One category per row; comma-separated tags. Leave empty to use the built-in schema.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(store.activeProfile.tagSchema.keys.sorted(), id: \.self) { category in
                    HStack {
                        Text(category)
                            .frame(width: 80, alignment: .leading)
                        CommaListField("tags", items: Binding(
                            get: { store.activeProfile.tagSchema[category] ?? [] },
                            set: { store.activeProfile.tagSchema[category] = $0 }))
                        Button("Remove Category", systemImage: "minus.circle") {
                            store.activeProfile.tagSchema.removeValue(forKey: category)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderlessHover)
                        .help("Remove this tag category")
                    }
                }
                Button("Add Category") {
                    var index = 1
                    while store.activeProfile.tagSchema["category\(index)"] != nil { index += 1 }
                    store.activeProfile.tagSchema["category\(index)"] = []
                }
            }

        }
        .formStyle(.grouped)
        .confirmationDialog("Delete profile \"\(store.activeProfile.profileName)\"?",
                            isPresented: $showDeleteConfirmation) {
            Button("Delete Profile and Its Database", role: .destructive) {
                store.deleteProfile(named: store.activeProfile.profileName)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The profile, its library and its paid voices move to the Trash. Source and output video files are not touched.")
        }
    }

    private func folderRow(title: String, path: Binding<String>) -> some View {
        HStack {
            TextField(title, text: path)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                if panel.runModal() == .OK, let url = panel.url {
                    path.wrappedValue = url.path
                }
            }
        }
    }

}

// MARK: - Taste

/// Everything taste learning: the global rubric, exemplar frames, local
/// sample studies, and the learned video-type categories. Reels teach it
/// from the Instagram screen ("Learn"); this tab is where the lessons live.
private struct TasteSettingsTab: View {
    @Environment(AppStore.self) private var store
    @State private var deletingCategory: TasteCategory?
    @State private var showProfileStarter = false

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Taste Rubric") {
                Text("What a keeper moment looks like — this profile-wide rubric is yours to write and edit by hand; it rides into every analysis (as the \"highlight\" tag) and every wizard plan. Learning from sample reels refines the per-video-type rubrics below, not this one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let provenance = store.activeProfile.tasteRubricProvenance {
                    HStack(spacing: 4) {
                        Text("Drafted by")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AIInfoButton(provenance: provenance, style: .full, role: "Drafted by", size: 12)
                    }
                }
                TextEditor(text: $store.activeProfile.tasteRubric)
                    .font(.body)
                    .frame(minHeight: 90)
                if !store.activeProfile.tasteExemplarFrames.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(store.activeProfile.tasteExemplarFrames, id: \.self) { path in
                                    CachedImage(url: URL(fileURLWithPath: path), maxPixel: 160)
                                        .frame(width: 72, height: 72)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                        .overlay(alignment: .topTrailing) {
                                            Button {
                                                store.removeTasteExemplarFrame(path: path)
                                            } label: {
                                                Label("Remove Exemplar Frame", systemImage: "xmark.circle.fill")
                                                    .symbolRenderingMode(.palette)
                                                    .foregroundStyle(.white, .black.opacity(0.6))
                                            }
                                            .labelStyle(.iconOnly)
                                            .buttonStyle(.plain)
                                            .help("Remove this exemplar frame")
                                            .padding(2)
                                            .help("Remove this example frame")
                                        }
                            }
                        }
                    }
                    Text("Example frames from your studied samples — attached to every analysis as visual definitions of the rubric (newest 8 kept).")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                HStack {
                    Button("Generate Starting Style…") {
                        showProfileStarter = true
                    }
                    .help("Answer a short brand interview and the AI writes this profile's founding taste rubric, house style, and starter categories — reviewed before anything is saved")
                    .sheet(isPresented: $showProfileStarter) {
                        ProfileStarterSheet()
                    }
                    Button("Learn from Sample Video…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url {
                            store.studyTasteExemplar(url: url)
                        }
                    }
                    .disabled(store.isStudyingTaste)
                    if store.isStudyingTaste {
                        ProgressView()
                            .controlSize(.small)
                        Text("Learning…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("House Style") {
                Text("What ALL the reels you study have in common — hook types, duration and pacing, structure, overlay and music habits — distilled across every analyzed Instagram reel and weighted by performance. The wizard follows it on every run; a specific reference reel still outranks it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !store.activeProfile.houseStyle.isEmpty {
                    if let provenance = store.activeProfile.houseStyleProvenance {
                        HStack(spacing: 4) {
                            Text("Distilled by")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            AIInfoButton(provenance: provenance, style: .full,
                                            role: "Distilled by", size: 12)
                        }
                    }
                    TextEditor(text: $store.activeProfile.houseStyle)
                        .font(.body)
                        .frame(minHeight: 110)
                }
                HStack {
                    Button("Distill House Style from Analyzed Reels") {
                        store.distillHouseStyle()
                    }
                    .disabled(store.isDistillingHouseStyle)
                    .help("Reads every reel template analysis (Instagram → Analyze Reel) and merges their shared patterns into the house style above")
                    if store.isDistillingHouseStyle {
                        ProgressView()
                            .controlSize(.small)
                        Text("Distilling…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Learned Video Types") {
                if store.activeProfile.tasteCategories.isEmpty {
                    Text("Nothing learned yet. Select reels on the Instagram screen and use the Learn menu — each reel is classified into a video type (fight highlights, interviews, …) whose rubric it refines. Learned types are available as optional style references in the AI Wizard.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Each learned reel refines one of these rubrics. The AI Wizard offers them as optional style references under More options.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach($store.activeProfile.tasteCategories) { $category in
                        DisclosureGroup {
                            TextField("Label", text: $category.label)
                            TextEditor(text: $category.rubric)
                                .font(.body)
                                .frame(minHeight: 70)
                            HStack {
                                Text("\(category.exemplarFrames.count) example frame(s)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                Spacer()
                                Button("Delete Type…", role: .destructive) {
                                    deletingCategory = category
                                }
                                .controlSize(.small)
                            }
                        } label: {
                            Text("\(category.label) · learned from \(category.studiedCount) reel(s)")
                        }
                    }
                }
            }

            Section("Wizard Brain") {
                Text("Everything the wizard has learned that travels — pinned and distilled lessons, taste rubric, video-type rubrics with their example frames, and the house style — as one JSON file. Back it up (it diffs cleanly in git) or hand it to another user; importing merges and never overwrites what you already have.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Export Wizard Brain…") {
                        let panel = NSSavePanel()
                        panel.allowedContentTypes = [.json]
                        panel.nameFieldStringValue = "WizardBrain-\(store.activeProfile.profileName).json"
                        if panel.runModal() == .OK, let url = panel.url {
                            store.exportWizardBrain(to: url)
                        }
                    }
                    Button("Import Wizard Brain…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.json]
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url {
                            store.importWizardBrain(from: url)
                        }
                    }
                }
                if let status = store.wizardBrainStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

        }
        .formStyle(.grouped)
        .confirmationDialog("Delete the \"\(deletingCategory?.label ?? "")\" video type?",
                            isPresented: Binding(get: { deletingCategory != nil },
                                                 set: { if !$0 { deletingCategory = nil } })) {
            Button("Delete Video Type", role: .destructive) {
                if let category = deletingCategory {
                    store.removeTasteCategory(key: category.key)
                }
                deletingCategory = nil
            }
            Button("Cancel", role: .cancel) { deletingCategory = nil }
        } message: {
            Text("Its learned rubric and example frames are removed. Reels that taught it would need to be learned again.")
        }
    }
}

// MARK: - General

private struct GeneralSettingsTab: View {
    @AppStorage(WorkNotifier.enabledKey) private var tellsWhenDone = true
    @Environment(AppStore.self) private var store
    @AppStorage(SettingsStore.dataFolderDefaultsKey) private var dataFolder = ""
    @State private var dataFolderDraft = ""
    @State private var dataFolderProblem: String?
    // Resolved off-main once: when ffmpeg is missing, the lookup falls back
    // to a blocking login-shell spawn, which must not run per body pass
    // (this tab re-renders on every keystroke in its text fields).
    @State private var missingTools: [String]?

    /// Persist a new data folder, or refuse it and keep the saved one when
    /// it sits on an external, network, or unmounted volume.
    private func commitDataFolder(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, let rejection = SettingsStore.dataFolderRejection(forPath: trimmed) {
            dataFolderProblem = "The data folder must be on the internal disk: \(trimmed) can't be used because \(rejection.reason). Video files can stay on external drives."
            dataFolderDraft = dataFolder
            return
        }
        dataFolderProblem = nil
        dataFolder = trimmed
        dataFolderDraft = trimmed
    }

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Tell me when long work ends", isOn: $tellsWhenDone)
                Text("A Mac notification when a reel, an analysis or another long job ends or fails while you are in another app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Analysis mode") {
                    Text("Visual + transcript-first podcasts")
                        .foregroundStyle(.secondary)
                }
                Text("Podcast sources use on-device transcription and sparse speaker frames. Other source types keep the visual analysis pipeline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Analysis")
            } footer: {
                Text("Per profile. Shared with the team when the profile has one.")
                    .lineLimit(1)
            }

            Section("Transcription") {
                TranscriptionEngineSettingsRow()
                Toggle("Review podcast cuts before rendering",
                       isOn: $store.settings.podcast.reviewCutsByDefault)
                WordTimingSettingsRows()
            }

            Section {
                TextField("Language code", text: store.editingBinding(\.footage.language),
                          prompt: Text("Auto (current locale)"))
                Text("Profile default for projects that inherit their spoken language.").font(.caption).foregroundStyle(.secondary)
                TextField("Vocabulary hint", text: store.editingBinding(\.footage.vocabularyHint),
                          prompt: Text("Domain-specific names, code-switching notes…"))
                LabeledContent("Dead air") {
                    Stepper(value: store.editingBinding(\.podcast.deadAirSeconds), in: 0.5...10, step: 0.25) {
                        Text(store.editingDefaults.podcast.deadAirSeconds,
                             format: .number.precision(.fractionLength(2)))
                            .monospacedDigit()
                    }
                }
                LabeledContent("Filler run") {
                    Stepper(value: store.editingBinding(\.podcast.fillerRunSeconds), in: 0.5...10, step: 0.25) {
                        Text(store.editingDefaults.podcast.fillerRunSeconds,
                             format: .number.precision(.fractionLength(2)))
                            .monospacedDigit()
                    }
                }
                Picker("Detected cuts", selection: store.editingBinding(\.podcast.cleanupCutPolicy)) {
                    ForEach(CleanupCutPolicy.allCases) { policy in
                        Text(policy.label).tag(policy)
                    }
                }
                .help(store.editingDefaults.podcast.cleanupCutPolicy.help)
                Text("Pauses and filler runs are detected after every transcription with these thresholds. The Wizard skips accepted cuts; Cleanup Cuts, in the transcript editor, shows every cut and lets you change any decision.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Translate captions automatically", selection: store.editingBinding(\.podcast.autoTranslateLanguage)) {
                    Text("Off").tag("")
                    Text("Português").tag("pt-BR")
                    Text("English").tag("en-US")
                }
                .help("Translate each new transcript to this language on the Mac in the background, so the SRT and translated captions are ready without adding it by hand in the transcript editor")
                Toggle("Warn before Generate uses unreviewed transcripts",
                       isOn: store.editingBinding(\.warnsUnreviewedTranscripts))
                    .help("Before Generate, list the languages whose captions or dub come from a transcript nobody marked reviewed. A project can turn the warning off from the warning itself.")
            } header: {
                Text("Transcription defaults")
            } footer: {
                Text("Per profile. Shared with the team when the profile has one.")
                    .lineLimit(1)
            }

            Section {
                LabeledContent("Automatic favorite score") {
                    Stepper(value: store.editingBinding(\.podcast.highlightThreshold),
                            in: 0...10, step: 0.5) {
                        Text(store.editingDefaults.podcast.highlightThreshold,
                             format: .number.precision(.fractionLength(1)))
                            .monospacedDigit()
                    }
                }
                LabeledContent("Maximum reel length") {
                    Stepper(value: store.editingBinding(\.podcast.highlightMaxSeconds), in: 5...120, step: 1) {
                        Text("\(store.editingDefaults.podcast.highlightMaxSeconds, format: .number)s")
                            .monospacedDigit()
                    }
                }
                LabeledContent("Speaker hold") {
                    Stepper(value: store.editingBinding(\.podcast.speakerHoldSeconds),
                            in: 0.5...5, step: 0.25) {
                        Text("\(store.editingDefaults.podcast.speakerHoldSeconds, format: .number.precision(.fractionLength(2)))s")
                            .monospacedDigit()
                    }
                }
                Text("Exchanges at or above the score become favorites and receive a Reel chip. Follow-speaker framing waits at least the hold time before cutting sides.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Podcast highlights")
            } footer: {
                Text("Per profile. Shared with the team when the profile has one.")
                    .lineLimit(1)
            }

            Section {
                LabeledContent("Crossfade duration") {
                    HStack {
                        Slider(value: store.editingBinding(\.transitions.xfadeDuration), in: 0.1...1.0, step: 0.05)
                            .frame(width: 180)
                        Text(String(format: "%.2fs", store.editingDefaults.transitions.xfadeDuration))
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                    }
                }
                Text("How long crossfade transitions overlap. Action edits feel best at 0.15-0.35s; flash cuts and action transitions (knife slash, zoom punch, whip…) carry their own fixed timings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Transition sound effects", isOn: store.editingBinding(\.transitions.sfxEnabled))
                Text("Mixes a synthesized whoosh, impact, or slash under action transitions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Snap wizard cuts to music beats", isOn: store.editingBinding(\.transitions.beatSnap))
                Text("After the AI plans a reel, each cut is nudged (up to ±0.35s) onto the nearest strong beat of the selected music.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Transitions")
            } footer: {
                Text("Per profile. Shared with the team when the profile has one.")
                    .lineLimit(1)
            }

            if AppChannel.current == .beta {
                ChannelSettingsSection()
            }
            LibraryCopiesSection()
            Section("Storage") {
                HStack {
                    // Edits land in a draft and are validated on commit, so
                    // a half-typed path never reaches the persisted default.
                    TextField("Data folder", text: $dataFolderDraft,
                              prompt: Text(SettingsStore.dataDirectory.path))
                        .onSubmit { commitDataFolder(dataFolderDraft) }
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url {
                            commitDataFolder(url.path)
                        }
                    }
                }
                if let dataFolderProblem {
                    Text(dataFolderProblem)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                FormCaption("Your library lives here and must stay on this Mac's own disk. Videos can be on other drives. Open the app again after changing it.")
                StorageUseRows()
            }

            Section("Required Tools") {
                ForEach(ToolInstaller.requiredTools, id: \.name) { tool in
                    LabeledContent(tool.name) {
                        switch (missingTools, store.isInstallingTools) {
                        case (_, true):
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Installing…")
                                    .foregroundStyle(.secondary)
                            }
                        case (.none, _):
                            Text("Checking…")
                                .foregroundStyle(.secondary)
                        case (.some(let missing), _) where !missing.contains(tool.name):
                            Text("Found")
                                .foregroundStyle(.green)
                        case (.some, _):
                            HStack {
                                Text("Not found")
                                    .foregroundStyle(.red)
                                Button("Install") {
                                    store.installMissingTools()
                                }
                            }
                        }
                    }
                }
            }

        }
        .formStyle(.grouped)
        .onAppear {
            dataFolderDraft = dataFolder
            // A previous build exposed an unfinished mode. Keep saved
            // preferences on the supported path instead of offering a
            // selection that cannot complete its job.
            // Do not materialize a fallback while a team profile awaits adoption.
            if store.activeProfile.editing?.footage.analysisMode == "speech" {
                store.editingBinding(\.footage.analysisMode).wrappedValue = "visual"
            }
        }
        .task {
            missingTools = await Task.detached { ToolInstaller.missingTools }.value
        }
        .onChange(of: store.isInstallingTools) { _, installing in
            guard !installing else { return }
            Task {
                missingTools = await Task.detached { ToolInstaller.missingTools }.value
            }
        }
    }
}

// MARK: - AI

private struct AISettingsTab: View {
    @Environment(AppStore.self) private var store
    @State private var elevenLabsKey = ""
    @State private var elevenLabsResult: String?
    @State private var elevenLabsBusy = false
    /// Models this account can speak with; nil until known.
    @State private var elevenLabsModels: Set<String>?
    /// The key in use, this Mac's or the team's, that `elevenLabsModels` is for.
    @State private var elevenLabsUsedKey: String?
    @State private var elevenLabsModelsKey: String?
    @State private var elevenLabsAction: ElevenLabsAction?

    private enum ElevenLabsAction: Equatable {
        case save(UUID), check(UUID), remove(UUID)
    }

    // Optimistic until the async CLI check lands, mirroring the plan sheet.
    @State private var availableProviders = Set(AICatalog.providers.map(\.key))

    @ViewBuilder
    private func routingFlag(for task: String) -> some View {
        let team = store.activeProfile.aiRouting
        if let flag = AIRoutingResolver.flag(task: task, local: store.settings.ai, team: team) {
            Menu {
                Button("Use recommended model") { store.useRecommendedAIChoice(task: task) }
                    .disabled(flag == .recommended)
                if team?.tasks[task] != nil {
                    Button("Use team choice") { store.useTeamAIChoice(task: task) }
                        .disabled(AIRoutingResolver.source(task: task, local: store.settings.ai, team: team) == .team)
                }
            } label: {
                Text(flag.rawValue)
                    .lineLimit(1)
                    .fixedSize()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    /// One "provider|model" binding per task, writing both routing fields.
    private func routingBinding(for task: String) -> Binding<String> {
        Binding(
            get: {
                let choice = AIRoutingResolver.choice(task: task, local: store.settings.ai,
                                                      team: store.activeProfile.aiRouting)
                return ModelPicker.tag(provider: choice.provider, model: choice.model)
            },
            set: {
                let parsed = ModelPicker.parse($0)
                store.settings.ai.tasks[task] = parsed.provider
                store.settings.ai.taskModels[task] = parsed.model
            }
        )
    }

    // MARK: Panes

    /// A key is here, this Mac's or the team's; nil until the keychain answered.
    @State private var hasElevenLabsKey: Bool?
    @State private var editingDubWords = false
    @State private var hasLipSyncKey: Bool?
    @AppStorage(AISettingsPane.storageKey) private var paneID = AISettingsPane.routing.rawValue

    private var selectedProvider: AICatalog.Provider? {
        AISettingsPane.providerKey(paneID).flatMap { key in AICatalog.providers.first { $0.key == key } }
    }

    /// The pane shown: a stored id that names nothing falls back to routing.
    private var pane: AISettingsPane {
        selectedProvider == nil ? (AISettingsPane(rawValue: paneID) ?? .routing) : .routing
    }

    private var sidebar: some View {
        List(selection: Binding<String?>(get: { selectedProvider == nil ? pane.rawValue : paneID },
                                         set: { if let id = $0 { paneID = id } })) {
            Section("Setup") {
                ForEach(AISettingsPane.setup) { pane in
                    AISettingsSidebarRow(title: pane.title, symbol: pane.symbol).tag(pane.rawValue)
                }
            }
            Section("Voice and Video") {
                AISettingsSidebarRow(title: AISettingsPane.elevenLabs.title, symbol: AISettingsPane.elevenLabs.symbol,
                                     brand: .brand(for: "elevenlabs"),
                                     issue: hasElevenLabsKey == false ? "No key" : nil)
                    .tag(AISettingsPane.elevenLabs.rawValue)
                AISettingsSidebarRow(title: AISettingsPane.lipSync.title, symbol: AISettingsPane.lipSync.symbol,
                                     issue: hasLipSyncKey == false ? "No key" : nil)
                    .tag(AISettingsPane.lipSync.rawValue)
            }
            Section("Assistants") {
                ForEach(AICatalog.providers, id: \.key) { provider in
                    AISettingsSidebarRow(title: provider.label, symbol: AISettingsSidebarRow.assistantSymbol,
                                         brand: .brand(for: provider.key),
                                         issue: availableProviders.contains(provider.key) ? nil : "Not installed")
                        .tag(AISettingsPane.providerID(provider.key))
                }
            }
        }
        .listStyle(.sidebar)
        .frame(width: 184)
    }

    @ViewBuilder private var routingPane: some View {
        @Bindable var store = store
        Section {
            ForEach(AICatalog.tasks, id: \.self) { task in
                HStack {
                    ModelPicker(title: AICatalog.taskLabels[task] ?? task,
                                task: task, selection: routingBinding(for: task),
                                availableProviders: availableProviders)
                    routingFlag(for: task)
                }
            }
        } header: {
            Text("Which assistant does each job")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Button("Recommend this routing to the team") {
                    store.recommendAIRoutingToTeam()
                }
                .lineLimit(1)
                .fixedSize()
                Text("Saves the current routing on the profile. Shared with the team when the profile has one. Each Mac can still override a task.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        Section("When something goes wrong") {
            Picker("After a provider fails", selection: $store.settings.ai.providerCooldownMinutes) {
                Text("Retry it every time").tag(0)
                Text("Skip it for 5 minutes").tag(5)
                Text("Skip it for 15 minutes").tag(15)
                Text("Skip it for 1 hour").tag(60)
            }
            .help("When a provider fails to sign in, is out of quota or returns a CLI error, automatic fallback skips it for this long instead of paying the failed call on every video. Picking a provider explicitly still uses it, and changing these settings clears the wait.")
            Button("Reset to Recommended Models") {
                store.resetDispatcher()
            }
            Text("Restores the recommended model for every task and re-enables the model-plan prompts shown before Analyze and Generate.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Model lists") {
            Text("Codex CLI is asked which models it offers (its own models cache); Claude Code gets family aliases that always mean the latest model. Refresh Models asks Antigravity CLI for its current list. Gemini, Qwen and Kimi publish no list, so their entries are the built-in ones.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text(modelsSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(store.refreshingModels ? "Refreshing…" : "Refresh Models") { store.refreshDiscoveredModels() }
                    .lineLimit(1)
                    .fixedSize()
                    .disabled(store.refreshingModels)
                    .help("Ask the installed CLIs again — after updating a CLI, or when a new model appeared")
            }
        }
        .id(store.modelCatalogVersion)
    }

    @ViewBuilder private var learningPane: some View {
        Section("Critic Brief") { CriticBriefControls(showsUsePicker: true) }
        Section("Learning") {
            let count = LearnedLessonsSummary.activeCount(lessons: store.lessons, profile: store.activeProfile)
            Text("Every Wizard plan reads \(count) active rule\(count == 1 ? "" : "s"), plus your style, taste, vocabulary and benchmarks. Review, edit and share all of it in AI Lessons.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Manage in AI Lessons") { UserDefaults.standard.set("lessons", forKey: "settings.selectedTab") }
                .lineLimit(1).fixedSize()
        }
    }

    @ViewBuilder private var elevenLabsPane: some View {
        Section {
            AISettingsServiceHeader(title: "ElevenLabs", symbol: AISettingsPane.elevenLabs.symbol,
                brand: .brand(for: "elevenlabs"),
                detail: "Dub voices, voice clones and Scribe transcripts. Billed by ElevenLabs.")
        }
        Section("Account") {
            // A bare field, as the Instagram token: inside MiniRow the
            // grouped form draws a SecureField with no visible box.
            SecureField("API key", text: $elevenLabsKey, prompt: Text("ElevenLabs API key"))
                .onSubmit { elevenLabsAction = .save(UUID()) }
                .disabled(elevenLabsBusy)
            LabeledContent("Connection") {
                HStack(spacing: 8) {
                    Button(elevenLabsBusy ? "Checking…" : "Check") { elevenLabsAction = .check(UUID()) }
                        .lineLimit(1).fixedSize()
                    Button("Remove key") { elevenLabsAction = .remove(UUID()) }
                        .lineLimit(1).fixedSize()
                }
                .disabled(elevenLabsBusy)
            }
            FormCaption(elevenLabsResult ?? "Press Return to save your key securely on this Mac.")
            TeamKeyRow(service: .elevenLabs, key: elevenLabsKey)
        }
        Section("Dub voice") {
            LabeledContent("Model") {
                Picker("ElevenLabs model", selection: Binding(
                    get: { (store.settings.ai.elevenLabs ?? ElevenLabsSettings()).model },
                    set: {
                        var settings = store.settings.ai.elevenLabs ?? ElevenLabsSettings()
                        settings.model = $0
                        store.settings.ai.elevenLabs = settings
                        // A model chosen here is the user's: the one-time
                        // Eleven v4 default never replaces it later.
                        store.settings.ai.elevenLabsDefaultsVersion = DubDefaults.elevenLabsVersion
                        store.shareDubModels()
                        // An open dub review counts credits by the saved model.
                        NotificationCenter.default.post(name: ElevenLabsVoices.settingsChanged, object: nil)
                    }
                )) {
                    if showsElevenLabsV4 { Text("Eleven v4").lineLimit(1).fixedSize().tag("eleven_v4") }
                    Text("Multilingual v2").lineLimit(1).fixedSize().tag("eleven_multilingual_v2")
                    Text("Flash v2.5").lineLimit(1).fixedSize().tag("eleven_flash_v2_5")
                    Text("Turbo v2.5").lineLimit(1).fixedSize().tag("eleven_turbo_v2_5")
                }
                .labelsHidden()
            }
            FormCaption("Used for dubs, dub review and voice samples."
                + (showsElevenLabsV4 ? " Eleven v4 is ElevenLabs' newest, with the closest clones." : ""))
            if store.activeProfile.teamID != nil { FormCaption(TeamDubModels.note) }
            FormCaption("The transcription model is chosen in General › Transcription.")
        }
        Section("Dub words") {
            LabeledContent("Terms and names") {
                Button("Dub Words…") { editingDubWords = true }.lineLimit(1).fixedSize()
                    .sheet(isPresented: $editingDubWords) { DubWordsSheet() }
            }
            FormCaption("How your sport's terms are said in each language, for every dub of this profile, whatever its voices.")
        }
    }

    /// Hidden only once the account is known not to have it.
    private var showsElevenLabsV4: Bool {
        elevenLabsModels?.contains("eleven_v4") != false || store.settings.ai.elevenLabs?.model == "eleven_v4"
    }

    @ViewBuilder private func providerPane(_ provider: AICatalog.Provider) -> some View {
        Section {
            AISettingsServiceHeader(title: provider.label, symbol: AISettingsSidebarRow.assistantSymbol,
                brand: .brand(for: provider.key),
                detail: "A command-line assistant on this Mac. Task Routing decides which jobs it does.")
        }
        Section("This Mac") {
            AvailabilityRow(providerKey: provider.key)
            TextField("Binary path", text: Binding(
                get: { store.settings.ai.providers[provider.key]?.bin ?? "" },
                set: { store.settings.ai.providers[provider.key, default: AIProviderSettings()].bin =
                    $0.isEmpty ? nil : $0 }
            ), prompt: Text(provider.bin))
        }
        Section("Model") {
            Picker("Default model", selection: Binding(
                get: { store.settings.ai.providers[provider.key]?.model ?? provider.defaultModel },
                set: { store.settings.ai.providers[provider.key, default: AIProviderSettings()].model = $0 }
            )) {
                ForEach(AICatalog.models(for: provider.key), id: \.self) { model in
                    Text(AICatalog.modelDisplayName(model)).tag(model)
                }
            }
            if let entry = AICatalog.discovered[provider.key] {
                modelsRow(provider: provider, entry: entry)
            }
        }
        .id(store.modelCatalogVersion)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            Form {
                if let provider = selectedProvider {
                    providerPane(provider)
                } else {
                    switch pane {
                    case .routing: routingPane
                    case .onDevice:
                        FighterBodyDetectorSection()
                        OnDeviceSettingsSection()
                        Section {
                            DisclosureGroup("Models trained on this Mac") { ReelModelsLearnedSection() }
                        }
                    case .learning: learningPane
                    case .elevenLabs: elevenLabsPane
                    case .lipSync: LipSyncSettingsPane()
                    }
                }
            }
            .formStyle(.grouped)
        }
        .task(id: elevenLabsUsedKey) {
            // Save and Check already listed this key's models.
            if elevenLabsModels != nil, elevenLabsModelsKey == elevenLabsUsedKey { return }
            elevenLabsModels = nil
            guard let key = elevenLabsUsedKey, !key.isEmpty else { return }
            // Keys without the models permission answer with an error: all models stay listed.
            let models = try? await ElevenLabsClient(apiKey: key).speechModels()
            // A key saved meanwhile has its own answer.
            if !Task.isCancelled {
                elevenLabsModels = models
                elevenLabsModelsKey = key
            }
        }
        .task(id: elevenLabsAction) { await updateElevenLabs() }
        .task {
            do {
                elevenLabsKey = try ElevenLabsKeychain().read() ?? ""
            } catch {
                elevenLabsResult = error.logged()
            }
            elevenLabsUsedKey = try? ServiceKeys.elevenLabs()
            hasElevenLabsKey = elevenLabsUsedKey?.isEmpty == false
            hasLipSyncKey = await Task.detached { LipSyncService.hasKey }.value
            availableProviders = await ModelPicker.probeAvailability(ai: store.ai)
        }
        .onReceive(NotificationCenter.default.publisher(for: LipSyncService.keyChanged)) { _ in
            Task { hasLipSyncKey = await Task.detached { LipSyncService.hasKey }.value }
        }
        .onReceive(NotificationCenter.default.publisher(for: ElevenLabsVoices.settingsChanged)) { _ in
            elevenLabsUsedKey = try? ServiceKeys.elevenLabs()
            hasElevenLabsKey = elevenLabsUsedKey?.isEmpty == false
        }
        .onChange(of: store.profileGeneration) {
            // Stops a check of the last profile's key.
            elevenLabsAction = nil
            elevenLabsResult = nil
        }
        // A just-installed CLI should show up in the routing pickers too.
        .onChange(of: store.installingProviderCLIs) { _, installing in
            guard installing.isEmpty else { return }
            Task { availableProviders = await ModelPicker.probeAvailability(ai: store.ai) }
        }
    }

    private func updateElevenLabs() async {
        guard let action = elevenLabsAction else { return }
        let generation = store.profileGeneration
        // The key being checked: an answer for one no longer in use is dropped.
        var checked: String?
        var superseded: Bool {
            Task.isCancelled || generation != store.profileGeneration
                || checked.map { $0 != ((try? ServiceKeys.elevenLabs()) ?? "") } == true
        }
        elevenLabsBusy = true
        defer {
            elevenLabsBusy = false
            hasElevenLabsKey = store.hasElevenLabsKey
            if elevenLabsAction == action { elevenLabsAction = nil }
            NotificationCenter.default.post(name: ElevenLabsVoices.settingsChanged, object: nil)
        }
        do {
            let keychain = ElevenLabsKeychain()
            switch action {
            case .remove:
                try keychain.write(nil)
                // A check still waiting on the removed key's models must not
                // set the Eleven v4 default from them: dropped before any
                // suspension, so neither that check nor a closed Settings
                // can get in first.
                // With a team key the account in use is the team's: unchanged.
                if try ServiceKeys.elevenLabs()?.isEmpty != false {
                    store.applyDubDefaults(account: .noKey)
                    elevenLabsModels = nil
                }
                elevenLabsKey = ""
                elevenLabsResult = "Key removed from this Mac."
                await ElevenLabsVoiceCache.shared.invalidate()
            case .save, .check:
                let key = elevenLabsKey.trimmingCharacters(in: .whitespacesAndNewlines)
                try keychain.write(key.isEmpty ? nil : key)
                // The key in use: the team's when it shares one, else this one.
                let used = try ServiceKeys.elevenLabs() ?? ""
                checked = used
                // A cleared key drops a check still waiting on the old one,
                // before any suspension (as Remove does).
                if used.isEmpty { store.applyDubDefaults(account: .noKey) }
                elevenLabsKey = key
                elevenLabsResult = key.isEmpty ? "Add your ElevenLabs key in Settings > AI" : "Key saved securely on this Mac."
                await ElevenLabsVoiceCache.shared.invalidate()
                try Task.checkCancellation()
                guard generation == store.profileGeneration else { return }
                // Another key's list is replaced when its own arrives.
                if used.isEmpty { elevenLabsModels = nil }
                if !used.isEmpty {
                    let account: DubDefaults.Account
                    do { account = .models(try await ElevenLabsClient(apiKey: used).speechModels()) }
                    catch { account = DubDefaults.account(after: error) }
                    try Task.checkCancellation()
                    guard generation == store.profileGeneration else { return }
                    // A team key that arrived meanwhile has its own answer.
                    if used == (try? ServiceKeys.elevenLabs()) {
                        if case .models(let models) = account {
                            elevenLabsModels = models
                            elevenLabsModelsKey = used
                        }
                        // The Eleven v4 default waits for a key on this Mac; it
                        // takes this answer rather than asking the account again.
                        store.applyDubDefaults(account: account)
                    }
                }
                if case .check = action {
                    guard !superseded else { return }
                    let subscription = try await ElevenLabsSubscriptionCache.shared.refresh()
                    guard !superseded else { return }
                    let whose = store.teamSync.sharedKeys[.elevenLabs] == nil ? "Connected" : "Team key connected"
                    elevenLabsResult = "\(whose): \(subscription.tier), \(subscription.characterCount)/\(subscription.characterLimit) credits this month"
                    // Also refresh account voices, including clones added since launch.
                    try await ElevenLabsVoiceCache.shared.refresh()
                }
            }
        } catch {
            guard !superseded, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            elevenLabsResult = error.logged()
        }
    }
}

/// One line per provider that reported models: how many and which.
private func modelsRowText(_ entry: DiscoveredProviderModels) -> String {
    let names = entry.models.map(\.name)
    return entry.authoritative
        ? "Offers \(names.count): " + names.joined(separator: ", ")
        : "Aliases: " + names.joined(separator: ", ")
}

private extension AISettingsTab {
    var modelsSummary: String {
        let found = AICatalog.discovered
        guard let codex = found["codex"] else {
            return "Codex CLI has not reported its models yet (no models cache found)."
        }
        return "Codex CLI offers \(codex.models.count) model\(codex.models.count == 1 ? "" : "s")."
    }

    func modelsRow(provider: AICatalog.Provider, entry: DiscoveredProviderModels) -> some View {
        LabeledContent("Models") {
            Text(modelsRowText(entry))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct AvailabilityRow: View {
    @Environment(AppStore.self) private var store
    let providerKey: String
    @State private var available: Bool?
    @State private var signIn: ProviderAuth.State?
    @State private var confirmingSignOut = false
    @State private var signingOut = false
    @State private var signOutError: String?

    private var isInstalling: Bool { store.installingProviderCLIs.contains(providerKey) }
    private var label: String { AICatalog.provider(providerKey)?.label ?? providerKey }

    private func signOut() {
        let key = providerKey
        signingOut = true
        Task {
            do {
                try await ProviderAuth.signOut(provider: key, binary: await store.ai.binaryURL(forProvider: key))
            } catch {
                signOutError = error.localizedDescription
            }
            signingOut = false
            if key == providerKey { await refresh() }
        }
    }

    var body: some View {
        LabeledContent("Status") {
            switch available {
            case .none:
                ProgressView().controlSize(.small)
            case .some(true):
                HStack(spacing: 8) {
                    switch signIn {
                    case .none:
                        Text("Installed").foregroundStyle(.green)
                        ProgressView().controlSize(.small)
                    case .signedIn:
                        Text("Installed, signed in").foregroundStyle(.green)
                    case .signedOut:
                        Text("Installed, not signed in").foregroundStyle(.orange)
                    case .unknown:
                        Text("Installed").foregroundStyle(.green)
                    }
                    if signIn == .signedOut || signIn == .unknown {
                        Button("Sign In…") { store.openProviderSignIn(providerKey, fromSettings: true) }
                            .controlSize(.small)
                            .help(providerKey == "antigravity"
                                  ? "Opens the Google sign-in page and a place to paste the code it shows."
                                  : CLISignInPlan.plan(provider: providerKey) != nil
                                  ? "Opens the sign-in page in your browser, then checks that the provider answers."
                                  : "Opens this CLI's sign-in in Terminal, then checks that it answers.")
                    }
                    if signIn == .signedIn, ProviderAuth.canSignOut(provider: providerKey) {
                        if signingOut {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Sign Out…") { confirmingSignOut = true }
                                .controlSize(.small)
                                .help("Signs \(label) out on this Mac, in Clip Builder and in Terminal")
                        }
                    }
                }
                .confirmationDialog("Sign out of \(label)?", isPresented: $confirmingSignOut) {
                    Button("Sign Out", role: .destructive) { signOut() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This signs \(label) out on this Mac, in Terminal too. Clip Builder cannot use it until you sign in again.")
                }
                .alert("Could not sign out of \(label)", isPresented: Binding(
                    get: { signOutError != nil }, set: { if !$0 { signOutError = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(signOutError ?? "")
                }
            case .some(false):
                HStack(spacing: 8) {
                    Text("Not installed").foregroundStyle(.red)
                    if isInstalling {
                        ProgressView().controlSize(.small)
                        Text("Installing…").foregroundStyle(.secondary)
                    } else if ProviderCLIInstaller.canInstall(providerKey) {
                        Button("Install") {
                            store.installProviderCLI(providerKey)
                        }
                        .controlSize(.small)
                        .help("Downloads and installs \(label) on this Mac. It can take a few minutes; then sign in here.")
                    }
                }
            }
        }
        .task(id: providerKey) {
            await refresh()
        }
        .onChange(of: isInstalling) { _, installing in
            guard !installing else { return }
            Task { await refresh() }
        }
        // The sign-in sheet closed: whatever it achieved shows here.
        .onChange(of: store.settingsAntigravitySignIn == nil) { _, closed in
            guard closed, providerKey == "antigravity" else { return }
            Task { await refresh() }
        }
        .onChange(of: store.settingsProviderSignIn == nil) { _, closed in
            guard closed else { return }
            Task { await refresh() }
        }
    }

    private func refresh() async {
        signIn = nil
        let binary = await store.ai.binaryURL(forProvider: providerKey)
        available = binary != nil
        guard binary != nil else { return }
        signIn = await ProviderAuth.status(provider: providerKey, binary: binary)
    }
}
