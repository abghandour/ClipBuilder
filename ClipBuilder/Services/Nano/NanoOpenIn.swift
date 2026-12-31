import Foundation

/// Nano step 4's Open In (docs/Nano-Open-In-Plan.md): the reel set up in the
/// Builder, AI Wizard Express or the Full wizard. Pure: what each target
/// takes from Nano's look, passages and title.
nonisolated enum NanoOpenIn {
    enum Target: String, CaseIterable, Identifiable, Sendable {
        case builder, express, full

        var id: String { rawValue }

        var title: String {
            switch self {
            case .builder: "Builder"
            case .express: "AI Wizard · Express"
            case .full: "AI Wizard · Full"
            }
        }

        var systemImage: String {
            switch self {
            case .builder: "hammer"
            case .express: WizardMode.express.systemImage
            case .full: WizardMode.full.systemImage
            }
        }

        var help: String {
            switch self {
            case .builder: "Open this reel as a timeline in the Builder, to change anything else"
            case .express: "Set this reel up in AI Wizard Express: the same video, recipe, passages and title, to change anything Express offers"
            case .full: "Set this reel up in the Full AI Wizard: the same video and recipe, the passages as a kept selection and the title"
            }
        }
    }

    /// What Nano hands a wizard tab. Captured when the menu item is chosen:
    /// later edits in Nano do not reach it.
    struct Request: Identifiable, Equatable, Sendable {
        var id = UUID()
        var target: Target
        var profileName: String
        var projectID: Int64
        var videoID: Int64
        var videoPath: String
        var videoName: String
        var recipeID: String?
        var settings: NanoSettings
        /// Nano's passages in reel order.
        var passages: [ClosedRange<Double>]
        /// The reel's name (`NanoPlan.title`).
        var title: String
        /// The title as Nano's Headline row shows it; nil when none was typed.
        var headline: String?
        /// The fixed overlay's design texts; empty when the overlay has no
        /// words to fill (the title then lives on the headline card).
        var overlayDesign: [String]
    }

    /// Fields a Nano reel sets on top of its recipe: the overlay's words,
    /// the headline switch a typed title turns on (`NanoSettings.setHeadline`)
    /// and the framing Watch Rough Cut applied.
    static let perReelKeys = [OverlayTextFill.textsKey, "includeHeadline", "framing", "lipSync", "dubRoomSound", "dubContext", "dubExpressive", "reelSpeed"]

    /// Nano's clips as passages: playable ones, in reel order, same ranges.
    static func passages(_ clips: [NanoClip]) -> [ClosedRange<Double>] {
        clips.filter(\.isPlayable).map(\.range)
    }

    // MARK: Express

    /// Express's settings for Nano's look: Nano's fields (the recipe laid
    /// over the profile's plain look, plus the reel's overlay words) read
    /// over `base`, the profile's Express defaults. The same reading as
    /// Express's own recipe load (`WizardPresetBridge.miniSettings`), so the
    /// dub, its languages (or Project's languages) and lip sync come along.
    static func expressSettings(_ nano: NanoSettings, base: MiniWizardSettings) -> MiniWizardSettings {
        WizardPresetBridge.miniSettings(from: nano.fields, base: base)
    }

    /// Express shows the title only as the fixed overlay's first text:
    /// it has no headline card.
    static func expressCarriesTitle(_ request: Request) -> Bool {
        request.headline == nil || !request.overlayDesign.isEmpty
    }

    /// Express's picks for the video already match the passages (kept,
    /// single passages, in order, same ranges): loading changes nothing
    /// there. Linked units never match: loading would unlink them.
    static func picksMatch(_ picks: [TranscriptPick], passages: [ClosedRange<Double>]) -> Bool {
        let kept = picks.filter(\.kept)
        guard kept.count == passages.count, picks.count == kept.count,
              picks.allSatisfy({ $0.groupKey == nil }) else { return false }
        return zip(kept, passages).allSatisfy { abs($0.start - $1.lowerBound) < 0.001 && abs($0.end - $1.upperBound) < 0.001 }
    }

    /// The confirmation's message for Express; nil when nothing would be overwritten.
    /// `handChanges` nil: they cannot be told apart (a teammate updated the
    /// recipe in use), which asks too, as Load Recipe does.
    static func expressConflict(handChanges: Int?, picks: [TranscriptPick], otherReelItems: Int,
                                passages: [ClosedRange<Double>], videoName: String) -> String? {
        var lines: [String] = []
        if let handChanges {
            if handChanges > 0 {
                lines.append("\(count(handChanges, "setting")) changed by hand in Settings \(handChanges == 1 ? "is" : "are") replaced by Nano's recipe.")
            }
        } else {
            lines.append("Express's settings are replaced by Nano's recipe; the recipe in use was updated since it was loaded, so changes made by hand cannot be told apart.")
        }
        if !picks.isEmpty, !picksMatch(picks, passages: passages) {
            lines.append("The \(count(picks.count, "transcript selection")) of “\(videoName)” \(picks.count == 1 ? "is" : "are") replaced by Nano's \(count(passages.count, "passage")).")
        }
        if otherReelItems > 0 {
            lines.append("\(count(otherReelItems, "other item")) in its reel (Q&A, Highlights or fight picks) stay, before Nano's passages.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    // MARK: Full

    /// The Full wizard's settings for Nano's reel: the recipe and the reel's
    /// own fields laid over `defaults` (the wizard's own defaults), as Full
    /// applies a recipe. Without a recipe, Nano's fields stand in for it.
    static func fullFields(recipe: VideoRecipe?, nano: NanoSettings, defaults: [String: JSONSetting]) -> [String: JSONSetting] {
        VideoRecipes.applied(fullRecipe(recipe, nano: nano), over: defaults, keepingAsks: false)
    }

    /// The recipe with the reel's own fields on top.
    static func fullRecipe(_ recipe: VideoRecipe?, nano: NanoSettings) -> VideoRecipe {
        var laid = recipe ?? VideoRecipe(id: nano.recipeID ?? "nano", name: "Nano", settings: nano.fields)
        for key in perReelKeys {
            guard let value = nano.fields[key] else { continue }
            // Nano's plain look says no headline when none was typed; that
            // must not switch off the recipe's own (and with it its outro).
            if key == "includeHeadline", value.bool != true { continue }
            // Nano's plain look holds Automatic framing ("{}"); only a framing
            // Watch Rough Cut set replaces the recipe's (review16 #8).
            if key == "framing", value == .string("{}") { continue }
            laid.settings[key] = value
        }
        return laid
    }

    /// The kept selection's name: the title as Nano shows it.
    static func fullSelectionName(_ request: Request) -> String {
        let headline = request.headline?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return headline.isEmpty ? request.title : headline
    }

    /// The plan's headline: the typed title, unless the overlay carries it
    /// (it would be drawn twice).
    static func fullPlanHeadline(_ request: Request) -> String? {
        guard request.overlayDesign.isEmpty else { return nil }
        let headline = (request.headline ?? request.settings.headline)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return headline.isEmpty ? nil : headline
    }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}
