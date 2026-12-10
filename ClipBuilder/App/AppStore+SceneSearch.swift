import Foundation

extension AppStore {
    /// Starts an AI scene search: the model reads each candidate's story,
    /// tags and people, and the matches filter the Scenes grid, best first.
    /// Runs on the search task's AI routing.
    func startSceneSearch(query: String, candidates: [SceneRecord], context: SceneSearchContext) {
        jobs.start(.sceneSearch, title: "Scene Search — \(query)",
                   project: activeProject, profileGeneration: profileGeneration) { log in
            let result = try await self.findScenes(matching: query, in: candidates, provider: nil, model: nil, log: log)
            guard !result.value.isEmpty else {
                throw AppJobEmptyResult(message: "No scenes match that — try describing what's visible, or name the people involved.")
            }
            return .sceneSearch(query: query, ids: result.value, provenance: result.provenance, context: context)
        }
    }
}
