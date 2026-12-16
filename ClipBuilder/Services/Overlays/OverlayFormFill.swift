import Foundation

/// Fill with AI for the Fixed Overlay rows (Full, Express, Nano). The user
/// ticks the fields the model may fill and adds an optional prompt; the
/// model proposes a value and a reason for each, and the user reviews them
/// before anything is written. Pure: the store gathers the context and
/// makes the call (`AITask.overlayFill`); `OverlayFieldCatalog` maps the
/// fields to each form's storage.
nonisolated enum OverlayFormFill {
    /// What a field accepts: `AssistantSetting`'s kinds plus seconds.
    enum Kind: Equatable, Sendable {
        case bool
        case integer(ClosedRange<Int>)
        case choice([String])
        case text(maxLength: Int)
        case seconds(ClosedRange<Double>)
    }

    struct Field: Identifiable, Equatable, Sendable {
        var key: String
        var label: String
        var kind: Kind
        /// Display names for choice values, and for special seconds ("0" → "Whole video").
        var choiceLabels: [String: String] = [:]
        /// More on what the field means, for the prompt.
        var note: String?
        /// A text slot: the design's example words and what the slot should hold.
        var example: String?
        var hint: String?
        /// Part of the fixed overlay: applying it turns an overlay that is off on.
        var fixedOverlay = true
        /// Empty or at its default when the panel opens: ticked from the start.
        var startsTicked = false

        var id: String { key }

        init(_ key: String, _ label: String, _ kind: Kind, choiceLabels: [String: String] = [:]) {
            self.key = key
            self.label = label
            self.kind = kind
            self.choiceLabels = choiceLabels
        }

        /// What the prompt tells the model it may send.
        var allowedDescription: String {
            switch kind {
            case .seconds(let range):
                var text = "seconds, \(OverlayFormFill.format(range.lowerBound))–\(OverlayFormFill.format(range.upperBound))"
                if let special = choiceLabels.sorted(by: { $0.key < $1.key }).first {
                    text += " (\(special.key) means \(special.value.lowercased()))"
                }
                return text
            case .text(let limit):
                return "text, at most \(limit) characters; \\n starts a new line"
            case .bool: return setting?.allowedDescription ?? ""
            case .integer: return setting?.allowedDescription ?? ""
            case .choice: return setting?.allowedDescription ?? ""
            }
        }

        private var setting: AssistantSetting? {
            switch kind {
            case .bool: AssistantSetting(key, label, .bool)
            case .integer(let range): AssistantSetting(key, label, .integer(range))
            case .choice(let values): AssistantSetting(key, label, .choice(values), choiceLabels: choiceLabels)
            case .text(let limit): AssistantSetting(key, label, .text(maxLength: limit))
            case .seconds: nil
            }
        }

        /// The JSON value as the form stores it, or nil when not allowed.
        func normalize(_ raw: Any) -> String? {
            switch kind {
            case .seconds(let range):
                let value: Double?
                if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                    value = number.doubleValue
                } else if let text = raw as? String {
                    var trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
                    if trimmed.hasSuffix("seconds") { trimmed.removeLast(7) } else if trimmed.hasSuffix("s") { trimmed.removeLast() }
                    value = Double(trimmed.trimmingCharacters(in: .whitespaces))
                } else {
                    value = nil
                }
                guard let value, value.isFinite else { return nil }
                let rounded = (value * 10).rounded() / 10
                return range.contains(rounded) ? OverlayFormFill.format(rounded) : nil
            case .text(let limit):
                guard let text = raw as? String else { return nil }
                let lines = text.replacingOccurrences(of: "\\n", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // An empty answer is no answer: the slot keeps its words.
                guard !lines.isEmpty else { return nil }
                return String(lines.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
            default:
                return setting?.normalize(raw)
            }
        }

        /// A stored value as the panel shows it.
        func display(_ value: String?) -> String {
            guard let value else { return "—" }
            if let label = choiceLabels[value] { return label }
            switch kind {
            case .bool: return value == AssistantSetting.true ? "On" : "Off"
            case .seconds: return "\(value) s"
            case .text: return value.isEmpty ? "Empty" : value.replacingOccurrences(of: "\n", with: " ⏎ ")
            case .choice: return value.isEmpty ? "None" : value
            case .integer: return value
            }
        }
    }

    /// Field key → value in the form's string shape (`AssistantSetting.normalize`'s).
    typealias Values = [String: String]

    struct Proposal: Equatable, Sendable {
        /// Nil: no change suggested (left alone, or not an allowed value).
        var value: String?
        var reason: String
    }

    /// A design the model may pick, with its text slots.
    struct Design: Equatable, Sendable {
        var name: String
        var examples: [String]
        var hints: [String?]
    }

    /// What the model reads besides the fields.
    struct Context: Equatable, Sendable {
        var videoTitles: [String] = []
        /// At most `wordLimit` words, weighted to the start (`excerpt`).
        var transcript = ""
        var videoType: String?
        /// The person the footage is about, when one stands out.
        var subject: String?
        var recipeName: String?
        var recipeKind: String?
        var brandName = ""
        var brandDomain = ""
        var tagline = ""
        var designs: [Design] = []
        /// The design in use, for text slots when the design is not being filled.
        var currentDesign: String?

        var hasTranscript: Bool { !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        /// "Uses: transcript of <video>, the <recipe> recipe, your brand."
        var usesLine: String {
            guard hasTranscript else { return "No transcript. Using your prompt and brand." }
            var parts = [videoTitles.count > 1
                ? "transcripts of \(videoTitles.count) videos (first \(OverlayFormFill.wordLimit.formatted()) words)"
                : "transcript of \(videoTitles.first ?? "the video")"]
            if let recipeName, !recipeName.isEmpty { parts.append("the \(recipeName) recipe") }
            parts.append("your brand")
            return "Uses: " + parts.joined(separator: ", ") + "."
        }
    }

    static let wordLimit = 2500

    /// Propose needs a ticked field, and something to go on: a transcript or a prompt.
    static func canPropose(ticked: Set<String>, context: Context, userPrompt: String) -> Bool {
        !ticked.isEmpty && (context.hasTranscript || !userPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    static func format(_ seconds: Double) -> String {
        let rounded = (seconds * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
    }

    // MARK: Transcript excerpt

    struct Transcript: Equatable, Sendable {
        var title: String
        var text: String
    }

    /// At most `wordLimit` words over all videos, shared between them. A
    /// video longer than its share keeps its start (where the hook is) and
    /// evenly spaced snippets of the rest.
    static func excerpt(_ transcripts: [Transcript], wordLimit: Int = wordLimit) -> String {
        let items = transcripts.map { ($0.title, $0.text.split(whereSeparator: \.isWhitespace).map(String.init)) }
            .filter { !$0.1.isEmpty }
        guard !items.isEmpty, wordLimit > 0 else { return "" }
        // Short videos give their unused share to the long ones.
        var budgets = Array(repeating: 0, count: items.count)
        var open = Set(items.indices), remaining = wordLimit
        while !open.isEmpty, remaining > 0 {
            let share = max(1, remaining / open.count)
            var spent = 0
            for index in open.sorted() {
                let want = items[index].1.count - budgets[index]
                let take = min(want, share, remaining - spent)
                guard take > 0 else { continue }
                budgets[index] += take
                spent += take
            }
            open = open.filter { budgets[$0] < items[$0].1.count }
            guard spent > 0 else { break }
            remaining -= spent
        }
        return items.indices.compactMap { index -> String? in
            let (title, words) = items[index]
            let budget = budgets[index]
            guard budget > 0 else { return nil }
            let text: String
            if words.count <= budget {
                text = words.joined(separator: " ")
            } else {
                let head = max(1, budget * 6 / 10)
                var parts = [words.prefix(head).joined(separator: " ")]
                let rest = budget - head
                let window = min(40, max(1, rest))
                let snippets = rest / window
                if snippets > 0 {
                    let span = words.count - head
                    for snippet in 0..<snippets {
                        let start = head + span * (snippet + 1) / (snippets + 1) - window / 2
                        let from = max(head, min(words.count - window, start))
                        parts.append(words[from..<min(words.count, from + window)].joined(separator: " "))
                    }
                }
                text = parts.joined(separator: " … ")
            }
            return items.count > 1 ? "[\(title)] \(text)" : text
        }.joined(separator: "\n")
    }

    // MARK: Prompt and reply

    /// `fields` are the ticked fields only; nothing else is sent or filled.
    static func prompt(fields: [Field], current: Values, context: Context, userPrompt: String) -> String {
        var lines = [
            "You fill in settings of the fixed overlay: a title design laid over a short vertical video for social media.",
            "Fill only the fields below. For each one, propose a value that fits the video and say why in one short sentence.",
            "Fields:",
        ]
        for field in fields {
            var line = "- \"\(field.key)\" (\(field.label)): \(field.allowedDescription). Now: \(quoted(field, current[field.key]))."
            if let note = field.note { line += " \(note)" }
            if let example = field.example {
                line += " The design's example words: \"\(escaped(example))\"; keep their role, letter case and about their length."
            }
            if let hint = field.hint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
                line += " Write \(hint)."
            }
            lines.append(line)
        }
        let keys = Set(fields.map(\.key))
        let writesTexts = fields.contains { $0.example != nil }
        if keys.contains(OverlayFieldCatalog.templateKey) || writesTexts, !context.designs.isEmpty {
            lines.append("Overlay designs (text slots in order, with example words):")
            for design in context.designs {
                let slots = design.examples.enumerated().map { index, example in
                    var slot = "\"\(escaped(example))\""
                    if let hint = design.hints.indices.contains(index) ? design.hints[index] : nil, !hint.isEmpty {
                        slot += " (\(hint))"
                    }
                    return slot
                }
                lines.append("  - \"\(design.name)\": " + (slots.isEmpty ? "no text slots" : slots.joined(separator: ", ")))
            }
            if let design = context.currentDesign { lines.append("The design in use: \"\(design)\".") }
            if keys.contains(OverlayFieldCatalog.templateKey), writesTexts {
                lines.append("If you change the design, text 1, 2, … are that design's slots in order.")
            } else if keys.contains(OverlayFieldCatalog.templateKey),
                      context.designs.first(where: { $0.name == context.currentDesign })?.examples.isEmpty ?? true {
                // The design in use has no words to ask for: a new one needs its own.
                let most = context.designs.map(\.examples.count).max() ?? 0
                if most > 0 {
                    let keys = (0..<most).map { "\"\(OverlayFieldCatalog.textKey($0))\"" }.joined(separator: ", ")
                    lines.append("If you change the design to one with text slots, also send its words as \(keys) "
                                 + "(that design's slots in order; text, at most \(OverlayFieldCatalog.textLimit) characters).")
                }
            }
        }
        lines.append("About the video:")
        if !context.videoTitles.isEmpty {
            lines.append("- " + (context.videoTitles.count == 1 ? "Video: " : "Videos: ")
                         + context.videoTitles.prefix(8).joined(separator: "; "))
        }
        if let type = context.videoType, !type.isEmpty { lines.append("- Type: \(type)") }
        if let subject = context.subject, !subject.isEmpty { lines.append("- The person it is about: \(subject)") }
        if let recipe = context.recipeName, !recipe.isEmpty {
            let kind = context.recipeKind.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
            lines.append("- Recipe: \(recipe)\(kind)")
        }
        let brand = [context.brandName, context.brandDomain, context.tagline].filter { !$0.isEmpty }
        if !brand.isEmpty { lines.append("- Brand: " + brand.joined(separator: " · ")) }
        if context.hasTranscript {
            lines.append("What is said (up to \(wordLimit.formatted()) words, from the start; … marks a skip):")
            lines.append(context.transcript)
        } else {
            lines.append("There is no transcript. Work from the user's request and the brand; do not invent names or facts.")
        }
        let asked = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !asked.isEmpty { lines.append("The user asks: \"\(asked)\"") }
        lines += [
            "Use only names and facts the video or the user gives. Never reuse the example words' names or facts.",
            "Times are seconds into the finished video. Leave a field you would not change out, or send null.",
            "Reply with JSON only: {\"fields\": {\"<key>\": {\"value\": <value>, \"reason\": \"<one short sentence>\"}}}",
        ]
        return lines.joined(separator: "\n")
    }

    /// One proposal per field. A field left out, null, of the wrong type or
    /// out of range reads "No change suggested" (nil value). Nil when the
    /// reply holds no `fields` object.
    static func parse(_ reply: String, fields: [Field]) -> [String: Proposal]? {
        guard let object = AIResponseParser.jsonObject(from: reply),
              let answers = object["fields"] as? [String: Any] else { return nil }
        var result: [String: Proposal] = [:]
        for field in fields {
            let answer = answers[field.key] ?? answers.first { $0.key.caseInsensitiveCompare(field.key) == .orderedSame }?.value
            var reason = "", raw: Any? = nil
            if let entry = answer as? [String: Any] {
                raw = entry["value"]
                reason = (entry["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            } else {
                raw = answer
            }
            let value = raw.flatMap { $0 is NSNull ? nil : field.normalize($0) }
            result[field.key] = Proposal(value: value, reason: String(reason.prefix(300)))
        }
        return result
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\"", with: "'")
    }

    private static func quoted(_ field: Field, _ value: String?) -> String {
        guard let value else { return "not set" }
        switch field.kind {
        case .text: return value.isEmpty ? "empty" : "\"\(escaped(value))\""
        case .choice: return value.isEmpty ? "none" : "\"\(value)\""
        default: return value
        }
    }
}
