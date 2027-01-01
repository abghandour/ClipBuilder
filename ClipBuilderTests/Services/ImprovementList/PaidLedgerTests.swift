import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

/// Item 19 of docs/Improvement-List-Plan.md: what was paid, and the limit.
@Suite struct PaidLedgerTests {
    private func ledger(_ folder: TempDirectory) -> PaidLedger { PaidLedger(url: folder.url.appendingPathComponent("paid.jsonl")) }

    @Test func entriesSurviveARestartAndABrokenLine() throws {
        let folder = try TempDirectory(), url = folder.url.appendingPathComponent("paid.jsonl")
        let first = PaidLedger(url: url)
        PaidLedger.$label.withValue("Alice reel") { first.record(.elevenLabs, model: "m", estimated: 100, charged: 80) }
        first.record(.elevenLabs, model: "m", estimated: 0)
        let file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        try file.write(contentsOf: Data("{broken\n".utf8))
        try file.close()
        first.record(.lipSync, model: "s", estimated: 1.5, seconds: 30)
        let read = PaidLedger(url: url).all()
        #expect(read.count == 2)
        #expect(read[0].label == "Alice reel" && read[0].amount == 80 && read[1].seconds == 30)
    }

    @Test func aMonthAddsWhatWasPaidAndKeepsReuseApart() {
        let now = Date(timeIntervalSince1970: 1_798_700_000)
        func entry(_ service: PaidLedger.Service, _ amount: Double, label: String? = nil, reused: Bool? = nil, date: Date? = nil) -> PaidLedger.Entry {
            .init(date: date ?? now, service: service, label: label, model: nil, estimated: amount, charged: nil, seconds: service == .lipSync ? 10 : nil, reused: reused)
        }
        let month = PaidLedger.month([
            entry(.elevenLabs, 200, label: "A"), entry(.elevenLabs, 50, label: "B"), entry(.lipSync, 2, label: "B"),
            entry(.lipSync, 3, reused: true), entry(.elevenLabs, 999, date: now.addingTimeInterval(-60 * 86_400)),
        ], of: now)
        #expect(month.credits == 250 && month.dollars == 2 && month.seconds == 10 && month.reusedDollars == 3)
        #expect(month.rows.map(\.label) == ["B", "A"])
    }

    @Test func estimatesFollowWhatIsReallyCharged() {
        func entries(_ count: Int, charged: Double) -> [PaidLedger.Entry] {
            (0..<count).map { _ in .init(date: Date(), service: .elevenLabs, model: "m", estimated: 100, charged: charged) }
        }
        #expect(PaidLedger.correction(entries(4, charged: 50), model: "m") == 1)
        #expect(PaidLedger.correction(entries(5, charged: 50), model: "m") == 0.5)
        #expect(PaidLedger.correction(entries(5, charged: 900), model: "m") == 2)
        #expect(PaidLedger.correction(entries(5, charged: 50), model: "other") == 1)
    }

    @Test func pastTheLimitThePersonIsAsked() async throws {
        let folder = try TempDirectory(), ledger = ledger(folder)
        ledger.record(.elevenLabs, model: "m", estimated: 900)
        let asked = Mutex(0)
        func check(_ amount: Double, limits: PaidLimits?, answer: PaidAgain.Answer) async throws {
            try await PaidLedger.$current.withValue(ledger) {
                try await PaidLimits.$saved.withValue({ limits }) {
                    try await PaidLimits.$ask.withValue({ kind, _ in
                        #expect(!kind.canTryAgain && kind.isRememberedForGood)
                        asked.withLock { $0 += 1 }
                        return answer
                    }) { try await PaidLimits.check(.elevenLabs, adding: amount) }
                }
            }
        }
        try await check(5000, limits: nil, answer: .stop)
        try await check(100, limits: PaidLimits(credits: 1000), answer: .stop)
        #expect(asked.withLock { $0 } == 0)
        try await check(101, limits: PaidLimits(credits: 1000), answer: .buy)
        await #expect(throws: PaidAgain.Declined.self) { try await check(101, limits: PaidLimits(credits: 1000), answer: .stop) }
        #expect(asked.withLock { $0 } == 2)
        // A limit on dollars says nothing about credits.
        try await check(5000, limits: PaidLimits(dollars: 1), answer: .stop)
        #expect(asked.withLock { $0 } == 2)
    }

    @Test func settingsKeepTheLimits() throws {
        var config = AppSettings().ai
        config.paidLimits = PaidLimits(credits: 5000, dollars: 12.5)
        let data = try JSONEncoder().encode(config)
        #expect(String(decoding: data, as: UTF8.self).contains("paid_limits"))
        #expect(try JSONDecoder().decode(type(of: config), from: data).paidLimits == config.paidLimits)
        #expect(PaidLimits.money(12) == "$12" && PaidLimits.money(12.5) == "$12.50")
    }
}
