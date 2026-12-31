import SwiftUI

// Nano's languages (docs/Nano-Languages-Plan.md): step 3's tabs, the list
// of languages in its header, and a dub's own passages.

/// Step 3's Languages button, in the header: the list of languages, with a
/// warning when someone has no voice in a dub.
struct NanoLanguagesButton: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    @Binding var gaps: NanoVoiceGaps
    @State private var listing = false

    var body: some View {
        let rows = store.nanoLanguageRows(video)
        let dubs = rows.filter(\.isOn).compactMap(\.target.dubLanguage)
        let lacking = dubs.contains { gaps.lacksVoice($0) }
        Button { listing.toggle() } label: {
            HStack(spacing: Theme.spaceXS) {
                if lacking { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true) }
                Text("Languages")
                Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .lineLimit(1).fixedSize()
        }
        .help(lacking ? "Someone in this reel has no voice yet. Open to choose one." : "Choose the languages this reel is made in")
        .accessibilityLabel(lacking ? "Languages, a voice is missing" : "Languages")
        .popover(isPresented: $listing, arrowEdge: .bottom) {
            NanoLanguageList(video: video, rows: rows, gaps: gaps.byLanguage, close: { listing = false })
        }
        .task(id: VoiceKey(video: video.id, languages: dubs, passages: store.nanoPassages(dubs.map { .dub($0) }),
                           voices: store.editingDefaults.dubVoices ?? [:], transcripts: store.transcriptCountsVersion,
                           speakers: store.transcriptReviewsVersion, people: store.videoPeopleVersion, engine: store.dubEngine,
                           generation: store.profileGeneration)) {
            gaps.byLanguage = gaps.byLanguage.filter { dubs.contains($0.key) }
            guard !dubs.isEmpty else { return }
            // Dragging a passage's end changes it many times a second.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let read = await store.nanoVoiceGaps(video, languages: dubs, passages: store.nanoPassages(dubs.map { .dub($0) }))
            guard !Task.isCancelled else { return }
            gaps.byLanguage = read
        }
    }

    private struct VoiceKey: Equatable {
        var video: Int64
        var languages: [String]
        var passages: [ClosedRange<Double>]?
        var voices: [String: String]
        var transcripts: Int
        var speakers: Int
        var people: Int
        var engine: DubVoiceEngine
        var generation: Int
    }
}

/// Who lacks a voice, by language; a missing one is still being read.
struct NanoVoiceGaps {
    var byLanguage: [String: [String]?] = [:]

    /// Read, and someone has no voice (or no voice could be read).
    func lacksVoice(_ language: String) -> Bool {
        guard let known = byLanguage[language] else { return false }
        return known.map { !$0.isEmpty } ?? true
    }
}

/// Who has no voice in the open dub, and Choose Voices.
struct NanoVoiceRow: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let gaps: NanoVoiceGaps

    var body: some View {
        if let language = store.nano.language, gaps.lacksVoice(language) {
            HStack(spacing: Theme.spaceS) {
                Label(NanoLanguageList.voiceText(gaps.byLanguage[language] ?? nil, language: store.nanoLanguageName(language, video: video)),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Button("Choose Voices…") { store.nanoChooseVoices(video) }
                    .controlSize(.small).lineLimit(1).fixedSize()
                    .help("Give everyone who speaks in this reel a voice")
            }
        }
    }
}

/// The languages this reel is made in, with their voices.
struct NanoLanguageList: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let rows: [NanoLanguagePick.Row]
    let gaps: [String: [String]?]
    let close: () -> Void
    @State private var offered: [String] = []

    var body: some View {
        let muted = store.nanoOptions(store.nano.settings, video: video).muteSource
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                line(row)
                Divider()
            }
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                addMenu(rows).disabled(muted || store.nano.draftKey?.videoID != video.id)
                Text(muted ? "The recipe mutes the source sound, so there is no speech to dub."
                     : rows.first?.isOn == false ? "\(store.nanoLanguageName(nil, video: video)) is not made, but its passages still set the dubs'."
                     : "For this reel only. Switching a language off keeps its passages.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(.horizontal, Theme.spaceS).padding(.vertical, Theme.spaceS)
        }
        .padding(Theme.spaceXS)
        .frame(width: 400)
        .task(id: "\(store.activeProfile.profileName) \(store.dubEngine)") {
            let engine = store.dubEngine
            let voices = await DubLanguageChoices.voices(engine: engine)
            guard !Task.isCancelled else { return }
            offered = DubLanguageChoices.languages(voices: voices, engine: engine)
        }
    }

    static func voiceText(_ missing: [String]?, language: String? = nil) -> String {
        let what = language.map { "\($0) voice" } ?? "voice"
        guard let missing else { return language.map { "\($0) voices not found" } ?? "Voices not found" }
        if missing.isEmpty { return "Voices ready" }
        return missing.count == 1 ? "No \(what) for \(missing[0])" : "\(missing.count) people have no \(what)"
    }

    private func line(_ row: NanoLanguagePick.Row) -> some View {
        let name = store.nanoLanguageName(row.target.dubLanguage, video: video)
        let canSwitch = NanoLanguagePick.canSwitch(row.target, in: rows)
        return HStack(spacing: Theme.spaceS) {
            Toggle(isOn: Binding(get: { row.isOn }, set: { _ in store.nanoSwitchLanguage(row, video: video) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.target.isDub ? "\(name) dub" : name).lineLimit(1)
                    Text(source(row.source)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(!canSwitch || store.nano.draftKey?.videoID != video.id)
            .help(!canSwitch ? "A reel needs at least one language" : row.isOn ? "Leave \(name) out of this reel" : "Make this reel in \(name) too")
            Spacer(minLength: 0)
            if row.isOn, let code = row.target.dubLanguage { voices(code) }
            if row.source == .added, let code = row.target.dubLanguage {
                Button("Remove \(name)", systemImage: "xmark") { store.nanoRemoveAddedLanguage(code, video: video) }
                    .labelStyle(.iconOnly).buttonStyle(.borderlessHover).controlSize(.small)
                    .disabled(!canSwitch)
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
            let ready = known?.isEmpty == true
            Label(Self.voiceText(known), systemImage: ready ? "checkmark" : "exclamationmark.triangle")
                .font(.caption).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(ready ? Color.secondary : Color.orange)
                .help(known.map { $0.isEmpty ? "Everyone who speaks in the reel has a voice"
                    : "No voice yet: \($0.joined(separator: ", ")). Generate asks for them." } ?? "The voices for this language could not be read")
            if !ready {
                Button("Choose…") { close(); store.nanoChooseVoices(video) }
                    .controlSize(.small).lineLimit(1).fixedSize()
                    .help("Give everyone who speaks in this reel a voice")
            }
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

/// One tab per language, each with its length and how many
/// of its passages need a look.
struct NanoLanguageTabs: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let languages: [String?]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            picker(lengths: true).pickerStyle(.segmented)
            picker(lengths: false).pickerStyle(.segmented)
            picker(lengths: false, codes: true).pickerStyle(.segmented)
            picker(lengths: false, codes: true, mark: "off").pickerStyle(.segmented)
            picker(lengths: true).pickerStyle(.menu)
        }
        .labelsHidden()
        .help("The reel in each language. A dub starts from the original's passages; what you change in its tab changes only that dub.")
    }

    /// `codes`: a language that is not made goes by its code, so its mark
    /// does not cost the others their tabs.
    private func picker(lengths: Bool, codes: Bool = false, mark: String = "not made") -> some View {
        let nano = store.nano
        return Picker("Language", selection: Binding(get: { nano.language }, set: { store.nanoOpenLanguage($0) })) {
            ForEach(languages, id: \.self) { language in
                let reading = nano.reading(language)
                let count = reading.warnings(notes: nano.passageNotes, isDub: language != nil).count
                let name = store.nanoLanguageName(language, video: video)
                let isMade = !(nano.skippedLanguages[video.id] ?? []).contains(NanoModel.languageKey(language))
                let code = ProjectLanguageResolver.languageCode(language ?? store.runSpokenLanguages(videos: [video]).first ?? "").uppercased()
                // Nobody may know yet what is spoken.
                let shown = codes && !isMade && !code.isEmpty ? code : name
                let length = !isMade ? " (\(mark))" : lengths ? " " + NanoPassagePick.clock(reading.seconds) : ""
                // A segment draws no image inside its text, so the sign is a character.
                Group {
                    if count > 0 { Text("\(shown)\(length) ⚠︎ \(count)") }
                    else { Text(shown + length) }
                }
                .accessibilityLabel("\(name), \(isMade ? reading.seconds.timecode : "not made")" + (count > 0 ? ", \(count) to check" : ""))
                .tag(language)
            }
        }
        .buttonSizing(.flexible)
    }
}

/// What Check has to say about the open language: it runs, failed, found
/// something, or has passages it has not read. Nothing when all is fine.
struct NanoCheckRow: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let nano = store.nano
        let language = nano.language
        let open = store.nanoUnchecked(language).count
        let all = nano.reading(language).entries.filter { $0.passage.state != .leftOut && !$0.words.isEmpty }.count
        let warnings = nano.reading(language).warnings(notes: nano.passageNotes, isDub: language != nil).count
        let problem = nano.checkProblems[NanoModel.languageKey(language)]
        let untranslated = nano.translateProblems[NanoModel.languageKey(language)]
        if store.nanoIsChecking(language) || problem != nil || untranslated != nil || warnings > 0 || open > 0 {
        HStack(spacing: Theme.spaceS) {
            if store.nanoIsChecking(language) {
                ProgressView().controlSize(.mini)
                Text(nano.translatingPassages[NanoModel.languageKey(language)]?.isEmpty == false
                     ? "Translating each passage…" : "Checking that each passage makes sense…").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            } else {
                Group {
                    if let untranslated {
                        Label("Could not translate, so it says the transcript's translation: \(untranslated)", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).help(untranslated)
                    } else if let problem {
                        Label("Could not check: \(problem)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).help(problem)
                    } else if warnings > 0 {
                        Label("\(warnings) passage\(warnings == 1 ? "" : "s") to look at", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    } else {
                        Text(open == all ? "Not checked yet" : "\(open) passage\(open == 1 ? "" : "s") changed since the last check")
                            .foregroundStyle(.secondary)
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
}

/// A dub's passages: what is said, what it comes from, and what differs
/// from the original.
struct NanoDubPassages: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let language: String
    /// What the dub says, by passage, for the clips it was read for.
    @State private var spoken: [UUID: [NanoDubWords.Line]] = [:]
    @State private var spokenKey: WordsKey?

    private struct WordsKey: Equatable {
        var language: String
        var clips: [ClosedRange<Double>]
        var ids: [UUID]
        var stamp: UUID
        var edits: DubLineEdits.Stored
        /// A check translates cut lines.
        var checked: Int
    }

    var body: some View {
        let nano = store.nano
        let reading = nano.reading(language)
        let key = WordsKey(language: language, clips: reading.clips.map(\.range), ids: reading.clips.map(\.id), stamp: nano.content.stamp,
                           edits: nano.lineEdits, checked: nano.passageNotes.count)
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            ForEach(Array(reading.entries.enumerated()), id: \.element.id) { index, entry in
                card(entry, number: index + 1, canLeaveOut: reading.clips.count > 1)
            }
        }
        .task(id: key) {
            guard let database = store.database else { return }
            let found = try? await NanoDubWords.read(reading.clips, path: video.path, language: language, rows: nano.content.rows,
                                                     edits: nano.lineEdits, database: database)
            guard !Task.isCancelled else { return }
            spoken = found ?? [:]
            spokenKey = key
        }
    }

    /// The lines of a passage; none while its ends are being read again.
    private func lines(_ passage: NanoLanguagePassage) -> [NanoDubWords.Line] {
        guard let spokenKey, spokenKey.language == language, let index = spokenKey.ids.firstIndex(of: passage.id),
              spokenKey.clips[index] == passage.clip.range else { return [] }
        return spoken[passage.id] ?? []
    }

    private var name: String { DubLanguageChoices.languageName(language) }

    @ViewBuilder
    private func card(_ entry: NanoLanguageReading.Entry, number: Int, canLeaveOut: Bool) -> some View {
        let nano = store.nano
        let passage = entry.passage
        let note = nano.passageNotes[entry.key]
        let warning = NanoLanguageReading.warning(entry, note: note, isDub: true)
        let selected = nano.selectedClipID == entry.id
        let lines = lines(passage)
        let draft = nano.wordsDraft.flatMap { $0.passage == entry.id && $0.language == language ? $0 : nil }
        let code = NanoModel.languageKey(language), running = store.nanoIsChecking(language)
        // Its words are on their way; the check itself leaves them readable.
        let checking = running && nano.translatingPassages[code]?.contains(entry.id) == true
        let judging = running && !checking && nano.checkingPassages[code]?.contains(entry.id) == true
        let shortening = store.nanoIsShortening(entry.id, language: language)
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceS) {
                Text("\(number)").font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(.black)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(RangeReviewPalette.bar(RangeReviewPalette.slot(number - 1, family: .transcript)),
                                in: RoundedRectangle(cornerRadius: 4))
                Text(length(passage)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                if passage.state != .leftOut {
                    if judging {
                        ProgressView().controlSize(.mini).help("Checking that it makes sense by itself").accessibilityLabel("Checking")
                    } else if warning != nil {
                        Label("Look at this", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            .font(.caption).lineLimit(1).fixedSize()
                    } else if note != nil {
                        Image(systemName: "checkmark").foregroundStyle(.green).font(.caption)
                            .help("Checked: it makes sense by itself").accessibilityLabel("Makes sense")
                    }
                }
            }
            if passage.state == .leftOut {
                Text(note?.spoken ?? entry.words).font(.callout).foregroundStyle(.tertiary).lineLimit(2)
            } else {
                if let draft {
                    NanoWordsEditor(draft: draft)
                } else {
                    VStack(alignment: .leading, spacing: Theme.spaceXS) {
                        let words = lines.isEmpty ? note?.spoken : lines.map(\.text).joined(separator: " ")
                        // Not selectable: a click anywhere on the card shows the
                        // original words in the transcript. The original's
                        // stand in until the dub's own are known.
                        Text(words ?? entry.words).font(.callout).foregroundStyle(words == nil ? .secondary : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let meaning = note?.meaning {
                            Text("Means: \(meaning)").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(checking || shortening ? 0.3 : 1)
                    .overlay {
                        if checking || shortening {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel(shortening ? "Rewriting the words" : "Checking this passage")
                        }
                    }
                }
                if let warning {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                        Text(warning).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        // New words help when the words are what is wrong, and not when the user wrote them.
                        if note?.remark != nil, !passage.originalChanged, draft == nil, lines.contains(where: { $0.edit?.isTyped != true }) {
                            Spacer(minLength: 0)
                            Button { store.nanoAskTranslateAgain(passage: entry.id) } label: {
                                Label("Translate Again", systemImage: "sparkles").lineLimit(1).fixedSize()
                            }
                            .controlSize(.small).disabled(running || shortening)
                            .help("Let the AI translate only this passage again, told what is wrong with it. Words you typed stay. It asks first when a line was already paid for.")
                        }
                    }
                }
                if draft == nil, !lines.isEmpty {
                    let used = store.dubWordsUsed(lines, language: language, video: video)
                    if !used.isEmpty {
                        Text("Uses Dub Words: \(used.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    timing(entry, lines: lines, busy: checking || shortening)
                }
            }
            HStack(spacing: Theme.spaceS) {
                if lines.contains(where: { $0.edit.map { !$0.isTranslation } ?? false }) {
                    let typed = lines.contains { $0.edit?.isTyped == true }
                    let both = lines.contains { $0.edit?.shortened == true } && lines.contains { $0.edit?.lengthened == true }
                    Label(typed ? "Edited by you" : both ? "Rewritten to fit"
                            : lines.contains { $0.edit?.lengthened == true } ? "Lengthened to fit" : "Shortened to fit", systemImage: "pencil")
                        .font(.caption).foregroundStyle(Color.accentColor).lineLimit(1).fixedSize()
                        .help("The transcript's translation says: \(lines.map(\.base).joined(separator: " "))")
                }
                if passage.state != .same { Text(state(passage)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail) }
                Spacer(minLength: 0)
                if draft == nil, !lines.isEmpty {
                    button("Edit", "Change what the \(name) version says here") {
                        store.nanoEditWords(entry.id, language: language, lines: lines)
                    }
                    .disabled(checking || shortening)
                }
                actions(passage, lines: lines, canLeaveOut: canLeaveOut)
            }
            .controlSize(.small)
        }
        .padding(Theme.spaceS)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { store.nanoSelect(entry.id) }
        .help(passage.state == .leftOut ? "" : "Click to show the original words in the transcript")
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Show in Transcript") { store.nanoSelect(entry.id) }
        .accessibilityLabel("Passage \(number) in \(name)")
    }

    /// Words that do not fit their time, and what to do about it.
    @ViewBuilder
    private func timing(_ entry: NanoLanguageReading.Entry, lines: [NanoDubWords.Line], busy: Bool) -> some View {
        if let problem = NanoDubWords.problem(lines) {
            let longer = NanoDubWords.tooLong(lines).isEmpty
            HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { store.nanoFitWords(entry.id, language: language, lines: lines, longer: longer) } label: {
                    Label(longer ? "Lengthen to Fit" : "Shorten to Fit", systemImage: "sparkles").lineLimit(1).fixedSize()
                }
                .controlSize(.small).disabled(busy)
                .help(longer ? "Let the AI say the same more fully, as long as the speaker talks. You can edit the result or go back."
                      : "Let the AI say the same in fewer words. You can edit the result or go back.")
            }
        }
        if let problem = store.nano.shortenProblems[NanoModel.shortenKey(entry.id, language: language)], !busy {
            Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func actions(_ passage: NanoLanguagePassage, lines: [NanoDubWords.Line], canLeaveOut: Bool) -> some View {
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
                if lines.contains(where: { $0.translated != nil && $0.edit?.isTranslation != true }) {
                    Button("Use the AI's Translation") { store.nanoForgetWords(lines, passage: passage.id) }
                }
                if lines.contains(where: { $0.edit != nil }) {
                    Button("Use the Transcript's Translation") { store.nanoForgetWords(lines, passage: passage.id, transcript: true) }
                }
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

/// A passage's dub words being edited, a field per line of the transcript,
/// each told at once when it no longer fits its time.
struct NanoWordsEditor: View {
    @Environment(AppStore.self) private var store
    let draft: NanoWordsDraft
    var note = "New words need a new voice and lip sync."
    /// Nil only saves them.
    var save: (() -> Void)?
    @FocusState private var focused: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            ForEach(draft.lines) { line in
                VStack(alignment: .leading, spacing: 2) {
                    TextField("Words", text: Binding(get: { store.nano.wordsDraft?.text(line) ?? line.text },
                                                     set: { store.nano.wordsDraft?.texts[line.id] = $0 }), axis: .vertical)
                        .textFieldStyle(.roundedBorder).font(.callout)
                        .focused($focused, equals: line.id)
                    let text = draft.text(line)
                    if DubTakeCutter.normalized(text).isEmpty {
                        Text("A line needs words. To drop the passage, use Leave Out.").foregroundStyle(.orange)
                    } else if let problem = NanoDubWords.message(line.fit(text)) {
                        Text(problem).foregroundStyle(.orange)
                    } else {
                        Text(NanoDubWords.fitting(text, in: line.seconds, pace: line.pace))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            // In step 4's narrow list the note has a row of its own.
            if save != nil {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Theme.spaceS) {
                if save == nil { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                Spacer(minLength: 0)
                Button("Cancel") { store.nano.wordsDraft = nil }.lineLimit(1).fixedSize()
                Button(draft.problem == nil ? "Save" : "Save Anyway") { if let save { save() } else { store.nanoSaveWords() } }
                    .buttonStyle(.borderedProminent).lineLimit(1).fixedSize()
                    .disabled(!draft.isComplete || draft.changes.isEmpty)
                    .help(draft.problem ?? "Use these words in the dub")
            }
            .controlSize(.small)
        }
        .task {
            // The Edit button that opened this gives up the keyboard first.
            try? await Task.sleep(for: .milliseconds(100))
            if !Task.isCancelled, focused == nil { focused = draft.lines.first?.id }
        }
    }
}

/// Under a dub's passages: Dub Words and Translate Again.
struct NanoDubFooter: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let language: String
    @State private var editingWords = false
    @State private var choosingModel = false

    var body: some View {
        let name = DubLanguageChoices.languageName(language), original = store.nanoLanguageName(nil, video: video)
        HStack(spacing: Theme.spaceS) {
            Text("Changes only \(name). Add or reorder in \(original).")
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .help("What you change here changes only the \(name) version. Passages are added, removed and reordered in the \(original) tab.")
            Spacer(minLength: 0)
            Button("Dub Words…") { if store.nanoSaveWords() { editingWords = true } }
                .lineLimit(1).fixedSize()
                .help("How your sport's terms and names are said in \(name)")
            Menu {
                Button("AI Model…", systemImage: "gearshape") { choosingModel = true }
            } label: {
                Label("Translate Again", systemImage: "sparkles").lineLimit(1)
            } primaryAction: {
                store.nanoAskTranslateAgain()
            }
            .menuStyle(.button).fixedSize()
            .disabled(store.nanoIsChecking(language))
            .background {
                Color.clear.popover(isPresented: $choosingModel, arrowEdge: .bottom) { MiniModelPanel(tasks: [AITask.dubTranslation.rawValue]) }
            }
            .help("Let the AI translate these passages again, with your Dub Words. Words you typed stay. It asks first when a line was already paid for.")
        }
        .controlSize(.small)
        .sheet(isPresented: $editingWords) { DubWordsSheet(video: video) }
        .alert("Translate Again?", isPresented: Binding(get: { store.nano.translateAgain?.language == language },
                                                        set: { if !$0 { store.nano.translateAgain = nil } }), presenting: store.nano.translateAgain) { asked in
            Button("Translate Again") { store.nanoCheckPassages(translateAgain: true, passage: asked.passage) }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
    }
}
