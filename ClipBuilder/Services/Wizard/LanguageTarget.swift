import Foundation

/// One language Generate renders (docs/Talking-Head-Plan.md, phase 2): the
/// original speech, or a dub. A run with dub on renders the original first,
/// then each dub language, from one plan.
nonisolated enum LanguageTarget: Hashable, Codable, Sendable {
    case native
    case dub(String)

    var dubLanguage: String? {
        if case .dub(let code) = self { return code }
        return nil
    }

    var isDub: Bool { dubLanguage != nil }

    /// "English (original)" needs the spoken language, which only the run
    /// knows; this is the short label for status lines and menus.
    var label: String {
        switch self {
        case .native: "Original"
        case .dub(let code): DubLanguageChoices.name(code)
        }
    }

    /// Trimmed, `_` → `-`, no blanks, no repeats (case-insensitive), in order.
    static func cleaned(_ languages: [String]) -> [String] {
        ProjectLanguageResolver.unique(languages)
    }

    /// Everything a run asks for: the original, then each dub language.
    /// Dub off is the original alone.
    static func all(for options: WizardOptions) -> [LanguageTarget] {
        [.native] + options.effectiveDubLanguages.map { .dub($0) }
    }

    /// The single render a run made before languages existed: its dub, or
    /// the original. Used when a caller passes no targets.
    static func legacy(for options: WizardOptions) -> [LanguageTarget] {
        if let code = options.dubLanguage?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
            return [.dub(code)]
        }
        return [.native]
    }

    /// The targets in render order: the original first, then dubs as asked,
    /// without repeats. An empty request renders the original.
    static func ordered(_ targets: [LanguageTarget]) -> [LanguageTarget] {
        var seen = Set<String>()
        var dubs: [LanguageTarget] = []
        var native = false
        for target in targets {
            switch target {
            case .native: native = true
            case .dub(let code):
                guard let clean = cleaned([code]).first, seen.insert(clean.lowercased()).inserted else { continue }
                dubs.append(.dub(clean))
            }
        }
        return (native || dubs.isEmpty ? [.native] : []) + dubs
    }

    /// The options one target renders with. `dubLanguages` is always
    /// cleared so the list never leaks into a single render, and every copy
    /// of a run with a dub cuts like a dub (no filler cuts or holds).
    static func options(_ options: WizardOptions, for target: LanguageTarget, runIncludesDub: Bool) -> WizardOptions {
        var copy = options
        copy.dubLanguage = target.dubLanguage
        copy.dubLanguages = nil
        // Already resolved: a language's copy never reads the project again.
        copy.dubLanguagesFrom = nil
        copy.runIncludesDub = runIncludesDub
        if !options.lipSyncs(target.dubLanguage) { copy.lipSync = nil }
        copy.lipSyncOff = nil
        return copy
    }

    /// The file name part a language adds before the duration ("-es"); none
    /// when the run has no dub, so dub-off names stay as they were.
    static func fileSuffix(_ code: String?, runIncludesDub: Bool) -> String? {
        guard runIncludesDub, let code = cleaned([code ?? ""]).first else { return nil }
        let short = ProjectLanguageResolver.languageCode(code).lowercased()
        let safe = short.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return safe.isEmpty ? nil : safe
    }

    /// The base name of a rendered file: "<name>[-<lang>]-<seconds>s".
    static func outputBase(name: String, language: String?, runIncludesDub: Bool, seconds: Int) -> String {
        if let suffix = fileSuffix(language, runIncludesDub: runIncludesDub) {
            return "\(name)-\(suffix)-\(seconds)s"
        }
        return "\(name)-\(seconds)s"
    }

    /// The list a Dub switch starts on: the project's dub languages, else
    /// the profile's dub language, else the app default.
    static func defaultDubLanguages(project: ProjectLanguages?, profileDubLanguage: String?) -> [String] {
        defaultDubLanguages(project: project, profileDubLanguages: [profileDubLanguage ?? ""])
    }

    /// The same, with the profile's dub language list (`FootageDefaults.profileDubLanguages`).
    static func defaultDubLanguages(project: ProjectLanguages?, profileDubLanguages: [String]) -> [String] {
        let fromProject = cleaned(project?.dub ?? [])
        if !fromProject.isEmpty { return fromProject }
        let fromProfile = cleaned(profileDubLanguages)
        return fromProfile.isEmpty ? [DubLanguageChoices.defaultLanguage] : fromProfile
    }

    // MARK: Project's languages (docs/Dub-Project-Languages-Plan.md)

    /// `dubLanguagesFrom` value: the run dubs into the project's languages.
    static let fromProject = "project"

    static func followsProject(_ from: String?) -> Bool {
        from?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == fromProject
    }

    /// The dub languages a run makes. `"project"` reads the project's dub
    /// list (resolved, so a project without one has the profile's); anything
    /// else is the fixed list. Either leaves out the run's spoken language:
    /// a video is not dubbed into the language it is in, which the render
    /// would drop anyway after the voice and review checks asked for it.
    static func runDubLanguages(from: String?, fixed: [String], project: ProjectLanguages,
                                spoken: [String] = []) -> [String] {
        let spokenCodes = Set(cleaned(spoken).map { ProjectLanguageResolver.languageCode($0).lowercased() })
        let list = followsProject(from) ? cleaned(project.dub) : fixed
        guard !spokenCodes.isEmpty else { return list }
        return list.filter { !spokenCodes.contains(ProjectLanguageResolver.languageCode($0).lowercased()) }
    }

    /// The spoken language a run's dubs leave out: the language of its one
    /// video from any source (`ProjectLanguageResolver.spokenLanguage`:
    /// chosen, transcribed, detected, or the active transcript's, keyed by
    /// video id in `transcriptLanguages`), else the project's when it has
    /// exactly one; none when that is not known (several videos in
    /// different languages, or one of them unknown).
    static func runSpokenLanguages(videos: [VideoRecord], project: ProjectLanguages,
                                   transcriptLanguages: [Int64: String] = [:]) -> [String] {
        func spoken(_ video: VideoRecord?) -> String {
            ProjectLanguageResolver.spokenLanguage(for: video, languages: project,
                                                   transcriptLanguage: video.flatMap { transcriptLanguages[$0.id] })
        }
        if videos.count > 1 {
            let own = Set(videos.map { ProjectLanguageResolver.languageCode(spoken($0)).lowercased() })
            guard own.count == 1, let only = own.first, !only.isEmpty else { return [] }
            return [only]
        }
        let code = spoken(videos.first)
        return code.isEmpty ? [] : [code]
    }

    /// The run's targets without a dub into the language the reel is
    /// already spoken in (`spokenCodes`, short codes of its sources'
    /// transcripts): a last guard behind `runSpokenLanguages`, so the
    /// original is never dubbed or lip-synced whatever the options say.
    /// Only one known language counts; with none left the original renders.
    static func droppingSpoken(_ targets: [LanguageTarget], spokenCodes: Set<String>) -> (targets: [LanguageTarget], dropped: [String]) {
        let codes = Set(spokenCodes.map { ProjectLanguageResolver.languageCode($0).lowercased() }.filter { !$0.isEmpty })
        guard codes.count == 1, let spoken = codes.first else { return (targets, []) }
        var dropped: [String] = []
        let kept = targets.filter { target in
            guard let code = target.dubLanguage,
                  ProjectLanguageResolver.languageCode(code).lowercased() == spoken else { return true }
            dropped.append(code)
            return false
        }
        return (dropped.isEmpty ? targets : ordered(kept), dropped)
    }

    /// `options` with a "project" dub list resolved for the run: the
    /// project's languages replace the saved snapshot. With none left the
    /// run makes the original only. A fixed list, or Dub off, is unchanged.
    /// The copy names its languages (`dubLanguagesFrom` cleared), so it
    /// never resolves again: what a voice or review check saw is what renders.
    ///
    /// A fixed list loses the spoken language too, and a run that mutes its
    /// source has no dubs (no speech to dub): every check before the run
    /// (voices, transcript reviews, the split Generate menu) then asks only
    /// for what the render makes (`WizardEngine.renderSelection` drops the
    /// same).
    static func resolvingProjectDubs(_ options: WizardOptions, project: ProjectLanguages,
                                     spoken: [String]) -> WizardOptions {
        guard !options.effectiveDubLanguages.isEmpty else { return options }
        let follows = followsProject(options.dubLanguagesFrom)
        let list = options.muteSource ? [] : runDubLanguages(from: options.dubLanguagesFrom, fixed: options.effectiveDubLanguages,
                                                             project: project, spoken: spoken)
        // A fixed list with nothing to leave out stays exactly as it was.
        if !follows, list == options.effectiveDubLanguages { return options }
        var copy = options
        copy.dubLanguagesFrom = nil
        copy.dubLanguages = list.isEmpty ? nil : list
        copy.dubLanguage = list.first
        if list.isEmpty { copy.lipSync = nil }
        return copy
    }

    /// Dub on, following the project, and nothing to dub into: Generate
    /// makes the original only and says why.
    static func projectHasNoDubs(from: String?, dubOn: Bool, project: ProjectLanguages, spoken: [String]) -> Bool {
        dubOn && followsProject(from) && runDubLanguages(from: from, fixed: [], project: project, spoken: spoken).isEmpty
    }

    /// The same language however it is written ("pt_br" and "pt-BR"), as
    /// `cleaned` compares codes.
    static func sameCode(_ a: String, _ b: String) -> Bool {
        guard let x = cleaned([a]).first, let y = cleaned([b]).first else { return false }
        return x.caseInsensitiveCompare(y) == .orderedSame
    }

    /// The dub language menu: the project's languages first, then those
    /// offered, then any other selected one; one entry per language, in the
    /// offered spelling.
    static func menuChoices(project: [String], offered: [String], selected: [String]) -> [String] {
        var codes = cleaned(offered)
        for code in cleaned(selected) where !codes.contains(where: { sameCode($0, code) }) { codes.append(code) }
        let fromProject = cleaned(project).filter { code in !codes.contains { sameCode($0, code) } }
        return fromProject + codes
    }

    /// `list` with `code` ticked on or off, matched however it is written;
    /// nil when that would leave no language.
    /// The list a language ticked in the dub picker starts from: the
    /// project's while following it (none there: only the ticked language),
    /// else the fixed list.
    static func pickerToggleStart(followsProject: Bool, projectList: [String], fixed: [String]) -> [String] {
        followsProject ? projectList : fixed
    }

    static func toggling(_ code: String, on: Bool, in list: [String]) -> [String]? {
        var list = cleaned(list)
        if on {
            if !list.contains(where: { sameCode($0, code) }) { list.append(code) }
        } else {
            list.removeAll { sameCode($0, code) }
        }
        return list.isEmpty ? nil : list
    }

    /// "Generating 2 of 3: Spanish".
    static func statusLine(index: Int, count: Int, target: LanguageTarget, nativeName: String?) -> String {
        let name = target.isDub ? target.label : (nativeName.map { "\($0) (original)" } ?? "Original")
        return "Generating \(index + 1) of \(count): \(name)"
    }
}

/// The Full wizard's `wizard.dubLanguages` key: a JSON list of codes.
nonisolated enum WizardDubLanguagesStorage {
    static let key = "wizard.dubLanguages"

    static func decode(_ json: String?) -> [String]? {
        guard let data = json?.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return nil }
        return LanguageTarget.cleaned(list)
    }

    /// The list Generate makes from the saved key and the one language: the
    /// list when it still includes that language (a preset or the assistant
    /// may set the language alone), else the language by itself.
    static func resolved(json: String?, single: String) -> [String] {
        let single = single.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !single.isEmpty else { return [] }
        let list = decode(json) ?? []
        return list.contains(where: { $0.caseInsensitiveCompare(single) == .orderedSame }) ? list : [single]
    }

    static func encode(_ languages: [String]) -> String {
        (try? JSONEncoder().encode(LanguageTarget.cleaned(languages))).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }
}

/// Pairwise preference comparisons must never pit a reel against its own
/// translation, or `wizard_preferences` would learn a language as "rejected".
nonisolated enum WizardComparisonRules {
    static func droppingLanguageSiblings(_ videos: [GeneratedVideoRecord]) -> [GeneratedVideoRecord] {
        var leads: [String: Int64] = [:]
        for video in videos {
            guard let group = video.languageGroupID else { continue }
            leads[group] = min(leads[group] ?? video.id, video.id)
        }
        return videos.filter { video in video.languageGroupID.map { leads[$0] == video.id } ?? true }
    }
}
