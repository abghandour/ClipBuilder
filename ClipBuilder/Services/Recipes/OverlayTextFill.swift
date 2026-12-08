import Foundation

/// The words of a loaded recipe's overlay. A design's replaceable texts
/// carry example words from another video ("VIRNA" / "JANDIROBA"), so
/// loading a recipe whose overlay has them keeps what the user typed before
/// it, or fills them from the footage on screen; never the examples.
nonisolated enum OverlayTextFill {
    enum Plan: Equatable {
        /// Nothing to fill: no overlay, no replaceable texts, or the recipe has its own words.
        case none
        /// The words the user typed before loading fit this design.
        case keep([String])
        /// Ask the model, starting from the design's words. `hints` are the
        /// user's earlier words that did not fit the design's slots.
        case infer(template: String, design: [String], hints: [String])
    }

    static let textsKey = "fixedOverlayTextsJoined"

    /// What loading does to the overlay texts. `before` and `after` are the
    /// live settings either side of the load; `recipe` the recipe's own.
    static func plan(before: [String: JSONSetting], after: [String: JSONSetting],
                     recipe: [String: JSONSetting], templates: [OverlayTemplate]) -> Plan {
        guard after["fixedOverlayEnabled"]?.bool == true,
              let chosen = template(named: after["fixedOverlayTemplate"]?.string, in: templates) else { return .none }
        let design = WizardFixedOverlay.dynamicTexts(in: chosen.composition)
        guard !design.isEmpty else { return .none }
        if let own = recipe[textsKey], own != .null, !(own.string ?? "").isEmpty { return .none }
        // Words of an overlay that was off are left over from other footage.
        let prior = before["fixedOverlayEnabled"]?.bool == true ? WizardExpressExtras.splitTexts(before[textsKey]?.string) : []
        let priorDesign = template(named: before["fixedOverlayTemplate"]?.string, in: templates)
            .map { WizardFixedOverlay.dynamicTexts(in: $0.composition) } ?? []
        let typed = prior.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } && prior != priorDesign
        if typed, prior.count == design.count { return .keep(prior) }
        return .infer(template: chosen.name, design: design, hints: typed ? prior : [])
    }

    static func template(named name: String?, in templates: [OverlayTemplate]) -> OverlayTemplate? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return templates.first { $0.name.caseInsensitiveCompare(name) == .orderedSame && !$0.composition.isEmpty }
    }

    /// What the footage says about itself, for the prompt.
    struct Footage: Equatable, Sendable {
        var title: String
        var fights: [String] = []
        var people: [String] = []
        var transcript: String = ""

        var isEmpty: Bool { fights.isEmpty && people.isEmpty && transcript.isEmpty && title.isEmpty }
    }

    static func prompt(template: String, design: [String], hints: [String], footage: [Footage]) -> String {
        var lines = [
            "Write the on-screen title texts for a short video made from the footage below.",
            "The title design is \"\(template)\". It has \(design.count) text slot(s). Each slot shows an example from another video:",
        ]
        for (index, text) in design.enumerated() {
            lines.append("  \(index + 1). \"\(text.replacingOccurrences(of: "\n", with: "\\n"))\"")
        }
        lines += [
            "Write new words for each slot that fit THIS footage, in the same role as the example (a first name stays a first name, a headline stays a headline), with the same letter case and line breaks (\\n), and about the same length.",
            "The examples are from another video: never reuse their names or facts. Use only names and facts the footage gives.",
        ]
        if !hints.isEmpty {
            lines.append("The user typed these words for the previous title; reuse them where they fit: "
                         + hints.map { "\"\($0)\"" }.joined(separator: ", "))
        }
        lines.append("Footage:")
        for item in footage {
            lines.append("- Video: \(item.title)")
            if !item.fights.isEmpty { lines.append("  Fight: " + item.fights.joined(separator: "; ")) }
            if !item.people.isEmpty { lines.append("  People in it: " + item.people.joined(separator: "; ")) }
            if !item.transcript.isEmpty { lines.append("  What is said: \(item.transcript)") }
        }
        lines.append("Reply with JSON only: {\"texts\": [\(design.count) strings, in slot order]}. If the footage gives no basis for a slot, return an empty string for it.")
        return lines.joined(separator: "\n")
    }

    /// The model's texts, one per slot; a slot the footage gives no basis
    /// for stays empty, never the example's word (another fighter's surname).
    /// Nil when the reply is unusable or says nothing new.
    static func parse(_ reply: String, design: [String]) -> [String]? {
        guard let object = AIResponseParser.jsonObject(from: reply),
              let texts = object["texts"] as? [Any], texts.count == design.count else { return nil }
        let filled = texts.map { answer -> String in
            (answer as? String)?.replacingOccurrences(of: "\\n", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        guard filled.contains(where: { !$0.isEmpty }), filled != design else { return nil }
        return filled
    }
}
