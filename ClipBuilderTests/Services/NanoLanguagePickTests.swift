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

    @Test func theMenuLeavesOutTheOriginalWhenItIsOff() {
        #expect(GenerateLanguageMenu.targets(dubLanguages: ["en"], includesOriginal: false) == [.dub("en")])
        #expect(GenerateLanguageMenu.targets(dubLanguages: ["en"]) == [.native, .dub("en")])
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
