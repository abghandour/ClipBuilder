import Foundation

/// Every recipe dubs and lip-syncs into the project's languages
/// (docs/Dub-All-Recipes-Plan.md): the one-time pass over a profile's
/// recipes, and the app's dub defaults set once on this Mac.
extension AppStore {
    /// The dub languages written into a recipe for builds that do not follow
    /// the project: the profile's list, else the app default.
    var profileRecipeDubSnapshot: [String] {
        LanguageTarget.defaultDubLanguages(project: nil, profileDubLanguages: editingDefaults.footage.profileDubLanguages)
    }

    /// The one-time pass over the open profile's recipes: each one dubs into
    /// the project's languages with lip sync, one version up, and the
    /// profile's dub engine becomes ElevenLabs. Recorded in the profile
    /// (`recipeDubsVersion`), which rides the team's profile document, so it
    /// runs once per profile, on whichever Mac opens it first.
    ///
    /// A team profile runs it only after this Mac pulled the team's document
    /// in a completed sync this session (`TeamSyncState.pulledProfileID`),
    /// with no sync, join or adoption open and the team's editing defaults
    /// taken, and only on recipes at the version the team's document has:
    /// it never starts from a stale copy, so it never writes this Mac's
    /// older recipes or settings over the team's. A pass the team already
    /// had is taken from its document instead.
    func ensureRecipeDubs() async {
        let profileName = activeProfile.profileName
        let generation = profileGeneration
        func due() -> Bool {
            generation == profileGeneration && activeProfile.profileName == profileName
                && (activeProfile.recipeDubsVersion ?? 0) < RecipeDubAll.version
                && activeProfile.videoRecipes != nil && videoRecipesReady
        }
        guard due() else { return }
        let team = activeProfile.teamID != nil
        var teamVersions: [String: Int]?
        if team {
            let profileID = activeProfile.profileID
            func pulled() -> Bool { profileID != nil && teamSync.pulledProfileID == profileID && !teamSync.syncing }
            guard pulled(), let database, let state = try? await database.recipeDubsState() else { return }
            guard due(), pulled(), activeProfile.profileID == profileID else { return }
            guard RecipeDubAll.teamPassMayRun(blocked: state.blocked, hasEditing: activeProfile.editing != nil,
                                              teamHasEditing: state.teamHasEditing) else { return }
            if let version = state.version, version >= RecipeDubAll.version {
                // Done on another Mac: its recipes come with the team's document.
                // Saved first, as below: a failed save leaves it to take again.
                var updated = activeProfile
                updated.recipeDubsVersion = version
                do { try ProfileStore.save(updated) } catch {
                    logEvent("dub", "Recipes: the team's dub pass could not be saved (\(error.localizedDescription)); it is taken again later")
                    return
                }
                activeProfile = updated
                _ = saveActiveProfile()
                return
            }
            // Nil when the team's document has no recipes yet (a team synced
            // before 1.173 that this Mac's migration just gave recipes): no
            // teammate's copy can be overwritten, so every recipe is passed.
            // An empty map would skip them all and still mark the pass done.
            teamVersions = state.teamRecipeVersions
        }
        let result = RecipeDubAll.migrated(videoRecipes, snapshot: profileRecipeDubSnapshot, now: Date(),
                                           teamVersions: teamVersions)
        var updated = activeProfile
        updated.videoRecipes = VideoRecipes.sorted(result.recipes)
        // The profile's dub voices: ElevenLabs. On a team profile the
        // editing defaults are the team's here (taken above), or the team
        // has none yet and these seed them, as a first save would.
        var editing = editingDefaults
        editing.footage.dubEngine = DubVoiceEngine.elevenLabs.rawValue
        updated.editing = editing
        updated.recipeDubsVersion = RecipeDubAll.version
        // Saved before it is the open profile: a failed save leaves the
        // pass to run again, not marked done on a profile that is not.
        do { try ProfileStore.save(updated) } catch {
            logEvent("dub", "Recipes: the dub pass could not be saved (\(error.localizedDescription)); it runs again later")
            return
        }
        activeProfile = updated
        recipesRevision += 1
        _ = saveActiveProfile()
        for id in result.changed { RecipeSnapshotCache.shared.forget(recipeID: id) }
        let skipped = result.recipes.count - result.changed.count
        logEvent("dub", "Recipes: \(result.changed.count) of \(result.recipes.count) now dub into the project's languages with lip sync"
            + (skipped > 0 ? " (\(skipped) left as they were: already set, muting their sound, or changed here since the last sync)" : "")
            + "; dub voices are ElevenLabs")
        // Upload it at once: a teammate's profile edit uploaded first
        // would replace it whole (Profile sync rule), and the pass would
        // run again on their copy.
        if team { teamSync.requestSync() }
    }

    /// Once on this Mac: lip sync with Sync 3, and dubs with ElevenLabs'
    /// Eleven v4 when the account offers it. Settings can change both after.
    func applyDubDefaultsAtLaunch() {
        guard !BugReporting.isTestHost else { return }
        applyDubDefaults()
    }

    /// The dub defaults this Mac has not had yet. Lip sync is set at once
    /// (nothing to wait for, so no Settings edit can be overwritten). The
    /// ElevenLabs model waits for the keychain and the account's model
    /// list, off the main actor, one check at a time; it is stamped only
    /// when the account answered, so no key, offline or an error asks
    /// again on the next launch or when a key is saved in Settings. A model
    /// picked in Settings while the check waited is kept.
    ///
    /// `account`: what the caller already read of the account (Settings
    /// lists the models when a key is saved), so it is not asked twice.
    func applyDubDefaults(account known: DubDefaults.Account? = nil) {
        if (settings.ai.dubDefaultsVersion ?? 0) < DubDefaults.version {
            var lipSync = settings.ai.lipSync ?? LipSyncSettings()
            lipSync.model = LipSync.Model.sync3.rawValue
            settings.ai.lipSync = lipSync
            settings.ai.dubDefaultsVersion = DubDefaults.version
            saveSettings()
            logEvent("dub", "Lip sync now uses Sync 3.")
        }
        guard (settings.ai.elevenLabsDefaultsVersion ?? 0) < DubDefaults.elevenLabsVersion else { return }
        guard !applyingDubDefaults else {
            // A key saved while an older check waits: that check's answer
            // is for the old key, so it is dropped and this one runs after.
            applyDubDefaultsQueued = true
            queuedDubAccount = known
            return
        }
        applyingDubDefaults = true
        let startedFrom = settings.ai.elevenLabs?.model ?? ElevenLabsSettings().model
        Task {
            defer {
                applyingDubDefaults = false
                if applyDubDefaultsQueued {
                    let next = queuedDubAccount
                    applyDubDefaultsQueued = false
                    queuedDubAccount = nil
                    applyDubDefaults(account: next)
                }
            }
            // The keychain and the account's models: off the main actor.
            let account: DubDefaults.Account
            if let known { account = known } else {
                account = await Task.detached(priority: .utility) { () -> DubDefaults.Account in
                    let stored: String?
                    do { stored = try ElevenLabsKeychain().read() } catch {
                        return .unavailable("the keychain could not be read")
                    }
                    guard let key = stored, !key.isEmpty else { return .noKey }
                    do { return .models(try await ElevenLabsClient(apiKey: key).speechModels()) }
                    catch { return DubDefaults.account(after: error) }
                }.value
            }
            // Superseded by a newer key's check (it runs from the defer).
            guard !applyDubDefaultsQueued else { return }
            guard (settings.ai.elevenLabsDefaultsVersion ?? 0) < DubDefaults.elevenLabsVersion else { return }
            let now = settings.ai.elevenLabs?.model ?? ElevenLabsSettings().model
            let choice = DubDefaults.elevenLabsModel(current: now, account: account)
            guard choice.settled else {
                logEvent("dub", choice.reason ?? "The ElevenLabs model is checked again later.")
                return
            }
            if let model = DubDefaults.modelToSave(choice: choice, startedFrom: startedFrom, now: now) {
                var elevenLabs = settings.ai.elevenLabs ?? ElevenLabsSettings()
                elevenLabs.model = model
                settings.ai.elevenLabs = elevenLabs
            }
            settings.ai.elevenLabsDefaultsVersion = DubDefaults.elevenLabsVersion
            saveSettings()
            NotificationCenter.default.post(name: ElevenLabsVoices.settingsChanged, object: nil)
            if now != startedFrom {
                logEvent("dub", "Dubs stay on \(now): it was chosen in Settings while Eleven v4 was being checked.")
            } else {
                logEvent("dub", choice.reason ?? "Dubs now use ElevenLabs Eleven v4.")
            }
        }
    }
}
