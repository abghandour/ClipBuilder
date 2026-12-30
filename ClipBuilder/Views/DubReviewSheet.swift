import AVKit
import SwiftUI

/// Review a prepared dub: one voice per speaker, then each line's speaker and
/// text. Edited lines are re-prepared by an `AppJobs` job (status-bar row and
/// Stop) while this sheet stays open and adopts the result in place.
struct DubReviewSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var jobID: UUID
    @State private var review: DubReview
    @State private var lines: [DubLine]
    @State private var settings: DubSettings
    @State private var voices: [DubSynthesizer.Voice] = []
    /// ElevenLabs voice id to its recent use on the account; orders the pickers and counts uses.
    @State private var voiceUsage: [String: ElevenLabsVoiceUse] = [:]
    /// The voices of earlier dubs, for the pickers' Suggested section.
    @State private var voiceHistory: [DubVoiceUse] = []
    /// Clones whose name tells nothing sure, and who they sound like.
    @State private var cloneOwners: [String: String] = [:]
    /// Speakers with nothing else to suggest, and who they sound like.
    @State private var lookalikes: [String: [VoiceLookalike]] = [:]
    @State private var playback = DubReviewPlayback()
    @State private var continuing = false
    @State private var subscription: ElevenLabsSubscription?
    @State private var creditEstimate: ElevenLabsDubUsage.Estimate?
    @State private var voiceListRevision = 0
    @State private var observedClones: [String: String] = [:]
    /// Clones given here to a speaker who keeps the voice they have.
    @State private var leftAlone: [String: String] = [:]
    /// The two above for the languages not on screen, so going back to one
    /// does not adopt its clones again over the voices chosen there.
    @State private var cloneStates: [String: CloneState] = [:]
    /// The Update lines job this sheet is following, if any.
    @State private var updateJobID: UUID?
    /// Play hears the phrase alone unless the source video is on.
    @AppStorage("dubReview.showVideo") private var showVideo = false
    /// The edits of the languages not on screen, by language code.
    @State private var drafts: [String: Draft] = [:]
    /// The fixed overlay's words per dub language, as edited here.
    @State private var overlayTexts: [String: [String]]

    private struct Draft: Equatable {
        var lines: [DubLine]
        var settings: DubSettings
    }

    private struct CloneState {
        var observed: [String: String]
        var leftAlone: [String: String]
    }

    init(jobID: UUID, review: DubReview) {
        _jobID = State(initialValue: jobID)
        _review = State(initialValue: review)
        _lines = State(initialValue: review.prepared.lines)
        _settings = State(initialValue: review.prepared.settings)
        _overlayTexts = State(initialValue: review.overlay?.byLanguage ?? [:])
    }

    /// Languages other than the one on screen with edits not yet updated.
    private var otherLanguagesWithEdits: [String] {
        review.languageCodes.filter { code in
            guard code != review.language, let draft = drafts[code], let original = review.preparedFor(code) else { return false }
            return draft.lines != original.lines || draft.settings.voices != original.settings.voices
        }
    }

    private var hasEdits: Bool { lines != review.prepared.lines || settings.voices != review.prepared.settings.voices }
    private var editedCount: Int {
        let original = Dictionary(uniqueKeysWithValues: review.prepared.lines.map { ($0.id, $0) })
        return lines.filter { line in
            guard let old = original[line.id] else { return true }
            return old != line || settings.voices[line.speakerKey] != old.voice
        }.count
    }
    /// Languages whose overlay words were emptied in a slot the original
    /// fills; a slot the design leaves blank is never asked for.
    private var languagesMissingOverlayText: [String] {
        guard let overlay = review.overlay else { return [] }
        return DubOverlayTranslation.languagesMissingText(originals: overlay.originals, byLanguage: overlayTexts,
                                                          order: review.languageCodes)
    }
    private var hasEmptyOverlayText: Bool { !languagesMissingOverlayText.isEmpty }
    private var hasEmptyLine: Bool {
        lines.contains { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    private var applyTitle: String {
        if case .render = review.target { return review.isMultiLanguage ? "Apply all and render" : "Apply and render" }
        if case .beforeRender = review.target { return "Save for Generate" }
        return "Apply"
    }
    private var isElevenLabs: Bool { review.prepared.settings.engine == .elevenLabs }
    private var updateJob: AppJob? {
        updateJobID.flatMap { id in store.jobs.items.first { $0.id == id } }
    }
    private var isUpdating: Bool { updateJob?.status == .running }

    /// Speakers in order of first appearance, then the rest of the roster.
    private var speakerKeys: [String] {
        var keys: [String] = []
        for key in lines.map(\.speakerKey) + review.prepared.speakerChoices + ["unknown"] where !keys.contains(key) {
            keys.append(key)
        }
        return keys
    }
    private func name(_ key: String) -> String {
        review.prepared.speakerNames[key] ?? DubPlanning.speakerLabel(key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceL) {
            header
            overlaySection
            voicesSection.disabled(isUpdating)
            linesSection
            footer
        }
        .padding(Theme.spaceL).frame(minWidth: 680, idealWidth: 780, minHeight: 460, idealHeight: 650)
        .modalCloseButton(action: cancel)
        .task(id: VoiceListKey(language: review.language, revision: voiceListRevision)) {
            let installed = await DubLanguageChoices.voices(engine: review.prepared.settings.engine,
                                                           language: review.prepared.settings.language)
            guard !Task.isCancelled, review.profileGeneration == store.profileGeneration else { return }
            voices = installed.filter { DubLanguageChoices.matches($0.language, requested: review.prepared.settings.language) }
            adoptClones()
            guard isElevenLabs else { return }
            let used = await ElevenLabsVoiceCache.shared.usage()
            guard !Task.isCancelled, review.profileGeneration == store.profileGeneration else { return }
            voiceUsage = used
        }
        .task(id: SuggestionKey(speakers: Set(lines.map(\.speakerKey)), voices: voices.map(\.identifier))) { await findSuggestions() }
        .onReceive(NotificationCenter.default.publisher(for: ElevenLabsVoices.settingsChanged)) { _ in
            voiceListRevision += 1
        }
        // A teammate's clone arrives through Team Sync without a local
        // notification; refetch so a clone on this account shows up.
        .onChange(of: store.editingDefaults.clonedVoices) { _, clones in
            guard isElevenLabs else { return }
            let known = Set(voices.map(\.identifier))
            if (clones ?? [:]).values.allSatisfy({ known.contains(ElevenLabsVoices.identifierPrefix + $0) }) {
                adoptClones()
                return
            }
            Task {
                await ElevenLabsVoiceCache.shared.invalidate()
                voiceListRevision += 1
            }
        }
        .task(id: estimateKey) {
            guard isElevenLabs else { return }
            creditEstimate = nil
            do {
                let estimate = try await ElevenLabsDubUsage.estimate(lines: lines, cachedLines: review.prepared.lines,
                    voices: settings.voices, database: store.database)
                try Task.checkCancellation()
                creditEstimate = estimate
            } catch {
                if !Task.isCancelled { creditEstimate = nil }
            }
        }
        .onChange(of: updateJob?.status) { _, status in followUpdate(status) }
        .task { await loadSubscription() }
        .onDisappear {
            playback.stop()
            if !continuing {
                if let updateJobID { store.jobs.cancel(updateJobID) }
                store.cancelDubReview(review)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(alignment: .firstTextBaseline) {
                Text(review.isMultiLanguage ? "Review dubs"
                     : "Review \(DubLanguageChoices.name(review.prepared.settings.language)) dub").font(.headline)
                    .lineLimit(1).fixedSize()
                if review.isMultiLanguage { languageSwitcher }
                Spacer()
                Text(lines.count == 1 ? "1 line" : "\(lines.count) lines")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(isElevenLabs
                ? "Choose a voice for each speaker and fix any line. Updating changed lines uses credits."
                : "Choose a voice for each speaker and fix any line. Changed lines are re-voiced before you apply.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One segment per language; each keeps its own edits while another is shown.
    private var languageSwitcher: some View {
        Picker("Language", selection: Binding(get: { review.language }, set: { switchLanguage(to: $0) })) {
            ForEach(review.languageCodes, id: \.self) { code in
                Text(DubLanguageChoices.languageName(code) + (otherLanguagesWithEdits.contains(code) ? " •" : ""))
                    .lineLimit(1).fixedSize().tag(code)
            }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .disabled(isUpdating)
        .help(isUpdating ? "Wait for the lines being updated" : "Each language keeps its own voices and edits")
    }

    private func switchLanguage(to code: String) {
        guard code != review.language, !isUpdating else { return }
        playback.stop()
        let previousLanguage = review.language
        drafts[previousLanguage] = Draft(lines: lines, settings: settings)
        review = review.showing(code)
        let draft = drafts.removeValue(forKey: code)
        lines = draft?.lines ?? review.prepared.lines
        settings = draft?.settings ?? review.prepared.settings
        voices = []
        cloneStates[previousLanguage] = CloneState(observed: observedClones, leftAlone: leftAlone)
        let clones = cloneStates.removeValue(forKey: code)
        observedClones = clones?.observed ?? [:]
        leftAlone = clones?.leftAlone ?? [:]
        creditEstimate = nil
    }

    // MARK: Overlay text

    /// The fixed overlay's words in the language on screen, editable.
    @ViewBuilder private var overlaySection: some View {
        // The language is captured: a field committing on focus loss after a
        // language switch must write to the language it was showing.
        let language = review.language
        if let overlay = review.overlay, let texts = overlayTexts[language],
           case let slots = DubOverlayTranslation.shownSlots(originals: overlay.originals).filter(texts.indices.contains),
           !slots.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                SectionLabel("Overlay text")
                ForEach(slots, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                        Text(overlay.originals[safe: index] ?? "").font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail).frame(width: 200, alignment: .leading)
                        TextField("Overlay text \(index + 1)", text: Binding(get: {
                            overlayTexts[language]?[safe: index] ?? ""
                        }, set: { value in
                            guard overlayTexts[language]?.indices.contains(index) == true else { return }
                            overlayTexts[language]?[index] = value
                        }))
                        .textFieldStyle(.roundedBorder)
                        .id("\(language)-\(index)")
                    }
                }
            }
        }
    }

    // MARK: Voices

    /// One voice per speaker who has a line.
    private var voicesSection: some View {
        let speaking = speakerKeys.filter { key in lines.contains { $0.speakerKey == key } }
        // A grid keeps the columns aligned; the voice menu is the one column
        // that shrinks (and truncates), so a long voice name never widens the
        // sheet past its edges.
        return VStack(alignment: .leading, spacing: Theme.spaceS) {
            SectionLabel("Voices")
            Grid(alignment: .leading, horizontalSpacing: Theme.spaceM, verticalSpacing: Theme.spaceS) {
                ForEach(speaking, id: \.self) { key in
                    let count = lines.filter { $0.speakerKey == key }.count
                    GridRow {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(name(key)).lineLimit(1).truncationMode(.tail)
                            Text(count == 1 ? "1 line" : "\(count) lines")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(minWidth: 120, maxWidth: 180, alignment: .leading)
                        voicePicker(key)
                        if isElevenLabs, store.people.contains(where: { $0.key == key }) {
                            VoiceCloneControls(store: store, personKey: key, name: name(key),
                                               preferredVideoID: sourceVideo(key), hasVoice: hasClone(key)).fixedSize()
                        } else {
                            Color.clear.frame(width: 0, height: 0)
                        }
                    }
                }
            }
        }
    }

    /// The video this speaker says most of their lines in.
    private func sourceVideo(_ key: String) -> Int64? {
        let videos = lines.filter { $0.speakerKey == key }.compactMap { $0.takeSource?.videoID }
        return Dictionary(grouping: videos, by: \.self).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
    }

    /// One of the account's clones is surely this speaker's.
    private func hasClone(_ key: String) -> Bool {
        VoicePickerRules.sections(voices: voices, clones: store.editingDefaults.clonedVoices ?? [:], people: store.voicePeople,
                                  owners: store.editingDefaults.voiceOwners ?? [:]).cloned
            .contains { $0.personKey == key && !$0.personIsGuess }
    }

    private func voicePicker(_ key: String) -> some View {
        let current = voiceBinding(key)
        let base = VoicePickerRules.sections(
            voices: voicesFor(key), clones: isElevenLabs ? store.editingDefaults.clonedVoices ?? [:] : [:],
            people: store.people.map { ($0.key, $0.displayName) }, owners: store.editingDefaults.voiceOwners ?? [:],
            heard: cloneOwners, usage: voiceUsage)
        let sections = isElevenLabs ? base.suggesting(suggestions(key, in: base.all)) : base
        return VoicePickerButton(
            title: "Voice for \(name(key))", sections: sections, selection: current.wrappedValue,
            placeholder: unavailableVoiceLabel(current.wrappedValue, speaker: key),
            noClonesHint: isElevenLabs ? "No cloned voices yet. Clone voice… on a speaker's row makes one from their own speech." : nil,
            preview: VoicePreview(
                samplePhrase: VoicePreview.standardPhrase(brand: store.activeProfile.brandName),
                phraseKey: VoicePreview.phraseKey(profileName: store.activeProfile.profileName),
                note: isElevenLabs ? "A phrase a voice has not said yet uses ElevenLabs credits." : nil,
                synthesize: { voice, phrase in
                    // The model the dub itself uses, so a voice is judged as it will sound.
                    try await DubSynthesizer.shared.synthesize(text: phrase, voice: voice, rate: 1)
                }),
            people: isElevenLabs ? store.assignablePeople : [], assign: { voice, person in
                // Another speaker keeps the voice chosen for them in this review.
                if let person, person != key, let id = ElevenLabsVoices.voiceID(voice) { leftAlone[person] = id }
                store.assignVoice(voice, to: person)
                // Said to be this speaker's: it speaks their lines too.
                if person == key { current.wrappedValue = voice }
            },
            select: { current.wrappedValue = $0 }
        ) { personKey, size in
            if let person = store.people.first(where: { $0.key == personKey }) {
                PersonFaceAvatar(person: person, size: size).environment(store)
            }
        }
        .frame(minWidth: 160, maxWidth: 300, alignment: .leading)
    }

    private struct VoiceListKey: Equatable {
        var language: String
        var revision: Int
    }

    private struct SuggestionKey: Equatable {
        var speakers: Set<String>
        var voices: [String]
    }

    private var suggestionContext: VoiceSuggestions.Context {
        VoiceSuggestions.Context(
            people: store.people.map { ($0.key, $0.displayName) }, clones: store.editingDefaults.clonedVoices ?? [:],
            accepted: store.editingDefaults.dubVoices ?? [:], history: voiceHistory,
            filenames: Dictionary(store.videos.map { ($0.id, $0.filename) }, uniquingKeysWith: { first, _ in first }),
            currentVideoIDs: Set(lines.compactMap { $0.takeSource?.videoID }))
    }

    private func suggestions(_ key: String, in choices: [VoiceChoice]) -> [VoiceSuggestions.Suggestion] {
        VoiceSuggestions.suggest(for: key, choices: choices, context: suggestionContext, lookalikes: lookalikes[key] ?? [])
    }

    /// Loads past dubs, then listens for a match for speakers they say nothing about.
    private func findSuggestions() async {
        guard isElevenLabs, !voices.isEmpty, let database = store.database else { return }
        do {
            voiceHistory = try await database.fetchDubVoiceHistory()
            let clones = store.editingDefaults.clonedVoices ?? [:], people = store.people.map { ($0.key, $0.displayName) }
            let owners = store.editingDefaults.voiceOwners ?? [:]
            var speakers: [String: [VoiceLookalikes.Span]] = [:]
            for key in Set(lines.map(\.speakerKey)) {
                let choices = VoicePickerRules.sections(voices: voicesFor(key), clones: clones, people: people, owners: owners).all
                guard VoiceSuggestions.suggest(for: key, choices: choices, context: suggestionContext).isEmpty else { continue }
                speakers[key] = lines.filter { $0.speakerKey == key }.compactMap { line in
                    line.takeSource.map { VoiceLookalikes.Span(videoID: $0.videoID, start: $0.rowStart, end: $0.rowEnd) }
                }
            }
            let found = try await VoiceLookalikes.find(speakers: speakers, context: suggestionContext, database: database)
            try Task.checkCancellation()
            lookalikes = found
            let account = try await ElevenLabsVoiceCache.shared.voices()
            // Clones the profile remembers or that carry a person's full name need no listening.
            let known = VoicePickerRules.sections(voices: voices, clones: clones, people: people, owners: owners).cloned
                .filter { $0.personKey != nil && !$0.personIsGuess }.map(\.id)
            let heard = try await VoiceLookalikes.cloneOwners(voices: account, skipping: Set(known), database: database)
            try Task.checkCancellation()
            cloneOwners = heard
        } catch {
            guard !Task.isCancelled else { return }
            ErrorLog.record("Voice suggestions", error.localizedDescription)
        }
    }

    /// A remembered voice this Mac cannot use, usually a teammate's clone made
    /// with another ElevenLabs account. Never show the raw identifier.
    private func unavailableVoiceLabel(_ identifier: String, speaker key: String) -> String {
        if let clone = store.editingDefaults.clonedVoices?[key],
           identifier == ElevenLabsVoices.identifierPrefix + clone {
            return "\(name(key)) (cloned, other account)"
        }
        return voices.isEmpty ? "Loading voices…" : "Voice not available"
    }

    private func adoptClones() {
        // A running update replaces `settings` with its snapshot when it ends;
        // adopt after that (followUpdate calls back) so a clone is not lost.
        guard isElevenLabs, !isUpdating else { return }
        let clones = store.editingDefaults.clonedVoices ?? [:]
        for key in speakerKeys {
            if let id = clones[key], observedClones[key] != id {
                // Only a clone this account can speak with; a teammate's
                // clone on another account leaves the current voice alone.
                let identifier = ElevenLabsVoices.identifierPrefix + id
                guard voices.contains(where: { $0.identifier == identifier }) else { continue }
                if leftAlone.removeValue(forKey: key) != id { settings.voices[key] = identifier }
            } else if let removed = observedClones[key], clones[key] == nil,
                      settings.voices[key] == ElevenLabsVoices.identifierPrefix + removed {
                settings.voices[key] = (voicesFor(key).first { !$0.isCloned } ?? voicesFor(key).first)?.identifier ?? ""
            }
            observedClones[key] = clones[key]
        }
    }

    /// Only voices of the speaker's gender, when known and installed. Clones
    /// always show: ElevenLabs often does not say what gender one is.
    private func voicesFor(_ key: String) -> [DubSynthesizer.Voice] {
        let gender = review.prepared.speakerGenders[key] ?? .unknown
        let matching = voices.filter { gender == .unknown || $0.gender == gender || $0.isCloned }
        return matching.isEmpty ? voices : matching
    }

    private func voiceBinding(_ key: String) -> Binding<String> {
        Binding(get: { settings.voices[key] ?? lines.first { $0.speakerKey == key }?.voice ?? "" },
                set: { settings.voices[key] = $0 })
    }

    // MARK: Lines

    private var linesSection: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            HStack(spacing: Theme.spaceS) {
                SectionLabel("Lines")
                Spacer()
                Toggle("Play over source video", isOn: $showVideo)
                    .toggleStyle(.checkbox).font(.caption).lineLimit(1).fixedSize()
                    .onChange(of: showVideo) { _, _ in playback.stop() }
            }
            if let added = review.prepared.addedSeconds {
                Label("This version keeps whole sentences: \(DubClipExtension.difference(added)).", systemImage: "timer")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            let cuts = lines.count { $0.cut?.isCut == true && $0.cut?.midSentence == true }
            if cuts > 0 {
                Label("\(cuts) \(cuts == 1 ? "sentence is" : "sentences are") cut by the clip. "
                    + "To hear all of \(cuts == 1 ? "it" : "them"), cancel, make the clip longer and dub again.",
                      systemImage: "scissors")
                    .font(.caption).foregroundStyle(.orange).lineLimit(2)
            }
            if showVideo, let player = playback.player {
                VideoPlayer(player: player).frame(height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.spaceXS + 2))
            }
            if let error = playback.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
            }
            let freezes = DubFreezes.intervals(in: review.prepared.document)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.spaceM) {
                        ForEach($lines) { $line in
                            DubReviewLineRow(line: $line, original: review.prepared.lines.first { $0.id == line.id } ?? line,
                                freezes: freezes, speakers: speakerKeys.map { ($0, name($0)) },
                                isPlaying: playback.lineID == line.id,
                                play: { play(line) }, stop: { playback.stop() },
                                // Return must not spend credits.
                                update: { if !isElevenLabs { update() } })
                                .id(line.id)
                            Divider()
                        }
                    }
                    .padding(.trailing, Theme.spaceS)
                }
                .onAppear {
                    if let lineID = review.initialLineID { reader.scrollTo(lineID, anchor: .center) }
                }
            }
            .disabled(isUpdating)
        }
    }

    private func play(_ line: DubLine) {
        Task { await playback.play(line, prepared: review.prepared, withVideo: showVideo) }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Theme.spaceS) {
            footerStatus
            Spacer(minLength: Theme.spaceM)
            Button("Cancel") { cancel() }.keyboardShortcut(.cancelAction)
            if isUpdating {
                Button("Stop") { if let updateJobID { store.jobs.cancel(updateJobID) } }
                    .lineLimit(1).fixedSize()
            } else if hasEdits {
                Button("Revert") { revert() }
                    .lineLimit(1).fixedSize()
                    .help("Discard your changes to voices and lines")
                Button(editedCount == 1 ? "Update 1 line" : "Update \(editedCount) lines", action: update)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(isElevenLabs ? KeyboardShortcut(.return, modifiers: .command) : .defaultAction)
                    .help(isElevenLabs ? "Re-voice the changed lines with ElevenLabs credits (⌘Return)" : "Re-voice the changed lines")
                    .disabled(hasEmptyLine)
                    .lineLimit(1).fixedSize()
            } else {
                Button(applyTitle) { apply() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .lineLimit(1).fixedSize()
                    .disabled(!otherLanguagesWithEdits.isEmpty || hasEmptyOverlayText)
            }
        }
    }

    /// Progress while updating, otherwise what applying needs and what it costs.
    @ViewBuilder private var footerStatus: some View {
        if isUpdating, let job = updateJob {
            HStack(spacing: Theme.spaceS) {
                ProgressView(value: job.progress).frame(width: 120)
                Text(job.statusLine.isEmpty ? "Updating lines…" : job.statusLine)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
        } else if hasEmptyLine {
            Label("Every line needs text.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange).lineLimit(1)
        } else if let language = languagesMissingOverlayText.first {
            Label(review.isMultiLanguage ? "The \(DubLanguageChoices.languageName(language)) overlay text needs words."
                                         : "The overlay text needs words.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange).lineLimit(1).truncationMode(.tail)
        } else if !hasEdits, let other = otherLanguagesWithEdits.first {
            Label("\(DubLanguageChoices.languageName(other)) has changes: update or revert them first.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange).lineLimit(1).truncationMode(.tail)
        } else if isElevenLabs {
            creditsCaption
        } else if hasEdits {
            Text("Update the changed lines to hear them, then apply.")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
    }

    private var estimateKey: String {
        DubTake.digest(lines.flatMap { [$0.id.uuidString, $0.text, settings.voices[$0.speakerKey] ?? $0.voice,
                                        $0.audio ?? "", String($0.draft == true)] } + [String(voiceListRevision)])
    }

    private var creditsCaption: some View {
        let characters = creditEstimate?.credits ?? ElevenLabsDubUsage.pendingCharacters(lines: lines, cachedLines: review.prepared.lines,
                                                              voices: settings.voices)
        let left = subscription.map { ($0.characterLimit - $0.characterCount).formatted() }
        let action = hasEdits ? "Update" : "Apply"
        let text: String = switch (characters > 0, left) {
        case (true, let left?): "\(action) uses ≈ \(characters.formatted()) credits · \(left) left"
        case (true, nil): "\(action) uses ≈ \(characters.formatted()) credits"
        case (false, let left?): "\(left) credits left this month"
        case (false, nil): ""
        }
        return Text(text).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.tail)
    }

    private func loadSubscription() async {
        guard isElevenLabs else { return }
        subscription = await ElevenLabsSubscriptionCache.shared.lastSuccessful()
        do {
            let refreshed = try await ElevenLabsSubscriptionCache.shared.refresh()
            try Task.checkCancellation()
            subscription = refreshed
        } catch {
            subscription = nil
        }
    }

    // MARK: Actions

    private func update() {
        guard hasEdits, !hasEmptyLine, !isUpdating else { return }
        playback.stop()
        updateJobID = store.updateDubReview(review, jobID: jobID, lines: lines, settings: settings)
    }

    /// Adopt a finished update in place: the job's result becomes this
    /// sheet's review, so the sheet never closes and reopens.
    private func followUpdate(_ status: AppJob.Status?) {
        guard let id = updateJobID else { return }
        switch status {
        case .running: return
        case .done:
            if case .dub(let updated) = updateJob?.result {
                store.jobs.adoptReviewInPlace(id)
                review = updated
                lines = updated.prepared.lines
                settings = updated.prepared.settings
                jobID = id
            }
            updateJobID = nil
        case .failed, .cancelled, nil:
            // AppJobs reports the failure; keep the edits so the user can retry.
            updateJobID = nil
        }
        adoptClones()
    }

    private func revert() {
        playback.stop()
        lines = review.prepared.lines
        settings = review.prepared.settings
    }

    private func apply() {
        guard otherLanguagesWithEdits.isEmpty, !hasEmptyOverlayText else { return }
        var applied = review
        if var overlay = applied.overlay {
            overlay.byLanguage = overlayTexts.filter { overlay.byLanguage[$0.key] != nil }
            applied.overlay = overlay
        }
        guard store.applyDubReview(applied, jobID: jobID) else { return }
        continuing = true
        playback.stop()
        dismiss()
    }

    private func cancel() {
        if let updateJobID { store.jobs.cancel(updateJobID) }
        store.cancelDubReview(review)
        dismiss()
    }
}
