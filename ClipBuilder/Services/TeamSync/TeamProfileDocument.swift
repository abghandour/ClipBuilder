import Foundation

/// Explicit JSON projection. Machine paths, local publishing choices, Drive
/// preferences and exemplar files never enter the shared profile document.
nonisolated enum TeamProfileDocument {
    static func intValue(_ value: SyncJSON) -> Int? {
        if case .number(let number) = value { return NSDecimalNumber(decimal: number).intValue }
        return nil
    }

    static let keys: Set<String> = [
        "brand_name", "content_domain", "tag_schema", "socials", "hashtags", "captions",
        "text_styles", "caption_styles", "tag_style", "tag_styles", "accent_color", "tagline", "caption_languages",
        "default_pacing", "default_music_volume", "use_learned_editing_defaults", "learned_hook_style",
        "learned_layout_preference", "taste_rubric", "taste_categories", "house_style", "critic_brief_use",
        "editing", "ai_routing", "default_render_settings", "buzz_sources", "buzz_extra_sources", "mini_instructions", "express_presets",
        "wizard_presets", "team_drive_folder_id", "team_drive_folder_name", "video_recipes", "starters_version",
        "default_speaker_key", "recipe_dubs_version", "dub_words",
    ]

    /// Keys added to the document by later builds. A profile from before
    /// one of them has none until it takes the team's (`saveSyncProfile`
    /// opens an adoption for that), so a profile without one is not an
    /// edit that clears it.
    static let laterKeys: Set<String> = [
        "editing", "express_presets", "wizard_presets", "video_recipes", "starters_version",
        "recipe_dubs_version", "team_drive_folder_id", "team_drive_folder_name", "dub_words",
    ]

    static func encode(_ profile: BrandProfile) throws -> String {
        let full = try JSONDecoder().decode(SyncMapping.WireRow.self, from: JSONEncoder().encode(profile))
        var shared = full.filter { keys.contains($0.key) }
        if case .array(let categories) = shared["taste_categories"] {
            shared["taste_categories"] = .array(categories.map { category in
                guard case .object(var fields) = category else { return category }
                fields["exemplar_frames"] = .array([])
                return .object(fields)
            })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(SyncMapping.portableJSON(.object(shared))), as: UTF8.self)
    }

    static func applying(_ json: String, to profile: BrandProfile) throws -> BrandProfile {
        let shared = try JSONDecoder().decode(SyncMapping.WireRow.self, from: Data(json.utf8))
        var full = try JSONDecoder().decode(SyncMapping.WireRow.self, from: JSONEncoder().encode(profile))
        for key in keys {
            full[key] = shared[key].map { SyncMapping.applyingPortableJSON($0, to: full[key]) }
        }
        var result = try JSONDecoder().decode(BrandProfile.self, from: JSONEncoder().encode(full))
        for index in result.tasteCategories.indices {
            result.tasteCategories[index].exemplarFrames = profile.tasteCategories.first {
                $0.key == result.tasteCategories[index].key
            }?.exemplarFrames ?? []
        }
        return result
    }

    /// The team's words, then this Mac's for terms the team has none for.
    private static func joinedWords(team: SyncJSON?, own: SyncJSON?) -> SyncJSON? {
        guard case .array(let team)? = team, case .array(let own)? = own else { return team }
        func term(_ word: SyncJSON) -> String? {
            guard case .object(let fields) = word else { return nil }
            return fields["term"]?.string.map(DubWord.plain)
        }
        let known = Set(team.compactMap(term))
        return .array(team + own.filter { term($0).map { !known.contains($0) } ?? false })
    }

    /// What adopting the synced document gave: the profile to save, and
    /// whether this Mac's own unsent edits were replaced by a teammate's
    /// newer document (the user is told, so they can redo them).
    struct Adoption {
        var profile: BrandProfile
        var replacedLocalEdits = false
    }

    /// The profile after a sync: the synced document (`json`) whole, or
    /// this Mac's profile whole, never a mix of the two
    /// (docs/Dub-All-Recipes-Plan.md, Profile sync rule). `baseline` is the
    /// document as it was when the adoption opened (the cycle's start, or
    /// the save that met a key this profile lacks).
    ///
    /// - No edit here since the baseline: the synced document.
    /// - Edits here and the document unchanged since the baseline: this
    ///   Mac's profile (its save queues the edits for the next upload).
    /// - Both changed: the synced document, and `replacedLocalEdits`.
    ///
    /// Keys from later builds the profile lacks (`laterKeys`) while the
    /// baseline has them are not edits, and are taken from the document;
    /// a key the document added since the baseline is a teammate's edit
    /// like any other. Keys this build does not know count too, so a newer
    /// build's edit is never kept beside this Mac's. Unless joining,
    /// a document from a build without recipes (no `video_recipes` key, a
    /// lower `starters_version`) keeps this Mac's recipes and starter set.
    /// Joining (the first pull of the team's document into a profile made
    /// here) takes the team's document as it is, so nothing of this
    /// profile's own (a recipe pass, a starter set) is stamped onto it.
    static func adopting(_ json: String?, into profile: BrandProfile, baseline: String,
                         joining: Bool = false) throws -> Adoption {
        // A remote tombstone removes the document, not this Mac's profile.
        // Adopt the local copy so completion can clear the gate and re-seed it.
        guard let json else { return Adoption(profile: profile) }
        let decoder = JSONDecoder()
        let document = try decoder.decode(SyncMapping.WireRow.self, from: Data(json.utf8))
        let base = try decoder.decode(SyncMapping.WireRow.self, from: Data(baseline.utf8))
        let current = try decoder.decode(SyncMapping.WireRow.self, from: Data(encode(profile).utf8))
        func absent(_ value: SyncJSON?) -> Bool { value == nil || value == .null }
        // Keys this profile lacks only because its build predates them,
        // while the copy last seen has them: not edits here. Filling them
        // from the document cannot mix two Macs' edits, because it happens
        // only when the document still equals that copy (below).
        var notHere: Set<String> = joining ? [] : laterKeys.filter { absent(current[$0]) && !absent(base[$0]) }
        // The team folder's id and name are one choice: taken together or not at all.
        let folder: Set<String> = ["team_drive_folder_id", "team_drive_folder_name"]
        if folder.contains(where: { !absent(current[$0]) }) { notHere.subtract(folder) }
        // Dub Words kept on this Mac before they were shared, while a teammate
        // shared theirs: not an edit that fights the team's, both are kept.
        let sharesFirstWords = absent(base["dub_words"]) && !absent(current["dub_words"]) && !absent(document["dub_words"])
        if sharesFirstWords { notHere.insert("dub_words") }
        // Edits here: only the keys this build writes, less those above.
        let editedHere = keys.contains { key in
            !notHere.contains(key) && (current[key] ?? .null) != (base[key] ?? .null)
        }
        // The document moved on: every key, including the later builds'
        // ones and keys this build does not know (a newer build's).
        let editedThere = Set(document.keys).union(base.keys).contains { key in
            (document[key] ?? .null) != (base[key] ?? .null)
        }
        var taken: SyncMapping.WireRow
        var replaced = false
        if !editedHere {
            taken = document
        } else if !editedThere {
            taken = current
            // The document equals the copy last seen, so these are that
            // copy's values, not a teammate's edit.
            for key in notHere { taken[key] = document[key] }
            // Recipes saved here before the team's arrived stay, next to
            // the team's (as `ensureVideoRecipes` adds them).
            if notHere.contains("starters_version"), !notHere.contains("video_recipes"),
               case .array(let team)? = document["video_recipes"], case .array(let local)? = current["video_recipes"] {
                func id(_ entry: SyncJSON) -> String? {
                    if case .object(let fields) = entry { return fields["id"]?.string }
                    return nil
                }
                let ids = Set(team.compactMap(id))
                taken["video_recipes"] = .array(team + local.filter { id($0).map { !ids.contains($0) } ?? false })
            }
        } else {
            taken = document
            replaced = true
        }
        // A build without Dub Words leaves the key out; a list emptied here
        // or by a teammate is [], never nothing.
        if absent(taken["dub_words"]) { taken["dub_words"] = current["dub_words"] }
        else if sharesFirstWords { taken["dub_words"] = joinedWords(team: document["dub_words"], own: current["dub_words"]) }
        if !joining {
            // A document from a build without recipes leaves the key out; a
            // build with them writes [] to delete them all, never nothing.
            // The recipe dub pass goes with the recipes it ran on: without
            // it `ensureRecipeDubs` would run again over recipes the user
            // has since turned Dub off on.
            if absent(taken["video_recipes"]), case .array? = current["video_recipes"] {
                taken["video_recipes"] = current["video_recipes"]
                if !absent(current["recipe_dubs_version"]) { taken["recipe_dubs_version"] = current["recipe_dubs_version"] }
            }
            // The starter set only moves up: a lower one would give back
            // starters the team deleted.
            if let mine = current["starters_version"].flatMap(intValue),
               mine > (taken["starters_version"].flatMap(intValue) ?? 0) {
                taken["starters_version"] = current["starters_version"]
            }
        }
        let merged = String(decoding: try JSONEncoder().encode(taken), as: UTF8.self)
        return Adoption(profile: try applying(merged, to: profile), replacedLocalEdits: replaced)
    }
}

extension Database {
    /// Read the bootstrap gate and document together before a profile save
    /// considers seeding. A null key also counts as present.
    func canSeedProfileEditingDefaults() throws -> Bool {
        guard try !initialSyncPending() else { return false }
        guard let document = try syncedProfileDocument() else { return true }
        let fields = try JSONDecoder().decode(SyncMapping.WireRow.self, from: Data(document.utf8))
        return fields["editing"] == nil
    }

    /// What the team's synced document says about recipes, for
    /// `ensureVideoRecipes`: blocked while a join or adoption is open, else
    /// the document's recipes and starter set (nil when it has none).
    struct VideoRecipeSeedState: Sendable {
        var blocked = false
        var recipes: [VideoRecipe]?
        var startersVersion: Int?
        /// The recipe dub pass the document already had: taken with its recipes.
        var recipeDubsVersion: Int?
    }

    func videoRecipeSeedState(startersVersion: Int) throws -> VideoRecipeSeedState {
        guard try !initialSyncPending() else { return VideoRecipeSeedState(blocked: true) }
        guard try connection.query("SELECT 1 FROM sync_profile_adoption").isEmpty else { return VideoRecipeSeedState(blocked: true) }
        guard let document = try syncedProfileDocument() else { return VideoRecipeSeedState() }
        let fields = try JSONDecoder().decode(SyncMapping.WireRow.self, from: Data(document.utf8))
        var state = VideoRecipeSeedState()
        if let recipes = fields["video_recipes"], recipes != .null {
            // Recipes this build cannot read are still the team's: touch nothing.
            guard let decoded = try? JSONDecoder().decode([VideoRecipe].self, from: JSONEncoder().encode(recipes)) else {
                return VideoRecipeSeedState(blocked: true)
            }
            state.recipes = decoded
        }
        state.startersVersion = fields["starters_version"].flatMap(TeamProfileDocument.intValue)
        state.recipeDubsVersion = fields["recipe_dubs_version"].flatMap(TeamProfileDocument.intValue)
        return state
    }

    /// Whether the one-time recipe dub pass may run now on a team profile,
    /// read from the team's document as this Mac last pulled it (the
    /// server's copy, not this Mac's waiting change). Blocked while a join
    /// or adoption is open, before this Mac has ever pulled the document,
    /// or while the team has editing defaults this Mac has not taken yet.
    struct RecipeDubsState: Sendable {
        var blocked = false
        /// The pass the team (or this Mac's document) already had.
        var version: Int?
        /// Each of the team's recipes' version, by id; nil when the team's
        /// document has no recipes key.
        var teamRecipeVersions: [String: Int]?
        /// The team's document carries editing defaults.
        var teamHasEditing = false
    }

    func recipeDubsState() throws -> RecipeDubsState {
        guard try !initialSyncPending() else { return RecipeDubsState(blocked: true) }
        guard try connection.query("SELECT 1 FROM sync_profile_adoption").isEmpty else { return RecipeDubsState(blocked: true) }
        let decoder = JSONDecoder()
        guard let wire = try connection.query("SELECT wire_json FROM sync_wire_rows WHERE \"table\" = 'profile_documents' LIMIT 1")
                .first?["wire_json"]?.stringValue,
              let row = try? decoder.decode(SyncMapping.WireRow.self, from: Data(wire.utf8)),
              !SyncMapping.isDeleted(row), let teamJSON = row["document_json"]?.string,
              let team = try? decoder.decode(SyncMapping.WireRow.self, from: Data(teamJSON.utf8))
        else { return RecipeDubsState(blocked: true) }
        var state = RecipeDubsState()
        let local = try syncedProfileDocument().flatMap { try? decoder.decode(SyncMapping.WireRow.self, from: Data($0.utf8)) }
        let versions = [team["recipe_dubs_version"], local?["recipe_dubs_version"]].compactMap { $0.flatMap(TeamProfileDocument.intValue) }
        state.version = versions.max()
        state.teamHasEditing = team["editing"] != nil && team["editing"] != .null
        if case .array(let recipes)? = team["video_recipes"] {
            var byID: [String: Int] = [:]
            for case .object(let fields) in recipes {
                guard let id = fields["id"]?.string, let version = fields["version"].flatMap(TeamProfileDocument.intValue) else { continue }
                byID[id] = version
            }
            state.teamRecipeVersions = byID
        }
        return state
    }

    /// This durable gate remains closed across Stop, errors and relaunch. The
    /// store saves the merged document before acknowledging adoption below.
    func beginSyncProfileAdoption(fallback: String? = nil) throws {
        guard let baseline = try syncedProfileDocument() ?? fallback else { return }
        try connection.execute("INSERT OR IGNORE INTO sync_profile_adoption(id, baseline_json) VALUES (1, ?)", [.text(baseline)])
    }

    /// `joining`: the document is the team's, pulled by a join into a
    /// profile made here (`TeamProfileDocument.adopting` takes it as it is).
    /// An open bootstrap on a profile that never completed an adoption is a
    /// join too: an older build stopped mid-join never wrote the flag, and
    /// the pull it already made is not made again. A bootstrap reopened on
    /// a member's profile (`seedFootageSync`) is not a join.
    func syncProfileAdoption() throws -> (document: String?, baseline: String, joining: Bool)? {
        guard let baseline = try connection.query("SELECT baseline_json FROM sync_profile_adoption WHERE id = 1").first?["baseline_json"]?.stringValue else { return nil }
        let joining = try profileSyncFlag(Self.joinedProfileFlag)
            || (initialSyncPending() && !profileSyncFlag(Self.memberProfileFlag))
        return (try syncedProfileDocument(), baseline, joining)
    }

    /// Call only after the store's profile file was saved successfully.
    /// `replacedLocalEdits`: the adoption replaced this Mac's unsent edits
    /// with a teammate's document. The notice is recorded with the adoption,
    /// so a Stop or failure later in the cycle cannot lose it.
    func completeSyncProfileAdoption(_ savedProfile: BrandProfile, replacedLocalEdits: Bool = false) throws {
        try connection.transaction {
            try connection.execute("DELETE FROM sync_profile_adoption")
            try setProfileSyncFlag(Self.joinedProfileFlag, false)
            try setProfileSyncFlag(Self.memberProfileFlag, true)
            // A pull that dropped this Mac's waiting change for a teammate's
            // document is told now that the profile really took it.
            if try replacedLocalEdits || profileSyncFlag(Self.pulledOverProfileFlag) {
                try setProfileSyncFlag(Self.replacedProfileFlag, true)
            }
            try setProfileSyncFlag(Self.pulledOverProfileFlag, false)
            try completeInitialSync()
            try saveSyncProfile(savedProfile)
        }
    }

    func saveSyncProfile(_ profile: BrandProfile) throws {
        guard let id = profile.profileID, let team = profile.teamID else { return }
        guard try syncScope() == SyncScope(teamID: team, profileID: id) else { throw SyncError.scopeMismatch }
        if try !connection.query("SELECT 1 FROM sync_profile_adoption").isEmpty { return }
        // An interrupted join may already have downloaded the shared document.
        // Do not replace it with the still-unadopted local UI snapshot on retry.
        // A bootstrap reopened on a member (`seedFootageSync`) is not a join:
        // its edits are saved and uploaded as usual.
        if try initialSyncPending(), try !profileSyncFlag(Self.memberProfileFlag),
           try !connection.query("SELECT 1 FROM sync_wire_rows WHERE \"table\" = 'profile_documents'").isEmpty {
            // A v26 interrupted join has no durable adoption baseline yet.
            // Its current local profile is the baseline, not the remote copy.
            try connection.execute("INSERT OR IGNORE INTO sync_profile_adoption(id, baseline_json) VALUES (1, ?)",
                                   [.text(TeamProfileDocument.encode(profile))])
            return
        }
        let current = try TeamProfileDocument.encode(profile)
        // Preserve fields added by a newer app inside the document as well as
        // at the top level of the wire row.
        var fields = try JSONDecoder().decode(SyncMapping.WireRow.self, from: Data(current.utf8))
        if let previous = try syncedProfileDocument() {
            let saved = try JSONDecoder().decode(SyncMapping.WireRow.self, from: Data(previous.utf8))
            // Every adoption below is measured against the synced document
            // as it is, never this save's profile: an edit made here before
            // the next sync is then an edit, kept unless the team's document
            // moved on meanwhile (`TeamProfileDocument.adopting`).
            let adoptionBaseline = previous
            // An older client preserved editing in the wire document but
            // could not apply it to BrandProfile. Adopt it before uploading;
            // otherwise this upgraded Mac would delete the team's policy.
            if profile.editing == nil, saved["editing"] != nil, saved["editing"] != .null {
                try connection.execute("INSERT OR IGNORE INTO sync_profile_adoption(id, baseline_json) VALUES (1, ?)",
                                       [.text(adoptionBaseline)])
                return
            }
            // Same for Express presets: a 1.103-or-older client carried the
            // team's presets through as an unknown key; adopt before uploading.
            if profile.expressPresets == nil, saved["express_presets"] != nil, saved["express_presets"] != .null {
                try connection.execute("INSERT OR IGNORE INTO sync_profile_adoption(id, baseline_json) VALUES (1, ?)",
                                       [.text(adoptionBaseline)])
                return
            }
            // And the Wizard presets added in 1.108.
            if profile.wizardPresets == nil, saved["wizard_presets"] != nil, saved["wizard_presets"] != .null {
                try connection.execute("INSERT OR IGNORE INTO sync_profile_adoption(id, baseline_json) VALUES (1, ?)",
                                       [.text(adoptionBaseline)])
                return
            }
            // And the video recipes added in 1.173. A Mac that saved a recipe
            // before taking the team's has recipes but no starter set yet.
            if profile.videoRecipes == nil || profile.startersVersion == nil,
               (saved["video_recipes"] != nil && saved["video_recipes"] != .null)
                || (saved["starters_version"] != nil && saved["starters_version"] != .null) {
                try connection.execute("INSERT OR IGNORE INTO sync_profile_adoption(id, baseline_json) VALUES (1, ?)",
                                       [.text(adoptionBaseline)])
                return
            }
            // And the recipe dub pass (docs/Dub-All-Recipes-Plan.md): a Mac
            // that synced the team's pass on an older build kept it only in
            // this document. Uploading without it would let every Mac run
            // the pass again over the team's recipes.
            if profile.recipeDubsVersion == nil, saved["recipe_dubs_version"] != nil, saved["recipe_dubs_version"] != .null {
                try connection.execute("INSERT OR IGNORE INTO sync_profile_adoption(id, baseline_json) VALUES (1, ?)",
                                       [.text(adoptionBaseline)])
                return
            }
            // And the Dub Words, shared since 1.192.
            if profile.dubWords == nil, saved["dub_words"] != nil, saved["dub_words"] != .null {
                try connection.execute("INSERT OR IGNORE INTO sync_profile_adoption(id, baseline_json) VALUES (1, ?)",
                                       [.text(adoptionBaseline)])
                return
            }
            // And the team upload folder added in 1.137.
            if profile.teamDriveFolderID == nil, saved["team_drive_folder_id"] != nil, saved["team_drive_folder_id"] != .null {
                try connection.execute("INSERT OR IGNORE INTO sync_profile_adoption(id, baseline_json) VALUES (1, ?)",
                                       [.text(adoptionBaseline)])
                return
            }
            for (key, value) in saved where !TeamProfileDocument.keys.contains(key) { fields[key] = value }
        }
        let json = try SyncMapping.portableJSONString(.object(fields))
        try connection.execute("""
            INSERT INTO profile_documents(sync_id, document_json) VALUES (?, ?)
            ON CONFLICT(sync_id) DO UPDATE SET document_json = excluded.document_json
            WHERE document_json <> excluded.document_json
            """, [.text(id.uuidString.lowercased()), .text(json)])
    }

    nonisolated static let joinedProfileFlag = "joined"
    /// The user is still to be told that a teammate's document replaced
    /// this Mac's unsent change. Set only by a completed adoption.
    nonisolated static let replacedProfileFlag = "replaced"
    /// A pull dropped this Mac's waiting change for a teammate's newer
    /// document; the adoption that follows turns it into `replaced`.
    nonisolated static let pulledOverProfileFlag = "pulled_over"
    /// This Mac has adopted the team's document at least once since it
    /// attached (cleared by `detachSync`).
    nonisolated static let memberProfileFlag = "member"

    /// Durable notes about the profile document between a pull and the
    /// adoption or the status line that reads them. The table is made on
    /// first use, so no schema step is needed.
    func setProfileSyncFlag(_ name: String, _ on: Bool) throws {
        try connection.execute("CREATE TABLE IF NOT EXISTS sync_profile_flags (name TEXT PRIMARY KEY)")
        if on { try connection.execute("INSERT OR IGNORE INTO sync_profile_flags(name) VALUES (?)", [.text(name)]) }
        else { try connection.execute("DELETE FROM sync_profile_flags WHERE name = ?", [.text(name)]) }
    }

    func profileSyncFlag(_ name: String) throws -> Bool {
        try connection.execute("CREATE TABLE IF NOT EXISTS sync_profile_flags (name TEXT PRIMARY KEY)")
        return try !connection.query("SELECT 1 FROM sync_profile_flags WHERE name = ?", [.text(name)]).isEmpty
    }

    /// Whether an adoption replaced this Mac's unsent profile
    /// change with a teammate's newer document and the user has not been
    /// told yet. `clearProfileReplacedNotice` once they are.
    func profileReplacedNoticePending() throws -> Bool {
        // Never while an adoption is still open: the profile has not taken
        // the teammate's document yet.
        try connection.query("SELECT 1 FROM sync_profile_adoption").isEmpty
            && profileSyncFlag(Self.replacedProfileFlag)
    }

    func clearProfileReplacedNotice() throws {
        try setProfileSyncFlag(Self.replacedProfileFlag, false)
    }

    /// `profileReplacedNoticePending`, then cleared.
    func takeProfileReplacedNotice() throws -> Bool {
        guard try profileReplacedNoticePending() else { return false }
        try setProfileSyncFlag(Self.replacedProfileFlag, false)
        return true
    }

    func syncedProfileDocument() throws -> String? {
        try connection.query("SELECT document_json FROM profile_documents LIMIT 1").first?["document_json"]?.stringValue
    }
}
