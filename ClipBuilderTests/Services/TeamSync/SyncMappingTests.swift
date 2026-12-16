import Foundation
import Testing
@testable import Clip_Builder

struct SyncMappingTests {
    @Test("Lesson wire format remaps integer ids and excludes paths while retaining future fields")
    func roundTrip() throws {
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        let syncID = UUID().uuidString.lowercased()
        let local: SQLRow = ["id": .integer(41), "sync_id": .text(syncID), "text": .text("Keep the hook short"),
                             "pinned": .integer(1), "evidence": .text("Review"), "provider": .text("test"),
                             "model": .null, "learned_id": .text("stable-lesson"), "created_at": .text("2026-10-06 00:00:00"),
                             "updated_at": .null, "path": .text("/private/secret.mov"), "thumbnail_path": .text("/local/a.png")]
        let future: SyncJSON = .object(["flags": .array([.bool(true), .null]), "weight": .number(Decimal(string: "12345678901234567890.123")!)])
        let wire = try SyncMapping.wire(local: local, syncID: syncID, scope: scope, preserved: ["future": future])
        let decoded = try JSONDecoder().decode(SyncMapping.WireRow.self, from: JSONEncoder().encode(wire))
        let received = try SyncMapping.local(wire: decoded, localID: 999, scope: scope)
        #expect(received["id"]?.intValue == 999)
        #expect(received["sync_id"]?.stringValue == syncID)
        #expect(received["text"]?.stringValue == local["text"]?.stringValue)
        #expect(received["pinned"]?.intValue == 1)
        #expect(wire["id"] == nil)
        #expect(wire["path"] == nil)
        #expect(wire["thumbnail_path"] == nil)
        #expect(wire["center_stage_path"] == nil)
        let again = try SyncMapping.wire(local: received, syncID: syncID, scope: scope, preserved: decoded)
        #expect(again == wire)
        #expect(again["future"] == future)
    }

    @Test("Cursors compare instants and preserve microseconds across timestamp spellings")
    func cursorOrdering() throws {
        let a = SyncCursor(timestamp: "2026-10-06T00:00:00.000001Z", syncID: "a")
        let b = SyncCursor(timestamp: "2026-10-06T00:00:00.000002+00:00", syncID: "a")
        #expect(try b.isAfter(a))
        let same = SyncCursor(timestamp: "2026-10-06T00:00:00.000002Z", syncID: "b")
        #expect(try same.isAfter(b))
        #expect(throws: SyncError.self) {
            try SyncCursor(timestamp: "invalid", syncID: "a").instant
        }
    }

    @Test("Rows from another team or profile are refused")
    func scopeValidation() throws {
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        let wire = try SyncMapping.wire(local: nil, syncID: UUID().uuidString, scope: scope)
        #expect(throws: SyncError.self) {
            try SyncMapping.identity(wire, scope: SyncScope(teamID: UUID(), profileID: scope.profileID))
        }
        #expect(throws: SyncError.self) {
            try SyncMapping.identity(wire, scope: SyncScope(teamID: scope.teamID, profileID: UUID()))
        }
    }
}

extension SyncMappingTests {
    @Test("Every Phase 1 and Phase 2 projection preserves portable values and strips local paths", arguments: SyncTable.all)
    func everyTable(table: SyncTable) throws {
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        var local: SQLRow = [:]
        for column in table.columns {
            if table.references[column] != nil { local[column] = .text(UUID().uuidString.lowercased()) }
            else if table.integers.contains(column) { local[column] = .integer(["pinned", "vip"].contains(column) ? 1 : 42) }
            else if table.reals.contains(column) { local[column] = .real(12.75) }
            else { local[column] = .text(column.hasSuffix("_json") ? "{}" : "portable-\(column)") }
        }
        local["path"] = .text("/private/mac-only.mov")
        local["thumbnail_path"] = .text("/private/thumbnail.jpg")
        local["center_stage_path"] = .text("/private/camera.json")
        let identity = table.name == "profile_documents" ? scope.profileID.uuidString : UUID().uuidString
        let wire = try SyncMapping.wire(local: local, syncID: identity, scope: scope,
                                       preserved: ["future_field": .object(["enabled": .bool(true)])], table: table)
        let decoded = try JSONDecoder().decode(SyncMapping.WireRow.self, from: JSONEncoder().encode(wire))
        let received = try SyncMapping.local(wire: decoded, localID: nil, scope: scope, table: table)
        for column in table.columns {
            #expect(received[column]?.stringValue == local[column]?.stringValue, "\(table.name).\(column)")
        }
        #expect(wire["path"] == nil)
        #expect(wire["thumbnail_path"] == nil)
        #expect(wire["center_stage_path"] == nil)
        #expect(try SyncMapping.wire(local: received, syncID: identity, scope: scope, preserved: decoded, table: table) == wire)
    }

    @Test("Shared profile JSON excludes machine configuration and preserves local exemplar files on apply")
    func profileDocument() throws {
        var profile = BrandProfile(name: "Local")
        profile.profileID = UUID()
        profile.teamID = UUID()
        profile.logoPath = "/private/logo.png"
        profile.sourceFolder = "/private/footage"
        profile.houseStyle = "Keep the opening short"
        profile.aiRouting = ProfileAIRouting(tasks: ["wizard": "codex"], taskModels: ["wizard": "team-model"])
        profile.editing = ProfileEditingDefaults()
        profile.editing?.podcast.deadAirSeconds = 2.75
        profile.defaultRenderSettings.preset = .landscape1080
        profile.buzzSources = ["news"]
        profile.buzzExtraSources = "r/ufc"
        profile.miniInstructions = "Keep the hook short"
        profile.teamDriveFolderID = "drive-folder-1"
        profile.teamDriveFolderName = "Shared with me › PAX Folder"
        profile.tasteCategories = [TasteCategory(key: "fight", label: "Fights", exemplarFrames: ["/private/frame.jpg"])]
        let json = try TeamProfileDocument.encode(profile)
        #expect(!json.contains("/private"))
        #expect(!json.contains("team_id"))
        let fields = try JSONDecoder().decode(SyncMapping.WireRow.self, from: Data(json.utf8))
        for key in ["editing", "ai_routing", "default_render_settings", "buzz_sources", "buzz_extra_sources", "mini_instructions",
                    "team_drive_folder_id", "team_drive_folder_name"] {
            #expect(fields[key] != nil)
        }
        for key in ["logo_path", "source_folder", "output_folder", "taste_exemplar_frames",
                    "instagram_publish_account", "learned_sharing", "team_sync_paused",
                    "taste_rubric_provenance", "house_style_provenance"] {
            #expect(fields[key] == nil)
        }
        var receiver = profile
        receiver.aiRouting = nil
        receiver.editing = nil
        receiver.defaultRenderSettings = RenderSettings()
        receiver.buzzSources = []
        receiver.buzzExtraSources = ""
        receiver.miniInstructions = nil
        receiver.sourceFolder = "/private/receiver"
        receiver.houseStyle = "Old"
        let applied = try TeamProfileDocument.applying(json, to: receiver)
        #expect(applied.houseStyle == profile.houseStyle)
        #expect(applied.aiRouting == profile.aiRouting)
        #expect(applied.editing == profile.editing)
        #expect(applied.defaultRenderSettings == profile.defaultRenderSettings)
        #expect(applied.buzzSources == profile.buzzSources)
        #expect(applied.buzzExtraSources == profile.buzzExtraSources)
        #expect(applied.miniInstructions == profile.miniInstructions)
        #expect(applied.sourceFolder == receiver.sourceFolder)
        #expect(applied.tasteCategories[0].exemplarFrames == receiver.tasteCategories[0].exemplarFrames)
    }

    private func adopt(_ remote: BrandProfile, into local: BrandProfile, baseline: BrandProfile) throws -> TeamProfileDocument.Adoption {
        try TeamProfileDocument.adopting(TeamProfileDocument.encode(remote), into: local,
                                         baseline: TeamProfileDocument.encode(baseline))
    }

    @Test("Team upload folder: a local clear is kept while the team's copy is unchanged; a newer team folder replaces a local pick")
    func adoptTeamDriveFolder() throws {
        var original = BrandProfile(name: "Shared")
        original.teamDriveFolderID = "folder-a"
        original.teamDriveFolderName = "Shared with me › A"
        var local = original
        local.teamDriveFolderID = ""
        local.teamDriveFolderName = ""
        #expect(local.teamDriveFolder == nil)
        let cleared = try adopt(original, into: local, baseline: original)
        #expect(cleared.profile.teamDriveFolder == nil)
        #expect(!cleared.replacedLocalEdits)
        var remote = original
        remote.teamDriveFolderID = "folder-c"
        remote.teamDriveFolderName = "Shared with me › C"
        var localPick = original
        localPick.teamDriveFolderID = "folder-b"
        localPick.teamDriveFolderName = "Shared with me › B"
        let replaced = try adopt(remote, into: localPick, baseline: original)
        #expect(replaced.profile.teamDriveFolder?.id == "folder-c")
        #expect(replaced.profile.teamDriveFolder?.name == "Shared with me › C")
        #expect(replaced.replacedLocalEdits)
        let adopted = try adopt(remote, into: original, baseline: original)
        #expect(adopted.profile.teamDriveFolder?.id == "folder-c")
        #expect(!adopted.replacedLocalEdits)
    }

    @Test("Both sides changed: the team's document is taken whole, never mixed field by field")
    func adoptionNeverMixes() throws {
        var original = BrandProfile(name: "Shared")
        original.aiRouting = ProfileAIRouting(tasks: ["wizard": "claude", "critique": "claude"],
                                              taskModels: ["wizard": "old-planner", "critique": "old-critic"])
        original.editing = ProfileEditingDefaults()
        original.editing?.footage.setDubLanguages(["es", "pt-BR"])
        var remote = original
        remote.aiRouting?.tasks["wizard"] = "codex"
        remote.editing?.podcast.deadAirSeconds = 3
        remote.editing?.footage.setDubLanguages(["fr"])
        var local = original
        local.aiRouting?.tasks["critique"] = "gemini"
        local.editing?.transitions.xfadeDuration = 0.7
        local.editing?.footage.setDubLanguages(["es"])
        let result = try adopt(remote, into: local, baseline: original)
        #expect(result.replacedLocalEdits)
        #expect(result.profile.aiRouting == remote.aiRouting)
        #expect(result.profile.editing == remote.editing)
        #expect(result.profile.editing?.footage.dubLanguage == "fr")
        #expect(result.profile.editing?.footage.profileDubLanguages == ["fr"])
        // The team's copy unchanged: this Mac's edits are kept, whole.
        let kept = try adopt(original, into: local, baseline: original)
        #expect(!kept.replacedLocalEdits)
        #expect(kept.profile.aiRouting == local.aiRouting)
        #expect(kept.profile.editing == local.editing)
    }
}

extension SyncMappingTests {
    @Test("Asset identity resolves aliases, known moved roots, and never falls back to the basename")
    func assetIdentityPaths() throws {
        let root = URL(fileURLWithPath: "/private/tmp/SyncAssets-\(UUID().uuidString)")
        let alias = root.appendingPathExtension("alias")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        defer {
            try? FileManager.default.removeItem(at: alias)
            try? FileManager.default.removeItem(at: root)
        }
        let actual = TeamSyncAsset.identity(path: root.appendingPathComponent("a/IMG_0001.jpg").path, kind: "images", knownRoots: [root])
        #expect(actual == TeamSyncAsset.identity(path: alias.appendingPathComponent("a/IMG_0001.jpg").path, kind: "images", knownRoots: [root]))
        let moved = URL(fileURLWithPath: "/private/tmp/old-library")
        #expect(actual == TeamSyncAsset.identity(path: moved.appendingPathComponent("a/IMG_0001.jpg").path, kind: "images", knownRoots: [root, moved]))
        #expect(TeamSyncAsset.identity(path: "/unknown/a/IMG_0001.jpg", kind: "images") != TeamSyncAsset.identity(path: "/unknown/b/IMG_0001.jpg", kind: "images"))
    }
}

extension SyncMappingTests {
    @Test("Analysis settings strip nested source files and path arrays")
    func footageSettingsPrivacy() throws {
        let table = try SyncTable.named("analysis_runs")
        let wire = try SyncMapping.wire(local: ["settings_json": .text(#"{"sourceVideoPaths":["/private/secret.mov"],"nested":{"videoFile":"/private/secret.mov","source_folder":"/private/media","trim":4}}"#)],
            syncID: UUID().uuidString, scope: SyncScope(teamID: UUID(), profileID: UUID()), table: table)
        let settings = try #require(wire["settings_json"]?.string)
        #expect(!settings.contains("/private"))
        #expect(settings.contains("trim"))
    }
}

extension SyncMappingTests {
    @Test("REAL timestamps round trip bit-for-bit through wire JSON")
    func realTimestampPrecision() throws {
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        let table = try SyncTable.named("fight_events")
        var seed: UInt64 = 0x123456789abcdef
        for _ in 0..<1000 {
            seed = seed &* 6364136223846793005 &+ 1
            let time = Double(seed >> 11) / Double(UInt64(1) << 53) * 100_000
            let wire = try SyncMapping.wire(local: ["at_time": .real(time)], syncID: UUID().uuidString, scope: scope, table: table)
            let decoded = try JSONDecoder().decode(SyncMapping.WireRow.self, from: JSONEncoder().encode(wire))
            let local = try SyncMapping.local(wire: decoded, localID: nil, scope: scope, table: table)
            #expect(local["at_time"]?.doubleValue?.bitPattern == time.bitPattern)
        }
    }

    @Test("Present, offloaded, and truly absent footage have distinct admission states")
    func footageAvailabilityStates() async throws {
        let folder = try SyncTestFolder()
        let raw = try SQLiteConnection(path: folder.url.appendingPathComponent("profile.db").path)
        let local = folder.url.appendingPathComponent("present.mov")
        try Data("fixture".utf8).write(to: local)
        let offloaded = folder.url.appendingPathComponent("offloaded.mov").path
        try raw.execute("INSERT INTO videos(id, hash, filename, path) VALUES (1, 'present', 'Present.mov', ?)", [.text(local.path)])
        try raw.execute("INSERT INTO videos(id, hash, filename, path, drive_file_id, drive_offloaded) VALUES (2, 'offloaded', 'Offloaded.mov', ?, 'drive', 1)", [.text(offloaded)])
        try raw.execute("INSERT INTO videos(id, hash, filename, path) VALUES (3, 'absent', 'Absent.mov', ?)", [.text(folder.url.appendingPathComponent("absent.mov").path)])
        try raw.execute("INSERT INTO videos(id, hash, filename, path, drive_file_id) VALUES (4, 'remote', 'Remote.mov', NULL, 'remote-drive')")
        let present = try #require(try await folder.database.video(id: 1))
        let drive = try #require(try await folder.database.video(id: 2))
        let absent = try #require(try await folder.database.video(id: 3))
        let remote = try #require(try await folder.database.video(id: 4))
        #expect(present.isPresent)
        #expect(drive.isPresent)
        #expect(drive.locallyDownloaded == false)
        #expect(!absent.isPresent)
        #expect(!remote.isPresent)
        var clip = Fixtures.timelineClip(sceneID: nil)
        clip.videoFile = offloaded
        #expect(FootageAvailability.missingSource(document: Fixtures.timelineDocument(clips: [clip]), scenes: []) == nil)
        // Reading a hydrated snapshot never stats the path in a view body.
        try FileManager.default.removeItem(at: local)
        #expect(present.isPresent)
        #expect(try await folder.database.video(id: 1)?.isPresent == false)
    }

    @Test("A stale scene with no explicit video fallback remains skippable")
    func staleSceneSkipped() {
        var clip = Fixtures.timelineClip(sceneID: 999)
        clip.videoFile = nil
        let document = Fixtures.timelineDocument(clips: [clip])
        #expect(FootageAvailability.missingSource(document: document, scenes: []) == nil)
        var scene = Fixtures.scene(id: 999)
        scene.videoPath = ""
        #expect(FootageAvailability.missingSource(document: document, scenes: [scene]) == scene.videoFilename)
    }

    @Test("Express presets are never merged per entry: a newer team list replaces this Mac's edited one")
    func adoptExpressPresetsWhole() throws {
        func preset(_ name: String, captions: Bool = false, at seconds: Double = 1) -> MiniWizardPreset {
            var settings = MiniWizardSettings()
            settings.captions = captions
            return MiniWizardPreset(name: name, savedAt: Date(timeIntervalSince1970: seconds), settings: settings)
        }
        var original = BrandProfile(name: "Shared")
        original.expressPresets = [preset("Default"), preset("Old"), preset("Shared")]
        var remote = original
        remote.expressPresets = [preset("Default"), preset("Old"), preset("Podcast"), preset("Shared", captions: true, at: 9)]
        var local = original
        local.expressPresets = [preset("Default", captions: true, at: 5), preset("Interview"), preset("Shared")]
        let result = try TeamProfileDocument.adopting(TeamProfileDocument.encode(remote), into: local,
                                                      baseline: TeamProfileDocument.encode(original))
        #expect(result.replacedLocalEdits)
        #expect(result.profile.expressPresets?.map(\.name) == ["Default", "Old", "Podcast", "Shared"])
        #expect(result.profile.expressPresets?.first { $0.name == "Default" }?.settings.captions == false)
    }
}

extension SyncMappingTests {
    @Test func projectLanguagesTravelOnTheWire() throws {
        let table = try #require(SyncTable.history.first { $0.name == "projects" })
        #expect(table.columns.contains("languages_json"))
        let json = AnalysisRequest.json(ProjectLanguages(spoken: ["pt-BR"], captions: ["en"]))
        let local: SQLRow = ["languages_json": .text(json)]
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        let wire = try SyncMapping.wire(local: local, syncID: UUID().uuidString, scope: scope, table: table)
        #expect(wire["languages_json"] == .string(json))
    }
}
