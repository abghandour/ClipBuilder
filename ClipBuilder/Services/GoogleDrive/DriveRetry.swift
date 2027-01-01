import Foundation

/// When Google Drive asks to slow down or is briefly down, the request is
/// sent again a few times before the transfer fails. Pure.
nonisolated enum DriveRetry {
    static let most = 4

    /// How long to wait before sending again; nil gives up. A server error is
    /// repeated only for reads: a write may have gone through.
    static func wait(status: Int, body: Data, reads: Bool, after: String?, tries: Int,
                     jitter: Double = .random(in: 0...1)) -> Duration? {
        guard tries < most else { return nil }
        let asksToSlowDown = status == 429
            || status == 403 && String(decoding: body, as: UTF8.self).range(of: "(userR|\"r)ateLimitExceeded", options: .regularExpression) != nil
        guard asksToSlowDown || reads && (500...599).contains(status) else { return nil }
        if let seconds = after.flatMap(Double.init), seconds >= 0 {
            // Longer than a minute is for the user to decide.
            return seconds <= 60 ? .seconds(seconds + jitter) : nil
        }
        return .seconds(pow(2, Double(tries)) + jitter)
    }
}
