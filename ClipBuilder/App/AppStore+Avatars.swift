import AppKit
import Foundation

extension AppStore {
    var isSavingAvatars: Bool {
        jobs.running.contains { $0.kind == .saveAvatars && $0.profileGeneration == profileGeneration }
    }

    /// Crops and saves the avatar of every person who has none saved, or
    /// whose saved one is out of date, so faces show for files that are not
    /// on this Mac and the next Asset Sync Refresh carries them to teammates.
    /// A person with no readable footage here is counted and left alone.
    func saveAllAvatars() {
        let generation = profileGeneration
        let profile = activeProfile
        let folder = PersonAvatarStore.folder(profileID: profile.profileID, name: profile.profileName)
        let everyone = people
        jobs.start(.saveAvatars, title: "Save avatars — \(everyone.count) people", project: activeProject,
                   profileGeneration: generation, subjectID: "all") { [self] log in
            var saved = 0, kept = 0, noFootage = 0, teammatePick = 0
            // Also when stopped partway: placeholders pick up what was saved.
            defer {
                if saved > 0, generation == profileGeneration {
                    NotificationCenter.default.post(name: PersonAvatarStore.arrived, object: nil)
                }
            }
            for (index, listed) in everyone.enumerated() {
                try Task.checkCancellation()
                guard generation == profileGeneration else { throw CancellationError() }
                // The record as it is now: a frame picked while this pass runs must not be undone.
                guard let person = people.first(where: { $0.id == listed.id }) else { continue }
                let version = personPortraitVersions[person.id, default: 0]
                guard let url = PersonAvatarStore.url(folder: folder, key: person.key) else { continue }
                let signature = PersonAvatarStore.signature(avatarVideoID: person.avatarVideoID, avatarTime: person.avatarTime,
                                                            avatarBoxJSON: person.avatarBoxJSON)
                let existing = await PersonAvatarStore.read(url)
                let choice = PersonAvatarStore.choice(onDisk: existing != nil, stored: existing?.signature, signature: signature,
                                                      changedThisSession: portraitChangedSinceSave(person.id))
                if choice == .disk {
                    kept += 1
                } else if let cropped = await PersonFaceAvatar.crop(person: person, store: self) {
                    guard generation == profileGeneration else { throw CancellationError() }
                    let now = people.first { $0.id == person.id }
                    let unchanged = now.map { PersonAvatarStore.signature(avatarVideoID: $0.avatarVideoID, avatarTime: $0.avatarTime,
                                                                          avatarBoxJSON: $0.avatarBoxJSON) } == signature
                    if !cropped.exact {
                        // The picked frame's video is not here; a stand-in is never saved over it.
                        if existing != nil { teammatePick += 1 } else { noFootage += 1 }
                    } else if unchanged, let cg = cropped.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                              try await PersonAvatarStore.save(cg, to: url, signature: signature) {
                        personPortraitSavedVersions[person.id] = version
                        saved += 1
                    }
                } else {
                    noFootage += 1
                }
                log("Avatars: \(index + 1) of \(everyone.count) — \(person.displayName)")
            }
            log("Avatars: \(saved) saved, \(kept + teammatePick) already saved"
                + (noFootage > 0 ? ", \(noFootage) with no footage on this Mac to crop from" : ""))
            return nil
        }
    }
}
