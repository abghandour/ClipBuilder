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
            dub: unique(project.dub.isEmpty ? editing.footage.profileDubLanguages : project.dub))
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

    /// The language the video is spoken in, from every source that knows
    /// it, in this order: the user's choice, the active transcript set's
    /// language (`transcriptLanguage`), the video's own record (detection,
    /// or the transcript it was stamped from, which may be another set's
    /// now), else the project's one spoken language. The render's last
    /// guard (`Database.runSpokenLanguages`) reads the same, so what a
    /// run leaves out is what the render leaves out.
    /// Unlike `transcriptionLanguage` a guess counts here: it decides what is
    /// not dubbed, where dubbing the video into its own language costs money
    /// for nothing (docs/Dub-All-Recipes-Plan.md).
    static func spokenLanguage(for video: VideoRecord?, languages: ProjectLanguages,
                               transcriptLanguage: String? = nil) -> String {
        func clean(_ value: String?) -> String? {
            let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed.replacingOccurrences(of: "_", with: "-")
        }
        if let video {
            let source = video.languageSource
            if source == VideoLanguage.Source.user.rawValue, let own = clean(video.language) { return own }
            if let transcript = clean(transcriptLanguage) { return transcript }
            if let own = clean(video.language) { return own }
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

    /// One code per language, the first given ("en" beside "en-US" goes).
    static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-") }
            .filter { !$0.isEmpty && seen.insert(LanguageFamily.base($0)).inserted }
    }

    static func languageCode(_ locale: String) -> String {
        Locale(identifier: locale).language.languageCode?.identifier ?? locale
    }

    static func podcastCandidates(_ spoken: [String]) -> [String] {
        unique(spoken + ["en-US", "pt-BR"])
    }
}

extension Database {
    /// The active original transcripts' languages of `videoIDs`, read as
    /// `fetchTranscriptFacts` reads them (the store's `transcriptFacts`).
    func activeTranscriptLanguages(videoIDs: [Int64]) throws -> [Int64: String] {
        guard !videoIDs.isEmpty else { return [:] }
        let rows = try connection.query("""
            SELECT video_id, MIN(language) AS language FROM transcripts
            WHERE \(Self.activeTranscriptPredicate) AND is_translation = 0
              AND video_id IN (\(videoIDs.map { _ in "?" }.joined(separator: ", ")))
            GROUP BY video_id
            """, videoIDs.map(SQLValue.integer))
        var result: [Int64: String] = [:]
        for row in rows {
            guard let id = row["video_id"]?.intValue, let language = row["language"]?.stringValue, !language.isEmpty else { continue }
            result[id] = language
        }
        return result
    }

    /// The spoken language a run on `videoIDs` leaves out of its dubs, as
    /// the store reads it before the run (`AppStore.runSpokenLanguages`):
    /// each video's language by `ProjectLanguageResolver.spokenLanguage`
    /// with its active transcript's, one only when every video agrees. A
    /// video this library no longer has makes it unknown (none).
    func runSpokenLanguages(videoIDs: [Int64], project: ProjectLanguages) throws -> [String] {
        var videos: [VideoRecord] = []
        for id in videoIDs {
            guard let video = try video(id: id) else { return [] }
            videos.append(video)
        }
        guard !videos.isEmpty else { return [] }
        return LanguageTarget.runSpokenLanguages(videos: videos, project: project,
                                                 transcriptLanguages: try activeTranscriptLanguages(videoIDs: videoIDs))
    }
}
