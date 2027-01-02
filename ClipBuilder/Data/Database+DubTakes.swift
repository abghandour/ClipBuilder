import CryptoKit
import Foundation

extension Database {
    nonisolated static let dubTakesSchema = """
    CREATE TABLE IF NOT EXISTS dub_takes (
        id TEXT PRIMARY KEY NOT NULL,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        transcription_key TEXT NOT NULL,
        row_start REAL NOT NULL, row_end REAL NOT NULL, language TEXT NOT NULL,
        speaker_key TEXT NOT NULL, text TEXT NOT NULL, voice TEXT NOT NULL,
        model TEXT NOT NULL, settings_hash TEXT NOT NULL,
        audio_file TEXT NOT NULL, alignment_json TEXT, edited INTEGER NOT NULL DEFAULT 0, drive_file_id TEXT,
        created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
        UNIQUE(video_id, transcription_key, row_start, row_end, language, voice, model, settings_hash)
    );
    CREATE TABLE IF NOT EXISTS dub_speaker_overrides (
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        transcription_key TEXT NOT NULL, row_start REAL NOT NULL, row_end REAL NOT NULL,
        language TEXT NOT NULL, speaker_key TEXT NOT NULL, updated_at TEXT NOT NULL,
        PRIMARY KEY(video_id, transcription_key, row_start, row_end, language)
    );
    -- Every voice paid for, on this Mac only: dub_takes holds one per line,
    -- so other words for it would replace the voice (Better-Dubs-Plan, part 1).
    CREATE TABLE IF NOT EXISTS dub_take_versions (
        version TEXT PRIMARY KEY NOT NULL,
        id TEXT NOT NULL,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        transcription_key TEXT NOT NULL,
        row_start REAL NOT NULL, row_end REAL NOT NULL, language TEXT NOT NULL,
        speaker_key TEXT NOT NULL, text TEXT NOT NULL, voice TEXT NOT NULL,
        model TEXT NOT NULL, settings_hash TEXT NOT NULL,
        audio_file TEXT NOT NULL, alignment_json TEXT, created_at TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS dub_take_versions_video ON dub_take_versions(video_id);
    """

    /// A durable profile folder beside its library, independent of the disposable cache.
    var dubTakesDirectory: URL {
        path.deletingPathExtension().appendingPathComponent("dub-takes", isDirectory: true)
    }

    func dubVideoHash(_ id: Int64) throws -> String {
        guard let hash = try connection.query("SELECT hash FROM videos WHERE id = ? AND hidden = 0", [.integer(id)])
            .first?["hash"]?.stringValue else { throw ScriptError.invalid("The dub source was removed from this profile.") }
        return hash
    }

    func fetchDubTakes(videoID: Int64) throws -> [DubTake] {
        try connection.query("SELECT * FROM dub_takes WHERE video_id = ? ORDER BY updated_at DESC, rowid DESC",
                             [.integer(videoID)]).map(Self.dubTake)
    }

    private nonisolated static func dubTake(_ row: [String: SQLValue]) -> DubTake {
        DubTake(id: row["id"]?.stringValue ?? "",
            source: DubTakeSource(videoID: row["video_id"]?.intValue ?? 0, transcriptionKey: row["transcription_key"]?.stringValue ?? "",
                rowStart: row["row_start"]?.doubleValue ?? 0, rowEnd: row["row_end"]?.doubleValue ?? 0,
                language: row["language"]?.stringValue ?? "", text: row["text"]?.stringValue ?? ""),
            speakerKey: row["speaker_key"]?.stringValue ?? "unknown", text: row["text"]?.stringValue ?? "",
            voice: row["voice"]?.stringValue ?? "", model: row["model"]?.stringValue ?? "",
            settingsHash: row["settings_hash"]?.stringValue ?? "", audioFile: row["audio_file"]?.stringValue ?? "",
            alignment: row["alignment_json"]?.stringValue.flatMap { try? JSONDecoder().decode(DubTakeAlignment.self, from: Data($0.utf8)) },
            edited: row["edited"]?.intValue == 1, driveFileID: row["drive_file_id"]?.stringValue)
    }

    // MARK: Every paid voice

    /// The voices paid for on this Mac, the replaced ones too, newest first.
    /// Each names its own audio file; `id` is that of the line's take.
    func fetchDubTakeVersions(videoID: Int64) throws -> [DubTake] {
        try connection.query("SELECT * FROM dub_take_versions WHERE video_id = ? ORDER BY created_at DESC, rowid DESC",
                             [.integer(videoID)]).map(Self.dubTake)
    }

    /// Keeps a copy of a take's voice that later words never replace. On
    /// APFS the copy takes no space of its own.
    /// Returns the name of the copy.
    @discardableResult
    func keepDubTakeVersion(_ take: DubTake) throws -> String {
        guard take.audioFile == URL(fileURLWithPath: take.audioFile).lastPathComponent else {
            throw ScriptError.invalid("A dub take must reference an audio leaf name.")
        }
        // Its folder may be another library's by now.
        guard !connection.isClosed else { throw CancellationError() }
        let folder = dubTakesDirectory, audio = folder.appendingPathComponent(take.audioFile)
        let bytes = try Data(contentsOf: audio, options: .mappedIfSafe)
        guard !bytes.isEmpty else { throw ScriptError.invalid("The voice to keep is empty.") }
        let version = DubTake.digest([take.id, take.text, SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()])
        let copy = folder.appendingPathComponent(version + ".caf")
        if !FileManager.default.fileExists(atPath: copy.path) { try FileManager.default.copyItem(at: audio, to: copy) }
        let alignment = try take.alignment.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try connection.execute("""
            INSERT OR IGNORE INTO dub_take_versions (version, id, video_id, transcription_key, row_start, row_end, language,
                speaker_key, text, voice, model, settings_hash, audio_file, alignment_json, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(version), .text(take.id)] + sourceBindings(take.source) + [
                .text(take.speakerKey), .text(take.text), .text(take.voice), .text(take.model), .text(take.settingsHash),
                .text(copy.lastPathComponent), alignment.map(SQLValue.text) ?? .null,
                .text(Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true)))])
        return copy.lastPathComponent
    }

    /// Before `other` takes this library's place: the voices of lines it has
    /// newer words for are kept as versions, since their files are replaced.
    func keepVoicesReplaced(by other: URL) throws {
        let theirs = try ChannelImport.Voice.all(in: other)
        guard !theirs.isEmpty else { return }
        for take in try connection.query("SELECT * FROM dub_takes") {
            let own = Self.dubTake(take)
            guard let new = theirs[own.id], new.file == own.audioFile, (take["updated_at"]?.stringValue ?? "") < new.updated,
                  own.text != new.text || own.alignment != new.alignment,
                  let size = (try? FileManager.default.attributesOfItem(atPath: dubTakesDirectory.appendingPathComponent(own.audioFile).path))?[.size] as? NSNumber,
                  size.int64Value > 0 else { continue }
            try keepDubTakeVersion(own)
        }
    }

    /// Forgets the voices kept for a take that was deleted, and returns their files.
    func deleteDubTakeVersions(takeID: String) throws -> [String] {
        let files = try connection.query("SELECT audio_file FROM dub_take_versions WHERE id = ?", [.text(takeID)])
            .compactMap { $0["audio_file"]?.stringValue }
        try connection.execute("DELETE FROM dub_take_versions WHERE id = ?", [.text(takeID)])
        return files
    }

    /// Which voice each speaker was dubbed with in each video, most recent first.
    func fetchDubVoiceHistory() throws -> [DubVoiceUse] {
        var uses: [DubVoiceUse] = []
        var index: [String: Int] = [:]
        for row in try connection.query("""
            SELECT speaker_key, voice, video_id, row_start, row_end FROM dub_takes
            ORDER BY updated_at DESC, rowid DESC
            """) {
            guard let speaker = row["speaker_key"]?.stringValue, let voice = row["voice"]?.stringValue,
                  let videoID = row["video_id"]?.intValue, let start = row["row_start"]?.doubleValue,
                  let end = row["row_end"]?.doubleValue, start < end else { continue }
            let key = "\(videoID)|\(voice)|\(speaker)"
            if let at = index[key] {
                uses[at].spans.append(start..<end)
            } else {
                index[key] = uses.count
                uses.append(DubVoiceUse(speakerKey: speaker, voice: voice, videoID: videoID, spans: [start..<end]))
            }
        }
        return uses
    }

    /// `keepsReview` false: words that are no review replace reviewed ones.
    /// The downloaded sound of a teammate's take, only while its row is still
    /// the one it was downloaded for: a sync can bring other words meanwhile.
    /// False when it is not; a review or another speaker changes no sound.
    func storeSharedDubTake(_ take: DubTake, sound: Data) throws -> Bool {
        guard !connection.isClosed else { throw CancellationError() }
        guard !take.audioFile.isEmpty, take.audioFile == URL(fileURLWithPath: take.audioFile).lastPathComponent else {
            throw ScriptError.invalid("A dub take must reference an audio leaf name.")
        }
        guard (try? dubVideoHash(take.source.videoID)) != nil,
              let now = try fetchDubTakes(videoID: take.source.videoID).first(where: { $0.id == take.id }),
              now.text == take.text, now.audioFile == take.audioFile, now.alignment == take.alignment,
              now.driveFileID == take.driveFileID else { return false }
        try FileManager.default.createDirectory(at: dubTakesDirectory, withIntermediateDirectories: true)
        try sound.write(to: dubTakesDirectory.appendingPathComponent(take.audioFile), options: .atomic)
        return true
    }

    /// A take's sound and its row, in one step: the library cannot close
    /// between them. Without the row the sound there was comes back.
    func publishDubTake(_ take: DubTake, sound: Data, keepsReview: Bool = true) throws {
        guard !connection.isClosed else { throw CancellationError() }
        guard !take.audioFile.isEmpty, take.audioFile == URL(fileURLWithPath: take.audioFile).lastPathComponent else {
            throw ScriptError.invalid("A dub take must reference an audio leaf name.")
        }
        let file = dubTakesDirectory.appendingPathComponent(take.audioFile)
        let before = try? Data(contentsOf: file)
        try FileManager.default.createDirectory(at: dubTakesDirectory, withIntermediateDirectories: true)
        try sound.write(to: file, options: .atomic)
        do { try upsertDubTake(take, keepsReview: keepsReview) } catch {
            if let before { try? before.write(to: file, options: .atomic) } else { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }

    func upsertDubTake(_ take: DubTake, keepsReview: Bool = true) throws {
        guard !take.audioFile.isEmpty, take.audioFile == URL(fileURLWithPath: take.audioFile).lastPathComponent else {
            throw ScriptError.invalid("A dub take must reference an audio leaf name.")
        }
        _ = try dubVideoHash(take.source.videoID) // Do not resurrect a source removed during a request.
        let alignment = try take.alignment.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        let now = Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))
        try connection.execute("""
            INSERT INTO dub_takes (id, video_id, transcription_key, row_start, row_end, language, speaker_key,
                text, voice, model, settings_hash, audio_file, alignment_json, edited, created_at, updated_at, drive_file_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET speaker_key=excluded.speaker_key, text=excluded.text,
                audio_file=excluded.audio_file, alignment_json=excluded.alignment_json, drive_file_id=excluded.drive_file_id,
                edited=\(keepsReview ? "MAX(dub_takes.edited, excluded.edited)" : "excluded.edited"), updated_at=excluded.updated_at
            """, [.text(take.id), .integer(take.source.videoID), .text(take.source.transcriptionKey),
                  .real(take.source.rowStart), .real(take.source.rowEnd), .text(take.source.language),
                  .text(take.speakerKey), .text(take.text), .text(take.voice), .text(take.model),
                  .text(take.settingsHash), .text(take.audioFile), alignment.map(SQLValue.text) ?? .null,
                  .integer(take.edited ? 1 : 0), .text(now), .text(now), take.driveFileID.map(SQLValue.text) ?? .null])
    }

    /// Publish only if this is still the uploaded version, never resurrect a
    /// take removed with its video or overwrite an edit made during transfer.
    func setDubTakeDriveFile(_ id: String, for take: DubTake) throws {
        guard let current = try fetchDubTakes(videoID: take.source.videoID).first(where: { $0.id == take.id }),
              current.text == take.text, current.audioFile == take.audioFile,
              current.alignment == take.alignment, current.driveFileID == nil else { return }
        try connection.execute("""
            UPDATE dub_takes SET drive_file_id = ?, updated_at = ?
            WHERE id = ? AND drive_file_id IS NULL
            """, [.text(id), .text(Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))),
                  .text(take.id)])
    }

    func dubSpeakerOverride(_ source: DubTakeSource) throws -> String? {
        try connection.query("""
            SELECT speaker_key FROM dub_speaker_overrides WHERE video_id = ? AND transcription_key = ?
                AND row_start = ? AND row_end = ? AND language = ?
            """, sourceBindings(source)).first?["speaker_key"]?.stringValue
    }

    /// Speakers chosen in Dub Review for one video's lines.
    func fetchDubSpeakerOverrides(videoID: Int64) throws -> [DubSpeakerOverride] {
        try connection.query("SELECT * FROM dub_speaker_overrides WHERE video_id = ?", [.integer(videoID)]).compactMap { row in
            guard let start = row["row_start"]?.doubleValue, let end = row["row_end"]?.doubleValue,
                  let speaker = row["speaker_key"]?.stringValue else { return nil }
            return DubSpeakerOverride(transcriptionKey: row["transcription_key"]?.stringValue ?? "", rowStart: start, rowEnd: end,
                                      language: row["language"]?.stringValue ?? "", speakerKey: speaker)
        }
    }

    func rememberDubReview(_ lines: [DubLine]) throws {
        try connection.transaction {
            for line in lines {
                guard let source = line.takeSource else { continue }
                let textChanged = line.plannedText.map { DubTakeCutter.normalized($0) != DubTakeCutter.normalized(line.text) } ?? false
                let speakerChanged = line.plannedSpeaker.map { $0 != line.speakerKey } ?? false
                guard textChanged || speakerChanged else { continue }
                // Reworded Nano words are kept with them (`DubLineEdits`).
                if let id = line.takeID, line.wordsEdit == nil {
                    try connection.execute("UPDATE dub_takes SET edited = 1, speaker_key = ?, updated_at = ? WHERE id = ?",
                        [.text(line.speakerKey), .text(Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))), .text(id)])
                }
                if speakerChanged {
                    try connection.execute("""
                        INSERT INTO dub_speaker_overrides (video_id, transcription_key, row_start, row_end, language, speaker_key, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(video_id, transcription_key, row_start, row_end, language)
                        DO UPDATE SET speaker_key=excluded.speaker_key, updated_at=excluded.updated_at
                        """, sourceBindings(source) + [.text(line.speakerKey), .text(Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true)))])
                }
            }
        }
    }

    private func sourceBindings(_ source: DubTakeSource) -> [SQLValue] {
        [.integer(source.videoID), .text(source.transcriptionKey), .real(source.rowStart),
         .real(source.rowEnd), .text(source.language)]
    }

    func dubTakeAudioFiles(videoIDs: [Int64]) throws -> [String] {
        try videoIDs.flatMap { id in
            try connection.query("""
                SELECT audio_file FROM dub_takes WHERE video_id = ?1
                UNION SELECT audio_file FROM dub_take_versions WHERE video_id = ?1
                """, [.integer(id)])
                .compactMap { $0["audio_file"]?.stringValue }
        }
    }

    func deleteDubTakes(videoIDs: [Int64]) throws {
        for id in videoIDs {
            try connection.execute("DELETE FROM dub_takes WHERE video_id = ?", [.integer(id)])
            try connection.execute("DELETE FROM dub_take_versions WHERE video_id = ?", [.integer(id)])
            try connection.execute("DELETE FROM dub_speaker_overrides WHERE video_id = ?", [.integer(id)])
        }
    }

    /// Of `files`, the ones safe to delete: no dub take row names them any
    /// more. Judged from this database, never from app memory.
    func unusedDubTakeFiles(_ files: [String]) throws -> [String] {
        guard !files.isEmpty else { return [] }
        let named = Set(try connection.query("SELECT audio_file FROM dub_takes UNION SELECT audio_file FROM dub_take_versions").compactMap { $0["audio_file"]?.stringValue })
        return Set(files).subtracting(named).sorted()
    }

    func deleteDubTakeAudioFiles(_ names: [String]) throws {
        for name in Set(names) where name == URL(fileURLWithPath: name).lastPathComponent {
            let url = dubTakesDirectory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }
}

nonisolated struct DubSpeakerOverride: Sendable, Equatable {
    var transcriptionKey: String
    var rowStart: Double
    var rowEnd: Double
    var language: String
    var speakerKey: String
}
