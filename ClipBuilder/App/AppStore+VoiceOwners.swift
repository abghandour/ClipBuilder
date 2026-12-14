import Foundation

extension AppStore {
    /// People by key and name, for matching clones to them. Two people who
    /// share a name are told apart by key.
    var voicePeople: [(key: String, name: String)] { people.map { ($0.key, $0.displayName) } }

    /// The choices in an Assign menu.
    var assignablePeople: [(key: String, name: String)] {
        let named = people.filter { $0.displayName != "Unnamed person" }
        let counts = Dictionary(grouping: named, by: \.displayName).mapValues(\.count)
        return named.map { ($0.key, counts[$0.displayName] == 1 ? $0.displayName : "\($0.displayName) (\($0.key))") }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }

    /// Says whose voice a clone is; nil says it is nobody's here. Never
    /// touches the voice on ElevenLabs.
    func assignVoice(_ identifier: String, to personKey: String?) {
        guard let id = ElevenLabsVoices.voiceID(identifier) else { return }
        saveVoiceEditing { editing in
            editing.voiceOwners = (editing.voiceOwners ?? [:]).merging([id: personKey ?? ""]) { _, new in new }
            // Whoever had it before stops being dubbed with it.
            for (key, voice) in editing.dubVoices ?? [:] where voice == identifier && key != personKey {
                editing.dubVoices?[key] = nil
            }
            for (key, clone) in editing.clonedVoices ?? [:] where clone == id && key != personKey {
                editing.clonedVoices?[key] = nil
            }
            if let personKey, editing.dubVoices?[personKey] == nil {
                editing.dubVoices = (editing.dubVoices ?? [:]).merging([personKey: identifier]) { _, new in new }
            }
        }
        if let personKey { Task { await restoreClone(id, of: personKey) } }
    }

    /// Says none of these clones is anybody's here, in one save.
    func unassignVoices(_ identifiers: [String]) {
        let ids = identifiers.compactMap(ElevenLabsVoices.voiceID)
        guard !ids.isEmpty else { return }
        saveVoiceEditing { editing in
            var owners = editing.voiceOwners ?? [:]
            for id in ids { owners[id] = "" }
            editing.voiceOwners = owners
            for (key, voice) in editing.dubVoices ?? [:] where identifiers.contains(voice) {
                editing.dubVoices?[key] = nil
            }
            for (key, clone) in editing.clonedVoices ?? [:] where ids.contains(clone) {
                editing.clonedVoices?[key] = nil
            }
        }
    }

    /// A clone Clip Builder made, taken away from someone and given to a person
    /// without one, is the one Re-clone and Remove act on.
    private func restoreClone(_ id: String, of personKey: String) async {
        let generation = profileGeneration
        guard editingDefaults.clonedVoices?.values.contains(id) != true,
              let account = try? await ElevenLabsVoiceCache.shared.voices(),
              generation == profileGeneration,
              let voice = account.first(where: { $0.voiceID == id }),
              people.contains(where: { $0.key == personKey }),
              ElevenLabsVoices.madeInClipBuilder(voice),
              editingDefaults.voiceOwners?[id] == personKey, editingDefaults.clonedVoices?[personKey] == nil else { return }
        saveVoiceEditing { editing in
            editing.clonedVoices = (editing.clonedVoices ?? [:]).merging([personKey: id]) { _, new in new }
        }
    }

    func isDeletingVoice(_ identifier: String) -> Bool {
        voiceCloneInFlight.contains("\(profileGeneration)|delete|\(identifier)")
    }

    /// Deletes a cloned voice from the ElevenLabs account and forgets it in the
    /// profile: whose it was, whose clone it was, and who was dubbed with it.
    /// The visible controls confirm first; it cannot be undone.
    func deleteClonedVoice(_ identifier: String, title: String) {
        guard let id = ElevenLabsVoices.voiceID(identifier), !isDeletingVoice(identifier) else { return }
        let generation = profileGeneration
        let profileName = activeProfile.profileName
        let operation = "\(generation)|delete|\(identifier)"
        voiceCloneInFlight.insert(operation)
        jobs.start(.voiceClone, title: "Delete the voice \(title)", project: nil,
                   profileGeneration: generation, subjectID: identifier,
                   cleanup: { self.voiceCloneInFlight.remove(operation) }) { log in
            let client = try await VoiceCloneWork.client()
            try Task.checkCancellation()
            log("Deleting \(title) from ElevenLabs…")
            try await Task.detached { try await client.deleteVoice(id: id) }.value
            // DELETE cannot be undone: forget the voice in the profile it was
            // deleted from, even when Stop or a profile switch raced it.
            if profileName != self.activeProfile.profileName {
                if var profile = ProfileStore.load(name: profileName), var editing = profile.editing {
                    Self.forget(id: id, identifier: identifier, in: &editing)
                    profile.editing = editing
                    try ProfileStore.save(profile)
                }
            } else {
                var editing = self.editingDefaults
                Self.forget(id: id, identifier: identifier, in: &editing)
                if editing != self.editingDefaults {
                    do { try self.saveVoiceCloneEditing(editing) }
                    catch {
                        self.presentError("\(title) was deleted from ElevenLabs, but the profile could not be updated", error)
                        throw error
                    }
                }
            }
            await ElevenLabsVoiceCache.shared.invalidate()
            NotificationCenter.default.post(name: ElevenLabsVoices.settingsChanged, object: nil)
            log("\(title) deleted")
            return nil
        }
    }

    nonisolated static func forget(id: String, identifier: String, in editing: inout ProfileEditingDefaults) {
        editing.voiceOwners?[id] = nil
        editing.clonedVoiceSources?[id] = nil
        editing.clonedVoices = editing.clonedVoices?.filter { $0.value != id }
        editing.dubVoices = editing.dubVoices?.filter { $0.value != identifier }
    }

    /// The voice the person's lines start with in the next dub.
    func useVoiceForDubs(_ identifier: String, personKey: String) {
        saveVoiceEditing { editing in
            editing.dubVoices = (editing.dubVoices ?? [:]).merging([personKey: identifier]) { _, new in new }
        }
    }

    private func saveVoiceEditing(_ change: (inout ProfileEditingDefaults) -> Void) {
        var editing = editingDefaults
        change(&editing)
        do { try saveVoiceCloneEditing(editing) }
        catch { presentError("Could not save the voice assignment", error) }
    }
}
