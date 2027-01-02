import AppKit
import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing
@testable import Clip_Builder

/// What the reviews of docs/Improvement-List-Plan.md found.
@Suite struct ReviewFixesTests {
    private func libraryFolder() throws -> (TempDirectory, URL) {
        let directory = try TempDirectory(prefix: "ReviewFixes")
        let folder = directory.url.appendingPathComponent("data/profiles_db", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (directory, folder)
    }

    // MARK: Library copies

    @Test func theCopyGoneBackToIsNeverTidiedAway() async throws {
        let (directory, folder) = try libraryFolder()
        defer { _ = directory }
        let library = folder.appendingPathComponent("Alice.db")
        try SQLiteConnection(path: library.path).execute("CREATE TABLE t (n INTEGER)")
        let now = Date()
        for day in (1...7).reversed() {
            try await LibraryCopies.make(library: library, profile: nil, settings: nil, now: now.addingTimeInterval(Double(-day) * 86400))
        }
        let place = try #require(LibraryCopies.folder(for: library))
        let oldest = try #require(LibraryCopies.all(in: place).last)
        try await LibraryCopies.make(library: library, profile: nil, settings: nil, reason: "before going back", keeping: oldest.url, now: now)
        #expect(FileManager.default.fileExists(atPath: oldest.url.path))
        try await LibraryCopies.make(library: library, profile: nil, settings: nil, now: now.addingTimeInterval(5))
        #expect(!FileManager.default.fileExists(atPath: oldest.url.path))
    }

    @Test func aClosedLibraryLeavesItsFilesAlone() async throws {
        let temp = try await TempDatabase()
        await temp.database.close()
        await #expect(throws: (any Error).self) { try await temp.database.fetchIGAccounts() }
        #expect(try SQLiteConnection(path: temp.path.path).query("PRAGMA quick_check(1)").first?.values.first?.stringValue == "ok")
        // Twice is harmless: the connection is let go of later.
        await temp.database.close()
    }

    @Test func aLineVoicedAgainSinceGoesBackWithTheSoundItHas() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        func take(_ text: String) -> DubTake {
            DubTake(id: "k", source: DubTakeSource(videoID: id, transcriptionKey: "t", rowStart: 0, rowEnd: 4, language: "en", text: text),
                    speakerKey: "host", text: text, voice: "elevenlabs:v", model: "m", settingsHash: "s", audioFile: "k.caf", alignment: nil, edited: false)
        }
        try await temp.database.upsertDubTake(take("old words"))
        let earlier = temp.directory.url.appendingPathComponent("earlier.db")
        try SQLiteConnection(path: temp.path.path).execute("VACUUM INTO '\(earlier.path)'")
        // k.caf says these from now on.
        try await temp.database.upsertDubTake(take("new words"))
        let back = try await Task.detached { try Database(path: earlier) }.value
        try await back.takeInPaidVoices(from: temp.path)
        #expect(try await back.fetchDubTakes(videoID: id).map(\.text) == ["new words"])
    }

    @Test func aVoiceDeletedAndBoughtAgainDoesNotStopTheOthers() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.seedVideo()
        func take(_ key: String, _ text: String) -> DubTake {
            DubTake(id: key, source: DubTakeSource(videoID: id, transcriptionKey: "t", rowStart: key == "k" ? 0 : 5, rowEnd: 9, language: "en", text: text),
                    speakerKey: "host", text: text, voice: "elevenlabs:v", model: "m", settingsHash: "s", audioFile: key + ".caf", alignment: nil, edited: false)
        }
        try await temp.database.upsertDubTake(take("k", "old"))
        let earlier = temp.directory.url.appendingPathComponent("earlier.db")
        let raw = try SQLiteConnection(path: temp.path.path)
        try raw.execute("VACUUM INTO '\(earlier.path)'")
        // The same voice again, under another sync id, and one more.
        try raw.execute("DELETE FROM dub_takes")
        try await temp.database.upsertDubTake(take("k", "new"))
        try await temp.database.upsertDubTake(take("other", "bought"))
        let back = try await Task.detached { try Database(path: earlier) }.value
        try await back.takeInPaidVoices(from: temp.path)
        #expect(try await Set(back.fetchDubTakes(videoID: id).map(\.text)) == ["new", "bought"])
        // The other way round, the older row leaves the newer one alone.
        let older = temp.directory.url.appendingPathComponent("older.db")
        try raw.execute("VACUUM INTO '\(older.path)'")
        try SQLiteConnection(path: older.path).execute("UPDATE dub_takes SET text = 'stale', updated_at = '2020-01-01T00:00:00.000Z' WHERE id = 'k'")
        try await back.takeInPaidVoices(from: older)
        #expect(try await Set(back.fetchDubTakes(videoID: id).map(\.text)) == ["new", "bought"])
    }

    @Test @MainActor func aProfileIsAttachedAndLetGoOfInOrder() async throws {
        let fixture = try AssetSyncFixture { _, _ in (Data(), 404, [:]) }
        let name = fixture.profile.profileName, transfers = fixture.transfers
        async let first: Void = fixture.attach()
        async let second: Void = transfers.detach(profile: name)
        _ = await (first, second)
        #expect(await fixture.database.isClosed == (transfers.mediaStore(profile: name) == nil))
    }

    @Test @MainActor func aLibraryIsClosedBeforeItsFilesAreReplaced() async throws {
        let temp = try await TempDatabase()
        let mine = Fixtures.brand(name: "Replaced"), other = Fixtures.brand(name: "Other")
        let store = AppStore(settings: AppSettings(), profiles: [mine, other], active: mine,
                             ai: AIService(config: AppSettings().ai), database: temp.database)
        let generation = store.profileGeneration
        store.closingLibrary = "Replaced"
        var changed = false
        #expect(try await store.reopenLibrary(of: "Replaced") { changed = store.database == nil })
        #expect(changed && store.profileGeneration > generation)
        #expect(await temp.database.isClosed)
        // Another profile opens; this one not before the work is done.
        store.switchProfile(named: "Other")
        store.switchProfile(named: "Replaced")
        #expect(store.activeProfile.profileName == "Other")
        #expect(try await !store.reopenLibrary(of: "Replaced") { changed = false })
        #expect(changed)
        store.closingLibrary = nil
        store.switchProfile(named: "Replaced")
        #expect(store.activeProfile.profileName == "Replaced")
    }

    @Test @MainActor func aReplacedLibraryIsKeptWithItsPaidVoices() async throws {
        let name = "Replacing " + UUID().uuidString
        let url = SettingsStore.databaseURL(profileName: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try await Task.detached { try Database(path: url) }.value
        let copies = try #require(LibraryCopies.folder(for: url))
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
            try? FileManager.default.removeItem(at: copies)
        }
        let store = AppStore(settings: AppSettings(), profiles: [BrandProfile(name: name)], active: BrandProfile(name: name),
                             ai: AIService(config: AppSettings().ai), database: database)
        let video = try await database.registerVideo(hash: "h", filename: "a.mp4", path: "/a.mp4", duration: 9, width: 1, height: 1, wide: true)
        // The stable app's library: the same video, without the voice bought here.
        let stable = try TempDirectory(prefix: "Stable"), other = stable.url.appendingPathComponent("stable.db")
        try SQLiteConnection(path: url.path).execute("VACUUM INTO '\(other.path)'")
        try await database.upsertDubTake(DubTake(
            id: "k", source: DubTakeSource(videoID: video, transcriptionKey: "t", rowStart: 0, rowEnd: 9, language: "en", text: "bought"),
            speakerKey: "host", text: "bought", voice: "elevenlabs:v", model: "m", settingsHash: "s", audioFile: "k.caf", alignment: nil, edited: false))

        let before = try await store.keepLibraryAsItIs(url, profile: ProfileStore.profileURL(name: name), reason: "before replacing")
        #expect(!before.isDamaged)
        // Not through the store: another suite can move the data folder meanwhile.
        #expect(LibraryCopies.all(in: copies).map(\.reason) == ["before replacing"])
        store.database = try await Task.detached { try Database(path: other) }.value
        await store.takeInPaidVoices(from: before.database)
        #expect(try await store.database?.fetchDubTakes(videoID: video).map(\.text) == ["bought"])
        await database.close()
    }

    private func line(_ text: String, video: Int64) -> DubTake {
        DubTake(id: "k", source: DubTakeSource(videoID: video, transcriptionKey: "t", rowStart: 0, rowEnd: 9, language: "en", text: text),
                speakerKey: "host", text: text, voice: "elevenlabs:v", model: "m", settingsHash: "s", audioFile: "k.caf", alignment: nil, edited: false)
    }

    /// Each library numbers its own videos.
    @Test func paidVoicesFollowTheVideoNotItsNumber() async throws {
        let beta = try await TempDatabase(), stable = try await TempDatabase()
        func add(_ hash: String, to database: Database) async throws -> Int64 {
            try await database.registerVideo(hash: hash, filename: hash, path: "/" + hash, duration: 9, width: 1, height: 1, wide: true)
        }
        _ = try await add("extra", to: beta.database)
        let there = try await add("same", to: beta.database), here = try await add("same", to: stable.database)
        #expect(there != here)
        try await beta.database.upsertDubTake(line("bought", video: there))
        try await stable.database.takeInPaidVoices(from: beta.path)
        #expect(try await stable.database.fetchDubTakes(videoID: here).map(\.text) == ["bought"])
    }

    /// Both libraries name a line's sound alike: the row that stays must not
    /// speak with the other's. nil: the sound was not on this Mac.
    @Test(arguments: [(true, true), (true, false), (false, true), (false, false)])
    func aReplacedLibraryNeverPairsALineWithTheOtherSound(betaIsNewer: Bool, betaHasSound: Bool) async throws {
        let (directory, folder) = try libraryFolder()
        defer { _ = directory }
        let betaURL = folder.appendingPathComponent("A.beta.db"), stableURL = folder.appendingPathComponent("A.db")
        func library(_ url: URL, _ text: String, _ updated: String, sound: Bool) async throws -> (Database, Int64) {
            let database = try await Task.detached { try Database(path: url) }.value
            let video = try await database.registerVideo(hash: "h", filename: "a", path: "/a", duration: 9, width: 1, height: 1, wide: true)
            try await database.upsertDubTake(line(text, video: video))
            try SQLiteConnection(path: url.path).execute("UPDATE dub_takes SET updated_at = '\(updated)'")
            let sounds = await database.dubTakesDirectory
            try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
            if sound { try Data(text.utf8).write(to: sounds.appendingPathComponent("k.caf")) }
            return (database, video)
        }
        let (stable, _) = try await library(stableURL, "stable", "2026-06-01T00:00:00.000Z", sound: true)
        let (beta, video) = try await library(betaURL, "beta", betaIsNewer ? "2026-07-01T00:00:00.000Z" : "2026-05-01T00:00:00.000Z", sound: betaHasSound)
        try await beta.keepVoicesReplaced(by: stableURL)
        let made = try await LibraryCopies.make(library: betaURL, profile: nil, settings: nil, reason: "before replacing")
        let before = try #require(made).url.appendingPathComponent(LibraryCopies.libraryName)
        await beta.close()
        try ChannelImport.replaceLibrary(betaURL, with: stableURL, before: before)
        let replaced = try await Task.detached { try Database(path: betaURL) }.value
        try await replaced.takeInPaidVoices(from: before)

        let sounds = await replaced.dubTakesDirectory
        func said(_ file: String) -> String? { (try? Data(contentsOf: sounds.appendingPathComponent(file))).map { String(decoding: $0, as: UTF8.self) } }
        #expect(try await replaced.fetchDubTakes(videoID: video).map(\.text) == [betaIsNewer ? "beta" : "stable"])
        #expect(said("k.caf") == (betaIsNewer ? (betaHasSound ? "beta" : nil) : "stable"))
        // The paid voice that gave way is still there.
        let versions = try await replaced.fetchDubTakeVersions(videoID: video)
        #expect(versions.map(\.text) == (!betaIsNewer && betaHasSound ? ["beta"] : []))
        #expect(versions.allSatisfy { said($0.audioFile) == $0.text })
        await stable.close()
        await replaced.close()
    }

    @Test func aDamagedSourceLeavesTheLibraryAsItWas() throws {
        let (directory, folder) = try libraryFolder()
        defer { _ = directory }
        let source = folder.appendingPathComponent("A.db"), target = folder.appendingPathComponent("A.beta.db")
        try Data(repeating: 7, count: 8192).write(to: source)
        try SQLiteConnection(path: target.path).execute("CREATE TABLE mine (n INTEGER)")
        #expect(throws: (any Error).self) { try ChannelImport.copyLibrary(from: source, to: target) }
        #expect(try SQLiteConnection(path: target.path).columnNames(of: "mine") == ["n"])
        #expect(!FileManager.default.fileExists(atPath: target.appendingPathExtension("incoming").path))
    }

    @Test func aLibraryOfANewerAppReplacesNothing() async throws {
        let (directory, folder) = try libraryFolder()
        defer { _ = directory }
        let source = folder.appendingPathComponent("A.db")
        await #expect(throws: (any Error).self) { try await LibraryCopies.verify(library: source) }
        #expect(!FileManager.default.fileExists(atPath: source.path))
        try SQLiteConnection(path: source.path).execute("CREATE TABLE t (n INTEGER)")
        try SQLiteConnection(path: source.path).execute("PRAGMA user_version = \(Database.schemaVersion)")
        try await LibraryCopies.verify(library: source)
        try SQLiteConnection(path: source.path).execute("PRAGMA user_version = \(Database.schemaVersion + 1)")
        await #expect(throws: Database.NewerLibrary.self) { try await LibraryCopies.verify(library: source) }
    }

    /// It stops after the library was replaced: nowhere to move a sound to.
    @Test func aReplacementThatStopsChangesNothing() async throws {
        let (directory, folder) = try libraryFolder()
        defer { _ = directory }
        let betaURL = folder.appendingPathComponent("A.beta.db"), stableURL = folder.appendingPathComponent("A.db")
        func library(_ url: URL, _ text: String, sound: String) async throws {
            let database = try await Task.detached { try Database(path: url) }.value
            let video = try await database.registerVideo(hash: "h", filename: "a", path: "/a", duration: 9, width: 1, height: 1, wide: true)
            try await database.upsertDubTake(line(text, video: video))
            await database.close()
            let own = LibraryFiles.folder(database: url), sounds = own.appendingPathComponent("dub-takes")
            try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: sounds.appendingPathComponent(sound))
            try Data(text.utf8).write(to: own.appendingPathComponent("dub_words.json"))
            try FileManager.default.createDirectory(at: own.appendingPathComponent("models"), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: own.appendingPathComponent("models/\(text).json"))
            try Data(text.utf8).write(to: own.appendingPathComponent("models/both.json"))
        }
        try await library(betaURL, "beta", sound: "k.caf")
        try await library(stableURL, "stable", sound: "k.caf")
        let own = LibraryFiles.folder(database: betaURL)
        try Data("more".utf8).write(to: LibraryFiles.folder(database: stableURL).appendingPathComponent("dub-takes/other.caf"))
        let kept = folder.appendingPathComponent("kept", isDirectory: true)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try Data("in the way".utf8).write(to: kept.appendingPathComponent("dub-takes"))
        #expect(throws: (any Error).self) {
            try ChannelImport.replaceLibrary(betaURL, with: stableURL, before: kept.appendingPathComponent("library.db"))
        }
        #expect(try ChannelImport.Voice.all(in: betaURL)["k"]?.text == "beta")
        #expect(try Data(contentsOf: own.appendingPathComponent("dub-takes/k.caf")) == Data("beta".utf8))
        #expect(try Data(contentsOf: own.appendingPathComponent("dub_words.json")) == Data("beta".utf8))
        #expect(!FileManager.default.fileExists(atPath: own.appendingPathComponent("dub-takes/other.caf").path))
        #expect(try Data(contentsOf: own.appendingPathComponent("models/both.json")) == Data("beta".utf8))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: own.appendingPathComponent("models").path)) == ["beta.json", "both.json"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".replaced") }.isEmpty)
    }

    /// The stable app has a sound no row of it names; the beta's line has that file name.
    @Test func aLeftoverSoundIsNotGivenToALine() async throws {
        let (directory, folder) = try libraryFolder()
        defer { _ = directory }
        let betaURL = folder.appendingPathComponent("A.beta.db"), stableURL = folder.appendingPathComponent("A.db")
        func library(_ url: URL) async throws -> (Database, Int64) {
            let database = try await Task.detached { try Database(path: url) }.value
            return (database, try await database.registerVideo(hash: "h", filename: "a", path: "/a", duration: 9, width: 1, height: 1, wide: true))
        }
        let (stable, _) = try await library(stableURL), (beta, video) = try await library(betaURL)
        try await beta.upsertDubTake(line("beta", video: video))
        let leftover = LibraryFiles.folder(database: stableURL).appendingPathComponent("dub-takes/k.caf")
        try FileManager.default.createDirectory(at: leftover.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("other".utf8).write(to: leftover)
        let before = try #require(try await LibraryCopies.make(library: betaURL, profile: nil, settings: nil)).url
            .appendingPathComponent(LibraryCopies.libraryName)
        await beta.close()
        try ChannelImport.replaceLibrary(betaURL, with: stableURL, before: before)
        #expect(!FileManager.default.fileExists(atPath: LibraryFiles.folder(database: betaURL).appendingPathComponent("dub-takes/k.caf").path))
        await stable.close()
    }

    /// The library before could not be read, so no voice was kept as a version.
    @Test(arguments: [true, false])
    func aSoundNobodyCanNameIsMovedAsideNotDeleted(stableHasSound: Bool) async throws {
        let (directory, folder) = try libraryFolder()
        defer { _ = directory }
        let betaURL = folder.appendingPathComponent("A.beta.db"), stableURL = folder.appendingPathComponent("A.db")
        let stable = try await Task.detached { try Database(path: stableURL) }.value
        let video = try await stable.registerVideo(hash: "h", filename: "a", path: "/a", duration: 9, width: 1, height: 1, wide: true)
        try await stable.upsertDubTake(line("stable", video: video))
        func put(_ text: String, in library: URL) throws {
            let sounds = LibraryFiles.folder(database: library).appendingPathComponent("dub-takes")
            try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: sounds.appendingPathComponent("k.caf"))
        }
        if stableHasSound { try put("stable", in: stableURL) }
        try put("beta", in: betaURL)
        try Data(repeating: 7, count: 8192).write(to: betaURL)
        let kept = folder.appendingPathComponent("damaged", isDirectory: true), before = kept.appendingPathComponent("A.beta.db")
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: betaURL, to: before)

        try ChannelImport.replaceLibrary(betaURL, with: stableURL, before: before)
        let sound = LibraryFiles.folder(database: betaURL).appendingPathComponent("dub-takes/k.caf")
        #expect((try? Data(contentsOf: sound)) == (stableHasSound ? Data("stable".utf8) : nil))
        #expect(try Data(contentsOf: kept.appendingPathComponent("dub-takes/k.caf")) == Data("beta".utf8))
        await stable.close()
    }

    @Test @MainActor func onlyADamagedLibraryIsKeptAsLooseFiles() async throws {
        let (directory, folder) = try libraryFolder()
        let library = folder.appendingPathComponent("Alice.db"), profile = directory.url.appendingPathComponent("Alice.json")
        try Data("{}".utf8).write(to: profile)
        try KeptFile.write(["one"], to: LibraryFiles.folder(database: library).appendingPathComponent("dub_words.json"))
        let store = AppStore(settings: AppSettings(), profiles: [BrandProfile(name: "Other")], active: BrandProfile(name: "Other"),
                             ai: AIService(config: AppSettings().ai))
        // Missing is not damaged: nothing may be replaced without a copy.
        await #expect(throws: (any Error).self) { try await store.keepLibraryAsItIs(library, profile: profile, reason: "before replacing") }
        let place = try #require(LibraryCopies.folder(for: library))
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? []).filter { $0.hasPrefix("damaged") }.isEmpty)

        try Data(repeating: 7, count: 8192).write(to: library)
        let kept = try await store.keepLibraryAsItIs(library, profile: profile, reason: "before replacing")
        #expect(kept.isDamaged && LibraryCopies.all(in: place).isEmpty)
        // The library asked for, whichever profile is open, with everything of it.
        #expect(try Data(contentsOf: kept.database) == Data(contentsOf: library))
        let around = kept.database.deletingLastPathComponent()
        #expect(FileManager.default.fileExists(atPath: around.appendingPathComponent(LibraryCopies.profileName).path))
        #expect(FileManager.default.fileExists(atPath: around.appendingPathComponent("files/dub_words.json").path))
        #expect(kept.place(listed: "listed").contains(around.path))
    }

    @Test func aBusyOrFullDiskIsNotDamage() {
        #expect(LibraryCopies.isDamage(SQLiteError.step("database disk image is malformed (extended code 267)", sql: "")))
        #expect(LibraryCopies.isDamage(SQLiteError.prepare("file is not a database (extended code 26)", sql: "")))
        #expect(!LibraryCopies.isDamage(SQLiteError.step("database is locked (extended code 5)", sql: "")))
        #expect(!LibraryCopies.isDamage(SQLiteError.step("database or disk is full (extended code 13)", sql: "")))
        #expect(!LibraryCopies.isDamage(ScriptError.invalid("There is not enough free space on this Mac for a library copy.")))
    }

    // MARK: Text style editor

    /// Wider than the pane, its edges are cut off on both sides.
    @Test @MainActor func theTextStyleEditorFitsANarrowPane() {
        let states = ["Text", "Highlight", "Emphasis", "Emphasis 2", "Page"].map {
            TextLookSurface.State(id: $0, decor: .constant(nil), fontFamily: .constant(nil))
        }
        let store = AppStore(settings: AppSettings(), profiles: [BrandProfile(name: "Look")], active: BrandProfile(name: "Look"),
                             ai: AIService(config: AppSettings().ai))
        let editor = TextLookInspector(surface: TextLookSurface(states: states, selection: .constant("Text"), sample: .captions)) { EmptyView() }
            .environment(store)
        // The narrowest pane, 280 points, less its padding.
        let width = NSHostingController(rootView: editor).sizeThatFits(in: CGSize(width: 256, height: 4000)).width
        #expect(width <= 256)
    }

    @Test @MainActor func aLibraryBeingReplacedCountsAsWork() {
        let store = AppStore(settings: AppSettings(), profiles: [BrandProfile(name: "Busy")], active: BrandProfile(name: "Busy"),
                             ai: AIService(config: AppSettings().ai))
        #expect(!store.isLibraryBusy && store.workLostByQuitting.isEmpty)
        store.closingLibrary = "Busy"
        #expect(store.isLibraryBusy && !store.workLostByQuitting.isEmpty && !store.runningWork.isEmpty)
        // Its own step must not stop it.
        #expect(store.workUsingLibrary.isEmpty)
        // Nothing syncs, joins or leaves in this library meanwhile.
        store.teamSync.configure(store: store)
        #expect(store.teamSync.replacingProfile && !store.teamSync.usesLibrary)
        store.closingLibrary = "Another"
        #expect(!store.teamSync.replacingProfile)
        store.closingLibrary = nil
        store.teamSync.syncing = true
        #expect(store.runningWork.isEmpty && !store.workUsingLibrary.isEmpty)
    }

    @Test @MainActor func aStoppedJobCountsUntilItHasEnded() async throws {
        let store = AppStore(settings: AppSettings(), profiles: [BrandProfile(name: "Stopping")], active: BrandProfile(name: "Stopping"),
                             ai: AIService(config: AppSettings().ai))
        let (ended, end) = AsyncStream<Void>.makeStream()
        let id = try #require(store.jobs.start(.dubVoices, title: "Voices", project: nil, profileGeneration: store.profileGeneration) { _ in
            // A paid voice is saved although Stop was pressed.
            await Task.detached { for await _ in ended {} }.value
            return nil
        })
        try await Task.sleep(for: .milliseconds(50))
        store.jobs.cancel(id)
        #expect(store.jobs.running.isEmpty)
        #expect(!store.workUsingLibrary.isEmpty && !store.workLostByQuitting.isEmpty)
        end.finish()
        while store.jobs.hasLiveTasks { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.workUsingLibrary.isEmpty && store.workLostByQuitting.isEmpty)
    }

    @Test @MainActor func recordingsStopArrivingOnceTheLibraryIsLetGoOf() async throws {
        let fixture = try AssetSyncFixture { _, _ in
            Thread.sleep(forTimeInterval: 0.3)
            return (Data("sound".utf8), 200, [:])
        }
        await fixture.attach()
        let drawing = DatabaseTechniqueTests.item(0, time: 12).drawing
        let plan = TelestrationVoice.plan(drawing, spoken: [.init(file: "said.caf", duration: 2)], projectID: 1, videoID: 1, language: "en")
        var first = try #require(plan.takes.first)
        first.driveFileID = "one"
        var second = first
        second.file = "more.caf"
        second.driveFileID = "two"
        let takes = [first, second], database = fixture.database, folder = database.voiceTakesDirectory
        let fetching = Task { await VoiceTakeDrive.shared.fetchMissing(takes, database: database) }
        try await Task.sleep(for: .milliseconds(150))
        await fixture.transfers.detach(profile: fixture.profile.profileName)
        // Deleted now: nothing may make the folder again.
        try? FileManager.default.removeItem(at: folder)
        #expect(await fetching.value == 0)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        // Opened again at the same place: work of the closed one still gets nothing.
        let again = try Database(path: await database.path)
        await fixture.transfers.attach(profile: fixture.profile, database: again, client: fixture.client)
        #expect(await VoiceTakeDrive.shared.fetchMissing(takes, database: database) == 0)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        // And lip sync never takes that for "nobody made it", which would pay for it.
        await #expect(throws: CancellationError.self) {
            _ = try await LipSyncTakeDrive.shared.fetch(["k"], into: folder, database: database) { _ in }
        }
        // Voices alike, and from the first step on, before it is closed.
        let waiting = try await TempDatabase()
        #expect(try await !DubTakeDrive.shared.isShared(database: waiting.database))
        waiting.database.markLetGo()
        await #expect(throws: CancellationError.self) { _ = try await DubTakeDrive.shared.isShared(database: waiting.database) }
        await #expect(throws: CancellationError.self) {
            try await DubTakeDrive.shared.download(id: "x", to: folder, database: waiting.database)
        }
    }

    /// Closed while Drive is being asked, not before: the answer is no "nobody
    /// made it" and no "it cannot be reached", which both lead to paying.
    @Test @MainActor func whatIsBeingAskedOfDriveEndsWithTheLibrary() async throws {
        let (asked, ask) = AsyncStream<Void>.makeStream()
        // Drive answers once the library is being let go of, however busy the Mac is.
        let library = Mutex<Database?>(nil)
        let fixture = try AssetSyncFixture { _, _ in
            ask.yield()
            let end = Date() + 30
            while Date() < end, library.withLock({ $0?.isLetGo != true }) { Thread.sleep(forTimeInterval: 0.01) }
            return (Data(#"{"files":[]}"#.utf8), 200, [:])
        }
        library.withLock { $0 = fixture.database }
        let database = fixture.database, path = await database.path
        let folder = path.deletingLastPathComponent().appendingPathComponent("gone")
        await fixture.attach()
        await LipSyncTakeDrive.shared.register(database: database, client: fixture.client, teamFolderID: "team", transfers: fixture.transfers)
        let clips = Task { try await LipSyncTakeDrive.shared.fetch(["k"], into: folder, database: database) { _ in } }
        let voice = Task { try await DubTakeDrive.shared.download(id: "x", to: folder.appendingPathComponent("x.caf"), database: database) }
        for await _ in asked { break }
        await fixture.transfers.detach(profile: fixture.profile.profileName)
        // Both have ended by now: nothing may make the folder again.
        try? FileManager.default.removeItem(at: folder)
        await #expect(throws: CancellationError.self) { _ = try await clips.value }
        await #expect(throws: CancellationError.self) { try await voice.value }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aLibraryClosesAfterWhatIsBeingSaved() async throws {
        let temp = try await TempDatabase(), database = temp.database
        try database.beginSaving()
        database.markLetGo()
        // Nothing more starts, and what had started is waited for.
        #expect(throws: CancellationError.self) { try database.beginSaving() }
        let waited = Mutex(false)
        let closing = Task { await database.saved(); waited.withLock { $0 = true } }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!waited.withLock { $0 })
        database.endSaving()
        await closing.value
        // One that never ends does not hold it for good.
        let stuck = try await TempDatabase()
        try stuck.database.beginSaving()
        await stuck.database.saved(within: .milliseconds(50))
    }

    /// Stopped, not closed: signed out of Drive reads as "it may be paid for", which would ask.
    @Test @MainActor func aStoppedLipSyncAsksNothing() async throws {
        let fixture = try AssetSyncFixture { _, _ in (Data(#"{"files":[]}"#.utf8), 200, [:]) }
        await LipSyncTakeDrive.shared.register(database: fixture.database, client: fixture.client, teamFolderID: "team", transfers: fixture.transfers)
        let database = fixture.database, folder = fixture.directory.url
        let stopped = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LipSyncTakeDrive.shared.fetch(["k"], into: folder, database: database) { _ in }
        }
        await #expect(throws: CancellationError.self) { _ = try await stopped.value }
        await LipSyncTakeDrive.shared.unregister(database: database)
    }

    @Test @MainActor func anEarlierProjectLoadDoesNotEndALaterOne() async throws {
        let temp = try await TempDatabase()
        let first = try await temp.database.createProject(profileName: "Loads", name: "First"), second = try await temp.database.createProject(profileName: "Loads", name: "Second")
        let store = AppStore(settings: AppSettings(), profiles: [BrandProfile(name: "Loads")], active: BrandProfile(name: "Loads"),
                             ai: AIService(config: AppSettings().ai), database: temp.database)
        async let one: Void = store.loadProject(first, persistCurrent: false)
        async let two: Void = store.loadProject(second, persistCurrent: false)
        _ = await (one, two)
        #expect(!store.isLoadingProject && store.errorQueue.isEmpty)
        #expect(store.activeProjectID == first || store.activeProjectID == second)
        // Left while it was loading: what the page still showed is not saved as its state.
        #expect(store.activeProjectStateJSON() != nil)
        store.isLoadingProject = true
        #expect(store.activeProjectStateJSON() == nil)
        store.isLoadingProject = false
        // One that was overtaken leaves the newer one's mark alone.
        // Overtaken in the very step it says it is loading: waiting to see
        // that from outside can miss it.
        withObservationTracking { _ = store.isLoadingProject } onChange: {
            MainActor.assumeIsolated { store.projectLoad += 1 }
        }
        await store.loadProject(first, persistCurrent: false)
        #expect(store.isLoadingProject)
    }

    @Test @MainActor func detachEndsARunningTransfer() async throws {
        let fixture = try AssetSyncFixture { _, _ in (Data(), 404, [:]) }
        await fixture.attach()
        let name = fixture.profile.profileName, transfers = fixture.transfers
        let work = Task {
            try await transfers.assetTransfer(profile: name, group: UUID(), path: "a", upload: false, size: 1) { _ in
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
        }
        while transfers.jobs.first?.status != .running { try await Task.sleep(for: .milliseconds(5)) }
        await transfers.detach(profile: name)
        await #expect(throws: (any Error).self) { try await work.value }
        #expect(transfers.jobs.isEmpty)
        await #expect(throws: (any Error).self) { try await fixture.database.fetchIGAccounts() }
    }

    @Test @MainActor func lettingGoOfAProfileClosesItsLibrary() async throws {
        let temp = try await TempDatabase()
        let transfers = GoogleDriveTransfers(auth: GoogleDriveAuth(
            configuration: .init(clientID: "test", clientSecret: "test"), transport: FakeDriveTransport { _, _ in (Data(), 404, [:]) },
            credentials: FakeDriveCredentials()))
        let profile = Fixtures.brand(name: "Detached \(UUID().uuidString)")
        await transfers.attach(profile: profile, database: temp.database)
        #expect(transfers.mediaStore(profile: profile.profileName) != nil)
        // Opened again while assets sync: that sync stays in sight.
        let home = AssetSyncHome(folder: AssetSyncFixture.folder("home", "Library"), breadcrumb: "Library")
        home.isRefreshing = true
        transfers.assetHomes[profile.profileName] = home
        let again = try await Task.detached { try Database(path: temp.path) }.value
        await transfers.attach(profile: profile, database: again)
        #expect(transfers.assetHomes[profile.profileName] === home)
        home.isRefreshing = false
        transfers.assetReport(profile: profile.profileName, group: UUID(), path: "Refresh", message: "Stopped")
        await transfers.detach(profile: profile.profileName, closing: [temp.database])
        #expect(transfers.mediaStore(profile: profile.profileName) == nil && transfers.assetHomes[profile.profileName] == nil)
        #expect(transfers.jobs.isEmpty)
        // A project that was still loading cannot bring the closed library back.
        await transfers.attach(profile: profile, database: again)
        #expect(transfers.mediaStore(profile: profile.profileName) == nil)
        // The connection from before the second opening is closed too.
        await #expect(throws: (any Error).self) { try await again.fetchIGAccounts() }
        await #expect(throws: (any Error).self) { try await temp.database.fetchIGAccounts() }
    }

    @Test func aCopiedLibraryBringsTheFilesItStillShared() throws {
        let (directory, folder) = try libraryFolder()
        defer { _ = directory }
        let source = folder.appendingPathComponent("Alice.db"), target = folder.appendingPathComponent("Alice.beta.db")
        try SQLiteConnection(path: source.path).execute("CREATE TABLE t (n INTEGER)")
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -1000)], ofItemAtPath: source.path)
        let shared = folder.appendingPathComponent("dub_line_edits.json")
        try Data("{}".utf8).write(to: shared)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -500)], ofItemAtPath: shared.path)
        try ChannelImport.copyLibrary(from: source, to: target)
        #expect(FileManager.default.fileExists(atPath: LibraryFiles.folder(database: target).appendingPathComponent("dub_line_edits.json").path))
        #expect(!FileManager.default.fileExists(atPath: LibraryFiles.folder(database: source).appendingPathComponent("dub_line_edits.json").path))
    }

    @Test func aLibraryOfThisVersionGetsNewIndexes() async throws {
        let temp = try await TempDatabase()
        await temp.database.close()
        let raw = try SQLiteConnection(path: temp.path.path)
        for (name, _) in Database.lateIndexes { try raw.execute("DROP INDEX \(name)") }
        _ = try await Task.detached { try Database(path: temp.path) }.value
        let names = Set(try raw.query("SELECT name FROM sqlite_master WHERE type = 'index'").compactMap { $0["name"]?.stringValue })
        for (name, _) in Database.lateIndexes { #expect(names.contains(name), "\(name)") }
    }

    // MARK: Quitting

    @Test func reelsOnHoldAreNotWaitedFor() {
        func reel(_ project: Int64, held: Bool = false) -> NanoReelRequest {
            var request = NanoReelRequest(projectID: project, video: Fixtures.video(), clips: [], settings: NanoSettings(), title: "")
            request.held = held
            return request
        }
        #expect(NanoReelQueue.starting([reel(1), reel(1, held: true), reel(2), reel(1)], projectID: 1) == 2)
        #expect(NanoReelQueue.starting([reel(1, held: true), reel(2)], projectID: 1) == 0)
        #expect(NanoReelQueue.starting([reel(1)], projectID: nil) == 0)
        // Nothing to wait for: the question names no button that is not there.
        #expect(RunningWork.message(["a"]).contains("Quit When Done") && !RunningWork.message(["a"], canWait: false).contains("Quit When Done"))
        #expect(RunningWork.title(["a"], canWait: false) != RunningWork.title(["a"]))
    }

    @Test func aFailedAnalysisIsNotAnnouncedAsDone() {
        #expect(AppStore.AnalysisCompletion(summary: "", failed: 1, stopped: false, reason: "No quota").failure == "No quota")
        #expect(AppStore.AnalysisCompletion(summary: "", failed: 1, stopped: false).failure != nil)
        // A reason without a failure is a note on a finished run.
        #expect(AppStore.AnalysisCompletion(summary: "", failed: 0, stopped: false, reason: "No faces").failure == nil)
    }

    // MARK: Dubs

    @Test func aTeammatesPaidWordsReplaceWhatTheAIFilledIn() throws {
        let temp = try TempDirectory(), file = temp.url.appendingPathComponent("dub_line_edits.json")
        func edit(_ text: String, ai: Bool = false) -> DubLineEdits.Edit { .init(text: text, base: "b", translated: ai ? text : nil) }
        let earlier = Date() - 3600
        try DubLineEdits.save(["filled": edit("machine", ai: true), "asked": edit("machine", ai: true), "typed": edit("mine")], file: file)
        // Translated again on request: newer than the team's voice on purpose.
        try DubLineEdits.save(["asked": edit("machine 2", ai: true)], file: file)
        let paid = DubLineEdits.Received(edit: edit("paid"), at: earlier)
        try DubLineEdits.receive(["filled": paid, "asked": paid, "typed": paid], file: file)
        #expect(DubLineEdits.load(file) == ["filled": edit("paid"), "asked": edit("machine 2", ai: true), "typed": edit("mine")])
    }

    @Test func unreadableWordsDoNotStopNewOnes() throws {
        let temp = try TempDirectory(), file = temp.url.appendingPathComponent("dub_line_edits.json")
        try Data("{broken".utf8).write(to: file)
        let edit = DubLineEdits.Edit(text: "new", base: "b")
        try DubLineEdits.save(["a": edit], file: file)
        #expect(DubLineEdits.load(file) == ["a": edit])
        let aside = temp.url.appendingPathComponent(KeptFile.folderName)
        #expect(try FileManager.default.contentsOfDirectory(atPath: aside.path).count == 1)
    }

    @Test func wordsHeardOverEachOtherStillMakeAClock() throws {
        let clock = try #require(DubTakeAlignment.made(words: [("one", 0, 0.7), ("two", 0.6, 1.1), ("three", 1.3, 2.3)]))
        #expect(clock.isValid && clock.characters.joined() == "one two three")
        let spans = DubTakeCutter.wordSpans(clock)
        #expect(spans.count == 3 && spans[1].lowerBound == 0.7 && spans[2].upperBound == 2.3)
        for start in stride(from: 0.1, to: 3, by: 0.1) {
            #expect(DubTakeAlignment.made(words: [("sevente", start, start + 0.7), ("b", start + 0.7, start + 1)]) != nil)
        }
    }

    @Test func reusedWordsAreCountedInCredits() async throws {
        let temp = try TempDirectory(), ledger = PaidLedger(url: temp.url.appendingPathComponent("paid.jsonl"))
        try await PaidLedger.$current.withValue(ledger) {
            try await ElevenLabsDubUsage.withLogging(enabled: true, log: { _ in }) {
                ElevenLabsDubUsage.current?.reuse(characters: 100, model: "eleven_flash_v2_5")
                ElevenLabsDubUsage.current?.reuse(characters: 100, model: "eleven_v4")
            }
        }
        #expect(ledger.all().map(\.amount) == [150])
    }

    // MARK: Screens

    @Test func peopleAreFoundByTheNamePeopleShows() {
        let people = ["person:person-2": "Carlos Silva"]
        let names = SourcesList.names(["person:person-2", "person:alice"], people: people)
        #expect(names == ["Carlos Silva", "alice"])
        let video = Fixtures.video()
        #expect(SourcesList.matches(video, people: names, search: "carlos"))
        #expect(!SourcesList.matches(video, people: names, search: "person"))
    }

    @Test @MainActor func lookOpensTextWithoutAProject() {
        let last = SidebarSection.screenCrops.rawValue
        #expect(ResourceGroup.look.member(selected: .screenCrops, last: last, hasProject: false) == .text)
        #expect(ResourceGroup.look.member(selected: .scenes, last: last) == .screenCrops)
    }

    @Test func doublesAreNamedAboveTheList() {
        func person(_ id: Int64, _ name: String) -> PersonRecord { PersonRecord(id: id, key: "\(id)", name: name, descriptor: "") }
        let one = PeopleList.groups([person(1, "Carlos Prates"), person(2, "Alice"), person(3, "carlos prates")])
        #expect(one.map { $0.map(\.id) } == [[1, 3]])
        #expect(PeopleList.doublesLine(one) == "Carlos Prates is listed twice")
        let more = PeopleList.groups((1...3).map { person($0, "Bia") } + [person(4, "Zé"), person(5, "ze")])
        #expect(PeopleList.doublesLine(more) == "Bia is listed 3 times, and 1 other name")
        #expect(PeopleList.doublesLine([]) == nil)
    }

    @Test func rulesReachEveryTitle() {
        #expect(PostRules.titleLine([]) == nil)
        #expect(PostRules.titleLine(["Name the fighter."])?.hasSuffix("Name the fighter.") == true)
    }

    @Test @MainActor func playingPartsIsSeenAndEnds() {
        let nano = NanoModel()
        #expect(!nano.playsParts)
        nano.reelPlayTask = Task {}
        #expect(nano.playsParts)
        nano.severalShown = true
        nano.severalTopics = [TopicRange(id: 1, videoID: 1, title: "A", startTime: 0, endTime: 5, summary: "", speakerKeys: [])]
        nano.reset(generation: 2)
        #expect(!nano.playsParts && !nano.severalShown && nano.severalTopics.isEmpty && nano.awayVideos.isEmpty)
    }
}
