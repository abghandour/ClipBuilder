import Foundation

nonisolated struct AnalysisDuplicatePrompt: Identifiable {
    let id = UUID()
    var video: VideoRecord
    var request: AnalysisRequest
    var run: AnalysisRun
    var missingPasses: [String]
    /// The exchanges pass completed but saved no Q&A. Its receipt counts as
    /// complete, while Sources still offers exchanges; the prompt says why.
    var noExchangesFound = false
}

nonisolated enum AnalysisDuplicatePolicy {
    case ask, runAnyway, missingOnly
    /// The Sources missing-steps runs: missing passes only when a matching
    /// batch has some, else a fresh run; never a skip or a prompt.
    case missingElseRun
}
