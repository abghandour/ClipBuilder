import Foundation

/// The last look at a dub before it renders, and so before lip sync is
/// asked for (and paid): every line is in this version's language and lies
/// inside this version's own passages (docs/Nano-Languages-Plan.md).
nonisolated enum DubVersionCheck {
    /// Clip times are rounded on the timeline; this is not a mix-up.
    static let tolerance = 0.15

    /// Why the version must not render; nil when it holds only its own
    /// speech. `passages` are its frozen clips; nil when the run has none.
    static func problem(_ document: TimelineDocument, language: String, passages: [WizardPlanClip]?) -> String? {
        let name = DubLanguageChoices.languageName(language)
        guard let dub = document.dub, dub.enabled else { return nil }
        guard LanguageTarget.sameCode(dub.language, language) else {
            return "The \(name) version was given \(DubLanguageChoices.languageName(dub.language)) voices"
        }
        let clips = Dictionary(document.videoTrack.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        for line in document.dubLines ?? [] {
            if let source = line.takeSource, !LanguageTarget.sameCode(source.language, language) {
                return "A line of the \(name) version is in \(DubLanguageChoices.languageName(source.language))"
            }
            guard let clip = clips[line.clipUID] else { return "A line of the \(name) version belongs to another version" }
            guard let passages else { continue }
            let inside = passages.contains {
                (clip.sceneID == nil || clip.sceneID == $0.sceneID)
                    && line.sourceStart >= $0.start - tolerance && line.sourceEnd <= $0.end + tolerance
            }
            if !inside { return "A line of the \(name) version is outside its own passages" }
        }
        return nil
    }
}
