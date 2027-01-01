import Foundation
import Synchronization

/// App-level (profile-independent) settings — mirrors data/app_settings.json
/// from the Python app. Creative defaults remain Codable for older builds
/// and as a fallback for profiles without an editing document.
nonisolated struct AppSettings: Codable, Sendable {
    var supabaseURL: String?
    var supabasePublishableKey: String?
    static let defaultSupabaseURL = "https://nekytkrbudqttttazhgo.supabase.co"
    // Public configuration only. Sessions are stored exclusively in Keychain.
    static let defaultSupabasePublishableKey = "sb_publishable_b4Q9R20qEWUCIiX1oxDtyg_Bk8QWIvE"
    var teamSyncURL: String { supabaseURL ?? Self.defaultSupabaseURL }
    var teamSyncKey: String { supabasePublishableKey ?? Self.defaultSupabasePublishableKey }
    var builderAgent = BuilderAgentLimits()
    var analysisMode: String = "visual"          // visual | speech
    var transcribeProvider: String = "apple"     // apple (SpeechAnalyzer) — cloud providers can be added later
    var transcribeModel: String = ""
    var transcribeHint: String = ""
    var transcribeLanguage: String = ""          // empty = auto/current locale
    /// `WordTiming` raw value; nil = the recognizer's own word times.
    var wordTiming: String?
    var wordTimingChoice: WordTiming {
        get { wordTiming.flatMap(WordTiming.init(rawValue:)) ?? .recognizer }
        set { wordTiming = newValue == .recognizer ? nil : newValue.rawValue }
    }
    /// What transcribes when nothing asks: `transcribeProvider` and, for
    /// ElevenLabs, `transcribeModel`; Apple carries the default word timing.
    var transcriptionEngine: TranscriptionEngine {
        get {
            transcribeProvider == ElevenLabsScribe.provider
                ? .elevenLabs(ElevenLabsScribe.Model(rawValue: transcribeModel) ?? .v3) : .apple(wordTimingChoice)
        }
        set {
            switch newValue {
            case .apple(let timing):
                transcribeProvider = "apple"
                transcribeModel = ""
                wordTimingChoice = timing
            case .elevenLabs(let model):
                transcribeProvider = ElevenLabsScribe.provider
                transcribeModel = model.rawValue
            }
        }
    }
    var theme: String = "default"
    var ai: AIConfig = AIConfig()
    var instagram: InstagramSettings = InstagramSettings()
    var transitions: TransitionSettings = TransitionSettings()
    var podcast: PodcastSettings = PodcastSettings()

    enum CodingKeys: String, CodingKey {
        case supabaseURL = "supabase_url"
        case supabasePublishableKey = "supabase_publishable_key"
        case builderAgent = "builder_agent"
        case analysisMode = "analysis_mode"
        case transcribeProvider = "transcribe_provider"
        case transcribeModel = "transcribe_model"
        case transcribeHint = "transcribe_hint"
        case transcribeLanguage = "whisper_language"
        case wordTiming = "word_timing"
        case theme
        case ai
        case instagram
        case transitions
        case podcast
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        supabaseURL = try container.decodeIfPresent(String.self, forKey: .supabaseURL)
        supabasePublishableKey = try container.decodeIfPresent(String.self, forKey: .supabasePublishableKey)
        builderAgent = try container.decodeIfPresent(BuilderAgentLimits.self, forKey: .builderAgent) ?? BuilderAgentLimits()
        analysisMode = try container.decodeIfPresent(String.self, forKey: .analysisMode) ?? "visual"
        let provider = try container.decodeIfPresent(String.self, forKey: .transcribeProvider) ?? "apple"
        // Python's local provider is faster-whisper; this app transcribes with
        // Apple SpeechAnalyzer instead.
        transcribeProvider = provider == "whisper" ? "apple" : provider
        transcribeModel = try container.decodeIfPresent(String.self, forKey: .transcribeModel) ?? ""
        transcribeHint = try container.decodeIfPresent(String.self, forKey: .transcribeHint) ?? ""
        transcribeLanguage = try container.decodeIfPresent(String.self, forKey: .transcribeLanguage) ?? ""
        wordTiming = try container.decodeIfPresent(String.self, forKey: .wordTiming)
        theme = try container.decodeIfPresent(String.self, forKey: .theme) ?? "default"
        ai = try container.decodeIfPresent(AIConfig.self, forKey: .ai) ?? AIConfig()
        instagram = try container.decodeIfPresent(InstagramSettings.self, forKey: .instagram) ?? InstagramSettings()
        transitions = try container.decodeIfPresent(TransitionSettings.self, forKey: .transitions)
            ?? TransitionSettings()
        podcast = try container.decodeIfPresent(PodcastSettings.self, forKey: .podcast) ?? PodcastSettings()
    }
}

nonisolated struct PodcastSettings: Codable, Sendable {
    var deadAirSeconds = 1.5
    var fillerRunSeconds = 2.0
    var reviewCutsByDefault = true
    var highlightThreshold = 7.0
    var highlightMaxSeconds = 30.0 {
        didSet { highlightMaxSeconds = Self.clampHighlightSeconds(highlightMaxSeconds) }
    }

    static func clampHighlightSeconds(_ value: Double) -> Double {
        value.isFinite ? min(120, max(5, value)) : 30
    }
    var speakerHoldSeconds = 1.5
    /// What detected pauses and filler runs start as.
    var cleanupCutPolicy = CleanupCutPolicy.acceptDeadAir
    /// Captions are translated to this language on the Mac as soon as a
    /// transcript lands; "" = only when asked in the transcript editor.
    var autoTranslateLanguage = ""

    enum CodingKeys: String, CodingKey {
        case deadAirSeconds = "dead_air_seconds"
        case fillerRunSeconds = "filler_run_seconds"
        case reviewCutsByDefault = "review_cuts_by_default"
        case highlightThreshold = "highlight_threshold"
        case highlightMaxSeconds = "highlight_max_seconds"
        case speakerHoldSeconds = "speaker_hold_seconds"
        case cleanupCutPolicy = "cleanup_cut_policy"
        case autoTranslateLanguage = "auto_translate_language"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deadAirSeconds = min(10, max(0.5, try container.decodeIfPresent(Double.self, forKey: .deadAirSeconds) ?? 1.5))
        fillerRunSeconds = min(10, max(0.5, try container.decodeIfPresent(Double.self, forKey: .fillerRunSeconds) ?? 2))
        reviewCutsByDefault = try container.decodeIfPresent(Bool.self, forKey: .reviewCutsByDefault) ?? true
        highlightThreshold = min(10, max(0, try container.decodeIfPresent(Double.self, forKey: .highlightThreshold) ?? 7))
        highlightMaxSeconds = Self.clampHighlightSeconds(try container.decodeIfPresent(Double.self, forKey: .highlightMaxSeconds) ?? 30)
        speakerHoldSeconds = min(5, max(0.5, try container.decodeIfPresent(Double.self, forKey: .speakerHoldSeconds) ?? 1.5))
        cleanupCutPolicy = try container.decodeIfPresent(CleanupCutPolicy.self, forKey: .cleanupCutPolicy) ?? .acceptDeadAir
        autoTranslateLanguage = try container.decodeIfPresent(String.self, forKey: .autoTranslateLanguage) ?? ""
    }
}

/// Transition rendering knobs. `xfadeDuration` replaces the render engine's
/// old hardcoded 0.5s crossfade — action edits live at 0.1-0.3s. Flash cuts
/// and action recipe bridges carry their own fixed timings.
nonisolated struct TransitionSettings: Codable, Sendable, Hashable {
    /// Seconds a regular crossfade (xfade) overlaps — 0.1 (snappy) to 1.0.
    var xfadeDuration: Double = 0.35
    /// Mix synthesized whoosh/impact/slash sounds under action transitions.
    var sfxEnabled: Bool = true
    /// Snap wizard cut boundaries to detected music beats after planning.
    var beatSnap: Bool = true

    enum CodingKeys: String, CodingKey {
        case xfadeDuration = "xfade_duration"
        case sfxEnabled = "sfx_enabled"
        case beatSnap = "beat_snap"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        xfadeDuration = try container.decodeIfPresent(Double.self, forKey: .xfadeDuration) ?? 0.35
        xfadeDuration = min(1.0, max(0.1, xfadeDuration))
        sfxEnabled = try container.decodeIfPresent(Bool.self, forKey: .sfxEnabled) ?? true
        beatSnap = try container.decodeIfPresent(Bool.self, forKey: .beatSnap) ?? true
    }
}

/// Instagram integration settings — app-level (browser cookies and Meta app
/// credentials are per-machine, not per-brand-profile). The Meta app SECRET
/// and OAuth tokens never live here: app_settings.json is plaintext and
/// shared with the Python app; secrets go to the Keychain (Phase 4).
nonisolated struct InstagramSettings: Codable, Sendable {
    var metaAppID: String = ""
    var redirectURI: String = ""
    var cookieSource: String = "none"     // none | safari | chrome | firefox | file
    var cookieFilePath: String = ""
    var fetchLimit: Int = 12
    var connections: [InstagramConnection] = []
    var connectedUsername: String = ""    // Legacy migration only
    var connectedIGUserID: String = ""    // Legacy migration only
    var tokenFlavor: String = "facebook"
    var tokenExpiresAt: Date?
    var tokenRefreshedAt: Date?
    /// Checkout of the peace-grappler repo whose committed reports backfill
    /// the Reports tab's history (empty = ~/repos/peace-grappler if present).
    var peaceGrapplerRepoPath: String = ""

    var isGraphConnected: Bool { !connections.isEmpty }

    func connection(for username: String) -> InstagramConnection? {
        connections.first { $0.username.caseInsensitiveCompare(username) == .orderedSame }
    }

    enum CodingKeys: String, CodingKey {
        case metaAppID = "meta_app_id"
        case redirectURI = "redirect_uri"
        case cookieSource = "cookie_source"
        case cookieFilePath = "cookie_file_path"
        case fetchLimit = "fetch_limit"
        case connections
        case connectedUsername = "connected_username"
        case connectedIGUserID = "connected_ig_user_id"
        case tokenFlavor = "token_flavor"
        case tokenExpiresAt = "token_expires_at"
        case tokenRefreshedAt = "token_refreshed_at"
        case peaceGrapplerRepoPath = "peace_grappler_repo_path"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        metaAppID = try container.decodeIfPresent(String.self, forKey: .metaAppID) ?? ""
        redirectURI = try container.decodeIfPresent(String.self, forKey: .redirectURI) ?? ""
        cookieSource = try container.decodeIfPresent(String.self, forKey: .cookieSource) ?? "none"
        cookieFilePath = try container.decodeIfPresent(String.self, forKey: .cookieFilePath) ?? ""
        fetchLimit = try container.decodeIfPresent(Int.self, forKey: .fetchLimit) ?? 12
        connections = try container.decodeIfPresent([InstagramConnection].self, forKey: .connections) ?? []
        connectedUsername = try container.decodeIfPresent(String.self, forKey: .connectedUsername) ?? ""
        connectedIGUserID = try container.decodeIfPresent(String.self, forKey: .connectedIGUserID) ?? ""
        tokenFlavor = try container.decodeIfPresent(String.self, forKey: .tokenFlavor) ?? "facebook"
        tokenExpiresAt = try container.decodeIfPresent(Date.self, forKey: .tokenExpiresAt)
        tokenRefreshedAt = try container.decodeIfPresent(Date.self, forKey: .tokenRefreshedAt)
        peaceGrapplerRepoPath = try container.decodeIfPresent(String.self, forKey: .peaceGrapplerRepoPath) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(metaAppID, forKey: .metaAppID)
        try container.encode(redirectURI, forKey: .redirectURI)
        try container.encode(cookieSource, forKey: .cookieSource)
        try container.encode(cookieFilePath, forKey: .cookieFilePath)
        try container.encode(fetchLimit, forKey: .fetchLimit)
        try container.encode(connections, forKey: .connections)
        try container.encode(peaceGrapplerRepoPath, forKey: .peaceGrapplerRepoPath)
        // Keep a failed Keychain migration retryable until it succeeds.
        if connections.isEmpty, !connectedUsername.isEmpty {
            try container.encode(connectedUsername, forKey: .connectedUsername)
            try container.encode(connectedIGUserID, forKey: .connectedIGUserID)
            try container.encode(tokenFlavor, forKey: .tokenFlavor)
            try container.encodeIfPresent(tokenExpiresAt, forKey: .tokenExpiresAt)
            try container.encodeIfPresent(tokenRefreshedAt, forKey: .tokenRefreshedAt)
        }
    }
}

/// AI routing config: which provider handles each task, plus per-provider
/// binary path / default model overrides. Same shape as the "ai" block in
/// the Python app's settings.
nonisolated struct AIConfig: Codable, Sendable {
    var tasks: [String: String] = [:]                      // task → provider key
    /// task → model, so two tasks on the same provider can use different
    /// models (planning on Sonnet while parsing runs on Haiku).
    var taskModels: [String: String] = [:]
    var providers: [String: AIProviderSettings] = [:]      // provider key → overrides
    /// Dispatch-plan prompts the user muted with "remember my choices"
    /// ("analyze", "generate"). Reset from Settings → AI.
    var mutedDispatchPlans: [String] = []
    var preferOnDevice: Bool = true
    var onDeviceOverrides: [String: Bool] = [:]
    var onDeviceAgreement: [String: Double] = [:]
    /// Minutes a provider is skipped by automatic dispatch after it fails
    /// (sign-in, quota, unavailable, CLI error). 0 disables.
    var providerCooldownMinutes: Int = 15
    /// Non-secret, Mac-local speech settings. The API key lives only in the keychain.
    var elevenLabs: ElevenLabsSettings?
    /// Non-secret, Mac-local lip sync settings. The Sync Labs key lives only in the keychain.
    var lipSync: LipSyncSettings?
    /// Monthly limits on paid services; going over asks first.
    var paidLimits: PaidLimits?
    /// What finds fighters' bodies in fight footage: a `FighterPose.Backend`
    /// raw value. Nil is the bundled fighter model.
    var bodyDetector: String?
    /// The dub defaults this Mac was given once (`DubDefaults.version`,
    /// docs/Dub-All-Recipes-Plan.md); nil before. Settings can change them after.
    var dubDefaultsVersion: Int?
    /// The same for the ElevenLabs model alone (`DubDefaults.elevenLabsVersion`):
    /// stamped only once the account's answer is known, so a launch with
    /// no key, offline or with a keychain error tries again later.
    var elevenLabsDefaultsVersion: Int?

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preferOnDevice = try container.decodeIfPresent(Bool.self, forKey: .preferOnDevice) ?? true
        onDeviceAgreement = try container.decodeIfPresent([String: Double].self, forKey: .onDeviceAgreement) ?? [:]
        onDeviceOverrides = try container.decodeIfPresent([String: Bool].self, forKey: .onDeviceOverrides) ?? [:]
        tasks = try container.decodeIfPresent([String: String].self, forKey: .tasks) ?? [:]
        taskModels = try container.decodeIfPresent([String: String].self, forKey: .taskModels) ?? [:]
        providers = try container.decodeIfPresent([String: AIProviderSettings].self, forKey: .providers) ?? [:]
        mutedDispatchPlans = try container.decodeIfPresent([String].self, forKey: .mutedDispatchPlans) ?? []
        providerCooldownMinutes = try container.decodeIfPresent(Int.self, forKey: .providerCooldownMinutes) ?? 15
        elevenLabs = try container.decodeIfPresent(ElevenLabsSettings.self, forKey: .elevenLabs)
        lipSync = try container.decodeIfPresent(LipSyncSettings.self, forKey: .lipSync)
        paidLimits = try container.decodeIfPresent(PaidLimits.self, forKey: .paidLimits)
        bodyDetector = try container.decodeIfPresent(String.self, forKey: .bodyDetector)
        dubDefaultsVersion = try container.decodeIfPresent(Int.self, forKey: .dubDefaultsVersion)
        elevenLabsDefaultsVersion = try container.decodeIfPresent(Int.self, forKey: .elevenLabsDefaultsVersion)
    }

    enum CodingKeys: String, CodingKey {
        case tasks, providers
        case providerCooldownMinutes = "provider_cooldown_minutes"
        case preferOnDevice = "prefer_on_device"
        case onDeviceAgreement = "on_device_agreement"
        case onDeviceOverrides = "on_device_overrides"
        case taskModels = "task_models"
        case mutedDispatchPlans = "muted_dispatch_plans"
        case elevenLabs = "eleven_labs"
        case lipSync = "lip_sync"
        case paidLimits = "paid_limits"
        case bodyDetector = "body_detector"
        case dubDefaultsVersion = "dub_defaults_version"
        case elevenLabsDefaultsVersion = "eleven_labs_defaults_version"
    }
}

nonisolated struct ElevenLabsSettings: Codable, Sendable, Equatable {
    var model = "eleven_multilingual_v2"
    var stability = 0.5
    var similarity = 0.75
    var concurrency = 2
    /// `DubDelivery.style` of the line being said (`saying`), never saved.
    var delivery: String?
}

nonisolated struct LipSyncSettings: Codable, Sendable, Equatable {
    /// A `LipSync.Model` raw value.
    var model = LipSync.Model.fallback.rawValue
}

nonisolated struct AIProviderSettings: Codable, Sendable, Equatable {
    var bin: String?
    var model: String?
}

/// Static provider/task metadata ported from ai_cli.py.
nonisolated enum AICatalog {
    // "wizard" stays the planning task's key for config back-compat.
    static let tasks = AITask.configurable.map(\.rawValue)

    static let taskLabels: [String: String] = [
        "image_generation": "Image Generation",
        "builder_agent": "Builder editing",
        "route": "Wizard routing",
        "analysis": "Video analysis",
        "people": "People detection",
        "exchanges": "Podcast exchanges",
        "highlights": "Podcast highlights",
        "proofread": "Transcript proofreading",
        "topic_names": "Topic names",
        "framing": "Camera focus choice",
        "broll": "B-roll placement",
        "wizard": "Reel planning",
        "critique": "Reel critique",
        "research": "Reels research",
        "fight_research": "Fight research",
        "person_research": "Person research",
        "parse": "Request parsing",
        "captions": "Caption generation",
        "hooks": "Hook alternatives",
        "tag_text": "Name tag text",
        "overlay_text": "Overlay text",
        "overlay_fill": "Overlay fill",
        "story_card": "Fight story card",
        "distill": "Lesson distillation",
        "fight_lessons": "Fight scoring lessons",
        "technique": "Technique analysis",
        "fight_moments": "Fight moments",
        "overlay": "Overlay extraction",
        "naming": "File naming",
        "curate": "AI favorites",
        "search": "Library search",
        "soundbites": "Soundbite finding",
        "mood_passages": "Find all moods",
        "cover": "Cover frame picking",
        "dedupe": "Duplicate detection",
        "trim": "Trim suggestion",
        "gap": "Content gap report",
        "report": "AI Report",
        "assist": "Page Assistant",
        "onboard": "Profile starter",
        "translate": "Translation",
        "dub_translation": "Dub translation",
    ]

    static let taskDefaults: [String: String] = [
        "image_generation": "gemini",
        "route": "claude",
        "analysis": "claude",
        "people": "claude",
        "exchanges": "claude",
        "highlights": "claude",
        "proofread": "claude",
        "topic_names": "claude",
        "framing": "claude",
        "broll": "claude",
        "wizard": "claude",
        "critique": "claude",
        "research": "claude",
        "fight_research": "claude",
        "person_research": "claude",
        "parse": "claude",
        "captions": "claude",
        "hooks": "claude",
        "tag_text": "claude",
        "overlay_text": "claude",
        "overlay_fill": "claude",
        "story_card": "claude",
        "distill": "claude",
        "fight_lessons": "claude",
        "technique": "claude",
        "fight_moments": "claude",
        "overlay": "claude",
        "naming": "claude",
        "curate": "claude",
        "search": "claude",
        "soundbites": "claude",
        "mood_passages": "claude",
        "cover": "claude",
        "dedupe": "claude",
        "trim": "claude",
        "gap": "claude",
        "report": "claude",
        "assist": "claude",
        "onboard": "claude",
        "translate": "claude",
        "dub_translation": "claude",
    ]

    /// The smart dispatcher's preferred chains: best first, each a
    /// concrete (provider, model). The dispatcher walks a chain skipping
    /// providers whose CLI isn't installed; the same order drives mid-run
    /// failover when a provider errors out. Antigravity uses the subscription;
    /// Gemini CLI stays last as the API-key fallback.
    static let recommendedChains: [String: [(provider: String, model: String)]] = [
        "image_generation": [("gemini", "gemini-3.8-flash")],
        "route": [("claude", "claude-haiku-4-5-20251001"),
                  ("antigravity", "gemini-3.8-flash-medium"),
                  ("codex", "gpt-5.6-luna"),
                  ("gemini", "gemini-3.8-flash")],
        // Frame tagging: multimodal with low thinking — 30 images/video.
        "analysis": [("antigravity", "gemini-3.8-flash-low"),
                     ("claude", "claude-sonnet-5-5"),
                     ("claude", "claude-haiku-4-5-20251001"),
                     ("codex", "gpt-5.6-sol"),
                     ("gemini", "gemini-3.8-flash")],
        // People detection looks at a handful of frames: the same
        // multimodal chain as tagging.
        "people": [("antigravity", "gemini-3.8-flash-low"),
                   ("claude", "claude-sonnet-5-5"),
                   ("claude", "claude-haiku-4-5-20251001"),
                   ("codex", "gpt-5.6-sol"),
                   ("gemini", "gemini-3.8-flash")],
        // Podcast exchanges group a transcript: text reasoning, no frames.
        "exchanges": [("claude", "claude-sonnet-5-5"),
                      ("antigravity", "gemini-3.1-pro-high"),
                      ("codex", "gpt-6-astra"),
                      ("qwen", "qwen3-coder-plus"),
                      ("kimi", "kimi-code/kimi-for-coding"),
                      ("gemini", "gemini-3.1-pro-preview")],
        "broll": [("claude", "claude-sonnet-5-5"),
                  ("antigravity", "gemini-3.1-pro-high"),
                  ("codex", "gpt-6-astra"),
                  ("qwen", "qwen3-coder-plus"),
                  ("kimi", "kimi-code/kimi-for-coding"),
                  ("gemini", "gemini-3.1-pro-preview")],
        "highlights": [("claude", "claude-sonnet-5-5"),
                       ("antigravity", "gemini-3.1-pro-high"),
                       ("codex", "gpt-6-astra"),
                       ("qwen", "qwen3-coder-plus"),
                       ("kimi", "kimi-code/kimi-for-coding"),
                       ("gemini", "gemini-3.1-pro-preview")],
        "proofread": [("claude", "claude-sonnet-5-5"),
                       ("antigravity", "gemini-3.1-pro-high"),
                       ("codex", "gpt-6-astra"),
                       ("qwen", "qwen3-coder-plus"),
                       ("kimi", "kimi-code/kimi-for-coding"),
                       ("gemini", "gemini-3.1-pro-preview")],
        // Short titles from another language, one call per transcript.
        "topic_names": [("claude", "claude-sonnet-5-5"),
                        ("antigravity", "gemini-3.8-flash-medium"),
                        ("codex", "gpt-5.6-sol"),
                        ("gemini", "gemini-3.8-flash")],
        "framing": [("claude", "claude-sonnet-5-5"),
                    ("antigravity", "gemini-3.1-pro-high"),
                    ("codex", "gpt-6-astra"),
                    ("qwen", "qwen3-coder-plus"),
                    ("kimi", "kimi-code/kimi-for-coding"),
                    ("gemini", "gemini-3.1-pro-preview")],
        // Planning is the run's brain: strongest reasoning first — Fable at
        // maximum thinking (AIService raises the thinking budget for it).
        "wizard": [("claude", "claude-fable-5-1"),
                   ("claude", "claude-opus-5-5"),
                   ("antigravity", "gemini-3.1-pro-high"),
                   ("codex", "gpt-6-astra"),
                   ("kimi", "kimi-code/kimi-for-coding"),
                   ("qwen", "qwen3-coder-plus"),
                   ("gemini", "gemini-3.1-pro-preview")],
        // Post-render critique: a multimodal judge that watches the rendered
        // frames. Deliberately leads with a DIFFERENT model than planning so
        // the planner isn't grading its own work.
        "fight_moments": [("claude", "claude-sonnet-5-5"),
                          ("antigravity", "gemini-3.1-pro-high"),
                          ("gemini", "gemini-3.1-pro-preview")],
        "technique": [("claude", "claude-sonnet-5-5"),
                      ("antigravity", "gemini-3.1-pro-high"),
                      ("claude", "claude-fable-5-1"),
                      ("gemini", "gemini-3.1-pro-preview")],
        "critique": [("claude", "claude-sonnet-5-5"),
                     ("antigravity", "gemini-3.1-pro-high"),
                     ("claude", "claude-fable-5-1"),
                     ("gemini", "gemini-3.1-pro-preview")],
        "research": [("claude", "claude-sonnet-5-5"),
                     ("antigravity", "gemini-3.8-flash-medium"),
                     ("codex", "gpt-5.6-luna"),
                     ("qwen", "qwen3-coder-flash"),
                     ("kimi", "kimi-code/kimi-for-coding"),
                     ("gemini", "gemini-3.8-flash")],
        // Person research: prefer the Claude CLI's live web tools.
        "person_research": [("claude", "claude-sonnet-5-5"),
                            ("antigravity", "gemini-3.1-pro-high"),
                            ("gemini", "gemini-3.1-pro-preview")],
        // Fight research: turns crawled fan chatter into the reel's story —
        // strong summarization matters more than speed.
        "fight_research": [("claude", "claude-sonnet-5-5"),
                           ("antigravity", "gemini-3.1-pro-high"),
                           ("codex", "gpt-6-astra"),
                           ("qwen", "qwen3-coder-plus"),
                           ("kimi", "kimi-code/kimi-for-coding"),
                           ("gemini", "gemini-3.1-pro-preview")],
        // Structured extraction: fast + cheap is plenty.
        "parse": [("claude", "claude-haiku-4-5-20251001"),
                  ("antigravity", "gemini-3.8-flash-medium"),
                  ("codex", "gpt-5.6-luna"),
                  ("qwen", "qwen3-coder-flash"),
                  ("kimi", "kimi-code/kimi-for-coding"),
                  ("gemini", "gemini-3.8-flash")],
        "captions": [("claude", "claude-haiku-4-5-20251001"),
                     ("antigravity", "gemini-3.8-flash-medium"),
                     ("codex", "gpt-5.6-luna"),
                     ("qwen", "qwen3-coder-flash"),
                     ("kimi", "kimi-code/kimi-for-coding"),
                     ("gemini", "gemini-3.8-flash")],
        "hooks": [("claude", "claude-haiku-4-5-20251001"),
                  ("antigravity", "gemini-3.8-flash-medium"),
                  ("codex", "gpt-5.6-luna"),
                  ("qwen", "qwen3-coder-flash"),
                  ("kimi", "kimi-code/kimi-for-coding"),
                  ("gemini", "gemini-3.8-flash")],
        "tag_text": [("claude", "claude-haiku-4-5-20251001"),
                     ("antigravity", "gemini-3.8-flash-medium"),
                     ("codex", "gpt-5.6-luna"),
                     ("qwen", "qwen3-coder-flash"),
                     ("kimi", "kimi-code/kimi-for-coding"),
                     ("gemini", "gemini-3.8-flash")],
        "overlay_text": [("claude", "claude-haiku-4-5-20251001"),
                         ("antigravity", "gemini-3.8-flash-medium"),
                         ("codex", "gpt-5.6-luna"),
                         ("qwen", "qwen3-coder-flash"),
                         ("kimi", "kimi-code/kimi-for-coding"),
                         ("gemini", "gemini-3.8-flash")],
        "overlay_fill": [("claude", "claude-haiku-4-5-20251001"),
                         ("antigravity", "gemini-3.8-flash-medium"),
                         ("codex", "gpt-5.6-luna"),
                         ("qwen", "qwen3-coder-flash"),
                         ("kimi", "kimi-code/kimi-for-coding"),
                         ("gemini", "gemini-3.8-flash")],
        "story_card": [("claude", "claude-haiku-4-5-20251001"),
                       ("antigravity", "gemini-3.8-flash-medium"),
                       ("codex", "gpt-5.6-luna"),
                       ("qwen", "qwen3-coder-flash"),
                       ("kimi", "kimi-code/kimi-for-coding"),
                       ("gemini", "gemini-3.8-flash")],
        "distill": [("claude", "claude-fable-5-1"),
                    ("claude", "claude-sonnet-5-5"),
                    ("antigravity", "gemini-3.1-pro-high"),
                    ("codex", "gpt-6-astra"),
                    ("kimi", "kimi-code/kimi-for-coding"),
                    ("qwen", "qwen3-coder-plus"),
                    ("gemini", "gemini-3.1-pro-preview")],
        "fight_lessons": [("claude", "claude-fable-5-1"),
                           ("claude", "claude-sonnet-5-5"),
                           ("antigravity", "gemini-3.1-pro-high"),
                           ("codex", "gpt-6-astra"),
                           ("kimi", "kimi-code/kimi-for-coding"),
                           ("qwen", "qwen3-coder-plus"),
                           ("gemini", "gemini-3.1-pro-preview")],
        // Reading overlay layout from one image: multimodal, precision over
        // speed — a stronger model gets positions and colors right.
        "overlay": [("claude", "claude-sonnet-5-5"),
                    ("antigravity", "gemini-3.1-pro-high"),
                    ("antigravity", "gemini-3.8-flash-medium"),
                    ("gemini", "gemini-3.1-pro-preview"),
                    ("gemini", "gemini-3.8-flash")],
        // File Name Wizard: one short name from stored metadata — text-only,
        // fast + cheap is plenty.
        "naming": [("claude", "claude-haiku-4-5-20251001"),
                   ("antigravity", "gemini-3.8-flash-medium"),
                   ("codex", "gpt-5.6-luna"),
                   ("qwen", "qwen3-coder-flash"),
                   ("kimi", "kimi-code/kimi-for-coding"),
                   ("gemini", "gemini-3.8-flash")],
        // AI Favorites judges scenes against the taste rubric — taste judgment,
        // not extraction, so a stronger text model leads.
        "curate": [("claude", "claude-sonnet-5-5"),
                   ("antigravity", "gemini-3.1-pro-high"),
                   ("codex", "gpt-6-astra"),
                   ("qwen", "qwen3-coder-plus"),
                   ("kimi", "kimi-code/kimi-for-coding"),
                   ("gemini", "gemini-3.1-pro-preview")],
        // Natural-language scene search: interactive, so latency wins.
        "search": [("claude", "claude-haiku-4-5-20251001"),
                   ("antigravity", "gemini-3.8-flash-medium"),
                   ("codex", "gpt-5.6-luna"),
                   ("qwen", "qwen3-coder-flash"),
                   ("kimi", "kimi-code/kimi-for-coding"),
                   ("gemini", "gemini-3.8-flash")],
        // Quote extraction from a transcript: structured text work.
        "soundbites": [("claude", "claude-haiku-4-5-20251001"),
                       ("antigravity", "gemini-3.8-flash-medium"),
                       ("codex", "gpt-5.6-luna"),
                       ("qwen", "qwen3-coder-flash"),
                       ("kimi", "kimi-code/kimi-for-coding"),
                       ("gemini", "gemini-3.8-flash")],
        // Every mood in one answer: a small model spreads itself thin.
        "mood_passages": [("claude", "claude-sonnet-5-5"),
                          ("antigravity", "gemini-3.1-pro-high"),
                          ("gemini", "gemini-3.1-pro-preview")],
        // Cover frame picking looks at candidate frames: multimodal + cheap.
        "cover": [("antigravity", "gemini-3.8-flash-medium"),
                  ("claude", "claude-sonnet-5-5"),
                  ("claude", "claude-haiku-4-5-20251001"),
                  ("gemini", "gemini-3.8-flash")],
        // Duplicate detection compares sampled frames across videos.
        "dedupe": [("antigravity", "gemini-3.8-flash-medium"),
                   ("claude", "claude-sonnet-5-5"),
                   ("antigravity", "gemini-3.1-pro-high"),
                   ("gemini", "gemini-3.8-flash"),
                   ("gemini", "gemini-3.1-pro-preview")],
        // Trim suggestion skims sparse frames for filler vs. content.
        "trim": [("antigravity", "gemini-3.8-flash-medium"),
                 ("claude", "claude-sonnet-5-5"),
                 ("claude", "claude-haiku-4-5-20251001"),
                 ("gemini", "gemini-3.8-flash")],
        "report": [("claude", "claude-sonnet-5-5"),
                   ("antigravity", "gemini-3.1-pro-high"),
                   ("gemini", "gemini-3.1-pro-preview")],
        // Ask AI: ranks a page's suggestions or reads one typed request,
        // under a 12 s cap, so the same short chain as the AI Report.
        "assist": [("claude", "claude-sonnet-5-5"),
                   ("antigravity", "gemini-3.1-pro-high"),
                   ("gemini", "gemini-3.1-pro-preview")],
        // Content gap report reasons over the whole library's state.
        "gap": [("claude", "claude-sonnet-5-5"),
                ("antigravity", "gemini-3.1-pro-high"),
                ("codex", "gpt-6-astra"),
                ("qwen", "qwen3-coder-plus"),
                ("kimi", "kimi-code/kimi-for-coding"),
                ("gemini", "gemini-3.1-pro-preview")],
        // Profile starter writes the brand's founding rubric — one-shot
        // quality matters most.
        "onboard": [("claude", "claude-fable-5-1"),
                    ("claude", "claude-sonnet-5-5"),
                    ("antigravity", "gemini-3.1-pro-high"),
                    ("codex", "gpt-6-astra"),
                    ("gemini", "gemini-3.1-pro-preview")],
        // Captions and transcripts: many short texts, so a small model.
        "translate": [("claude", "claude-haiku-4-5-20251001"),
                      ("antigravity", "gemini-3.8-flash-low"),
                      ("codex", "gpt-5.6-luna"),
                      ("gemini", "gemini-3.8-flash")],
        // What people hear. On 26 real passages Sonnet made a third of
        // Haiku's mistakes, in 5 s (docs/Fast-Translation-Plan.md).
        "dub_translation": [("claude", "claude-sonnet-5-5"),
                            ("antigravity", "gemini-3.8-flash-medium"),
                            ("codex", "gpt-5.6-sol"),
                            ("gemini", "gemini-3.8-flash")],
    ]

    /// Tasks that take the catalog's model for their provider when the user
    /// (or the team) has chosen none, instead of the provider's own default:
    /// a small default model fails at these outright. A chosen model still wins.
    static let recommendedWhenUnset: Set<String> = ["route", "technique", "fight_moments", "mood_passages", "dub_translation", "topic_names"]

    /// The model a task runs on with `provider` when none is chosen for the
    /// task; nil means the provider's own model applies.
    static func unsetModel(task: String, provider: String) -> String? {
        guard recommendedWhenUnset.contains(task) else { return nil }
        return recommendedChains[task]?.first(where: { $0.provider == provider })?.model
    }

    /// The catalog's top pick, regardless of which providers are installed.
    static func topRecommended(task: String) -> (provider: String, model: String) {
        if let entry = recommendedChains[task]?.first { return entry }
        let key = taskDefaults[task] ?? "claude"
        return (key, provider(key)?.defaultModel ?? "")
    }

    struct Provider: Sendable {
        var key: String
        var label: String
        var bin: String
        var defaultModel: String
        var supportsImages: Bool
        var models: [String]
    }

    /// Friendly display names so raw model IDs never reach the UI.
    static let modelDisplayNames: [String: String] = [
        "claude-haiku-4-5-20251001": "Haiku 4.5",
        "claude-sonnet-4-6": "Sonnet 4.6",
        "claude-opus-4-8": "Opus 4.8",
        "claude-fable-5": "Fable 5",
        "claude-fable-5-1": "Fable 5.1",
        "claude-sonnet-5-5": "Sonnet 5.5",
        "claude-opus-5-5": "Opus 5.5",
        "gemini-3.8-flash": "Gemini 3.8 Flash",
        "gemini-3.8-flash-high": "Gemini 3.8 Flash (High)",
        "gemini-3.8-flash-medium": "Gemini 3.8 Flash (Medium)",
        "gemini-3.8-flash-low": "Gemini 3.8 Flash (Low)",
        "gemini-3.1-pro-high": "Gemini 3.1 Pro (High)",
        "gemini-3.1-pro-low": "Gemini 3.1 Pro (Low)",
        "gemini-3.5-flash": "Gemini 3.5 Flash",
        "gemini-3.1-pro-preview": "Gemini 3.1 Pro (preview)",
        "gemini-2.5-flash-lite": "Gemini 2.5 Flash Lite",
        "gemini-2.5-flash": "Gemini 2.5 Flash",
        "gemini-2.0-flash": "Gemini 2.0 Flash",
        "gemini-2.5-pro": "Gemini 2.5 Pro",
        "gpt-5-nano": "GPT-5 nano",
        "gpt-5-mini": "GPT-5 mini",
        "gpt-5-codex": "GPT-5 Codex",
        "gpt-5": "GPT-5",
        "o3-mini": "o3-mini",
        "o3": "o3",
        "gpt-5.5": "GPT-5.5",
        "gpt-5.6-luna": "GPT-5.6 Luna",
        "gpt-5.6-terra": "GPT-5.6 Terra",
        "gpt-5.6-sol": "GPT-5.6 Sol",
        "gpt-6-astra": "GPT-6 Astra",
        "qwen3-coder-flash": "Qwen3 Coder Flash",
        "qwen3-coder-plus": "Qwen3 Coder Plus",
        "kimi-code/kimi-for-coding": "Kimi for Coding",
    ]

    static func modelDisplayName(_ model: String) -> String {
        modelDisplayNames[model] ?? discoveredModel(model)?.name ?? model
    }

    /// The CLI's one-line description of a discovered model, for help text.
    static func modelDescription(_ model: String) -> String? {
        discoveredModel(model)?.description
    }

    // MARK: - Discovered models (what the CLIs offer right now)

    /// What discovery found, by provider key; empty until the app asks.
    private static let discoveredStore = Mutex<[String: DiscoveredProviderModels]>([:])

    static var discovered: [String: DiscoveredProviderModels] {
        discoveredStore.withLock { $0 }
    }

    static func applyDiscovered(_ found: [String: DiscoveredProviderModels]) {
        discoveredStore.withLock { $0 = found }
    }

    private static func discoveredModel(_ id: String) -> DiscoveredModel? {
        discoveredStore.withLock { store in
            for entry in store.values {
                if let model = entry.models.first(where: { $0.id == id }) { return model }
            }
            return nil
        }
    }

    /// The models a picker offers for a provider: what its CLI lists now,
    /// in the CLI's order, then the catalog's entries it did not mention
    /// (kept so stored settings that name them stay selectable).
    static func models(for providerKey: String) -> [String] {
        let found = discovered[providerKey]?.models.map(\.id) ?? []
        let catalog = provider(providerKey)?.models ?? []
        return found + catalog.filter { !found.contains($0) }
    }

    /// False only when the provider's CLI gave a complete list and this
    /// model is not on it — the dispatcher then swaps or skips it.
    static func offers(provider providerKey: String, model: String) -> Bool {
        guard let entry = discovered[providerKey], entry.authoritative else { return true }
        return entry.models.contains { $0.id == model }
    }

    static let providers: [Provider] = [
        Provider(key: "claude", label: "Claude Code", bin: "claude",
                 defaultModel: "claude-haiku-4-5-20251001", supportsImages: true,
                 models: ["claude-haiku-4-5-20251001", "claude-sonnet-5-5", "claude-opus-5-5",
                          "claude-fable-5-1", "claude-sonnet-4-6", "claude-opus-4-8", "claude-fable-5"]),
        // Gemini 4 (Argon, September 30, 2026) has no public model id yet.
        Provider(key: "gemini", label: "Gemini CLI", bin: "gemini",
                 defaultModel: "gemini-3.8-flash", supportsImages: true,
                 models: ["gemini-2.5-flash-lite", "gemini-2.5-flash", "gemini-3.5-flash", "gemini-3.8-flash",
                          "gemini-2.0-flash", "gemini-2.5-pro", "gemini-3.1-pro-preview"]),
        Provider(key: "antigravity", label: "Antigravity CLI", bin: "agy",
                 defaultModel: "gemini-3.8-flash-medium", supportsImages: true,
                 models: ["gemini-3.8-flash-high", "gemini-3.8-flash-medium", "gemini-3.8-flash-low",
                          "gemini-3.1-pro-high", "gemini-3.1-pro-low"]),
        // The 5.6 family and Astra are what the installed Codex CLI lists
        // (~/.codex/models_cache.json); the GPT-5 and o3 ids stay for
        // settings that still name them.
        Provider(key: "codex", label: "Codex CLI", bin: "codex",
                 defaultModel: "gpt-5.6-luna", supportsImages: true,
                 models: ["gpt-5.6-luna", "gpt-5.6-terra", "gpt-5.6-sol", "gpt-5.5", "gpt-6-astra",
                          "gpt-5-nano", "gpt-5-mini", "o3-mini", "gpt-5-codex", "o3", "gpt-5"]),
        Provider(key: "qwen", label: "Qwen Code", bin: "qwen",
                 defaultModel: "qwen3-coder-plus", supportsImages: false,
                 models: ["qwen3-coder-flash", "qwen3-coder-plus"]),
        Provider(key: "kimi", label: "Kimi Code CLI", bin: "kimi",
                 defaultModel: "kimi-code/kimi-for-coding", supportsImages: false,
                 models: ["kimi-code/kimi-for-coding"]),
    ]

    static func provider(_ key: String) -> Provider? {
        providers.first { $0.key == key }
    }
}

/// Persists app settings + active profile name under the data folder.
/// Default data folder is `~/Documents/ClipBuilder/data`; point it at a
/// clip-builder checkout's `data/` folder to share databases with the
/// Python app.
nonisolated enum SettingsStore {
    static let dataFolderDefaultsKey = "ClipBuilderDataFolder"

    /// In-process override used by the test suite. It never touches the
    /// persisted defaults, so a killed test run cannot leave the user's app
    /// pointed at a temporary folder.
    nonisolated(unsafe) static var dataFolderOverride: String?

    /// The custom data folder, if any: the process override first, then the
    /// user default (also settable per launch via `-ClipBuilderDataFolder`).
    /// A folder on an external or unmounted volume is ignored (see
    /// `rejectedDataFolder`): the databases and caches must live on the
    /// internal disk, where SQLite writes and thumbnail reads stay fast.
    static var customDataFolder: URL? {
        let custom = dataFolderOverride ?? UserDefaults.standard.string(forKey: dataFolderDefaultsKey)
        guard let custom, !custom.isEmpty else { return nil }
        if let rejection = dataFolderRejection(forPath: custom) {
            rejectionLock.withLock { rejectedDataFolder = rejection }
            return nil
        }
        return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// A configured data folder that failed validation, with the reason. Set
    /// the first time `customDataFolder` resolves; the app reads it once at
    /// launch to explain the fallback to the default folder.
    struct DataFolderRejection: Equatable, Sendable {
        var path: String
        var reason: String
    }

    private static let rejectionLock = NSLock()
    nonisolated(unsafe) private static var rejectedDataFolder: DataFolderRejection?
    nonisolated(unsafe) private static var rejectionCache: [String: DataFolderRejection?] = [:]

    /// Returns and clears the launch-time rejection, if any.
    static func takeRejectedDataFolder() -> DataFolderRejection? {
        rejectionLock.withLock {
            defer { rejectedDataFolder = nil }
            return rejectedDataFolder
        }
    }

    /// Why `path` cannot be the data folder, or nil when it is acceptable.
    /// The result is cached per path: `dataDirectory` is read on every
    /// database and cache lookup and must not stat the disk each time.
    static func dataFolderRejection(forPath path: String) -> DataFolderRejection? {
        if let cached = rejectionLock.withLock({ rejectionCache[path] }) { return cached }
        let rejection = validateDataFolderVolume(path)
        rejectionLock.withLock { rejectionCache[path] = rejection }
        return rejection
    }

    private static func validateDataFolderVolume(_ path: String) -> DataFolderRejection? {
        let expanded = (path as NSString).expandingTildeInPath
        let fm = FileManager.default
        // The folder itself may not exist yet; judge the nearest existing
        // ancestor, which is on the same volume.
        var url = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        while !fm.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
        }
        if url.path == "/Volumes" {
            return DataFolderRejection(path: path, reason: "its volume is not mounted")
        }
        let keys: Set<URLResourceKey> = [.volumeIsInternalKey, .volumeIsRemovableKey,
                                         .volumeIsEjectableKey, .volumeIsLocalKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        if values.volumeIsLocal == false {
            return DataFolderRejection(path: path, reason: "it is on a network volume")
        }
        if values.volumeIsInternal == false || values.volumeIsRemovable == true
            || values.volumeIsEjectable == true {
            return DataFolderRejection(path: path, reason: "it is on an external drive")
        }
        return nil
    }

    static var dataDirectory: URL {
        customDataFolder ?? ProfileStore.profilesDirectory.appendingPathComponent("data", isDirectory: true)
    }

    /// This channel's settings file; the other channel's sits beside it.
    static var settingsURL: URL { settingsURL(channel: .current) }
    static func settingsURL(channel: AppChannel) -> URL {
        dataDirectory.appendingPathComponent(channel.settingsFileName)
    }
    static var activeProfileURL: URL { dataDirectory.appendingPathComponent("active_profile.json") }
    static var profilesDBDirectory: URL { dataDirectory.appendingPathComponent("profiles_db", isDirectory: true) }
    static var cacheDirectory: URL { dataDirectory.appendingPathComponent(".cache", isDirectory: true) }

    /// This channel's library for the profile; the other channel's sits
    /// beside it (`<profile>.db` and `<profile>.beta.db`).
    static func databaseURL(profileName: String, channel: AppChannel = .current) -> URL {
        profilesDBDirectory.appendingPathComponent(channel.libraryFileName(profile: ProfileStore.sanitize(profileName)))
    }

    /// Saved taste-exemplar frames: taste/<profile>/exemplar-*.jpg.
    static func tasteFramesDirectory(profileName: String) -> URL {
        dataDirectory.appendingPathComponent("taste/\(ProfileStore.sanitize(profileName))",
                                             isDirectory: true)
    }

    /// Per-account Instagram cache: thumbs/<media_id>.jpg, videos/<media_id>.mp4.
    static func instagramCacheDirectory(username: String) -> URL {
        cacheDirectory.appendingPathComponent("instagram/\(ProfileStore.sanitize(username))", isDirectory: true)
    }

    static func loadSettings() -> AppSettings {
        KeptFile.read(AppSettings.self, from: settingsURL) ?? AppSettings()
    }

    static func save(_ settings: AppSettings) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try KeptFile.write(encoder.encode(settings), to: settingsURL) }
        catch { ErrorLog.record("Settings", "Could not save: \(error.localizedDescription)") }
    }

    static func loadActiveProfileName() -> String? {
        guard let data = try? Data(contentsOf: activeProfileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object["name"] as? String
    }

    static func saveActiveProfileName(_ name: String) {
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: ["name": name]) {
            try? data.write(to: activeProfileURL, options: .atomic)
        }
    }
}
