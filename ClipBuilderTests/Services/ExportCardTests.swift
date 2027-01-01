import Foundation
import Testing
@testable import Clip_Builder

/// Items 6, 7, 10 and 15 of docs/Improvement-List-Plan.md: what Nano keeps,
/// reels without their music, and the export cards.
@Suite struct ExportCardTests {
    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    // MARK: Title, day, find

    @Test func titlesComeFromFileNames() {
        #expect(ExportCard.title(filename: "fazer-tudo-era-uma-paixao-17s.mp4") == "Fazer tudo era uma paixao")
        #expect(ExportCard.title(filename: "hello-88s-4.mp4") == "Hello (4)")
        #expect(ExportCard.title(filename: "rotina-de-atleta-en-34s.mp4", language: "en-US") == "Rotina de atleta")
        #expect(ExportCard.title(filename: "rotina-de-atleta-en-34s.mp4") == "Rotina de atleta en")
        #expect(ExportCard.title(filename: "Poatan - 09-15-26 3.mp4") == "Poatan (3)")
        #expect(ExportCard.title(filename: "Alice - Two-part cut - 12-30-26.mp4") == "Alice - Two-part cut")
        #expect(ExportCard.title(filename: "-17s.mp4") == "-17s.mp4")
    }

    @Test func daysNameTheYearOnlyWhenItIsAnother() throws {
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 31)))
        #expect(ExportCard.day("2026-08-01 14:03:41", now: now, calendar: utc)?.contains("2026") == false)
        #expect(ExportCard.day("2025-08-01 14:03:41", now: now, calendar: utc)?.contains("2025") == true)
        #expect(ExportCard.day("soon", now: now, calendar: utc) == nil)
    }

    @Test func findIgnoresAccentsAndNeedsEveryWord() {
        #expect(ExportCard.matches("  ", in: []))
        #expect(ExportCard.matches("PAIXAO fazer", in: ["Fazer tudo", "era uma paixão"]))
        #expect(!ExportCard.matches("fazer nada", in: ["Fazer tudo"]))
    }

    // MARK: Posts

    private func post(_ video: Int64, _ platform: ScheduledPost.Platform, _ seconds: Double?) -> PostedReel {
        .init(videoID: video, platform: platform, mediaID: UUID().uuidString, accountName: nil,
              postedAt: seconds.map(Date.init(timeIntervalSince1970:)), title: "")
    }

    @Test func aWaitingPostComesBeforeThePostedOne() {
        let due = Date(timeIntervalSince1970: 50), posted = [post(1, .instagram, 10), post(1, .youtube, 20), post(2, .instagram, 30)]
        #expect(ExportCard.status(videoID: 1, instagramMediaID: nil, posted: posted, waiting: [(.youtube, due + 9), (.instagram, due)])
                == .scheduled(.instagram, due))
        #expect(ExportCard.status(videoID: 1, instagramMediaID: nil, posted: posted, waiting: []) == .posted(.youtube, Date(timeIntervalSince1970: 20)))
        #expect(ExportCard.status(videoID: 3, instagramMediaID: "m", posted: posted, waiting: []) == .posted(.instagram, nil))
        #expect(ExportCard.status(videoID: 3, instagramMediaID: nil, posted: posted, waiting: []) == .notPosted)
    }

    @Test func filtersLookAtEveryLanguageOfACard() {
        let posted = ExportCard.Status.posted(.instagram, nil), waiting = ExportCard.Status.scheduled(.youtube, .now)
        #expect(ExportCard.Filter.all.shows([waiting]))
        #expect(ExportCard.Filter.posted.shows([.notPosted, posted]) && !ExportCard.Filter.posted.shows([waiting]))
        #expect(ExportCard.Filter.toPost.shows([.notPosted]) && !ExportCard.Filter.toPost.shows([.notPosted, waiting]))
    }

    private func stats(_ views: Int?) -> IGStats { var stats = IGStats(); stats.views = views; return stats }

    @Test func resultsAreComparedOnlyWithEnoughReels() {
        #expect(ExportCard.usualViews([1, 2, 3, 4].map(stats)) == nil)
        #expect(ExportCard.usualViews([100, 300, 200, 400, 500, nil, 0].map(stats)) == 300)
        #expect(ExportCard.result(stats(690), usual: 300)?.hasSuffix("views · 2.3x your usual") == true)
        #expect(ExportCard.result(stats(1), usual: nil) == "1 view")
        #expect(ExportCard.result(nil, usual: 300) == nil)
    }

    // MARK: No number, one remark

    private func report(_ verdict: ReelQualityReport.Verdict = .reviewRequired, warnings: [String] = [], missing: [String]? = nil) -> ReelQualityReport {
        .init(score: 82, verdict: verdict, checks: [], warnings: warnings, failures: [], missing: missing)
    }

    @Test func theOpeningRuleAloneIsNoRemark() throws {
        let opening = "Opening clip is not tagged as a strong highlight; review the first 1–2 seconds."
        #expect(report(warnings: [opening]).note == nil)
        #expect(report(warnings: [opening, "2 selected clip(s) were analyzed as low-quality footage."]).note == "Some clips have a poor picture")
        #expect(report(.blocked).note != nil)
        // The rule still says it in these words.
        var scene = Fixtures.scene()
        scene.score = 1
        let found = ReelQualityGate.evaluatePlan(Fixtures.plan(), scenes: [scene.id: scene], options: WizardOptions())
        #expect(found.warnings.contains(where: ReelQualityReport.isOpeningRule))
        #expect(found.verdict == .reviewRequired && found.score < 85)
    }

    @Test func whatIsMissingIsNamed() async throws {
        #expect(ReelPart.warning([]) == nil)
        #expect(ReelPart.warning(["music"]) == "Music is missing, make it again")
        #expect(ReelPart.warning(["captions"]) == "Captions are missing, make it again")
        #expect(ReelPart.warning(["captions", "music", "from a newer app"]) == "Music and captions are missing, make it again")
        let losses = RenderLosses()
        #expect(losses.report == nil)
        await RenderLosses.$current.withValue(losses) {
            await withTaskGroup(of: Void.self) { $0.addTask { RenderLosses.note(.captions) } }
            RenderLosses.note(.music)
        }
        RenderLosses.note(.logo)
        #expect(losses.missing == ["music", "captions"])
        let saved = try JSONDecoder().decode(ReelQualityReport.self, from: JSONEncoder().encode(#require(losses.report)))
        #expect(saved.note == "Music and captions are missing, make it again")
        let old = try JSONDecoder().decode(ReelQualityReport.self, from: Data(#"{"score":90,"verdict":"publishable","checks":[],"warnings":[],"failures":[]}"#.utf8))
        #expect(old.missing == nil && old.note == nil)
    }

    // MARK: Copying and shared downloads

    @Test func aFailedCopyLeavesTheFileThatWasThere() throws {
        let directory = try TempDirectory(prefix: "CopyReplacing"), target = directory.url.appendingPathComponent("a.mp4")
        let source = directory.url.appendingPathComponent("b.mp4")
        try Data("old".utf8).write(to: target)
        #expect(throws: (any Error).self) { try FileManager.default.copyItemReplacing(at: source, to: target) }
        #expect(try Data(contentsOf: target) == Data("old".utf8))
        try Data("new".utf8).write(to: source)
        try FileManager.default.copyItemReplacing(at: source, to: target)
        try FileManager.default.copyItemReplacing(at: target, to: target)
        #expect(try Data(contentsOf: target) == Data("new".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.url.path).sorted() == ["a.mp4", "b.mp4"])
    }

    @MainActor @Test func aSharedDownloadStopsOnlyWithItsLastWaiter() async throws {
        let waits = SharedWaits<Int>(), work = UUID()
        let (finish, done) = AsyncStream<Int>.makeStream()
        let task = Task<Int, Error> {
            for await value in finish { return value }
            throw CancellationError()
        }
        var gaveUp = 0
        waits.open(work)
        func join() -> Task<Int, Error> { Task { try await waits.wait(for: task, of: work) { gaveUp += 1 } } }
        let preview = join(), render = join()
        try await Task.sleep(for: .milliseconds(50))
        preview.cancel()
        await #expect(throws: CancellationError.self) { try await preview.value }
        #expect(gaveUp == 0)
        done.yield(7)
        #expect(try await render.value == 7)

        let alone = UUID(), other = Task<Int, Error> { try await Task.sleep(for: .seconds(60)); return 1 }
        waits.open(alone)
        let last = Task { try await waits.wait(for: other, of: alone) { gaveUp += 1; other.cancel() } }
        try await Task.sleep(for: .milliseconds(50))
        last.cancel()
        await #expect(throws: CancellationError.self) { try await last.value }
        #expect(gaveUp == 1)
    }

    // MARK: What Nano keeps

    @Test func aTypedTitleIsSavedWithItsVideo() async throws {
        let temp = try await TempDatabase()
        let video = try await temp.seedVideo()
        let project = try await temp.database.createProject(profileName: "T", name: "P", videoIDs: [video])
        let clips = [NanoClip(start: 1, end: 4)]
        try await temp.database.saveNanoReel(projectID: project, videoID: video, clips: clips, languages: .init(headline: "Rotina de atleta"))
        #expect(try await temp.database.nanoReelLanguages(projectID: project, videoID: video).headline == "Rotina de atleta")
        #expect(NanoReelLanguages().isEmpty && !NanoReelLanguages(headline: "a").isEmpty)
        #expect(try JSONDecoder().decode(NanoReelLanguages.self, from: Data(#"{"added":[],"edits":{}}"#.utf8)).headline == nil)
    }

    @Test func typingATitleKeepsTheRoughCut() {
        var settings = NanoSettings.plain(profile: BrandProfile(name: "T"))
        let before = settings.withoutTitle
        settings.setHeadline("Big night", overlayDesign: [])
        #expect(settings.withoutTitle == before)
        settings.setHeadline("Big night", overlayDesign: ["HOOK", "sub"])
        #expect(settings.withoutTitle == before)
        settings.set("removeFillerWords", .bool(true))
        #expect(settings.withoutTitle != before)
    }
}
