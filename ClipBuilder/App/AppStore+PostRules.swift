import Foundation

/// Reads the rules in the profile's best posts, as a background job.
extension AppStore {
    var activePostRules: [String] { PostRules.active(activeProfile.postRules, isOff: activeProfile.postRulesOff) }

    var isFindingPostRules: Bool { jobs.latest(.soundbites, subjectID: Self.postRulesJobID)?.status == .running }
    var postRulesProblem: String? {
        if case .failed(let message)? = jobs.latest(.soundbites, subjectID: Self.postRulesJobID)?.status { return message }
        return nil
    }

    private static let postRulesJobID = "post-rules"

    func findPostRules() {
        guard !isFindingPostRules else { return }
        let generation = profileGeneration
        jobs.start(.soundbites, title: "Learn from your best posts", project: nil, profileGeneration: generation,
                   subjectID: Self.postRulesJobID, reportsFailure: false) { [weak self] log in
            guard let self, let database = self.database else { return nil }
            var media: [IGMediaRecord] = []
            for account in self.shownInstagramAccounts(try await database.fetchIGAccounts()) where account.isOwn { media += try await database.fetchIGMedia(accountID: account.id) }
            let scored = PostRules.scored(PostRules.posts(media))
            guard scored.count >= PostRules.fewest else {
                throw AIError.notConfigured("This needs \(PostRules.fewest) of your own Instagram reels with their views. There are \(scored.count). Refresh Instagram › Posts first.")
            }
            log("Comparing \(scored.count) posts")
            let (best, weak) = PostRules.compared(scored)
            let reply = try await self.ai.call(prompt: PostRules.prompt(best: best, weak: weak), task: .distill, timeout: 240, log: log)
            let rules = PostRules.parse(reply.text, best: best)
            guard !rules.isEmpty else { throw AIError.unusableResponse("The best posts have nothing clear in common yet.") }
            guard generation == self.profileGeneration else { return nil }
            self.activeProfile.postRules = PostRules.refreshed(self.activeProfile.postRules ?? [], with: rules)
            self.saveActiveProfile()
            log("Found \(rules.count) rule\(rules.count == 1 ? "" : "s")")
            return nil
        }
    }
}
