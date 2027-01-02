import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

/// What is kept between two runs must follow every change of its inputs.
@Suite("Work kept between runs")
struct PerformanceReuseTests {
    @Test func aMeasurementIsReusedOnlyForTheSameQuestion() async throws {
        let recent = RecentMeasurements<String, Int>(limit: 2)
        let runs = Mutex(0)
        func ask(_ key: String?) async -> Int {
            await recent.value(for: key) { runs.withLock { $0 += 1; return $0 } }.value
        }
        #expect(await ask("a") == 1)
        #expect(await ask("a") == 1)
        #expect(await ask("b") == 2)
        // A third one pushes the oldest out.
        #expect(await ask("c") == 3)
        #expect(await ask("b") == 2)
        #expect(await ask("a") == 4)
        // A file that cannot be told apart is always measured.
        #expect(await ask(nil) == 5)
        #expect(await ask(nil) == 6)
    }

    @Test func aFailedMeasurementIsNotKept() async throws {
        let recent = RecentMeasurements<String, Int>()
        await #expect(throws: CancellationError.self) { _ = try await recent.value(for: "a") { throw CancellationError() } }
        #expect(await recent.value(for: "a") { 7 }.value == 7)
    }

    @Test func sceneReferencesFollowTheirRows() async throws {
        let temp = try await TempDatabase()
        let project = try await temp.database.createProject(profileName: "T", name: "P")
        func timeline(_ scene: Int) -> String { #"{"items":[{"scene_id":\#(scene)}]}"# }
        let first = try await temp.database.createTimeline(projectID: project, name: "One", documentJSON: timeline(1))
        let second = try await temp.database.createTimeline(projectID: project, name: "Two", documentJSON: timeline(2))
        func references() async throws -> [Int64: Set<Int64>] {
            Dictionary(try await temp.database.fetchSceneReferences().filter { $0.kind == .builder }.map { ($0.id, $0.sceneIDs) },
                       uniquingKeysWith: { first, _ in first })
        }
        #expect(try await references() == [first: [1], second: [2]])
        #expect(try await references() == [first: [1], second: [2]])
        try await temp.database.saveTimeline(id: first, documentJSON: timeline(9))
        #expect(try await references() == [first: [9], second: [2]])
        try await temp.database.deleteTimeline(id: second)
        #expect(try await references() == [first: [9]])
        #expect(await temp.database.parsedSceneReferences.count == 1)
    }

    @Test func marksGoBackTheSameOverAllRows() {
        func word(_ text: String, _ start: Double, _ confidence: Double?) -> TranscriptWord {
            TranscriptWord(word: text, start: start, end: start + 0.2, confidence: confidence)
        }
        let recut = [word("one", 0, 1), word("two", 1, 0.4), word("two", 2, 1)]
        let marks = TranscriptWordRules.recutMarks(recut)
        for row in [[word("one", 0, nil), word("two", 1, nil)], [word("two", 2, nil), word("new", 3, nil)]] {
            #expect(TranscriptWordRules.carryingMarks(from: marks, onto: row) == TranscriptWordRules.carryingMarks(fromRecut: recut, onto: row))
        }
        #expect(TranscriptWordRules.carryingMarks(from: marks, onto: [word("two", 2, nil)]).first?.confidence == 1)
    }

    @Test func peopleAreOrderedByProjectThenName() {
        func person(_ id: Int64, _ key: String, _ name: String) -> PersonRecord { PersonRecord(id: id, key: key, name: name, descriptor: "") }
        let people = [person(1, "zed", "Zed"), person(2, "bob-10", "Bob 10"), person(3, "bob-2", "Bob 2"), person(4, "anna-silva", "")]
        #expect(PeopleList.ordered(people, projectTags: []).map(\.id) == [4, 3, 2, 1])
        #expect(PeopleList.ordered(people, projectTags: [people[0].tag]).map(\.id) == [1, 4, 3, 2])
    }

    @MainActor @Test func progressDoesNotTouchTheListOfActiveJobs() async throws {
        let jobs = AppJobs()
        let changes = Mutex(0)
        let (stream, release) = AsyncStream.makeStream(of: Void.self)
        let id = jobs.start(.postText, title: "Text", project: nil, profileGeneration: 0, subjectID: "5") { _ in
            for await _ in stream {}
            return nil
        }
        #expect(jobs.active.map(\.id) == [id] && jobs.active.first?.subjectID == "5")
        withObservationTracking { _ = jobs.active } onChange: { changes.withLock { $0 += 1 } }
        jobs.updateProgress(id, fraction: 0.5)
        #expect(jobs.running.first?.progress == 0.5)
        #expect(changes.withLock { $0 } == 0)
        release.finish()
        for _ in 0..<200 where jobs.hasLiveTasks { try await Task.sleep(for: .milliseconds(5)) }
        #expect(jobs.active.isEmpty && changes.withLock { $0 } == 1)
    }
}
