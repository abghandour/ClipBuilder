import Foundation
import Observation

/// Overlay words being written from the footage, for the fields that show them.
@Observable
final class OverlayWordsModel {
    var running: Set<OverlayWords.Key> = []
    /// Asked this session and nothing usable came back; only the button asks again.
    var failed: Set<OverlayWords.Key> = []
    /// Bumped when words are remembered.
    var revision = 0
}

extension AppStore {
    /// The words for a loaded recipe's overlay, written from what the run's
    /// footage says about itself. Nil when there is no footage, nothing
    /// usable comes back, or the call fails; the overlay then keeps the
    /// words it shows.
    /// `hints` are words typed before; `slotHints` what the design says each
    /// slot should hold (nil reads them from the template).
    func inferOverlayTexts(template: String, design: [String], hints: [String], slotHints: [String?]? = nil,
                           videoIDs: Set<Int64>) async -> [String]? {
        guard let database else { return nil }
        let generation = profileGeneration
        let key = OverlayWords.Key(profile: activeProfile.profileName, template: template, design: design, videoIDs: videoIDs)
        let texts = await OverlayWords.infer(template: template, design: design, hints: hints, slotHints: slotHints,
            videos: videos.filter { videoIDs.contains($0.id) }, database: database, ai: ai)
        if let texts, generation == profileGeneration {
            OverlayWords.remember(texts, for: key)
            overlayWords.revision += 1
        }
        return texts
    }

    /// Writes a design's words from the videos and remembers them. One call
    /// per design and video at a time; it outlives the view that asked.
    @discardableResult
    func fillOverlayWords(_ key: OverlayWords.Key, hints: [String] = [], slotHints: [String?]? = nil,
                          ranges: [Int64: [ClosedRange<Double>]] = [:], direction: String? = nil) async -> [String]? {
        guard let database, key.profile == activeProfile.profileName, !overlayWords.running.contains(key) else { return nil }
        let generation = profileGeneration
        let sources = videos.filter { key.videoIDs.contains($0.id) }
        // The videos may still be loading; that is not an answer.
        guard !sources.isEmpty else { return nil }
        let ai = ai
        overlayWords.running.insert(key)
        overlayWords.failed.remove(key)
        let texts = await Task {
            await OverlayWords.infer(template: key.template, design: key.design, hints: hints, slotHints: slotHints,
                                     videos: sources, ranges: ranges, direction: direction, database: database, ai: ai)
        }.value
        overlayWords.running.remove(key)
        guard generation == profileGeneration else { return nil }
        if let texts {
            OverlayWords.remember(texts, for: key)
            overlayWords.revision += 1
        } else {
            overlayWords.failed.insert(key)
        }
        return texts
    }
}
