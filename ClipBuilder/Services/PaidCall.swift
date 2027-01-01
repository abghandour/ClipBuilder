import AppKit
import Foundation

/// Paid answers are never thrown away: once a request that costs money has
/// left, Stop waits for it and saves it before the job ends.
nonisolated enum PaidCall {
    /// How long a stopped job still waits for an answer it has paid for.
    static let grace: Duration = .seconds(45)

    /// Runs `work` (the request and the saving of its answer) out of reach of
    /// Stop. The caller checks for cancellation afterwards, with the answer safe.
    static func finish<T: Sendable>(grace: Duration = PaidCall.grace,
                                    _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let task = Task { try await work() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: {
            Task {
                try? await Task.sleep(for: grace)
                task.cancel()
            }
        }
    }
}

/// Something the team already paid for that is out of reach of this Mac.
/// The job waits for an answer instead of buying it a second time.
nonisolated enum PaidAgain {
    enum Kind: Hashable, Sendable {
        case voice
        /// What making the clips again costs, as Settings says it.
        case lipSync(clips: Int, cost: String)
        /// Sync Labs was paid for a clip that came back unusable.
        case unusableLipSync(cost: String)
        /// The month's limit from Settings would be passed.
        case overLimit(service: PaidLedger.Service, limit: String, month: String)

        /// Fetching it again could help.
        var canTryAgain: Bool {
            switch self {
            case .voice, .lipSync: true
            case .unusableLipSync, .overLimit: false
            }
        }
        /// "Keep Going" past a limit holds for the rest of the month.
        var isRememberedForGood: Bool { if case .overLimit = self { true } else { false } }
        var buyTitle: String {
            switch self {
            case .voice, .lipSync: "Buy Again"
            case .unusableLipSync: "Make It Again"
            case .overLimit: "Keep Going This Month"
            }
        }
    }

    enum Answer: Sendable { case tryAgain, buy, stop }

    /// Asks the person at the Mac. `reason` is why it could not be fetched.
    typealias Ask = @Sendable (_ kind: Kind, _ reason: String) async -> Answer

    struct Declined: LocalizedError {
        var kind: Kind
        var errorDescription: String? {
            switch kind {
            case .voice: "Stopped: a teammate's paid voice could not be downloaded, and nothing was bought again. Check Google Drive and try again."
            case .overLimit(_, let limit, _): "Stopped at your limit of \(limit) a month; nothing more was bought. Change the limit in Settings › Paid Services."
            case .lipSync, .unusableLipSync: "Stopped: a teammate's paid lip sync could not be downloaded, and nothing was bought again. Check Google Drive and try again."
            }
        }
    }

    static func title(_ kind: Kind) -> String {
        switch kind {
        case .voice: "Your team already paid for this voice"
        case .lipSync(let clips, _): "Your team already paid for the lip sync of \(clips == 1 ? "1 clip" : "\(clips) clips")"
        case .unusableLipSync: "The lip sync that was paid for could not be used"
        case .overLimit(_, let limit, let month): "This goes over your limit of \(limit) for \(month)"
        }
    }

    static func message(_ kind: Kind, reason: String) -> String {
        let price = switch kind {
        case .voice: "Buying it again uses ElevenLabs credits."
        case .lipSync(_, let cost): "Buying it again costs \(cost)."
        case .unusableLipSync(let cost): "Making it again costs \(cost)."
        case .overLimit: ""
        }
        if case .overLimit = kind { return "\(reason) used so far this month. Stop ends the job here; what was made is kept." }
        guard kind.canTryAgain else { return "Sync Labs made this clip before, but \(reason)\n\nStop keeps the clip's own picture. \(price)" }
        return "It could not be downloaded from Google Drive: \(reason)\n\nTry again when Drive works, or stop here. \(price)"
    }
}

/// One question at a time, shared by every line that waits on it: a reel has
/// dozens of lines and Drive fails for all of them at once.
@MainActor final class PaidAgainPrompt {
    static let shared = PaidAgainPrompt()
    private struct Answered { var answer: PaidAgain.Answer; var at: ContinuousClock.Instant }
    private var open: [PaidAgain.Kind: Task<PaidAgain.Answer, Never>] = [:]
    private var answered: [PaidAgain.Kind: Answered] = [:]
    /// "Buy Again" also covers the reel's other lines, which ask moments later.
    private let memory: Duration
    private let present: @MainActor (PaidAgain.Kind, String) async -> PaidAgain.Answer

    init(memory: Duration = .seconds(120),
         present: @escaping @MainActor (PaidAgain.Kind, String) async -> PaidAgain.Answer = PaidAgainPrompt.alert) {
        self.memory = memory
        self.present = present
    }

    func ask(_ kind: PaidAgain.Kind, reason: String) async -> PaidAgain.Answer {
        if let asked = open[kind] { return await asked.value }
        if let last = answered[kind], last.answer == .buy, kind.isRememberedForGood || last.at.duration(to: .now) < memory {
            answered[kind]?.at = .now
            return .buy
        }
        let task = Task { await present(kind, reason) }
        open[kind] = task
        let answer = await task.value
        open[kind] = nil
        answered[kind] = Answered(answer: answer, at: .now)
        return answer
    }

    /// On the window in front, which may be a sheet: a SwiftUI alert on the
    /// main window would stay hidden behind it.
    private static func alert(_ kind: PaidAgain.Kind, _ reason: String) async -> PaidAgain.Answer {
        let alert = NSAlert()
        alert.messageText = PaidAgain.title(kind)
        alert.informativeText = PaidAgain.message(kind, reason: reason)
        let choices: [(String, PaidAgain.Answer)] = (kind.canTryAgain ? [("Try Again", .tryAgain)] : [])
            + [("Stop", .stop), (kind.buyTitle, .buy)]
        for choice in choices { alert.addButton(withTitle: choice.0) }
        alert.buttons.last?.hasDestructiveAction = true
        func answer(_ response: NSApplication.ModalResponse) -> PaidAgain.Answer {
            choices[safe: response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue]?.1 ?? .stop
        }
        NSApp.requestUserAttention(.informationalRequest)
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
            return answer(alert.runModal())
        }
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: answer($0)) }
        }
    }
}
