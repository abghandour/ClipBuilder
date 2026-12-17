import Foundation

/// When an overlay's replaceable words are filled in from the footage: while
/// they are still the design's examples ("VIRNA" / "JANDIROBA"), or were
/// filled in for another video. Words the user typed are never replaced.
nonisolated enum OverlayWords {
    struct Key: Hashable, Codable, Sendable {
        var profile: String
        var template: String
        var design: [String]
        var videoIDs: [Int64]

        init(profile: String, template: String, design: [String], videoIDs: some Sequence<Int64>) {
            self.profile = profile
            self.template = template
            self.design = design
            self.videoIDs = Set(videoIDs).sorted()
        }
    }

    /// Words the app wrote for a design and a video.
    struct Entry: Codable, Equatable, Sendable {
        var key: Key
        var texts: [String]
    }

    enum Step: Equatable { case none, use([String]), infer }

    static func step(texts: [String], key: Key, entries: [Entry]) -> Step {
        guard !key.design.isEmpty, !key.videoIDs.isEmpty else { return .none }
        let mine = entries.first { $0.key == key }?.texts
        let fromElsewhere = texts != mine && entries.contains { $0.key != key && $0.key.template == key.template && $0.texts == texts }
        guard texts.isEmpty || texts == key.design || fromElsewhere else { return .none }
        guard let mine else { return .infer }
        return mine == texts ? .none : .use(mine)
    }

    static let limit = 60
    private static func defaultsKey(_ profile: String) -> String { "overlayWords.\(profile)" }

    static func entries(profile: String, defaults: UserDefaults = .standard) -> [Entry] {
        defaults.data(forKey: defaultsKey(profile)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    static func remember(_ texts: [String], for key: Key, defaults: UserDefaults = .standard) {
        let kept = [Entry(key: key, texts: texts)] + entries(profile: key.profile, defaults: defaults).filter { $0.key != key }
        if let data = try? JSONEncoder().encode(Array(kept.prefix(limit))) { defaults.set(data, forKey: defaultsKey(key.profile)) }
    }

    /// What the app knows about the videos, for the prompt. With `ranges`,
    /// only who speaks and what is said inside them counts. Nil when nothing
    /// is known that could answer.
    static func footage(videos: [VideoRecord], ranges: [Int64: [ClosedRange<Double>]] = [:],
                        database: Database) async throws -> [OverlayTextFill.Footage]? {
        let people = try await database.fetchPeople().filter { !$0.hidden }
        let byKey = Dictionary(people.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let research = try await database.fetchFightResearch()
        let appearances = try await database.speakerVideoCounts()
        var items: [OverlayTextFill.Footage] = []
        for video in videos {
            let inside = ranges[video.id] ?? []
            func seconds(_ start: Double, _ end: Double) -> Double {
                guard !inside.isEmpty else { return max(0, end - start) }
                return inside.reduce(0) { $0 + max(0, min(end, $1.upperBound) - max(start, $1.lowerBound)) }
            }
            var item = OverlayTextFill.Footage(title: (video.filename as NSString).deletingPathExtension)
            item.fights = research.filter { $0.videoID == video.id }.map {
                [$0.fightLabel, $0.event, $0.fightDate].filter { !$0.isEmpty }.joined(separator: ", ")
            }.filter { !$0.isEmpty }
            let tags = Set(try await database.fetchScenes(videoID: video.id).flatMap(\.tags))
            let roster = try await database.fetchVideoPeople(videoID: video.id)
            let turns = TranscriptSpeakers.named(try await database.fetchSpeakerTurns(videoID: video.id), roster: roster)
            let rows = try await database.fetchTranscripts(videoID: video.id).filter { !$0.isTranslation }
            func speaker(_ row: TranscriptRow) -> String? {
                switch row.speaker {
                case .person(let key): return key
                case .unknown: return nil
                case .automatic:
                    return turns.filter { $0.end > row.startTime && $0.start < row.endTime }
                        .max { min($0.end, row.endTime) - max($0.start, row.startTime) < min($1.end, row.endTime) - max($1.start, row.startTime) }?
                        .personKey
                }
            }
            // A line the user gave to someone counts for them, not the turn under it.
            var spoken: [String: Double] = [:]
            if rows.isEmpty {
                for turn in turns { if let key = turn.personKey { spoken[key, default: 0] += seconds(turn.start, turn.end) } }
            } else {
                for row in rows { if let key = speaker(row) { spoken[key, default: 0] += seconds(row.startTime, row.endTime) } }
            }
            item.speakers = spoken.compactMap { key, seconds in
                guard seconds > 0, let person = byKey[key], person.displayName != "Unnamed person" else { return nil }
                return .init(name: person.displayName, role: person.category, seconds: seconds, videos: appearances[key] ?? 1)
            }.sorted { ($0.seconds, $1.name) > ($1.seconds, $0.name) }
            item.people = people.filter { (tags.contains($0.tag) || spoken[$0.key] != nil) && $0.displayName != "Unnamed person" }.map { person in
                [person.displayName, person.category?.label].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            }
            var said: [String] = [], previous: String?
            for row in rows where seconds(row.startTime, row.endTime) > 0 {
                let name = speaker(row).flatMap { byKey[$0]?.displayName }
                said.append((name != nil && name != previous ? "\(name!): " : "") + row.text)
                previous = name
            }
            item.transcript = String(said.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines).prefix(1500))
            items.append(item)
        }
        return items.contains { !$0.fights.isEmpty || !$0.people.isEmpty || !$0.transcript.isEmpty } ? items : nil
    }

    /// The words for a design, from the videos. Nil when nothing usable comes back.
    /// `slotHints` are what the design says each slot should hold; nil reads
    /// them from the saved or built-in template of that name.
    static func infer(template: String, design: [String], hints: [String] = [], slotHints: [String?]? = nil,
                      videos: [VideoRecord], ranges: [Int64: [ClosedRange<Double>]] = [:], direction: String? = nil,
                      database: Database, ai: AIService) async -> [String]? {
        guard !videos.isEmpty, !design.isEmpty,
              let footage = try? await footage(videos: videos, ranges: ranges, database: database), !Task.isCancelled else { return nil }
        let slotHints = slotHints ?? OverlayTemplateStore.composition(named: template).map(WizardFixedOverlay.dynamicHints) ?? []
        let prompt = OverlayTextFill.prompt(template: template, design: design, hints: hints, slotHints: slotHints,
                                            footage: footage, direction: direction)
        guard let reply = try? await ai.call(prompt: prompt, task: .overlayText, timeout: 30, maximumAttempts: 2) else { return nil }
        return OverlayTextFill.parse(reply.text, design: design)
    }

    /// The words a reel is rendered with: the run's own, unless they are
    /// still the design's examples and the footage says better.
    static func rendered(options: WizardOptions, profile: String, sources: [Int64: [ClosedRange<Double>]], templates: [OverlayTemplate],
                         database: Database, ai: AIService) async -> [String]? {
        guard let chosen = OverlayTextFill.template(named: options.fixedOverlayTemplate, in: templates) else { return nil }
        let key = Key(profile: profile, template: chosen.name,
                      design: WizardFixedOverlay.dynamicTexts(in: chosen.composition), videoIDs: sources.keys)
        switch step(texts: options.fixedOverlayTexts ?? [], key: key, entries: entries(profile: profile)) {
        case .none: return nil
        case .use(let texts): return texts
        case .infer:
            guard let videos = try? await database.fetchVideos().filter({ sources[$0.id] != nil }) else { return nil }
            return await infer(template: chosen.name, design: key.design,
                               slotHints: WizardFixedOverlay.dynamicHints(in: chosen.composition),
                               videos: videos, ranges: sources, database: database, ai: ai)
        }
    }
}
