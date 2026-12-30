import Foundation

/// What a reel asked for lip sync got: how many of its dubbed clips use
/// lip-synced picture, and why any do not. Saved with the reel's quality
/// report, so a reel made without it says so wherever it is shown.
nonisolated struct LipSyncReport: Codable, Sendable, Hashable {
    /// Clips that could be lip-synced, and those that were.
    var clips: Int
    var synced: Int
    /// The first thing that went wrong; nil when every clip was synced.
    var reason: String?
    /// What helps with `reason`. Nil in reports saved before it existed.
    var remedy: Remedy? = nil

    enum Remedy: String, Codable, Sendable { case settings, retry, nothing }

    /// Only the key is in Settings; anything else is worth another try.
    static func remedy(for error: Error) -> Remedy {
        switch error as? SyncLabsError {
        case .missingKey, .keyRejected: .settings
        default: .retry
        }
    }

    static let missingKey = "The Mac that made it has no Sync Labs key."
    static let nothingToSync = "None of its clips could be lip-synced. Clips that are sped up, slowed down or drawn on keep their own picture."

    var isComplete: Bool { clips > 0 && synced >= clips }

    /// "Made without lip sync", "Lip sync on 2 of 3 clips"; nil when all of it is synced.
    var warning: String? {
        guard !isComplete else { return nil }
        return synced <= 0 ? "Made without lip sync" : "Lip sync on \(synced) of \(clips) clips"
    }

    /// The warning with its reason, for a tooltip.
    var detail: String? {
        warning.map { warning in reason.map { "\(warning). \($0)" } ?? warning }
    }
}

/// Nano's Lip sync row in step 4 and in the recipe's summary. Pure.
nonisolated enum NanoLipSync {
    /// What Generate is expected to spend: every dub of the whole reel.
    /// Clips already synced cost nothing, so this is the most it should be.
    static func estimate(reelSeconds: Double, dubs: Int, model: LipSync.Model) -> String {
        LipSync.estimateLabel(seconds: max(0, reelSeconds) * Double(max(0, dubs)), model: model)
    }

    /// "Sync 3, about $5.43".
    static func value(reelSeconds: Double, dubs: Int, model: LipSync.Model) -> String {
        "\(model.label), \(estimate(reelSeconds: reelSeconds, dubs: dubs, model: model))"
    }

    /// The row once it is known how much is already lip-synced: `owed`
    /// seconds of `total` are still to pay for.
    static func value(owed: Double, model: LipSync.Model) -> String {
        owed < 0.05 ? "Already lip-synced, nothing to pay" : "\(model.label), \(LipSync.estimateLabel(seconds: owed, model: model))"
    }

    static func caption(owed: Double, total: Double) -> String {
        if owed < 0.05 { return "The lip-synced clips are saved. Captions, titles and other overlays can change without paying again." }
        let saved = max(0, total - owed)
        guard saved >= 0.5 else { return "For \(LipSync.length(owed)), paid to Sync Labs once. The clips are saved and reused." }
        return "For \(LipSync.length(owed)), paid to Sync Labs. The other \(LipSync.length(saved)) already lip-synced cost nothing."
    }

    static func caption(reelSeconds: Double, dubs: Int) -> String {
        "For \(dubs == 1 ? "1 dub" : "\(dubs) dubs") of \(LipSync.length(reelSeconds)), paid to Sync Labs. Clips already lip-synced cost nothing."
    }
}
