import Foundation
import Testing
@testable import Clip_Builder

/// The shared profile document is never mixed field by field
/// (docs/Dub-All-Recipes-Plan.md, Profile sync rule). This Mac uploads its
/// waiting change only while the server still holds the copy it last saw;
/// when a teammate's newer document is there, that document is taken whole,
/// the waiting change is dropped and the user is told.
struct ProfileDocumentMergeTests {
    /// One team Mac: its own data folder and profile, synced as
    /// `TeamSyncState.performCycle` does (save, sync, adopt, report).
    final class TeamMac {
        let folder: SyncTestFolder
        let server: StubSyncServer
        let scope: SyncScope
        var profile: BrandProfile
        /// "Profile change replaced" notices this Mac would have shown.
        var notices = 0

        init(server: StubSyncServer, scope: SyncScope, profile: BrandProfile) async throws {
            folder = try SyncTestFolder()
            self.server = server
            self.scope = scope
            var profile = profile
            profile.teamID = scope.teamID
            profile.profileID = scope.profileID
            self.profile = profile
            try await folder.database.bindSync(to: scope)
        }

        var database: Database { folder.database }

        /// Save the profile's document (an edit queues it).
        func save() async throws { try await database.saveSyncProfile(profile) }

        /// `during`: an edit made here while the sync runs, before the
        /// adoption. `report` false: the cycle stops after the adoption,
        /// before the notice is shown.
        func sync(during edit: ((inout BrandProfile) -> Void)? = nil, report: Bool = true) async throws {
            try await save()
            try await engineSync()
            edit?(&profile)
            let adoption = try #require(try await database.syncProfileAdoption())
            let adopted = try TeamProfileDocument.adopting(adoption.document, into: profile, baseline: adoption.baseline,
                                                           joining: adoption.joining)
            profile = adopted.profile
            try await database.completeSyncProfileAdoption(profile, replacedLocalEdits: adopted.replacedLocalEdits)
            if report, try await database.takeProfileReplacedNotice() { notices += 1 }
        }

        func engineSync() async throws {
            try await SyncEngine(database: database, client: server.client(), scope: scope, batchSize: 1).sync()
        }

        func raw() throws -> SQLiteConnection {
            try SQLiteConnection(path: folder.url.appendingPathComponent("profile.db").path)
        }

        /// The push of the waiting document and its acknowledgement, then a
        /// Stop before the pull that follows (`SyncEngine.sync`).
        func pushThenStop() async throws {
            try await save()
            let table = try SyncTable.named("profile_documents")
            let changes = try await database.pendingSyncChanges(scope: scope, limit: 10, table: table)
            #expect(!changes.isEmpty)
            for change in changes { try await server.seed(change.wire, table: table.name) }
            try await database.acknowledgeSyncChanges(changes)
        }

        /// The server's copy as this Mac last saw it (`sync_wire_rows`).
        func baseline() throws -> BrandProfile? {
            let raw = try SQLiteConnection(path: folder.url.appendingPathComponent("profile.db").path)
            guard let wire = try raw.query("SELECT wire_json FROM sync_wire_rows WHERE \"table\" = 'profile_documents'")
                    .first?["wire_json"]?.stringValue else { return nil }
            let row = try JSONDecoder().decode(SyncMapping.WireRow.self, from: Data(wire.utf8))
            guard let document = row["document_json"]?.string else { return nil }
            return try TeamProfileDocument.applying(document, to: profile)
        }
    }

    private func serverProfile(_ server: StubSyncServer, like profile: BrandProfile) async throws -> BrandProfile {
        let json = try #require(await server.allRows(table: "profile_documents").first?["document_json"]?.string)
        return try TeamProfileDocument.applying(json, to: profile)
    }

    private func serverDocument(_ server: StubSyncServer) async throws -> SyncMapping.WireRow {
        let json = try #require(await server.allRows(table: "profile_documents").first?["document_json"]?.string)
        return try JSONDecoder().decode(SyncMapping.WireRow.self, from: Data(json.utf8))
    }

    /// A teammate on another build uploads the server's document changed
    /// by `edit` (keys this build lacks, or without keys it has).
    private func otherBuildPush(_ server: StubSyncServer, _ edit: (inout SyncMapping.WireRow) -> Void) async throws {
        var row = try #require(await server.allRows(table: "profile_documents").first)
        var document = try await serverDocument(server)
        edit(&document)
        row["document_json"] = .string(String(decoding: try JSONEncoder().encode(document), as: UTF8.self))
        try await server.seed(row, table: "profile_documents")
    }

    private func serverStamp(_ server: StubSyncServer) async -> String? {
        await server.allRows(table: "profile_documents").first?["server_updated_at"]?.string
    }

    /// A team made on Mac A and joined by Mac B, both synced.
    private func team(_ edit: (inout BrandProfile) -> Void = { _ in }) async throws -> (StubSyncServer, TeamMac, TeamMac) {
        let server = StubSyncServer(), scope = SyncScope(teamID: UUID(), profileID: UUID())
        var start = Fixtures.brand(name: "Team")
        start.tagline = "Old tagline"
        start.houseStyle = "Old style"
        edit(&start)
        let a = try await TeamMac(server: server, scope: scope, profile: start)
        try await a.sync()
        let b = try await TeamMac(server: server, scope: scope, profile: Fixtures.brand(name: "Team"))
        try await b.sync()
        #expect(b.profile.tagline == "Old tagline")
        #expect(try await a.database.syncPendingCount() == 0)
        #expect(try await b.database.syncPendingCount() == 0)
        #expect(a.notices == 0 && b.notices == 0)
        return (server, a, b)
    }

    // (a)
    @Test func aTeammatesNewerDocumentReplacesTheWaitingChangeWholeAndTheUserIsTold() async throws {
        let (server, a, b) = try await team()
        b.profile.houseStyle = "B's style"
        try await b.sync()
        let stamp = await serverStamp(server)
        // Mac A has not pulled B's document; its own edit waits.
        a.profile.tagline = "A's tagline"
        try await a.sync()
        // Not uploaded: the server still holds B's document.
        #expect(await serverStamp(server) == stamp)
        let shared = try await serverProfile(server, like: a.profile)
        #expect(shared.houseStyle == "B's style")
        #expect(shared.tagline == "Old tagline")
        // Taken whole: B's field, and A's edit dropped (never mixed in).
        #expect(a.profile.houseStyle == "B's style")
        #expect(a.profile.tagline == "Old tagline")
        #expect(try await a.database.syncPendingCount() == 0)
        #expect(a.notices == 1)
        // The next sync is quiet: nothing to upload, nothing to tell.
        try await a.sync()
        #expect(await serverStamp(server) == stamp)
        #expect(a.notices == 1)
    }

    @Test func aWaitingChangeWithNoCopyLastSeenNeverGoesOverTheTeamsDocument() async throws {
        let (server, a, b) = try await team()
        b.profile.houseStyle = "B's style"
        try await b.sync()
        // A build that never recorded the copy it saw.
        let raw = try SQLiteConnection(path: a.folder.url.appendingPathComponent("profile.db").path)
        try raw.execute("DELETE FROM sync_wire_rows WHERE \"table\" = 'profile_documents'")
        try raw.execute("DELETE FROM sync_cursors WHERE \"table\" = 'profile_documents'")
        a.profile.tagline = "A's tagline"
        try await a.sync()
        #expect(a.profile.houseStyle == "B's style")
        #expect(a.profile.tagline == "Old tagline")
        #expect(try await serverProfile(server, like: a.profile).tagline == "Old tagline")
        #expect(a.notices == 1)
    }

    // (b)
    @Test func aChangeOnAnUnchangedServerIsUploaded() async throws {
        let (server, a, b) = try await team()
        a.profile.tagline = "A's tagline"
        try await a.sync()
        #expect(try await serverProfile(server, like: a.profile).tagline == "A's tagline")
        #expect(try await a.database.syncPendingCount() == 0)
        #expect(a.notices == 0)
        // The acknowledged upload is the copy last seen.
        #expect(try a.baseline()?.tagline == "A's tagline")
        try await b.sync()
        #expect(b.profile.tagline == "A's tagline")
        #expect(b.notices == 0)
    }

    // (c)
    @Test func aPullOfTheCopyLastSeenKeepsTheWaitingChangeWhichIsThenUploaded() async throws {
        let (server, a, b) = try await team()
        a.profile.tagline = "Uploaded"
        try await a.pushThenStop()
        #expect(try a.baseline()?.tagline == "Uploaded")
        // Edited again before the next sync, whose pull brings back the
        // upload's own echo (the server still holds the copy last seen).
        a.profile.tagline = "Edited again"
        try await a.save()
        let rows = await server.allRows(table: "profile_documents")
        try await a.database.applySyncRows(rows, scope: a.scope, table: try SyncTable.named("profile_documents"))
        #expect(try await a.database.syncPendingCount() == 1)
        let kept = try #require(try await a.database.syncedProfileDocument())
        #expect(try TeamProfileDocument.applying(kept, to: a.profile).tagline == "Edited again")
        #expect(try a.baseline()?.tagline == "Uploaded")
        #expect(try await !a.database.takeProfileReplacedNotice())
        // A whole sync: the same pull, then the upload.
        try await a.sync()
        #expect(a.profile.tagline == "Edited again")
        #expect(try await serverProfile(server, like: a.profile).tagline == "Edited again")
        #expect(try await a.database.syncPendingCount() == 0)
        #expect(a.notices == 0)
        try await b.sync()
        #expect(b.profile.tagline == "Edited again")
    }

    @Test func aRevertAfterAnUploadWhosePullWasStoppedIsKept() async throws {
        let (server, a, _) = try await team()
        a.profile.tagline = "New tagline"
        try await a.pushThenStop()
        // Back to the old wording, then a full sync: the upload's own echo
        // must not win over the revert.
        a.profile.tagline = "Old tagline"
        try await a.sync()
        #expect(a.profile.tagline == "Old tagline")
        #expect(try await serverProfile(server, like: a.profile).tagline == "Old tagline")
        #expect(a.notices == 0)
    }

    // (d)
    @Test func aNoOpSyncUploadsNothingAndLeavesNothingWaiting() async throws {
        let (server, a, b) = try await team()
        let stamp = await serverStamp(server)
        try await a.sync()
        try await b.sync()
        #expect(await serverStamp(server) == stamp)
        for mac in [a, b] {
            #expect(try await mac.database.syncPendingCount() == 0)
            #expect(mac.notices == 0)
        }
        // Both made the same edit: the later one has nothing to send and
        // nothing was lost, so no notice.
        b.profile.tagline = "Same"
        try await b.sync()
        let edited = await serverStamp(server)
        a.profile.tagline = "Same"
        try await a.sync()
        #expect(await serverStamp(server) == edited)
        #expect(try await a.database.syncPendingCount() == 0)
        #expect(a.profile.tagline == "Same")
        #expect(a.notices == 0)
    }

    // (e)
    @Test func anUpgradeAdoptionKeepsEditsMadeBeforeTheFirstSync() async throws {
        let (server, a, _) = try await team {
            $0.videoRecipes = [VideoRecipe(id: "r", name: "R", version: 2, settings: [:])]
            $0.startersVersion = 2
            $0.recipeDubsVersion = 1
        }
        // An older build kept the pass only in its synced document: the
        // profile on disk does not have it. Edited before the first sync.
        a.profile.recipeDubsVersion = nil
        a.profile.tagline = "Edited after upgrading"
        try await a.save()
        let adoption = try #require(try await a.database.syncProfileAdoption())
        #expect(try adoption.baseline == #require(try await a.database.syncedProfileDocument()))
        try await a.sync()
        #expect(a.profile.recipeDubsVersion == 1)
        #expect(a.profile.tagline == "Edited after upgrading")
        #expect(a.notices == 0)
        // The adopted profile is this Mac's change, uploaded next.
        try await a.sync()
        let shared = try await serverProfile(server, like: a.profile)
        #expect(shared.tagline == "Edited after upgrading")
        #expect(shared.recipeDubsVersion == 1)
        #expect(try await a.database.syncPendingCount() == 0)
    }

    @Test func anUpgradeAdoptionMeetingATeammatesNewerDocumentTakesItAndTellsTheUser() async throws {
        let (server, a, b) = try await team {
            $0.recipeDubsVersion = 1
        }
        b.profile.houseStyle = "B's style"
        try await b.sync()
        a.profile.recipeDubsVersion = nil
        a.profile.tagline = "Edited after upgrading"
        try await a.save()
        try await a.sync()
        #expect(a.profile.houseStyle == "B's style")
        #expect(a.profile.tagline == "Old tagline")
        #expect(a.profile.recipeDubsVersion == 1)
        #expect(a.notices == 1)
        #expect(try await serverProfile(server, like: a.profile).tagline == "Old tagline")
    }

    // (f)
    @Test func attachingNeverStampsThisMacsRecipePassOntoTheTeamsRecipes() async throws {
        let server = StubSyncServer(), scope = SyncScope(teamID: UUID(), profileID: UUID())
        var team = Fixtures.brand(name: "Team")
        team.videoRecipes = [VideoRecipe(id: "team", name: "Team Recipe", version: 1, settings: ["dub": .bool(false)])]
        team.startersVersion = 2
        let owner = try await TeamMac(server: server, scope: scope, profile: team)
        try await owner.sync()
        #expect(try await serverDocument(server)["recipe_dubs_version"] == nil)
        // A profile made on this Mac already had the pass and its own recipes.
        var local = Fixtures.brand(name: "Mine")
        local.videoRecipes = [VideoRecipe(id: "mine", name: "Mine", version: 2, settings: ["dub": .bool(true)])]
        local.startersVersion = 2
        local.recipeDubsVersion = 1
        local.tagline = "Local tagline"
        let joiner = try await TeamMac(server: server, scope: scope, profile: local)
        try await joiner.sync()
        #expect(joiner.profile.recipeDubsVersion == nil)
        #expect(joiner.profile.videoRecipes?.map(\.id) == ["team"])
        #expect(joiner.profile.tagline == team.tagline)
        #expect(joiner.notices == 0)
        try await joiner.sync()
        #expect(try await serverDocument(server)["recipe_dubs_version"] == nil)
        // The pass may now run on the team's recipes, at the team's versions.
        let state = try await joiner.database.recipeDubsState()
        #expect(!state.blocked)
        #expect(state.version == nil)
        #expect(state.teamRecipeVersions == ["team": 1])
    }

    @Test func attachingToATeamWithoutRecipesTakesTheTeamsPresetsToMigrate() async throws {
        let server = StubSyncServer(), scope = SyncScope(teamID: UUID(), profileID: UUID())
        let owner = try await TeamMac(server: server, scope: scope, profile: Fixtures.brand(name: "Team"))
        // A team synced before 1.173: presets, no recipes, no starter set.
        owner.profile.expressPresets = [MiniWizardPreset(name: "Team preset", savedAt: Date(timeIntervalSince1970: 1),
                                                         settings: MiniWizardSettings())]
        try await owner.sync()
        let document = try await serverDocument(server)
        #expect(document["video_recipes"] == nil && document["starters_version"] == nil)
        var local = Fixtures.brand(name: "Mine")
        local.videoRecipes = [VideoRecipe(id: "mine", name: "Mine", version: 1, settings: [:])]
        local.startersVersion = 2
        local.recipeDubsVersion = 1
        let joiner = try await TeamMac(server: server, scope: scope, profile: local)
        try await joiner.sync()
        // Left for `ensureVideoRecipes` to migrate the team's presets.
        #expect(joiner.profile.videoRecipes == nil)
        #expect(joiner.profile.startersVersion == nil)
        #expect(joiner.profile.recipeDubsVersion == nil)
        #expect(joiner.profile.expressPresets?.map(\.name) == ["Team preset"])
    }

    @Test func clearingTheTeamFolderOnAnUnchangedServerIsUploaded() async throws {
        let (server, a, b) = try await team {
            $0.teamDriveFolderID = "folder"
            $0.teamDriveFolderName = "Uploads"
        }
        // Cleared the way Settings clears it (an empty id).
        a.profile.teamDriveFolderID = ""
        a.profile.teamDriveFolderName = nil
        try await a.sync()
        #expect(a.profile.teamDriveFolder == nil)
        #expect(try await a.database.syncPendingCount() == 0)
        #expect(try await serverProfile(server, like: a.profile).teamDriveFolder == nil)
        try await b.sync()
        #expect(b.profile.teamDriveFolder == nil)
        #expect(try await b.database.syncPendingCount() == 0)
    }

    // Review 11 #1: a key this profile lacks is filled from the document
    // only when that cannot mix two Macs' edits.
    @Test func aTeamFolderSetByATeammateMeetingAnEditDuringTheSyncIsTakenWhole() async throws {
        let (server, a, b) = try await team()
        b.profile.teamDriveFolderID = "folder"
        b.profile.teamDriveFolderName = "Uploads"
        try await b.sync()
        try await a.sync(during: { $0.tagline = "Mine" })
        #expect(a.profile.teamDriveFolder?.id == "folder")
        #expect(a.profile.tagline == "Old tagline")
        #expect(a.notices == 1)
        try await a.sync()
        let shared = try await serverProfile(server, like: a.profile)
        #expect(shared.tagline == "Old tagline")
        #expect(shared.teamDriveFolder?.id == "folder")
        #expect(try await a.database.syncPendingCount() == 0)
    }

    @Test func anUpgradeAdoptionMeetingATeammatesNewerEditingDefaultsTakesThemWhole() async throws {
        var first = ProfileEditingDefaults()
        first.dubVoices = ["en": "voice-1"]
        let (server, a, b) = try await team { $0.editing = first }
        #expect(b.profile.editing?.dubVoices == ["en": "voice-1"])
        // An older build kept editing only in its synced document.
        a.profile.editing = nil
        a.profile.tagline = "Edited after upgrading"
        try await a.save()
        var second = first
        second.dubVoices = ["en": "voice-2"]
        b.profile.editing = second
        try await b.sync()
        try await a.sync()
        #expect(a.profile.editing?.dubVoices == ["en": "voice-2"])
        #expect(a.profile.tagline == "Old tagline")
        #expect(a.notices == 1)
        #expect(try await serverProfile(server, like: a.profile).tagline == "Old tagline")
    }

    @Test func aNewerBuildsKeyMeetingAnEditDuringTheSyncIsTakenWhole() async throws {
        let (server, a, _) = try await team()
        try await otherBuildPush(server) { $0["future_key"] = .string("theirs") }
        try await a.sync(during: { $0.tagline = "Mine" })
        #expect(a.profile.tagline == "Old tagline")
        #expect(a.notices == 1)
        try await a.sync()
        let shared = try await serverDocument(server)
        #expect(shared["future_key"] == .string("theirs"))
        #expect(shared["tagline"] == .string("Old tagline"))
        #expect(try await a.database.syncPendingCount() == 0)
    }

    @Test func anEditDuringTheSyncOnAnUnchangedDocumentIsKeptAndUploaded() async throws {
        let (server, a, _) = try await team()
        try await a.sync(during: { $0.tagline = "Mine" })
        #expect(a.profile.tagline == "Mine")
        #expect(a.notices == 0)
        try await a.sync()
        #expect(try await serverProfile(server, like: a.profile).tagline == "Mine")
    }

    // Review 11 #3: the adoption's notice is on disk with the adoption.
    @Test func aReplacedEditIsToldAfterACycleStoppedPastTheAdoption() async throws {
        let (_, a, b) = try await team()
        b.profile.houseStyle = "B's style"
        try await b.sync()
        try await a.sync(during: { $0.tagline = "Mine" }, report: false)
        #expect(a.profile.houseStyle == "B's style")
        #expect(a.notices == 0)
        #expect(try await a.database.profileReplacedNoticePending())
        try await a.sync()
        #expect(a.notices == 1)
        try await a.sync()
        #expect(a.notices == 1)
    }

    // Review 11 #4
    @Test func detachingClearsTheProfileFlags() async throws {
        let (_, a, b) = try await team()
        b.profile.houseStyle = "B's style"
        try await b.sync()
        try await a.sync(during: { $0.tagline = "Mine" }, report: false)
        #expect(try await a.database.profileReplacedNoticePending())
        #expect(try await a.database.profileSyncFlag(Database.memberProfileFlag))
        try Database.detachSync(try a.raw())
        #expect(try await !a.database.profileReplacedNoticePending())
        #expect(try await !a.database.profileSyncFlag(Database.memberProfileFlag))
        #expect(try await !a.database.profileSyncFlag(Database.joinedProfileFlag))
    }

    // Review 11 #5
    @Test func aJoinStoppedOnAnOlderBuildStillTakesTheTeamsDocumentAsItIs() async throws {
        let server = StubSyncServer(), scope = SyncScope(teamID: UUID(), profileID: UUID())
        let owner = try await TeamMac(server: server, scope: scope, profile: Fixtures.brand(name: "Team"))
        owner.profile.expressPresets = [MiniWizardPreset(name: "Team preset", savedAt: Date(timeIntervalSince1970: 1),
                                                         settings: MiniWizardSettings())]
        try await owner.sync()
        var local = Fixtures.brand(name: "Mine")
        local.videoRecipes = [VideoRecipe(id: "mine", name: "Mine", version: 1, settings: [:])]
        local.startersVersion = 2
        local.recipeDubsVersion = 1
        let joiner = try await TeamMac(server: server, scope: scope, profile: local)
        // The join pulled the team's document, then stopped before the
        // adoption, on a build that never wrote the join flag.
        try await joiner.save()
        try await joiner.engineSync()
        try joiner.raw().execute("DELETE FROM sync_profile_flags WHERE name = ?", [.text(Database.joinedProfileFlag)])
        // On this build: the pull is not made again.
        try await joiner.sync()
        #expect(joiner.profile.videoRecipes == nil)
        #expect(joiner.profile.startersVersion == nil)
        #expect(joiner.profile.recipeDubsVersion == nil)
        #expect(joiner.profile.expressPresets?.map(\.name) == ["Team preset"])
        #expect(joiner.notices == 0)
    }

    @Test func aBootstrapReopenedOnAMemberIsNotAJoin() async throws {
        let (_, a, _) = try await team()
        let raw = try a.raw()
        // A member that synced on an older build has no member flag.
        try raw.execute("DELETE FROM sync_profile_flags")
        try Database.seedFootageSync(raw)
        try await a.save()
        try await a.engineSync()
        let adoption = try #require(try await a.database.syncProfileAdoption())
        #expect(!adoption.joining)
    }

    // Review 12 #1: a reopened member bootstrap pulls the profile as usual.
    @Test func aReopenedBootstrapOnAMemberReplacesAWaitingChangeWithTheNotice() async throws {
        let (server, a, b) = try await team()
        b.profile.houseStyle = "B's style"
        try await b.sync()
        try Database.seedFootageSync(try a.raw())
        a.profile.tagline = "A's tagline"
        try await a.sync()
        #expect(a.profile.houseStyle == "B's style")
        #expect(a.profile.tagline == "Old tagline")
        #expect(a.notices == 1)
        #expect(try await !a.database.profileSyncFlag(Database.joinedProfileFlag))
        let shared = try await serverProfile(server, like: a.profile)
        #expect(shared.tagline == "Old tagline")
    }

    @Test func aReopenedBootstrapOnAMemberKeepsItsRecipesFromAnOlderBuildsDocument() async throws {
        let (server, a, _) = try await team {
            $0.videoRecipes = [VideoRecipe(id: "r", name: "R", version: 2, settings: [:])]
            $0.startersVersion = 2
            $0.recipeDubsVersion = 1
        }
        try Database.seedFootageSync(try a.raw())
        try await otherBuildPush(server) {
            for key in ["video_recipes", "starters_version", "recipe_dubs_version"] { $0[key] = nil }
            $0["tagline"] = .string("Older build edit")
        }
        try await a.sync()
        #expect(a.profile.tagline == "Older build edit")
        #expect(a.profile.videoRecipes?.map(\.id) == ["r"])
        #expect(a.profile.startersVersion == 2)
        #expect(a.profile.recipeDubsVersion == 1)
        #expect(a.notices == 0)
    }

    // Review 12 #2: an edit saved during a reopened member bootstrap is an
    // edit, uploaded, not reverted to the synced copy.
    @Test func anEditDuringAReopenedMemberBootstrapIsKeptAndUploaded() async throws {
        let (server, a, _) = try await team()
        try Database.seedFootageSync(try a.raw())
        a.profile.tagline = "Mine"
        try await a.save()
        try await a.sync()
        #expect(a.profile.tagline == "Mine")
        #expect(a.notices == 0)
        #expect(try await serverProfile(server, like: a.profile).tagline == "Mine")
        #expect(try await a.database.syncPendingCount() == 0)
    }

    // Review 12 #3: a cycle that stopped between the pull and the adoption
    // says nothing; the adoption that takes the document tells the user.
    @Test func aReplacedChangeIsToldOnlyAfterTheAdoptionTakesTheDocument() async throws {
        let (_, a, b) = try await team()
        b.profile.houseStyle = "B's style"
        try await b.sync()
        a.profile.tagline = "A's tagline"
        try await a.save()
        try await a.engineSync()
        #expect(try await !a.database.profileReplacedNoticePending())
        #expect(try await !a.database.takeProfileReplacedNotice())
        try await a.sync()
        #expect(a.profile.houseStyle == "B's style")
        #expect(a.profile.tagline == "Old tagline")
        #expect(a.notices == 1)
        try await a.sync()
        #expect(a.notices == 1)
    }

    // Review 11 #8
    @Test func anOlderBuildsDocumentKeepsThisMacsRecipesWithTheirDubPass() async throws {
        let (server, a, _) = try await team {
            $0.videoRecipes = [VideoRecipe(id: "r", name: "R", version: 2, settings: ["dub": .bool(false)])]
            $0.startersVersion = 2
            $0.recipeDubsVersion = 1
        }
        // A build from before recipes uploads a profile edit without them.
        try await otherBuildPush(server) {
            for key in ["video_recipes", "starters_version", "recipe_dubs_version"] { $0[key] = nil }
            $0["tagline"] = .string("Older build edit")
        }
        try await a.sync()
        #expect(a.profile.tagline == "Older build edit")
        #expect(a.profile.videoRecipes?.map(\.id) == ["r"])
        #expect(a.profile.startersVersion == 2)
        #expect(a.profile.recipeDubsVersion == 1)
        #expect(a.notices == 0)
    }
}
