import Foundation

/// Outputs cards for language versions (docs/Talking-Head-Plan.md, 2e):
/// the renders of one `language_group_id` show as one card with a chip per
/// language. A chip picks the version the card's buttons act on. Counts,
/// folders and Drive selection stay per file; only the grid collapses.
nonisolated enum OutputLanguageGroups {
    struct Card: Identifiable, Equatable, Sendable {
        /// The versions in chip order: the original first, then by render order.
        var members: [GeneratedVideoRecord]
        var groupID: String?
        /// The first version shown, which keeps the grid's scroll id.
        var id: Int64 { members[0].id }
        var isGroup: Bool { members.count > 1 }
    }

    /// One card per group, at the place of the group's first video in
    /// `videos` (the grid's sort order); every other video is its own card.
    static func cards(_ videos: [GeneratedVideoRecord]) -> [Card] {
        var members: [String: [GeneratedVideoRecord]] = [:]
        for video in videos {
            guard let group = video.languageGroupID else { continue }
            members[group, default: []].append(video)
        }
        var placed = Set<String>()
        var cards: [Card] = []
        for video in videos {
            guard let group = video.languageGroupID, let all = members[group], all.count > 1 else {
                cards.append(Card(members: [video], groupID: video.languageGroupID))
                continue
            }
            guard placed.insert(group).inserted else { continue }
            cards.append(Card(members: ordered(all), groupID: group))
        }
        return cards
    }

    /// The original first (the version with no dub suffix renders first,
    /// so the lowest id), then the dubs in render order.
    static func ordered(_ versions: [GeneratedVideoRecord]) -> [GeneratedVideoRecord] {
        versions.sorted { $0.id < $1.id }
    }

    /// The version the card's buttons act on: the chosen chip when it is
    /// still in the card, else the first version.
    static func selected(in card: Card, chosen: Int64?) -> GeneratedVideoRecord {
        card.members.first { $0.id == chosen } ?? card.members[0]
    }

    /// "EN", "ES"; "pt-BR" shows "PT": the base code, upper-cased; "?" when
    /// the render did not record a language.
    static func chip(_ video: GeneratedVideoRecord) -> String {
        guard let code = video.language?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else { return "?" }
        return ProjectLanguageResolver.languageCode(code).uppercased()
    }

    /// "Spanish", for help text and labels; nil without a language.
    static func languageName(_ video: GeneratedVideoRecord) -> String? {
        guard let code = video.language?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else { return nil }
        return DubLanguageChoices.languageName(code)
    }

    /// A version's label where siblings sit side by side (Nano's Made here,
    /// the results sheet): its language name, nil outside a language group.
    static func versionLabel(_ video: GeneratedVideoRecord) -> String? {
        guard video.languageGroupID != nil else { return nil }
        return languageName(video) ?? chip(video)
    }

    /// The chosen chip per group, dropping choices whose group or version is gone.
    static func pruned(_ chosen: [String: Int64], cards: [Card]) -> [String: Int64] {
        var live: [String: Set<Int64>] = [:]
        for card in cards where card.isGroup {
            if let group = card.groupID { live[group] = Set(card.members.map(\.id)) }
        }
        return chosen.filter { live[$0.key]?.contains($0.value) == true }
    }
}
