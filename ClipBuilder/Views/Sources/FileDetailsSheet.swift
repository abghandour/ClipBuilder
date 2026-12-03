import AppKit
import SwiftUI

/// Everything on record about one source file, in tabs: the file and its
/// analysis, the fight statistics, the fight research, the transcript and
/// the people.
/// See docs/Sources-Inspector-Plan.md.
struct FileDetailsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let video: VideoRecord
    let projectNames: [String]
    let input: FileStepSummary.Inputs
    var onRunSteps: ([AnalysisSteps.Step]) -> Void
    var onAnalyze: () -> Void

    enum Tab: String, Identifiable {
        case overview = "Overview", fight = "Fight", research = "Fight Research", transcript = "Transcript", people = "People"
        var id: String { rawValue }
    }

    @State private var tab: Tab

    init(video: VideoRecord, projectNames: [String], input: FileStepSummary.Inputs, initialTab: Tab = .overview,
         onRunSteps: @escaping ([AnalysisSteps.Step]) -> Void, onAnalyze: @escaping () -> Void) {
        self.video = video
        self.projectNames = projectNames
        self.input = input
        self.onRunSteps = onRunSteps
        self.onAnalyze = onAnalyze
        _tab = State(initialValue: initialTab)
    }

    @State private var roster: [VideoPersonRecord] = []
    @State private var lines: [TranscriptRow] = []
    @State private var search = ""
    @State private var showTranscript = false
    @State private var copied = false
    /// The Fight Research tab has unsaved edits; leaving it asks first.
    @State private var researchUnsaved = false
    @State private var researchSaveRequest = 0
    @State private var leaving: (() -> Void)?
    @State private var confirmLeave = false

    private var current: VideoRecord { store.videos.first { $0.id == video.id } ?? video }

    private var tabs: [Tab] {
        var tabs = [Tab.overview]
        if current.type?.supportsFightFeatures == true { tabs += [.fight, .research] }
        tabs += [.transcript, .people]
        return tabs
    }

    /// Leaves the Fight Research tab (another tab, or closing), asking first when its story has unsaved edits.
    private func leave(_ action: @escaping () -> Void) {
        if tab == .research, researchUnsaved {
            leaving = action
            confirmLeave = true
        } else {
            action()
        }
    }

    private var location: String {
        let parts = [current.isLocal ? "On this Mac" : nil, current.driveFileID != nil ? "In Drive" : nil].compactMap { $0 }
        return parts.isEmpty ? "Not on this Mac" : parts.joined(separator: " · ")
    }

    var body: some View {
        let headline = FileStepSummary.headline(FileStepSummary.rows(input))
        VStack(spacing: Theme.spaceM) {
            HStack(spacing: Theme.spaceM) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(current.filename)
                        .font(.title3.bold())
                        .lineLimit(1).truncationMode(.middle)
                    Text([current.type?.label ?? "No type", current.duration.timecode, "\(current.width)×\(current.height)",
                          current.language.map(VideoLanguage.name)].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: Theme.spaceM)
                HStack(spacing: 4) {
                    Image(systemName: headline.complete ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(headline.complete ? Color.green : Color.orange)
                        .accessibilityHidden(true)
                    Text(headline.text).foregroundStyle(.secondary)
                }
                .font(.caption)
                .lineLimit(1).fixedSize()
                // Escape belongs to the close button; one binding is enough.
                Button("Done") { leave { dismiss() } }
            }
            Picker("Section", selection: Binding(get: { tab }, set: { next in
                if next != tab { leave { tab = next } }
            })) {
                ForEach(tabs) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Divider()
            Group {
                switch tab {
                case .overview: overview
                case .fight: FightActionDetailSheet(video: current, embedded: true)
                case .research:
                    FightResearchSheet(video: current, embedded: true, unsaved: $researchUnsaved,
                                       saveRequest: researchSaveRequest) {
                        let next = leaving
                        leaving = nil
                        next?()
                    }
                case .transcript: transcript
                case .people: people
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(Theme.spaceL)
        .frame(minWidth: 1140, idealWidth: 1200, maxWidth: .infinity, minHeight: 700, idealHeight: 880, maxHeight: .infinity)
        .modalCloseButton { leave { dismiss() } }
        .appJobSetupPresentation()
        // A Run or Transcribe here may ask which engine: the question shows on this window.
        .modifier(TranscriptionModelChoiceDialog())
        .confirmationDialog("Save the fight research edits?", isPresented: $confirmLeave) {
            // A run in flight replaces the story when it lands: saving now would be undone.
            if !store.fightResearchInFlight.contains(video.id) {
                Button("Save") { researchSaveRequest += 1 }
            }
            Button("Discard", role: .destructive) {
                let next = leaving
                leaving = nil
                researchUnsaved = false
                next?()
            }
            Button("Cancel", role: .cancel) { leaving = nil }
        } message: {
            Text(store.fightResearchInFlight.contains(video.id)
                 ? "Research is still running and will replace the story when it finishes, so these edits cannot be saved now. Cancel to keep editing."
                 : "The edited story has not been saved. Generated videos use the saved one.")
        }
        .task(id: "\(video.id)|\(store.videoPeopleVersion)") {
            let refreshed = await store.videoPeople(for: video.id)
            if !Task.isCancelled { roster = refreshed }
        }
        .task(id: "\(video.id)|\(store.transcriptCountsVersion)|\(current.activeTranscriptionKey ?? "")|\(showTranscript)") {
            let rows = await store.transcriptRows(videoID: video.id).filter { !$0.isTranslation }
            if !Task.isCancelled { lines = rows }
        }
        .onChange(of: tabs) { _, available in
            if !available.contains(tab) {
                // The tab is gone, and with it whatever was waiting on its answer.
                tab = .overview
                leaving = nil
                confirmLeave = false
                researchUnsaved = false
            }
        }
        .onChange(of: store.profileGeneration) { dismiss() }
        .sheet(isPresented: $showTranscript) {
            TranscriptSheet(video: current, focusSetsPicker: true)
        }
    }

    // MARK: Overview

    private var overview: some View {
        HStack(alignment: .top, spacing: Theme.spaceL) {
            VStack(alignment: .leading, spacing: Theme.spaceM) {
                card("File") {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Theme.spaceM, verticalSpacing: 6) {
                        // Type, duration, picture size and language are in the header.
                        fact("Location", location)
                        fact("Added", current.createdDate == .distantPast ? "Not recorded"
                             : current.createdDate.formatted(date: .abbreviated, time: .omitted))
                        fact("Projects", projectNames.isEmpty ? "Not in any project" : projectNames.joined(separator: ", "))
                        fact("Batch", store.activeLayer(videoID: current.id).run?.name ?? "None")
                    }
                }
                card("Models") {
                    let roles: [(String, AIProvenance?)] = [("People", current.peopleProvenance), ("Scenes", current.visualAnalysisProvenance),
                                                           ("Transcript", current.transcriptionProvenance), ("File name", current.namingProvenance)]
                    let recorded = roles.compactMap { role, value in value.map { (role, $0) } }
                    if recorded.isEmpty {
                        Text("No model has worked on this file yet.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Theme.spaceM, verticalSpacing: 6) {
                            ForEach(recorded, id: \.0) { role, provenance in
                                GridRow {
                                    Text(role).font(.caption).foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(provenance.shortLabel).font(.caption).lineLimit(1)
                                        Text([provenance.at?.formatted(date: .abbreviated, time: .shortened),
                                              provenance.durationLabel.map { "took \($0)" }].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                    HStack(spacing: 4) {
                        AIInfoButton(size: 12, video: current)
                        Text("Prompts and settings of each run")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 340)
            card(nil) {
                FileAnalysisSection(video: current, input: input, onRunSteps: onRunSteps, onAnalyze: onAnalyze,
                                    onEditTranscript: { showTranscript = true },
                                    onResearch: { tab = .research }, showsHeadline: false,
                                    transcriptEditorOpen: showTranscript) {
                    Text(roster.isEmpty ? "\(input.steps.peopleCount) found" : roster.map(\.displayName).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                }
                Text("Redo a step from its row and pick what does it. A missing step runs at once on the default model.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.caption).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card<Content: View>(_ title: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            if let title { Text(title).font(.caption.weight(.semibold)) }
            content()
        }
        .padding(Theme.spaceM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
    }

    // MARK: Transcript

    private var shownLines: [TranscriptRow] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? lines : lines.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    private func speaker(_ row: TranscriptRow, names: [String: String]) -> String? {
        guard case .person(let key) = row.speaker else { return nil }
        return names[key] ?? key
    }

    private var transcript: some View {
        let shown = shownLines
        let names = Dictionary(store.people.map { ($0.key, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        // One column for every line, or lines without a speaker start further left.
        let hasSpeakers = shown.contains { speaker($0, names: names) != nil }
        return VStack(alignment: .leading, spacing: Theme.spaceS) {
            HStack(spacing: Theme.spaceS) {
                TextField("Search this transcript", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
                Text(search.isEmpty ? "\(lines.count) lines" : "\(shown.count) of \(lines.count) lines")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(shown.map(\.text).joined(separator: "\n"), forType: .string)
                    copied = true
                }
                .lineLimit(1).fixedSize()
                .disabled(shown.isEmpty)
                .help("Copy the lines shown")
                Button("Edit…", systemImage: "text.quote") { showTranscript = true }
                    .lineLimit(1).fixedSize()
                    .help("Choose the active transcript set or edit its text")
            }
            if shown.isEmpty {
                ContentUnavailableView {
                    Label(lines.isEmpty ? "No transcript yet" : "No line matches", systemImage: "text.quote")
                } actions: {
                    if lines.isEmpty {
                        Button("Transcribe") { onRunSteps([.transcript]) }
                            .disabled(!current.isPresent || store.transcribingVideoIDs.contains(current.id))
                            .help(current.isPresent ? "Transcribes this file now" : VideoRecord.notPresentReason)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(shown) { row in
                            HStack(alignment: .firstTextBaseline, spacing: Theme.spaceM) {
                                Text(row.startTime.timecode)
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    .frame(width: 56, alignment: .trailing)
                                if hasSpeakers {
                                    Text(speaker(row, names: names) ?? "")
                                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .frame(width: 120, alignment: .leading)
                                }
                                Text(row.text)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 5)
                            Divider()
                        }
                    }
                }
            }
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    // MARK: People

    private var people: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            HStack {
                Text(roster.isEmpty ? "Nobody detected yet" : "\(roster.count) in this file")
                    .font(.caption.weight(.semibold))
                if let provenance = current.peopleProvenance {
                    Text("Detected by \(provenance.shortLabel)")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if roster.isEmpty {
                ContentUnavailableView {
                    Label("Nobody detected yet", systemImage: "person.2")
                } actions: {
                    Button("Detect People") { onRunSteps([.people]) }
                        .disabled(!current.isPresent || store.isStepBusy(.people, video: current))
                        .help(current.isPresent ? "Watches the video and finds who appears in it" : VideoRecord.notPresentReason)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: Theme.spaceM)], spacing: Theme.spaceM) {
                        ForEach(roster) { person in
                            HStack(alignment: .top, spacing: Theme.spaceM) {
                                VideoPersonAvatar(record: person, videoURL: current.url, size: 54)
                                    .padding(.top, 6)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 4) {
                                        Text(person.displayName).font(.callout.weight(.semibold)).lineLimit(1)
                                        if person.isVIP {
                                            Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                                                .accessibilityLabel("VIP")
                                        }
                                    }
                                    if !person.descriptor.isEmpty {
                                        Text(person.descriptor)
                                            .font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(3)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    let seconds = person.ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
                                    Text(person.ranges.isEmpty ? "Time on screen not recorded"
                                         : "On screen \(seconds.timecode) of \(current.duration.timecode), in \(person.ranges.count) stretch\(person.ranges.count == 1 ? "" : "es")")
                                        .font(.caption2).foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(Theme.spaceM)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
                        }
                    }
                }
            }
        }
    }
}
