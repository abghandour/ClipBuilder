import Foundation
import Synchronization

/// What the paid services were used for, one line of JSON per request, on
/// this Mac only. Charges are the service's own figure where it gives one.
nonisolated final class PaidLedger: Sendable {
    enum Service: String, Codable, Sendable { case elevenLabs, lipSync }

    struct Entry: Codable, Equatable, Sendable {
        var date: Date
        var service: Service
        /// What it was for: the reel or the job.
        var label: String?
        var model: String?
        /// What the price list says it costs: credits, or dollars for lip sync.
        var estimated: Double
        /// What the service said it charged, in credits.
        var charged: Double?
        /// Seconds of video, for lip sync.
        var seconds: Double?
        /// Served from an earlier purchase, so nothing was paid.
        var reused: Bool?

        var amount: Double { charged ?? estimated }
    }

    struct Month: Equatable, Sendable {
        struct Row: Equatable, Identifiable, Sendable {
            var label: String
            var credits = 0.0
            var dollars = 0.0
            var id: String { label }
        }
        var credits = 0.0
        var dollars = 0.0
        var seconds = 0.0
        var reusedCredits = 0.0
        var reusedDollars = 0.0
        /// The dearest first.
        var rows: [Row] = []
        var isEmpty: Bool { credits == 0 && dollars == 0 && reusedCredits == 0 && reusedDollars == 0 }
    }

    static let shared = PaidLedger(url: SettingsStore.dataDirectory.appendingPathComponent("paid-usage.jsonl"))
    @TaskLocal static var current: PaidLedger = .shared
    /// Set around a job, so its requests are listed under its name.
    @TaskLocal static var label: String?

    private let url: URL
    private let entries: Mutex<[Entry]?> = Mutex(nil)

    init(url: URL) { self.url = url }

    func all() -> [Entry] {
        entries.withLock { kept in
            if let kept { return kept }
            let read = Self.read(url)
            kept = read
            return read
        }
    }

    func record(_ service: Service, model: String?, estimated: Double, charged: Double? = nil, seconds: Double? = nil,
                reused: Bool = false, date: Date = Date()) {
        guard estimated > 0 || charged ?? 0 > 0 else { return }
        let entry = Entry(date: date, service: service, label: Self.label, model: model, estimated: estimated,
                          charged: charged, seconds: seconds, reused: reused ? true : nil)
        entries.withLock { kept in
            kept = (kept ?? Self.read(url)) + [entry]
            guard var line = try? Self.encoder.encode(entry) else { return }
            line.append(0x0A)
            do {
                if let file = try? FileHandle(forWritingTo: url) {
                    defer { try? file.close() }
                    try file.seekToEnd()
                    try file.write(contentsOf: line)
                } else {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try line.write(to: url, options: .atomic)
                }
            } catch {
                ErrorLog.record("Paid services", "Could not note what was spent: \(error.localizedDescription)")
            }
        }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    private static func read(_ url: URL) -> [Entry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(Entry.self, from: $0) }
    }

    // MARK: Totals

    static func month(_ entries: [Entry], of date: Date, calendar: Calendar = .current) -> Month {
        var month = Month(), rows: [String: Month.Row] = [:]
        for entry in entries where calendar.isDate(entry.date, equalTo: date, toGranularity: .month) {
            let amount = entry.amount
            if entry.reused == true {
                if entry.service == .lipSync { month.reusedDollars += amount } else { month.reusedCredits += amount }
                continue
            }
            let label = entry.label ?? "Other reels"
            var row = rows[label] ?? .init(label: label)
            switch entry.service {
            case .elevenLabs:
                month.credits += amount
                row.credits += amount
            case .lipSync:
                month.dollars += amount
                month.seconds += entry.seconds ?? 0
                row.dollars += amount
            }
            rows[label] = row
        }
        // A dollar of lip sync is some thousands of credits: only the order depends on it.
        month.rows = rows.values.sorted { ($0.dollars * 3000 + $0.credits, $1.label) > ($1.dollars * 3000 + $1.credits, $0.label) }
        return month
    }

    /// What ElevenLabs really charged against the price list, from the last
    /// requests with this model; 1 until there are enough of them.
    static func correction(_ entries: [Entry], model: String) -> Double {
        let measured = entries.filter { $0.service == .elevenLabs && $0.model == model && $0.charged != nil && $0.estimated > 0 }.suffix(50)
        guard measured.count >= 5 else { return 1 }
        let ratio = measured.reduce(0) { $0 + ($1.charged ?? 0) } / measured.reduce(0) { $0 + $1.estimated }
        return min(2, max(0.1, ratio))
    }
}

/// The user's monthly limits; nil is none.
nonisolated struct PaidLimits: Codable, Equatable, Sendable {
    var credits: Int?
    var dollars: Double?

    func isOver(_ month: PaidLedger.Month, service: PaidLedger.Service, adding amount: Double) -> Bool {
        switch service {
        case .elevenLabs: credits.map { month.credits + amount > Double($0) } ?? false
        case .lipSync: dollars.map { month.dollars + amount > $0 } ?? false
        }
    }

    func label(_ service: PaidLedger.Service) -> String {
        switch service {
        case .elevenLabs: "\((credits ?? 0).formatted()) credits"
        case .lipSync: PaidLimits.money(dollars ?? 0)
        }
    }

    static func money(_ dollars: Double) -> String {
        "$" + (dollars.rounded() == dollars ? String(format: "%.0f", dollars) : String(format: "%.2f", dollars))
    }

    @TaskLocal static var ask: PaidAgain.Ask = { await PaidAgainPrompt.shared.ask($0, reason: $1) }
    @TaskLocal static var saved: @Sendable () -> PaidLimits? = { SettingsStore.loadSettings().ai.paidLimits }

    /// Called before every purchase. Past the limit the person is asked once
    /// a month; Stop ends the job with nothing bought.
    /// `entries` are the ones `amount` was added up beside; nil reads them now.
    static func check(_ service: PaidLedger.Service, adding amount: Double, entries: [PaidLedger.Entry]? = nil, now: Date = Date()) async throws {
        guard let limits = saved() else { return }
        let month = PaidLedger.month(entries ?? PaidLedger.current.all(), of: now)
        guard limits.isOver(month, service: service, adding: amount) else { return }
        let kind = PaidAgain.Kind.overLimit(service: service, limit: limits.label(service),
                                            month: now.formatted(.dateTime.month(.wide).year()))
        let spent = service == .lipSync ? money(month.dollars) : "\(Int(month.credits.rounded()).formatted()) credits"
        guard await ask(kind, spent) == .buy else { throw PaidAgain.Declined(kind: kind) }
        try Task.checkCancellation()
    }
}
