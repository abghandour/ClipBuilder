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
    /// `ensureRecipeDubs` does, so the translation tombstones it queues go
    /// out against the team's copy. It never runs while a sync is under way
    /// or requested, and every step re-checks that the profile, its library
    /// and the task are still current (review13 #2).
    func removeSameLanguageTranslations() async {
        guard let database else { return }
        let generation = profileGeneration
        let profileName = activeProfile.profileName
        /// Same task, profile and library, and no sync running or about to.
        func current() -> Bool {
            guard !Task.isCancelled, generation == profileGeneration, activeProfile.profileName == profileName,
                  self.database === database else { return false }
            guard activeProfile.teamID != nil || teamSync.attaching else { return true }
            let profileID = activeProfile.profileID
            return profileID != nil && teamSync.pulledProfileID == profileID && !teamSync.cycleInFlight
        }
        guard current() else { return }
        // Takes the Builder may still play though no saved timeline names
        // them yet: its autosave, read off the main actor, and below the
        // open document and queued saves. Only ever a reason to keep a
        // take, never to delete one.
        let autosaved = await Task.detached(priority: .utility) {
            BuilderStateStore.load(profileName: profileName).map(AppStore.dubTakeIDs) ?? []
        }.value
        guard current() else { return }
        let removed: [Database.RemovedSameLanguageTranslation]
        do {
            removed = try await database.removeSameLanguageTranslations()
        } catch {
            logEvent("transcript", "Same-language translations could not be checked: \(error.localizedDescription)")
            return
        }
        if !removed.isEmpty, generation == profileGeneration {
            let rows = removed.reduce(0) { $0 + $1.rows }
            let files = removed.map { "\($0.filename) (\($0.language) of \($0.spoken): \($0.rows) rows"
                + ($0.reviews > 0 ? ", \($0.reviews) reviews" : "") + ")" }
            logEvent("transcript", "Removed \(rows) translation rows into the spoken language: " + files.joined(separator: "; "))
            // Every reader already hid these rows (fetchTranscripts), so no
            // screen or cached run changes; review states and the Sources
            // counts, which still included them, are re-read.
            transcriptReviewsVersion &+= 1
            if let counts = try? await database.fetchTranscriptCounts(), generation == profileGeneration,
               self.database === database {
                transcriptCounts = counts
            }
        }
        guard current() else { return }
        // Read right before the delete: a timeline opened or edited during
        // the awaits above is protected.
        var keep = Self.dubTakeIDs(builder.document).union(autosaved)
        let library = ObjectIdentifier(database)
        for (key, save) in pendingTimelineSaves where key.database == library {
            keep.formUnion(Self.dubTakeIDs(save.document))
        }
        let takes: [Database.RemovedSameLanguageDubTakes]
        do {
            takes = try await database.removeSameLanguageDubTakes(keepingTakeIDs: keep)
        } catch {
            logEvent("dub", "Same-language dub takes could not be checked: \(error.localizedDescription)")
            return
        }
        guard generation == profileGeneration else { return }
        // Kept takes alone are no news: they would be logged on every launch.
        if takes.contains(where: { $0.takes > 0 || $0.speakerOverrides > 0 || $0.filesRemoved > 0 }) {
            let count = takes.reduce(0) { $0 + $1.takes }
            let detail = takes.map { entry in
                var parts = ["\(entry.takes) takes", "\(entry.filesRemoved) audio files"]
                if entry.speakerOverrides > 0 { parts.append("\(entry.speakerOverrides) speaker choices") }
                if entry.keptReferenced > 0 { parts.append("\(entry.keptReferenced) kept: a saved timeline still uses them") }
                return "\(entry.filename) (\(entry.language) of \(entry.spoken): " + parts.joined(separator: ", ") + ")"
            }
            logEvent("dub", "Removed \(count) dub takes in the spoken language on this Mac: " + detail.joined(separator: "; "))
        }
    }

    nonisolated static func dubTakeIDs(_ document: TimelineDocument) -> Set<String> {
        Set((document.dubLines ?? []).compactMap(\.takeID))
    }
}
