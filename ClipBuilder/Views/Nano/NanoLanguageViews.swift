import SwiftUI

// Nano's languages (docs/Nano-Languages-Plan.md): step 2's list, step 3's
// tabs and a dub's own passages, step 4's warning.

/// Step 2: the languages this reel is made in, with their voices.
struct NanoLanguageList: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    /// Who lacks a voice, by language; a missing one is still being read.
    @State private var gaps: [String: [String]?] = [:]
    @State private var offered: [String] = []

    var body: some View {
        let rows = store.nanoLanguageRows(video)
        let muted = store.nanoOptions(store.nano.settings, video: video).muteSource
        let on = rows.filter(\.isOn)
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            SectionLabel("Languages for this reel")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    line(row)
                    Divider()
                }
                addMenu(rows)
                    .padding(.horizontal, Theme.spaceS).padding(.vertical, 6)
                    .disabled(muted || store.nano.draftKey?.videoID != video.id)
            }
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            Text(on.isEmpty ? "Pick at least one language to make the reel."
                 : muted ? "The recipe mutes the source sound, so there is no speech to dub."
                 : on.count > 1 ? "In the next step you check the passages in each one."
                 : rows.contains { $0.source == .offered } ? "The recipe does not dub. Switch a language on to dub this reel." : "")
                .font(.caption).foregroundStyle(on.isEmpty ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: VoiceKey(video: video.id, languages: on.compactMap(\.target.dubLanguage),
                           voices: store.editingDefaults.dubVoices ?? [:], transcripts: store.transcriptCountsVersion,
                           people: store.videoPeopleVersion, engine: store.dubEngine, generation: store.profileGeneration)) {
            let dubs = on.compactMap(\.target.dubLanguage)
            gaps = [:]
            guard !dubs.isEmpty else { return }
            let read = await store.nanoVoiceGaps(video, languages: dubs)
            guard !Task.isCancelled else { return }
            gaps = read
        }
        .task(id: "\(store.activeProfile.profileName) \(store.dubEngine)") {
            let engine = store.dubEngine
            let voices = await DubLanguageChoices.voices(engine: engine)
            guard !Task.isCancelled else { return }
            offered = DubLanguageChoices.languages(voices: voices, engine: engine)
        }
    }

    private struct VoiceKey: Equatable {
        var video: Int64
        var languages: [String]
        var voices: [String: String]
        var transcripts: Int
        var people: Int
        var engine: DubVoiceEngine
        var generation: Int
    }

    private func line(_ row: NanoLanguagePick.Row) -> some View {
        let name = store.nanoLanguageName(row.target.dubLanguage, video: video)
        return HStack(spacing: Theme.spaceS) {
            Toggle(isOn: Binding(get: { row.isOn }, set: { _ in store.nanoSwitchLanguage(row, video: video) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.target.isDub ? "\(name) dub" : name).lineLimit(1)
                    Text(source(row.source)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(store.nano.draftKey?.videoID != video.id)
            .help(row.isOn ? "Leave \(name) out of this reel" : "Make this reel in \(name) too")
            Spacer(minLength: 0)
            if row.isOn, let code = row.target.dubLanguage { voices(code) }
            if row.source == .added, let code = row.target.dubLanguage {
                Button("Remove \(name)", systemImage: "xmark") { store.nanoRemoveAddedLanguage(code, video: video) }
                    .labelStyle(.iconOnly).buttonStyle(.borderlessHover).controlSize(.small)
                    .help("Take \(name) off this list")
            }
        }
        .padding(.horizontal, Theme.spaceS).padding(.vertical, 6)
    }

    private func source(_ source: NanoLanguagePick.Row.Source) -> String {
        switch source {
        case .original: "Original, spoken in the video"
        case .recipe: "From the recipe"
        case .project: "From this project"
        case .added: "Added to this reel"
        case .offered: "One of this project's languages"
        }
    }

    @ViewBuilder
    private func voices(_ code: String) -> some View {
        if let known = gaps[code] {
            let missing = known ?? []
            let text = known == nil ? "Voices not found" : missing.isEmpty ? "Voices ready"
                : missing.count == 1 ? "No voice for \(missing[0])" : "\(missing.count) voices missing"
            Label(text, systemImage: known != nil && missing.isEmpty ? "checkmark" : "exclamationmark.triangle")
                .font(.caption).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(known != nil && missing.isEmpty ? Color.secondary : Color.orange)
                .help(known == nil ? "The voices for this language could not be read"
                      : missing.isEmpty ? "Everyone who speaks has a voice"
                      : "No voice yet: \(missing.joined(separator: ", ")). Continue asks for them.")
        } else {
            ProgressView().controlSize(.mini).accessibilityLabel("Reading the voices")
        }
    }

    private func addMenu(_ rows: [NanoLanguagePick.Row]) -> some View {
        let listed = Set(rows.map(\.id))
        let spoken = store.runSpokenLanguages(videos: [video]).map { NanoLanguagePick.key(.dub($0)) }
        let choices = LanguageTarget.menuChoices(project: store.projectLanguages.dub, offered: offered, selected: [])
            .filter { !listed.contains(NanoLanguagePick.key(.dub($0))) && !spoken.contains(NanoLanguagePick.key(.dub($0))) }
        return Menu {
            ForEach(choices, id: \.self) { code in
                Button(DubLanguageChoices.name(code)) { store.nanoAddLanguage(code, video: video) }
            }
        } label: {
            Label("Add Language", systemImage: "plus").lineLimit(1)
        }
        .menuStyle(.button).controlSize(.small).fixedSize()
        .disabled(choices.isEmpty)
        .help("Dub this reel into another language. The recipe stays as it is.")
    }
}

/// Steps 3 and 4: one tab per language, each with its length and how many
/// of its passages need a look.
struct NanoLanguageTabs: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let languages: [String?]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            picker(lengths: true).pickerStyle(.segmented)
            picker(lengths: false).pickerStyle(.segmented)
            picker(lengths: true).pickerStyle(.menu)
        }
        .labelsHidden()
        .help("The reel in each language. A dub starts from the original's passages; what you change in its tab changes only that dub.")
    }

    private func picker(lengths: Bool) -> some View {
        let nano = store.nano
        return Picker("Language", selection: Binding(get: { nano.language }, set: { store.nanoOpenLanguage($0) })) {
            ForEach(languages, id: \.self) { language in
                let reading = nano.reading(language)
                let count = reading.warnings(notes: nano.passageNotes, isDub: language != nil).count
                let name = store.nanoLanguageName(language, video: video)
                let length = lengths ? " " + NanoPassagePick.clock(reading.seconds) : ""
                // A segment draws no image inside its text, so the sign is a character.
                Group {
                    if count > 0 { Text("\(name)\(length) ⚠︎ \(count)") }
                    else { Text(name + length) }
                }
                .accessibilityLabel("\(name), \(reading.seconds.timecode)" + (count > 0 ? ", \(count) to check" : ""))
                .tag(language)
            }
        }
        .fixedSize()
    }
}

/// Whether the open language's passages make sense, and Check.
struct NanoCheckRow: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let nano = store.nano
        let language = nano.language
        let open = store.nanoUnchecked(language).count
        let all = nano.reading(language).entries.filter { $0.passage.state != .leftOut && !$0.words.isEmpty }.count
        let warnings = nano.reading(language).warnings(notes: nano.passageNotes, isDub: language != nil).count
        let problem = nano.checkProblems[NanoModel.languageKey(language)]
        HStack(spacing: Theme.spaceS) {
            if store.nanoIsChecking(language) {
                ProgressView().controlSize(.mini)
                Text("Checking what each passage says…").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            } else {
                Group {
                    if let problem {
                        Label("Could not check: \(problem)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).help(problem)
                    } else if warnings > 0 {
                        Label("\(warnings) passage\(warnings == 1 ? "" : "s") to look at", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    } else if open > 0 {
                        Text(open == all ? "Not checked yet" : "\(open) changed since the last check").foregroundStyle(.secondary)
                    } else {
                        Label("Every passage makes sense", systemImage: "checkmark").foregroundStyle(.secondary)
                    }
                }
                .font(.caption).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Button { store.nanoCheckPassages(again: open == 0) } label: {
                    Label(open == 0 ? "Check Again" : "Check", systemImage: "sparkles").lineLimit(1).fixedSize()
                }
                .controlSize(.small).disabled(all == 0)
                .help("Let the AI read each passage as this version says it: whether it makes sense by itself, and what it means. It only warns.")
            }
        }
    }
}

/// A dub's passages: what is said, what it comes from, and what differs
/// from the original.
struct NanoDubPassages: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let language: String

    var body: some View {
        let nano = store.nano
        let reading = nano.reading(language)
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            ForEach(Array(reading.entries.enumerated()), id: \.element.id) { index, entry in
                card(entry, number: index + 1, canLeaveOut: reading.clips.count > 1)
            }
        }
        .padding(.vertical, Theme.spaceS)
    }

    private var name: String { DubLanguageChoices.languageName(language) }

    @ViewBuilder
    private func card(_ entry: NanoLanguageReading.Entry, number: Int, canLeaveOut: Bool) -> some View {
        let nano = store.nano
        let passage = entry.passage
        let note = nano.passageNotes[entry.key]
        let warning = NanoLanguageReading.warning(entry, note: note, isDub: true)
        let selected = nano.selectedClipID == entry.id
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceS) {
                Text("\(number)").font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(.black)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(RangeReviewPalette.bar(RangeReviewPalette.slot(number - 1, family: .transcript)),
                                in: RoundedRectangle(cornerRadius: 4))
                Text(length(passage)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                if passage.state != .leftOut {
                    if warning != nil {
                        Label("Look at this", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            .font(.caption).lineLimit(1).fixedSize()
                    } else if note != nil {
                        Label("Makes sense", systemImage: "checkmark").foregroundStyle(.green)
                            .font(.caption).lineLimit(1).fixedSize()
                    }
                }
            }
            if passage.state == .leftOut {
                Text(entry.words).font(.callout).foregroundStyle(.tertiary).lineLimit(2)
            } else {
                if let note {
                    Text(note.spoken).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if let meaning = note.meaning {
                        Text("Means: \(meaning)").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(note == nil ? entry.words : "From: \(entry.words)")
                    .font(note == nil ? .callout : .caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let warning {
                    Text(warning).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let note, !NanoPassageCheck.fits(note.spoken, in: passage.clip.duration) {
                    Text("About \(seconds(NanoPassageCheck.estimatedSeconds(note.spoken))) of speech in \(seconds(passage.clip.duration)): it may sound rushed.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: Theme.spaceS) {
                Text(state(passage)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                actions(passage, canLeaveOut: canLeaveOut)
            }
            .controlSize(.small)
        }
        .padding(Theme.spaceS)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { store.nanoSelect(entry.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Passage \(number) in \(name)")
    }

    @ViewBuilder
    private func actions(_ passage: NanoLanguagePassage, canLeaveOut: Bool) -> some View {
        if passage.state == .leftOut {
            button("Put Back", "Play this passage in \(name) again") { store.nanoChoose(.putBack, passage: passage.id) }
        } else {
            if passage.originalChanged {
                button("Keep Mine", "Keep this passage as you set it for \(name)") { store.nanoChoose(.keepMine, passage: passage.id) }
            }
            if passage.state == .custom || passage.state == .suggested {
                button("Match Original", "Start and end where the original does") { store.nanoChoose(.matchOriginal, passage: passage.id) }
            }
            if passage.state == .matched {
                button("Whole Sentences", "Let the ends follow whole sentences again") { store.nanoChoose(.suggested, passage: passage.id) }
            }
            Menu {
                Button("Leave Out of \(name)") { store.nanoChoose(.leaveOut, passage: passage.id) }.disabled(!canLeaveOut)
                if passage.state == .custom {
                    Button("Whole Sentences Again") { store.nanoChoose(.suggested, passage: passage.id) }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuIndicator(.hidden).fixedSize()
            .help(canLeaveOut ? "Leave this passage out of \(name)" : "\(name)'s last passage cannot be left out")
            .accessibilityLabel("More for this passage")
        }
    }

    private func button(_ title: String, _ help: String, run: @escaping () -> Void) -> some View {
        Button(title, action: run).lineLimit(1).fixedSize().help(help)
    }

    private func seconds(_ value: Double) -> String { String(format: "%.1f s", value) }

    private func length(_ passage: NanoLanguagePassage) -> String {
        guard passage.state != .leftOut else { return "Left out" }
        guard abs(passage.difference) >= 0.05 else { return seconds(passage.clip.duration) }
        return "\(seconds(passage.clip.duration)) · \(passage.difference > 0 ? "+" : "−")\(seconds(abs(passage.difference)))"
    }

    private func state(_ passage: NanoLanguagePassage) -> String {
        switch passage.state {
        case .same: "Same as the original"
        case .suggested: "Moved to whole sentences"
        case .custom: "Set by you for \(name)"
        case .matched: "Kept as the original"
        case .leftOut: "Only in the other languages"
        }
    }
}

/// Step 4: passages still to look at, each language with a way to them.
struct NanoLanguageWarnings: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    var body: some View {
        let found = store.nanoLanguageWarnings(video)
        if !found.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                ForEach(found, id: \.language) { item in
                    let numbers = item.warnings.map { String($0.number) }
                    HStack(spacing: Theme.spaceS) {
                        Label("\(store.nanoLanguageName(item.language, video: video)): passage\(numbers.count == 1 ? "" : "s") \(numbers.formatted(.list(type: .and)))",
                              systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange).lineLimit(1).truncationMode(.tail)
                            .help(item.warnings.map { "Passage \($0.number): \($0.text)" }.joined(separator: "\n"))
                        Spacer(minLength: 0)
                        Button("Fix…") { store.nanoFix(item.language, number: item.warnings[0].number) }
                            .controlSize(.small).lineLimit(1).fixedSize()
                            .help("Open it in step 3")
                    }
                }
                Text("They may not make sense by themselves. You can generate anyway.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
