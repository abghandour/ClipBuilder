import Foundation

/// Translations and dub takes in a transcript's own spoken language (a
/// pt-BR "translation" or dub of a pt video, left by dub runs before
/// 2026-12-15) are deleted once the profile's database is open
/// (SameLanguageTranslations).
extension AppStore {
    /// Runs at launch, on every profile open and after each sync: the check
    /// is one query per table on the Database actor, and a teammate's older
    /// build can still send such rows. A team profile waits for a completed
    /// sync this session (`TeamSyncState.pulledProfileID`), as
    /// `ensureRecipeDubs` does, so the tombstones it queues go out against
    /// the team's copy.
    func removeSameLanguageTranslations() async {
        guard let database else { return }
        let generation = profileGeneration
        let profileName = activeProfile.profileName
        if activeProfile.teamID != nil {
            let profileID = activeProfile.profileID
            guard profileID != nil, teamSync.pulledProfileID == profileID, !teamSync.syncing else { return }
        }
        // Takes the Builder may still play though no saved timeline names
        // them yet: the open document and its autosave. Only ever a reason
        // to keep a take, never to delete one.
        let open = Self.dubTakeIDs(builder.document)
        let autosaved = await Task.detached(priority: .utility) {
            BuilderStateStore.load(profileName: profileName).map(AppStore.dubTakeIDs) ?? []
        }.value
        let removed: [Database.RemovedSameLanguageTranslation]
        let takes: [Database.RemovedSameLanguageDubTakes]
        do {
            removed = try await database.removeSameLanguageTranslations()
            takes = try await database.removeSameLanguageDubTakes(keepingTakeIDs: open.union(autosaved))
        } catch {
            logEvent("transcript", "Same-language translations and dubs could not be checked: \(error.localizedDescription)")
            return
        }
        guard generation == profileGeneration else { return }
        if !removed.isEmpty {
            let rows = removed.reduce(0) { $0 + $1.rows }
            let files = removed.map { "\($0.filename) (\($0.language) of \($0.spoken): \($0.rows) rows"
                + ($0.reviews > 0 ? ", \($0.reviews) reviews" : "") + ")" }
            logEvent("transcript", "Removed \(rows) translation rows into the spoken language: " + files.joined(separator: "; "))
            // Every reader already hid these rows (fetchTranscripts), so no
            // screen or cached run changes; only review states are re-read.
            transcriptReviewsVersion &+= 1
        }
        if !takes.isEmpty {
            let count = takes.reduce(0) { $0 + $1.takes }
            let detail = takes.map { entry in
                var parts = ["\(entry.takes) takes", "\(entry.filesRemoved) audio files"]
                if entry.speakerOverrides > 0 { parts.append("\(entry.speakerOverrides) speaker choices") }
                if entry.keptReferenced > 0 { parts.append("\(entry.keptReferenced) kept: a saved timeline still uses them") }
                return "\(entry.filename) (\(entry.language) of \(entry.spoken): " + parts.joined(separator: ", ") + ")"
            }
            logEvent("dub", "Removed \(count) dub takes in the spoken language: " + detail.joined(separator: "; "))
        }
    }

    nonisolated static func dubTakeIDs(_ document: TimelineDocument) -> Set<String> {
        Set((document.dubLines ?? []).compactMap(\.takeID))
    }
}
