import Foundation

/// Per-language transcript review (docs/Talking-Head-Plan.md, phase 1).
/// Rules in `TranscriptReview`; storage in Database+TranscriptReviews.
extension AppStore {
    /// Each video's active transcript set: every language present with its
    /// review state, plus each of `languages` that it lacks (`.missing`).
    /// Hashing runs on the Database actor, off the main actor.
    func transcriptReviewState(videos: [Int64], languages: [String] = [])
        async -> [Int64: [TranscriptReview.Language: TranscriptReview.State]] {
        guard let database, !videos.isEmpty else { return [:] }
        return (try? await database.transcriptReviewStates(videoIDs: videos, languages: languages)) ?? [:]
    }

    /// One set of one video (nil: the active set), for the transcript editor.
    func transcriptReviewStates(videoID: Int64, transcriptionKey: String?, languages: [String] = [])
        async -> [TranscriptReview.Language: TranscriptReview.State] {
        guard let database else { return [:] }
        return (try? await database.transcriptReviewStates(videoID: videoID, transcriptionKey: transcriptionKey,
                                                           languages: languages)) ?? [:]
    }

    /// Who marks a review: the Team Sync account when attached, else the
    /// Mac user's name; nil when neither is known.
    var transcriptReviewer: String? {
        let name = currentHighlightAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    func setTranscriptReviewed(_ reviewed: Bool, videoID: Int64, transcriptionKey: String?,
                               language: TranscriptReview.Language) async {
        guard let database else { return }
        do {
            if reviewed {
                try await database.markTranscriptReviewed(videoID: videoID, transcriptionKey: transcriptionKey,
                                                          language: language, reviewedBy: transcriptReviewer)
            } else {
                try await database.unmarkTranscriptReview(videoID: videoID, transcriptionKey: transcriptionKey, language: language)
            }
            transcriptReviewsVersion &+= 1
        } catch {
            presentError(reviewed ? "Could not mark the transcript reviewed" : "Could not unmark the transcript review", error)
        }
    }

    /// Runs the user's own text edit of `languages` in one set (nil: the
    /// active set) and re-stamps the reviews of those that were reviewed
    /// before it, so a hand correction keeps a language reviewed. Only the
    /// edited languages: translations rewritten afterwards (automatic
    /// translation) fall to "changed since review". Call it around the
    /// database write alone, before anything queues an AI rewrite.
    @discardableResult
    func restampingTranscriptReviews<T>(videoID: Int64, transcriptionKey: String?,
                                        languages: Set<TranscriptReview.Language>,
                                        _ edit: () async throws -> T) async throws -> T {
        guard let database, !languages.isEmpty else { return try await edit() }
        let reviewed = (try? await database.reviewedTranscriptLanguages(videoID: videoID, transcriptionKey: transcriptionKey)) ?? []
        // The spoken language matches by is_translation alone.
        let touched = reviewed.filter { language in
            languages.contains { $0.isTranslation == language.isTranslation && (!$0.isTranslation || $0.code == language.code) }
        }
        let result = try await edit()
        if !touched.isEmpty {
            do {
                try await database.restampTranscriptReviews(videoID: videoID, transcriptionKey: transcriptionKey,
                                                            languages: touched, reviewedBy: transcriptReviewer)
            } catch {
                NSLog("Transcript review re-stamp failed: %@", error.localizedDescription)
            }
            transcriptReviewsVersion &+= 1
        }
        return result
    }
}
