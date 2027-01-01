import SwiftUI

/// Step 4: one language version of the reel. Its tick decides whether
/// Generate makes it, a click shows it, and its title, voice, lip sync and
/// what is already made are all on it.
struct NanoVersionCard: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let target: LanguageTarget
    /// Switched on in this reel, made or not.
    let isPicked: Bool
    let isTicked: Bool
    /// The finished version, when nothing changed since.
    let made: GeneratedVideoRecord?
    let showsTick: Bool
    /// Its rows are open; else one line.
    let isOpen: Bool
    let lipSyncs: Bool
    /// Seconds of lip sync still to pay for; nil until known.
    let owed: Double?
    let voiceReady: Bool
    /// Nil until read, and when the keychain could not be read.
    let hasLipSyncKey: Bool?

    private var name: String { store.nanoLanguageName(target.dubLanguage, video: video) }
    private var isShown: Bool { isPicked && store.nano.language == target.dubLanguage }

    var body: some View {
        let reading = store.nano.reading(target.dubLanguage)
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            let pieces = store.nanoSpeedPieces(target.dubLanguage, video: video)
            header(seconds: pieces.isEmpty ? reading.seconds : ReelSpeed.seconds(pieces))
            if let made, isPicked {
                HStack(spacing: Theme.spaceS) {
                    Label("Already made", systemImage: "checkmark").foregroundStyle(.green).lineLimit(1).truncationMode(.tail)
                        .help("Nothing changed since this version was made. Tick it to make it once more.")
                    Spacer(minLength: 0)
                    Button("Watch") { store.nanoWatchMade(made, video: video) }
                        .controlSize(.small).lineLimit(1).fixedSize()
                        .help("Watch the version already made")
                }
                .font(.callout)
            }
            if isPicked { warnings(reading) }
            if isOpen {
                // The dubs' titles are translated from the original's, so
                // its words stay in reach when only dubs are made.
                NanoVersionTitle(target: target, name: name)
                if target.isDub {
                    row("Voice") {
                        if voiceReady { Image(systemName: "checkmark").foregroundStyle(.green).accessibilityHidden(true) }
                        let state = NanoMakeSummary.voice(ready: voiceReady, engine: store.dubEngine)
                        let voices = store.nanoVoices(target.dubLanguage, video: video)?.voices ?? []
                        ViewThatFits(in: .horizontal) {
                            if voices.isEmpty { Text(state).lineLimit(1).fixedSize() } else { Text(voices.formatted(.list(type: .and))).lineLimit(1).fixedSize() }
                            Text(voices.isEmpty ? String(state.prefix { $0 != "," }) : voices.formatted(.list(type: .and))).lineLimit(1).truncationMode(.tail)
                        }
                        .help(state)
                        Spacer(minLength: 0)
                        Button("Change…") { store.nanoChooseVoices(video) }
                            .controlSize(.small).lineLimit(1).fixedSize()
                            .help("Choose who speaks for each person in the dubs")
                    }
                    delivery
                    lipSync(seconds: reading.seconds)
                    row("Room") {
                        Toggle("Keep room sound", isOn: Binding(get: { store.nanoKeepsRoom(video) }, set: { store.nanoSetRoomSound($0, video: video) }))
                            .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                        Text(store.nanoKeepsRoom(video) ? "Heard under the dub, free" : "Silent behind the dub")
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    .help("Take the voices out of the recording and play the rest under every dub of this reel. The recipe stays as it is.")
                }
                speed(pieces, from: reading.seconds)
            }
        }
        .padding(Theme.spaceM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius)
                .strokeBorder(isShown ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: isShown ? 2 : 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
        .onTapGesture(perform: show)
    }

    private func show() {
        if isPicked { store.nanoOpenLanguage(target.dubLanguage) }
    }

    private func header(seconds: Double) -> some View {
        HStack(spacing: Theme.spaceS) {
            if showsTick {
                Toggle("Make \(name)", isOn: Binding(get: { isTicked }, set: { _ in
                    store.nanoTick(target, video: video, made: made != nil && isPicked)
                }))
                .toggleStyle(.checkbox).labelsHidden()
                .help(isTicked ? "Leave \(name) out" : made != nil && isPicked ? "Make \(name) once more" : "Make this reel in \(name) too")
            }
            Text(name).font(.headline).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(isPicked ? .primary : .secondary)
            Text("\(target.isDub ? "dub" : "original") · \(NanoPassagePick.clock(seconds))")
                .font(.callout).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            if isShown {
                // The only version needs no telling.
                if showsTick { Text("Showing").font(.caption).foregroundStyle(Color.accentColor).lineLimit(1).fixedSize() }
            } else if isPicked {
                Button("Show", action: show)
                    .controlSize(.small).lineLimit(1).fixedSize()
                    .help("See the \(name) version on the left")
            }
        }
        // As tall with a button as without: the cards below stay put.
        .frame(minHeight: 22)
    }

    /// Passages that may not make sense by themselves, with a way to them.
    @ViewBuilder
    private func warnings(_ reading: NanoLanguageReading) -> some View {
        let found = reading.warnings(notes: store.nano.passageNotes, isDub: target.isDub)
        if let first = found.first {
            HStack(spacing: Theme.spaceS) {
                Label("Check passage\(found.count == 1 ? "" : "s") \(found.map { String($0.number) }.formatted(.list(type: .and)))",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).lineLimit(1).truncationMode(.tail)
                    .help(found.map { "Passage \($0.number): \($0.text)" }.joined(separator: "\n") + "\nYou can generate anyway.")
                Spacer(minLength: 0)
                Button("Fix…") { store.nanoFix(target.dubLanguage, number: first.number) }
                    .controlSize(.small).lineLimit(1).fixedSize()
                    .help("Open it in step 3")
            }
        }
    }

    /// How ElevenLabs says it: only its voices take directions.
    @ViewBuilder
    private var delivery: some View {
        if store.dubEngine == .elevenLabs {
            let said = store.nanoDelivery(video)
            row("Delivery") {
                if store.dubTakesDelivery {
                    Menu(said.context ? said.expressive ? "Both" : "Conversation" : said.expressive ? "Expressive" : "Plain") {
                        Toggle("Match the Conversation", isOn: Binding(get: { said.context }, set: { store.nanoSetDelivery(context: $0, video: video) }))
                        Toggle("Expressive Voices", isOn: Binding(get: { said.expressive }, set: { store.nanoSetDelivery(expressive: $0, video: video) }))
                    }
                    .controlSize(.small).lineLimit(1).fixedSize()
                    .help("Match the Conversation: each line is said knowing the lines around it. Expressive Voices: the AI adds a laugh, a sigh or a tone where the words call for it. For every dub of this reel; the voices are made again, and those you have are kept.")
                    Spacer(minLength: 0)
                } else {
                    Text("Plain, more with Eleven v4").foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        .help("Matching the conversation and expressive voices need the Eleven v4 model, in Settings › AI › ElevenLabs.")
                }
            }
        }
    }

    /// One speed for the reel, and how long it leaves this version.
    private func speed(_ pieces: [ReelSpeed.Piece], from seconds: Double) -> some View {
        row("Speed") {
            let chosen = store.nanoSpeed(video)
            ReelSpeedPicker(speed: Binding(get: { chosen }, set: { store.nanoSetSpeed($0, video: video) }))
                .controlSize(.small)
            let slower = chosen.map { speed in
                (target.dubLanguage.flatMap { store.nanoShownVoices($0, video: video) }?.heard ?? [])
                    .count { ReelSpeed.allowed($0, speed: speed) < speed - 0.02 }
            } ?? 0
            Group {
                if slower > 0 {
                    Text("\(slower) line\(slower == 1 ? " is" : "s are") fast already")
                        .help("Said fast to fit already, so \(slower == 1 ? "it is" : "they are") sped up less, or not at all.")
                } else if !pieces.isEmpty {
                    Text("Was \(NanoPassagePick.clock(seconds))")
                }
            }
            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
        .help("Plays every version of this reel a little faster, at the same pitch. The recipe stays as it is.")
    }

    private func row(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: Theme.spaceS) {
            Text(label).foregroundStyle(.secondary).lineLimit(1).fixedSize().frame(width: 54, alignment: .leading)
            content()
        }
        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
        .font(.callout)
    }

    @ViewBuilder
    private func lipSync(seconds: Double) -> some View {
        if let language = target.dubLanguage {
            let model = LipSync.model(store.settings.ai.lipSync?.model)
            let due = owed ?? seconds
            let missing = lipSyncs && hasLipSyncKey == false && due >= 0.05
            row("Lip sync") {
                Toggle("Lip sync", isOn: Binding(get: { lipSyncs }, set: { store.nanoSetLipSync($0, language: language, video: video) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .accessibilityLabel("Lip sync \(name)")
                    .help("Match the mouths to the \(name) voice, in this reel only. The recipe stays as it is.")
                if missing {
                    Label("No key", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .lineLimit(1).truncationMode(.tail)
                        .help("This Mac has no Sync Labs key. The dub will be made without lip sync, except for clips your team already synced.")
                } else if !lipSyncs {
                    Text("Off").foregroundStyle(.secondary).help("Mouths follow the original speech.")
                } else if due < 0.05 {
                    Text("Ready, no new cost").lineLimit(1).truncationMode(.tail)
                        .help(NanoLipSync.caption(owed: due, total: seconds))
                } else {
                    let price = LipSync.estimateLabel(seconds: due, model: model)
                    Text(price.prefix(1).uppercased() + price.dropFirst()).lineLimit(1).truncationMode(.tail)
                        .help("\(model.label). " + (owed.map { NanoLipSync.caption(owed: $0, total: seconds) } ?? NanoLipSync.caption(reelSeconds: seconds, dubs: 1)))
                }
                if lipSyncs {
                    Spacer(minLength: 0)
                    LipSyncSettingsButton(title: missing ? "Add Key…" : "Settings…")
                        .controlSize(.small).lineLimit(1).fixedSize()
                        .help("The Sync Labs key and model, in Settings › AI › Lip Sync")
                }
            }
        }
    }
}

/// The title words one version shows: the original's, which the AI can
/// write, or a dub's translation of them, used as it stands here.
struct NanoVersionTitle: View {
    @Environment(AppStore.self) private var store
    let target: LanguageTarget
    let name: String

    private var overlayKey: OverlayWords.Key? { store.nanoOverlayKey(videoID: store.nano.videoID) }

    var body: some View {
        let nano = store.nano
        let design = overlayKey?.design ?? []
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            // An overlay with no words to fill (a static design) shows no
            // typed title; only the headline card would.
            if design.isEmpty, !nano.settings.bool("includeHeadline") {
                if !target.isDub {
                    Text("This recipe shows no title.").font(.callout).foregroundStyle(.secondary)
                }
            } else if let language = target.dubLanguage {
                translation(language, count: design.count)
            } else {
                original(design)
            }
        }
    }

    private func heading(_ count: Int, @ViewBuilder _ action: () -> some View) -> some View {
        HStack(spacing: Theme.spaceS) {
            Text(count > 1 ? "Titles" : "Title").font(.callout).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            action()
        }
    }

    // MARK: The original's

    @ViewBuilder
    private func original(_ design: [String]) -> some View {
        let nano = store.nano
        heading(design.count) { writeButton(slot: design.count > 1 ? nil : 0, label: design.count > 1 ? "Write All" : "Write") }
        if design.isEmpty {
            field("No title", slot: 0, text: nano.settings.headline ?? "") { nano.settings.setHeadline($0, overlayDesign: []) }
        } else {
            ForEach(design.indices, id: \.self) { index in
                let words = nano.settings.overlayWords
                HStack(spacing: Theme.spaceXS) {
                    field(design[index], slot: index, text: words.indices.contains(index) ? words[index] : "") { text in
                        var next = nano.settings.overlayWords
                        while next.count < design.count { next.append(design[next.count]) }
                        next[index] = text
                        nano.settings.set(OverlayTextFill.textsKey, .string(WizardExpressExtras.joinedTexts(next)))
                    }
                    if design.count > 1 { writeButton(slot: index, label: nil) }
                }
            }
        }
        if let problem = nano.titleProblem {
            Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field(_ placeholder: String, slot: Int, text: String, set: @escaping (String) -> Void) -> some View {
        TextField(placeholder, text: Binding(get: { text }, set: { value in
            set(value)
            store.nanoSettingsChanged()
            // A plain title is saved with the reel.
            if overlayKey == nil { store.nanoSaveDraft() }
            // The words are this video's: remembered for it, so the
            // next video does not take them and this one gets them back.
            if let key = overlayKey { OverlayWords.remember(store.nano.settings.overlayWords, for: key) }
        }))
        .textFieldStyle(.roundedBorder)
        .font(slot == 0 ? .body.weight(.semibold) : .body)
        .accessibilityLabel(slot == 0 ? "Title in \(name)" : "Title \(slot + 1) in \(name)")
    }

    @ViewBuilder
    private func writeButton(slot: Int?, label: String?) -> some View {
        let nano = store.nano
        // The recipe's own fill writing these words now (not a Write here).
        let filling = nano.writingTitle.isEmpty && (overlayKey.map { store.overlayWords.running.contains($0) } ?? false)
        if nano.writingTitle.contains(slot ?? -1) {
            ProgressView().controlSize(.small).frame(width: 34)
                .accessibilityLabel("Writing with AI")
        } else {
            NanoAIDirectionMenu(
                title: label, current: nano.titleDirection,
                promptExample: "e.g. a question, under 6 words, name the fighter",
                help: filling ? "The recipe's words are being written now; this waits for them."
                    : nano.draft.clips.isEmpty ? "Add passages first: the AI writes from what they say"
                    : (slot == nil ? "Let the AI write every title from the reel's passages, replacing these."
                       : "Let the AI write this title from the reel's passages, replacing it.")
                      + " The menu sets the mood, or Prompt… says what you want.",
                showsMood: false,
                run: { store.nanoWriteTitle(slot: slot, direction: $0) })
            .controlSize(.small)
            .disabled(!nano.writingTitle.isEmpty || filling || nano.draft.clips.isEmpty)
        }
    }

    // MARK: A dub's

    /// Translated when the AI writes the title, for the user to correct.
    @ViewBuilder
    private func translation(_ language: String, count: Int) -> some View {
        let nano = store.nano
        let originals = store.nanoTitleOriginals
        let shown = originals.indices.filter { !originals[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if shown.isEmpty {
            heading(1) { Text("None").font(.callout).foregroundStyle(.secondary) }
        } else if !store.nanoTranslatesTitle {
            heading(1) {
                Text("As in the original").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    .help("The recipe keeps the original's words in dubs.")
            }
        } else {
            let missing = shown.contains { store.nanoTitleTranslation(originals[$0], language: language) == nil }
            heading(count) {
                if nano.translatingTitle.contains(language) {
                    ProgressView().controlSize(.small).accessibilityLabel("Translating into \(name)")
                } else {
                    Button(missing ? "Translate" : "Translate Again", systemImage: missing ? "character.bubble" : "arrow.clockwise") {
                        store.nanoTranslateTitle(languages: [language], force: !missing)
                    }
                    .controlSize(.small).lineLimit(1).fixedSize()
                    .help(missing ? "Translate the original's title into \(name)" : "Translate the original's title again, replacing these words")
                }
            }
            ForEach(shown, id: \.self) { index in
                let original = originals[index]
                TextField(missing ? "Not translated yet" : original, text: Binding(
                    get: { store.nanoTitleTranslation(original, language: language) ?? "" },
                    set: { store.nanoSetTitleTranslation($0, original: original, language: language) }))
                .textFieldStyle(.roundedBorder)
                .font(index == 0 ? .body.weight(.semibold) : .body)
                .accessibilityLabel(count > 1 ? "Title \(index + 1) in \(name)" : "Title in \(name)")
                .help("The \(name) version shows these words as they are here.")
            }
        }
    }
}
