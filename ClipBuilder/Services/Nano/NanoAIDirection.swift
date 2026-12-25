import Foundation

/// What the user wants from a Nano AI button (Suggest Passages, the title's
/// write buttons): a mood picked from its menu, or instructions typed under
/// Prompt…. It becomes a few lines of the AI's prompt; the default asks
/// for nothing beyond the button's own job.
nonisolated enum NanoMood: String, CaseIterable, Identifiable, Codable, Sendable {
    case strongest, controversial, uplifting, emotional, funny, inspiring, insightful, surprising

    var id: String { rawValue }

    var label: String {
        switch self {
        case .strongest: "Strongest Moments"
        case .controversial: "Controversial"
        case .uplifting: "Uplifting"
        case .emotional: "Emotional or Sad"
        case .funny: "Funny"
        case .inspiring: "Inspiring"
        case .insightful: "Insightful"
        case .surprising: "Surprising"
        }
    }

    var symbol: String {
        switch self {
        case .strongest: "sparkles"
        case .controversial: "flame"
        case .uplifting: "sun.max"
        case .emotional: "cloud.rain"
        case .funny: "face.smiling"
        case .inspiring: "figure.climbing"
        case .insightful: "lightbulb"
        case .surprising: "exclamationmark.bubble"
        }
    }

    /// What the mood asks of the passages; nil for the default.
    var passages: String? {
        switch self {
        case .strongest: nil
        case .controversial: "Pick moments that provoke: bold or polarizing claims, criticism, hot takes, disagreements, lines that make viewers argue in the comments."
        case .uplifting: "Pick moments that leave the viewer feeling good: hope, gratitude, kindness, wins, warmth, optimism."
        case .emotional: "Pick moments with raw emotion: loss, struggle, sadness, vulnerability, regret, a voice that breaks."
        case .funny: "Pick moments that are funny: jokes, banter, self-deprecation, absurd stories, a laugh in the room."
        case .inspiring: "Pick moments that motivate: overcoming odds, discipline, hard work, advice that makes the viewer want to act."
        case .insightful: "Pick moments that teach: a clear lesson, a technique, a surprising fact, an expert explanation."
        case .surprising: "Pick moments with a twist: an unexpected reveal, a shocking detail, something the viewer would not guess."
        }
    }

    /// What the mood asks of a title; nil for the default.
    var title: String? {
        switch self {
        case .strongest: nil
        case .controversial: "Make it provocative and debatable, a take people will argue about, without inventing claims."
        case .uplifting: "Make it warm and uplifting."
        case .emotional: "Make it emotional and heartfelt, with a quiet, sad tone."
        case .funny: "Make it funny or playful."
        case .inspiring: "Make it motivating and inspiring."
        case .insightful: "Make it promise a lesson or an insight."
        case .surprising: "Make it a curiosity hook that teases a surprise without giving it away."
        }
    }
}

nonisolated struct NanoAIDirection: Hashable, Sendable {
    var mood: NanoMood = .strongest
    /// Prompt…: the user's own instructions, used instead of the mood.
    var prompt: String?

    static let strongest = NanoAIDirection()

    private var typed: String? {
        let text = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    /// The mood whose passages are saved; nil for the user's own prompt,
    /// which always asks the AI.
    var savedMood: NanoMood? { typed == nil ? mood : nil }

    /// The menu's choice as a short name ("Uplifting", "Your prompt").
    var label: String { typed == nil ? mood.label : "Your Prompt" }

    var isDefault: Bool { typed == nil && mood == .strongest }

    /// The lines added to the passage prompt; nil adds nothing.
    var forPassages: String? {
        if let typed { return "The user's instructions for which moments to pick (follow them): \(typed)" }
        return mood.passages
    }

    /// The lines added to the title prompt; nil adds nothing.
    var forTitle: String? {
        if let typed { return "The user's instructions for the words (follow them): \(typed)" }
        return mood.title
    }
}
