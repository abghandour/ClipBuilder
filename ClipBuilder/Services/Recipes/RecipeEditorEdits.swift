import CoreGraphics
import Foundation

/// The recipe editor's rules (docs/Recipe-Editor-Plan.md): what a control,
/// a drag or a spot from a position menu writes into the recipe's
/// settings, and how a save lands on the recipe as it is now. Only the
/// settings the editor changed are ever written.
nonisolated enum RecipeEditorEdits {
    // MARK: Express controls

    /// `fields` with what changed between two Express settings written in:
    /// only the Full-shaped keys whose value differs, so a setting the
    /// controls cannot show stays as the recipe has it. The render settings
    /// object changes only in the entries that changed.
    static func applying(_ new: MiniWizardSettings, over old: MiniWizardSettings,
                         to fields: [String: JSONSetting]) -> [String: JSONSetting] {
        let before = WizardPresetBridge.wizardFields(from: old)
        let after = WizardPresetBridge.wizardFields(from: new)
        var changed: [String: JSONSetting] = [:]
        for (key, value) in after where before[key] != value {
            // An Express copy the recipe never had stays out when its Full
            // key carries the edit: changing it back must leave nothing behind.
            if fields[key] == nil, let full = fullKey(ofMirror: key), before[full] != after[full] { continue }
            if key == "renderSettings", case .object(let newObject) = value {
                var oldObject: [String: JSONSetting] = [:]
                if case .object(let object)? = before[key] { oldObject = object }
                // A recipe without render settings shows the profile's: the
                // entries left alone stay as shown, not the bare defaults.
                var merged = oldObject
                if case .object(let stored)? = fields[key] { merged = stored }
                for (entry, inner) in newObject where oldObject[entry] != inner { merged[entry] = inner }
                changed[key] = .object(merged)
            } else {
                changed[key] = value
            }
        }
        guard !changed.isEmpty else { return fields }
        // Laying keys over the recipe drops their linked copies (a dub
        // language's list and "project" choice, a contact effect's switch)
        // unless they come along: a changed key brings its whole group as
        // the controls now show it.
        var grew = true
        while grew {
            grew = false
            for group in linkedGroups where group.contains(where: { changed[$0] != nil }) {
                // Only keys the recipe has can be dropped; one it never had stays out.
                for key in group where changed[key] == nil && fields[key] != nil {
                    if let value = after[key] { changed[key] = value; grew = true }
                }
            }
        }
        return WizardPresetBridge.overlaying(changed, on: fields)
    }

    /// The Full key an Express copy repeats; nil for any other key.
    static func fullKey(ofMirror key: String) -> String? {
        WizardPresetBridge.expressMirrors.first { $0.value.contains(key) }?.key
    }

    /// `changedKeys` for reading: one change per setting, not one per copy.
    static func shownChanges(_ keys: Set<String>) -> Set<String> {
        keys.filter { key in fullKey(ofMirror: key).map { !keys.contains($0) } ?? true }
    }

    /// Keys `WizardPresetBridge.overlaying` drops or clears when one of
    /// their group is written without the rest.
    static var linkedGroups: [[String]] {
        WizardPresetBridge.expressMirrors.map { [$0.key] + $0.value }
            + WizardPresetBridge.staleLists.map { [$0.key, $0.value] }
            + [WizardPresetBridge.dubLanguageKeys + [WizardPresetBridge.dubLanguagesFromKey, "dub"]]
    }

    /// The keys whose value differs between the recipe and the edit; a key
    /// either side leaves unset reads as unset (null) on both.
    static func changedKeys(from original: [String: JSONSetting], to edited: [String: JSONSetting]) -> Set<String> {
        Set(original.keys).union(edited.keys).filter { key in
            !RecipeFields.retiredKeys.contains(key)
                && !RecipeDiff.same(normalized(original[key] ?? .null, key: key), normalized(edited[key] ?? .null, key: key))
        }
    }

    /// One value as the recipe means it: framing as the Full wizard's object
    /// or Express's joined string is the same framing, and no length
    /// (zero or less) is the same as none.
    static func normalized(_ value: JSONSetting, key: String) -> JSONSetting {
        switch key {
        case "framing":
            let framing: Framing? = Framing.split(value.string) ?? value.decodeValue()
            return framing.map { .string($0.joined) } ?? value
        case "fixedOverlayDuration", "headlineDuration", "targetDurationSeconds":
            if let number = value.number, number <= 0 { return .null }
            return value
        default:
            return value
        }
    }

    // MARK: Saving

    enum SaveOutcome: Equatable {
        /// The recipe to save: `latest` with the edited keys written, one version up.
        case save(VideoRecipe)
        /// Someone saved a newer version since the editor opened: ask first.
        case conflict(VideoRecipe)
        /// Nothing changed.
        case unchanged
    }

    /// Saving the edit made on `original` when the recipe is `latest` now.
    /// A newer `latest` is a conflict unless `replacing` says to go ahead; the
    /// edited keys are then written over theirs and every other key keeps
    /// their version.
    static func save(original: VideoRecipe, latest: VideoRecipe, edited: [String: JSONSetting],
                     replacing: Bool = false, now: Date = Date()) -> SaveOutcome {
        let keys = changedKeys(from: original.settings, to: edited)
        guard !keys.isEmpty else { return .unchanged }
        if latest.version != original.version, !replacing { return .conflict(latest) }
        var updated = latest
        for key in keys {
            // The render settings object: only the entries this edit changed,
            // so a teammate's other entries stay.
            if case .object(let mine)? = edited[key], case .object(let theirs)? = latest.settings[key] {
                var before: [String: JSONSetting] = [:]
                if case .object(let object)? = original.settings[key] { before = object }
                var merged = theirs
                for (entry, value) in mine where before[entry] != value { merged[entry] = value }
                for entry in before.keys where mine[entry] == nil { merged[entry] = nil }
                updated.settings[key] = .object(merged)
            } else {
                updated.settings[key] = edited[key]
            }
        }
        updated.version = latest.version + 1
        updated.updatedAt = now
        return .save(updated)
    }

    /// A new recipe from the edit: `original`'s name and kinds with "copy",
    /// the edited settings, version 1.
    static func newRecipe(from original: VideoRecipe, edited: [String: JSONSetting], in recipes: [VideoRecipe],
                          now: Date = Date()) -> VideoRecipe {
        var copy = VideoRecipes.duplicate(original, in: recipes, now: now)
        copy.settings = edited.filter { !RecipeFields.retiredKeys.contains($0.key) }
        return copy
    }

    // MARK: Positions

    /// A spot on the reel's 3×3 grid, picked from an element's position menu.
    enum Spot: String, CaseIterable, Identifiable, Sendable {
        case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
        var id: String { rawValue }

        var label: String {
            switch self {
            case .topLeft: "Top Left"
            case .top: "Top"
            case .topRight: "Top Right"
            case .left: "Middle Left"
            case .center: "Middle"
            case .right: "Middle Right"
            case .bottomLeft: "Bottom Left"
            case .bottom: "Bottom"
            case .bottomRight: "Bottom Right"
            }
        }

        /// 0, 1 or 2: left to right and top to bottom.
        var column: Int { [0, 1, 2, 0, 1, 2, 0, 1, 2][Self.allCases.firstIndex(of: self) ?? 0] }
        var row: Int { (Self.allCases.firstIndex(of: self) ?? 0) / 3 }
    }

    /// The margin a spot keeps from the reel's edges, as a share of its shorter side.
    static let spotMargin = 0.05

    /// Where an element of `size` sits at `spot` on a `canvas` (both in
    /// pixels): its centre as canvas fractions, `spotMargin` in from the
    /// edges it touches.
    static func position(_ spot: Spot, size: CGSize, canvas: CGSize) -> CustomPosition {
        guard canvas.width > 0, canvas.height > 0 else { return CustomPosition(x: 0.5, y: 0.5) }
        let margin = min(canvas.width, canvas.height) * spotMargin
        func centre(_ index: Int, length: CGFloat, extent: CGFloat) -> CGFloat {
            switch index {
            case 0: margin + length / 2
            case 2: extent - margin - length / 2
            default: extent / 2
            }
        }
        let width = min(size.width, canvas.width), height = min(size.height, canvas.height)
        return CustomPosition(x: centre(spot.column, length: width, extent: canvas.width) / canvas.width,
                              y: centre(spot.row, length: height, extent: canvas.height) / canvas.height)
    }

    /// A caption on the still: its speaker slot ("speaker1"…, nil for the
    /// run's caption) and its box in canvas pixels.
    struct CaptionBox: Equatable, Sendable {
        var slot: String?
        var rect: CGRect
    }

    /// The caption placements after one caption is moved so its centre lands
    /// on `to`. `alone` (Option-drag) moves only that caption; otherwise
    /// every caption on the still moves by the same amount, keeping their
    /// spacing: a speaker with a position of its own gets the moved one, and
    /// the captions that follow the run's position move it.
    static func movingCaptions(_ captions: [CaptionBox], dragged: Int, to: CustomPosition, alone: Bool,
                               canvas: CGSize, captionPosition: String?, speakerPositions: [String: String]?)
        -> (captionPosition: String?, speakerPositions: [String: String]?) {
        var run = captionPosition
        var speakers = speakerPositions ?? [:]
        guard captions.indices.contains(dragged), canvas.width > 0, canvas.height > 0 else { return (run, speakerPositions) }
        // Several captions can follow the run's one position; the first to
        // place it (the dragged caption, when it is one of them) sets it.
        var runPlaced = false
        func place(_ box: CaptionBox, at position: CustomPosition) {
            if let slot = box.slot, alone || speakers[slot] != nil {
                speakers[slot] = position.string
            } else if !runPlaced {
                run = position.string
                runPlaced = true
            }
        }
        let moved = captions[dragged]
        if alone {
            place(moved, at: to)
        } else {
            let dx = to.x - moved.rect.midX / canvas.width, dy = to.y - moved.rect.midY / canvas.height
            for box in [moved] + captions.enumerated().filter { $0.offset != dragged }.map(\.element) {
                place(box, at: CustomPosition(x: box.rect.midX / canvas.width + dx, y: box.rect.midY / canvas.height + dy))
            }
        }
        return (run, speakers.isEmpty ? nil : speakers)
    }
}
