import Foundation

/// What Generate is about to make and what it costs, in the words above its
/// button in step 4. Pure.
nonisolated enum NanoMakeSummary {
    struct Version: Equatable, Sendable {
        var name: String
        var isDub = false
        /// Seconds of lip sync still to pay for; 0 when it is off.
        var lipSyncSeconds = 0.0
        /// Its words are already said by its voices.
        var voiceReady = false
    }

    /// The button. `queued`: another reel is being made, this one waits.
    static func button(_ versions: [Version], queued: Bool) -> String {
        let verb = queued ? "Queue" : "Generate"
        return switch versions.count {
        case 0: verb
        case 1: "\(verb) \(versions[0].name)"
        default: "\(verb) \(versions.count) Reels"
        }
    }

    static func headline(_ versions: [Version]) -> String {
        versions.isEmpty ? "Nothing to make" : "Makes \(versions.count) reel\(versions.count == 1 ? "" : "s")"
    }

    /// Nil when there is no dub, or when only the voices cost something:
    /// `detail` says that.
    static func cost(_ versions: [Version], model: LipSync.Model, hasLipSyncKey: Bool, engine: DubVoiceEngine) -> String? {
        guard versions.contains(where: \.isDub) else { return nil }
        let seconds = versions.reduce(0) { $0 + $1.lipSyncSeconds }
        if hasLipSyncKey, seconds >= 0.05 { return "Lip sync \(LipSync.estimateLabel(seconds: seconds, model: model))" }
        return usesCredits(versions, engine: engine) ? nil : "Nothing to pay"
    }

    static func detail(_ versions: [Version], anyMade: Bool, engine: DubVoiceEngine) -> String {
        guard !versions.isEmpty else {
            return anyMade ? "Already made. Tick a version to make it once more." : "Tick at least one version."
        }
        let names = versions.map(\.name).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        return "\(names), saved to Exports." + (usesCredits(versions, engine: engine) ? " New dub words use your ElevenLabs credits." : "")
    }

    private static func usesCredits(_ versions: [Version], engine: DubVoiceEngine) -> Bool {
        engine == .elevenLabs && versions.contains { $0.isDub && !$0.voiceReady }
    }

    static func voice(ready: Bool, engine: DubVoiceEngine) -> String {
        if ready { return "Ready, no new cost" }
        return switch engine {
        case .elevenLabs: "ElevenLabs, uses your credits"
        case .siri: "Siri voices, free"
        case .mac: "Mac voices, free"
        }
    }

    /// The recipe in two lines: what it sets, and what it leaves off.
    static func style(_ rows: [NanoRecipeSummary.Row]) -> (on: String, off: String?) {
        // Each version says these itself; the reel is as long as its passages.
        let rows = rows.filter { !["Title", "Languages", "Lip sync", "Length"].contains($0.label) }
        let on = rows.filter { $0.value != "None" }.map { $0.label == "Layout" ? $0.value : "\($0.label): \($0.value)" }
        let off = rows.filter { $0.value == "None" }.map { $0.label.lowercased() }
        return (on.joined(separator: " · "), off.isEmpty ? nil : "Off: " + off.joined(separator: ", "))
    }
}
