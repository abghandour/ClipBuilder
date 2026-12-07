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
    ]

    static let teamFolderKeys = ["team_drive_folder_id", "team_drive_folder_name"]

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

    /// Apply remote fields and replay only edits made since the cycle began.
    /// Recurse into objects so edits to separate pacing/style fields coexist.
    static func merging(_ json: String?, into profile: BrandProfile, baseline: String) throws -> BrandProfile {
        // A remote tombstone removes the document, not this Mac's profile.
        // Adopt the local copy so completion can clear the gate and re-seed it.
        guard let json else { return profile }
        let decoder = JSONDecoder()
        let remote = try decoder.decode(SyncJSON.self, from: Data(json.utf8))
        let base = try decoder.decode(SyncJSON.self, from: Data(baseline.utf8))
        let current = try decoder.decode(SyncJSON.self, from: Data(encode(profile).utf8))
        var merged = merge(remote: remote, current: current, baseline: base) ?? .object([:])
        // The starter set only moves up, whichever side changed what: a
        // lower one would give back starters the team deleted.
        if case .object(var fields) = merged, case .object(let local) = current {
            let mergedVersion = fields["starters_version"].flatMap(intValue) ?? 0
            if let localVersion = local["starters_version"].flatMap(intValue), localVersion > mergedVersion {
                fields["starters_version"] = local["starters_version"]
            }
            // A document from an app without recipes leaves the key out; a
            // client that has them writes [] to delete them all, never nothing.
            if fields["video_recipes"] == nil || fields["video_recipes"] == .null, case .array? = local["video_recipes"] {
                fields["video_recipes"] = local["video_recipes"]
            }
            merged = .object(fields)
        }
        return try applying(String(decoding: JSONEncoder().encode(merged), as: UTF8.self), to: profile)
    }

    private static func merge(remote: SyncJSON?, current: SyncJSON?, baseline: SyncJSON?) -> SyncJSON? {
        guard current != baseline else { return remote }
        if case .object(let current) = current, case .object(let baseline) = baseline {
            var result: [String: SyncJSON] = [:]
            if case .object(let fields) = remote { result = fields }
            for key in Set(current.keys).union(baseline.keys) where current[key] != baseline[key] {
                switch key {
                case "express_presets", "wizard_presets":
                    result[key] = mergeNamedList(remote: result[key], current: current[key], baseline: baseline[key])
                case "video_recipes":
                    result[key] = mergeNamedList(remote: result[key], current: current[key], baseline: baseline[key], identity: "id")
                case "starters_version":
                    // Seeded anywhere, seeded everywhere: the higher set wins.
                    let remote = result[key].flatMap(Self.intValue) ?? 0, local = current[key].flatMap(Self.intValue) ?? 0
                    result[key] = remote >= local ? result[key] : current[key]
                default:
                    result[key] = merge(remote: result[key], current: current[key], baseline: baseline[key])
                }
            }
            // The team upload folder's id and name describe one choice: a local
            // change to either carries both, so the name never names another folder.
            if teamFolderKeys.contains(where: { current[$0] != baseline[$0] }) {
                for key in teamFolderKeys { result[key] = current[key] ?? .null }
            }
            return .object(result)
        }
        return current
    }

    /// Lists of named entries (Express presets) merge per entry, keyed by
    /// name: a local add or edit wins for that name, a local delete removes
    /// the entry unless the other side changed it, and everything the other
    /// side added or edited survives. The whole list never replaces itself.
    /// Recipes merge the same way, keyed by `id` so a rename is an edit.
    static func mergeNamedList(remote: SyncJSON?, current: SyncJSON?, baseline: SyncJSON?,
                               identity: String = "name") -> SyncJSON? {
        guard let remote else { return current }
        func entries(_ value: SyncJSON?) -> [(key: String, value: SyncJSON)] {
            guard case .array(let items) = value else { return [] }
            return items.compactMap { item in
                guard case .object(let fields) = item, case .string(let name)? = fields[identity] else { return nil }
                return (name.lowercased(), item)
            }
        }
        var merged: [(key: String, value: SyncJSON)] = entries(remote)
        let local = Dictionary(entries(current), uniquingKeysWith: { first, _ in first })
        let base = Dictionary(entries(baseline), uniquingKeysWith: { first, _ in first })
        for key in Set(local.keys).union(base.keys) where local[key] != base[key] {
            if let edited = local[key] {
                if let index = merged.firstIndex(where: { $0.key == key }) { merged[index].value = edited }
                else { merged.append((key, edited)) }
            } else if let index = merged.firstIndex(where: { $0.key == key }), merged[index].value == base[key] {
                merged.remove(at: index)
            }
        }
        func name(_ entry: SyncJSON) -> String {
            if case .object(let fields) = entry, case .string(let name)? = fields["name"] { return name }
            return ""
        }
        return .array(merged.map(\.value).sorted { name($0).localizedCaseInsensitiveCompare(name($1)) == .orderedAscending })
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
        return state
    }

    /// This durable gate remains closed across Stop, errors and relaunch. The
    /// store saves the merged document before acknowledging adoption below.
    func beginSyncProfileAdoption(fallback: String? = nil) throws {
        guard let baseline = try syncedProfileDocument() ?? fallback else { return }
        try connection.execute("INSERT OR IGNORE INTO sync_profile_adoption(id, baseline_json) VALUES (1, ?)", [.text(baseline)])
    }

    func syncProfileAdoption() throws -> (document: String?, baseline: String)? {
        guard let baseline = try connection.query("SELECT baseline_json FROM sync_profile_adoption WHERE id = 1").first?["baseline_json"]?.stringValue else { return nil }
        return (try syncedProfileDocument(), baseline)
    }

    /// Call only after the store's profile file was saved successfully.
    func completeSyncProfileAdoption(_ savedProfile: BrandProfile) throws {
        try connection.transaction {
            try connection.execute("DELETE FROM sync_profile_adoption")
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
        if try initialSyncPending(),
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
        // Every adoption baseline below (a v26 join above predates recipes):
        // before this Mac has the team's recipes, it
        // leaves its own out, so recipes saved here first merge in as additions.
        var adoptionFields = fields
        if profile.videoRecipes == nil || profile.startersVersion == nil {
            adoptionFields.removeValue(forKey: "video_recipes")
            adoptionFields.removeValue(forKey: "starters_version")
        }
        let adoptionBaseline = String(decoding: try JSONEncoder().encode(adoptionFields), as: UTF8.self)
        if let previous = try syncedProfileDocument() {
            let saved = try JSONDecoder().decode(SyncMapping.WireRow.self, from: Data(previous.utf8))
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

    func syncedProfileDocument() throws -> String? {
        try connection.query("SELECT document_json FROM profile_documents LIMIT 1").first?["document_json"]?.stringValue
    }
}
