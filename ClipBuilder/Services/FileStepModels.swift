import Foundation

/// The model a user picked when redoing a step of one file. It sticks for
/// that file: the next redo of the step opens on it. Kept on this Mac in
/// user defaults, per profile, by the file's content hash, so renaming or
/// moving the file keeps the choice. See docs/Sources-Inspector-Plan.md.
nonisolated enum FileStepModels {
    /// File hash → step → choice. A choice is a `ModelPicker` tag
    /// ("provider|model") or, for the transcript, a `TranscriptionEngine` id.
    typealias Choices = [String: [String: String]]

    static func defaultsKey(profile: String) -> String { "sources.stepModels." + profile }

    static func choice(_ kind: FileStepSummary.Kind, hash: String, in choices: Choices) -> String? {
        guard !hash.isEmpty, let value = choices[hash]?[kind.rawValue], !value.isEmpty else { return nil }
        return value
    }

    /// `choices` with the step's choice set; an empty choice forgets it.
    static func setting(_ choice: String, kind: FileStepSummary.Kind, hash: String, in choices: Choices) -> Choices {
        guard !hash.isEmpty else { return choices }
        var result = choices
        var file = result[hash] ?? [:]
        file[kind.rawValue] = choice.isEmpty ? nil : choice
        result[hash] = file.isEmpty ? nil : file
        return result
    }

    static func load(profile: String, defaults: UserDefaults = .standard) -> Choices {
        defaults.dictionary(forKey: defaultsKey(profile: profile)) as? Choices ?? [:]
    }

    static func save(_ choices: Choices, profile: String, defaults: UserDefaults = .standard) {
        defaults.set(choices, forKey: defaultsKey(profile: profile))
    }

    static func remember(_ choice: String, kind: FileStepSummary.Kind, hash: String, profile: String,
                         defaults: UserDefaults = .standard) {
        save(setting(choice, kind: kind, hash: hash, in: load(profile: profile, defaults: defaults)),
             profile: profile, defaults: defaults)
    }
}
