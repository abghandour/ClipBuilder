import Foundation

extension Database {
    // MARK: - Videos

    @discardableResult
    func registerVideo(hash: String, filename: String, path: String, duration: Double,
                       width: Int, height: Int, wide: Bool) async throws -> Int64 {
        let existing = try connection.query("SELECT discovered_at FROM videos WHERE hash = ?", [.text(hash)]).first
        let discovered = existing?["discovered_at"]?.stringValue ?? Date().ISO8601Format()
        let created = await creationDates.resolve(path: path, discoveredAt: discovered)
        let rows = try connection.query("""
            INSERT INTO videos (hash, filename, path, duration, width, height, wide, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(hash) DO UPDATE SET
                filename=excluded.filename,
                path=excluded.path,
                duration=excluded.duration,
                width=excluded.width,
                height=excluded.height,
                wide=excluded.wide,
                created_at=COALESCE(videos.created_at, excluded.created_at),
                hidden=0
            RETURNING id
            """, [.text(hash), .text(filename), .text(path), .real(duration),
                  .integer(Int64(width)), .integer(Int64(height)), .integer(wide ? 1 : 0), .text(created)])
        return rows.first?["id"]?.intValue ?? connection.lastInsertRowID
    }

    /// Point a row whose file is not on this Mac at a copy added here. The
    /// hash stays: it is the team-wide identity of the footage.
    func linkVideo(id: Int64, path: String, duration: Double, width: Int, height: Int, wide: Bool) throws {
        try connection.execute("""
            UPDATE videos SET path = ?, duration = ?, width = ?, height = ?, wide = ?, hidden = 0 WHERE id = ?
            """, [.text(path), .real(duration), .integer(Int64(width)), .integer(Int64(height)),
                  .integer(wide ? 1 : 0), .integer(id)])
    }

    /// Whether anything was produced from the video: analysis, scenes or a
    /// transcript. A blank row can be folded into another without loss.
    func videoHasContent(id: Int64) throws -> Bool {
        for table in ["analysis_runs", "scenes", "transcripts"] {
            let row = try connection.query("SELECT 1 FROM \(table) WHERE video_id = ? LIMIT 1", [.integer(id)]).first
            if row != nil { return true }
        }
        return false
    }

    /// Give `target` the blank duplicate's file and project memberships and
    /// remove the duplicate. The caller checks `videoHasContent` first.
    func mergeVideo(_ duplicate: VideoRecord, into target: VideoRecord) throws {
        guard let path = duplicate.path else { return }
        try linkVideo(id: target.id, path: path, duration: duplicate.duration,
                      width: duplicate.width, height: duplicate.height, wide: duplicate.wide)
        try connection.execute("""
            INSERT OR IGNORE INTO project_videos (project_id, video_id)
            SELECT project_id, ? FROM project_videos WHERE video_id = ?
            """, [.integer(target.id), .integer(duplicate.id)])
        try deleteVideos([duplicate.id])
    }

    /// Hide sources from every list on this Mac without touching the row
    /// itself (teammates and sync keep it).
    func setVideosHidden(_ ids: [Int64], _ hidden: Bool) throws {
        for id in ids {
            try connection.execute("UPDATE videos SET hidden = ? WHERE id = ?", [.integer(hidden ? 1 : 0), .integer(id)])
        }
    }

    /// The Sources page's remove: the row leaves every list and every
    /// project, but its scenes, transcripts, batches and people stay, so the
    /// same file added again (same content hash) comes back analyzed.
    @discardableResult
    func retireVideos(_ ids: [Int64]) throws -> [String] {
        let files = try dubTakeAudioFiles(videoIDs: ids)
        try connection.transaction {
            for id in ids {
                try connection.execute("UPDATE videos SET hidden = 1 WHERE id = ?", [.integer(id)])
                try connection.execute("DELETE FROM project_videos WHERE video_id = ?", [.integer(id)])
                try deleteDubTakes(videoIDs: [id])
            }
        }
        return files
    }

    /// Remove source rows outright; every dependent table cascades.
    func deleteVideos(_ ids: [Int64]) throws {
        let files = try dubTakeAudioFiles(videoIDs: ids)
        try connection.transaction {
            for id in ids {
                try connection.execute("DELETE FROM videos WHERE id = ?", [.integer(id)])
            }
        }
        try deleteDubTakeAudioFiles(files)
    }

    // MARK: - Video notes (timestamped analysis guidance)

    func videoNotes(videoID: Int64) throws -> [VideoNote] {
        try connection.query("SELECT * FROM video_notes WHERE video_id = ? ORDER BY at_time",
                             [.integer(videoID)]).map { row in
            VideoNote(id: row["id"]?.intValue ?? 0,
                      videoID: videoID,
                      atTime: row["at_time"]?.doubleValue ?? 0,
                      note: row["note"]?.stringValue ?? "",
                      provider: row["provider"]?.stringValue,
                      model: row["model"]?.stringValue)
        }
    }

    /// `provenance` marks an AI-written note (a saved soundbite); nil = the
    /// user typed it.
    func addVideoNote(videoID: Int64, at atTime: Double, note: String,
                      provenance: AIProvenance? = nil) throws {
        try connection.execute("""
            INSERT INTO video_notes (video_id, at_time, note, provider, model) VALUES (?, ?, ?, ?, ?)
            """, [.integer(videoID), .real(atTime), .text(note),
                  provenance.map { SQLValue.text($0.provider) } ?? .null,
                  provenance?.model.map(SQLValue.text) ?? .null])
    }

    func deleteVideoNote(id: Int64) throws {
        try connection.execute("DELETE FROM video_notes WHERE id = ?", [.integer(id)])
    }

    // MARK: - Fight outcomes

    func saveFightOutcome(videoID: Int64, runID: Int64, method: String,
                          winnerKey: String?, loserKey: String?, event: String?,
                          round: Int?) throws {
        try connection.execute("""
            INSERT INTO fight_outcomes (video_id, run_id, method, winner_key, loser_key, event, round)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, [.integer(videoID), .integer(runID), .text(method),
                  winnerKey.map(SQLValue.text) ?? .null,
                  loserKey.map(SQLValue.text) ?? .null,
                  event.map(SQLValue.text) ?? .null,
                  round.map { SQLValue.integer(Int64($0)) } ?? .null])
    }

    /// Latest outcome per video (newer runs win), optionally scoped to runs.
    func fetchOutcomes(runIDs: Set<Int64> = []) throws -> [FightOutcome] {
        let rows = try connection.query(
            "SELECT * FROM fight_outcomes ORDER BY video_id, id DESC")
        var seenVideos = Set<Int64>()
        var outcomes: [FightOutcome] = []
        for row in rows {
            let runID = row["run_id"]?.intValue ?? 0
            if !runIDs.isEmpty && !runIDs.contains(runID) { continue }
            let videoID = row["video_id"]?.intValue ?? 0
            guard seenVideos.insert(videoID).inserted else { continue }
            outcomes.append(FightOutcome(id: row["id"]?.intValue ?? 0,
                                         videoID: videoID,
                                         runID: runID,
                                         method: row["method"]?.stringValue ?? "",
                                         winnerKey: row["winner_key"]?.stringValue,
                                         loserKey: row["loser_key"]?.stringValue,
                                         event: row["event"]?.stringValue,
                                         round: row["round"]?.intValue.map(Int.init)))
        }
        return outcomes
    }

    // MARK: - Person markers (user-drawn identity boxes)

    func personMarkers(videoID: Int64) throws -> [PersonMarker] {
        try connection.query("SELECT * FROM person_markers WHERE video_id = ? ORDER BY at_time, id",
                             [.integer(videoID)]).map { row in
            PersonMarker(id: row["id"]?.intValue ?? 0,
                         videoID: videoID,
                         atTime: row["at_time"]?.doubleValue ?? 0,
                         x: row["x"]?.doubleValue ?? 0,
                         y: row["y"]?.doubleValue ?? 0,
                         width: row["width"]?.doubleValue ?? 0,
                         height: row["height"]?.doubleValue ?? 0,
                         personID: row["person_id"]?.intValue,
                         ignored: row["ignored"]?.boolValue ?? false)
        }
    }

    func addPersonMarker(videoID: Int64, at atTime: Double,
                         x: Double, y: Double, width: Double, height: Double) throws {
        try connection.execute("""
            INSERT INTO person_markers (video_id, at_time, x, y, width, height)
            VALUES (?, ?, ?, ?, ?, ?)
            """, [.integer(videoID), .real(atTime), .real(x), .real(y), .real(width), .real(height)])
    }

    func updatePersonMarker(_ marker: PersonMarker) throws {
        try connection.execute("""
            UPDATE person_markers SET at_time = ?, x = ?, y = ?, width = ?, height = ?, person_id = ?,
                ignored = ?
            WHERE id = ?
            """, [.real(marker.atTime), .real(marker.x), .real(marker.y),
                  .real(marker.width), .real(marker.height),
                  marker.personID.map(SQLValue.integer) ?? .null,
                  .integer(marker.ignored ? 1 : 0), .integer(marker.id)])
    }

    func deletePersonMarker(id: Int64) throws {
        try connection.execute("DELETE FROM person_markers WHERE id = ?", [.integer(id)])
    }

    // MARK: - Video people (people-only pass roster)

    func fetchVideoPeopleRanges(videoID: Int64) throws -> [VideoPersonRanges] {
        try connection.query("""
            SELECT p.key, p.name, vp.ranges_json
            FROM video_people vp JOIN people p ON p.id = vp.person_id
            WHERE vp.video_id = ? ORDER BY p.key
            """, [.integer(videoID)]).map { row in
            // Corrupt evidence must not silently become whole-video presence.
            let ranges = try row["ranges_json"]?.stringValue.map {
                try JSONDecoder().decode([ScriptTimeRange].self, from: Data($0.utf8))
            } ?? []
            return VideoPersonRanges(key: row["key"]?.stringValue ?? "",
                                     name: row["name"]?.stringValue ?? "", ranges: ranges)
        }
    }

    func fetchVideoPeople(videoID: Int64) throws -> [VideoPersonRecord] {
        try connection.query("""
            SELECT vp.*, p.key AS person_key, p.name AS person_name,
                   p.descriptor AS person_descriptor
            FROM video_people vp JOIN people p ON p.id = vp.person_id
            WHERE vp.video_id = ? ORDER BY vp.portrait_at, p.key
            """, [.integer(videoID)]).map { row in
            let box = row["portrait_json"]?.stringValue
                .flatMap { $0.data(using: .utf8) }
                .flatMap { try? JSONDecoder().decode(VideoPersonRecord.PortraitBox.self, from: $0) }
            let ranges = try row["ranges_json"]?.stringValue.map {
                try JSONDecoder().decode([ScriptTimeRange].self, from: Data($0.utf8))
            } ?? []
            return VideoPersonRecord(videoID: videoID,
                                     personID: row["person_id"]?.intValue ?? 0,
                                     key: row["person_key"]?.stringValue ?? "",
                                     name: row["person_name"]?.stringValue ?? "",
                                     descriptor: row["person_descriptor"]?.stringValue ?? "",
                                     portraitAt: row["portrait_at"]?.doubleValue ?? 0,
                                     portraitBox: box,
                                     ranges: ranges.compactMap { $0.end >= $0.start ? $0.start...$0.end : nil },
                                     vip: row["vip"]?.intValue.map { $0 != 0 },
                                     vipSource: row["vip_source"]?.stringValue,
                                     vipReason: row["portrait_json"]?.stringValue.flatMap {
                                         (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["vip_reason"] as? String
                                     })
        }
    }

    /// Replace the video's roster with a fresh people-pass result and stamp
    /// the video as people-detected (the tag-detection gate), recording
    /// which model did the detecting.
    func replaceVideoPeople(videoID: Int64,
                            entries: [(personID: Int64, portraitAt: Double,
                                       portraitJSON: String?, rangesJSON: String?)],
                            provenance: AIProvenance? = nil) throws {
        try replaceVideoPeople(videoID: videoID, vipEntries: entries.map {
            ($0.personID, $0.portraitAt, $0.portraitJSON, $0.rangesJSON, nil, nil)
        }, provenance: provenance)
    }

    func setVideoPersonVIP(videoID: Int64, personID: Int64, vip: Bool, source: String) throws {
        try connection.execute("UPDATE video_people SET vip = ?, vip_source = ? WHERE video_id = ? AND person_id = ?",
                               [.integer(vip ? 1 : 0), .text(source), .integer(videoID), .integer(personID)])
    }

    /// A Talking Head's one speaker: on the video's roster as a VIP and
    /// speaking for the whole video in one speaker turn, so captions, name
    /// tags, dub voices and the voice clone sampler see them. Reuses
    /// `setVideoPersonVIP` and `replaceSpeakerTurns`.
    func assignWholeVideoSpeaker(videoID: Int64, personID: Int64, personKey: String,
                                 transcriptionKey: String, duration: Double, source: String) throws {
        try connection.execute("INSERT OR IGNORE INTO video_people (video_id, person_id) VALUES (?, ?)",
                               [.integer(videoID), .integer(personID)])
        try setVideoPersonVIP(videoID: videoID, personID: personID, vip: true, source: source)
        try replaceSpeakerTurns(videoID: videoID, transcriptionKey: transcriptionKey, turns: [
            SpeakerTurn(videoID: videoID, start: 0, end: max(duration, 0), cluster: 0, confidence: 1, personKey: personKey),
        ])
    }

    func vipVideoCount(personID: Int64) throws -> Int {
        Int(try connection.query("SELECT COUNT(*) AS count FROM video_people WHERE person_id = ? AND vip = 1",
                                 [.integer(personID)]).first?["count"]?.intValue ?? 0)
    }

    func replaceVideoPeople(videoID: Int64,
                            vipEntries entries: [(personID: Int64, portraitAt: Double,
                                                  portraitJSON: String?, rangesJSON: String?,
                                                  vip: Bool?, vipSource: String?)],
                            provenance: AIProvenance? = nil) throws {
        try connection.transaction {
            let overrides = try connection.query("SELECT * FROM video_people WHERE video_id = ? AND vip_source = 'user'",
                                                  [.integer(videoID)])
            let byPerson = Dictionary(uniqueKeysWithValues: overrides.compactMap { row in
                row["person_id"]?.intValue.map { ($0, row) }
            })
            try connection.execute("""
                UPDATE videos SET people_detected_at = datetime('now'),
                    people_provider = COALESCE(?, people_provider),
                    people_model = COALESCE(?, people_model),
                    people_seconds = COALESCE(?, people_seconds)
                WHERE id = ?
                """, [provenance.map { SQLValue.text($0.provider) } ?? .null,
                      provenance?.model.map(SQLValue.text) ?? .null,
                      provenance?.duration.map(SQLValue.real) ?? .null,
                      .integer(videoID)])
            try connection.execute("DELETE FROM video_people WHERE video_id = ?",
                                   [.integer(videoID)])
            // A missed detection must not erase an explicit user decision.
            let detectedIDs = Set(entries.map(\.personID))
            for row in overrides where row["person_id"]?.intValue.map({ !detectedIDs.contains($0) }) == true {
                try connection.execute("""
                    INSERT INTO video_people (video_id, person_id, portrait_at, portrait_json, ranges_json, vip, vip_source)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, [row["video_id"] ?? .null, row["person_id"] ?? .null, row["portrait_at"] ?? .null,
                          row["portrait_json"] ?? .null, row["ranges_json"] ?? .null, row["vip"] ?? .null, .text("user")])
            }
            for entry in entries {
                try connection.execute("""
                    INSERT OR REPLACE INTO video_people
                        (video_id, person_id, portrait_at, portrait_json, ranges_json, vip, vip_source)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, [.integer(videoID), .integer(entry.personID), .real(entry.portraitAt),
                          entry.portraitJSON.map(SQLValue.text) ?? .null,
                          entry.rangesJSON.map(SQLValue.text) ?? .null,
                          byPerson[entry.personID]?["vip"] ?? entry.vip.map { .integer($0 ? 1 : 0) } ?? .null,
                          byPerson[entry.personID]?["vip_source"] ?? entry.vipSource.map(SQLValue.text) ?? .null])
            }
        }
    }

    // MARK: - Taste studies (which reels taught the taste profile)

    /// media id → category key of the study that learned from it.
    func tasteStudies() throws -> [Int64: String] {
        var result: [Int64: String] = [:]
        for row in try connection.query("SELECT media_id, category_key FROM taste_studies") {
            if let id = row["media_id"]?.intValue {
                result[id] = row["category_key"]?.stringValue ?? "general"
            }
        }
        return result
    }

    func recordTasteStudy(mediaID: Int64, categoryKey: String) throws {
        try connection.execute("""
            INSERT OR REPLACE INTO taste_studies (media_id, category_key) VALUES (?, ?)
            """, [.integer(mediaID), .text(categoryKey)])
    }

    // MARK: - Center Stage hints (user-framed camera keyframes)

    func centerStageHints(videoID: Int64) throws -> [CameraHint] {
        try connection.query("SELECT * FROM center_stage_hints WHERE video_id = ? ORDER BY at_time, id",
                             [.integer(videoID)]).map { row in
            CameraHint(id: row["id"]?.intValue ?? 0,
                       videoID: videoID,
                       atTime: row["at_time"]?.doubleValue ?? 0,
                       x: row["x"]?.doubleValue ?? 0,
                       y: row["y"]?.doubleValue ?? 0,
                       width: row["width"]?.doubleValue ?? 0,
                       height: row["height"]?.doubleValue ?? 0)
        }
    }

    func addCenterStageHint(videoID: Int64, at atTime: Double,
                            x: Double, y: Double, width: Double, height: Double) throws {
        try connection.execute("""
            INSERT INTO center_stage_hints (video_id, at_time, x, y, width, height)
            VALUES (?, ?, ?, ?, ?, ?)
            """, [.integer(videoID), .real(atTime), .real(x), .real(y), .real(width), .real(height)])
    }

    func updateCenterStageHint(_ hint: CameraHint) throws {
        try connection.execute("""
            UPDATE center_stage_hints SET at_time = ?, x = ?, y = ?, width = ?, height = ?
            WHERE id = ?
            """, [.real(hint.atTime), .real(hint.x), .real(hint.y),
                  .real(hint.width), .real(hint.height), .integer(hint.id)])
    }

    func deleteCenterStageHint(id: Int64) throws {
        try connection.execute("DELETE FROM center_stage_hints WHERE id = ?", [.integer(id)])
    }

    /// Scene ids + ranges of one analyze batch — the portrait-fit pass input.
    func sceneRanges(runID: Int64) throws -> [(id: Int64, start: Double, end: Double)] {
        try connection.query("SELECT id, start_time, end_time FROM scenes WHERE run_id = ?",
                             [.integer(runID)]).map { row in
            (row["id"]?.intValue ?? 0,
             row["start_time"]?.doubleValue ?? 0,
             row["end_time"]?.doubleValue ?? 0)
        }
    }

    func addSceneTag(sceneID: Int64, tag: String) throws {
        try connection.execute("INSERT OR IGNORE INTO scene_tags (scene_id, tag) VALUES (?, ?)",
                               [.integer(sceneID), .text(tag)])
    }

    /// Marks or unmarks scenes as B-roll (the "b-roll" tag) in one transaction.
    func setScenesBRoll(_ sceneIDs: [Int64], isBRoll: Bool) throws {
        guard !sceneIDs.isEmpty else { return }
        try connection.transaction {
            for sceneID in Set(sceneIDs) {
                if isBRoll {
                    try addSceneTag(sceneID: sceneID, tag: "b-roll")
                } else {
                    try connection.execute("DELETE FROM scene_tags WHERE scene_id = ? AND tag = 'b-roll'",
                                           [.integer(sceneID)])
                }
            }
        }
    }

    /// Drop every tag of one scene sharing a prefix — a re-run of a pass
    /// that owns that tag family (e.g. "framed:") starts from a clean slate.
    func removeSceneTags(sceneID: Int64, withPrefix prefix: String) throws {
        try connection.execute("DELETE FROM scene_tags WHERE scene_id = ? AND tag LIKE ?",
                               [.integer(sceneID), .text(prefix + "%")])
    }

    /// The person's first user-drawn marker with its video path — the best
    /// possible avatar source, since the box is ground truth for who's in it.
    func markerReference(personID: Int64) throws -> (videoPath: String, marker: PersonMarker)? {
        try connection.query("""
            SELECT pm.*, v.path AS video_path FROM person_markers pm
            JOIN videos v ON v.id = pm.video_id
            WHERE pm.person_id = ? AND v.path IS NOT NULL ORDER BY pm.id LIMIT 1
            """, [.integer(personID)]).first.flatMap { row in
            guard let path = row["video_path"]?.stringValue,
                  FileManager.default.fileExists(atPath: path) else { return nil }
            return (path,
             PersonMarker(id: row["id"]?.intValue ?? 0,
                          videoID: row["video_id"]?.intValue ?? 0,
                          atTime: row["at_time"]?.doubleValue ?? 0,
                          x: row["x"]?.doubleValue ?? 0,
                          y: row["y"]?.doubleValue ?? 0,
                          width: row["width"]?.doubleValue ?? 0,
                          height: row["height"]?.doubleValue ?? 0,
                          personID: personID))
        }
    }

    /// Rename support: the file was already moved on disk; scenes join the
    /// videos table, so their paths follow automatically. `provenance` is
    /// the model that proposed the name; nil (a hand rename) clears it.
    func renameVideo(id: Int64, filename: String, path: String,
                     provenance: AIProvenance? = nil) throws {
        try connection.execute("""
            UPDATE videos SET filename = ?, path = ?, naming_provider = ?, naming_model = ? WHERE id = ?
            """, [.text(filename), .text(path),
                  provenance.map { SQLValue.text($0.provider) } ?? .null,
                  provenance?.model.map(SQLValue.text) ?? .null,
                  .integer(id)])
    }

    /// Saved timelines that name a renamed source by path follow it. The
    /// revision is left alone: an open Builder relinks its own copy.
    @discardableResult
    func relinkTimelineVideoFile(from oldPath: String, to newPath: String) throws -> Int {
        // Cheap prefilter on the file name (however the path's slashes were
        // escaped); decoding decides.
        let rows = try connection.query("SELECT id, document_json FROM timelines WHERE instr(document_json, ?) > 0",
                                        [.text((oldPath as NSString).lastPathComponent)])
        var changed = 0
        try connection.transaction {
            for row in rows {
                guard let id = row["id"]?.intValue,
                      let data = row["document_json"]?.stringValue?.data(using: .utf8),
                      var document = try? JSONDecoder().decode(TimelineDocument.self, from: data),
                      document.videoTrack.contains(where: { $0.videoFile == oldPath }) else { continue }
                for index in document.videoTrack.indices where document.videoTrack[index].videoFile == oldPath {
                    document.videoTrack[index].videoFile = newPath
                }
                guard let json = String(data: try JSONEncoder().encode(document), encoding: .utf8) else { continue }
                try connection.execute("UPDATE timelines SET document_json = ? WHERE id = ?", [.text(json), .integer(id)])
                changed += 1
            }
        }
        return changed
    }

    /// Resolve only missing dates once per open, off the main actor. Each saved
    /// value makes the backfill restartable if the app closes partway through.
    func backfillCreatedDates() async throws {
        guard !createdDatesBackfilled else { return }
        let rows = try connection.query("SELECT id, path, discovered_at FROM videos WHERE created_at IS NULL")
        for row in rows {
            guard let path = row["path"]?.stringValue else { continue }
            let date = await creationDates.resolve(path: path,
                                                  discoveredAt: row["discovered_at"]?.stringValue)
            try connection.execute("UPDATE videos SET created_at = ? WHERE id = ? AND created_at IS NULL",
                                   [.text(date), .integer(row["id"]?.intValue ?? 0)])
        }
        createdDatesBackfilled = true
    }

    /// Which video a file is, whatever project it is in and even when it was
    /// removed from Sources: its transcript is still here.
    func videoIDsByPath() throws -> [String: Int64] {
        Dictionary(try connection.query("SELECT id, path FROM videos WHERE path IS NOT NULL ORDER BY hidden, id DESC").compactMap { row in
            guard let id = row["id"]?.intValue, let path = row["path"]?.stringValue else { return nil }
            return (path, id)
        }, uniquingKeysWith: { first, _ in first })
    }

    func fetchVideos(projectID: Int64? = nil) async throws -> [VideoRecord] {
        try await backfillCreatedDates()
        let projectID = try scopedProjectID(projectID)
        if let projectID {
            return try connection.query("""
                SELECT v.* FROM videos v
                JOIN project_videos pv ON pv.video_id = v.id
                WHERE pv.project_id = ? AND v.hidden = 0
                ORDER BY v.filename COLLATE NOCASE
                """, [.integer(projectID)]).map(resolvedVideoRecord)
        }
        return try connection.query("SELECT * FROM videos WHERE hidden = 0 ORDER BY filename COLLATE NOCASE")
            .map(resolvedVideoRecord)
    }

    func video(id: Int64) throws -> VideoRecord? {
        try connection.query("SELECT * FROM videos WHERE id = ?", [.integer(id)]).first.map(resolvedVideoRecord)
    }

    private func resolvedVideoRecord(_ row: SQLRow) throws -> VideoRecord {
        var video = Self.videoRecord(row)
        if row["podcast_transcription_key"]?.stringValue != (try activeTranscription(videoID: video.id).key) {
            video.podcastLayout = nil
            video.podcastSeamX = nil
            video.podcastLayoutConfidence = nil
            video.podcastTilesJSON = nil
        }
        return video
    }

    static func videoRecord(_ row: SQLRow) -> VideoRecord {
        VideoRecord(
            id: row["id"]?.intValue ?? 0,
            hash: row["hash"]?.stringValue ?? "",
            filename: row["filename"]?.stringValue ?? "",
            path: row["path"]?.stringValue,
            duration: row["duration"]?.doubleValue ?? 0,
            width: Int(row["width"]?.intValue ?? 0),
            height: Int(row["height"]?.intValue ?? 0),
            wide: row["wide"]?.boolValue ?? false,
            discoveredAt: row["discovered_at"]?.stringValue,
            createdAt: row["created_at"]?.stringValue,
            analyzedAt: row["analyzed_at"]?.stringValue,
            visualAnalyzedAt: row["visual_analyzed_at"]?.stringValue,
            speechAnalyzedAt: row["speech_analyzed_at"]?.stringValue,
            visualAnalyzerProvider: row["visual_analyzer_provider"]?.stringValue,
            visualAnalyzerModel: row["visual_analyzer_model"]?.stringValue,
            speechAnalyzerProvider: row["speech_analyzer_provider"]?.stringValue,
            speechAnalyzerModel: row["speech_analyzer_model"]?.stringValue,
            peopleDetectedAt: row["people_detected_at"]?.stringValue,
            peopleProvider: row["people_provider"]?.stringValue,
            peopleModel: row["people_model"]?.stringValue,
            peopleSeconds: row["people_seconds"]?.doubleValue,
            speechSeconds: row["speech_seconds"]?.doubleValue,
            namingProvider: row["naming_provider"]?.stringValue,
            namingModel: row["naming_model"]?.stringValue,
            videoType: row["video_type"]?.stringValue,
            language: row["language"]?.stringValue,
            languageSource: row["language_source"]?.stringValue,
            podcastLayout: row["podcast_layout"]?.stringValue,
            podcastSeamX: row["podcast_seam_x"]?.doubleValue,
            podcastLayoutConfidence: row["podcast_layout_confidence"]?.doubleValue,
            podcastTilesJSON: row["podcast_tiles_json"]?.stringValue,
            activeRunKey: row["active_run_key"]?.stringValue,
            activeTranscriptionKey: row["active_transcription_key"]?.stringValue,
            driveFileID: row["drive_file_id"]?.stringValue,
            driveLink: row["drive_link"]?.stringValue,
            driveOffloaded: row["drive_offloaded"]?.boolValue ?? false,
            driveShared: row["drive_shared"]?.boolValue ?? false,
            sourceAvailable: FootageAvailability.refresh(path: row["path"]?.stringValue, driveFileID: row["drive_file_id"]?.stringValue),
            locallyDownloaded: FootageAvailability.isDownloaded(path: row["path"]?.stringValue))
    }

    /// The user's choice sticks; a transcript replaces anything but the
    /// user's; a detection pass only fills a blank (a transcript that landed
    /// while the sample ran outranks it). nil language with the user source
    /// means "the user chose none". Returns the row's language afterwards.
    @discardableResult
    func setVideoLanguage(id: Int64, language: String?, source: VideoLanguage.Source) throws -> (language: String?, source: String?) {
        let language = language?.replacingOccurrences(of: "_", with: "-")
        switch source {
        case .user:
            try connection.execute("UPDATE videos SET language = ?, language_source = 'user' WHERE id = ?",
                                   [language.map(SQLValue.text) ?? .null, .integer(id)])
        case .transcript:
            try connection.execute("""
                UPDATE videos SET language = ?, language_source = 'transcript'
                WHERE id = ? AND (language_source IS NULL OR language_source != 'user')
                """, [language.map(SQLValue.text) ?? .null, .integer(id)])
        case .detected:
            try connection.execute("""
                UPDATE videos SET language = ?, language_source = 'detected'
                WHERE id = ? AND language IS NULL AND language_source IS NULL
                """, [language.map(SQLValue.text) ?? .null, .integer(id)])
        }
        let row = try connection.query("SELECT language, language_source FROM videos WHERE id = ?", [.integer(id)]).first
        return (row?["language"]?.stringValue, row?["language_source"]?.stringValue)
    }

    func setVideoType(id: Int64, type: String?) throws {
        try connection.execute("UPDATE videos SET video_type = ? WHERE id = ?",
                               [type.map(SQLValue.text) ?? .null, .integer(id)])
    }

    func setPodcastLayout(videoID: Int64, transcriptionKey: String?, layout: PodcastLayout,
                          seamX: Double?, confidence: Double, tiles: [PodcastTile] = []) throws {
        let tilesJSON = tiles.isEmpty ? nil
            : (try? JSONEncoder().encode(tiles)).flatMap { String(data: $0, encoding: .utf8) }
        try connection.execute("""
            UPDATE videos SET podcast_layout = ?, podcast_seam_x = ?, podcast_layout_confidence = ?,
                podcast_tiles_json = ?, podcast_transcription_key = ?
            WHERE id = ?
            """, [.text(layout.rawValue), seamX.map(SQLValue.real) ?? .null,
                  .real(confidence), tilesJSON.map(SQLValue.text) ?? .null, transcriptionKey.map(SQLValue.text) ?? .null, .integer(videoID)])
    }

    func replaceSpeakerTurns(videoID: Int64, transcriptionKey: String, turns: [SpeakerTurn]) throws {
        try connection.transaction {
            let key = transcriptionKey
            let createdAt = try connection.query("SELECT transcription_created_at FROM transcripts WHERE video_id = ? AND transcription_key = ? LIMIT 1",
                [.integer(videoID), .text(key)]).first?["transcription_created_at"]?.stringValue ?? Date().ISO8601Format()
            try connection.execute("DELETE FROM speaker_turns WHERE video_id = ? AND transcription_key IS ?", [.integer(videoID), .text(key)])
            for turn in turns {
                try connection.execute("""
                    INSERT INTO speaker_turns
                        (video_id, start_time, end_time, cluster, confidence, picture_side,
                         picture_confidence, resolved_side, person_key, tile, transcription_key, transcription_created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.integer(videoID), .real(turn.start), .real(turn.end),
                          .integer(Int64(turn.cluster)), .real(turn.confidence),
                          .text(turn.pictureSide.rawValue), .real(turn.pictureConfidence),
                          .text(turn.resolvedSide.rawValue),
                          turn.personKey.map(SQLValue.text) ?? .null,
                          turn.tile.map { SQLValue.integer(Int64($0)) } ?? .null, .text(key), .text(createdAt)])
            }
        }
    }

    // MARK: - Voice profiles (what each file taught about a person's voice)

    /// Replace what this video remembers about its people's voices.
    func replaceVoiceProfiles(videoID: Int64, transcriptionKey: String?, profiles: [VoiceProfile]) throws {
        try connection.transaction {
            // A re-map replaces the video's whole contribution, whichever set produced it.
            // A person who is still heard keeps their row (and its sync identity),
            // so a teammate receives one update instead of a delete and an insert.
            let kept = profiles.filter { $0.videoID == videoID }
            let stale = try connection.query("SELECT person_key FROM voice_profiles WHERE video_id = ?", [.integer(videoID)])
                .compactMap { $0["person_key"]?.stringValue }.filter { key in !kept.contains { $0.personKey == key } }
            for key in stale {
                try deleteVoiceProfiles(where: "video_id = ? AND person_key = ?", [.integer(videoID), .text(key)])
            }
            for profile in kept {
                let json = String(decoding: try JSONEncoder().encode(profile.vector), as: UTF8.self)
                try connection.execute("""
                    INSERT INTO voice_profiles (person_key, video_id, vector_json, windows, correction_windows, transcription_key)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(person_key, video_id) DO UPDATE SET vector_json = excluded.vector_json,
                        windows = excluded.windows, correction_windows = excluded.correction_windows,
                        transcription_key = excluded.transcription_key, updated_at = datetime('now')
                    """, [.text(profile.personKey), .integer(videoID), .text(json),
                          .integer(Int64(profile.windows)), .integer(Int64(profile.correctionWindows)), transcriptionKey.map(SQLValue.text) ?? .null])
            }
        }
    }

    /// What a speaker map taught, added to what the video already remembers:
    /// a map that learned nothing about someone it still names (`people`, the
    /// video's roster and named speakers) leaves their voice alone, and a
    /// voice the user's own answers taught is not replaced by a guessed one.
    func rememberVoices(videoID: Int64, transcriptionKey: String?, profiles: [VoiceProfile], people: Set<String>,
                        authoritative: Bool = false) throws {
        let stored = try fetchVoiceProfiles(everyTranscript: true).filter { $0.videoID == videoID }
        try replaceVoiceProfiles(videoID: videoID, transcriptionKey: transcriptionKey,
                                 profiles: VoiceProfiles.remembering(profiles, over: stored, people: people,
                                                                            authoritative: authoritative))
    }

    /// Keep the voice of someone the user named, beside the video's others.
    /// False when the voices called that are no longer the ones it was
    /// learned from.
    func learnNamedVoice(_ profile: VoiceProfile, transcriptionKey: String, clusters: Set<Int>) throws -> Bool {
        let now = try connection.query("""
            SELECT DISTINCT cluster FROM speaker_turns
            WHERE video_id = ? AND transcription_key = ? AND person_key = ? AND tile IS NULL
            """, [.integer(profile.videoID), .text(transcriptionKey), .text(profile.personKey)]).compactMap { $0["cluster"]?.intValue.map(Int.init) }
        guard !clusters.isEmpty, Set(now) == clusters else { return false }
        let others = try fetchVoiceProfiles(everyTranscript: true).filter { $0.videoID == profile.videoID && $0.personKey != profile.personKey }
        try replaceVoiceProfiles(videoID: profile.videoID, transcriptionKey: transcriptionKey, profiles: others + [profile])
        return true
    }

    /// Say who an unseen voice of this video is (nil takes the name back):
    /// every turn of the cluster, whoever it was before. Someone on the
    /// video's roster is an ordinary speaker, on the side they were already
    /// seen; anyone else is off camera, and so is everyone over a fight.
    /// Returns who has to be learned (again): the new name, and whoever the
    /// voice was taken from while they still have another one here.
    @discardableResult
    func nameVoice(videoID: Int64, transcriptionKey: String, cluster: Int, person: PersonRecord?) throws -> [String] {
        try connection.transaction {
            let before = try connection.query("""
                SELECT DISTINCT person_key FROM speaker_turns
                WHERE video_id = ? AND transcription_key = ? AND cluster = ? AND tile IS NULL AND person_key IS NOT NULL
                """, [.integer(videoID), .text(transcriptionKey), .integer(Int64(cluster))]).compactMap { $0["person_key"]?.stringValue }
            let type = try connection.query("SELECT video_type FROM videos WHERE id = ?", [.integer(videoID)]).first?["video_type"]?.stringValue
            let commentary = type.flatMap(VideoType.init(rawValue:))?.voicesAreCommentary == true
            let onScreen = try !commentary && person.map {
                try !connection.query("SELECT 1 AS found FROM video_people WHERE video_id = ? AND person_id = ?",
                                      [.integer(videoID), .integer($0.id)]).isEmpty
            } ?? false
            let off = "'\(PodcastSpeakerSide.offCamera.rawValue)'", unknown = "'\(PodcastSpeakerSide.unknown.rawValue)'"
            // Taking a name back says nothing about where the voice was seen.
            let side = person == nil ? "resolved_side"
                : onScreen ? "CASE WHEN resolved_side = \(off) THEN \(unknown) ELSE resolved_side END" : off
            try connection.execute("""
                UPDATE speaker_turns SET person_key = ?, resolved_side = \(side)
                WHERE video_id = ? AND transcription_key = ? AND cluster = ? AND tile IS NULL
                """, [person.map { .text($0.key) } ?? .null, .integer(videoID), .text(transcriptionKey), .integer(Int64(cluster))])
            // What the video remembers of whoever the cluster was called before
            // includes this voice; it goes, and their other voice is learned anew.
            var learn = person.map { [$0.key] } ?? []
            for key in before where key != person?.key {
                try deleteVoiceProfiles(where: "video_id = ? AND person_key = ?", [.integer(videoID), .text(key)])
                let stillHeard = try connection.query("""
                    SELECT 1 AS found FROM speaker_turns
                    WHERE video_id = ? AND transcription_key = ? AND person_key = ? AND tile IS NULL LIMIT 1
                    """, [.integer(videoID), .text(transcriptionKey), .text(key)])
                if !stillHeard.isEmpty { learn.append(key) }
            }
            return learn
        }
    }

    /// Every stored voice profile, leaving out one video's own so a re-map
    /// of that video is not seeded with itself. `everyTranscript` includes
    /// voices learned under a transcript that is no longer the active one:
    /// a person sounds the same however their words were written down, so
    /// recognizing them in another file must not depend on it.
    func fetchVoiceProfiles(excludingVideoID excluded: Int64? = nil, everyTranscript: Bool = false) throws -> [VoiceProfile] {
        try connection.query("""
            SELECT person_key, video_id, vector_json, windows, correction_windows
            FROM voice_profiles WHERE video_id != ?\(everyTranscript ? "" : " AND " + Self.activeDerivedPredicate(table: "voice_profiles")) ORDER BY person_key, video_id
            """, [.integer(excluded ?? -1)]).compactMap { row in
                guard let key = row["person_key"]?.stringValue, let videoID = row["video_id"]?.intValue,
                      let data = row["vector_json"]?.stringValue?.data(using: .utf8),
                      let vector = try? JSONDecoder().decode([Double].self, from: data) else { return nil }
                return VoiceProfile(personKey: key, videoID: videoID, vector: vector,
                                    windows: Int(row["windows"]?.intValue ?? 0),
                                    correctionWindows: Int(row["correction_windows"]?.intValue ?? 0))
            }
    }

    /// Person key to how many videos they speak in.
    func speakerVideoCounts() throws -> [String: Int] {
        try connection.query("""
            SELECT person_key, COUNT(DISTINCT video_id) AS videos FROM speaker_turns
            WHERE person_key IS NOT NULL AND person_key != '' GROUP BY person_key
            """).reduce(into: [:]) { counts, row in
            if let key = row["person_key"]?.stringValue { counts[key] = Int(row["videos"]?.intValue ?? 0) }
        }
    }

    func fetchSpeakerTurns(videoID: Int64, transcriptionKey: String? = nil) throws -> [SpeakerTurn] {
        let key = try transcriptionKey ?? activeTranscription(videoID: videoID).key
        return try connection.query("""
            SELECT st.*, p.name AS person_name FROM speaker_turns st LEFT JOIN people p ON p.key = st.person_key
            WHERE st.video_id = ? AND st.transcription_key IS ? ORDER BY st.start_time, st.id
            """, [.integer(videoID), key.map(SQLValue.text) ?? .null]).map { row in
                let side = PodcastSpeakerSide(rawValue: row["resolved_side"]?.stringValue ?? "") ?? .unknown
                let personKey = row["person_key"]?.stringValue
                let personName = side == .offCamera ? personKey.map { key in
                    PersonRecord(id: 0, key: key, name: row["person_name"]?.stringValue ?? "", descriptor: "").displayName
                } : nil
                return
                SpeakerTurn(id: row["id"]?.intValue ?? 0,
                            videoID: videoID,
                            start: row["start_time"]?.doubleValue ?? 0,
                            end: row["end_time"]?.doubleValue ?? 0,
                            cluster: Int(row["cluster"]?.intValue ?? 0),
                            confidence: row["confidence"]?.doubleValue ?? 0,
                            pictureSide: PodcastSpeakerSide(rawValue: row["picture_side"]?.stringValue ?? "") ?? .unknown,
                            pictureConfidence: row["picture_confidence"]?.doubleValue ?? 0,
                            resolvedSide: side,
                            personKey: personKey,
                            tile: row["tile"]?.intValue.map { Int($0) },
                            personName: personName)
            }
    }

    /// The video and speaker turns speaker focus pairs: stored feeds with the
    /// turns of the transcription they were measured on (`FramingTranscription`).
    /// `fetchVideos` drops feeds from another transcription; this keeps them.
    func framingEvidence(videoID: Int64) throws -> FramingEvidence? {
        guard let row = try connection.query("SELECT * FROM videos WHERE id = ?", [.integer(videoID)]).first else {
            return nil
        }
        let stored = Self.videoRecord(row)
        let tilesKey = row["podcast_transcription_key"]?.stringValue
        let activeKey = try activeTranscription(videoID: videoID).key
        let keysWithTurns = Set(try connection.query("""
            SELECT DISTINCT transcription_key FROM speaker_turns WHERE video_id = ? AND transcription_key IS NOT NULL
            """, [.integer(videoID)]).compactMap { $0["transcription_key"]?.stringValue })
        let key = FramingTranscription.key(tilesKey: tilesKey,
            hasStoredFeeds: stored.podcastLayout != nil || !stored.podcastTiles.isEmpty,
            keysWithTurns: keysWithTurns, activeKey: activeKey)
        let video = key == tilesKey ? stored : try resolvedVideoRecord(row)
        // Hand attributions come from the transcript the user sees (the
        // active one), even when the feeds pair with an older set's turns.
        let turns = FramingTranscription.attributed(try fetchSpeakerTurns(videoID: videoID, transcriptionKey: key),
                                                    rows: try fetchTranscripts(videoID: videoID, transcriptionKey: activeKey))
        return FramingEvidence(video: video, turns: turns, transcriptionKey: key)
    }

    /// One grouped read for the library; only the active transcript's turns
    /// contribute, including legacy NULL keys when that is the active set.
    func speakerNamingSummaries() throws -> [Int64: SpeakerClusterNaming.Summary] {
        let rows = try connection.query("""
            SELECT video.id AS video_id, video.podcast_layout, video.video_type,
                   COUNT(DISTINCT st.cluster) AS clusters,
                   COUNT(DISTINCT CASE WHEN st.person_key IS NOT NULL THEN st.cluster END) AS named_clusters,
                   json_group_array(DISTINCT st.person_key) AS named_keys,
                   json_group_array(DISTINCT CASE WHEN st.resolved_side = 'off_camera' THEN st.person_key END) AS off_camera_keys,
                   json_group_array(DISTINCT p.key) AS roster_keys
            FROM videos video
            JOIN speaker_turns st ON st.video_id = video.id
                AND st.transcription_key IS (\(Self.resolvedTranscriptionKeySQL(videoID: "video.id")))
            LEFT JOIN video_people vp ON vp.video_id = video.id
            LEFT JOIN people p ON p.id = vp.person_id
            GROUP BY video.id
            """)
        func keys(_ json: String?) throws -> Set<String> {
            guard let json else { return [] }
            return Set(try JSONDecoder().decode([String?].self, from: Data(json.utf8)).compactMap { $0 })
        }
        return try Dictionary(uniqueKeysWithValues: rows.compactMap { row in
            guard let id = row["video_id"]?.intValue else { return nil }
            return (id, SpeakerClusterNaming.Summary(
                clusters: Int(row["clusters"]?.intValue ?? 0),
                namedClusters: Int(row["named_clusters"]?.intValue ?? 0),
                namedKeys: try keys(row["named_keys"]?.stringValue),
                rosterKeys: try keys(row["roster_keys"]?.stringValue),
                layout: row["podcast_layout"]?.stringValue.flatMap(PodcastLayout.init(rawValue:)),
                offCameraKeys: try keys(row["off_camera_keys"]?.stringValue),
                commentary: row["video_type"]?.stringValue.flatMap(VideoType.init(rawValue:))?.voicesAreCommentary == true))
        })
    }
}
