import Foundation
import Testing
@testable import Clip_Builder

/// Items 21, 25, 26, 27, 28 and 29 of docs/Improvement-List-Plan.md.
@Suite struct TidyUpTests {
    // MARK: 21

    @Test func aFightRecipeStartsInExpress() {
        #expect(NanoVideoFilter.takes(VideoRecipe(id: "a", name: "Talk", kind: "Interview", kinds: ["Interview"], settings: [:])))
        #expect(!NanoVideoFilter.takes(VideoRecipe(id: "b", name: "Fight", kind: "Fight", kinds: ["Fight"], settings: [:])))
    }

    // MARK: 25

    @Test func oldLinksIntoSettingsStillOpenTheirPlace() {
        #expect(SettingsTab.resolve("instagram").tab == .accounts && SettingsTab.resolve("instagram").page == .instagram)
        #expect(SettingsTab.resolve("googleDrive").tab == .accounts)
        #expect(SettingsTab.resolve("ai").tab == .ai && SettingsTab.resolve("ai").page == nil)
        #expect(SettingsTab.resolve("something old").tab == .profile)
        #expect(Set(SettingsTab.allCases.map(\.title)).count == SettingsTab.allCases.count)
    }

    // MARK: 26

    @Test @MainActor func lookAndFilesRemembersTheLastTab() {
        #expect(ResourceGroup.containing(.captions) == .look && ResourceGroup.containing(.music) == .files)
        #expect(ResourceGroup.containing(.recipes) == nil)
        #expect(ResourceGroup.files.member(selected: .scenes, last: SidebarSection.music.rawValue) == .music)
        #expect(ResourceGroup.files.member(selected: .images, last: SidebarSection.music.rawValue) == .images)
        #expect(ResourceGroup.look.member(selected: .scenes, last: SidebarSection.music.rawValue) == .text)
    }

    @Test func peopleWithoutFootageComeLastAndDoublesAreFound() {
        func person(_ id: Int64, _ name: String, key: String) -> PersonRecord { PersonRecord(id: id, key: key, name: name, descriptor: "") }
        let people = [person(1, "Carlos Prates", key: "a"), person(2, "Alice", key: "b"), person(3, "carlos  prátes", key: "c"),
                      person(4, "", key: "opponent"), person(5, "", key: "opponent")]
        let split = PeopleList.split(people) { $0.id == 2 ? 4 : 0 }
        #expect(split.seen.map(\.id) == [2] && split.unseen.map(\.id) == [1, 3, 4, 5])
        let doubles = PeopleList.doubles(people)
        #expect(Set(doubles.keys) == [1, 3] && doubles[1]?.map(\.id) == [1, 3])
    }

    @Test func aPersonsReelsAreCounted() {
        var posted = Fixtures.generatedVideo(id: 1)
        posted.planClipsJSON = #"[{"scene_id": 7, "start": 0}, {"scene_id": null}]"#
        posted.instagramMediaID = "x"
        var made = posted
        made.id = 2
        made.instagramMediaID = nil
        var other = made
        other.planClipsJSON = #"[{"scene_id": 9}]"#
        let count = PeopleList.reels([posted, made, other, Fixtures.generatedVideo(id: 4)], sceneIDs: [7, 8])
        #expect(count.made == 2 && count.posted == 1)
        #expect(PeopleList.reelsLine(count) == "2 reels made, 1 posted")
        #expect(PeopleList.reelsLine((0, 0)) == "No reels yet")
    }

    @Test func recipesSayWhatTheySetWithoutPointingToANextStep() {
        let rows = NanoRecipeSummary.rows([:])
        let page = NanoRecipeSummary.column(rows, languages: [], ending: nil, languagesNote: nil)
        #expect(page.rows.allSatisfy { $0.note == nil } && page.off?.contains("captions") == true)
    }

    // MARK: 27

    @Test func clearingNeverTouchesWhatWasPaidFor() async throws {
        let folder = try TempDirectory(), cache = folder.url
        func write(_ path: String, bytes: Int = 10) throws {
            let url = cache.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: bytes).write(to: url)
        }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: cache.appendingPathComponent(path).path) }
        for path in ["render-segments/a.mp4", "thumbs/a.jpg", "source-evidence/a.wav", "source-evidence/a.json", "looks/x/a.mp4",
                     "fighter-poses/a.json", "transcripts/a.json"] { try write(path) }
        try write("dubs/a.caf", bytes: 30)
        try write("lip-sync/a.mp4", bytes: 40)

        let use = await StorageUse.measured(in: cache)
        #expect(use.clearable == 50 && use.paid == 70 && use.bytes[.sound] == 10)

        // Just written, so perhaps in use.
        await StorageUse.clear(Set(StorageUse.Item.allCases), in: cache)
        #expect(exists("render-segments/a.mp4"))
        await StorageUse.clear([.sound], in: cache, before: Date(timeIntervalSinceNow: 60))
        #expect(!exists("source-evidence/a.wav") && exists("source-evidence/a.json") && exists("thumbs/a.jpg"))
        await StorageUse.clear(Set(StorageUse.Item.allCases), in: cache, before: Date(timeIntervalSinceNow: 60))
        #expect(await StorageUse.measured(in: cache).clearable == 0)
        #expect(exists("dubs/a.caf") && exists("lip-sync/a.mp4") && exists("transcripts/a.json"))
        #expect(Set(StorageUse.Item.allCases.map(\.folder)).isDisjoint(with: StorageUse.paidFolders))
    }

    @Test func onlyWhatCanBeMadeAgainIsLeftOutOfBackups() async throws {
        let folder = try TempDirectory()
        for name in ["thumbs", "dubs"] {
            try FileManager.default.createDirectory(at: folder.url.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        await StorageUse.leaveOutOfBackups(in: folder.url)
        func left(_ name: String) throws -> Bool? {
            try URL(fileURLWithPath: folder.url.path + "/" + name).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        }
        #expect(try left("thumbs") == true)
        #expect(try left("dubs") != true)
    }

    @Test func theClockIsNotANewStage() {
        #expect(!AnalysisCheckpoint.isNewStage("tagging · 0:10", after: "tagging · 0:05"))
        #expect(AnalysisCheckpoint.isNewStage("people", after: "tagging · 0:05"))
        #expect(AnalysisCheckpoint.isNewStage("tagging", after: nil))
    }

    @Test func driveIsAskedAgainOnlyWhenThatIsSafe() {
        func wait(_ status: Int, _ body: String = "", reads: Bool = true, after: String? = nil, tries: Int = 0) -> Duration? {
            DriveRetry.wait(status: status, body: Data(body.utf8), reads: reads, after: after, tries: tries, jitter: 0)
        }
        #expect(wait(429) == .seconds(1) && wait(429, tries: 2) == .seconds(4) && wait(429, tries: DriveRetry.most) == nil)
        #expect(wait(429, reads: false, after: "7") == .seconds(7) && wait(429, after: "600") == nil)
        #expect(wait(503) != nil && wait(503, reads: false) == nil)
        #expect(wait(403, #"{"reason": "userRateLimitExceeded"}"#) != nil && wait(403, #"{"reason": "rateLimitExceeded"}"#) != nil)
        #expect(wait(403, #"{"reason": "storageQuotaExceeded"}"#) == nil && wait(404) == nil)
    }

    @Test func driveDatesWithFractionsAreRead() {
        #expect(AssetSyncEntry.date("2026-12-31T10:00:00.000Z") != nil && AssetSyncEntry.date("2026-12-31T10:00:00Z") != nil)
        #expect(AssetSyncEntry.date(nil) == nil)
    }

    @Test func libraryLookupsHaveTheirIndexes() async throws {
        let temp = try await TempDatabase()
        let raw = try SQLiteConnection(path: temp.path.path)
        let names = Set(try raw.query("SELECT name FROM sqlite_master WHERE type = 'index'").compactMap { $0["name"]?.stringValue })
        for (name, _) in Database.lateIndexes { #expect(names.contains(name), "\(name)") }
    }

    // MARK: 28

    @Test func setupIsDoneWhenItsThreeThingsAre() {
        let fresh = FirstRunSetup.make(signedInTools: 0, profileName: "Default", brandName: "", logoPath: "", accentColor: "", videos: 0)
        #expect(fresh.done.isEmpty)
        #expect(FirstRunSetup.make(signedInTools: 1, profileName: "Default", brandName: "", logoPath: "", accentColor: "", videos: 2).done
                == [.aiTools, .footage])
        #expect(ProviderCLIInstaller.canInstall("claude"))
    }

    // MARK: 29

    @Test func testsHaveSettingsOfTheirOwnAndNoDeveloperFileShips() {
        #expect(Bundle.main.bundleIdentifier?.hasSuffix(".tests") == true)
        #expect(Bundle.main.url(forResource: "default", withExtension: "profraw") == nil)
    }
}
