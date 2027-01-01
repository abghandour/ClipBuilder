import Foundation
import Testing
@testable import Clip_Builder

/// Item 24 of docs/Improvement-List-Plan.md: rules from the best posts.
@Suite struct PostRulesTests {
    private func posts(_ account: Int64, _ views: [Int]) -> [PostRules.Post] {
        views.enumerated().map { .init(account: account, caption: "a\(account)-\($0.offset)", views: $0.element) }
    }

    @Test func accountsAreComparedWithThemselves() {
        let scored = PostRules.scored(posts(1, [100, 200, 1000]) + posts(2, [10, 10, 40]))
        #expect(scored.first?.post.caption == "a1-2" && scored.first?.ratio == 5)
        #expect(scored[1].post.caption == "a2-2" && scored[1].ratio == 4)
    }

    @Test func aPostIsBestOrWeakNeverBoth() {
        let scored = PostRules.scored(posts(1, Array(1...100)))
        let (best, weak) = PostRules.compared(scored)
        #expect(best.count == 15 && weak.count == 15)
        #expect(Set(best.map(\.post.caption)).isDisjoint(with: weak.map(\.post.caption)))
        #expect(PostRules.compared(Array(scored.prefix(1))).weak.isEmpty)
        #expect(PostRules.prompt(best: best, weak: weak).contains("## WEAKEST POSTS"))
    }

    @Test func aRuleNeedsTwoPostsAndItsNumbersAreOurs() {
        let best = PostRules.scored(posts(1, [100, 100, 100, 200, 300])).prefix(2)
        let reply = #"""
        {"rules": [{"rule": "Open with a question", "best_posts": [1, 2, 2, 99]},
                   {"rule": "Only once", "best_posts": [1]},
                   {"rule": "open with a question", "best_posts": [1, 2]}]}
        """#
        let rules = PostRules.parse(reply, best: Array(best))
        #expect(rules.map(\.text) == ["Open with a question"])
        #expect(rules.first?.evidence == "2 posts, 2.5× your usual views")
        #expect(PostRules.parse("nothing", best: Array(best)).isEmpty)
    }

    @Test func learningAgainKeepsWhatTheUserDid() {
        let mine = PostRule(text: "No swearing", isOwn: true)
        let off = PostRule(text: "Short titles", evidence: "x", isOn: false)
        let result = PostRules.refreshed([mine, off, PostRule(text: "Old")], with: [PostRule(text: "short titles"), PostRule(text: "New"), PostRule(text: "no swearing")])
        #expect(result.map(\.text) == ["No swearing", "short titles", "New"])
        #expect(result.map(\.isOn) == [true, false, true])
    }

    @Test func switchedOffRulesNeverReachTheAI() async {
        let rules = [PostRule(text: "One"), PostRule(text: "Two", isOn: false), PostRule(text: "")]
        #expect(PostRules.active(rules, isOff: nil) == ["One"])
        #expect(PostRules.active(rules, isOff: true).isEmpty)
        #expect(PostRules.section([]).isEmpty)
        #expect(PostRules.line(nil, isOff: nil) == "Learn from your best posts")
        #expect(PostRules.line(rules, isOff: nil) == "Uses 1 rule from your best posts")
        let with = SoundbiteFinder.prompt(video: Fixtures.video(), transcript: [], rules: ["Open with a question"])
        #expect(with.contains("WHAT WORKS FOR THIS ACCOUNT") && with.contains("- Open with a question"))
        #expect(!SoundbiteFinder.prompt(video: Fixtures.video(), transcript: []).contains("WHAT WORKS"))
        let moods = await SoundbiteFinder.allMoodsPrompt(video: Fixtures.video(), transcript: [], target: 30, rules: ["Open with a question"])
        #expect(moods.prompt.contains("- Open with a question"))
        #expect(NanoTitleWriting.prompt(footage: [], language: nil, direction: nil, rules: ["Short titles"]).contains("Short titles"))
    }

    @Test func profilesKeepTheRulesAndOldOnesOpen() throws {
        var profile = Fixtures.brand()
        profile.postRules = [PostRule(text: "One", evidence: "e")]
        profile.postRulesOff = true
        let data = try JSONEncoder().encode(profile)
        let read = try JSONDecoder().decode(BrandProfile.self, from: data)
        #expect(read.postRules == profile.postRules && read.postRulesOff == true)
        var old = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["post_rules"] = nil
        old["post_rules_off"] = nil
        #expect(try JSONDecoder().decode(BrandProfile.self, from: JSONSerialization.data(withJSONObject: old)).postRules == nil)
    }
}
