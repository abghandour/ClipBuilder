import Foundation
import Observation

/// Fill with AI on the Fixed Overlay rows: which rows just changed, so they
/// flash once. Keyed by form ("full", "express", "neo").
@Observable
final class OverlayFillModel {
    var flashed: [String: Set<String>] = [:]
    var flashToken = 0
}

extension AppStore {
    /// What Fill with AI tells the model besides the fields: the videos'
    /// transcripts (at most 2,500 words, start-weighted), type, recipe,
    /// brand and the overlay designs. Transcripts are read on the Database
    /// actor and cut down off the main actor.
    func overlayFillContext(videoIDs: [Int64], recipeName: String?, recipeKind: String?,
                            templates: [OverlayTemplate], currentDesign: String?) async -> OverlayFormFill.Context {
        let profile = activeProfile
        var context = OverlayFormFill.Context()
        context.recipeName = recipeName
        context.recipeKind = recipeKind
        context.brandName = profile.brandName
        context.brandDomain = profile.contentDomain
        context.tagline = profile.tagline
        context.designs = OverlayFieldCatalog.designs(templates)
        context.currentDesign = currentDesign
        let wanted = Set(videoIDs)
        let sources = videos.filter { wanted.contains($0.id) }
        context.videoTitles = sources.map { ($0.filename as NSString).deletingPathExtension }
        let types = Set(sources.compactMap { $0.type?.label })
        context.videoType = types.count == 1 ? types.first : nil
        guard let database, !sources.isEmpty else { return context }
        let footage = try? await OverlayWords.footage(videos: sources, database: database)
        let subjects = Set((footage ?? []).compactMap(\.subject))
        context.subject = subjects.count == 1 ? subjects.first : nil
        context.transcript = await Self.overlayFillTranscript(videos: sources, database: database)
        return context
    }

    @concurrent
    nonisolated static func overlayFillTranscript(videos: [VideoRecord], database: Database) async -> String {
        var transcripts: [OverlayFormFill.Transcript] = []
        for video in videos {
            guard let rows = try? await database.fetchTranscripts(videoID: video.id) else { continue }
            let text = rows.filter { !$0.isTranslation }.map(\.text).joined(separator: " ")
            transcripts.append(.init(title: (video.filename as NSString).deletingPathExtension, text: text))
        }
        return OverlayFormFill.excerpt(transcripts)
    }

    /// One call (30 s, two attempts) for the ticked fields. Throws when the
    /// call fails, is cancelled, or the reply holds no `fields` object.
    /// `parseFields`: what the reply is read for when it may hold more than
    /// was asked (a new design's text slots); nil reads `fields`.
    func proposeOverlayFill(fields: [OverlayFormFill.Field], parseFields: [OverlayFormFill.Field]? = nil,
                            current: OverlayFormFill.Values,
                            context: OverlayFormFill.Context, userPrompt: String) async throws -> [String: OverlayFormFill.Proposal] {
        let prompt = await Self.overlayFillPrompt(fields: fields, current: current, context: context, userPrompt: userPrompt)
        let reply = try await ai.call(prompt: prompt, task: .overlayFill, timeout: 30, maximumAttempts: 2)
        try Task.checkCancellation()
        guard let proposals = OverlayFormFill.parse(reply.text, fields: parseFields ?? fields) else { throw OverlayFillError.unusable }
        return proposals
    }

    @concurrent
    nonisolated static func overlayFillPrompt(fields: [OverlayFormFill.Field], current: OverlayFormFill.Values,
                                              context: OverlayFormFill.Context, userPrompt: String) async -> String {
        OverlayFormFill.prompt(fields: fields, current: current, context: context, userPrompt: userPrompt)
    }

    /// Rows of `form` that Apply changed flash the accent once.
    func flashOverlayFill(form: String, keys: Set<String>) {
        overlayFill.flashToken += 1
        let token = overlayFill.flashToken
        overlayFill.flashed[form] = keys
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if overlayFill.flashToken == token { overlayFill.flashed[form] = nil }
        }
    }
}

enum OverlayFillError: LocalizedError {
    case unusable

    var errorDescription: String? {
        switch self {
        case .unusable: "The model's answer could not be read."
        }
    }
}
