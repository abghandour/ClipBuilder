import Foundation
import Testing
@testable import Clip_Builder

/// Item 13 of docs/Improvement-List-Plan.md: the Publish window knows the
/// reel's language and the account that language goes to.
@Suite struct PublishLanguageTests {
    @Test func theReelsOwnLanguageWinsOverTheProjects() {
        #expect(PublishLanguage.code(reel: "pt-BR", spoken: ["en-US"]) == "pt")
        #expect(PublishLanguage.code(reel: "", spoken: ["pt-BR", "pt"]) == "pt")
        #expect(PublishLanguage.code(reel: nil, spoken: ["pt-BR", "en-US"]) == nil)
        #expect(PublishLanguage.code(reel: nil, spoken: []) == nil)
    }

    @Test func theLabelSaysWhenTheVoiceIsDubbed() {
        #expect(PublishLanguage.label(code: "en", dubbed: true) == "English · Dubbed")
        #expect(PublishLanguage.label(code: "pt", dubbed: false) == "Portuguese")
        #expect(PublishLanguage.label(code: nil, dubbed: true) == nil)
    }

    @Test func aRememberedAccountThatIsGoneIsNotUsed() {
        #expect(PublishLanguage.account(for: "en", remembered: ["en": "Peace_EN"], accounts: ["peace_en", "peace"]) == "peace_en")
        #expect(PublishLanguage.account(for: "en", remembered: ["en": "gone"], accounts: ["peace"]) == nil)
        #expect(PublishLanguage.account(for: nil, remembered: ["en": "peace"], accounts: ["peace"]) == nil)
    }

    @Test func theWrongAccountIsPointedOut() {
        let accounts = ["peace_en", "peace"], remembered = ["en": "peace_en", "pt": "peace"]
        #expect(PublishLanguage.warning(code: "en", chosen: "peace_en", remembered: remembered, accounts: accounts) == nil)
        #expect(PublishLanguage.warning(code: "en", chosen: "peace", remembered: remembered, accounts: accounts)
                == "Your English reels usually go to @peace_en. This one goes to @peace.")
        #expect(PublishLanguage.warning(code: "es", chosen: "peace", remembered: remembered, accounts: accounts)
                == "This reel is in Spanish, and @peace is where your Portuguese reels go.")
        // One account takes every language: nothing to warn about.
        #expect(PublishLanguage.warning(code: "es", chosen: "peace", remembered: ["pt": "peace"], accounts: ["peace"]) == nil)
    }

    @Test func oldProfilesOpenWithoutTheNewField() throws {
        var profile = Fixtures.brand()
        profile.instagramAccountByLanguage = ["en": "peace_en"]
        let data = try JSONEncoder().encode(profile)
        #expect(try JSONDecoder().decode(BrandProfile.self, from: data).instagramAccountByLanguage == ["en": "peace_en"])
        var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["instagram_account_by_language"] = nil
        #expect(try JSONDecoder().decode(BrandProfile.self, from: JSONSerialization.data(withJSONObject: old)).instagramAccountByLanguage == nil)
    }
}
