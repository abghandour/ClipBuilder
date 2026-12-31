import Foundation
import Testing
@testable import Clip_Builder

struct DubSynthesizerTests {
    @Test func cacheIdentityIncludesLanguageVoiceRateAndExactText() throws {
        let name = try DubSynthesizer.cacheName(language: "pt-BR", voice: "voice", rate: 1, text: "Olá")
        #expect(name.count == 68 && name.hasSuffix(".caf"))
        #expect(try DubSynthesizer.cacheName(language: "pt-BR", voice: "voice", rate: 1, text: "Olá") == name)
        #expect(try DubSynthesizer.cacheName(language: "pt-PT", voice: "voice", rate: 1, text: "Olá") != name)
        #expect(try DubSynthesizer.cacheName(language: "pt-BR", voice: "other", rate: 1, text: "Olá") != name)
        #expect(try DubSynthesizer.cacheName(language: "pt-BR", voice: "voice", rate: 1.2, text: "Olá") != name)
        #expect(try DubSynthesizer.cacheName(language: "pt-BR", voice: "voice", rate: 1, text: "Olá!") != name)
    }

    @Test("Mac voice writes a reusable CAF and restores a cleared cache",
          .enabled(if: !DubSynthesizer.installedVoices(language: "pt-BR").isEmpty,
                   "No Portuguese (Brazil) Mac voice is installed."))
    func speechSmoke() async throws {
        let temp = try TempDirectory()
        let synthesizer = DubSynthesizer(directory: temp.url)
        let voice = try #require(DubSynthesizer.installedVoices(language: "pt-BR").first)
        let text = "Olá, este é um teste de tradução para português."
        let url = try await synthesizer.synthesize(text: text, voice: voice.identifier, rate: 1)
        #expect(FileManager.default.fileExists(atPath: url.path))
        let duration = try await synthesizer.duration(of: url)
        #expect(duration > 0.5 && duration < 30)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let again = try await synthesizer.synthesize(text: text, voice: voice.identifier, rate: 1)
        #expect(url == again)
        #expect(try FileManager.default.attributesOfItem(atPath: again.path)[.modificationDate] as? Date
            == attributes[.modificationDate] as? Date)
        try FileManager.default.removeItem(at: url)
        let line = DubLine(clipUID: UUID(), speakerKey: "unknown", voice: voice.identifier, text: text,
            sourceStart: 0, sourceEnd: duration, start: 1, duration: duration, audio: url.lastPathComponent)
        let restored = try await synthesizer.restoringAudio(lines: [line])
        #expect(restored.first?.audio == url.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect((restored.first?.duration ?? 0) > 0.5)
    }

    /// 1.2 times as fast is just that. A voice a lip sync was paid for stays as the Mac sped it up.
    @Test(.enabled(if: FFmpeg.isAvailable && !DubSynthesizer.installedVoices(language: "en-US").isEmpty))
    func macVoicesAreSpedUpByWhatIsAsked() async throws {
        let temp = try TempDirectory()
        let takes = temp.url.appendingPathComponent("lip-sync", isDirectory: true)
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
        let synthesizer = DubSynthesizer(directory: temp.url, lipSyncs: takes)
        let voices = DubSynthesizer.installedVoices(language: "en-US")
        let voice = try #require(voices.first { $0.name == "Samantha" } ?? voices.first)
        let text = "And when I say stopped, I mean sitting down or standing up, because I was living at my limit."
        let plain = try await synthesizer.synthesize(text: text, voice: voice.identifier, rate: 1)
        let fast = try await synthesizer.synthesize(text: text, voice: voice.identifier, rate: 1.2)
        let whole = try await synthesizer.duration(of: plain), sped = try await synthesizer.duration(of: fast)
        #expect(abs(whole / sped - 1.2) < 0.03)

        let old = try DubSynthesizer.cacheName(language: voice.language, voice: voice.identifier, rate: 1.2, text: text)
        #expect(fast.lastPathComponent != old)
        try LipSyncTakes.write(.init(key: "paid", sourcePath: "/a.mov", sourceStart: 0, sourceEnd: 5, model: "sync-3", created: Date(),
                                     cues: [.init(audio: old, offset: 0, stretch: 1)]), in: takes)
        try Data([0]).write(to: LipSyncTakes.video("paid", in: takes))
        #expect(try await synthesizer.synthesize(text: text, voice: voice.identifier, rate: 1.2).lastPathComponent == old)
    }
}
