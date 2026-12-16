import Foundation
import Testing
@testable import Clip_Builder

struct OutputLanguageGroupsTests {
    private func video(_ id: Int64, group: String? = nil, language: String? = nil) -> GeneratedVideoRecord {
        var record = Fixtures.generatedVideo(id: id)
        record.languageGroupID = group
        record.language = language
        return record
    }

    @Test func aGroupIsOneCardAtItsFirstPlace() {
        // Newest first, as the grid sorts: the dubs came after the original.
        let videos = [video(9), video(8, group: "g", language: "ar"), video(7, group: "g", language: "es"),
                      video(5), video(6, group: "g", language: "en-US")]
        let cards = OutputLanguageGroups.cards(videos)
        #expect(cards.map(\.id) == [9, 6, 5])
        #expect(cards[1].members.map(\.id) == [6, 7, 8])
        #expect(cards[1].members.map(OutputLanguageGroups.chip) == ["EN", "ES", "AR"])
        #expect(cards[1].isGroup)
        #expect(!cards[0].isGroup)
    }

    @Test func aGroupWithOneVersionLeftIsAPlainCard() {
        let cards = OutputLanguageGroups.cards([video(3, group: "g", language: "es"), video(2)])
        #expect(cards.count == 2)
        #expect(!cards[0].isGroup)
    }

    @Test func theChosenChipPicksTheVersion() {
        let card = OutputLanguageGroups.cards([video(1, group: "g", language: "en"), video(2, group: "g", language: "es")])[0]
        #expect(OutputLanguageGroups.selected(in: card, chosen: nil).id == 1)
        #expect(OutputLanguageGroups.selected(in: card, chosen: 2).id == 2)
        // A deleted version falls back to the first.
        #expect(OutputLanguageGroups.selected(in: card, chosen: 99).id == 1)
    }

    @Test func pruningDropsGoneChoices() {
        let cards = OutputLanguageGroups.cards([video(1, group: "g", language: "en"), video(2, group: "g", language: "es")])
        let chosen: [String: Int64] = ["g": 2, "old": 5]
        #expect(OutputLanguageGroups.pruned(chosen, cards: cards) == ["g": 2])
        #expect(OutputLanguageGroups.pruned(["g": 7], cards: cards).isEmpty)
    }

    @Test func labelsOnlyInsideAGroup() {
        #expect(OutputLanguageGroups.versionLabel(video(1, language: "es")) == nil)
        #expect(OutputLanguageGroups.versionLabel(video(1, group: "g", language: "es")) != nil)
        #expect(OutputLanguageGroups.chip(video(1, group: "g")) == "?")
    }
}
