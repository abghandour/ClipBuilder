import Foundation
import Testing
@testable import Clip_Builder

/// Every Express setting a recipe can record (2026-12-16): the per-speaker
/// caption styles, the AI models the model buttons choose, the Voice Over
/// level and switch, and each choice inside Framing listed under it.
@Suite("Recipe Express fields")
struct RecipeExpressFieldsTests {
    private let styleA = UUID().uuidString
    private let styleB = UUID().uuidString

    @Test func newExpressFieldsRoundTripThroughARecipe() {
        var settings = MiniWizardSettings()
        settings.speakerCaptionStyles = ["speaker1": styleA, "speaker2": styleB]
        settings.aiModels = ["framing": "claude|opus", "tag_text": "codex|gpt"]
        settings.voiceOverLevel = 0.35
        settings.voiceOverInclude = false
        let fields = VideoRecipes.recipeFields(WizardPresetBridge.wizardFields(from: settings))
        #expect(fields["speakerCaptionStyles"] != nil)
        #expect(fields[AITaskRouting.key] != nil)
        #expect(fields["voiceOverLevel"] == .number(0.35))
        #expect(fields["voiceOverInclude"] == .bool(false))
        let read = WizardPresetBridge.miniSettings(from: fields)
        #expect(read.speakerCaptionStyles == settings.speakerCaptionStyles)
        #expect(read.aiModels == settings.aiModels)
        #expect(read.voiceOverLevel == 0.35)
        #expect(read.voiceOverInclude == false)
    }

    @Test func clearedChoicesTravelAsCleared() {
        var settings = MiniWizardSettings()
        settings.speakerCaptionStyles = ["speaker1": styleA]
        settings.aiModels = ["framing": "claude|opus"]
        var base = WizardPresetBridge.wizardFields(from: settings)
        settings.speakerCaptionStyles = nil
        settings.aiModels = nil
        base = VideoRecipes.recipeFields(WizardPresetBridge.overlaying(WizardPresetBridge.wizardFields(from: settings), on: base))
        let read = WizardPresetBridge.miniSettings(from: base, base: {
            var old = MiniWizardSettings()
            old.speakerCaptionStyles = ["speaker1": styleA]
            old.aiModels = ["framing": "claude|opus"]
            return old
        }())
        #expect(read.speakerCaptionStyles == nil)
        #expect(read.aiModels == nil)
    }

    @Test func aiModelChoicesAreRoutesOnly() {
        #expect(AITaskRouting.route("claude|opus")?.provider == "claude")
        #expect(AITaskRouting.route("claude|opus")?.model == "opus")
        #expect(AITaskRouting.route("claude") == nil)
        #expect(AITaskRouting.route("|opus") == nil)
        #expect(AITaskRouting.cleaned(["framing": "bad", "": "claude|opus"]) == nil)
        #expect(AITaskRouting.cleaned(["framing": "claude|opus", "x": "bad"]) == ["framing": "claude|opus"])
    }

    @Test func speakerStylesFollowSpeakingOrder() {
        let ordinals = ["ana": 1, "bo": 2, "cy": 3]
        let styles = CaptionSpeakerOrder.styles(slots: ["speaker1": styleA, "speaker3": "not-an-id"], ordinals: ordinals)
        #expect(styles == ["ana": styleA])
        #expect(CaptionSpeakerOrder.styles(slots: nil, ordinals: ordinals) == nil)
    }

    @Test func framingChoicesAreListedUnderFraming() {
        var framing = Framing(subject: .speakerFocus)
        framing.speakerShot = .talker
        framing.talkerMaxShot = 6
        framing.steady = true
        framing.fit = .blurredFill
        let rows = RecipeFields.framingDetails(.string(framing.joined))
        let byLabel = Dictionary(rows.map { ($0.label, $0.value) }, uniquingKeysWith: { first, _ in first })
        #expect(byLabel["Max continuous shot"] == "6 s")
        #expect(byLabel["Min continuous shot"] == "2 s")
        #expect(byLabel["Camera"] == "Reduce camera motion")
        #expect(byLabel["Fit"] == "Blurred fill")
        #expect(byLabel["Focus frame"] == "Full source")
        #expect(byLabel["Shot"] != nil)
    }

    @Test func aiModelsReadAsTaskAndModel() {
        let shown = RecipeFields.display(.object(["framing": .string("claude|opus")]), key: AITaskRouting.key)
        #expect(shown.contains(":"))
        #expect(!shown.contains("|"))
    }
}
