import Foundation

/// Creative policy shared by a profile. Legacy app settings are only a
/// fallback until the profile is explicitly edited or safely seeded on save.
nonisolated struct ProfileEditingDefaults: Codable, Sendable, Hashable {
    var transitions = TransitionSettings()
    var podcast = PodcastEditingPolicy()
    var footage = FootageDefaults()
    var dubVoices: [String: String]?
    var clonedVoices: [String: String]?
    /// ElevenLabs voice id to the person the user says it is; empty for nobody.
    var voiceOwners: [String: String]?
    /// The voice that says a drawing's script (Technique analysis commentary).
    var commentaryVoice: String?
    /// ElevenLabs voice id to the footage a clone made here was cloned from.
    var clonedVoiceSources: [String: ClonedVoiceSource]?
    /// Generate warns when a transcript whose words reach the reel is not
    /// reviewed (docs/Talking-Head-Plan.md, 2d). Nil = on.
    var warnUnreviewedTranscripts: Bool?

    /// The Settings toggle's value: nil reads as on, and on is stored as nil.
    var warnsUnreviewedTranscripts: Bool {
        get { warnUnreviewedTranscripts ?? true }
        set { warnUnreviewedTranscripts = newValue ? nil : false }
    }

    enum CodingKeys: String, CodingKey {
        case transitions, podcast, footage
        case dubVoices = "dub_voices"
        case clonedVoices = "cloned_voices"
        case voiceOwners = "voice_owners"
        case commentaryVoice = "commentary_voice"
        case clonedVoiceSources = "cloned_voice_sources"
        case warnUnreviewedTranscripts = "warn_unreviewed_transcripts"
    }

    init() {}

    init(seedingFrom settings: AppSettings) {
        transitions = settings.transitions
        podcast = PodcastEditingPolicy(settings.podcast)
        footage = FootageDefaults(settings)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        transitions = try container.decodeIfPresent(TransitionSettings.self, forKey: .transitions) ?? TransitionSettings()
        podcast = try container.decodeIfPresent(PodcastEditingPolicy.self, forKey: .podcast) ?? PodcastEditingPolicy()
        footage = try container.decodeIfPresent(FootageDefaults.self, forKey: .footage) ?? FootageDefaults()
        dubVoices = try container.decodeIfPresent([String: String].self, forKey: .dubVoices)
        clonedVoices = try container.decodeIfPresent([String: String].self, forKey: .clonedVoices)
        voiceOwners = try container.decodeIfPresent([String: String].self, forKey: .voiceOwners)
        commentaryVoice = try container.decodeIfPresent(String.self, forKey: .commentaryVoice)
        // Entry by entry, so one bad entry never drops the others.
        clonedVoiceSources = (try? container.decodeIfPresent([String: LenientSource].self, forKey: .clonedVoiceSources))?
            .compactMapValues(\.value)
        warnUnreviewedTranscripts = try? container.decodeIfPresent(Bool.self, forKey: .warnUnreviewedTranscripts)
    }
}

/// Decodes one entry, or nil when it is not an object.
private nonisolated struct LenientSource: Decodable {
    let value: ClonedVoiceSource?
    init(from decoder: Decoder) throws { value = try? ClonedVoiceSource(from: decoder) }
}

/// Where a clone made in Clip Builder came from. Every field is optional:
/// it travels in the synced profile document, where older apps may write
/// part of it.
nonisolated struct ClonedVoiceSource: Codable, Sendable, Hashable {
    /// Source file names, the one most speech came from first.
    var videos: [String]?
    /// Seconds of speech sent.
    var seconds: Double?
    var removedNoise: Bool?
    var clonedAt: Date?

    enum CodingKeys: String, CodingKey {
        case videos, seconds
        case removedNoise = "removed_noise"
        case clonedAt = "cloned_at"
    }

    init(videos: [String]? = nil, seconds: Double? = nil, removedNoise: Bool? = nil, clonedAt: Date? = nil) {
        self.videos = videos
        self.seconds = seconds
        self.removedNoise = removedNoise
        self.clonedAt = clonedAt
    }

    /// Field by field: a value a newer app writes differently is skipped,
    /// not the whole entry.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        videos = try? container.decodeIfPresent([String].self, forKey: .videos)
        seconds = try? container.decodeIfPresent(Double.self, forKey: .seconds)
        removedNoise = try? container.decodeIfPresent(Bool.self, forKey: .removedNoise)
        clonedAt = try? container.decodeIfPresent(Date.self, forKey: .clonedAt)
    }

    /// "1m 48s from Interview.mov", "+1 more" for several videos; nil when nothing is known.
    var summary: String? {
        let length = seconds.flatMap { value -> String? in
            guard value.isFinite, value >= 1, value < 1_000_000 else { return nil }
            let whole = Int(value.rounded())
            return whole < 60 ? "\(whole) s" : whole % 60 == 0 ? "\(whole / 60)m" : "\(whole / 60)m \(whole % 60)s"
        }
        let names = (videos ?? []).filter { !$0.isEmpty }
        let from = names.first.map { first in names.count > 1 ? "\(first) +\(names.count - 1) more" : first }
        switch (length, from) {
        case let (length?, from?): return "\(length) from \(from)"
        case let (length?, nil): return "\(length) of speech"
        case let (nil, from?): return "from \(from)"
        default: return nil
        }
    }
}
