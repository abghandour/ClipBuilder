import AppKit
import Foundation
import Testing

@testable import Clip_Builder

@Suite("Captured AI settings")
@MainActor
struct AISettingsTests {
    @Test("Person research has a visible task and a web-capable default")
    func personResearchCatalog() {
        #expect(AITask.configurable.contains(.personResearch))
        #expect(AICatalog.taskLabels["person_research"] == "Person research")
        #expect(AICatalog.taskDefaults["person_research"] == "claude")
        #expect(AICatalog.recommendedChains["person_research"]?.first?.provider == "claude")
        #expect(AICatalog.recommendedChains["person_research"]?.first?.model == "claude-sonnet-5-5")
        #expect(AICatalog.recommendedChains["person_research"]?.contains { $0.provider == "gemini" } == true)
    }

    @Test("AI routing uses local pairs, then the team, then catalog defaults")
    func routingPrecedence() async {
        var local = AIConfig()
        local.tasks["wizard"] = "codex"
        local.taskModels["wizard"] = "local-model"
        let team = ProfileAIRouting(tasks: ["wizard": "claude", "critique": "claude"],
                                    taskModels: ["wizard": "team-planner", "critique": "team-critic"])
        let effective = AIRoutingResolver.effectiveConfig(local: local, team: team)
        #expect(effective.tasks["wizard"] == "codex")
        #expect(effective.taskModels["wizard"] == "local-model")
        #expect(effective.tasks["critique"] == "claude")
        #expect(effective.taskModels["critique"] == "team-critic")
        #expect(effective.tasks["analysis"] == nil)
        #expect(effective.taskModels["analysis"] == nil)
        #expect(AIRoutingResolver.source(task: "wizard", local: local, team: team) == .localOverride)
        #expect(AIRoutingResolver.source(task: "critique", local: local, team: team) == .team)
        #expect(AIRoutingResolver.source(task: "analysis", local: local, team: team) == .catalogDefault)
        let ai = AIService(config: effective)
        #expect(await ai.providerKey(forTask: "analysis") == AICatalog.taskDefaults["analysis"])
        #expect(await ai.resolveProviderModel(task: "critique").model == "team-critic")
        #expect(local.tasks == ["wizard": "codex"])
        #expect(local.taskModels == ["wizard": "local-model"])
    }

    @Test("Routing flags prefer the top pair, then team or custom, and hide other catalog defaults")
    func routingFlags() {
        let task = "analysis"
        let top = AICatalog.topRecommended(task: task)
        var local = AIConfig()
        let customTeam = ProfileAIRouting(tasks: [task: top.provider], taskModels: [task: "team-model"])
        let recommendedTeam = ProfileAIRouting(tasks: [task: top.provider], taskModels: [task: top.model])

        #expect(AIRoutingResolver.flag(task: task, local: local, team: nil) == nil)
        #expect(AIRoutingResolver.flag(task: task, local: local, team: customTeam) == .team)
        #expect(AIRoutingResolver.flag(task: task, local: local, team: recommendedTeam) == .recommended)

        local.tasks[task] = top.provider
        local.taskModels[task] = "custom-model"
        #expect(AIRoutingResolver.flag(task: task, local: local, team: recommendedTeam) == .custom)
        #expect(AIRoutingResolver.flag(task: task, local: local, team: nil) == .custom)
        local.taskModels[task] = top.model
        #expect(AIRoutingResolver.flag(task: task, local: local, team: customTeam) == .recommended)
        #expect(AIRoutingResolver.flag(task: task, local: local, team: nil) == .recommended)
        // A matching model alone is not enough: the provider must also match.
        local.tasks[task] = "codex"
        #expect(AIRoutingResolver.flag(task: task, local: local, team: nil) == .custom)
        // An override without a model resolves via the provider's local default.
        local.tasks[task] = top.provider
        local.taskModels[task] = nil
        local.providers[top.provider] = AIProviderSettings(model: top.model)
        #expect(AIRoutingResolver.flag(task: task, local: local, team: customTeam) == .recommended)

        local = AIConfig()
        local.providers["claude"] = AIProviderSettings(model: "mac-default")
        #expect(AIRoutingResolver.flag(task: "route", local: local, team: nil) == .recommended)
        #expect(AIRoutingResolver.flag(task: "translate", local: local, team: nil) == nil)
        // Technique analysis ignores the provider's own model until one is
        // chosen for the task, and a choice still wins.
        #expect(AIRoutingResolver.flag(task: "technique", local: local, team: nil) == .recommended)
        #expect(AIRoutingResolver.choice(task: "technique", local: local, team: nil).model
                == AICatalog.topRecommended(task: "technique").model)
        local.tasks["technique"] = "claude"
        local.taskModels["technique"] = "claude-haiku-4-5-20251001"
        #expect(AIRoutingResolver.choice(task: "technique", local: local, team: nil).model == "claude-haiku-4-5-20251001")
        local.tasks["technique"] = nil
        local.taskModels["technique"] = nil
        local.providers = [:]
        #expect(AIRoutingResolver.flag(task: "translate", local: local, team: nil) == .recommended)
    }

    @Test("A local provider without a model never borrows the team's model")
    func routingProviderOverrideIsAPair() async {
        var local = AIConfig()
        local.tasks["wizard"] = "codex"
        local.tasks["critique"] = "claude"
        local.providers["codex"] = AIProviderSettings(model: "mac-default")
        let team = ProfileAIRouting(tasks: ["wizard": "claude", "critique": "claude"],
                                    taskModels: ["wizard": "team-planner", "critique": "team-critic"])
        let effective = AIRoutingResolver.effectiveConfig(local: local, team: team)
        #expect(effective.taskModels["wizard"] == nil)
        #expect(effective.taskModels["critique"] == nil)
        let ai = AIService(config: effective)
        let choice = await ai.resolveProviderModel(task: "wizard")
        #expect(choice.provider == "codex")
        #expect(choice.model == "mac-default")
        #expect(await ai.resolveProviderModel(task: "critique").model == AICatalog.provider("claude")?.defaultModel)
    }

    @Test("Routing resolution copies every non-routing field unchanged and does not seed defaults")
    func routingPreservesLocalSettings() throws {
        var local = AIConfig()
        local.providers["claude"] = AIProviderSettings(bin: "/private/mac/claude", model: "mac-model")
        local.providerCooldownMinutes = 60
        local.preferOnDevice = false
        local.onDeviceOverrides = ["hashtags": true]
        local.onDeviceAgreement = ["hashtags": 0.85]
        local.mutedDispatchPlans = ["analyze"]
        let team = ProfileAIRouting(tasks: ["wizard": "codex"], taskModels: ["wizard": "team-model"])
        let effective = AIRoutingResolver.effectiveConfig(local: local, team: team)
        var original = try JSONDecoder().decode(SyncMapping.WireRow.self, from: JSONEncoder().encode(local))
        var resolved = try JSONDecoder().decode(SyncMapping.WireRow.self, from: JSONEncoder().encode(effective))
        for key in ["tasks", "task_models"] {
            original[key] = nil
            resolved[key] = nil
        }
        #expect(resolved == original)
        let legacy = AIRoutingResolver.effectiveConfig(local: local, team: nil)
        #expect(legacy.tasks.isEmpty && legacy.taskModels.isEmpty)
        #expect(AIRoutingResolver.source(task: "wizard", local: local, team: nil) == .catalogDefault)
    }

    @Test("Analysis settings preserve optional choices and notes")
    func analysisRoundTrip() throws {
        let value = AnalysisRunSettings(
            instructions: "Find the finish", sampleInterval: 2,
            includeTranscript: true, language: "pt", detectPeople: false, autoZoomUnframed: true,
            breakdownTags: ["action"], smartSampling: false, trimRange: [3, 45],
            notes: [.init(at: 8, note: "watch this")],
            provider: "claude", model: "chosen", videoPath: "/fixture.mp4", sourcePeople: ["a"],
            sourceProfile: "profile",
            modelPrompts: ["Tagging": .init(role: "Tagging", prompt: "Actual prompt")])
        #expect(
            AISettingsJSON.decode(AnalysisRunSettings.self, AISettingsJSON.encode(value)) == value)
        #expect(AISettingsEnvelope.keys(.options, kind: .analysis).contains("smartSampling"))
        // Rows saved before the field existed carry no key and must still decode.
        let legacy = AISettingsJSON.decode(
            AnalysisRunSettings.self, AISettingsJSON.encode(AnalysisRunSettings(instructions: "old")))
        #expect(legacy?.smartSampling == nil && legacy?.instructions == "old")
    }

    @Test("Wizard settings preserve all options without derived benchmarks")
    func wizardRoundTrip() throws {
        var options = WizardOptions()
        options.aiInstructions = "Tell a story"
        options.selectedRunIDs = [1, 2]
        options.sourcePeople = ["a"]
        options.modelOverride = "chosen"
        options.templateJSON = "{}"
        options.allowedTransitions = ["cut"]
        options.targetDurationSeconds = 30
        options.includeOutro = false
        let value = WizardRunSettings(
            options: options, stackLevel: "fine", sourceProfile: "profile",
            sourceVideoPaths: ["/a.mp4"], sourceSceneIDs: [3], builderDocumentJSON: "{}")
        let encoded = try #require(AISettingsJSON.encode(value))
        let decoded = try #require(AISettingsJSON.decode(WizardRunSettings.self, encoded))
        #expect(decoded.options.selectedRunIDs == value.options.selectedRunIDs)
        var expected = value
        var actual = decoded
        expected.options.selectedRunIDs = []
        actual.options.selectedRunIDs = []
        #expect(JSONSetting.dictionary(actual) == JSONSetting.dictionary(expected))
        #expect(!encoded.contains("accountBenchmarks"))
    }

    @Test("Envelope round trip and scopes omit unrelated fields")
    func envelopeRoundTrip() throws {
        let envelope = AISettingsEnvelope(
            kind: .analysis, sourceName: "Source", scopes: [.models],
            settings: JSONSetting.dictionary(
                AnalysisRunSettings(instructions: "private prompt", provider: "claude")))
        let decoded = try #require(
            AISettingsJSON.decode(AISettingsEnvelope.self, AISettingsJSON.encode(envelope)))
        #expect(decoded.settings == envelope.settings)
        #expect(decoded.settings["instructions"] == nil)
        #expect(decoded.scopes == [.models])
        #expect(decoded.settings["model"] == .null)
    }

    @Test("Scoped paste preserves every nonselected field")
    func scopeIsolation() throws {
        for kind in [AISettingsEnvelope.Kind.analysis, .wizard] {
            let current =
                kind == .analysis
                ? JSONSetting.dictionary(AnalysisRunSettings())
                : JSONSetting.dictionary(WizardOptions())
            for scope in AISettingsScope.allCases {
                var changed = current
                changed["instructions"] = .string("new")
                changed["aiInstructions"] = .string("new")
                changed["modelOverride"] = .string("new-model")
                changed["provider"] = .string("claude")
                let envelope = AISettingsEnvelope(
                    kind: kind, sourceName: "Test", scopes: [scope], settings: changed)
                let result = envelope.applying(
                    to: current, profile: "", videoPaths: [], runIDs: [], people: [], sceneIDs: [])
                let allowed = AISettingsEnvelope.keys(scope, kind: kind)
                for (key, value) in current where !allowed.contains(key) {
                    #expect(result.settings[key] == value)
                }
            }
        }
    }

    @Test("Missing sources are skipped and never widen an empty selection")
    func missingSources() throws {
        let original: [String: JSONSetting] = [
            "sourceProfile": .string("p"),
            "selectedRunIDs": .array([.number(1), .number(9)]),
            "sourceSceneIDs": .array([.number(8)]),
            "sourceVideoPaths": .array([.string("/gone.mp4")]),
            "sourcePeople": .array([.string("gone")]),
        ]
        let envelope = AISettingsEnvelope(
            kind: .wizard, sourceName: "Old", scopes: [.sources], settings: original)
        let result = envelope.applying(
            to: [:], profile: "p", videoPaths: [], runIDs: [1], people: [], sceneIDs: [])
        #expect(result.settings["selectedRunIDs"] == .array([.number(1)]))
        #expect(result.settings["sourceSceneIDs"] == .array([]))
        #expect(result.settings["sourcesRestricted"] == .bool(true))
        #expect(result.skipped.count == 4)
        let otherProfile = envelope.applying(
            to: [:], profile: "other", videoPaths: [], runIDs: [1, 9], people: [], sceneIDs: [8])
        #expect(otherProfile.settings["selectedRunIDs"] == .array([]))
    }

    @Test("A trim only applies to the original video")
    func trimIdentity() throws {
        let source = AnalysisRunSettings(trimRange: [10, 20], videoPath: "/a.mp4")
        let envelope = AISettingsEnvelope(
            kind: .analysis, sourceName: "A", scopes: [.options],
            settings: JSONSetting.dictionary(source)
        )
        let current = JSONSetting.dictionary(
            AnalysisRunSettings(trimRange: [2, 4], videoPath: "/b.mp4"))
        let result = envelope.applying(
            to: current, profile: "", videoPaths: [], runIDs: [], people: [], sceneIDs: [],
            sameVideo: "/b.mp4")
        #expect(result.settings["trimRange"] == current["trimRange"])
        #expect(result.settings["videoPath"] == .string("/b.mp4"))
        #expect(result.skipped == ["Trim range (different video)"])
    }

    @Test("Run snapshots and model details survive database reload")
    func persistedSnapshots() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        let settings = AnalysisRunSettings(instructions: "captured", includeTranscript: true)
        let role = AIRole(
            role: "Tagging",
            provenance: AIProvenance(provider: "claude", model: "test", at: Date(), fellBack: true))
        let runID = try await temp.database.saveAnalysis(
            videoID: videoID, runName: "Captured", instructions: "captured",
            sampleInterval: 2, notesJSON: nil, tagRanges: [:], moments: [], analyzedTags: [],
            provider: "claude", model: "test", mode: "visual", settings: settings, roles: [role])
        let runs = try await temp.database.fetchAnalysisRuns()
        let run = try #require(runs.first { $0.id == runID })
        #expect(AISettingsJSON.decode(AnalysisRunSettings.self, run.settingsJSON) == settings)
        #expect(AISettingsJSON.decode([AIRole].self, run.modelsJSON) == [role])
        let wizard = WizardRunSettings(options: WizardOptions())
        let outputID = try await temp.database.insertGeneratedVideo(
            path: "/output.mp4", duration: 12, timelineJSON: "{}",
            wizardProvider: "claude", wizardModel: "test", settings: wizard, roles: [role])
        let outputs = try await temp.database.fetchGeneratedVideos()
        let output = try #require(outputs.first { $0.id == outputID })
        #expect(
            AISettingsJSON.decode(WizardRunSettings.self, output.settingsJSON)?.options.useMusic
                == true)
        #expect(AISettingsJSON.decode([AIRole].self, output.modelsJSON) == [role])
    }

    @Test("Legacy runs retain the not-recorded state")
    func legacyRows() async throws {
        let temp = try await TempDatabase()
        _ = try await temp.seedVideo()
        let runs = try await temp.database.fetchAnalysisRuns()
        #expect(runs.first?.settingsJSON == nil)
        #expect(AIInfoEntry.notRecorded == "Settings not recorded for this run")
    }

    @Test("Model-only preference writes leave form options untouched")
    func preferenceIsolation() throws {
        let name = "AISettingsTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("music", forKey: WizardDefaults.audioModeKey)
        defaults.set("none", forKey: WizardDefaults.textModeKey)
        defaults.set("keep", forKey: "wizard.aiInstructions")
        AISettingsPreferences.write(
            ["modelOverride": .string("chosen")], kind: .wizard, scopes: [.models],
            defaults: defaults)
        #expect(defaults.string(forKey: "wizard.modelOverride") == "chosen")
        #expect(defaults.string(forKey: WizardDefaults.audioModeKey) == "music")
        #expect(defaults.string(forKey: WizardDefaults.textModeKey) == "none")
        #expect(defaults.string(forKey: "wizard.aiInstructions") == "keep")
    }

    @Test("Named pasted state persists until Clear restores profile defaults")
    func clearPastedWizard() throws {
        let name = "AISettingsClear.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var options = WizardOptions()
        options.modelOverride = "copied"
        options.framingCamera = "copied-camera"
        options.selectedRunIDs = [12]
        options.sourcesRestricted = true
        options.renderSettings.preset = .landscape4K
        options.pacing.cadence = .twoSeconds
        let snapshot = JSONSetting.dictionary(options)
        AISettingsPreferences.write(
            snapshot, kind: .wizard, sourceName: "My output", defaults: defaults)
        let reopened = try #require(UserDefaults(suiteName: name))
        #expect(reopened.string(forKey: AISettingsPreferences.sourceNameKey) == "My output")
        #expect(reopened.string(forKey: AISettingsPreferences.snapshotKey) != nil)
        let saved = try #require(
            AISettingsJSON.decode(
                WizardOptions.self, reopened.string(forKey: AISettingsPreferences.snapshotKey)))
        #expect(saved.renderSettings == options.renderSettings)
        #expect(saved.pacing == options.pacing)
        let profile = BrandProfile(name: "target")
        #expect(
            AISettingsPreferences.wizard(defaults: reopened, profile: profile)["pacing"]
                == snapshot["pacing"])
        AISettingsPreferences.clearWizardPaste(defaults: reopened)
        #expect(reopened.string(forKey: AISettingsPreferences.snapshotKey) == nil)
        #expect(reopened.string(forKey: AISettingsPreferences.sourceNameKey) == nil)
        #expect(reopened.string(forKey: "wizard.modelOverride") == nil)
        #expect(reopened.string(forKey: "wizard.selectedRunIDs") == nil)
        #expect(!reopened.bool(forKey: "wizard.limitToSelection"))
        let restored = AISettingsPreferences.wizard(defaults: reopened, profile: profile)
        #expect(
            restored["renderSettings"]
                == .object(JSONSetting.dictionary(profile.defaultRenderSettings)))
        #expect(restored["pacing"] == .object(JSONSetting.dictionary(profile.defaultPacing)))
        #expect(restored["sourcesRestricted"] == .bool(false))
    }

    @Test("Large generated prompts persist bounded previews and never enter envelopes")
    func boundedPrompts() async throws {
        let capture = AIRunCapture()
        let longPrompt = String(repeating: "x", count: 100_000)
        capture.append(AIProvenance(provider: "claude", task: "analysis"), prompt: longPrompt)
        let preview = try #require(capture.prompts.values.first)
        #expect(preview.preview.count == 2_000)
        #expect(preview.characterCount == 100_000)
        #expect(preview.truncated)
        let settings = AnalysisRunSettings(
            instructions: "Keep all of my instructions", modelPrompts: capture.prompts)
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        let id = try await temp.database.saveAnalysis(
            videoID: videoID, runName: "Bounded", instructions: settings.instructions,
            sampleInterval: 1, notesJSON: nil, tagRanges: [:], moments: [], analyzedTags: [],
            provider: "claude", model: nil, mode: "visual", settings: settings)
        let rows = try await temp.database.fetchAnalysisRuns()
        let json = try #require(rows.first { $0.id == id }?.settingsJSON)
        #expect(json.utf8.count < 10_000)
        #expect(AISettingsJSON.decode(AnalysisRunSettings.self, json) == settings)
        for kind in [AISettingsEnvelope.Kind.analysis, .wizard] {
            let envelope = AISettingsEnvelope(
                kind: kind, sourceName: "Bounded", scopes: [.prompts],
                settings: JSONSetting.dictionary(settings))
            #expect(envelope.settings["modelPrompts"] == nil)
        }
        let legacy = try #require(
            AISettingsJSON.decode(AIPromptPreview.self, AISettingsJSON.encode(longPrompt)))
        #expect(legacy.preview.count == 2_000)
        #expect(legacy.characterCount == 100_000)
    }

    @Test("Copying prompt text preserves an existing settings envelope")
    func copyTextPreservesEnvelope() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        guard board.setString("probe", forType: .string) else {
            print("Skipping pasteboard check: pasteboard service is unavailable")
            return
        }
        let envelope = AISettingsEnvelope(
            kind: .wizard, sourceName: "Saved settings", scopes: [.models],
            settings: ["modelOverride": .string("chosen")])
        AISettingsPasteboard.write(envelope, to: board)
        let original = try #require(board.data(forType: AISettingsPasteboard.type))
        AISettingsPasteboard.writeText("Prompt text", to: board)
        #expect(board.data(forType: AISettingsPasteboard.type) == original)
        #expect(board.string(forType: .string) == "Prompt text")
        #expect(AISettingsPasteboard.read(from: board)?.sourceName == "Saved settings")
    }

    @Test("Vendor logos only appear in the AI popup, beside a transcript's name and in Settings › AI")
    func logoCallSites() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let views = root.appendingPathComponent("ClipBuilder/Views")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: views.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            print(
                "Skipping logo call-site check: Views source directory is unavailable at \(views.path)"
            )
            return
        }
        let files = try #require(
            FileManager.default.enumerator(at: views, includingPropertiesForKeys: nil))
        // Asked for by the user on November 25, 2026: the mark of the model that made a
        // transcript, wherever the transcript in use is named.
        // Asked for on November 26, 2026: each service's mark in the Settings › AI sidebar.
        let transcriptNames: Set<String> = ["MiniTranscriptSetRow.swift", "AnalyzeView.swift", "AISettingsPanes.swift",
                                            // The Sources checklist's Transcript row, moved out of AnalyzeView on December 3, 2026.
                                            "FileAnalysisSection.swift"]
        for case let file as URL in files
        where file.pathExtension == "swift" && file.lastPathComponent != "AIInfoSheet.swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            if !transcriptNames.contains(file.lastPathComponent) {
                #expect(!source.contains("ProviderLogo("), "\(file.lastPathComponent)")
            }
            #expect(!source.contains("ProvenanceBadge("))
            #expect(!source.contains("ProvenanceRow("))
        }
    }
}

@Suite("AI call duration")
struct AIProvenanceDurationTests {
    @Test("duration survives the role JSON and legacy rows decode without it")
    func roundTrip() throws {
        let timed = AIProvenance(provider: "claude", model: "m", task: "wizard", at: Date(), duration: 12.34)
        let roles = [AIRole(role: "Plan", provenance: timed)]
        let decoded = try #require(AISettingsJSON.decode([AIRole].self, AISettingsJSON.encode(roles)))
        #expect(decoded.first?.provenance.duration == 12.34)
        let legacy = try #require(AISettingsJSON.decode(
            AIProvenance.self, #"{"provider":"claude","fellBack":false}"#))
        #expect(legacy.duration == nil && legacy.durationLabel == nil)
        #expect(AIResponse(text: "", provider: "claude", model: nil, task: "t", fellBack: false, duration: 3).provenance.duration == 3)
        #expect(timed.tooltip().contains("Took: 12 s"))
        #expect(!AIProvenance(provider: "claude").tooltip().contains("Took"))
    }
    @Test("labels read at a glance")
    func labels() {
        #expect(AIProvenance.durationLabel(0.84) == "0.8 s")
        #expect(AIProvenance.durationLabel(12.6) == "13 s")
        #expect(AIProvenance.durationLabel(125) == "2 min 05 s")
        #expect(AIProvenance.durationLabel(3790) == "1 h 03 min")
        #expect(AIProvenance.durationLabel(-1) == "0.0 s")
        #expect(AIProvenance.local(technique: "dhash", duration: 0.2).duration == 0.2)
        #expect(AIProvenance.appleSpeech(duration: 40).durationLabel == "40 s")
    }
}

extension AISettingsTests {
    @Test func pastedCaptionChoicesAreProfileScoped() throws {
        let suite = "CaptionPaste.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let choices: [String: JSONSetting] = ["captionPosition": .string("top"), "captionStyleID": .string("style-id")]
        AISettingsPreferences.write(choices, kind: .wizard, scopes: [.options], profileName: "First", defaults: defaults)
        let restored = AISettingsPreferences.wizard(defaults: defaults, profile: Fixtures.brand(name: "First"))
        #expect(restored["captionPosition"] == .string("top"))
        #expect(restored["captionStyleID"] == .string("style-id"))
        let other = AISettingsPreferences.wizard(defaults: defaults, profile: Fixtures.brand(name: "Second"))
        #expect(other["captionPosition"] == .null && other["captionStyleID"] == .null)
        AISettingsPreferences.write(["captionPosition": .null, "captionStyleID": .null],
            kind: .wizard, scopes: [.options], profileName: "First", defaults: defaults)
        #expect(WizardCaptionChoices.load(profileName: "First", defaults: defaults) == WizardCaptionChoices())
    }
}

extension AISettingsTests {
    /// Lip sync is paid: only a preset that asks for it leaves it on.
    @Test func aPresetWithoutLipSyncTurnsTheWizardToggleOff() throws {
        let suite = "LipSyncPreset.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for preset: [String: JSONSetting] in [["dubLanguage": .string("pt-BR")],
                                              ["dubLanguage": .string("pt-BR"), "lipSync": .null],
                                              ["dubLanguage": .string("pt-BR"), "lipSync": .bool(false)]] {
            defaults.set(true, forKey: "wizard.lipSync")
            AISettingsPreferences.write(preset, kind: .wizard, scopes: [.options], defaults: defaults)
            #expect(!defaults.bool(forKey: "wizard.lipSync"), "\(preset)")
        }
        // Nor does how another profile's dubs sound stay behind.
        let sound = ["wizard.dubRoomSound", "wizard.dubContext", "wizard.dubExpressive"]
        for key in sound { defaults.set(true, forKey: key) }
        AISettingsPreferences.write(["dubLanguage": .string("pt-BR"), "dubContext": .bool(true)], kind: .wizard, scopes: [.options], defaults: defaults)
        #expect(sound.map { defaults.bool(forKey: $0) } == [false, true, false])
        // Or how fast it plays.
        AISettingsPreferences.write(["reelSpeed": .number(1.15)], kind: .wizard, scopes: [.options], defaults: defaults)
        #expect(defaults.object(forKey: "wizard.reelSpeed") as? Double == 1.15)
        AISettingsPreferences.write(["dubLanguage": .string("pt-BR")], kind: .wizard, scopes: [.options], defaults: defaults)
        #expect(defaults.object(forKey: "wizard.reelSpeed") == nil)
        // Set back to Normal after a paste: the pasted speed does not return.
        AISettingsPreferences.write(["reelSpeed": .number(1.15)], kind: .wizard, scopes: [.options], defaults: defaults, recordSnapshot: true)
        let brand = BrandProfile(name: "Speed")
        #expect(AISettingsPreferences.wizard(defaults: defaults, profile: brand)["reelSpeed"] == .number(1.15))
        defaults.removeObject(forKey: "wizard.reelSpeed")
        #expect(AISettingsPreferences.wizard(defaults: defaults, profile: brand)["reelSpeed"] == .null)
        // Asked for with no key saved: stored off, so a key added later does not start it.
        AISettingsPreferences.write(["lipSync": .bool(true)], kind: .wizard, scopes: [.options], defaults: defaults,
                                    lipSyncKey: { false })
        #expect(!defaults.bool(forKey: "wizard.lipSync"))
        // A keychain that could not be read is not "no key".
        AISettingsPreferences.write(["lipSync": .bool(true)], kind: .wizard, scopes: [.options], defaults: defaults,
                                    lipSyncKey: { nil })
        #expect(defaults.bool(forKey: "wizard.lipSync"))
        AISettingsPreferences.write(["lipSync": .bool(true)], kind: .wizard, scopes: [.options], defaults: defaults,
                                    lipSyncKey: { true })
        #expect(defaults.bool(forKey: "wizard.lipSync"))
        // Another scope's paste is not a statement about the options.
        AISettingsPreferences.write(["modelOverride": .string("chosen")], kind: .wizard, scopes: [.models], defaults: defaults)
        #expect(defaults.bool(forKey: "wizard.lipSync"))
    }
}
