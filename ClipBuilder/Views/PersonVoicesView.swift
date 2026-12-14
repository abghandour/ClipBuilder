import CryptoKit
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
    @State private var deleting: VoiceChoice?
    /// The clone a new clone will replace; opens the clone sheet.
    @State private var replacing: VoiceChoice?
    /// How each voice was used lately, by ElevenLabs voice id.
    @State private var usage: [String: ElevenLabsVoiceUse] = [:]
    /// ElevenLabs' own sample of a voice, free to play, by voice id.
    @State private var samples: [String: URL] = [:]
    @AppStorage("PersonVoicesPossibleOpen") private var possibleOpen = true

    private var clones: [VoiceChoice] {
        VoicePickerRules.sections(voices: voices ?? [], clones: store.editingDefaults.clonedVoices ?? [:],
                                  people: store.voicePeople, owners: store.editingDefaults.voiceOwners ?? [:],
                                  usage: usage).cloned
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
            let split = VoicePickerRules.personVoices(theirs, dubVoiceID: store.editingDefaults.dubVoices?[person.key])
            ForEach(split.confirmed) { row($0) }
            if !split.confirmed.isEmpty, store.editingDefaults.dubVoices?[person.key] == nil {
                Label("No dub voice chosen: \(person.displayName)'s dubs use a stock voice until you pick Use for Dubs.",
                      systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.orange).lineLimit(2)
            }
            if !split.possible.isEmpty { possibleHeader(split.possible) }
            if possibleOpen { ForEach(split.possible) { row($0) } }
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
        .deleteClonedVoiceAlert(store: store, choice: $deleting)
        .sheet(item: $replacing) { choice in
            VoiceCloneSheet(store: store, personKey: person.key, name: person.displayName,
                            replaceID: ElevenLabsVoices.voiceID(choice.id))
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
            .help(sample(choice) != nil ? "Hear ElevenLabs' sample of it (free)"
                  : "Hear it say the preview phrase. A phrase it has not said yet uses ElevenLabs credits.")
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(choice.title).lineLimit(1).truncationMode(.tail)
                    if choice.madeInClipBuilder { ClipBuilderVoiceMark(size: 14) }
                }
                Text(VoicePickerRules.personVoiceCaption(choice, footage: footage(choice))).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: Theme.spaceS)
            if choice.personIsGuess {
                Button("Confirm") { store.assignVoice(choice.id, to: person.key) }
                    .controlSize(.small).lineLimit(1).fixedSize()
                    .help("This is \(person.displayName)'s voice")
                Button("Not Theirs") { store.assignVoice(choice.id, to: nil) }
                    .buttonStyle(.borderlessHover).controlSize(.small).lineLimit(1).fixedSize()
                    .help("Not \(person.displayName)'s voice. It stays on ElevenLabs.")
            } else if inUse {
                Label("Used for dubs", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(Color.accentColor).lineLimit(1).fixedSize()
            } else {
                Button("Use for Dubs") { store.useVoiceForDubs(choice.id, personKey: person.key) }
                    .controlSize(.small).lineLimit(1).fixedSize()
            }
            Menu {
                if choice.madeInClipBuilder, !choice.personIsGuess {
                    Button("Replace with New Clone…") { replacing = choice }
                        .disabled(store.isVoiceCloneBusy(personKey: person.key) || store.isDeletingVoice(choice.id))
                }
                if !choice.personIsGuess {
                    Button("Unassign…") { leaving = choice }
                }
                Divider()
                Button("Delete from ElevenLabs…", role: .destructive) { deleting = choice }
                    .disabled(store.isDeletingVoice(choice.id))
            } label: {
                if store.isDeletingVoice(choice.id) {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "ellipsis")
                }
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.borderlessHover).fixedSize()
            .accessibilityLabel("More for \(choice.title), \(VoicePickerRules.personVoiceCaption(choice, footage: footage(choice)))")
            .help("Replace, unassign or delete this voice")
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(inUse ? Color.accentColor.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            if inUse { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor.opacity(0.35)) }
        }
        .opacity(choice.personIsGuess ? 0.92 : 1)
    }

    /// "Possible matches": clones only guessed from the person's name.
    private func possibleHeader(_ possible: [VoiceChoice]) -> some View {
        HStack(spacing: Theme.spaceS) {
            Button { possibleOpen.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: possibleOpen ? "chevron.down" : "chevron.right").font(.caption2.weight(.semibold))
                        .frame(width: 10)
                    Text("Possible matches").font(.callout.weight(.semibold))
                    Text("\(possible.count) · named like \(person.displayName.split(separator: " ").first.map(String.init) ?? person.displayName), not confirmed")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1).fixedSize()
            }
            .buttonStyle(.borderlessHover)
            .accessibilityLabel(possibleOpen ? "Hide possible matches" : "Show \(possible.count) possible matches")
            Spacer(minLength: Theme.spaceS)
            if possible.count > 1 {
                Button("Not Theirs for All") { store.unassignVoices(possible.map(\.id)) }
                    .buttonStyle(.borderlessHover).controlSize(.small).lineLimit(1).fixedSize()
                    .help("None of these is \(person.displayName)'s voice. They stay on ElevenLabs.")
            }
        }
        .padding(.top, Theme.spaceXS)
    }

    private func footage(_ choice: VoiceChoice) -> ClonedVoiceSource? {
        ElevenLabsVoices.voiceID(choice.id).flatMap { store.editingDefaults.clonedVoiceSources?[$0] }
    }

    private func sample(_ choice: VoiceChoice) -> URL? {
        ElevenLabsVoices.voiceID(choice.id).flatMap { samples[$0] }
    }

    private func play(_ choice: VoiceChoice) {
        if let url = sample(choice) {
            // ElevenLabs' own sample: a download, no credits.
            player.toggle(choice.id, phrase: "") { _, _ in try await Self.download(url) }
            return
        }
        let profile = store.activeProfile
        let custom = UserDefaults.standard.string(forKey: VoicePreview.phraseKey(profileName: profile.profileName)) ?? ""
        player.toggle(choice.id, phrase: VoicePreview.phrase(custom: custom, sample: VoicePreview.standardPhrase(brand: profile.brandName))) {
            try await DubSynthesizer.shared.synthesize(text: $1, voice: $0, rate: 1)
        }
    }

    @concurrent
    /// ElevenLabs' sample, kept in the caches folder by its link so a replay
    /// does not download it again.
    private static func download(_ url: URL) async throws -> URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ElevenLabsVoiceSamples", isDirectory: true)
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let named = folder.appendingPathComponent("\(name).\(url.pathExtension.isEmpty ? "mp3" : url.pathExtension)")
        if FileManager.default.fileExists(atPath: named.path) { return named }
        let (file, response) = try await URLSession.shared.download(from: url)
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw URLError(.badServerResponse)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: named)
        try FileManager.default.moveItem(at: file, to: named)
        return named
    }

    private func load() async {
        do {
            let account = try await ElevenLabsVoiceCache.shared.voices()
            guard !Task.isCancelled else { return }
            voices = ElevenLabsVoices.voices(from: account, language: "en").filter(\.isCloned)
            samples = Dictionary(account.compactMap { voice in
                voice.previewURL.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? (voice.voiceID, $0) : nil }
            }, uniquingKeysWith: { first, _ in first })
            error = nil
            let used = await ElevenLabsVoiceCache.shared.usage()
            guard !Task.isCancelled else { return }
            usage = used
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.userMessage
        }
    }
}
