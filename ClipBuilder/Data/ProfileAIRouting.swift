import Foundation

/// A profile's shared recommendation. Provider settings stay on each Mac.
nonisolated struct ProfileAIRouting: Codable, Sendable, Hashable {
    var tasks: [String: String] = [:]
    var taskModels: [String: String] = [:]
    /// The voice and lip sync models everyone on the team uses, so the same
    /// line is the same paid voice on every Mac. Nil: each Mac its own.
    var dub: TeamDubModels?

    init(tasks: [String: String] = [:], taskModels: [String: String] = [:]) {
        self.tasks = tasks
        self.taskModels = taskModels
    }

    enum CodingKeys: String, CodingKey {
        case tasks, dub
        case taskModels = "task_models"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tasks = try container.decodeIfPresent([String: String].self, forKey: .tasks) ?? [:]
        taskModels = try container.decodeIfPresent([String: String].self, forKey: .taskModels) ?? [:]
        dub = try container.decodeIfPresent(TeamDubModels.self, forKey: .dub)
    }
}

/// What makes a voice or a lip sync another one: its model and how it speaks.
/// Keys and speed (`concurrency`) stay on each Mac.
nonisolated struct TeamDubModels: Codable, Sendable, Hashable {
    var model: String?
    var stability: Double?
    var similarity: Double?
    var lipSync: String?

    static let note = "The whole team uses this model, so a voice or lip sync one of you paid for is never bought again."

    init() {}

    init(_ ai: AIConfig) {
        let voice = ai.elevenLabs ?? ElevenLabsSettings()
        model = voice.model
        stability = voice.stability
        similarity = voice.similarity
        lipSync = (ai.lipSync ?? LipSyncSettings()).model
    }

    /// This Mac's settings with the team's choice in them.
    func applied(to ai: AIConfig) -> AIConfig {
        var result = ai
        var voice = ai.elevenLabs ?? ElevenLabsSettings()
        if let model { voice.model = model }
        if let stability { voice.stability = stability }
        if let similarity { voice.similarity = similarity }
        if voice != ai.elevenLabs ?? ElevenLabsSettings() { result.elevenLabs = voice }
        // A model this build doesn't know is left to the newer app.
        if let lipSync, LipSync.Model(rawValue: lipSync) != nil, lipSync != (ai.lipSync ?? LipSyncSettings()).model {
            var sync = ai.lipSync ?? LipSyncSettings()
            sync.model = lipSync
            result.lipSync = sync
        }
        return result
    }
}
