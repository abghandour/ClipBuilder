import Foundation
import Testing
@testable import Clip_Builder

@MainActor
@Suite("Lip sync key check")
struct LipSyncKeyCheckTests {
    private final class Runs { var count = 0 }

    private func makeStore() -> AppStore {
        let profile = Fixtures.brand()
        let settings = AppSettings()
        return AppStore(settings: settings, profiles: [profile], active: profile,
                        ai: AIService(config: settings.ai))
    }

    @Test func aKeyOrAnUnreadableKeychainGoesOn() async throws {
        let store = makeStore()
        let runs = Runs()
        for state in [true, nil] as [Bool?] {
            store.checkLipSyncKey(panel: .nano, keyState: { state }) { runs.count += 1 }
            await store.generateCheckTask?.value
        }
        #expect(runs.count == 2)
        #expect(store.lipSyncKeyPrompt == nil)
    }

    @Test func noKeyAsksAndGenerateAnywayRunsOnce() async throws {
        let store = makeStore()
        let runs = Runs()
        store.checkLipSyncKey(panel: .nano, keyState: { false }) { runs.count += 1 }
        await store.generateCheckTask?.value
        let prompt = try #require(store.lipSyncKeyPrompt)
        #expect(runs.count == 0 && store.holdsGenerate(.nano) && !store.holdsGenerate(.sources))
        store.proceedWithoutLipSyncKey(prompt)
        let first = store.generateCheckTask
        // Generate again while the alert closes does nothing.
        store.checkLipSyncKey(panel: .nano, keyState: { false }) { runs.count += 1 }
        await first?.value
        #expect(runs.count == 1 && store.lipSyncKeyPrompt == nil && !store.holdsGenerate(.nano))
    }

    @Test func leavingTheStepDropsTheAlertAndTheRun() async throws {
        let store = makeStore()
        let runs = Runs()
        store.checkLipSyncKey(panel: .nano, keyState: { false }) { runs.count += 1 }
        await store.generateCheckTask?.value
        let prompt = try #require(store.lipSyncKeyPrompt)
        store.cancelGenerateCheck(panels: [.sources])
        #expect(store.lipSyncKeyPrompt != nil)
        store.cancelGenerateCheck(panels: [.nano])
        #expect(store.lipSyncKeyPrompt == nil)
        store.proceedWithoutLipSyncKey(prompt)
        let task = store.generateCheckTask
        store.cancelGenerateCheck(panels: [.nano])
        await task?.value
        #expect(runs.count == 0)
    }
}
