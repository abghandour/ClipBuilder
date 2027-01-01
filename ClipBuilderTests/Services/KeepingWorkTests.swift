import Foundation
import Testing
@testable import Clip_Builder

/// Items 4, 5 and 8 of docs/Improvement-List-Plan.md: daily copies, asking
/// before quitting, and files that cannot be read.
@Suite struct KeepingWorkTests {
    private func profileFolder() throws -> (TempDirectory, URL) {
        let directory = try TempDirectory(prefix: "KeepingWork")
        let folder = directory.url.appendingPathComponent("data/profiles_db", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (directory, folder)
    }

    // MARK: Files that cannot be read

    @Test func anUnreadableFileIsSetAsideOnceAndThenWritten() throws {
        let directory = try TempDirectory(prefix: "KeptFile"), url = directory.url.appendingPathComponent("words.json")
        #expect(KeptFile.read([String].self, from: url) == nil)
        try Data("not json".utf8).write(to: url)
        #expect(KeptFile.read([String].self, from: url) == nil)
        #expect(KeptFile.read([String].self, from: url) == nil)
        let aside = directory.url.appendingPathComponent(KeptFile.folderName)
        let kept = try FileManager.default.contentsOfDirectory(at: aside, includingPropertiesForKeys: nil)
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: #require(kept.first)) == Data("not json".utf8))
        try KeptFile.write(["a"], to: url)
        #expect(KeptFile.read([String].self, from: url) == ["a"])
    }

    @Test func aFileThatCannotBeOpenedIsNeverWrittenOver() throws {
        let directory = try TempDirectory(prefix: "KeptFile"), url = directory.url.appendingPathComponent("words.json")
        try KeptFile.write(["old"], to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        #expect(KeptFile.read([String].self, from: url) == nil)
        #expect(throws: (any Error).self) { try KeptFile.write(["new"], to: url) }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(KeptFile.read([String].self, from: url) == ["old"])
    }

    @Test func onlyLibrariesThatSharedAFileTakeItOver() throws {
        let (directory, folder) = try profileFolder()
        defer { _ = directory }
        let old = folder.appendingPathComponent("Old.db"), new = folder.appendingPathComponent("New.db")
        try Data().write(to: old)
        try Data("[1]".utf8).write(to: folder.appendingPathComponent("dub_words.json"))
        try Data().write(to: new)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: 100)], ofItemAtPath: new.path)
        let taken = LibraryFiles.url("dub_words.json", database: old), none = LibraryFiles.url("dub_words.json", database: new)
        #expect(try Data(contentsOf: taken) == Data("[1]".utf8))
        #expect(!FileManager.default.fileExists(atPath: none.path))
        #expect(taken.deletingLastPathComponent().lastPathComponent == "Old")
    }

    // MARK: Deleting a profile

    @Test func aDeletedProfileMovesAsOneFolderOrNotAtAll() throws {
        let (directory, folder) = try profileFolder()
        let library = folder.appendingPathComponent("Alice.db"), profile = directory.url.appendingPathComponent("Alice.json")
        let voice = LibraryFiles.folder(database: library).appendingPathComponent("dubs/a.mp3")
        func fill() throws {
            try FileManager.default.createDirectory(at: voice.deletingLastPathComponent(), withIntermediateDirectories: true)
            for url in [library, profile, voice] { try Data("x".utf8).write(to: url) }
        }
        try fill()
        struct Refused: Error {}
        #expect(throws: Refused.self) { try ProfileRemoval.trash(profile: profile, library: library) { _ in throw Refused() } }
        for url in [library, profile, voice] { #expect(FileManager.default.fileExists(atPath: url.path)) }

        var names: Set<String> = []
        try ProfileRemoval.trash(profile: profile, library: library) { bin in
            names = Set(try FileManager.default.contentsOfDirectory(atPath: bin.path))
        }
        #expect(names == ["Alice.db", "Alice.json", "Alice"])
        for url in [library, profile, voice] { #expect(!FileManager.default.fileExists(atPath: url.path)) }
    }

    // MARK: Daily copies

    private func copy(_ daysAgo: Double, now: Date) -> LibraryCopies.Copy {
        .init(url: URL(fileURLWithPath: "/\(daysAgo)"), date: now.addingTimeInterval(-daysAgo * 86400), bytes: 0)
    }

    @Test func oneCopyADayAndSevenDaysAreKept() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 20)))
        #expect(LibraryCopies.isDue([], now: now, calendar: calendar))
        #expect(LibraryCopies.isDue([copy(1, now: now)], now: now, calendar: calendar))
        #expect(!LibraryCopies.isDue([copy(0.5, now: now)], now: now, calendar: calendar))
        let copies = (0...9).map { copy(Double($0), now: now) } + [copy(0.1, now: now), copy(2.1, now: now)]
        let old = Set(LibraryCopies.outdated(copies, now: now, calendar: calendar).map(\.id))
        #expect(old == ["/2.1", "/7.0", "/8.0", "/9.0"])
    }

    @Test func goingBackBringsTheLibraryProfileAndItsFiles() async throws {
        let (directory, folder) = try profileFolder()
        let library = folder.appendingPathComponent("Alice.db"), profile = directory.url.appendingPathComponent("Alice.json")
        func value() throws -> Int64? { try SQLiteConnection(path: library.path).query("SELECT n FROM t").first?["n"]?.intValue }
        do {
            let connection = try SQLiteConnection(path: library.path)
            try connection.execute("CREATE TABLE t (n INTEGER)")
            try connection.execute("INSERT INTO t VALUES (1)")
        }
        try Data("one".utf8).write(to: profile)
        let words = LibraryFiles.folder(database: library).appendingPathComponent("dub_words.json")
        try KeptFile.write(["one"], to: words)
        let made = try #require(try await LibraryCopies.make(library: library, profile: profile, settings: nil, reason: "before going back"))
        #expect(made.reason == "before going back" && made.bytes > 0)
        #expect(LibraryCopies.all(in: try #require(LibraryCopies.folder(for: library))).map(\.url.lastPathComponent) == [made.url.lastPathComponent])

        try SQLiteConnection(path: library.path).execute("UPDATE t SET n = 2")
        try Data("two".utf8).write(to: profile)
        try KeptFile.write(["two"], to: words)
        try await LibraryCopies.verify(made)
        try LibraryCopies.putBack(made, library: library, profile: profile)
        #expect(try value() == 1)
        #expect(try Data(contentsOf: profile) == Data("one".utf8))
        #expect(KeptFile.read([String].self, from: words) == ["one"])
    }

    @Test func aDamagedLibraryIsNotKeptAsACopy() async throws {
        let (directory, folder) = try profileFolder()
        defer { _ = directory }
        let library = folder.appendingPathComponent("Alice.db")
        try Data(repeating: 7, count: 8192).write(to: library)
        await #expect(throws: (any Error).self) { try await LibraryCopies.make(library: library, profile: nil, settings: nil) }
        #expect(LibraryCopies.all(in: try #require(LibraryCopies.folder(for: library))).isEmpty)
    }

    @Test func goingBackKeepsVoicesBoughtSince() async throws {
        let temp = try await TempDatabase()
        _ = try await temp.seedVideo()
        let earlier = temp.directory.url.appendingPathComponent("earlier.db")
        try SQLiteConnection(path: temp.path.path).execute("VACUUM INTO '\(earlier.path)'")
        let columns = try SQLiteConnection(path: temp.path.path).query("PRAGMA table_info(dub_takes)")
        // Whatever the table needs, one bought line of the video.
        let needed = columns.filter { $0["notnull"]?.intValue == 1 && $0["dflt_value"]?.stringValue == nil }
        let names = needed.compactMap { $0["name"]?.stringValue }
        let values = needed.map { column -> String in
            if column["name"]?.stringValue == "id" { return "'bought'" }
            if column["name"]?.stringValue == "video_id" { return "(SELECT id FROM videos LIMIT 1)" }
            return (column["type"]?.stringValue ?? "").uppercased() == "TEXT" ? "'x'" : "1"
        }
        try SQLiteConnection(path: temp.path.path)
            .execute("INSERT INTO dub_takes (\(names.joined(separator: ", "))) VALUES (\(values.joined(separator: ", ")))")
        let back = try await Task.detached { try Database(path: earlier) }.value
        try await back.takeInPaidVoices(from: temp.path)
        try await back.takeInPaidVoices(from: temp.path)
        #expect(try SQLiteConnection(path: earlier.path).query("SELECT COUNT(*) AS n FROM dub_takes").first?["n"]?.intValue == 1)
    }

    // MARK: Quitting

    @Test func quittingNamesWhatIsRunning() {
        let activities = ["render", "project", "drive"].map { StatusBarSummary.Activity(id: $0, channel: "x", project: "P", detail: "Doing \($0)") }
        #expect(RunningWork.names(activities, safe: ["drive"], waitingReels: 2) == ["Doing render", "2 more reels waiting to be made"])
        #expect(RunningWork.names([], safe: [], waitingReels: 0).isEmpty)
        #expect(RunningWork.title(["a"]) == "Something is still running")
        let message = RunningWork.message((1...7).map { "Job \($0)" })
        #expect(message.contains("• Job 5") && !message.contains("Job 6") && message.contains("and 2 more"))
    }

    @Test func helpersOfAToolAreFound() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 30 & wait"]
        try process.run()
        defer { process.terminate() }
        var found: [ProcessRunner.Helper] = []
        for _ in 0..<50 where found.isEmpty {
            usleep(50_000)
            found = ProcessRunner.descendants(of: process.processIdentifier)
        }
        #expect(!found.isEmpty)
        for helper in found { kill(helper.pid, SIGTERM) }
    }
}
