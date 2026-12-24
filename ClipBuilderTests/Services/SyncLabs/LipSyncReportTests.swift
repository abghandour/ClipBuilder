import Foundation
import Testing
@testable import Clip_Builder

@Suite("Lip sync report")
struct LipSyncReportTests {
    private struct Locked: LocalizedError { var errorDescription: String? { "The keychain is locked." } }

    @Test func warnsOnlyWhenSomethingIsMissing() {
        #expect(LipSyncReport(clips: 3, synced: 3).warning == nil)
        #expect(LipSyncReport(clips: 3, synced: 2, reason: "Busy").detail == "Lip sync on 2 of 3 clips. Busy")
        #expect(LipSyncReport(clips: 3, synced: 0, reason: LipSyncReport.missingKey).warning == "Made without lip sync")
        #expect(LipSyncReport(clips: 0, synced: 0).warning == "Made without lip sync")
    }

    @Test func reportsSavedBeforeItStillDecode() throws {
        let old = #"{"score":90,"verdict":"publishable","checks":[],"warnings":[],"failures":[]}"#
        var report = try JSONDecoder().decode(ReelQualityReport.self, from: Data(old.utf8))
        #expect(report.lipSync == nil)
        report.lipSync = LipSyncReport(clips: 2, synced: 1, reason: "Busy")
        #expect(try JSONDecoder().decode(ReelQualityReport.self, from: JSONEncoder().encode(report)) == report)
    }

    @Test func aMissingKeyAndALockedKeychainSayWhy() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lipsync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let request = LipSyncTakes.Request(sourcePath: "/v/a.mp4", sourceStart: 0, sourceEnd: 5,
                                           cues: [.init(audio: "a", offset: 0, stretch: 1)])
        var service = LipSyncService()
        service.fingerprint = { _ in "f" }
        service.key = { nil }
        let none = try await service.takes(for: [request], model: .sync3, scratch: folder, directory: folder)
        #expect(none.takes.isEmpty && none.problem == LipSyncReport.missingKey)
        service.key = { throw Locked() }
        let locked = try await service.takes(for: [request], model: .sync3, scratch: folder, directory: folder)
        #expect(locked.takes.isEmpty && locked.problem == "The keychain is locked.")
    }

    @Test func nanoTakesLipSyncFromTheRecipeForEachDub() {
        let profile = Fixtures.brand()
        func options(lipSync: Bool) -> WizardOptions {
            let recipe = VideoRecipe(name: "Talk", settings: [
                "dub": .bool(true), "dubLanguage": .string("es"), "dubLanguages": .array([.string("es")]),
                WizardPresetBridge.dubLanguagesFromKey: .string(LanguageTarget.fromProject), "lipSync": .bool(lipSync),
            ])
            let nano = NanoSettings.plain(profile: profile).applying(recipe, profile: profile)
            return LanguageTarget.resolvingProjectDubs(nano.options(profile: profile, conversational: true),
                                                       project: ProjectLanguages(dub: ["en-US"]), spoken: ["pt-BR"])
        }
        let on = options(lipSync: true)
        #expect(on.effectiveDubLanguages == ["en-US"])
        #expect(LanguageTarget.options(on, for: .dub("en-US"), runIncludesDub: true).lipSync == true)
        #expect(LanguageTarget.options(on, for: .native, runIncludesDub: true).lipSync == nil)
        #expect(options(lipSync: false).lipSync != true)
    }

    @Test func theRowNamesTheModelAndTheCost() {
        #expect(NanoLipSync.value(reelSeconds: 41, dubs: 1, model: .sync3) == "Sync 3, about $5.45")
        #expect(NanoLipSync.value(reelSeconds: 30, dubs: 2, model: .standard) == "Lipsync 2, about $3.00")
        #expect(NanoLipSync.caption(reelSeconds: 30, dubs: 2).hasPrefix("For 2 dubs of 30 seconds"))
    }

    @Test func theSummarySaysLipSyncOnlyForARecipeThatDubs() {
        func value(_ settings: [String: JSONSetting], projectDubs: [String] = []) -> String? {
            NanoRecipeSummary.rows(settings, spokenLanguage: "pt-BR", projectDubs: projectDubs, lipSyncModel: .sync3)
                .first { $0.label == "Lip sync" }?.value
        }
        let fixed: [String: JSONSetting] = ["dub": .bool(true), "dubLanguage": .string("en-US")]
        #expect(value(fixed) == "Off")
        #expect(value(fixed.merging(["lipSync": .bool(true)]) { $1 }) == "On, with Sync 3")
        // The spoken language is never dubbed, so nothing is synced.
        #expect(value(["dub": .bool(true), "dubLanguage": .string("pt-BR"), "lipSync": .bool(true)]) == nil)
        #expect(value(["lipSync": .bool(true)]) == nil)
        let project = fixed.merging([WizardPresetBridge.dubLanguagesFromKey: .string(LanguageTarget.fromProject)]) { $1 }
        #expect(value(project) == nil)
        #expect(value(project, projectDubs: ["en-US"]) == "Off")
    }
}
