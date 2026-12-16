import Foundation

extension Database {
    static let transcriptPickTag = "transcript-pick"

    /// The video's picks in this project, plus legacy picks no project owns
    /// yet. `projectID == nil` reads every project's picks (id lookups).
    /// With a project, only picks of the active transcript set (see
    /// `activeSetPickPredicate`).
    func fetchTranscriptPicks(projectID: Int64?, videoID: Int64) throws -> [TranscriptPick] {
        guard let projectID else {
            return try connection.query("SELECT * FROM transcript_picks WHERE video_id = ? ORDER BY position, id",
                                        [.integer(videoID)]).map(Self.transcriptPick)
        }
        // A unit's picks come back together even when a sync left another
        // unit's between them: the list, the reel and the footage all read
        // the picks in this order.
        return TranscriptPickUnits.contiguous(try connection.query("""
            SELECT * FROM transcript_picks WHERE video_id = ? AND (project_id = ? OR project_id IS NULL)
                AND \(Self.activeSetPickPredicate)
            ORDER BY position, id
            """, [.integer(videoID), .integer(projectID)]).map(Self.transcriptPick))
    }

    /// What Express's Transcript tab shows, read in one call: the active
    /// set's key, its rows and the picks made on it. Read apart, a pin
    /// changed in between would pair one set's picks with another's key,
    /// and the shown-set guard would then pass writes aimed at the wrong list.
    func expressTranscript(projectID: Int64, videoID: Int64) throws -> (setKey: String?, rows: [TranscriptRow], picks: [TranscriptPick]) {
        try connection.transaction {
            let key = try activeTranscription(videoID: videoID).key
            return (key, try fetchTranscripts(videoID: videoID, transcriptionKey: key),
                    try fetchTranscriptPicks(projectID: projectID, videoID: videoID))
        }
    }

    /// The active set's key and the picks made on it, read together (as
    /// `expressTranscript`), so a later write can require that set.
    func transcriptPicksWithSet(projectID: Int64, videoID: Int64) throws -> (setKey: String?, picks: [TranscriptPick]) {
        try connection.transaction {
            (try activeTranscription(videoID: videoID).key, try fetchTranscriptPicks(projectID: projectID, videoID: videoID))
        }
    }

    /// A pick belongs to the list unless it was made on another transcript
    /// set that still exists. Picks with no recorded set, or whose set was
    /// deleted, stay visible: unknown provenance is not wrong provenance.
    static let activeSetPickPredicate = """
        (transcript_picks.transcription_key IS NULL
            OR transcript_picks.transcription_key IS (\(resolvedTranscriptionKeySQL(videoID: "transcript_picks.video_id")))
            OR NOT EXISTS (SELECT 1 FROM transcripts t WHERE t.video_id = transcript_picks.video_id
                AND t.transcription_key = transcript_picks.transcription_key))
        """

    /// The set the caller's screen shows must still be the active one:
    /// the lists below are read through it, and a pin changed elsewhere
    /// (Team Sync, the Transcript sheet) would aim a write at picks the
    /// user is not looking at. Returns the set to stamp new picks with.
    private func requireShownSet(_ set: TranscriptPickSet, videoID: Int64) throws -> String? {
        let active = try activeTranscription(videoID: videoID).key
        if case .shown(let shown) = set, shown != active { throw TranscriptPickSetError.changed }
        return active
    }

    /// Before the active set changes: picks nobody stamped (and picks of a
    /// deleted set) were made on the set in use now, so they stay with it.
    func claimTranscriptPicks(videoID: Int64, key: String) throws {
        try connection.execute("""
            UPDATE transcript_picks SET transcription_key = ? WHERE video_id = ?
                AND (transcription_key IS NULL
                    OR NOT EXISTS (SELECT 1 FROM transcripts t WHERE t.video_id = transcript_picks.video_id
                        AND t.transcription_key = transcript_picks.transcription_key))
            """, [.text(key), .integer(videoID)])
    }

    /// Legacy picks (from before picks were per project) join the first
    /// project that writes to the video's list.
    private func adoptLegacyTranscriptPicks(projectID: Int64, videoID: Int64) throws {
        try connection.execute("UPDATE transcript_picks SET project_id = ? WHERE video_id = ? AND project_id IS NULL",
                               [.integer(projectID), .integer(videoID)])
    }

    private func adoptLegacyTranscriptPicks(projectID: Int64, pickID: Int64) throws {
        guard let videoID = try connection.query(
            "SELECT video_id FROM transcript_picks WHERE id = ? AND (project_id = ? OR project_id IS NULL)",
            [.integer(pickID), .integer(projectID)]).first?["video_id"]?.intValue else { return }
        try adoptLegacyTranscriptPicks(projectID: projectID, videoID: videoID)
    }

    /// Appends at the end of the list. `kept` is false for the half of a split
    /// unchecked pick.
    func addTranscriptPick(projectID: Int64, videoID: Int64, start: Double, end: Double, kept: Bool = true,
                           set: TranscriptPickSet = .active) throws -> TranscriptPick {
        try connection.transaction {
            let setKey = try requireShownSet(set, videoID: videoID)
            try adoptLegacyTranscriptPicks(projectID: projectID, videoID: videoID)
            let position = (try connection.query(
                "SELECT MAX(position) AS n FROM transcript_picks WHERE video_id = ? AND project_id = ?",
                [.integer(videoID), .integer(projectID)]).first?["n"]?.intValue ?? -1) + 1
            try connection.execute("""
                INSERT INTO transcript_picks (video_id, project_id, position, start_time, end_time, original_start, original_end, kept, transcription_key)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.integer(videoID), .integer(projectID), .integer(position), .real(start), .real(end),
                      .real(start), .real(end), .integer(kept ? 1 : 0), setKey.map(SQLValue.text) ?? .null])
            let id = connection.lastInsertRowID
            guard let pick = try transcriptPick(id: id) else { throw WizardSelectionError.missingSelection }
            return pick
        }
    }

    /// Several passages added as one unit, in the order given: consecutive
    /// picks at the end of the list sharing a new group key. All or nothing.
    func addTranscriptPickGroup(projectID: Int64, videoID: Int64, ranges: [ClosedRange<Double>],
                                set: TranscriptPickSet = .active) throws -> [TranscriptPick] {
        try connection.transaction {
            let setKey = try requireShownSet(set, videoID: videoID)
            try adoptLegacyTranscriptPicks(projectID: projectID, videoID: videoID)
            let first = (try connection.query(
                "SELECT MAX(position) AS n FROM transcript_picks WHERE video_id = ? AND project_id = ?",
                [.integer(videoID), .integer(projectID)]).first?["n"]?.intValue ?? -1) + 1
            let group: SQLValue = ranges.count > 1 ? .text(UUID().uuidString.lowercased()) : .null
            var picks: [TranscriptPick] = []
            for (offset, range) in ranges.enumerated() {
                try connection.execute("""
                    INSERT INTO transcript_picks (video_id, project_id, position, start_time, end_time, original_start, original_end, kept, transcription_key, group_key)
                    VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?)
                    """, [.integer(videoID), .integer(projectID), .integer(first + Int64(offset)),
                          .real(range.lowerBound), .real(range.upperBound), .real(range.lowerBound), .real(range.upperBound),
                          setKey.map(SQLValue.text) ?? .null, group])
                guard let pick = try transcriptPick(id: connection.lastInsertRowID) else { throw WizardSelectionError.missingSelection }
                picks.append(pick)
            }
            return picks
        }
    }

    /// Link (`key` set) or unlink (nil) `ids`: see `TranscriptPickUnits.linking`.
    /// Only rows that change are written.
    func setTranscriptPicksLinked(projectID: Int64, videoID: Int64, ids: [Int64], key: String?) throws {
        try connection.transaction {
            try adoptLegacyTranscriptPicks(projectID: projectID, videoID: videoID)
            let current = try fetchTranscriptPicks(projectID: projectID, videoID: videoID)
            try writeTranscriptPickOrder(TranscriptPickUnits.linking(current, ids: ids, key: key), over: current)
        }
    }

    private func writeTranscriptPickOrder(_ picks: [TranscriptPick], over current: [TranscriptPick]) throws {
        let before = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for pick in picks where before[pick.id]?.position != pick.position || before[pick.id]?.groupKey != pick.groupKey {
            try connection.execute("UPDATE transcript_picks SET position = ?, group_key = ? WHERE id = ?",
                                   [.integer(Int64(pick.position)), pick.groupKey.map(SQLValue.text) ?? .null, .integer(pick.id)])
        }
    }

    /// One more passage for a unit (`unit` = its pick ids): a new pick right
    /// after the unit's last, sharing its group key; a pick that stood alone
    /// gets a key first. Checked like the unit. Returns the new pick.
    func addTranscriptPassage(projectID: Int64, videoID: Int64, unit: [Int64], range: ClosedRange<Double>,
                              set: TranscriptPickSet = .active) throws -> TranscriptPick {
        try connection.transaction {
            let setKey = try requireShownSet(set, videoID: videoID)
            try adoptLegacyTranscriptPicks(projectID: projectID, videoID: videoID)
            let current = try fetchTranscriptPicks(projectID: projectID, videoID: videoID)
            let members = current.filter { unit.contains($0.id) }
            guard !members.isEmpty else { throw WizardSelectionError.missingSelection }
            let key = members.compactMap(\.groupKey).first ?? UUID().uuidString.lowercased()
            try connection.execute("""
                INSERT INTO transcript_picks (video_id, project_id, position, start_time, end_time, original_start, original_end, kept, transcription_key, group_key)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.integer(videoID), .integer(projectID), .integer(Int64(current.count)),
                      .real(range.lowerBound), .real(range.upperBound), .real(range.lowerBound), .real(range.upperBound),
                      .integer(members.contains(where: \.kept) ? 1 : 0), setKey.map(SQLValue.text) ?? .null, .text(key)])
            let id = connection.lastInsertRowID
            guard let added = try transcriptPick(id: id) else { throw WizardSelectionError.missingSelection }
            let ordered = TranscriptPickUnits.adding(added, to: current, unit: members.map(\.id))
            try writeTranscriptPickOrder(ordered, over: current + [added])
            guard let stored = try transcriptPick(id: id) else { throw WizardSelectionError.missingSelection }
            return stored
        }
    }

    /// Split: the pick keeps `start...time` and a new pick with
    /// `time...end` lands right after it in the stored list, all or nothing.
    /// In separate writes, a set change between them left only the shortened
    /// half. The order comes from the table, not the caller: a queued split
    /// carries a list from before the writes queued ahead of it.
    func splitTranscriptPick(projectID: Int64, videoID: Int64, id: Int64, start: Double, at time: Double, end: Double,
                             kept: Bool, set: TranscriptPickSet) throws -> TranscriptPick {
        try connection.transaction {
            let setKey = try requireShownSet(set, videoID: videoID)
            try adoptLegacyTranscriptPicks(projectID: projectID, videoID: videoID)
            guard try !connection.query("SELECT 1 FROM transcript_picks WHERE id = ? AND project_id = ? AND video_id = ?",
                                        [.integer(id), .integer(projectID), .integer(videoID)]).isEmpty else {
                throw WizardSelectionError.missingSelection
            }
            let before = try fetchTranscriptPicks(projectID: projectID, videoID: videoID).map(\.id)
            try connection.execute("UPDATE transcript_picks SET start_time = ?, end_time = ? WHERE id = ? AND project_id = ?",
                                   [.real(start), .real(time), .integer(id), .integer(projectID)])
            // The second half stays in the unit the pick belongs to. A key no
            // other pick shares (its partner was deleted) is no unit: the
            // halves stay apart, as for a pick that never had one.
            try connection.execute("""
                INSERT INTO transcript_picks (video_id, project_id, position, start_time, end_time, original_start, original_end, kept, transcription_key, group_key)
                VALUES (?, ?, 0, ?, ?, ?, ?, ?, ?, (SELECT t.group_key FROM transcript_picks t WHERE t.id = ?
                    AND (SELECT COUNT(*) FROM transcript_picks u WHERE u.group_key = t.group_key
                         AND u.video_id = t.video_id AND u.project_id IS t.project_id) >= 2))
                """, [.integer(videoID), .integer(projectID), .real(time), .real(end),
                      .real(time), .real(end), .integer(kept ? 1 : 0), setKey.map(SQLValue.text) ?? .null, .integer(id)])
            let added = connection.lastInsertRowID
            var ids = before
            ids.insert(added, at: ids.firstIndex(of: id).map { $0 + 1 } ?? ids.count)
            let current = try fetchTranscriptPicks(projectID: projectID, videoID: videoID).map(\.id)
            let ordered = ids.filter { current.contains($0) } + current.filter { !ids.contains($0) }
            for (position, pickID) in ordered.enumerated() {
                try connection.execute("UPDATE transcript_picks SET position = ? WHERE id = ? AND project_id = ?",
                                       [.integer(Int64(position)), .integer(pickID), .integer(projectID)])
            }
            guard let pick = try transcriptPick(id: added) else { throw WizardSelectionError.missingSelection }
            return pick
        }
    }

    func transcriptPick(id: Int64) throws -> TranscriptPick? {
        try connection.query("SELECT * FROM transcript_picks WHERE id = ?", [.integer(id)]).first.map(Self.transcriptPick)
    }

    func setTranscriptPickRange(projectID: Int64, id: Int64, start: Double, end: Double) throws {
        try connection.transaction {
            try adoptLegacyTranscriptPicks(projectID: projectID, pickID: id)
            // Ownership guard: a stale caller never edits another project's pick.
            try connection.execute("UPDATE transcript_picks SET start_time = ?, end_time = ? WHERE id = ? AND (project_id = ? OR project_id IS NULL)",
                                   [.real(start), .real(end), .integer(id), .integer(projectID)])
        }
    }

    /// Checked picks become footage; unchecked ones stay in the list.
    func setTranscriptPickKept(projectID: Int64, id: Int64, kept: Bool) throws {
        try connection.transaction {
            try adoptLegacyTranscriptPicks(projectID: projectID, pickID: id)
            try connection.execute("UPDATE transcript_picks SET kept = ? WHERE id = ? AND (project_id = ? OR project_id IS NULL)",
                                   [.integer(kept ? 1 : 0), .integer(id), .integer(projectID)])
        }
    }

    /// Rewrites positions in the given order; picks not listed keep their place after them.
    func reorderTranscriptPicks(projectID: Int64, videoID: Int64, ids: [Int64]) throws {
        try connection.transaction {
            try adoptLegacyTranscriptPicks(projectID: projectID, videoID: videoID)
            let current = try fetchTranscriptPicks(projectID: projectID, videoID: videoID).map(\.id)
            let ordered = ids.filter { current.contains($0) } + current.filter { !ids.contains($0) }
            for (position, id) in ordered.enumerated() {
                try connection.execute("UPDATE transcript_picks SET position = ? WHERE id = ? AND (project_id = ? OR project_id IS NULL)",
                                       [.integer(Int64(position)), .integer(id), .integer(projectID)])
            }
        }
    }

    /// Undo and Redo: makes this project's list for the video match `picks`
    /// (order, range, check mark). Picks not listed are deleted; a listed
    /// pick that is gone comes back, under its old row id when that is free.
    /// Rows that already match are not written, so nothing is queued for
    /// sync without a change. Returns the list and any ids that changed.
    ///
    /// `expected` is the list the caller believes is stored. If the rows
    /// differ (a Team Sync pull the screen never showed), nothing is
    /// written and `TranscriptPickRestoreError.changed` carries the real
    /// list: restoring would delete a pick the user never saw.
    ///
    /// `reservedIDs` are the pick ids the Undo history still names. A pick
    /// that cannot have its old id back takes one above all of them and the
    /// table's: SQLite reuses the highest deleted id, and remapping the
    /// history onto an id another state already holds would merge two picks.
    func restoreTranscriptPicks(projectID: Int64, videoID: Int64, expected: [TranscriptPick],
                                picks: [TranscriptPick],
                                set: TranscriptPickSet = .active,
                                reservedIDs: Set<Int64> = []) throws -> (picks: [TranscriptPick], remapped: [Int64: Int64]) {
        try connection.transaction {
            let setKey = try requireShownSet(set, videoID: videoID)
            try adoptLegacyTranscriptPicks(projectID: projectID, videoID: videoID)
            let current = try fetchTranscriptPicks(projectID: projectID, videoID: videoID)
            // A teammate's Link/Unlink changes only group_key; it counts too.
            let stored = current.map { TranscriptPickRestoreError.Row(id: $0.id, start: $0.start, end: $0.end,
                                                                      kept: $0.kept, groupKey: $0.groupKey) }
            let believed = expected.map { TranscriptPickRestoreError.Row(id: $0.id, start: $0.start, end: $0.end,
                                                                         kept: $0.kept, groupKey: $0.groupKey) }
            guard stored == believed else { throw TranscriptPickRestoreError.changed(current) }
            let wanted = Set(picks.map(\.id))
            for pick in current where !wanted.contains(pick.id) {
                try connection.execute("DELETE FROM transcript_picks WHERE id = ? AND project_id = ?",
                                       [.integer(pick.id), .integer(projectID)])
            }
            let existing = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
            var remapped: [Int64: Int64] = [:]
            for (position, pick) in picks.enumerated() {
                if let row = existing[pick.id] {
                    guard row.position != position || row.start != pick.start || row.end != pick.end || row.kept != pick.kept
                            || row.groupKey != pick.groupKey else { continue }
                    try connection.execute("""
                        UPDATE transcript_picks SET position = ?, start_time = ?, end_time = ?, kept = ?, group_key = ?
                        WHERE id = ? AND project_id = ?
                        """, [.integer(Int64(position)), .real(pick.start), .real(pick.end), .integer(pick.kept ? 1 : 0),
                              pick.groupKey.map(SQLValue.text) ?? .null, .integer(pick.id), .integer(projectID)])
                } else {
                    // Another project's pick may have taken the id since.
                    let free = try connection.query("SELECT 1 FROM transcript_picks WHERE id = ?", [.integer(pick.id)]).isEmpty
                    let id: Int64
                    if free {
                        id = pick.id
                    } else {
                        let tableMax = try connection.query("SELECT MAX(id) AS m FROM transcript_picks").first?["m"]?.intValue ?? 0
                        id = max(tableMax, reservedIDs.max() ?? 0, remapped.values.max() ?? 0) + 1
                    }
                    try connection.execute("""
                        INSERT INTO transcript_picks (id, video_id, project_id, position, start_time, end_time, original_start, original_end, kept, transcription_key, group_key)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """, [.integer(id), .integer(videoID), .integer(projectID), .integer(Int64(position)),
                              .real(pick.start), .real(pick.end), .real(pick.originalStart), .real(pick.originalEnd),
                              .integer(pick.kept ? 1 : 0), setKey.map(SQLValue.text) ?? .null,
                              pick.groupKey.map(SQLValue.text) ?? .null])
                    if !free { remapped[pick.id] = id }
                }
            }
            return (try fetchTranscriptPicks(projectID: projectID, videoID: videoID), remapped)
        }
    }

    /// This project's list for the active transcript set, including legacy
    /// picks it would adopt. Picks of other sets are not on screen and stay.
    func deleteTranscriptPicks(projectID: Int64, videoID: Int64, set: TranscriptPickSet = .active) throws {
        try connection.transaction {
            _ = try requireShownSet(set, videoID: videoID)
            try connection.execute("DELETE FROM transcript_picks WHERE video_id = ? AND (project_id = ? OR project_id IS NULL) AND \(Self.activeSetPickPredicate)",
                                   [.integer(videoID), .integer(projectID)])
        }
    }

    /// Nano's Open In Express: this project's list for the active set
    /// becomes `ranges`, one kept pick each, in this order. All or nothing.
    func replaceTranscriptPicks(projectID: Int64, videoID: Int64, ranges: [ClosedRange<Double>],
                                set: TranscriptPickSet = .active) throws -> [TranscriptPick] {
        try connection.transaction {
            try replacingTranscriptPicks(projectID: projectID, videoID: videoID, ranges: ranges, set: set)
        }
    }

    /// Nano's Open In: replaces the video's picks with `ranges` only if they
    /// are still `expected` (what the user was asked about) on `setKey`;
    /// throws `NanoOpenPicksChanged` otherwise, so Express asks again. Picks
    /// that already match are left alone (ids, units, B-roll cuts). Returns
    /// whether it wrote.
    func replaceTranscriptPicksForNano(projectID: Int64, videoID: Int64, ranges: [ClosedRange<Double>],
                                       setKey: String?, expected: [TranscriptPick]) throws -> Bool {
        try connection.transaction {
            _ = try requireShownSet(.shown(setKey), videoID: videoID)
            let live = try fetchTranscriptPicks(projectID: projectID, videoID: videoID)
            guard live == expected else { throw NanoOpenPicksChanged() }
            if NanoOpenIn.picksMatch(live, passages: ranges) { return false }
            _ = try replacingTranscriptPicks(projectID: projectID, videoID: videoID, ranges: ranges, set: .shown(setKey))
            return true
        }
    }

    /// The body of `replaceTranscriptPicks`, inside the caller's transaction.
    private func replacingTranscriptPicks(projectID: Int64, videoID: Int64, ranges: [ClosedRange<Double>],
                                          set: TranscriptPickSet) throws -> [TranscriptPick] {
        do {
            let setKey = try requireShownSet(set, videoID: videoID)
            try connection.execute("DELETE FROM transcript_picks WHERE video_id = ? AND (project_id = ? OR project_id IS NULL) AND \(Self.activeSetPickPredicate)",
                                   [.integer(videoID), .integer(projectID)])
            let first = (try connection.query(
                "SELECT MAX(position) AS n FROM transcript_picks WHERE video_id = ? AND project_id = ?",
                [.integer(videoID), .integer(projectID)]).first?["n"]?.intValue ?? -1) + 1
            for (offset, range) in ranges.enumerated() where range.upperBound > range.lowerBound {
                try connection.execute("""
                    INSERT INTO transcript_picks (video_id, project_id, position, start_time, end_time, original_start, original_end, kept, transcription_key)
                    VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?)
                    """, [.integer(videoID), .integer(projectID), .integer(first + Int64(offset)),
                          .real(range.lowerBound), .real(range.upperBound), .real(range.lowerBound), .real(range.upperBound),
                          setKey.map(SQLValue.text) ?? .null])
            }
            return try fetchTranscriptPicks(projectID: projectID, videoID: videoID)
        }
    }

    func deleteTranscriptPick(projectID: Int64, id: Int64) throws {
        try connection.transaction {
            try adoptLegacyTranscriptPicks(projectID: projectID, pickID: id)
            try connection.execute("DELETE FROM transcript_picks WHERE id = ? AND (project_id = ? OR project_id IS NULL)",
                                   [.integer(id), .integer(projectID)])
        }
    }

    /// Each checked pick becomes a scene on the video's active run plus one
    /// selection with one take, in list order; unchecked picks are skipped.
    /// Earlier selections of this Mini batch are replaced.
    func replaceMiniTranscriptSelections(projectID: Int64, videoID: Int64, miniBatch: String,
                                         picks: [TranscriptPick], rows: [TranscriptRow],
                                         options: WizardStep1Options,
                                         reviewedCutsByPick: [Int64: [BRollCut]?] = [:]) throws -> [MiniWizardCandidate] {
        try connection.transaction {
            let savedByPick = try miniBRollByPick(projectID: projectID, miniBatch: miniBatch)
            let reviewed = try miniReviewedBRoll(projectID: projectID, miniBatch: miniBatch)
            try adoptLegacyTranscriptPicks(projectID: projectID, videoID: videoID)
            let previousPicks = try fetchTranscriptPicks(projectID: projectID, videoID: videoID)
            let previousSceneIDs = Dictionary(uniqueKeysWithValues: previousPicks.compactMap { pick in
                pick.sceneID.map { (pick.id, $0) }
            })
            let runID = try activeAnalysisRun(videoID: videoID).run?.id
            // Camera focus (grid, talker and rotation, ...) only frames scenes
            // tagged "podcast"; a pick from conversational footage must carry it
            // or the chosen focus is silently skipped.
            let video = try video(id: videoID)
            let hasTurns = try !fetchSpeakerTurns(videoID: videoID).isEmpty
            let conversational = video?.type == .podcast || video?.type == .interview || video?.type == .talkingHead || hasTurns
            try connection.execute("DELETE FROM wizard_selections WHERE project_id = ? AND mini_batch = ?",
                                   [.integer(projectID), .text(miniBatch)])
            var step1 = options
            step1.targetDurationSeconds = nil
            var candidates: [MiniWizardCandidate] = []
            // Only picks this project owns (after legacy adoption); a stale
            // caller's pick from another project is skipped.
            let owned = Set(try fetchTranscriptPicks(projectID: projectID, videoID: videoID).map(\.id))
            let ordered = TranscriptPickUnits.contiguous(
                picks.filter { $0.kept && $0.videoID == videoID && owned.contains($0.id) }
                    .sorted { ($0.position, $0.id) < ($1.position, $1.id) })
            for (index, pick) in ordered.enumerated() {
                guard pick.start.isFinite, pick.end.isFinite, pick.end > pick.start else { continue }
                let sceneID = try sceneID(videoID: videoID, runID: runID, start: pick.start, end: pick.end)
                try connection.execute("INSERT OR IGNORE INTO scene_tags (scene_id, tag) VALUES (?, ?)",
                                       [.integer(sceneID), .text(Self.transcriptPickTag)])
                if conversational {
                    try connection.execute("INSERT OR IGNORE INTO scene_tags (scene_id, tag) VALUES (?, ?)",
                                           [.integer(sceneID), .text("podcast")])
                }
                try connection.execute("UPDATE transcript_picks SET scene_id = ? WHERE id = ? AND project_id = ?",
                                       [.integer(sceneID), .integer(pick.id), .integer(projectID)])
                let name = MiniWizardTranscriptRules.title(for: pick, rows: rows, number: index + 1)
                var plan = MiniWizardTranscriptRules.plan(for: pick, sceneID: sceneID, name: name)
                for index in plan.clips.indices { plan.clips[index].miniPickID = pick.id }
                // A pick with a take keeps that take's answer, nil (never
                // reviewed, automatic B-roll) included; only a pick without
                // one borrows the cuts reviewed on its scene.
                let previousCuts: [BRollCut]?
                if let cuts = reviewedCutsByPick[pick.id] {
                    previousCuts = cuts
                } else if let cuts = savedByPick[pick.id] {
                    previousCuts = cuts
                } else {
                    previousCuts = previousSceneIDs[pick.id].flatMap { reviewed[$0] }
                }
                if let cuts = previousCuts {
                    for index in plan.clips.indices {
                        let clip = plan.clips[index]
                        plan.clips[index].brollCuts = MiniBRollRules.retained(cuts, in: clip.start...clip.end)
                    }
                }
                let id = try insertWizardSelection(projectID: projectID, name: name,
                    recipe: options.formatPreset ?? "custom", step1Options: step1, miniBatch: miniBatch)
                let take = try insertWizardSelectionTake(selectionID: id, plan: plan)
                guard let selection = try wizardSelection(id: id) else { throw WizardSelectionError.missingSelection }
                candidates.append(MiniWizardCandidate(selection: selection, take: take))
            }
            return candidates
        }
    }

    private nonisolated static func transcriptPick(_ row: [String: SQLValue]) -> TranscriptPick {
        TranscriptPick(id: row["id"]?.intValue ?? 0,
                       videoID: row["video_id"]?.intValue ?? 0,
                       position: Int(row["position"]?.intValue ?? 0),
                       start: row["start_time"]?.doubleValue ?? 0,
                       end: row["end_time"]?.doubleValue ?? 0,
                       originalStart: row["original_start"]?.doubleValue ?? 0,
                       originalEnd: row["original_end"]?.doubleValue ?? 0,
                       sceneID: row["scene_id"]?.intValue,
                       projectID: row["project_id"]?.intValue,
                       kept: (row["kept"]?.intValue ?? 1) != 0,
                       groupKey: row["group_key"]?.stringValue)
    }
}

/// Which transcript set a pick write is meant for.
nonisolated enum TranscriptPickSet: Sendable, Equatable {
    /// Whatever set is active when the write runs.
    case active
    /// The set the caller's list was read from; the write fails if another is active by then.
    case shown(String?)
}

/// Express's picks changed while Nano's Open In was asking about them.
nonisolated struct NanoOpenPicksChanged: LocalizedError {
    var errorDescription: String? { "Express's selections for this video changed; asking again." }
}

nonisolated enum TranscriptPickSetError: LocalizedError {
    case changed
    var errorDescription: String? { "The video's transcript changed. The list was reloaded; nothing was written." }
}

nonisolated enum TranscriptPickRestoreError: Error {
    /// The stored list is not the one Undo expected; it comes with the error.
    case changed([TranscriptPick])

    struct Row: Equatable {
        var id: Int64
        var start: Double
        var end: Double
        var kept: Bool
        var groupKey: String?
    }
}
