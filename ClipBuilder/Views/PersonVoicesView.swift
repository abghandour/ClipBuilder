import SwiftUI

/// The People page's ElevenLabs voices of a person: clone theirs, hear one,
/// choose the one dubs use, take one away, or assign another from the account.
struct PersonVoicesView: View {
    let store: AppStore
    let person: PersonRecord
    /// The account's clones; nil until loaded, or with no ElevenLabs key.
    @State private var voices: [DubSynthesizer.Voice]?
    @State private var error: String?
    @State private var player = VoicePreviewPlayer()
    @State private var revision = 0
    @State private var assigning = false
    /// The clone about to be taken away from the person.
    @State private var moving: VoiceChoice?
    @State private var leaving: VoiceChoice?

    private var clones: [VoiceChoice] {
        VoicePickerRules.sections(voices: voices ?? [], clones: store.editingDefaults.clonedVoices ?? [:],
                                  people: store.voicePeople, owners: store.editingDefaults.voiceOwners ?? [:]).cloned
    }

    var body: some View {
        let clones = clones
        let theirs = clones.filter { $0.personKey == person.key }
        let others = clones.filter { $0.personKey != person.key || $0.personIsGuess }
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceS) {
                Text("ElevenLabs voices").font(.headline).lineLimit(1).fixedSize()
                VoiceCloneControls(store: store, personKey: person.key, name: person.displayName,
                                   hasVoice: theirs.contains { !$0.personIsGuess })
                    .controlSize(.small)
                if let error {
                    Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                } else if voices == nil {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Assign Voice…") { assigning = true }
                        .popover(isPresented: $assigning, arrowEdge: .bottom) { assignList(others) }
                    .controlSize(.small).lineLimit(1).fixedSize()
                    .disabled(others.isEmpty)
                    .help(clones.isEmpty ? "Your ElevenLabs account has no cloned voices"
                          : others.isEmpty ? "Every cloned voice on the account is already theirs" : "Say which cloned voice is \(person.displayName)")
                }
                Spacer(minLength: 0)
            }
            ForEach(theirs) { row($0) }
            if let message = player.error {
                Label(message, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog("Unassign \(leaving?.title ?? "this voice") from \(person.displayName)?",
                            isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }), presenting: leaving) { choice in
            Button("Unassign") { store.assignVoice(choice.id, to: nil) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(store.activeProfile.teamID == nil
                ? "Their dubs stop using this voice. It stays on ElevenLabs, and Assign Voice… brings it back."
                : "Their dubs stop using this voice for everyone on your team. It stays on ElevenLabs, and Assign Voice… brings it back.")
        }
        .confirmationDialog("Give \(moving?.title ?? "this voice") to \(person.displayName)?",
                            isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } }), presenting: moving) { choice in
            Button("Give to \(person.displayName)") { store.assignVoice(choice.id, to: person.key) }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            let owner = store.people.first { $0.key == choice.personKey }?.displayName ?? "Someone else"
            Text("\(owner) has it now. Their dubs stop using it" + (store.activeProfile.teamID == nil ? "." : " for everyone on your team."))
        }
        .task(id: revision) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: ElevenLabsVoices.settingsChanged)) { _ in revision += 1 }
        .onChange(of: store.editingDefaults.clonedVoices) { _, _ in revision += 1 }
        .onDisappear { player.stop() }
    }

    /// The account's other clones, to hear before choosing; each says whose it is now.
    private func assignList(_ others: [VoiceChoice]) -> some View {
        let listed = others.map { choice in
            var choice = choice
            if !choice.personIsGuess, let key = choice.personKey,
               let name = store.people.first(where: { $0.key == key })?.displayName {
                choice.suggestion = "Assigned to \(name)"
            }
            return choice
        }
        return VoicePickerPopover(
            latest: .init(cloned: listed), selection: "", noClonesHint: nil,
            preview: VoicePreview(
                samplePhrase: VoicePreview.standardPhrase(brand: store.activeProfile.brandName),
                phraseKey: VoicePreview.phraseKey(profileName: store.activeProfile.profileName),
                note: "A phrase a voice has not said yet uses ElevenLabs credits.",
                synthesize: { try await DubSynthesizer.shared.synthesize(text: $1, voice: $0, rate: 1) }),
            people: [], assign: { _, _ in },
            select: { id in
                assigning = false
                let choice = others.first { $0.id == id }
                if let choice, !choice.personIsGuess, choice.personKey != nil { moving = choice }
                else { store.assignVoice(id, to: person.key) }
            }
        ) { key, size in
            if let person = store.people.first(where: { $0.key == key }) {
                PersonFaceAvatar(person: person, size: size).environment(store)
            }
        }
    }

    private func row(_ choice: VoiceChoice) -> some View {
        let inUse = store.editingDefaults.dubVoices?[person.key] == choice.id
        return HStack(spacing: Theme.spaceS) {
            Button { play(choice) } label: {
                if player.loadingID == choice.id {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: player.playingID == choice.id ? "stop.circle.fill" : "play.circle").font(.title3)
                }
            }
            .buttonStyle(.borderlessHover)
            .accessibilityLabel(player.playingID == choice.id ? "Stop \(choice.title)" : "Play \(choice.title)")
            .help("Hear it. A phrase it has not said yet uses ElevenLabs credits.")
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(choice.title).lineLimit(1).truncationMode(.tail)
                    if choice.madeInClipBuilder { ClipBuilderVoiceMark(size: 14) }
                }
                Text(VoicePickerRules.cloneCaption(choice)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: Theme.spaceS)
            if choice.personIsGuess {
                Label("Might be theirs", systemImage: "questionmark.circle.fill")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                Button("Confirm") { store.assignVoice(choice.id, to: person.key) }
                    .controlSize(.small).lineLimit(1).fixedSize()
            } else if inUse {
                Label("Used for dubs", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(Color.accentColor).lineLimit(1).fixedSize()
            } else {
                Button("Use for Dubs") { store.useVoiceForDubs(choice.id, personKey: person.key) }
                    .controlSize(.small).lineLimit(1).fixedSize()
            }
            Button(choice.personIsGuess ? "Not Theirs" : "Unassign…") {
                if choice.personIsGuess { store.assignVoice(choice.id, to: nil) } else { leaving = choice }
            }
            .controlSize(.small).lineLimit(1).fixedSize()
            .help("Not \(person.displayName)'s voice. It stays on ElevenLabs.")
            DeleteClonedVoiceButton(store: store, choice: choice)
        }
    }

    private func play(_ choice: VoiceChoice) {
        let profile = store.activeProfile
        let custom = UserDefaults.standard.string(forKey: VoicePreview.phraseKey(profileName: profile.profileName)) ?? ""
        player.toggle(choice.id, phrase: VoicePreview.phrase(custom: custom, sample: VoicePreview.standardPhrase(brand: profile.brandName))) {
            try await DubSynthesizer.shared.synthesize(text: $1, voice: $0, rate: 1)
        }
    }

    private func load() async {
        do {
            let account = try await ElevenLabsVoiceCache.shared.voices()
            guard !Task.isCancelled else { return }
            voices = ElevenLabsVoices.voices(from: account, language: "en").filter(\.isCloned)
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.userMessage
        }
    }
}
