import Foundation

/// What a new clone does to the person's clones there are now.
nonisolated enum VoiceCloneReplacement: Sendable, Equatable {
    /// Deletes the person's clone (the one Re-clone acts on) once the new one is saved.
    case current
    /// Keeps every clone; the old one stays theirs.
    case keep
    /// Deletes this ElevenLabs voice id once the new one is saved.
    case voice(String)
}

extension AppStore {
    func isVoiceCloneBusy(personKey: String) -> Bool {
        voiceCloneInFlight.contains("\(profileGeneration)|\(personKey)")
    }

    /// Call only after the consent sheet's checkbox has been accepted.
    /// `preferredVideoID` is the video to take the speech from first; noise
    /// removal hurts a recording that is already clean.
    /// `picked`: the stretches ticked in the clone sheet (nil picks as the
    /// sampler does). `voiceName`: the name on ElevenLabs, before the app's
    /// suffix (nil uses the person's name).
    func startVoiceClone(personKey: String, preferredVideoID: Int64? = nil, removeBackgroundNoise: Bool = false,
                         picked: [VoiceCloneSampler.Sample]? = nil, voiceName: String? = nil,
                         replacing: VoiceCloneReplacement = .current) {
        guard let database, let person = people.first(where: { $0.key == personKey }),
              !isVoiceCloneBusy(personKey: personKey) else { return }
        let generation = profileGeneration
        let operation = "\(generation)|\(personKey)"
        let previousID: String? = switch replacing {
        case .current: editingDefaults.clonedVoices?[personKey]
        case .keep: nil
        case .voice(let id): id
        }
        // The voice to replace is locked like a delete, so Delete cannot race it.
        let deleteLock = previousID.map { "\(generation)|delete|\(ElevenLabsVoices.identifierPrefix + $0)" }
        if let deleteLock, voiceCloneInFlight.contains(deleteLock) { return }
        voiceCloneInFlight.insert(operation)
        if let deleteLock { voiceCloneInFlight.insert(deleteLock) }
        jobs.start(.voiceClone, title: "Clone \(person.displayName)'s voice", project: nil,
                   profileGeneration: generation, subjectID: personKey,
                   cleanup: {
                       self.voiceCloneInFlight.remove(operation)
                       if let deleteLock { self.voiceCloneInFlight.remove(deleteLock) }
                   }) { log in
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("ClipBuilder-voice-clone-\(UUID().uuidString)", isDirectory: true)
            var createdID: String?
            var client: ElevenLabsClient?
            var committed = false
            do {
                log("Picking clean speech for \(person.displayName)…")
                let (files, source) = try await VoiceCloneWork.extract(personKey: personKey, name: person.displayName, preferredVideoID: preferredVideoID,
                                                            picked: picked, database: database, scratch: scratch, log: log)
                try Task.checkCancellation()
                guard generation == self.profileGeneration, self.database === database else { throw CancellationError() }
                let uploader = try await VoiceCloneWork.client()
                client = uploader
                try Task.checkCancellation()
                guard generation == self.profileGeneration, self.database === database else { throw CancellationError() }
                log("Uploading \(person.displayName)'s voice…")
                let gender: String = switch DubVoiceGender.inferred(from: person.descriptor) {
                case .male: "male"
                case .female: "female"
                case .unknown: "unknown"
                }
                // Let an in-flight mutation return its ID even after Stop. The
                // parent checks cancellation immediately and deletes that ID.
                createdID = try await Task.detached {
                    try await uploader.addVoice(name: Self.cloneName(voiceName, person: person.displayName) + ElevenLabsVoices.cloneNameSuffix,
                                                files: files,
                        labels: ["gender": gender, "source": "clip-builder"], removeBackgroundNoise: removeBackgroundNoise)
                }.value
                try Task.checkCancellation()
                log("Refreshing ElevenLabs voices…")
                let account = try await ElevenLabsVoiceCache.shared.refresh()
                guard try await VoiceCloneWork.client().apiKey == uploader.apiKey else {
                    throw NSError(domain: "VoiceClone", code: 2, userInfo: [NSLocalizedDescriptionKey:
                        "The ElevenLabs key changed while cloning. Start again with the current account."])
                }
                try Task.checkCancellation()
                log("Removing scratch audio…")
                try await VoiceCloneWork.removeScratch(scratch)
                try Task.checkCancellation()
                guard generation == self.profileGeneration, self.database === database,
                      self.people.contains(where: { $0.key == personKey }), let id = createdID else {
                    throw CancellationError()
                }
                log("Saving \(person.displayName)'s cloned voice…")
                var editing = self.editingDefaults
                // Read now, not when the job started: the user may have moved
                // or unassigned voices while it ran.
                let currentID = editing.clonedVoices?[personKey]
                let keptID = currentID.flatMap { current in
                    current != previousID && current != id
                        && (editing.voiceOwners?[current] ?? personKey) == personKey ? current : nil
                }
                // Replace only a voice that is still theirs and still on the account.
                let replacedID = previousID.flatMap { old in
                    old != id && (editing.voiceOwners?[old] ?? personKey) == personKey
                        && account.contains(where: { $0.voiceID == old }) ? old : nil
                }
                var voices = editing.dubVoices ?? [:]
                var clones = editing.clonedVoices ?? [:]
                voices[personKey] = ElevenLabsVoices.identifierPrefix + id
                clones[personKey] = id
                editing.dubVoices = voices
                editing.clonedVoices = clones
                if let keptID {
                    editing.voiceOwners = (editing.voiceOwners ?? [:]).merging([keptID: personKey]) { _, new in new }
                }
                // The replaced voice is about to be deleted: nobody is dubbed with it any more.
                editing.clonedVoiceSources = (editing.clonedVoiceSources ?? [:]).merging(
                    [id: ClonedVoiceSource(videos: source.videos, seconds: source.seconds,
                                           removedNoise: removeBackgroundNoise, clonedAt: Date())]) { _, new in new }
                if let previousID = replacedID {
                    editing.voiceOwners?[previousID] = nil
                    editing.clonedVoiceSources?[previousID] = nil
                    for (key, voice) in editing.dubVoices ?? [:] where voice == ElevenLabsVoices.identifierPrefix + previousID {
                        editing.dubVoices?[key] = nil
                    }
                    for (key, clone) in editing.clonedVoices ?? [:] where clone == previousID && key != personKey {
                        editing.clonedVoices?[key] = nil
                    }
                }
                try self.saveVoiceCloneEditing(editing)
                committed = true
                NotificationCenter.default.post(name: ElevenLabsVoices.settingsChanged, object: nil)
                if let previousID = replacedID {
                    log("Removing the previous clone…")
                    // Replacement is already saved. A cleanup failure must not
                    // delete the new voice or lose the old ID from the error.
                    do {
                        try await Task.detached { try await uploader.deleteVoice(id: previousID) }.value
                        await ElevenLabsVoiceCache.shared.invalidate()
                        NotificationCenter.default.post(name: ElevenLabsVoices.settingsChanged, object: nil)
                    } catch {
                        self.presentError("New clone saved; could not remove previous ElevenLabs voice \(previousID)", error)
                    }
                }
                log("\(person.displayName)'s cloned voice is ready")
                return nil
            } catch {
                if !committed, let id = createdID, let client {
                    do {
                        try await Task.detached { try await client.deleteVoice(id: id) }.value
                        await ElevenLabsVoiceCache.shared.invalidate()
                    } catch {
                        self.presentError("Could not clean up ElevenLabs voice \(id); remove it in ElevenLabs", error)
                    }
                }
                do { try await VoiceCloneWork.removeScratch(scratch) }
                catch { self.presentError("Could not remove voice-clone scratch audio at \(scratch.path)", error) }
                throw error
            }
        }
    }

    func isMeasuringVoiceQuality(personKey: String) -> Bool {
        voiceCloneInFlight.contains("\(profileGeneration)|quality|\(personKey)")
    }

    /// Measures the audio quality of these videos in the background (the
    /// clone sheet's Measure Audio); analysis does the same for new footage.
    func measureVoiceQuality(videoIDs: [Int64], personKey: String) {
        guard let database, !videoIDs.isEmpty, !isMeasuringVoiceQuality(personKey: personKey) else { return }
        let generation = profileGeneration
        let operation = "\(generation)|quality|\(personKey)"
        voiceCloneInFlight.insert(operation)
        jobs.start(.voiceClone, title: "Measure audio quality", project: nil,
                   profileGeneration: generation, subjectID: "quality|\(personKey)",
                   cleanup: { self.voiceCloneInFlight.remove(operation) }) { log in
            let wanted = Set(videoIDs)
            // On disk now, as the clone sheet decides, not the cached availability.
            let videos = await Self.onDisk(try await database.fetchVideos().filter { wanted.contains($0.id) })
            var measured = 0
            var failed: [String] = []
            // The sheet shows whatever finished, also after a failure or Stop.
            defer {
                if measured > 0, generation == self.profileGeneration {
                    NotificationCenter.default.post(name: VoiceAudioQuality.measuredNotification, object: nil)
                }
            }
            for (index, video) in videos.enumerated() {
                try Task.checkCancellation()
                guard let path = video.path else { continue }
                log("Measuring the sound of \(video.filename) (\(index + 1) of \(videos.count))…")
                do {
                    _ = try await VoiceAudioQuality.measured(source: URL(fileURLWithPath: path))
                    measured += 1
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    log("Could not measure \(video.filename): \(error.localizedDescription)")
                    failed.append(video.filename)
                }
            }
            if videos.isEmpty { throw VoiceQualityError.noFiles }
            // The job row keeps the failure; what did finish is already shown.
            if !failed.isEmpty { throw VoiceQualityError.failed(failed) }
            log("Audio quality measured")
            return nil
        }
    }

    /// The videos whose file is on this Mac, checked off the main actor
    /// (a sleeping external disk can take seconds to answer).
    @concurrent
    nonisolated static func onDisk(_ videos: [VideoRecord]) async -> [VideoRecord] {
        videos.filter { video in video.path.map { FileManager.default.fileExists(atPath: $0) } == true }
    }

    enum VoiceQualityError: LocalizedError {
        case noFiles
        case failed([String])

        var errorDescription: String? {
            switch self {
            case .noFiles: "None of these videos is on this Mac."
            case let .failed(names): "Could not measure the sound of \(names.joined(separator: ", "))."
            }
        }
    }

    /// The clone's name on ElevenLabs: what the user typed, else the person's name.
    nonisolated static func cloneName(_ typed: String?, person: String) -> String {
        let name = typed?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? person : name
    }

    /// The visible controls ask for confirmation before calling this.
    func removeVoiceClone(personKey: String) {
        guard let id = editingDefaults.clonedVoices?[personKey], !isVoiceCloneBusy(personKey: personKey) else { return }
        let generation = profileGeneration
        let profileName = activeProfile.profileName
        let operation = "\(generation)|\(personKey)"
        let name = people.first { $0.key == personKey }?.displayName ?? personKey
        voiceCloneInFlight.insert(operation)
        jobs.start(.voiceClone, title: "Remove \(name)'s clone", project: nil,
                   profileGeneration: generation, subjectID: personKey,
                   cleanup: { self.voiceCloneInFlight.remove(operation) }) { log in
            let client = try await VoiceCloneWork.client()
            try Task.checkCancellation()
            log("Removing \(name)'s voice from ElevenLabs…")
            // Once DELETE succeeds, reconcile local maps even if Stop raced it.
            try await Task.detached { try await client.deleteVoice(id: id) }.value
            if profileName != self.activeProfile.profileName {
                // A profile switch cancels the job but cannot undo DELETE.
                // Reconcile the originating profile on disk, never the active one.
                if var profile = ProfileStore.load(name: profileName),
                   profile.editing?.clonedVoices?[personKey] == id {
                    profile.editing?.clonedVoices?[personKey] = nil
                    profile.editing?.voiceOwners?[id] = nil
                    profile.editing?.clonedVoiceSources?[id] = nil
                    profile.editing?.dubVoices?[personKey] = nil
                    try ProfileStore.save(profile)
                }
                await ElevenLabsVoiceCache.shared.invalidate()
                throw CancellationError()
            }
            if self.editingDefaults.clonedVoices?[personKey] == id {
                var editing = self.editingDefaults
                editing.clonedVoices?[personKey] = nil
                editing.voiceOwners?[id] = nil
                editing.clonedVoiceSources?[id] = nil
                editing.dubVoices?[personKey] = nil
                do { try self.saveVoiceCloneEditing(editing) }
                catch {
                    // DELETE cannot be undone, even when Stop raced the save.
                    self.presentError("Voice removed from ElevenLabs, but its profile mapping could not be saved", error)
                    throw error
                }
            }
            await ElevenLabsVoiceCache.shared.invalidate()
            NotificationCenter.default.post(name: ElevenLabsVoices.settingsChanged, object: nil)
            log("\(name)'s clone removed")
            return nil
        }
    }

    /// Throw before publishing new state so a failed save can roll back the
    /// remote clone. The mapping rides the shared profile document, so every
    /// teammate sees who has a clone; a teammate whose ElevenLabs key is for
    /// another account sees it marked as such and keeps their own voice.
    func saveVoiceCloneEditing(_ editing: ProfileEditingDefaults) throws {
        var profile = activeProfile
        profile.editing = editing
        try ProfileStore.save(profile)
        activeProfile = profile
        if let index = profiles.firstIndex(where: { $0.profileName == profile.profileName }) {
            profiles[index] = profile
        }
        queueSharedProfileSync()
    }
}
