import Foundation

/// One thing that works in this profile's posts. The user reads, changes
/// and switches them; Nano's AI follows the ones that are on.
nonisolated struct PostRule: Codable, Identifiable, Hashable, Sendable {
    var id = UUID().uuidString
    var text: String
    /// "6 posts, 2.1× your usual views"; empty for one the user wrote.
    var evidence = ""
    var isOn = true
    /// Written or changed by the user: a new reading of the posts keeps it.
    var isOwn: Bool?
}

/// Rules from the best stored Instagram posts
/// (docs/Improvement-List-Plan.md, item 24). Pure.
nonisolated enum PostRules {
    struct Post: Equatable, Sendable {
        var account: Int64
        var caption: String
        var views: Int
        var saves: Int?
        var shares: Int?
        var watchSeconds: Double?
    }

    struct Scored: Equatable, Sendable {
        var post: Post
        /// Views against the median of its own account.
        var ratio: Double
    }

    /// Fewer say nothing about what works.
    static let fewest = 10
    static let most = 6

    static func posts(_ media: [IGMediaRecord]) -> [Post] {
        media.compactMap { item in
            let stats = item.stats
            let caption = item.caption.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let views = stats.views, views > 0, !caption.isEmpty else { return nil }
            return Post(account: item.accountID, caption: caption, views: views, saves: stats.saves, shares: stats.shares, watchSeconds: stats.avgWatchTime)
        }
    }

    /// Best first. Accounts of different sizes are compared each with itself.
    static func scored(_ posts: [Post]) -> [Scored] {
        Dictionary(grouping: posts, by: \.account).values.flatMap { posts in
            let usual = median(posts.map { Double($0.views) })
            return posts.map { Scored(post: $0, ratio: usual > 0 ? Double($0.views) / usual : 1) }
        }
        .sorted { ($0.ratio, $0.post.caption) > ($1.ratio, $1.post.caption) }
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    /// The best and the weakest posts, a third each and 15 at most.
    static func compared(_ scored: [Scored]) -> (best: [Scored], weak: [Scored]) {
        let count = min(15, max(1, scored.count / 3))
        return (Array(scored.prefix(count)), Array(scored.suffix(min(count, max(0, scored.count - count)))))
    }

    /// The rules as one line of a title's prompt; nil without any.
    static func titleLine(_ rules: [String]) -> String? {
        rules.isEmpty ? nil : "What works for this account, where it fits the passages: " + rules.joined(separator: " ")
    }

    static func prompt(best: [Scored], weak: [Scored]) -> String {
        func line(_ index: Int, _ item: Scored) -> String {
            let caption = item.post.caption.replacingOccurrences(of: "\n", with: " ").prefix(240)
            let watched = item.post.watchSeconds.map { String(format: ", watched %.0f s on average", $0) } ?? ""
            return "\(index + 1). \(String(format: "%.1f", item.ratio))x the usual views\(watched): \(caption)"
        }
        return """
        These are the Instagram reels of one account, with how each did against that account's usual views.

        ## BEST POSTS
        \(best.enumerated().map { line($0.offset, $0.element) }.joined(separator: "\n"))

        ## WEAKEST POSTS
        \(weak.enumerated().map { line($0.offset, $0.element) }.joined(separator: "\n"))

        Write up to \(most) short rules for picking passages and writing titles for the next reels: which subjects, which kind of opening, which style of title. Only what several of the best posts share and the weakest mostly lack. Each rule is one plain English sentence of at most 14 words that says what to do. No rule about hashtags, posting times or numbers you were not given. Fewer rules are right when the posts show little.

        Reply with JSON only: {"rules": [{"rule": "…", "best_posts": [<numbers of the BEST POSTS that show it>]}]}
        """
    }

    /// Rules at least two of the best posts show. What is said about them is
    /// counted here, not taken from the AI.
    static func parse(_ reply: String, best: [Scored]) -> [PostRule] {
        guard let rows = AIResponseParser.jsonObject(from: reply)?["rules"] as? [[String: Any]] else { return [] }
        var seen: Set<String> = []
        return Array(rows.compactMap { row -> PostRule? in
            guard let text = (row["rule"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  seen.insert(text.lowercased()).inserted else { return nil }
            let numbers = Set((row["best_posts"] as? [NSNumber] ?? []).map(\.intValue)).filter { best.indices.contains($0 - 1) }
            guard numbers.count >= 2 else { return nil }
            return PostRule(text: text, evidence: evidence(numbers.map { best[$0 - 1].ratio }))
        }.prefix(most))
    }

    static func evidence(_ ratios: [Double]) -> String {
        "\(ratios.count) posts, \(String(format: "%.1f", median(ratios)))× your usual views"
    }

    /// A new reading replaces the AI's rules. The user's stay, and one
    /// switched off stays off when it comes back.
    static func refreshed(_ old: [PostRule], with new: [PostRule]) -> [PostRule] {
        let own = old.filter { $0.isOwn == true }, off = Set(old.filter { !$0.isOn }.map { $0.text.lowercased() })
        return own + new.filter { rule in !own.contains { $0.text.lowercased() == rule.text.lowercased() } }.map { rule in
            var rule = rule
            if off.contains(rule.text.lowercased()) { rule.isOn = false }
            return rule
        }
    }

    /// The rules the AI gets; empty when switched off.
    static func active(_ rules: [PostRule]?, isOff: Bool?) -> [String] {
        isOff == true ? [] : (rules ?? []).filter { $0.isOn && !$0.text.isEmpty }.map(\.text)
    }

    static func section(_ rules: [String]) -> String {
        rules.isEmpty ? "" : "## WHAT WORKS FOR THIS ACCOUNT\n" + rules.map { "- \($0)" }.joined(separator: "\n")
            + "\nPrefer moments that follow these. They never outweigh what the user asked for.\n\n"
    }

    static func line(_ rules: [PostRule]?, isOff: Bool?) -> String {
        let count = active(rules, isOff: isOff).count
        if (rules ?? []).isEmpty { return "Learn from your best posts" }
        return count == 0 ? "Rules from your best posts are off" : "Uses \(count) rule\(count == 1 ? "" : "s") from your best posts"
    }
}
