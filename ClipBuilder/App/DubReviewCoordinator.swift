import Foundation

/// A wizard pauses at the root review without keeping synthesis work in a sheet.
/// A multi-language Generate reviews every dub language in one sheet before
/// any language renders (docs/Talking-Head-Plan.md, phase 2b).
@MainActor
final class DubReviewCoordinator {
    weak var store: AppStore?
    private var pending: [UUID: CheckedContinuation<DubReviewOutcome, Error>] = [:]
    private var finalizing: [UUID: UUID] = [:]

    func review(_ prepared: DubPreparation.Prepared, projectID: Int64?, profileName: String) async throws -> DubPreparation.Prepared {
        let outcome = try await reviewAll([prepared], overlay: nil, projectID: projectID, profileName: profileName)
        return outcome.prepared(prepared.settings.language) ?? outcome.languages[0]
    }

    /// Every language at once. A language whose every line was accepted in
    /// an earlier review, and whose overlay words are remembered (reviewed),
    /// goes straight through; the rest open one review.
    func reviewAll(_ languages: [DubPreparation.Prepared], overlay: DubOverlayTexts?, projectID: Int64?,
                   profileName: String) async throws -> DubReviewOutcome {
        try Task.checkCancellation()
        guard let store, store.activeProfile.profileName == profileName, !languages.isEmpty else { throw CancellationError() }
        var finished: [String: DubPreparation.Prepared] = [:]
        var remaining = languages
        if let database = store.database {
            let file = DubAcceptance.file(database: database.path)
            let accepted = await Task.detached { DubAcceptance.load(file) }.value
            // A language with freshly translated overlay words still opens the
            // review: its lines were accepted, its new title was not.
            let covered = languages.filter { prepared in
                DubAcceptance.covers(prepared.lines, accepted: accepted)
                    && overlay?.byLanguage[prepared.settings.language] == nil
            }
            for prepared in covered {
                let final = try await ElevenLabsDubUsage.withLogging(enabled: prepared.settings.engine == .elevenLabs,
                                                                     log: { _ in }) {
                    try await DubPreparation.finalize(prepared, database: database)
                }
                try Task.checkCancellation()
                guard store.activeProfile.profileName == profileName, store.database === database else {
                    throw CancellationError()
                }
                finished[prepared.settings.language] = final
            }
            remaining = languages.filter { prepared in !covered.contains { $0.settings.language == prepared.settings.language } }
            if !covered.isEmpty {
                let names = covered.map { DubLanguageChoices.languageName($0.settings.language) }
                store.logEvent("job", "Dub review skipped for \(ListFormatter.localizedString(byJoining: names)): every line was accepted in an earlier review.")
            }
        }
        func ordered(_ reviewed: [DubPreparation.Prepared]) -> [DubPreparation.Prepared] {
            languages.map { original in
                reviewed.first { $0.settings.language == original.settings.language }
                    ?? finished[original.settings.language] ?? original
            }
        }
        // Overlay words count as reviewed once remembered (the engine reads
        // them from the remembered translations, so `overlay` is nil then).
        let overlayToReview = overlay.flatMap { overlay -> DubOverlayTexts? in
            let open = remaining.map(\.settings.language)
            let byLanguage = overlay.byLanguage.filter { open.contains($0.key) }
            return byLanguage.isEmpty ? nil : DubOverlayTexts(originals: overlay.originals, byLanguage: byLanguage)
        }
        guard !remaining.isEmpty else { return DubReviewOutcome(languages: ordered([]), overlay: overlay) }
        try Task.checkCancellation()
        guard store.activeProfile.profileName == profileName else { throw CancellationError() }
        let id = UUID()
        let generation = store.profileGeneration
        let reviewed: DubReviewOutcome = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<DubReviewOutcome, Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending[id] = continuation
                let review = DubReview(languages: remaining, target: .render(id), profileGeneration: generation,
                                       overlay: overlayToReview)
                let project = store.projects.first { $0.id == projectID }
                let title = remaining.count > 1 ? "Review dubs" : "Review dub"
                store.jobs.start(.dub, title: title, project: project, profileGeneration: generation) { _ in
                    .dub(review)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
        var merged = overlay
        if let edited = reviewed.overlay {
            merged = merged ?? DubOverlayTexts(originals: edited.originals, byLanguage: [:])
            for (code, texts) in edited.byLanguage { merged?.byLanguage[code] = texts }
        }
        return DubReviewOutcome(languages: ordered(reviewed.languages), overlay: merged)
    }

    func isPending(_ id: UUID) -> Bool { pending[id] != nil }

    func finalizing(_ id: UUID, jobID: UUID) {
        guard isPending(id) else { store?.jobs.cancel(jobID); return }
        finalizing[id] = jobID
    }

    func apply(_ id: UUID, review: DubReview) {
        guard !review.languages.contains(where: { $0.lines.contains { $0.draft == true } }) else { return }
        finalizing[id] = nil
        pending.removeValue(forKey: id)?.resume(returning: DubReviewOutcome(languages: review.languages, overlay: review.overlay))
    }

    func cancel(_ id: UUID) {
        pending.removeValue(forKey: id)?.resume(throwing: CancellationError())
        if let jobID = finalizing.removeValue(forKey: id) { store?.jobs.cancel(jobID) }
        guard let store else { return }
        for job in store.jobs.items {
            if case .dub(let review) = job.result, review.target == .render(id) { store.jobs.dismiss(job.id) }
        }
    }
}
