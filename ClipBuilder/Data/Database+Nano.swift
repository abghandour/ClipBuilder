import Foundation

/// The AI Wizard's Nano tab: the reel being put together, per project and
/// source video, and the saved take the renderer makes its reel from.
/// Local to this Mac; Team Sync does not carry it.
extension Database {
    /// The saved reel; nil when none was ever saved for this video (a reel
    /// the user cleared is an empty list), nor when only its languages were
    /// picked, saved with JSON null for the clips.
    func nanoDraft(projectID: Int64, videoID: Int64) throws -> [NanoClip]? {
        guard let json = try connection.query("SELECT clips_json FROM neo_reels WHERE project_id = ? AND video_id = ?",
                                              [.integer(projectID), .integer(videoID)]).first?["clips_json"]?.stringValue else { return nil }
        return try JSONDecoder().decode([NanoClip]?.self, from: Data(json.utf8))
    }

    /// The languages left out of this reel in step 4; empty when none
    /// (or the reel was never saved).
    func nanoSkippedLanguages(projectID: Int64, videoID: Int64) throws -> Set<String> {
        guard let json = try connection.query("SELECT skipped_languages FROM neo_reels WHERE project_id = ? AND video_id = ?",
                                              [.integer(projectID), .integer(videoID)]).first?["skipped_languages"]?.stringValue,
              let keys = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) else { return [] }
        return Set(keys)
    }

    /// Saved beside the clips; a reel not begun stays so.
    func saveNanoSkippedLanguages(projectID: Int64, videoID: Int64, skipped: Set<String>) throws {
        let json = skipped.isEmpty ? nil : String(decoding: try JSONEncoder().encode(skipped.sorted()), as: UTF8.self)
        try connection.execute("""
            INSERT INTO neo_reels (project_id, video_id, clips_json, skipped_languages) VALUES (?, ?, 'null', ?)
            ON CONFLICT(project_id, video_id) DO UPDATE SET skipped_languages = excluded.skipped_languages,
                updated_at = datetime('now')
            """, [.integer(projectID), .integer(videoID), json.map { .text($0) } ?? .null])
    }

    /// The reel's added languages and each dub's own passages; empty for a
    /// reel saved before there were any.
    func nanoReelLanguages(projectID: Int64, videoID: Int64) throws -> NanoReelLanguages {
        guard let json = try connection.query("SELECT languages_json FROM neo_reels WHERE project_id = ? AND video_id = ?",
                                              [.integer(projectID), .integer(videoID)]).first?["languages_json"]?.stringValue
        else { return NanoReelLanguages() }
        return try JSONDecoder().decode(NanoReelLanguages.self, from: Data(json.utf8))
    }

    /// The passages and what the dubs do with them, written together.
    func saveNanoReel(projectID: Int64, videoID: Int64, clips: [NanoClip]?, languages: NanoReelLanguages) throws {
        try connection.transaction {
            try saveNeoDraft(projectID: projectID, videoID: videoID, clips: clips)
            let json = languages.isEmpty ? nil : String(decoding: try JSONEncoder().encode(languages), as: UTF8.self)
            try connection.execute("UPDATE neo_reels SET languages_json = ? WHERE project_id = ? AND video_id = ?",
                                   [json.map { .text($0) } ?? .null, .integer(projectID), .integer(videoID)])
        }
    }

    /// Nil clips: the reel is not begun, and what is saved stays.
    func saveNeoDraft(projectID: Int64, videoID: Int64, clips: [NanoClip]?) throws {
        guard let clips else {
            try connection.execute("INSERT INTO neo_reels (project_id, video_id, clips_json) VALUES (?, ?, 'null') ON CONFLICT(project_id, video_id) DO NOTHING",
                                   [.integer(projectID), .integer(videoID)])
            return
        }
        let json = String(decoding: try JSONEncoder().encode(clips), as: UTF8.self)
        try connection.execute("""
            INSERT INTO neo_reels (project_id, video_id, clips_json) VALUES (?, ?, ?)
            ON CONFLICT(project_id, video_id) DO UPDATE SET clips_json = excluded.clips_json, updated_at = datetime('now')
            """, [.integer(projectID), .integer(videoID), .text(json)])
    }

    /// The take the renderer makes this reel from, saved once per request: a
    /// rough cut rendered again reuses it. The renderer only takes saved
    /// takes, and the tag keeps this one out of the other wizards' lists.
    func nanoTake(_ request: NanoReelRequest, options: WizardStep1Options) throws -> WizardSelectionTake {
        try connection.transaction {
            if let saved = try fetchWizardSelections(projectID: request.projectID, miniBatch: request.tag).first,
               let take = try fetchWizardSelectionTakes(selectionID: saved.id).last { return take }
            let plan = try nanoPlan(request)
            var step1 = options
            step1.targetDurationSeconds = nil
            let id = try insertWizardSelection(projectID: request.projectID, name: request.title,
                recipe: options.formatPreset ?? "custom", step1Options: step1, miniBatch: request.tag)
            return try insertWizardSelectionTake(selectionID: id, plan: plan)
        }
    }

    /// The Full wizard's copy of a Nano reel (Open In › AI Wizard · Full): a
    /// saved selection it lists (no Nano tag) named `name`, whose Take 1 is
    /// the reel's plan, kept so Generate renders it. Returns the selection id.
    func nanoFullSelection(_ request: NanoReelRequest, name: String, options: WizardStep1Options) throws -> Int64 {
        try connection.transaction {
            let plan = try nanoPlan(request)
            var step1 = options
            step1.targetDurationSeconds = nil
            let id = try insertWizardSelection(projectID: request.projectID, name: name,
                recipe: options.formatPreset ?? "custom", step1Options: step1)
            let take = try insertWizardSelectionTake(selectionID: id, plan: plan)
            try connection.execute("UPDATE wizard_selections SET best_take_id = ?, edited_at = datetime('now') WHERE id = ?",
                                   [.integer(take.id), .integer(id)])
            return id
        }
    }

    /// The reel's plan, one scene per clip in reel order. Caller holds a
    /// write transaction.
    private func nanoPlan(_ request: NanoReelRequest) throws -> WizardPlan {
        let videoID = request.video.id
        let runID = try activeAnalysisRun(videoID: videoID).run?.id
        let hasTurns = try !fetchSpeakerTurns(videoID: videoID).isEmpty
        let conversational = request.video.type == .podcast || request.video.type == .interview
            || request.video.type == .talkingHead || hasTurns
        let clips = request.clips.filter(\.isPlayable)
        guard !clips.isEmpty else { throw WizardSelectionError.missingTake }
        let sceneIDs = try clips.map { clip in
            let id = try sceneID(videoID: videoID, runID: runID, start: clip.start, end: clip.end)
            // Speaker framing only looks at scenes tagged so.
            if conversational {
                try connection.execute("INSERT OR IGNORE INTO scene_tags (scene_id, tag) VALUES (?, ?)",
                                       [.integer(id), .text("podcast")])
            }
            return id
        }
        let headline = (request.headline ?? request.settings.headline)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return NanoPlan.plan(clips: clips, sceneIDs: sceneIDs, name: request.title,
                             headline: headline.isEmpty ? nil : headline,
                             languages: request.passages?.mapValues { $0.filter(\.isPlayable) })
    }
}
