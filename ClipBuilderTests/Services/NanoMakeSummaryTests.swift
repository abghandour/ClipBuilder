import Foundation
import Testing
@testable import Clip_Builder

/// The words above step 4's Generate: what it makes and what it costs.
@Suite("Nano make summary")
struct NanoMakeSummaryTests {
    private typealias Version = NanoMakeSummary.Version
    private let original = Version(name: "Portuguese")
    private let paid = Version(name: "English", isDub: true, lipSyncSeconds: 24)
    private let ready = Version(name: "English", isDub: true, voiceReady: true)

    private func cost(_ versions: [Version], key: Bool = true, engine: DubVoiceEngine = .elevenLabs) -> String? {
        NanoMakeSummary.cost(versions, model: .sync3, hasLipSyncKey: key, engine: engine)
    }

    @Test func theButtonNamesWhatItMakes() {
        #expect(NanoMakeSummary.button([original, paid], queued: false) == "Generate 2 Reels")
        #expect(NanoMakeSummary.button([paid], queued: false) == "Generate English")
        #expect(NanoMakeSummary.button([paid], queued: true) == "Queue English")
        #expect(NanoMakeSummary.button([], queued: false) == "Generate")
        #expect(NanoMakeSummary.headline([paid]) == "Makes 1 reel")
        #expect(NanoMakeSummary.headline([original, paid]) == "Makes 2 reels")
    }

    @Test func nothingToPayIsSaidOnlyWhenItIsTrue() {
        #expect(cost([original, paid]) == "Lip sync \(LipSync.estimateLabel(seconds: 24, model: .sync3))")
        #expect(cost([original, ready]) == "Nothing to pay")
        #expect(cost([original]) == nil)
        // New words still use ElevenLabs credits, with or without a Sync Labs key.
        #expect(cost([paid], key: false) == nil)
        #expect(cost([paid], key: false, engine: .mac) == "Nothing to pay")
        #expect(NanoMakeSummary.detail([original, paid], anyMade: false, engine: .elevenLabs)
            == "Portuguese and English, saved to Exports. New dub words use your ElevenLabs credits.")
        #expect(NanoMakeSummary.detail([original, ready], anyMade: false, engine: .elevenLabs) == "Portuguese and English, saved to Exports.")
        #expect(NanoMakeSummary.detail([], anyMade: true, engine: .mac).hasPrefix("Already made."))
        #expect(NanoMakeSummary.detail([], anyMade: false, engine: .mac) == "Tick at least one version.")
    }

    /// The recipe's length is a target, not this reel's length.
    @Test func theStyleLeavesOutWhatTheVersionsSay() {
        let style = NanoMakeSummary.style([
            .init(label: "Layout", value: "9:16, Speaker-focus framing"), .init(label: "Length", value: "About 13 s"),
            .init(label: "Captions", value: "PG Preferred"), .init(label: "Title", value: "On"), .init(label: "Name tags", value: "None"),
            .init(label: "Music", value: "None"), .init(label: "Lip sync", value: "Off"),
        ])
        #expect(style.on == "9:16, Speaker-focus framing · Captions: PG Preferred")
        #expect(style.off == "Off: name tags, music")
    }
}
