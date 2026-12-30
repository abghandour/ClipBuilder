import SwiftUI

/// "Voices for the Spanish dub" (docs/Nano-Steps-Plan.md, point 3; mockup
/// 02b-voices): one row per person who speaks in the video, with the voice
/// their dubs use. A choice is saved on the person (the profile's
/// `dubVoices`), so the sheet does not come back for them. Continue stays
/// off until everyone has a voice offered in the run's languages.
struct DubVoicesSheet: View {
    @Environment(AppStore.self) private var store
    let prompt: DubVoicesPrompt
    /// The last read: the engine's voices in each checked language, with the
    /// engine and languages they were read for.
    @State private var read: (key: ListsKey, lists: [String: [DubSynthesizer.Voice]])?
    @State private var revision = 0
    @State private var cloning: DubVoiceCheck.Speaker?
    /// How much each ElevenLabs voice was used lately, and past dubs' voices,
    /// for the picker's order, captions and Suggested section.
    @State private var usage: [String: ElevenLabsVoiceUse] = [:]
    @State private var history: [DubVoiceUse] = []

    private var usable: [DubSynthesizer.Voice] { DubVoiceCheck.usable(available: lists ?? [:]) }

    /// The languages each voice must be offered in, for the dub engine set
    /// now: it can change in Settings while the sheet is open.
    private var checked: [String] { store.dubVoiceCheckLanguages(prompt.languages) }

    private struct ListsKey: Equatable {
        var engine: DubVoiceEngine
        var checked: [String]
    }

    private struct ReadKey: Equatable {
        var revision: Int
        var lists: ListsKey
    }

    private var listsKey: ListsKey { ListsKey(engine: store.dubEngine, checked: checked) }

    /// The voices for the engine and languages set now; nil while they are
    /// read (another engine's lists must not offer its voices or Continue).
    /// A re-read for the same ones (a clone arrived) keeps the last lists.
    private var lists: [String: [DubSynthesizer.Voice]]? {
        guard let read, read.key == listsKey else { return nil }
        return read.lists
    }

    /// A voice can be chosen for everyone: the engine offers some, and nobody lacks one.
    private var canContinue: Bool {
        lists != nil && !usable.isEmpty && !DubVoiceCheck.needsVoices(gaps) && prompt.isCurrent(in: store)
    }

    private var gaps: [String: [String]] {
        DubVoiceCheck.gaps(speakers: prompt.speakers.map(\.key), voices: store.editingDefaults.dubVoices ?? [:],
                           available: (lists ?? [:]).mapValues { Set($0.map(\.identifier)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Text(DubVoiceCheck.title(languages: prompt.languages)).font(.headline)
                Text(DubVoiceCheck.message(recipe: prompt.recipeName, languages: prompt.languages, inReel: prompt.inReel))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            if lists == nil {
                HStack(spacing: Theme.spaceS) {
                    ProgressView().controlSize(.small)
                    Text("Reading the voices…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.spaceS) {
                        ForEach(prompt.speakers) { speaker in
                            row(speaker)
                            if speaker.id != prompt.speakers.last?.id { Divider() }
                        }
                    }
                }
                .frame(maxHeight: 420)
                if usable.isEmpty {
                    FormCaption("The dub engine offers no voices in \(ListFormatter.localizedString(byJoining: checked.map(DubLanguageChoices.languageName))). Set voices up in Settings › Dubbing.",
                                tone: .warning)
                }
            }
            HStack(spacing: Theme.spaceS) {
                Spacer()
                Button("Cancel", role: .cancel) { store.dubVoicesPrompt = nil }
                    .keyboardShortcut(.cancelAction)
                Button(prompt.confirm) {
                    let proceed = prompt.proceed
                    let current = prompt.isCurrent(in: store)
                    store.dubVoicesPrompt = nil
                    if current { proceed() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canContinue)
                .help(lists != nil && usable.isEmpty ? "The dub engine offers no voices to choose from"
                      : DubVoiceCheck.needsVoices(gaps) ? "Choose a voice for everyone first" : "Go on with these voices")
            }
        }
        .padding(Theme.spaceL)
        .frame(width: 600)
        .task(id: ReadKey(revision: revision, lists: listsKey)) {
            let key = listsKey
            let lists = await store.dubVoiceLists(key.checked)
            guard !Task.isCancelled else { return }
            read = (key, lists)
            guard key.engine == .elevenLabs else { return }
            let past = (try? await store.database?.fetchDubVoiceHistory()) ?? []
            let used = await ElevenLabsVoiceCache.shared.usage()
            guard !Task.isCancelled, prompt.isCurrent(in: store) else { return }
            history = past
            usage = used
        }
        // A clone made from the sheet arrives in the account's list.
        .onReceive(NotificationCenter.default.publisher(for: ElevenLabsVoices.settingsChanged)) { _ in revision += 1 }
        .onChange(of: store.editingDefaults.clonedVoices) { _, _ in revision += 1 }
        .sheet(item: $cloning) { speaker in
            VoiceCloneSheet(store: store, personKey: speaker.key, name: speaker.name, preferredVideoID: prompt.videoID)
        }
    }

    // MARK: Rows

    private func row(_ speaker: DubVoiceCheck.Speaker) -> some View {
        let voiceID = store.editingDefaults.dubVoices?[speaker.key]
        let voice = usable.first { $0.identifier == voiceID }
        // With no voice offered at all, nobody has one (the gaps skip empty lists).
        let missing = usable.isEmpty || gaps[speaker.key] != nil || voice == nil
        // A clone is made for a person; "unknown" and "speaker-N" are not people.
        let isPerson = store.people.contains { $0.key == speaker.key }
        let canClone = missing && isPerson && store.dubEngine == .elevenLabs
            && DubVoiceCheck.canClone(aloneSeconds: speaker.aloneSeconds)
        return VStack(alignment: .leading, spacing: Theme.spaceS) {
            HStack(spacing: Theme.spaceM) {
                avatar(speaker)
                VStack(alignment: .leading, spacing: 2) {
                    Text(speaker.name).font(.body.weight(.semibold)).lineLimit(1)
                    Label {
                        Text(DubVoiceCheck.status(voiceName: missing ? nil : voice.map(description), aloneSeconds: speaker.aloneSeconds))
                            .lineLimit(1).truncationMode(.tail)
                    } icon: {
                        Image(systemName: missing ? "exclamationmark.triangle.fill" : "checkmark")
                            .foregroundStyle(missing ? Color.orange : Color.green)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: Theme.spaceS)
                voicePicker(speaker, current: missing ? nil : voice)
            }
            if canClone {
                HStack(spacing: Theme.spaceS) {
                    Text("\(firstName(speaker.name)) speaks long enough alone here to make a clone.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Theme.spaceS)
                    Button("Clone from This Video…") { cloning = speaker }
                        .lineLimit(1).fixedSize()
                        .disabled(store.isVoiceCloneBusy(personKey: speaker.key))
                        .help("Pick clips of \(speaker.name) speaking alone and clone their voice on ElevenLabs, in the background")
                }
                .padding(Theme.spaceS)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            }
            if store.isVoiceCloneBusy(personKey: speaker.key) {
                HStack(spacing: Theme.spaceS) {
                    ProgressView().controlSize(.small)
                    Text("Cloning \(firstName(speaker.name))'s voice. The sheet updates when it is done.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func avatar(_ speaker: DubVoiceCheck.Speaker) -> some View {
        if let person = store.people.first(where: { $0.key == speaker.key }) {
            PersonFaceAvatar(person: person, size: 36)
        } else {
            Image(systemName: "person.crop.circle").font(.system(size: 30)).foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
        }
    }

    private func firstName(_ name: String) -> String { name.split(separator: " ").first.map(String.init) ?? name }

    /// "Cloned voice, 2:04 from 3 videos", "Stock voice".
    private func description(_ voice: DubSynthesizer.Voice) -> String {
        let title = VoicePickerRules.split(voice.name).title
        guard voice.isCloned else { return "\(title) · stock voice" }
        let source = ElevenLabsVoices.voiceID(voice.identifier).flatMap { store.editingDefaults.clonedVoiceSources?[$0]?.summary }
        return ["\(title) · cloned voice", source].compactMap { $0 }.joined(separator: ", ")
    }

    /// The app's voice picker, as in the dub review. A choice is saved on the
    /// person at once.
    private func voicePicker(_ speaker: DubVoiceCheck.Speaker, current: DubSynthesizer.Voice?) -> some View {
        let editing = store.editingDefaults
        let isElevenLabs = store.dubEngine == .elevenLabs
        let base = VoicePickerRules.sections(voices: usable, clones: isElevenLabs ? editing.clonedVoices ?? [:] : [:],
                                             people: store.voicePeople, owners: editing.voiceOwners ?? [:], usage: usage)
        let sections = isElevenLabs
            ? base.suggesting(VoiceSuggestions.suggest(for: speaker.key, choices: base.all, context: suggestionContext)) : base
        return VoicePickerButton(
            title: "Voice for \(speaker.name)", sections: sections, selection: current?.identifier ?? "",
            placeholder: "Choose a Voice",
            noClonesHint: isElevenLabs ? "No cloned voices yet. A person's voices in People can be cloned from their own speech." : nil,
            preview: VoicePreview(
                samplePhrase: VoicePreview.standardPhrase(brand: store.activeProfile.brandName),
                phraseKey: VoicePreview.phraseKey(profileName: store.activeProfile.profileName),
                note: isElevenLabs ? "A phrase a voice has not said yet uses ElevenLabs credits." : nil,
                synthesize: { voice, phrase in
                    try await DubSynthesizer.shared.synthesize(text: phrase, voice: voice, rate: 1)
                }),
            people: isElevenLabs ? store.assignablePeople : [], assign: { voice, person in
                ifCurrent {
                    store.assignVoice(voice, to: person)
                    // Said to be this speaker's: it speaks their lines too.
                    if person == speaker.key { store.useVoiceForDubs(voice, personKey: speaker.key) }
                }
            },
            select: { voice in ifCurrent { store.useVoiceForDubs(voice, personKey: speaker.key) } }
        ) { personKey, size in
            if let person = store.people.first(where: { $0.key == personKey }) {
                PersonFaceAvatar(person: person, size: size).environment(store)
            }
        }
        .frame(width: 240)
        .disabled(usable.isEmpty)
        .help("The voice \(speaker.name)'s lines are dubbed with, in every dub")
    }

    private var suggestionContext: VoiceSuggestions.Context {
        VoiceSuggestions.Context(
            people: store.voicePeople, clones: store.editingDefaults.clonedVoices ?? [:],
            accepted: store.editingDefaults.dubVoices ?? [:], history: history,
            filenames: Dictionary(store.videos.map { ($0.id, $0.filename) }, uniquingKeysWith: { first, _ in first }),
            currentVideoIDs: Set([prompt.videoID].compactMap { $0 }))
    }

    /// A sheet left over from another profile must not write into this one.
    private func ifCurrent(_ change: () -> Void) {
        guard prompt.isCurrent(in: store) else { store.dubVoicesPrompt = nil; return }
        change()
    }
}
