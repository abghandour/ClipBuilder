import Foundation
import Testing
@testable import Clip_Builder

/// Nano step 4: languages switched off leave Generate, its menu and the preview.
@Suite("Nano language pick")
struct NanoLanguagePickTests {
    @Test func switchingOffAndOnKeepsTheRecipeOrder() {
        let all = NanoLanguagePick.all(dubs: ["en", "es"])
        #expect(all == [.native, .dub("en"), .dub("es")])
        var skipped = NanoLanguagePick.toggled(.native, in: [])
        skipped = NanoLanguagePick.toggled(.dub("EN"), in: skipped)
        #expect(NanoLanguagePick.selected(all, skipped: skipped) == [.dub("es")])
        skipped = NanoLanguagePick.toggled(.dub("en"), in: skipped)
        #expect(NanoLanguagePick.selected(all, skipped: skipped) == [.dub("en"), .dub("es")])
        skipped = NanoLanguagePick.toggled(.dub("en"), in: NanoLanguagePick.toggled(.dub("es"), in: skipped))
        #expect(NanoLanguagePick.selected(all, skipped: skipped).isEmpty)
    }

    /// Step 3's list: the last language on cannot be switched off or taken out.
    @Test func theLastLanguageStaysOn() {
        func rows(_ skipped: Set<String>) -> [NanoLanguagePick.Row] {
            NanoLanguagePick.rows(recipe: ["en"], followsProject: false, added: ["es"], offered: ["en", "es"], spoken: ["pt"], skipped: skipped)
        }
        #expect(NanoLanguagePick.canSwitch(.native, in: rows([])))
        let one = rows([NanoLanguagePick.key(.native), NanoLanguagePick.key(.dub("en"))])
        #expect(!NanoLanguagePick.canSwitch(.dub("es"), in: one))
        #expect(NanoLanguagePick.canSwitch(.native, in: one) && NanoLanguagePick.canSwitch(.dub("en"), in: one))
    }

    /// What is made already waits for a tick; a changed version does not.
    @Test func aMadeVersionIsMadeOnlyWhenTickedAgain() {
        let picked: [LanguageTarget] = [.native, .dub("en"), .dub("es")]
        #expect(NanoLanguagePick.toMake(picked, made: [], again: []) == picked)
        #expect(NanoLanguagePick.toMake(picked, made: [.native, .dub("es")], again: []) == [.dub("en")])
        #expect(NanoLanguagePick.toMake(picked, made: Set(picked), again: [.dub("es")]) == [.dub("es")])
        #expect(NanoLanguagePick.toMake(picked, made: Set(picked), again: []).isEmpty)
    }

    /// Step 4's lip sync switch is each dub's own, over the recipe's.
    @Test func lipSyncIsSwitchedForEachDub() {
        func options(_ recipe: Bool, _ choices: [String: Bool]) -> WizardOptions {
            var options = WizardOptions()
            options.dubLanguages = ["en-US", "es"]
            options.lipSync = recipe ? true : nil
            return NanoLanguagePick.syncing(choices, options)
        }
        func on(_ options: WizardOptions) -> [Bool] {
            // As each version renders, and as it opens in the Builder.
            let rendered = ["en-US", "es"].map { LanguageTarget.options(options, for: .dub($0), runIncludesDub: true).lipSync == true }
            let opened = ["en-US", "es"].map { NanoLanguagePick.only(.dub($0), options).lipSync == true }
            #expect(rendered == opened && rendered == ["en-US", "es"].map { options.lipSyncs($0) })
            #expect(LanguageTarget.options(options, for: .native, runIncludesDub: true).lipSync == nil && !options.lipSyncs(nil))
            return rendered
        }
        #expect(on(options(true, [:])) == [true, true])
        #expect(on(options(true, ["en": false])) == [false, true])
        #expect(on(options(false, ["es": true])) == [false, true])
        #expect(on(options(true, ["en": false, "es": false])) == [false, false])
        // A language that is not in the reel says nothing.
        #expect(on(options(true, ["fr": false])) == [true, true])
    }

    @Test func theLipSyncSwitchesSurviveSaving() throws {
        var options = WizardOptions()
        options.lipSync = true
        options.lipSyncOff = ["en"]
        let read = try JSONDecoder().decode(WizardOptions.self, from: JSONEncoder().encode(options))
        #expect(read.lipSyncOff == ["en"])
        // A saved take keeps its settings in two halves.
        let halves = try WizardOptions.merge(step1: options.step1,
                                             step2: JSONDecoder().decode(WizardStep2Options.self, from: JSONEncoder().encode(options.step2)))
        #expect(halves.lipSync == true && halves.lipSyncOff == ["en"])
        #expect(!NanoReelLanguages(lipSync: ["en": false]).isEmpty && NanoReelLanguages(lipSync: [:]).isEmpty)
        #expect(try JSONDecoder().decode(NanoReelLanguages.self, from: Data(#"{"added":["es"],"edits":{}}"#.utf8)).lipSync == nil)
    }

    @Test func aDubPreviewShowsTheRememberedWords() {
        let lookup: (String, String) -> String? = { text, code in
            text == "De limpadora a lutadora" && code == "en" ? "From Cleaner to Fighter" : nil
        }
        #expect(NanoLanguagePick.translated("De limpadora a lutadora", into: .dub("en"), lookup: lookup) == "From Cleaner to Fighter")
        #expect(NanoLanguagePick.translated("De limpadora a lutadora", into: .native, lookup: lookup) == "De limpadora a lutadora")
        #expect(NanoLanguagePick.translated("Not translated", into: .dub("en"), lookup: lookup) == "Not translated")
        #expect(NanoLanguagePick.translated(nil, into: .dub("en"), lookup: lookup) == nil)
    }
}
