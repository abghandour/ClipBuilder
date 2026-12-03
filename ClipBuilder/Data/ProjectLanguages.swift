import Foundation

nonisolated struct ProjectLanguages: Codable, Sendable, Hashable {
    var spoken: [String] = []
    var captions: [String] = []
    var dub: [String] = []
    /// Proofread a video's first transcript by itself. Nil means on. It
    /// rides in the project's languages JSON, shared with the team; the
    /// resolver leaves it out, so it never changes a language comparison.
    var proofreadNewTranscripts: Bool? = nil
}

nonisolated enum ProjectLanguageResolver {
    static func resolve(project: ProjectLanguages?, profile: BrandProfile) -> ProjectLanguages {
        let editing = profile.editing ?? ProfileEditingDefaults()
        let project = project ?? ProjectLanguages()
        return ProjectLanguages(
            spoken: unique(project.spoken.isEmpty ? [editing.footage.language] : project.spoken),
            captions: unique(project.captions.isEmpty
                ? profile.captionLanguages + [editing.podcast.autoTranslateLanguage] : project.captions),
            dub: unique(project.dub.isEmpty ? [editing.footage.dubLanguage ?? ""] : project.dub))
    }

    static func transcriptionLanguage(for video: VideoRecord? = nil, languages: ProjectLanguages) -> String {
        // Only a language the user chose for the video forces the recognizer.
        // A transcribed or detected one is a guess from part of the file and
        // stays a hint: sampling and the coverage check decide.
        if let video, video.languageSource == VideoLanguage.Source.user.rawValue,
           let own = video.language, !own.isEmpty {
            return own.replacingOccurrences(of: "_", with: "-")
        }
        let spoken = unique(languages.spoken)
        return spoken.count == 1 ? spoken[0] : ""
    }

    /// The recognizers a transcription of this video can reach. A language
    /// the user chose for the video is the only one tried, so it is the only
    /// one needed; otherwise the file is sampled in every spoken language of
    /// the project, and each of those must be on this Mac.
    static func recognizerLanguages(for video: VideoRecord?, languages: ProjectLanguages) -> [String] {
        if let video, video.languageSource == VideoLanguage.Source.user.rawValue,
           let own = video.language, !own.isEmpty {
            return unique([own])
        }
        return unique(languages.spoken)
    }

    static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-") }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func languageCode(_ locale: String) -> String {
        Locale(identifier: locale).language.languageCode?.identifier ?? locale
    }

    static func podcastCandidates(_ spoken: [String]) -> [String] {
        unique(spoken + ["en-US", "pt-BR"])
    }
}
