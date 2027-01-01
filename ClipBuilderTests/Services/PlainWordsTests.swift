import Foundation
import Testing
@testable import Clip_Builder

/// Items 11 and 12 of docs/Improvement-List-Plan.md: honest report dates,
/// advice in sentences, and messages in plain words.
@Suite struct PlainWordsTests {
    private func day(_ key: String) -> Date { ReportDates.date(fromDayKey: key)! }

    private func inputs(through key: String) -> IGReportInputs {
        var inputs = IGReportInputs(account: IGAccountRecord(id: 1, username: "fixture", kind: "own"))
        let end = day(key)
        inputs.snapshots = [IGAccountSnapshot(date: ReportDates.dayKey(end.addingTimeInterval(-86400)), followers: 3293),
                            IGAccountSnapshot(date: key, followers: 3299)]
        return inputs
    }

    @Test func oldNumbersCarryTheirDateAndUnknownOnesSayNoData() throws {
        let now = day("2026-12-31").addingTimeInterval(3600)
        let report = InstagramReportBuilder.build(inputs(through: "2026-09-04"), period: .last30, now: now)
        let followers = try #require(report.overview.kpis.first { $0.label == "Followers" })
        #expect(followers.delta?.suffix == " on September 4" && followers.delta?.amount == 6)
        for label in ["Total Reach", "Total Views", "Total Comments"] {
            #expect(report.overview.kpis.first { $0.label == label }?.value == "No data")
        }
        #expect(report.overview.contentPublished.isEmpty && report.overview.engagement.isEmpty)
        let month = InstagramReportBuilder.build(inputs(through: "2026-09-04"), period: .monthToDate, now: now)
        #expect(month.overview.contentPublished.isEmpty)
        #expect(report.overview.followerGrowth.first?.label == "Day to September 4")
        #expect(report.numbersThrough == day("2026-09-04"))
    }

    @Test func todaysNumbersStayAsTheyWere() throws {
        let now = day("2026-12-31").addingTimeInterval(3600)
        let report = InstagramReportBuilder.build(inputs(through: "2026-12-31"), period: .last30, now: now)
        let followers = try #require(report.overview.kpis.first { $0.label == "Followers" })
        #expect(followers.delta?.suffix == " today" && followers.note == nil)
        #expect(report.overview.kpis.first { $0.label == "Total Views" }?.value == "0")
        #expect(report.overview.followerGrowth.first?.label == "Yesterday")
    }

    @Test func aMonthThatIsOverIsNotOld() {
        let now = day("2026-12-31")
        #expect(ReportFreshness.isOld(day("2026-09-04"), period: .last30, now: now))
        #expect(!ReportFreshness.isOld(day("2026-12-30"), period: .last30, now: now))
        #expect(!ReportFreshness.isOld(day("2026-09-04"), period: .month(year: 2026, month: 8), now: now))
        #expect(!ReportFreshness.isOld(nil, period: .last30, now: now))
        #expect(ReportFreshness.isUnknown(since: now, through: nil) && !ReportFreshness.isUnknown(since: nil, through: now))
        #expect(ReportFreshness.day(day("2025-09-04"), now: now).contains("2025"))
    }

    @Test func adviceIsSomethingToDo() {
        #expect(ReportFreshness.advice(["hooks: question (3 of 5), action (2 of 5)", "cut cadence: median 20 cuts/min",
                                        "length: median 24s (12–40s)", "avg watch: median 7s", "per 1k reach: 1.0 saves, 2.0 shares"])
                == ["Open with a question: 3 of your 5 best reels do.", "Change the picture about every 3 seconds, like your best reels.",
                    "Keep it around 24 seconds, like your best reels."])
        #expect(ReportFreshness.advice(["hooks: action-moment (4 of 6)", "cut cadence: median 0 cuts/min"])
                == ["Open with an action moment: 4 of your 6 best reels do.", "Keep it in one shot, like your best reels."])
        #expect(ReportFreshness.advice(["nonsense", "length: none"]).isEmpty)
    }

    @Test func missingLanguagesAreSaidOnceWithTheirFix() {
        func voice(_ language: String, key: Bool = false, _ state: LanguageAsset.State = .missing) -> LanguageAsset {
            .init(kind: .dubVoice, language: language, state: state, dubEngine: .elevenLabs, missingElevenLabsKey: key)
        }
        #expect(LanguageReadiness.summary([voice("en-US", key: true), voice("pt-BR", key: true)])
                == "English and Portuguese dubs need an ElevenLabs key.")
        #expect(LanguageReadiness.summary([.init(kind: .recognizer, language: "pt-BR", state: .downloadable),
                                           .init(kind: .translation, language: "pt→en", state: .downloadable), voice("fr-FR")])
                == "To transcribe Portuguese, this Mac needs a download. To translate Portuguese to English, this Mac needs a download. There is no voice for French dubs yet.")
        #expect(LanguageReadiness.summary([voice("en-US", .installed)]) == nil)
    }

    @MainActor @Test func theIdleBarSaysReadyWhateverTheLogSays() {
        let settings = AppSettings(), profile = Fixtures.brand()
        let store = AppStore(settings: settings, profiles: [profile], active: profile, ai: AIService(config: settings.ai))
        store.recordUnifiedLog(channel: "error", text: "DubLanguagePicker: failed")
        #expect(StatusBarSummary(store: store).title == "Ready")
    }
}
