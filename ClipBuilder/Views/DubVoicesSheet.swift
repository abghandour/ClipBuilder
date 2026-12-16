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
                Text(DubVoiceCheck.message(recipe: prompt.recipeName, languages: prompt.languages))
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
                Button("Continue") {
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
                voiceMenu(speaker, current: missing ? nil : voice)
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

    /// Their clones, then the profile's other voices, then stock voices.
    private func voiceMenu(_ speaker: DubVoiceCheck.Speaker, current: DubSynthesizer.Voice?) -> some View {
        let editing = store.editingDefaults
        let sections = VoicePickerRules.sections(voices: usable, clones: editing.clonedVoices ?? [:],
                                                 people: store.voicePeople, owners: editing.voiceOwners ?? [:])
        let theirs = sections.cloned.filter { $0.personKey == speaker.key }
        let inProfile = Set((editing.dubVoices ?? [:]).values)
        let profile = sections.cloned.filter { $0.personKey != speaker.key }
            + sections.stock.filter { inProfile.contains($0.id) }
        let stock = sections.stock.filter { !inProfile.contains($0.id) }
        let title = current.map { VoicePickerRules.split($0.name).title + ($0.isCloned ? " (clone)" : "") } ?? "Choose a Voice"
        return Menu {
            if !theirs.isEmpty {
                Section("\(firstName(speaker.name))'s Clones") { choices(theirs, speaker: speaker) }
            }
            if !profile.isEmpty {
                Section("This Profile's Voices") { choices(profile, speaker: speaker) }
            }
            if !stock.isEmpty {
                Section("Stock Voices") { choices(stock, speaker: speaker) }
            }
        } label: {
            Text(title).lineLimit(1)
        }
        .fixedSize()
        .disabled(usable.isEmpty)
        .help("The voice \(speaker.name)'s lines are dubbed with, in every dub")
        .accessibilityLabel("Voice for \(speaker.name)")
    }

    private func choices(_ list: [VoiceChoice], speaker: DubVoiceCheck.Speaker) -> some View {
        ForEach(list) { choice in
            Button {
                // A sheet left over from another profile must not write into this one.
                guard prompt.isCurrent(in: store) else { store.dubVoicesPrompt = nil; return }
                store.useVoiceForDubs(choice.id, personKey: speaker.key)
            } label: {
                Text(choice.detail.isEmpty ? choice.title : "\(choice.title) · \(choice.detail)")
            }
        }
    }
}
