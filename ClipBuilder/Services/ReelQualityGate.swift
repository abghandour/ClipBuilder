import Foundation

/// A deterministic release gate for Wizard renders. It deliberately avoids
/// asking another model to judge its own work: factual, framing and source
/// quality signals are already available from analysis and the final file.
nonisolated struct ReelQualityReport: Codable, Sendable, Hashable {
    enum Verdict: String, Codable, Sendable {
        case publishable
        case reviewRequired = "review_required"
        case blocked
    }

    var score: Int
    var verdict: Verdict
    var checks: [String]
    var warnings: [String]
    var failures: [String]
    /// What a reel asked for lip sync got; nil when it was not asked for.
    var lipSync: LipSyncReport? = nil
    /// `ReelPart`s the reel was made without; strings, so a newer app's do not
    /// make the report unreadable.
    var missing: [String]? = nil

    /// The one thing worth a look before posting, in a few words; nil when
    /// there is none. The score is the planner's own and is not shown: one
    /// rule about the opening scene gave four reels in five the same number.
    /// Lip sync has a line of its own (`LipSyncReport.warning`).
    var note: String? {
        if verdict == .blocked || !failures.isEmpty { return "Can't be posted: the video file is not usable" }
        if let missing = ReelPart.warning(missing ?? []) { return missing }
        for warning in warnings {
            if warning.contains("low-quality footage") { return "Some clips have a poor picture" }
            if warning.contains("may crop") { return "Wide clips may cut people off" }
            if warning.contains("buttons and description") { return "Text may sit under the app's buttons" }
        }
        return nil
    }

    /// The rule nearly every reel fails: a remark for the planner, not a flag.
    static func isOpeningRule(_ warning: String) -> Bool { warning.hasPrefix("Opening clip is not tagged") }

    /// For the log of a run.
    var logSummary: String { "plan score \(score)/100, \(verdict.rawValue.replacingOccurrences(of: "_", with: " "))" }

    /// Every remark in full, for a tooltip and the details window.
    var details: [String] { failures + [ReelPart.warning(missing ?? [])].compactMap { $0 } + warnings }
}

nonisolated enum ReelQualityGate {
    /// Safe, repeatable checks that can run on every render. A report does
    /// not claim that a reel will perform well; it prevents clearly weak or
    /// technically invalid output from being silently published.
    static func evaluate(plan: WizardPlan, scenes: [Int64: SceneRecord],
                         output: URL, duration: Double, options: WizardOptions) -> ReelQualityReport {
        var report = evaluatePlan(plan, scenes: scenes, options: options)
        if FileManager.default.fileExists(atPath: output.path), duration >= 3, duration <= 900 {
            report.checks.insert("Playable vertical reel duration: \(String(format: "%.1f", duration))s", at: 0)
        } else {
            report.failures.append("Rendered file is missing, empty, or outside Instagram's supported reel duration.")
            report.verdict = .blocked
        }
        return report
    }

    /// The scene-based half of the gate, runnable on a plan BEFORE any
    /// rendering — the wizard uses it to re-plan a weak reel instead of
    /// discovering the weakness after the render.
    static func evaluatePlan(_ plan: WizardPlan, scenes: [Int64: SceneRecord],
                             options: WizardOptions) -> ReelQualityReport {
        var score = 100
        var checks: [String] = []
        var warnings: [String] = []
        var failures: [String] = []

        guard let hook = plan.clips.first, let hookScene = scenes[hook.sceneID] else {
            failures.append("No verified opening clip was produced.")
            return ReelQualityReport(score: 0, verdict: .blocked, checks: checks,
                                     warnings: warnings, failures: failures)
        }

        let hookScore = hookScene.score ?? 0
        if hookScore >= 7 || hookScene.tags.contains("highlight") {
            checks.append("Opening uses a high-impact analyzed moment")
        } else {
            score -= 18
            warnings.append("Opening clip is not tagged as a strong highlight; review the first 1–2 seconds.")
        }

        let selected = plan.clips.compactMap { scenes[$0.sceneID] }
        let lowQuality = selected.filter { $0.tags.contains("low-quality") }
        if !lowQuality.isEmpty {
            score -= min(30, lowQuality.count * 10)
            warnings.append("\(lowQuality.count) selected clip(s) were analyzed as low-quality footage.")
        } else {
            checks.append("No selected source range is marked low-quality")
        }
        let riskyWide = selected.filter { $0.wide && $0.tags.contains("portrait-fit:poor") }
        let unframedRiskyWide = riskyWide.filter { $0.centerStagePath == nil }
        if !unframedRiskyWide.isEmpty {
            score -= min(20, unframedRiskyWide.count * 8)
            warnings.append("\(unframedRiskyWide.count) wide clip(s) have no saved 9:16 framing and may crop fighters out; reframe or replace them.")
        } else if !riskyWide.isEmpty {
            checks.append("Risky wide framing is covered by saved scene framing")
        }

        let hasOverlays = options.enableTextOverlays
            && plan.clips.contains { $0.textOverlay != nil || !$0.speakerIntroductions.isEmpty }
        let chrome = options.renderSettings.platformSafeArea
        let covered = PlatformSafeArea.resolve(options.renderSettings)?.platforms ?? []
        if hasOverlays || options.addCaptions {
            if !covered.isEmpty {
                checks.append("Text and captions kept clear of \(covered.map(\.shortLabel).joined(separator: ", ")) buttons and description")
            } else if chrome.isActive {
                checks.append("No chosen platform draws over this canvas")
            } else {
                let exposed = plan.clips.contains {
                    $0.overlayStyle == "lower-third" || $0.overlayPlacement == "bottom" || !$0.speakerIntroductions.isEmpty
                }
                if exposed || options.addCaptions {
                    score -= 8
                    warnings.append("Lower thirds or captions sit where Reels, TikTok and Shorts draw their buttons and description; turn on “Keep clear of platform buttons” in the output settings.")
                }
            }
        }
        if options.addCaptions { checks.append("Spoken captions are burned in") }
        if plan.musicName != nil { checks.append("Music selected with beat-aware cut planning") }
        if plan.clips.contains(where: \.replay) { checks.append("Single payoff replay is present") }

        score = max(0, min(100, score))
        let verdict: ReelQualityReport.Verdict = !failures.isEmpty ? .blocked
            : score >= 85 ? .publishable : .reviewRequired
        return ReelQualityReport(score: score, verdict: verdict, checks: checks,
                                 warnings: warnings, failures: failures)
    }
}

/// Normalized performance, so a small account's great reel can teach the
/// wizard alongside a large account's high-view reel. It intentionally uses
/// only metrics supplied by the official Graph integration.
nonisolated enum ReelPerformance {
    static func score(_ stats: IGStats) -> Double {
        let denominator = Double(max(stats.reach ?? stats.views ?? 0, 1))
        let saves = Double(stats.saves ?? 0) / denominator
        let shares = Double(stats.shares ?? 0) / denominator
        let comments = Double(stats.comments ?? 0) / denominator
        let likes = Double(stats.likes ?? 0) / denominator
        // Weighted toward the actions that indicate durable value/discovery.
        return (saves * 45 + shares * 35 + comments * 12 + likes * 8) * 100
    }

    static func label(_ stats: IGStats, duration: Double) -> String {
        var parts: [String] = [String(format: "%.1f quality score", score(stats))]
        if let reach = stats.reach { parts.append("\(reach.formatted()) reach") }
        if let saves = stats.saves { parts.append("\(saves.formatted()) saves") }
        if let shares = stats.shares { parts.append("\(shares.formatted()) shares") }
        if let watch = stats.avgWatchTime, duration > 0 {
            parts.append(String(format: "%.0f%% avg watch", min(200, watch / duration * 100)))
        }
        return parts.joined(separator: " · ")
    }
}
