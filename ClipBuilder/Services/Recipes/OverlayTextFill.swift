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
        /// Who talks, longest first.
        var speakers: [Speaker] = []

        struct Speaker: Equatable, Sendable {
            var name: String
            var role: PersonCategory? = nil
            var seconds: Double
            /// How many of the library's videos they speak in: a host speaks in many.
            var videos = 1
        }

        /// The person the video is about: in an interview the guest, never
        /// the one asking. Nil when nobody stands out.
        var subject: String? {
            func asks(_ speaker: Speaker) -> Bool {
                let name = speaker.name.lowercased()
                return [.press, .official, .staff].contains(speaker.role) || name.contains("interviewer") || name.contains("host")
            }
            var guests = speakers.filter { !asks($0) }
            if guests.count > 1 {
                // Nobody's role is filed: the one heard all over the library is the host.
                let busiest = guests.max { $0.videos < $1.videos }!
                let others = guests.filter { $0 != busiest }.map(\.videos).max() ?? 0
                if busiest.role == nil, busiest.videos >= 3, busiest.videos > others * 2 { guests.removeAll { $0 == busiest } }
            }
            guests.sort { $0.seconds > $1.seconds }
            guard let first = guests.first else { return nil }
            return guests.count == 1 || first.seconds >= guests[1].seconds * 2 ? first.name : nil
        }

        var isEmpty: Bool { fights.isEmpty && people.isEmpty && transcript.isEmpty && title.isEmpty }
    }

    /// `hints` are words the user typed before; `slotHints` what the design
    /// says each slot should hold, one per slot (nil for none).
    static func prompt(template: String, design: [String], hints: [String], slotHints: [String?] = [],
                       footage: [Footage], direction: String? = nil) -> String {
        var lines = [
            "Write the on-screen title texts for a short video made from the footage below.",
            "The title design is \"\(template)\". It has \(design.count) text slot(s). Each slot shows an example from another video:",
        ]
        for (index, text) in design.enumerated() {
            var line = "  \(index + 1). \"\(text.replacingOccurrences(of: "\n", with: "\\n"))\""
            if let hint = slotHints.indices.contains(index) ? slotHints[index] : nil,
               !hint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                line += " (write \(hint))"
            }
            lines.append(line)
        }
        lines += [
            "Write new words for each slot that fit THIS footage, in the same role as the example (a first name stays a first name, a headline stays a headline), with the same letter case and line breaks (\\n), and about the same length.",
            "Where an example is a person's name, or part of one, use the person the video is about. In an interview that is the guest who answers, never the interviewer or host. A name over two slots is split the same way: first name, then the rest.",
            "An example that fits any video as it is (the show's name, a label such as INTERVIEW) stays word for word.",
            "The other examples are from another video: never reuse their names or facts. Use only names and facts the footage gives.",
        ]
        if !hints.isEmpty {
            lines.append("The user typed these words for the previous title; reuse them where they fit: "
                         + hints.map { "\"\($0)\"" }.joined(separator: ", "))
        }
        if let direction { lines.append(direction) }
        lines.append("Footage:")
        for item in footage {
            lines.append("- Video: \(item.title)")
            if !item.fights.isEmpty { lines.append("  Fight: " + item.fights.joined(separator: "; ")) }
            if let subject = item.subject { lines.append("  The person this video is about: \(subject)") }
            let total = item.speakers.reduce(0) { $0 + $1.seconds }
            if total > 0 {
                lines.append("  Who talks: " + item.speakers.prefix(6).map { speaker in
                    "\(speaker.name)\(speaker.role.map { " (\($0.label))" } ?? "") \(Int((speaker.seconds / total * 100).rounded()))%"
                }.joined(separator: ", "))
            }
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
