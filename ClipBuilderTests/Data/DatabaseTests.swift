import Foundation
import Testing
@testable import Clip_Builder

@Suite("Database")
struct DatabaseTests {
    @Test("VIP is per video, nullable, and a user override survives detection and reassignment")
    func vipRoster() async throws {
        let temp = try await TempDatabase()
        let db = temp.database
        let video = try await temp.seedVideo()
        let a = try await db.createPerson(name: "Guest")
        let b = try await db.createPerson(name: "Duplicate")
        try await db.replaceVideoPeople(videoID: video, entries: [(a.id, 0, nil, nil)])
        #expect(try await db.fetchVideoPeople(videoID: video).first?.vip == nil)
        try await db.replaceVideoPeople(videoID: video, vipEntries: [(a.id, 0, nil, nil, true, "ai")])
        #expect(try await db.fetchVideoPeople(videoID: video).first?.isVIP == true)
        try await db.setVideoPersonVIP(videoID: video, personID: a.id, vip: false, source: "user")
        try await db.replaceVideoPeople(videoID: video, vipEntries: [
            (a.id, 1, nil, nil, true, "ai"), (b.id, 2, nil, nil, true, "rules"),
        ])
        let roster = try await db.fetchVideoPeople(videoID: video)
        #expect(roster.first?.vip == false)
        #expect(roster.first?.vipSource == "user")
        let snapshot = try await db.mergePeople(sources: [a], into: b, renamingTo: nil)
        #expect(try await db.fetchVideoPeople(videoID: video).first?.vip == false)
        try await db.restorePeopleMerge(snapshot)
        #expect(try await db.fetchVideoPeople(videoID: video).first?.vipSource == "user")
        try await db.reassignPerson(videoID: video, from: a, to: b)
        let merged = try await db.fetchVideoPeople(videoID: video)
        #expect(merged.count == 1)
        #expect(merged.first?.vip == false)
        #expect(merged.first?.vipSource == "user")
        #expect(try await db.vipVideoCount(personID: b.id) == 0)
        try await db.replaceVideoPeople(videoID: video, vipEntries: [])
        #expect(try await db.fetchVideoPeople(videoID: video).first?.vipSource == "user")
        let second = try await temp.seedVideo()
        try await db.replaceVideoPeople(videoID: second, vipEntries: [(b.id, 0, nil, nil, true, "ai")])
        #expect(try await db.fetchVideoPeople(videoID: second).first?.vip == true)
        #expect(try await db.fetchVideoPeople(videoID: video).first?.vip == false)
        #expect(try await db.vipVideoCount(personID: b.id) == 1)
    }

    @Test func originalTranscriptAvailabilityReturnsDistinctVideoIDs() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        #expect(try await database.videoIDsWithOriginalTranscripts().isEmpty)
        let original = try await temp.seedVideo(sceneCount: 0)
        let translatedOnly = try await temp.seedVideo(sceneCount: 0)
        let mixed = try await temp.seedVideo(sceneCount: 0)
        _ = try await temp.seedVideo(sceneCount: 0) // No transcript at all.
        let rows = [TranscriptSegment(start: 0, end: 1, text: "First.", words: nil),
                    TranscriptSegment(start: 1, end: 2, text: "Second.", words: nil)]
        try await database.replaceTranscripts(videoID: original, transcriptionKey: "test-transcription", language: "fr", isTranslation: false,
            segments: rows, provider: "test", model: "test")
        try await database.replaceTranscripts(videoID: translatedOnly, transcriptionKey: "test-transcription", language: "en", isTranslation: true,
            segments: rows, provider: "test", model: "test")
        try await database.replaceTranscripts(videoID: mixed, transcriptionKey: "test-transcription", language: "en", isTranslation: false,
            segments: rows, provider: "test", model: "test")
        try await database.replaceTranscripts(videoID: mixed, transcriptionKey: "test-transcription", language: "fr", isTranslation: true,
            segments: rows, provider: "test", model: "test")
        #expect(try await database.videoIDsWithOriginalTranscripts() == Set([original, mixed]))

        // Translations alone must not keep a video ready after its original
        // transcript is removed or replaced by an empty transcription.
        try await database.replaceTranscripts(videoID: mixed, transcriptionKey: "test-transcription", language: "en", isTranslation: false,
            segments: [], provider: "test", model: "test")
        #expect(try await database.videoIDsWithOriginalTranscripts() == Set([original]))
        try await database.replaceTranscripts(videoID: original, transcriptionKey: "test-transcription", language: "fr", isTranslation: false,
            segments: [], provider: "test", model: "test")
        #expect(try await database.videoIDsWithOriginalTranscripts().isEmpty)
    }

    @Test("a new speaker map keeps the voices it learned nothing about, and never replaces one taught by hand")
    func rememberedVoicesSurviveARemap() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        func voice(_ key: String, _ vector: [Double], byHand: Int = 0) -> VoiceProfile {
            VoiceProfile(personKey: key, videoID: id, vector: vector, windows: 12, correctionWindows: byHand)
        }
        try await temp.database.replaceVoiceProfiles(videoID: id, transcriptionKey: nil, profiles: [
            voice("alice", [1, 0]), voice("bob", [0, 1], byHand: 4), voice("gone", [0.6, 0.8]),
        ])
        try await temp.database.rememberVoices(videoID: id, transcriptionKey: nil,
                                               profiles: [voice("bob", [1, 0])], people: ["alice", "bob"])
        let kept = try await temp.database.fetchVoiceProfiles(everyTranscript: true)
        #expect(kept.map(\.personKey).sorted() == ["alice", "bob"], "someone no longer in the video is forgotten")
        #expect(kept.first { $0.personKey == "bob" }?.vector == [0, 1])
        try await temp.database.rememberVoices(videoID: id, transcriptionKey: nil,
                                               profiles: [voice("bob", [1, 0], byHand: 2)], people: ["alice", "bob"])
        #expect(try await temp.database.fetchVoiceProfiles(everyTranscript: true).first { $0.personKey == "bob" }?.vector == [1, 0])
        // A map that heard every correction replaces a voice taught by mistake.
        try await temp.database.rememberVoices(videoID: id, transcriptionKey: nil, profiles: [voice("bob", [0, 1])],
                                               people: ["alice", "bob"], authoritative: true)
        #expect(try await temp.database.fetchVoiceProfiles(everyTranscript: true).first { $0.personKey == "bob" }?.vector == [0, 1])
    }

    @Test("naming an off-camera voice renames its turns only, and taking the name back forgets the voice")
    func nameVoice() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        let id = try await temp.seedVideo()
        let rows = [TranscriptSegment(start: 0, end: 4, text: "What a kick"), TranscriptSegment(start: 4, end: 8, text: "Huge")]
        try await database.replaceTranscripts(videoID: id, transcriptionKey: "t", language: "en", isTranslation: false,
                                              segments: rows, provider: "test", model: "test")
        let turns = [0, 1].map { cluster in
            var turn = SpeakerTurn(videoID: id, start: Double(cluster * 4), end: Double(cluster * 4 + 4), cluster: cluster, confidence: 1)
            turn.resolvedSide = .offCamera
            return turn
        }
        try await database.replaceSpeakerTurns(videoID: id, transcriptionKey: "t", turns: turns)
        let joe = try await database.createPerson(name: "Joe")
        try await database.nameVoice(videoID: id, transcriptionKey: "t", cluster: 0, person: joe)
        let named = try await database.fetchSpeakerTurns(videoID: id, transcriptionKey: "t")
        #expect(named.map(\.personKey) == [joe.key, nil] && named.first?.personName == "Joe")
        #expect(named.allSatisfy { $0.resolvedSide == .offCamera })
        let profile = VoiceProfile(personKey: joe.key, videoID: id, vector: [1, 0], windows: 5, correctionWindows: 5)
        #expect(try await database.learnNamedVoice(profile, transcriptionKey: "t", clusters: [0]))
        #expect(try await !database.learnNamedVoice(profile, transcriptionKey: "t", clusters: [0, 1]), "learned from a voice no longer called that")
        try await database.nameVoice(videoID: id, transcriptionKey: "t", cluster: 0, person: nil)
        #expect(try await database.fetchSpeakerTurns(videoID: id, transcriptionKey: "t").allSatisfy { $0.personKey == nil })
        #expect(try await database.fetchVoiceProfiles(everyTranscript: true).isEmpty)

        // Two voices given to Joe, one taken back: what both taught goes, and he is learned again from the other.
        try await database.nameVoice(videoID: id, transcriptionKey: "t", cluster: 0, person: joe)
        #expect(try await database.nameVoice(videoID: id, transcriptionKey: "t", cluster: 1, person: joe) == [joe.key])
        #expect(try await database.learnNamedVoice(profile, transcriptionKey: "t", clusters: [0, 1]))
        #expect(try await database.nameVoice(videoID: id, transcriptionKey: "t", cluster: 0, person: nil) == [joe.key])
        #expect(try await database.fetchVoiceProfiles(everyTranscript: true).isEmpty)
        #expect(try await !database.learnNamedVoice(profile, transcriptionKey: "t", clusters: [0, 1]))

        // Someone on the roster keeps the side they were seen on; over a fight nobody is on screen.
        try await database.replaceVideoPeople(videoID: id, entries: [(joe.id, 0, nil, nil)])
        var seen = turns
        seen[0].resolvedSide = .left
        try await database.replaceSpeakerTurns(videoID: id, transcriptionKey: "t", turns: seen)
        try await database.nameVoice(videoID: id, transcriptionKey: "t", cluster: 0, person: joe)
        try await database.nameVoice(videoID: id, transcriptionKey: "t", cluster: 1, person: joe)
        #expect(try await database.fetchSpeakerTurns(videoID: id, transcriptionKey: "t").map(\.resolvedSide) == [.left, .unknown])
        try await database.nameVoice(videoID: id, transcriptionKey: "t", cluster: 0, person: nil)
        #expect(try await database.fetchSpeakerTurns(videoID: id, transcriptionKey: "t").first?.resolvedSide == .left)
        try await database.setVideoType(id: id, type: VideoType.fight.rawValue)
        try await database.nameVoice(videoID: id, transcriptionKey: "t", cluster: 0, person: joe)
        #expect(try await database.fetchSpeakerTurns(videoID: id, transcriptionKey: "t").first?.resolvedSide == .offCamera)
    }

    @Test("voice profiles round-trip per video, leave the video being mapped out, and follow person merges and deletes")
    func voiceProfilesRoundTrip() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        let first = try await temp.seedVideo()
        let second = try await temp.seedVideo()
        try await database.replaceVoiceProfiles(videoID: first, transcriptionKey: nil, profiles: [
            VoiceProfile(personKey: "a", videoID: first, vector: [1, 0], windows: 12, correctionWindows: 2),
            VoiceProfile(personKey: "b", videoID: first, vector: [0, 1], windows: 8),
            VoiceProfile(personKey: "stray", videoID: second, vector: [0, 1], windows: 8),
        ])
        try await database.replaceVoiceProfiles(videoID: second, transcriptionKey: nil, profiles: [
            VoiceProfile(personKey: "a", videoID: second, vector: [0.6, 0.8], windows: 5),
        ])
        let all = try await database.fetchVoiceProfiles()
        #expect(all.map(\.personKey) == ["a", "a", "b"], "a profile of another video is not written under this one")
        #expect(all.first { $0.videoID == first && $0.personKey == "a" }?.correctionWindows == 2)
        let seeding = try await database.fetchVoiceProfiles(excludingVideoID: first)
        #expect(seeding.map(\.videoID) == [second])
        // A re-map replaces the video's own contribution.
        try await database.replaceVoiceProfiles(videoID: first, transcriptionKey: nil, profiles: [])
        #expect(try await database.fetchVoiceProfiles().count == 1)
        try await database.replaceVoiceProfiles(videoID: first, transcriptionKey: nil, profiles: [
            VoiceProfile(personKey: "a", videoID: first, vector: [1, 0], windows: 12),
            VoiceProfile(personKey: "b", videoID: first, vector: [0, 1], windows: 8),
        ])
        try await database.replaceVoiceProfiles(videoID: second, transcriptionKey: nil, profiles: [
            VoiceProfile(personKey: "b", videoID: second, vector: [0, 1], windows: 3),
        ])
        // Merging b into a keeps a's own profile where both have one and moves the rest.
        let a = try await database.createPerson(name: "a")
        let b = try await database.createPerson(name: "b")
        #expect(a.key == "a" && b.key == "b")
        try await database.mergePeople(source: b, into: a)
        let merged = try await database.fetchVoiceProfiles()
        #expect(merged.map { ($0.personKey, $0.videoID) }.map { "\($0.0)@\($0.1)" } == ["a@\(first)", "a@\(second)"])
        #expect(merged.first { $0.videoID == first }?.vector == [1, 0])
        #expect(merged.first { $0.videoID == second }?.windows == 3)
        try await database.deletePerson(a)
        #expect(try await database.fetchVoiceProfiles().isEmpty)
    }

    @Test("legacy shortlist marks migrate once and preserve favorite provenance")
    func favoriteMigration() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 4)
        let original = try await temp.database.fetchScenes(videoID: videoID)
        let ids = original.map(\.id)
        try #require(ids.count == 4)
        let raw = try SQLiteConnection(path: temp.path.path)
        for id in ids.prefix(3) {
            try raw.execute("UPDATE scenes SET curated = 1, curated_provider = 'claude', curated_model = 'legacy-model' WHERE id = ?", [.integer(id)])
        }
        try raw.execute("UPDATE scenes SET favorite = 1 WHERE id IN (?, ?)", [.integer(ids[1]), .integer(ids[2])])
        try raw.execute("UPDATE scenes SET favorite_provider = 'gemini', favorite_model = 'existing-model' WHERE id = ?", [.integer(ids[2])])
        try raw.execute("PRAGMA user_version = 15")
        let reopened = try Database(path: temp.path)
        let migrated = try await reopened.fetchScenes(videoID: videoID)
        for id in ids.prefix(2) {
            let scene = try #require(migrated.first { $0.id == id })
            #expect(scene.favorite)
            #expect(scene.favoriteProvider == "claude")
            #expect(scene.favoriteModel == "legacy-model")
        }
        let existing = try #require(migrated.first { $0.id == ids[2] })
        #expect(existing.favorite && existing.favoriteProvider == "gemini")
        #expect(existing.favoriteModel == "existing-model")
        #expect(migrated.first { $0.id == ids[3] }?.favorite == false)
        try await reopened.setSceneFavorite(ids[0], favorite: false)
        let again = try Database(path: temp.path)
        let unfavorited = try #require(try await again.fetchScenes(sceneID: ids[0]).first)
        #expect(!unfavorited.favorite)
        #expect(unfavorited.favoriteProvenance == nil)
    }

    @Test("favorite provenance round-trips, clears for human picks, and clears on unfavorite")
    func favoriteProvenance() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 2)
        let ids = try await temp.database.fetchScenes(videoID: videoID).map(\.id)
        let stamp = AIProvenance(provider: "claude", model: "test-model", task: "curate")
        try await temp.database.setSceneFavorite(ids[0], favorite: true, provenance: stamp)
        let marked = try #require(try await temp.database.fetchScenes(sceneID: ids[0]).first)
        #expect(marked.favoriteProvenance == stamp)
        try await temp.database.setScenesFavorite(ids, favorite: true, provenance: stamp)
        #expect(try await temp.database.fetchScenes(videoID: videoID).allSatisfy { $0.favoriteProvenance == stamp })
        try await temp.database.setSceneFavorite(ids[0], favorite: true)
        let human = try #require(try await temp.database.fetchScenes(sceneID: ids[0]).first)
        #expect(human.favorite && human.favoriteProvider == nil && human.favoriteModel == nil)
        try await temp.database.setScenesFavorite(ids, favorite: false, provenance: stamp)
        #expect(try await temp.database.fetchScenes(videoID: videoID).allSatisfy {
            !$0.favorite && $0.favoriteProvider == nil && $0.favoriteModel == nil
        })
    }

    @Test("regression: a fresh database creates its tables before their indexes and stamps the version")
    func freshSchema() async throws {
        let temp = try await TempDatabase()
        let connection = try SQLiteConnection(path: temp.path.path)
        let version = try connection.query("PRAGMA user_version").first?["user_version"]?.intValue
        #expect(version == Database.schemaVersion)
        let tables = try connection.query("SELECT name FROM sqlite_master WHERE type='table'")
            .compactMap { $0["name"]?.stringValue }
        #expect(tables.contains("videos"))
        #expect(tables.contains("scenes"))
        #expect(tables.contains("speaker_turns"))
        let indexes = try connection.query("SELECT name FROM sqlite_master WHERE type='index'")
        #expect(!indexes.isEmpty)
    }

    @Test("a database from before the version stamp migrates on open and keeps every current column")
    func legacyDatabaseMigrates() async throws {
        let fixture = try #require(Bundle(for: DatabaseBundleToken.self)
            .url(forResource: "legacy-v0", withExtension: "db"))
        let temp = try TempDirectory(prefix: "ClipBuilderLegacyDB")
        let copy = temp.url.appendingPathComponent("legacy.db")
        try FileManager.default.copyItem(at: fixture, to: copy)

        let raw = try SQLiteConnection(path: copy.path)
        #expect(try raw.query("PRAGMA user_version").first?["user_version"]?.intValue == 0)

        let database = try Database(path: copy)
        #expect(try raw.query("PRAGMA user_version").first?["user_version"]?.intValue == Database.schemaVersion)
        for (table, column) in [("videos", "video_type"), ("videos", "naming_provider"),
                                ("videos", "podcast_layout"), ("videos", "podcast_seam_x"),
                                ("scenes", "favorite_provider"), ("scenes", "stack_choice"),
                                ("video_notes", "provider"), ("fight_events", "model"),
                                ("videos", "people_seconds"), ("videos", "speech_seconds"),
                                ("transcripts", "seconds"), ("transcripts", "speaker_key"),
                                ("people", "category")] {
            #expect(try raw.columnNames(of: table).contains(column), "\(table).\(column) missing after migration")
        }
        // The migrated file is usable, not just stamped.
        #expect(try await database.fetchVideos().isEmpty)
    }

    @Test("merging people moves scored fight actions and results to the survivor, and undo moves them back")
    func mergeMovesFightKeys() async throws {
        let temp = try await TempDatabase()
        let db = temp.database
        let video = try await temp.seedVideo()
        let source = try await db.createPerson(name: "Fighter Copy")
        let survivor = try await db.createPerson(name: "Fighter")
        let rival = try await db.createPerson(name: "Rival")
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("INSERT INTO fight_events (video_id, at_time, fighter_key, target_key, action) VALUES (?, 1, ?, ?, 'jab')",
                        [.integer(video), .text(source.key), .text(rival.key)])
        try raw.execute("INSERT INTO fight_events (video_id, at_time, fighter_key, target_key, action) VALUES (?, 2, ?, ?, 'kick')",
                        [.integer(video), .text(rival.key), .text(source.key)])
        func keys() throws -> [String] {
            try raw.query("SELECT fighter_key, target_key FROM fight_events ORDER BY at_time").flatMap {
                [$0["fighter_key"]?.stringValue ?? "", $0["target_key"]?.stringValue ?? ""]
            }
        }
        let snapshot = try await db.mergePeople(sources: [source], into: survivor, renamingTo: nil)
        #expect(try keys() == [survivor.key, rival.key, rival.key, survivor.key])
        try await db.restorePeopleMerge(snapshot)
        #expect(try keys() == [source.key, rival.key, rival.key, source.key])
    }

    @Test("a database from before analysis batches (no scenes.run_id) opens and gains the column and its index")
    func preBatchDatabaseOpens() async throws {
        let fixture = try #require(Bundle(for: DatabaseBundleToken.self)
            .url(forResource: "legacy-v0", withExtension: "db"))
        let temp = try TempDirectory(prefix: "ClipBuilderPreBatchDB")
        let copy = temp.url.appendingPathComponent("prebatch.db")
        try FileManager.default.copyItem(at: fixture, to: copy)
        let before: Set<String>
        do {
            let raw = try SQLiteConnection(path: copy.path)
            before = try raw.columnNames(of: "scenes")
            let columns = try raw.columnNames(of: "scenes").filter { $0 != "run_id" }
                .map { "\"\($0)\"" }.joined(separator: ", ")
            try raw.executeScript("""
                PRAGMA foreign_keys=OFF;
                DROP INDEX IF EXISTS idx_scenes_run;
                CREATE TABLE scenes_prebatch AS SELECT \(columns) FROM scenes;
                DROP TABLE scenes;
                ALTER TABLE scenes_prebatch RENAME TO scenes;
                PRAGMA user_version = 0;
                """)
            #expect(try !raw.columnNames(of: "scenes").contains("run_id"))
        }

        let database = try Database(path: copy)
        let raw = try SQLiteConnection(path: copy.path)
        #expect(try raw.columnNames(of: "scenes").contains("run_id"))
        // The rebuild that adds run_id keeps every column the scenes had.
        #expect(before.isSubset(of: try raw.columnNames(of: "scenes")))
        let index = try raw.query("SELECT name FROM sqlite_master WHERE type='index' AND name='idx_scenes_run'")
        #expect(index.count == 1)
        #expect(try await database.fetchVideos().isEmpty)
    }

    @Test("the library snapshot counts the people pass's roster per video, distinct by person")
    func snapshotCountsVideoPeople() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        let first = try await temp.seedVideo()
        let second = try await database.registerVideo(hash: "second", filename: "second.mp4", path: "/tmp/second.mp4",
                                                      duration: 5, width: 1920, height: 1080, wide: true)
        let alice = try await database.createPerson(name: "Alice")
        let bob = try await database.createPerson(name: "Bob")
        try await database.replaceVideoPeople(videoID: first, entries: [
            (personID: alice.id, portraitAt: 1, portraitJSON: nil, rangesJSON: nil),
            (personID: bob.id, portraitAt: 2, portraitJSON: nil, rangesJSON: nil),
        ])
        let snapshot = try await database.fetchLibrarySnapshot()
        #expect(snapshot.videoPeopleCounts == [first: 2])
        #expect(snapshot.videoPeopleCounts[second] == nil)
        try await database.replaceVideoPeople(videoID: first, entries: [
            (personID: alice.id, portraitAt: 1, portraitJSON: nil, rangesJSON: nil),
        ])
        #expect(try await database.fetchLibrarySnapshot().videoPeopleCounts == [first: 1])
    }

    @Test("a person's videos come from the people pass's roster, one row per video")
    func videoIDsForPerson() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        let first = try await temp.seedVideo()
        let second = try await database.registerVideo(hash: "second", filename: "second.mp4", path: "/tmp/second.mp4",
                                                      duration: 5, width: 1920, height: 1080, wide: true)
        let alice = try await database.createPerson(name: "Alice")
        let bob = try await database.createPerson(name: "Bob")
        try await database.replaceVideoPeople(videoID: first, entries: [
            (personID: alice.id, portraitAt: 1, portraitJSON: nil, rangesJSON: nil),
            (personID: bob.id, portraitAt: 2, portraitJSON: nil, rangesJSON: nil),
        ])
        try await database.replaceVideoPeople(videoID: second, entries: [
            (personID: alice.id, portraitAt: 1, portraitJSON: nil, rangesJSON: nil),
        ])
        #expect(Set(try await database.fetchVideoIDs(personID: alice.id)) == [first, second])
        #expect(try await database.fetchVideoIDs(personID: bob.id) == [first])
        // A re-run that drops Bob from the first video drops the video from Bob.
        try await database.replaceVideoPeople(videoID: first, entries: [
            (personID: alice.id, portraitAt: 1, portraitJSON: nil, rangesJSON: nil),
        ])
        #expect(try await database.fetchVideoIDs(personID: bob.id).isEmpty)
    }

    @Test("who says a transcript line is stored per line: a person, Unknown, or back to automatic")
    func transcriptSpeakerAttribution() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        let videoID = try await temp.seedVideo()
        try await database.replaceTranscripts(videoID: videoID, transcriptionKey: "test-transcription", language: "en", isTranslation: false,
                                              segments: [.init(start: 0, end: 2, text: "one"),
                                                         .init(start: 2, end: 4, text: "two")],
                                              provider: "apple", model: "m", seconds: nil)
        var rows = try await database.fetchTranscripts(videoID: videoID)
        #expect(rows.map(\.speaker) == [.automatic, .automatic])

        try await database.setTranscriptSpeaker(ids: [rows[0].id], speaker: .person(key: "ann"))
        try await database.setTranscriptSpeaker(ids: [rows[1].id], speaker: .unknown)
        rows = try await database.fetchTranscripts(videoID: videoID)
        #expect(rows.map(\.speaker) == [.person(key: "ann"), .unknown])

        try await database.setTranscriptSpeaker(ids: rows.map(\.id), speaker: .automatic)
        rows = try await database.fetchTranscripts(videoID: videoID)
        #expect(rows.map(\.speakerKey) == [nil, nil])
    }

    @Test("an unfinished analysis is kept per video until the run finishes or the user starts over")
    func analysisCheckpointRoundTrip() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        let videoID = try await temp.seedVideo()
        var checkpoint = AnalysisCheckpoint(videoID: videoID, startedAt: .now, updatedAt: .now,
                                            runName: "fixture 09/17/26",
                                            plan: AnalysisCheckpoint.Plan(instructions: "watch the corner", smartSampling: true))
        checkpoint.stage = "mapping section 3 of 12"
        checkpoint.fraction = 0.42
        checkpoint.visual = AnalysisCheckpoint.VisualState(
            wide: AnalysisCheckpoint.Wide(tags: ["striking": [.init(1, 4)]], provider: "claude", model: "m"),
            coarse: [AnalysisCheckpoint.WindowResult(window: .init(0, 300), tags: ["striking": [.init(10, 20)]], activity: 7)])
        try await database.saveAnalysisCheckpoint(checkpoint)
        let stored = try #require(try await database.fetchAnalysisCheckpoint(videoID: videoID))
        #expect(stored.runName == checkpoint.runName)
        #expect(stored.plan.instructions == "watch the corner")
        #expect(stored.percent == 42)
        #expect(stored.visual?.coarseResult(for: (0, 300))?.activity == 7)
        #expect(stored.visual?.coarseResult(for: (300, 600)) == nil)

        // A later save replaces the row; the snapshot carries it.
        checkpoint.runID = 9
        checkpoint.transcriptDone = true
        try await database.saveAnalysisCheckpoint(checkpoint)
        #expect(try await database.fetchAnalysisCheckpoints()[videoID]?.runID == 9)
        #expect(try await database.fetchLibrarySnapshot().analysisCheckpoints[videoID]?.transcriptDone == true)

        try await database.deleteAnalysisCheckpoint(videoID: videoID)
        #expect(try await database.fetchAnalysisCheckpoint(videoID: videoID) == nil)
    }

    @Test("a re-cut replaces the original-language rows, keeps translations, and Undo restores the transcriber's rows")
    func transcriptRecutRoundTrip() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        let videoID = try await temp.seedVideo()
        let words = [TranscriptWord(word: "one", start: 0, end: 1), TranscriptWord(word: " two", start: 3, end: 4)]
        try await database.replaceTranscripts(videoID: videoID, transcriptionKey: "test-transcription", language: "en", isTranslation: false,
                                              segments: [.init(start: 0, end: 4, text: "one two", words: words)],
                                              provider: "apple", model: "m", seconds: nil)
        try await database.replaceTranscripts(videoID: videoID, transcriptionKey: "test-transcription", language: "pt", isTranslation: true,
                                              segments: [.init(start: 0, end: 4, text: "um dois", words: nil)],
                                              provider: "claude", model: "m", seconds: nil)
        let original = try await database.fetchTranscripts(videoID: videoID)
        let source = try #require(original.first { !$0.isTranslation })
        try await database.setTranscriptSpeaker(ids: [source.id], speaker: .person(key: "ann"))

        let pieces = [
            TranscriptSpeakerRecut.Piece(start: 0, end: 3, text: "one", words: [words[0]], sourceRowID: source.id, speakerKey: "ann", split: true),
            TranscriptSpeakerRecut.Piece(start: 3, end: 4, text: "two", words: [words[1]], sourceRowID: source.id, speakerKey: "ann", split: true),
        ]
        try await database.recutTranscript(videoID: videoID, transcriptionKey: "test-transcription", pieces: pieces)
        #expect(try await database.hasTranscriptBackup(videoID: videoID))
        let recut = try await database.fetchTranscripts(videoID: videoID)
        let originals = recut.filter { !$0.isTranslation }
        #expect(originals.map(\.text) == ["one", "two"])
        #expect(originals.allSatisfy { $0.provider == "apple" && $0.language == "en" && $0.speaker == .person(key: "ann") })
        #expect(originals[0].words?.map(\.word) == ["one"])
        #expect(recut.filter(\.isTranslation).map(\.text) == ["um dois"])

        // A second re-cut keeps the first backup: Undo returns to the transcriber's cut.
        try await database.recutTranscript(videoID: videoID, transcriptionKey: "test-transcription", pieces: [pieces[0]])
        #expect(try await database.restoreTranscriptBackup(videoID: videoID))
        let restored = try await database.fetchTranscripts(videoID: videoID).filter { !$0.isTranslation }
        #expect(restored.map(\.text) == ["one two"])
        #expect(restored[0].speaker == .person(key: "ann"))
        #expect(!(try await database.hasTranscriptBackup(videoID: videoID)))
        #expect(!(try await database.restoreTranscriptBackup(videoID: videoID)))
    }

    @Test("a person's category round-trips, clears with nil, and survives an unknown value")
    func personCategoryRoundTrip() async throws {
        let temp = try await TempDatabase()
        try await temp.database.upsertPerson(key: "alpha", descriptor: "")
        let alpha = try #require(try await temp.database.fetchPeople().first)
        #expect(alpha.category == nil)
        try await temp.database.setPersonCategory(id: alpha.id, category: .trainer)
        #expect(try await temp.database.fetchPeople().first?.category == .trainer)
        try await temp.database.setPersonCategory(id: alpha.id, category: nil)
        #expect(try await temp.database.fetchPeople().first?.category == nil)
        // A value this build doesn't know (older/newer app) reads as uncategorized, not a crash.
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("UPDATE people SET category = 'astronaut' WHERE id = ?", [.integer(alpha.id)])
        #expect(try await temp.database.fetchPeople().first?.category == nil)
    }

    @Test("merging and deleting people follow the lines attributed to them by hand")
    func personMaintenanceKeepsSpeakerKeys() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 0)
        try await temp.database.replaceTranscripts(videoID: videoID, transcriptionKey: "test-transcription", language: "en", isTranslation: false,
                                                   segments: [.init(start: 0, end: 4, text: "hi", words: nil)],
                                                   provider: "apple", model: "m", seconds: nil)
        try await temp.database.upsertPerson(key: "alpha", descriptor: "")
        try await temp.database.upsertPerson(key: "beta", descriptor: "")
        let people = try await temp.database.fetchPeople()
        let alpha = try #require(people.first { $0.key == "alpha" })
        let beta = try #require(people.first { $0.key == "beta" })
        let row = try #require(try await temp.database.fetchTranscripts(videoID: videoID).first)
        try await temp.database.setTranscriptSpeaker(ids: [row.id], speaker: .person(key: "alpha"))
        try await temp.database.mergePeople(source: alpha, into: beta)
        #expect(try await temp.database.fetchTranscripts(videoID: videoID).first?.speakerKey == "beta")
        try await temp.database.deletePerson(beta)
        #expect(try await temp.database.fetchTranscripts(videoID: videoID).first?.speakerKey == nil)
    }

    @Test("a re-cut keeps edit history on rows passed through, starts over from the backup only while nothing was corrected, and overwriting the same set drops its backup")
    func transcriptRecutKeepsCorrections() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        let videoID = try await temp.seedVideo()
        try await database.replaceTranscripts(videoID: videoID, transcriptionKey: "test-transcription", language: "en", isTranslation: false,
                                              segments: [.init(start: 0, end: 4, text: "one two", words: nil),
                                                         .init(start: 4, end: 6, text: "three", words: nil)],
                                              provider: "apple", model: "m", seconds: nil)
        let rows = try await database.fetchTranscripts(videoID: videoID)
        try await database.updateTranscriptText(id: rows[1].id, text: "tree")
        let pieces = [
            TranscriptSpeakerRecut.Piece(start: 0, end: 2, text: "one", words: nil, sourceRowID: rows[0].id, speakerKey: nil, split: true),
            TranscriptSpeakerRecut.Piece(start: 2, end: 4, text: "two", words: nil, sourceRowID: rows[0].id, speakerKey: nil, split: true),
            TranscriptSpeakerRecut.Piece(start: 4, end: 6, text: "tree", words: nil, sourceRowID: rows[1].id, speakerKey: nil, split: false),
        ]
        try await database.recutTranscript(videoID: videoID, transcriptionKey: "test-transcription", pieces: pieces)
        let recut = try await database.fetchTranscripts(videoID: videoID)
        #expect(recut.map(\.text) == ["one", "two", "tree"])
        #expect(recut[2].originalText == "three")

        // Nothing corrected since: the base is the transcriber's cut again.
        #expect(try await database.transcriptRecutBase(videoID: videoID).map(\.text) == ["one two", "tree"])
        try await database.recutTranscript(videoID: videoID, transcriptionKey: "test-transcription", pieces: pieces)
        // A speaker set after the re-cut: the base keeps the current rows.
        let again = try await database.fetchTranscripts(videoID: videoID)
        try await database.setTranscriptSpeaker(ids: [again[0].id], speaker: .person(key: "ann"))
        let base = try await database.transcriptRecutBase(videoID: videoID)
        #expect(base.map(\.text) == ["one", "two", "tree"])
        #expect(base[0].speakerKey == "ann")
        #expect(try await database.hasTranscriptBackup(videoID: videoID))

        // An explicit overwrite of this set invalidates its old backup.
        try await database.replaceTranscripts(videoID: videoID, transcriptionKey: "test-transcription", language: "en", isTranslation: false,
                                              segments: [.init(start: 0, end: 6, text: "fresh", words: nil)],
                                              provider: "apple", model: "m", seconds: nil)
        #expect(!(try await database.hasTranscriptBackup(videoID: videoID)))
        #expect(try await database.fetchTranscripts(videoID: videoID).map(\.text) == ["fresh"])
    }

    @Test("a database stamped with the current version skips the column migrations")
    func stampedDatabaseSkipsMigration() async throws {
        let temp = try await TempDatabase()
        let raw = try SQLiteConnection(path: temp.path.path)
        // Knock a migrated column out while the stamp still says "current".
        try raw.execute("ALTER TABLE video_notes DROP COLUMN provider")
        #expect(!(try raw.columnNames(of: "video_notes").contains("provider")))

        _ = try Database(path: temp.path)
        #expect(!(try raw.columnNames(of: "video_notes").contains("provider")),
                "migration ran on a database stamped with the current version")

        // Resetting the stamp makes the next open repair it.
        try raw.execute("PRAGMA user_version = 0")
        _ = try Database(path: temp.path)
        #expect(try raw.columnNames(of: "video_notes").contains("provider"))
    }

    @Test("opens in WAL mode, and a locked folder fails cleanly instead of hanging or leaving debris")
    func journalModeAndLockedFolder() async throws {
        let temp = try await TempDatabase()
        #expect(try await temp.database.journalMode() == "wal")

        // A directory that allows no new files can take neither WAL sidecars
        // nor a rollback journal, so there is nothing to fall back to: the
        // open must throw a readable error and leave the folder untouched.
        let locked = temp.directory.url.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        #expect(throws: (any Error).self) {
            _ = try Database(path: locked.appendingPathComponent("test.db"))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: locked.path).isEmpty)
    }

    @Test("video analysis CRUD preserves tags, grades, and favorite provenance")
    func analysisCRUD() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 2)
        var scenes = try await temp.database.fetchScenes(videoID: videoID)
        #expect(scenes.count == 2)
        #expect(scenes.allSatisfy { $0.tags == ["fixture"] })
        let sceneID = try #require(scenes.first?.id)

        try await temp.database.setSceneFavorite(sceneID, favorite: true)
        try await temp.database.setSceneFavorite(
            sceneID, favorite: true,
            provenance: AIProvenance(provider: "test", model: "fixture", task: "curate")
        )
        try await temp.database.addGrade(sceneID: sceneID, score: 8)
        try await temp.database.addGrade(sceneID: sceneID, score: 10)
        scenes = try await temp.database.fetchScenes(sceneID: sceneID)
        let updated = try #require(scenes.first)
        #expect(updated.favorite)
        #expect(updated.favoriteProvider == "test")
        #expect(updated.gradeAverage == 9)
        #expect(updated.gradeCount == 2)
    }

    @Test("a scene's grade replaces earlier grades, and nil clears it")
    func gradeReplacesAndClears() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 2)
        let ids = try await temp.database.fetchScenes(videoID: videoID).map(\.id)
        try await temp.database.addGrade(sceneID: ids[0], score: 5)
        try await temp.database.addGrade(sceneID: ids[0], score: 5)
        try await temp.database.setGrades(sceneIDs: ids, score: 1)
        var scenes = try await temp.database.fetchScenes(videoID: videoID)
        #expect(scenes.allSatisfy { $0.gradeCount == 1 && $0.gradeAverage == 1 && $0.lastGrade == 1 })
        try await temp.database.setGrades(sceneIDs: [ids[0]], score: nil)
        scenes = try await temp.database.fetchScenes(videoID: videoID)
        let cleared = try #require(scenes.first { $0.id == ids[0] })
        #expect(cleared.gradeCount == 0)
        #expect(cleared.lastGrade == nil)
        #expect(scenes.first { $0.id == ids[1] }?.lastGrade == 1)
    }

    @Test("bulk B-roll marks and unmarks only the b-roll tag")
    func bulkBRoll() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 2)
        let ids = try await temp.database.fetchScenes(videoID: videoID).map(\.id)
        try await temp.database.setScenesBRoll(ids, isBRoll: true)
        try await temp.database.setScenesBRoll(ids, isBRoll: true)
        var scenes = try await temp.database.fetchScenes(videoID: videoID)
        #expect(scenes.allSatisfy { $0.isBRoll && $0.tags.filter { $0 == "b-roll" }.count == 1 })
        try await temp.database.setScenesBRoll([ids[0]], isBRoll: false)
        scenes = try await temp.database.fetchScenes(videoID: videoID)
        let unmarked = try #require(scenes.first { $0.id == ids[0] })
        #expect(!unmarked.isBRoll)
        #expect(unmarked.tags.contains("fixture"))
        #expect(scenes.first { $0.id == ids[1] }?.isBRoll == true)
    }

    @Test("project-scoped scenes retain only their tags and grade aggregates")
    func projectSceneAggregates() async throws {
        let temp = try await TempDatabase()
        let firstVideo = try await temp.seedVideo(sceneCount: 2)
        let secondVideo = try await temp.seedVideo(sceneCount: 2)
        let firstProject = try await temp.database.createProject(
            profileName: "Fixture", name: "First", videoIDs: [firstVideo])
        let secondProject = try await temp.database.createProject(
            profileName: "Fixture", name: "Second", videoIDs: [secondVideo])
        let firstScenes = try await temp.database.fetchScenes(videoID: firstVideo)
        let secondScenes = try await temp.database.fetchScenes(videoID: secondVideo)
        for scene in firstScenes {
            try await temp.database.addSceneTag(sceneID: scene.id, tag: "first-only")
            try await temp.database.addGrade(sceneID: scene.id, score: 4)
            try await temp.database.addGrade(sceneID: scene.id, score: 8)
        }
        for scene in secondScenes {
            try await temp.database.addSceneTag(sceneID: scene.id, tag: "second-only")
            try await temp.database.addGrade(sceneID: scene.id, score: 9)
        }
        let excluded = try #require(firstScenes.last?.id)
        try await temp.database.setSceneExcluded(excluded, excluded: true)
        let all = try await temp.database.fetchScenes()
        let first = try await temp.database.fetchScenes(projectID: firstProject)
        let second = try await temp.database.fetchScenes(projectID: secondProject)
        #expect(first.count == 2)
        #expect(second.count == 2)
        #expect(first == all.filter { $0.videoID == firstVideo })
        #expect(second == all.filter { $0.videoID == secondVideo })
        #expect(first.allSatisfy {
            Set($0.tags) == ["fixture", "first-only"]
                && $0.gradeAverage == 6 && $0.gradeCount == 2 && $0.lastGrade == 8
        })
        #expect(second.allSatisfy {
            Set($0.tags) == ["fixture", "second-only"]
                && $0.gradeAverage == 9 && $0.gradeCount == 1 && $0.lastGrade == 9
        })
        let included = try await temp.database.fetchScenes(projectID: firstProject, includeExcluded: false)
        #expect(included == first.filter { !$0.excluded })
        #expect(included.count == 1)
    }

    @Test("deleting an analysis run cascades its scenes and tags")
    func deleteAnalysisRunCascades() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 1)
        let scene = try #require(try await temp.database.fetchScenes(videoID: videoID).first)
        let runID = try #require(scene.runID)
        try await temp.database.deleteAnalysisRun(id: runID)
        #expect(try await temp.database.fetchScenes(videoID: videoID).isEmpty)

        let connection = try SQLiteConnection(path: temp.path.path)
        let dangling = try connection.query("SELECT COUNT(*) AS count FROM scene_tags").first?["count"]?.intValue
        #expect(dangling == 0)
    }

    @Test("renaming a video updates its row and records naming provenance")
    func renameVideo() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        let newPath = temp.directory.url.appendingPathComponent("renamed.mp4").path
        try await temp.database.renameVideo(
            id: videoID, filename: "renamed.mp4", path: newPath,
            provenance: AIProvenance(provider: "test", model: "namer", task: "naming")
        )
        let video = try #require(try await temp.database.fetchVideos().first { $0.id == videoID })
        #expect(video.filename == "renamed.mp4")
        #expect(video.path == newPath)
        #expect(video.namingProvenance?.provider == "test")
        // Scenes follow the video through the join, not a copied path.
        let scene = try #require(try await temp.database.fetchScenes(videoID: videoID).first)
        #expect(scene.videoPath == newPath)
        #expect(scene.videoFilename == "renamed.mp4")
    }

    @Test("merging people retags scenes, moves markers, and drops the source")
    func mergePeople() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 2)
        let scenes = try await temp.database.fetchScenes(videoID: videoID)
        try await temp.database.upsertPerson(key: "alpha", descriptor: "blue shorts")
        try await temp.database.upsertPerson(key: "beta", descriptor: "red shorts")
        let people = try await temp.database.fetchPeople()
        let alpha = try #require(people.first { $0.key == "alpha" })
        let beta = try #require(people.first { $0.key == "beta" })

        // Scene 1 has only alpha; scene 2 has both (a retag collision).
        try await temp.database.addSceneTag(sceneID: scenes[0].id, tag: alpha.tag)
        try await temp.database.addSceneTag(sceneID: scenes[1].id, tag: alpha.tag)
        try await temp.database.addSceneTag(sceneID: scenes[1].id, tag: beta.tag)
        try await temp.database.addPersonMarker(videoID: videoID, at: 1, x: 0.1, y: 0.1, width: 0.2, height: 0.4)
        var marker = try #require(try await temp.database.personMarkers(videoID: videoID).first)
        marker.personID = alpha.id
        try await temp.database.updatePersonMarker(marker)

        try await temp.database.mergePeople(source: alpha, into: beta)

        let merged = try await temp.database.fetchScenes(videoID: videoID)
        #expect(merged[0].tags.contains(beta.tag))
        #expect(!merged[0].tags.contains(alpha.tag))
        #expect(merged[1].tags.filter { $0 == beta.tag }.count == 1)
        #expect(!merged[1].tags.contains(alpha.tag))
        #expect(try await temp.database.personMarkers(videoID: videoID).first?.personID == beta.id)
        #expect(try await temp.database.fetchPeople().map(\.key) == ["beta"])
    }

    @Test("Merging people keeps roster rows, unions ranges and only fills a missing avatar", arguments: [false, true])
    func mergePeoplePreservesRosterAndAvatar(existingAvatar: Bool) async throws {
        let temp = try await TempDatabase()
        let fixture = try await Fixtures.personCorrection(in: temp)
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("""
            INSERT INTO video_people (video_id, person_id, portrait_at, portrait_json, ranges_json)
            VALUES (?, ?, 7, '{"x":0.5,"y":0.1,"w":0.2,"h":0.3}',
                '[{"start":20,"end":24},{"start":3,"end":9},{"start":0,"end":4}]')
            """, [.integer(fixture.video.id), .integer(fixture.to.id)])
        let targetBefore = try #require(try raw.query("SELECT * FROM video_people WHERE video_id = ? AND person_id = ?",
                                                     [.integer(fixture.video.id), .integer(fixture.to.id)]).first)
        var movedBefore = try #require(try raw.query("SELECT * FROM video_people WHERE video_id = ?",
                                                    [.integer(fixture.otherVideo.id)]).first)
        movedBefore["person_id"] = .integer(fixture.to.id)
        let sourceBox = "{\"x\":0.1,\"y\":0.2,\"w\":0.3,\"h\":0.4}"
        try await temp.database.setPersonAvatar(id: fixture.from.id, videoID: fixture.video.id, time: 2, boxJSON: sourceBox)
        if existingAvatar {
            try await temp.database.setPersonAvatar(id: fixture.to.id, videoID: fixture.otherVideo.id, time: 7, boxJSON: sourceBox)
        }
        // Deliberately use the earlier records: avatar inheritance reads the database.
        try await temp.database.mergePeople(source: fixture.from, into: fixture.to)
        let ranges = try await temp.database.fetchVideoPeopleRanges(videoID: fixture.video.id)
        #expect(ranges.count == 1)
        #expect(ranges.first?.ranges == [.init(start: 0, end: 12), .init(start: 20, end: 24)])
        let targetAfter = try #require(try raw.query("SELECT * FROM video_people WHERE video_id = ?",
                                                    [.integer(fixture.video.id)]).first)
        for column in ["portrait_at", "portrait_json", "detected_at", "sync_id"] {
            #expect(targetAfter[column]?.stringValue == targetBefore[column]?.stringValue)
        }
        let movedAfter = try #require(try raw.query("SELECT * FROM video_people WHERE video_id = ?",
                                                   [.integer(fixture.otherVideo.id)]).first)
        #expect(movedAfter.mapValues { $0.stringValue ?? "NULL" } == movedBefore.mapValues { $0.stringValue ?? "NULL" })
        let survivor = try #require(try await temp.database.fetchPeople().first { $0.id == fixture.to.id })
        #expect(survivor.avatarVideoID == (existingAvatar ? fixture.otherVideo.id : fixture.video.id))
        #expect(survivor.avatarTime == (existingAvatar ? 7 : 2))
        #expect(survivor.avatarBoxJSON == sourceBox)
    }

    @Test("Merge snapshots restore both sides of every relationship and their original row identities")
    func peopleMergeSnapshotRestoresAllRows() async throws {
        let temp = try await TempDatabase()
        try await temp.database.bindSync(to: SyncScope(teamID: UUID(), profileID: UUID()))
        let fixture = try await Fixtures.personCorrection(in: temp)
        let extra = try await temp.database.createPerson(name: "Third Person")
        let raw = try SQLiteConnection(path: temp.path.path)
        let scenes = try await temp.database.fetchScenes(videoID: fixture.video.id)
        try await temp.database.addSceneTag(sceneID: scenes[0].id, tag: fixture.to.tag)
        // Three-way collision on one scene, two sources without the survivor on another.
        for scene in scenes { try await temp.database.addSceneTag(sceneID: scene.id, tag: extra.tag) }
        try await temp.database.setPersonCategory(id: fixture.from.id, category: .fighter)
        try await temp.database.setPersonHidden(id: fixture.from.id, hidden: true)
        try await temp.database.setPersonCategory(id: fixture.to.id, category: .fighter)
        try await temp.database.setPersonHidden(id: fixture.to.id, hidden: true)
        try await temp.database.setPersonAvatar(id: fixture.from.id, videoID: fixture.video.id, time: 2,
                                                boxJSON: "{\"x\":0.1,\"y\":0.2,\"w\":0.3,\"h\":0.4}")
        for (person, field, value) in [(fixture.to, "role", "Guest"), (fixture.to, "team", "Original Team"),
                                      (fixture.from, "instagram", "@original"), (extra, "role", "Coach")] {
            try await temp.database.savePersonTagField(personKey: person.key, field: field, value: value,
                provenance: AIProvenance(provider: "test", model: "research", task: "personResearch"), source: "https://example.com/profile")
        }
        for person in [fixture.to, extra] {
            try raw.execute("""
                INSERT INTO video_people (video_id, person_id, portrait_at, ranges_json)
                VALUES (?, ?, 7, '[{"start":3,"end":9}]')
                """, [.integer(fixture.video.id), .integer(person.id)])
            try raw.execute("""
                INSERT INTO voice_profiles (video_id, person_key, vector_json, windows)
                VALUES (?, ?, '[0,1]', 8)
                """, [.integer(fixture.video.id), .text(person.key)])
        }
        // Third source also has independently attributed turns, lines and markers.
        try raw.execute("""
            INSERT INTO speaker_turns (video_id, start_time, end_time, cluster, person_key)
            VALUES (?, 4, 8, 1, ?)
            """, [.integer(fixture.video.id), .text(extra.key)])
        try raw.execute("""
            INSERT INTO transcripts (video_id, start_time, end_time, text, speaker_key)
            VALUES (?, 4, 8, 'Third speaker', ?)
            """, [.integer(fixture.video.id), .text(extra.key)])
        try raw.execute("""
            INSERT INTO person_markers (video_id, at_time, x, y, width, height, person_id)
            VALUES (?, 6, 0.1, 0.2, 0.3, 0.4, ?)
            """, [.integer(fixture.video.id), .integer(extra.id)])
        let before = try peopleMergeRows(raw)
        let snapshot = try await temp.database.peopleMergeSnapshot(sources: [fixture.from, extra], survivor: fixture.to)
        #expect(snapshot.sources.count == 2)
        try await temp.database.mergePeople(source: fixture.from, into: fixture.to)
        try await temp.database.mergePeople(source: extra, into: fixture.to)
        #expect(try await temp.database.fetchPeople().count == 1)
        try await temp.database.setPersonHidden(id: fixture.to.id, hidden: false)
        try await temp.database.setPersonCategory(id: fixture.to.id, category: nil)
        try raw.execute("DELETE FROM sync_outbox")
        try await temp.database.restorePeopleMerge(snapshot)
        #expect(try peopleMergeRows(raw) == before)
        let restoredSyncIDs = Set(try raw.query("SELECT sync_id FROM sync_outbox WHERE \"table\" = 'people' AND op = 'upsert'")
            .compactMap { $0["sync_id"]?.stringValue })
        for source in snapshot.sources {
            let syncID = try #require(source["sync_id"]?.stringValue)
            #expect(restoredSyncIDs.contains(syncID))
        }
    }

    @Test("Undoing a merge restores the survivor's name before the merge sheet rename")
    func peopleMergeRestoreSurvivorName() async throws {
        let temp = try await TempDatabase()
        let source = try await temp.database.createPerson(name: "Duplicate")
        let survivor = try await temp.database.createPerson(name: "Original Name")
        let snapshot = try await temp.database.mergePeople(sources: [source], into: survivor, renamingTo: "Merged Name")
        #expect(try await temp.database.fetchPeople().first?.name == "Merged Name")
        try await temp.database.restorePeopleMerge(snapshot)
        #expect(try await temp.database.fetchPeople().first { $0.id == survivor.id }?.name == "Original Name")
    }

    private func peopleMergeRows(_ raw: SQLiteConnection) throws -> [String: [[String: String]]] {
        var result: [String: [[String: String]]] = [:]
        for (table, order) in [("people", "id"), ("video_people", "video_id, person_id"),
                               ("person_tag_fields", "person_key, field"), ("scene_tags", "scene_id, tag"),
                               ("speaker_turns", "id"), ("transcripts", "id"), ("person_markers", "id"),
                               ("voice_profiles", "person_key, video_id")] {
            result[table] = try raw.query("SELECT * FROM \(table) ORDER BY \(order)")
                .map { $0.mapValues { $0.stringValue ?? "NULL" } }
        }
        return result
    }

    @Test("video notes round trip in time order with provenance")
    func videoNotes() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        try await temp.database.addVideoNote(videoID: videoID, at: 5, note: "later")
        try await temp.database.addVideoNote(
            videoID: videoID, at: 1, note: "soundbite",
            provenance: AIProvenance(provider: "test", model: "finder", task: "soundbites")
        )
        var notes = try await temp.database.videoNotes(videoID: videoID)
        #expect(notes.map(\.note) == ["soundbite", "later"])
        #expect(notes[0].provider == "test")
        #expect(notes[1].provider == nil)
        try await temp.database.deleteVideoNote(id: notes[0].id)
        notes = try await temp.database.videoNotes(videoID: videoID)
        #expect(notes.map(\.note) == ["later"])
    }

    @Test("person markers store their box, assignment, and ignore flag")
    func personMarkers() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        try await temp.database.addPersonMarker(videoID: videoID, at: 2.5, x: 0.25, y: 0.5, width: 0.1, height: 0.3)
        var marker = try #require(try await temp.database.personMarkers(videoID: videoID).first)
        #expect(marker.atTime == 2.5)
        #expect(marker.x == 0.25 && marker.y == 0.5 && marker.width == 0.1 && marker.height == 0.3)
        #expect(marker.personID == nil)
        #expect(!marker.ignored)

        marker.ignored = true
        marker.atTime = 3
        try await temp.database.updatePersonMarker(marker)
        let updated = try #require(try await temp.database.personMarkers(videoID: videoID).first)
        #expect(updated.ignored)
        #expect(updated.atTime == 3)
    }

    @Test("fetchOutcomes keeps only the latest outcome per video")
    func outcomesLatestPerVideo() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        let runID = try #require(try await temp.database.fetchScenes(videoID: videoID).first?.runID)
        try await temp.database.saveFightOutcome(videoID: videoID, runID: runID, method: "decision",
                                                 winnerKey: "alpha", loserKey: "beta", event: nil, round: 3)
        try await temp.database.saveFightOutcome(videoID: videoID, runID: runID, method: "ko",
                                                 winnerKey: "beta", loserKey: "alpha", event: "Fixture 1", round: 1)
        let outcomes = try await temp.database.fetchOutcomes()
        #expect(outcomes.count == 1)
        #expect(outcomes.first?.method == "ko")
        #expect(outcomes.first?.winnerKey == "beta")
        #expect(try await temp.database.fetchOutcomes(runIDs: [runID + 100]).isEmpty)
    }

    @Test("regression: re-analyzing a transcript keeps the user's accepted and rejected cut decisions")
    func transcriptReanalysisKeepsDecisions() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        func proposal(_ kind: EditProposal.Kind, _ start: Double, _ end: Double) -> EditProposal {
            EditProposal(id: 0, videoID: videoID, kind: kind, startTime: start, endTime: end,
                         reason: "fixture", decision: .pending)
        }
        try await temp.database.replaceTranscriptFeatures(
            videoID: videoID, transcriptionKey: nil, features: [],
            proposals: [proposal(.silence, 0, 2), proposal(.filler, 5, 7), proposal(.silence, 9, 12)])
        var rows = try await temp.database.fetchEditProposals(videoID: videoID)
        #expect(rows.count == 3)
        rows[0].decision = .accepted
        rows[1].decision = .rejected
        try await temp.database.updateEditProposal(rows[0])
        try await temp.database.updateEditProposal(rows[1])

        // Re-transcribing proposes the same silence (shifted a frame), the
        // same filler, and a new range instead of the third one.
        try await temp.database.replaceTranscriptFeatures(
            videoID: videoID, transcriptionKey: nil, features: [],
            proposals: [proposal(.silence, 0.1, 2.05), proposal(.filler, 5, 7), proposal(.silence, 20, 23)])
        let after = try await temp.database.fetchEditProposals(videoID: videoID)
        #expect(after.map(\.decision) == [.accepted, .rejected, .pending])
        #expect(after.map(\.startTime) == [0.1, 5, 20])
    }

    @Test("regression: an output whose project was deleted mid-render is recorded without an owner")
    func orphanedOutputStillRecorded() async throws {
        let temp = try await TempDatabase()
        try await temp.database.ensureDefaultProject(profileName: "One", legacyTimelineJSON: nil)
        let projectID = try await temp.database.createProject(profileName: "One", name: "Gone")
        try await temp.database.deleteProject(id: projectID)
        let id = try await temp.database.insertGeneratedVideo(
            path: "/tmp/reel.mp4", duration: 12, timelineJSON: "{}",
            wizardProvider: nil, wizardModel: nil, projectID: projectID)
        let all = try await temp.database.fetchGeneratedVideos()
        #expect(all.contains { $0.id == id })
        // Home lists everything, including ownerless rows.
        let homeID = try #require(try await temp.database.homeProjectID(profileName: "One"))
        #expect(try await temp.database.fetchGeneratedVideos(projectID: homeID).contains { $0.id == id })
    }

    @Test("regression: Instagram report snapshot query has no ambiguous fetched_at column")
    func instagramReportInputs() async throws {
        let temp = try await TempDatabase()
        let accountID = try await temp.database.upsertIGAccount(
            username: "fixture", kind: "own", displayName: nil,
            igUserID: "ig-1", followers: 100
        )
        let mediaID = try await temp.database.upsertIGReportMedia(IGReportMediaUpsert(
            accountID: accountID, shortcode: "ABC123", mediaID: "media-1",
            mediaType: "VIDEO", productType: "REELS", caption: "Fixture"
        ))
        try await temp.database.insertIGMediaInsightSnapshots([
            IGMediaInsightSnapshot(reportMediaID: mediaID, metric: "views", value: 10,
                                   fetchedAt: "2026-09-03T00:00:00Z"),
            IGMediaInsightSnapshot(reportMediaID: mediaID, metric: "views", value: 20,
                                   fetchedAt: "2026-09-04T00:00:00Z"),
        ])
        let account = try #require(try await temp.database.fetchIGAccounts().first)

        let inputs = try await temp.database.fetchIGReportInputs(account: account)
        #expect(inputs.media.first?.views == 20)
    }

    @Test("an imported report never overwrites live Graph counts")
    func importKeepsLiveCounts() async throws {
        let temp = try await TempDatabase()
        let accountID = try await temp.database.upsertIGAccount(username: "fixture", kind: "own", displayName: nil,
                                                                igUserID: "ig-1", followers: 100)
        _ = try await temp.database.upsertIGReportMedia(IGReportMediaUpsert(
            accountID: accountID, shortcode: "ABC123", mediaID: "media-1", likeCount: 1000, commentsCount: 40))
        _ = try await temp.database.upsertIGReportMedia(IGReportMediaUpsert(
            accountID: accountID, shortcode: "ABC123", likeCount: 50, commentsCount: 2, source: "import"))
        let account = try #require(try await temp.database.fetchIGAccounts().first)
        let media = try #require(try await temp.database.fetchIGReportInputs(account: account).media.first)
        #expect(media.likes == 1000 && media.comments == 40)
    }

    @Test("project migration creates an implicit permanent Home and supports shared membership")
    func projectMigrationAndMembership() async throws {
        let temp = try await TempDatabase()
        let firstVideoID = try await temp.seedVideo()
        let secondVideoID = try await temp.seedVideo()

        try await temp.database.ensureDefaultProject(profileName: "Fixture",
                                                     legacyTimelineJSON: nil)
        var projects = try await temp.database.fetchProjects()
        let migrated = try #require(projects.first)
        #expect(migrated.name == "Home")
        #expect(migrated.isHome)
        #expect(migrated.sourceCount == 2)
        #expect(try await temp.database.fetchVideos(projectID: migrated.id).count == 2)

        let raw = try SQLiteConnection(path: temp.path.path)
        let homeMemberships = try raw.query(
            "SELECT COUNT(*) AS count FROM project_videos WHERE project_id = ?",
            [.integer(migrated.id)]
        ).first?["count"]?.intValue
        #expect(homeMemberships == 0)

        await #expect(throws: ProjectMutationError.homeIsPermanent) {
            try await temp.database.renameProject(id: migrated.id, name: "Renamed")
        }
        await #expect(throws: ProjectMutationError.homeIsPermanent) {
            try await temp.database.setProjectArchived(id: migrated.id, archived: true)
        }
        await #expect(throws: ProjectMutationError.homeIsPermanent) {
            try await temp.database.deleteProject(id: migrated.id)
        }
        await #expect(throws: ProjectMutationError.homeIsPermanent) {
            try await temp.database.duplicateProject(
                id: migrated.id,
                profileName: "Fixture",
                name: "Home Copy"
            )
        }

        let secondProjectID = try await temp.database.createProject(
            profileName: "Fixture", name: "Second", videoIDs: [firstVideoID]
        )
        var sharedVideos = try await temp.database.fetchVideos(projectID: secondProjectID)
        #expect(sharedVideos.map(\.id) == [firstVideoID])

        #expect(try await temp.database.fetchVideosNotInProject(secondProjectID).map(\.id) == [secondVideoID])
        try await temp.database.assignVideos([secondVideoID], to: secondProjectID)
        sharedVideos = try await temp.database.fetchVideos(projectID: secondProjectID)
        #expect(sharedVideos.count == 2)
        try await temp.database.removeVideos([firstVideoID], from: secondProjectID)
        #expect(try await temp.database.fetchVideos(projectID: secondProjectID).map(\.id) == [secondVideoID])
        #expect(try await temp.database.fetchVideos(projectID: migrated.id).count == 2)
        #expect(try await temp.database.fetchScenes(projectID: migrated.id).count == 2)
        projects = try await temp.database.fetchProjects()
        #expect(projects.first(where: { $0.id == secondProjectID })?.sourceCount == 1)
    }

    @Test("project cards draw only videos on this Mac and name the first source")
    func projectCardMedia() async throws {
        let temp = try await TempDatabase()
        try await temp.database.ensureDefaultProject(profileName: "Fixture", legacyTimelineJSON: nil)
        let raw = try SQLiteConnection(path: temp.path.path)
        let folder = temp.path.deletingLastPathComponent()
        // The first video never reached this Mac, the second was deleted.
        try raw.execute("INSERT INTO videos (hash, filename, path) VALUES ('elsewhere', 'elsewhere.mov', '')")
        let elsewhere = raw.lastInsertRowID
        try raw.execute("INSERT INTO videos (hash, filename, path) VALUES ('gone', 'gone.mov', ?)",
                        [.text(folder.appendingPathComponent("gone.mov").path)])
        let gone = raw.lastInsertRowID
        let present = folder.appendingPathComponent("here.mov")
        try Data([0]).write(to: present)
        try raw.execute("INSERT INTO videos (hash, filename, path) VALUES ('here', 'here.mov', ?)", [.text(present.path)])
        let here = raw.lastInsertRowID
        let mixed = try await temp.database.createProject(
            profileName: "Fixture", name: "Same", videoIDs: [elsewhere, gone, here])
        let remote = try await temp.database.createProject(
            profileName: "Fixture", name: "Same", videoIDs: [elsewhere])
        let empty = try await temp.database.createProject(profileName: "Fixture", name: "Empty")

        let projects = try await temp.database.fetchProjects()
        let cards = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        #expect(cards[mixed]?.thumbnailPaths == [present.path])
        #expect(cards[mixed]?.sourceSummary == "elsewhere.mov + 2 more")
        #expect(cards[remote]?.thumbnailPaths == [])
        #expect(cards[remote]?.sourceSummary == "elsewhere.mov")
        #expect(cards[empty]?.sourceSummary == "No videos yet")
        let home = try #require(projects.first { $0.isHome })
        #expect(home.thumbnailPaths == [present.path])
        #expect(home.sourceNames.isEmpty)
    }

    @Test("deleting a project preserves media and outputs and can move its timelines to Home")
    func projectDeleteSemantics() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        try await temp.database.ensureDefaultProject(profileName: "Fixture", legacyTimelineJSON: nil)
        let home = try #require(try await temp.database.fetchProjects().first(where: \.isHome))
        let projectID = try await temp.database.createProject(
            profileName: "Fixture", name: "Disposable", videoIDs: [videoID]
        )
        let documentJSON = String(data: try JSONEncoder().encode(TimelineDocument()), encoding: .utf8) ?? "{}"
        _ = try await temp.database.createTimeline(
            projectID: projectID,
            name: "Keep This Cut",
            documentJSON: documentJSON
        )
        let outputID = try await temp.database.insertGeneratedVideo(
            path: "/tmp/project-output.mp4",
            duration: 10,
            timelineJSON: documentJSON,
            wizardProvider: "fixture",
            wizardModel: "test",
            projectID: projectID
        )

        try await temp.database.moveTimelines(from: projectID, to: home.id)
        try await temp.database.deleteProject(id: projectID)

        #expect(try await temp.database.fetchVideos(projectID: home.id).map(\.id) == [videoID])
        #expect(try await temp.database.fetchTimelines(projectID: home.id).contains { $0.name == "Keep This Cut" })
        #expect(try await temp.database.fetchGeneratedVideos(projectID: home.id).contains { $0.id == outputID })
        let raw = try SQLiteConnection(path: temp.path.path)
        let owner = try raw.query(
            "SELECT project_id FROM generated_videos WHERE id = ?",
            [.integer(outputID)]
        ).first?["project_id"]
        #expect(owner?.intValue == nil)

        let cascadeProjectID = try await temp.database.createProject(
            profileName: "Fixture",
            name: "Delete Timelines"
        )
        let deletedTimelineID = try await temp.database.createTimeline(
            projectID: cascadeProjectID,
            name: "Delete This Cut",
            documentJSON: documentJSON
        )
        try await temp.database.deleteProject(id: cascadeProjectID)
        let remainingTimelineCount = try raw.query(
            "SELECT COUNT(*) AS count FROM timelines WHERE id = ?",
            [.integer(deletedTimelineID)]
        ).first?["count"]?.intValue
        #expect(remainingTimelineCount == 0)
    }

    @Test("timelines and generated outputs remain inside their project")
    func projectTimelinesAndOutputs() async throws {
        let temp = try await TempDatabase()
        _ = try await temp.seedVideo()
        try await temp.database.ensureDefaultProject(profileName: "Fixture",
                                                     legacyTimelineJSON: nil)
        let projects = try await temp.database.fetchProjects()
        let firstProjectID = try #require(projects.first?.id)
        let secondProjectID = try await temp.database.createProject(profileName: "Fixture", name: "Second")
        let documentJSON = String(data: try JSONEncoder().encode(TimelineDocument()), encoding: .utf8) ?? "{}"

        _ = try await temp.database.createTimeline(projectID: firstProjectID,
                                                   name: "Builder Cut",
                                                   documentJSON: documentJSON)
        _ = try await temp.database.insertGeneratedVideo(
            path: "/tmp/fixture.mp4", duration: 10, timelineJSON: documentJSON,
            wizardProvider: "fixture", wizardModel: "test", projectID: firstProjectID,
            batchID: "run-1"
        )

        let firstOutputs = try await temp.database.fetchGeneratedVideos(projectID: firstProjectID)
        let secondOutputs = try await temp.database.fetchGeneratedVideos(projectID: secondProjectID)
        #expect(firstOutputs.count == 1)
        #expect(secondOutputs.isEmpty)
        let timelines = try await temp.database.fetchTimelines(projectID: firstProjectID)
        #expect(timelines.count == 2)
        #expect(timelines.contains { $0.isWizard })
        let secondTimelines = try await temp.database.fetchTimelines(projectID: secondProjectID)
        #expect(secondTimelines.isEmpty)
    }

    @Test("project UI state restores detailed state and decodes older rows")
    func projectUIStateCompatibility() throws {
        let legacy = Data(#"{"section":"scenes","sceneFilter":"curated"}"#.utf8)
        let decoded = try JSONDecoder().decode(ProjectUIState.self, from: legacy)
        #expect(decoded.section == "scenes")
        #expect(decoded.sceneFilter == "curated")
        #expect(decoded.sceneSelection.isEmpty)
        #expect(decoded.outputsSort == "newest")

        let clipID = UUID()
        let state = ProjectUIState(
            outputsScrollID: 51,
            sourceSelection: [11],
            sourceScrollID: 11,
            sceneSelection: [21],
            sceneScrollID: 21,
            sceneRunSelection: [31],
            sceneTagFilter: "person:alex",
            sceneSearchText: "knockdown",
            sceneShowHidden: true,
            sceneSortByScore: true,
            sceneMinimumScore: 7,
            sceneShowSequenceParts: true,
            sceneFavoritesOnly: true,
            timelineSelection: .clip(clipID),
            timelineFocusedTrack: 2,
            timelineScrollX: 140,
            timelineScrollY: 28
        )
        let roundTrip = try JSONDecoder().decode(
            ProjectUIState.self,
            from: JSONEncoder().encode(state)
        )
        #expect(roundTrip == state)
    }
}

private final class DatabaseBundleToken {}

struct LearnedDatabaseMigrationTests {
    @Test func versionNineDatabaseGetsStableLessonIDs() async throws {
        let temp = try TempDirectory()
        let path = temp.url.appendingPathComponent("legacy.db")
        let raw = try SQLiteConnection(path: path.path)
        try raw.executeScript("""
            CREATE TABLE wizard_lessons (
                id INTEGER PRIMARY KEY, text TEXT NOT NULL, pinned INTEGER DEFAULT 0,
                evidence TEXT DEFAULT '', provider TEXT, model TEXT,
                created_at TEXT DEFAULT (datetime('now')), updated_at TEXT DEFAULT (datetime('now'))
            );
            INSERT INTO wizard_lessons (text) VALUES ('Original');
            PRAGMA user_version = 9;
            """)
        let database = try Database(path: path)
        let lesson = try #require(try await database.fetchLessons().first)
        #expect(lesson.learnedID == LearnedPreferences.stableID("Original"))
        try await database.updateLesson(id: lesson.id, text: "Edited", pinned: true)
        #expect(try await database.fetchLessons().first?.learnedID == lesson.learnedID)
    }
}

@Suite("On-device pass timing")
struct OnDevicePassTimingTests {
    @Test func transcriptPeopleAndFramingKeepTheirDurations() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        let videoID = try await database.registerVideo(hash: "h", filename: "a.mp4", path: "/tmp/a.mp4",
                                                       duration: 30, width: 1920, height: 1080, wide: true)
        try await database.replaceTranscripts(videoID: videoID, transcriptionKey: "test-transcription", language: "en", isTranslation: false,
                                              segments: [.init(start: 0, end: 2, text: "hi")],
                                              provider: "apple", model: "SpeechTranscriber", seconds: 41.5)
        try await database.replaceTranscripts(videoID: videoID, transcriptionKey: "test-transcription", language: "pt", isTranslation: true,
                                              segments: [.init(start: 0, end: 2, text: "oi")],
                                              provider: "claude", model: "m", seconds: 3)
        let rows = try await database.fetchTranscripts(videoID: videoID)
        #expect(rows.first { !$0.isTranslation }?.provenance?.duration == 41.5)
        #expect(rows.first { $0.isTranslation }?.seconds == 3)
        // Only the original-language pass stamps the video.
        var video = try #require(try await database.video(id: videoID))
        #expect(video.speechSeconds == 41.5)

        try await database.replaceVideoPeople(videoID: videoID, entries: [],
                                              provenance: AIProvenance(provider: "gemini", model: "g", duration: 7.25))
        video = try #require(try await database.video(id: videoID))
        #expect(video.peopleProvenance?.duration == 7.25)
        #expect(video.peopleProvenance?.durationLabel == "7.2 s")
        // A later save without timing keeps the recorded number.
        try await database.replaceVideoPeople(videoID: videoID, entries: [], provenance: nil)
        #expect(try await database.video(id: videoID)?.peopleSeconds == 7.25)

        let runID = try await database.saveAnalysis(videoID: videoID, runName: "run", instructions: "",
                                                    sampleInterval: nil, notesJSON: nil,
                                                    tagRanges: ["action": [(start: 1.0, end: 4.0)]], moments: [],
                                                    analyzedTags: ["action"], provider: "claude", model: "m", mode: "visual")
        let scene = try #require(try await database.fetchScenes(videoID: videoID).first { $0.runID == runID })
        try await database.setSceneCenterStagePath(scene.id, json: "{}", seconds: 2.5)
        let roles = AISettingsJSON.decode([AIRole].self, try await database.fetchScenes(sceneID: scene.id).first?.modelsJSON) ?? []
        let framing = try #require(roles.first { $0.role == "Framing" })
        #expect(framing.provenance.provider == AIProvenance.appleProvider)
        #expect(framing.provenance.duration == 2.5)
    }
}

@Suite("Schema version gate")
struct SchemaVersionGateTests {
    @Test func version13GainsPrerequisiteReceipts() async throws {
        let temp = try await TempDatabase()
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("DROP TABLE builder_prerequisites")
        try raw.execute("PRAGMA user_version = 13")
        let reopened = try Database(path: temp.path)
        _ = reopened
        #expect(try raw.columnNames(of: "builder_prerequisites").contains("outcome_json"))
        #expect(try raw.query("PRAGMA user_version").first?["user_version"]?.intValue == Database.schemaVersion)
    }

    @Test func version12GainsBuilderRunTables() async throws {
        let temp = try await TempDatabase()
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("DROP TABLE timeline_wizard_before")
        try raw.execute("DROP TABLE builder_runs")
        try raw.execute("ALTER TABLE timelines DROP COLUMN document_revision")
        try raw.execute("PRAGMA user_version = 12")
        let reopened = try Database(path: temp.path)
        _ = reopened
        #expect(Database.schemaVersion == 58)
        #expect(try raw.query("PRAGMA user_version").first?["user_version"]?.intValue == Database.schemaVersion)
        #expect(try raw.columnNames(of: "builder_runs").contains("baseline_revision"))
        #expect(try raw.columnNames(of: "timeline_wizard_before").contains("document_json"))
        #expect(try raw.columnNames(of: "timelines").contains("document_revision"))
    }

    /// A database stamped one version behind must gain the columns that the
    /// newest migration adds. This is the 1.60 regression: columns were added
    /// to migrate() without bumping schemaVersion, so stamped databases never
    /// received them and every people/transcript save failed.
    @Test func previousVersionGainsTimingColumns() async throws {
        let temp = try await TempDatabase()
        let raw = try SQLiteConnection(path: temp.path.path)
        // The build being simulated had an update trigger that named no column;
        // SQLite refuses to drop a column a trigger names.
        try raw.execute("DROP TRIGGER videos_sync_update")
        try raw.execute("DROP TRIGGER transcripts_sync_update")
        for column in ["people_seconds", "speech_seconds"] {
            try raw.execute("ALTER TABLE videos DROP COLUMN \(column)")
        }
        try raw.execute("ALTER TABLE transcripts DROP COLUMN seconds")
        try raw.execute("PRAGMA user_version = \(Database.schemaVersion - 1)")
        #expect(!(try raw.columnNames(of: "videos")).contains("people_seconds"))

        let reopened = try Database(path: temp.path)
        #expect(try raw.query("PRAGMA user_version").first?["user_version"]?.intValue == Database.schemaVersion)
        #expect(try raw.columnNames(of: "videos").contains("people_seconds"))
        #expect(try raw.columnNames(of: "videos").contains("speech_seconds"))
        #expect(try raw.columnNames(of: "transcripts").contains("seconds"))
        let videoID = try await reopened.registerVideo(hash: "h", filename: "a.mp4", path: "/tmp/a.mp4",
                                                       duration: 1, width: 1, height: 1, wide: false)
        try await reopened.replaceVideoPeople(videoID: videoID, entries: [],
                                              provenance: AIProvenance(provider: "gemini", duration: 1))
        #expect(try await reopened.video(id: videoID)?.peopleSeconds == 1)
    }
}

extension DatabaseTests {
    @Test func generatedVideoFavoriteMigratesAndRoundTrips() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        let id = try await database.insertGeneratedVideo(path: "/tmp/favorite-output.mp4", duration: 10,
            timelineJSON: "{}", wizardProvider: nil, wizardModel: nil)
        #expect(try await database.fetchGeneratedVideos().first?.favorite == false)
        // Simulate a version-18 database that has no generated-video favorite column.
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("ALTER TABLE generated_videos DROP COLUMN favorite")
        try raw.execute("PRAGMA user_version = 18")
        let reopened = try Database(path: temp.path)
        #expect(try raw.columnNames(of: "generated_videos").contains("favorite"))
        #expect(try await reopened.fetchGeneratedVideos().first?.favorite == false)
        try await reopened.setGeneratedVideoFavorite(id, favorite: true)
        let again = try Database(path: temp.path)
        #expect(try await again.fetchGeneratedVideos().first?.favorite == true)
        try await again.setGeneratedVideoFavorite(id, favorite: false)
        #expect(try await reopened.fetchGeneratedVideos().first?.favorite == false)
    }
}

extension DatabaseTests {
    @Test func translationAvailabilityNeverFallsBackToOriginals() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        let otherID = try await temp.seedVideo()
        let rows = [TranscriptSegment(start: 0, end: 2, text: "Hello", words: nil)]
        try await temp.database.replaceTranscripts(videoID: videoID, transcriptionKey: "test-transcription", language: "pt", isTranslation: false,
            segments: rows, provider: "test", model: nil)
        #expect(try await !temp.database.hasTranscriptTranslation(videoID: videoID, language: "en"))
        try await temp.database.replaceTranscripts(videoID: videoID, transcriptionKey: "test-transcription", language: "en", isTranslation: true,
            segments: rows, provider: "test", model: nil)
        #expect(try await temp.database.hasTranscriptTranslation(videoID: videoID, language: "en"))
        #expect(try await !temp.database.hasTranscriptTranslation(videoID: otherID, language: "en"))
        #expect(try await !temp.database.hasTranscriptTranslation(videoID: videoID, language: "es"))
        #expect(try await temp.database.hasTranscriptTranslation(videoID: videoID, language: "en", start: 1, end: 3))
        #expect(try await !temp.database.hasTranscriptTranslation(videoID: videoID, language: "en", start: 2, end: 3))
        try await temp.database.replaceTranscripts(videoID: videoID, transcriptionKey: "test-transcription", language: "en", isTranslation: true,
            segments: [], provider: "test", model: nil)
        #expect(try await !temp.database.hasTranscriptTranslation(videoID: videoID, language: "en"))
    }
}


extension DatabaseTests {
    @Test func version22GainsTagFieldsAndPersistsEditsAcrossReopen() async throws {
        let temp = try await TempDatabase()
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("DROP TABLE person_tag_fields")
        try raw.execute("PRAGMA user_version = 22")
        let migrated = try Database(path: temp.path)
        let person = try await migrated.createPerson(name: "Alex")
        let provenance = AIProvenance(provider: "test", model: "fixture", task: "tag_text")
        try await migrated.savePersonTagField(personKey: person.key, field: "Role", value: "Host", provenance: provenance)
        let reopened = try Database(path: temp.path)
        let field = try #require(try await reopened.personTagFields(personKey: person.key).first)
        #expect(field.value == "Host" && field.provenance == provenance)
        #expect(try raw.query("PRAGMA user_version").first?["user_version"]?.intValue == Database.schemaVersion)
        try await reopened.clearPersonTagField(personKey: person.key, field: "Role")
        #expect(try await reopened.personTagFields(personKey: person.key).isEmpty)
    }

    @Test func mergingAndDeletingPeoplePreservesThenCleansTagFields() async throws {
        let temp = try await TempDatabase()
        let source = try await temp.database.createPerson(name: "Source")
        let target = try await temp.database.createPerson(name: "Target")
        try await temp.database.savePersonTagField(personKey: source.key, field: "Role", value: "Host", provenance: nil)
        try await temp.database.savePersonTagField(personKey: source.key, field: "Team", value: "Source team", provenance: nil)
        try await temp.database.savePersonTagField(personKey: target.key, field: "Team", value: "Target team", provenance: nil)
        try await temp.database.mergePeople(source: source, into: target)
        let fields = try await temp.database.personTagFields(personKey: target.key)
        #expect(fields.count == 2)
        #expect(fields.first { $0.field == "Team" }?.value == "Target team")
        #expect(try await temp.database.personTagFields(personKey: source.key).isEmpty)
        try await temp.database.deletePerson(target)
        #expect(try await temp.database.personTagFields().isEmpty)
    }

    @Test func quickVerdictKeepsADetailedReview() async throws {
        let temp = try await TempDatabase()
        let db = temp.database
        let video = try await db.insertGeneratedVideo(path: "/tmp/reel.mp4", duration: 4, timelineJSON: "{}",
                                                      wizardProvider: "fixture", wizardModel: nil)
        try await db.saveReview(GenerationReview(generatedVideoID: video, verdict: 1, dimensions: ["hook": 1],
                                                 note: "Strong open", createdAt: nil),
                                clips: [ClipReview(clipIndex: 0, sceneID: nil, verdict: -1, reasons: ["too long"])])
        try await db.saveReviewVerdict(generatedVideoID: video, verdict: -1)
        let saved = try #require(try await db.fetchReview(generatedVideoID: video))
        #expect(saved.review.verdict == -1)
        #expect(saved.review.dimensions == ["hook": 1] && saved.review.note == "Strong open")
        #expect(saved.clips.map(\.reasons) == [["too long"]])
        // With no review yet, a thumbs tap creates one.
        let other = try await db.insertGeneratedVideo(path: "/tmp/other.mp4", duration: 4, timelineJSON: "{}",
                                                      wizardProvider: "fixture", wizardModel: nil)
        try await db.saveReviewVerdict(generatedVideoID: other, verdict: 1)
        #expect(try await db.fetchReview(generatedVideoID: other)?.review.verdict == 1)
    }

    @Test func renamedSourceRelinksSavedTimelines() async throws {
        let temp = try await TempDatabase()
        let db = temp.database
        let project = try await db.createProject(profileName: "One", name: "P", videoIDs: [])
        var clip = Fixtures.timelineClip(sceneID: nil, sourceStart: 0, duration: 5)
        clip.videoFile = "/footage/Old name.mp4"
        var other = Fixtures.timelineClip(sceneID: nil, sourceStart: 0, duration: 5, startTime: 5)
        other.videoFile = "/footage/Another.mp4"
        let json = String(decoding: try JSONEncoder().encode(Fixtures.timelineDocument(clips: [clip, other])), as: UTF8.self)
        let id = try await db.createTimeline(projectID: project, name: "T", documentJSON: json)
        #expect(try await db.relinkTimelineVideoFile(from: "/footage/Old name.mp4", to: "/footage/New name.mp4") == 1)
        let files = try #require(try await db.fetchTimeline(id: id)?.document).videoTrack.map(\.videoFile)
        #expect(files == ["/footage/New name.mp4", "/footage/Another.mp4"])
        #expect(try await db.relinkTimelineVideoFile(from: "/footage/Old name.mp4", to: "/x.mp4") == 0)
    }

    @Test("a library stamped by a newer build is refused and keeps its stamp")
    func newerLibraryIsRefused() async throws {
        let temp = try await TempDatabase()
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("PRAGMA user_version = \(Database.schemaVersion + 1)")
        #expect(throws: Database.NewerLibrary(stamped: Database.schemaVersion + 1,
                                              supported: Database.schemaVersion)) {
            try Database(path: temp.path)
        }
        #expect(try raw.query("PRAGMA user_version").first?["user_version"]?.intValue
                == Database.schemaVersion + 1, "the stamp is never lowered")
        let message = try #require(Database.NewerLibrary(stamped: 45, supported: 44).errorDescription)
        #expect(message.contains("newer Clip Builder"))
    }

    @Test("a schema upgrade backs the library up first, with its rows and old stamp")
    func upgradeBacksUpTheLibrary() async throws {
        let temp = try await TempDatabase()
        try await temp.seedVideo()
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("PRAGMA user_version = \(Database.schemaVersion - 1)")
        let backups = temp.directory.url.appendingPathComponent("backups", isDirectory: true)

        _ = try Database(path: temp.path, backupFolder: backups)
        let files = try FileManager.default.contentsOfDirectory(atPath: backups.path)
        let name = try #require(files.first)
        #expect(files.count == 1)
        #expect(name.hasPrefix("test "))
        #expect(name.hasSuffix(" before-v\(Database.schemaVersion).db"))
        let copy = try SQLiteConnection(path: backups.appendingPathComponent(name).path)
        #expect(try copy.query("PRAGMA user_version").first?["user_version"]?.intValue
                == Database.schemaVersion - 1)
        #expect(try copy.query("SELECT COUNT(*) AS n FROM videos").first?["n"]?.intValue == 1)
        #expect(try raw.query("PRAGMA user_version").first?["user_version"]?.intValue == Database.schemaVersion)

        // Reopening at the current version makes no second backup.
        _ = try Database(path: temp.path, backupFolder: backups)
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).count == 1)
    }

    @Test("only a library under profiles_db is backed up unasked, beside it")
    func defaultBackupFolder() {
        let library = URL(fileURLWithPath: "/data/profiles_db/Peace Grappler.db")
        #expect(Database.defaultBackupFolder(for: library)?.path == "/data/db-backups")
        #expect(Database.defaultBackupFolder(for: URL(fileURLWithPath: "/tmp/x/test.db")) == nil)
        let name = Database.backupName(for: library, at: Date(timeIntervalSince1970: 0))
        #expect(name.hasPrefix("Peace Grappler "))
        #expect(name.hasSuffix(" before-v\(Database.schemaVersion).db"))
    }
}
