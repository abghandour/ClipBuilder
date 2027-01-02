import Foundation

/// How the People page orders its list (docs/Improvement-List-Plan.md,
/// item 26). Pure.
nonisolated enum PeopleList {
    /// People with a tag in the project first, each part by name. Names are
    /// worked out once, not for every comparison.
    static func ordered(_ people: [PersonRecord], projectTags: Set<String>) -> [PersonRecord] {
        people.map { (person: $0, inProject: projectTags.contains($0.tag), name: $0.displayName) }
            .sorted { lhs, rhs in
                if lhs.inProject != rhs.inProject { return lhs.inProject }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            .map(\.person)
    }

    /// People with footage, and the rest, each in the order given.
    static func split(_ people: [PersonRecord], sceneCount: (PersonRecord) -> Int) -> (seen: [PersonRecord], unseen: [PersonRecord]) {
        (people.filter { sceneCount($0) > 0 }, people.filter { sceneCount($0) == 0 })
    }

    /// Everyone sharing a confirmed name, by person id. A name the analyzer
    /// only read is no proof of two records being one person.
    static func doubles(_ people: [PersonRecord]) -> [Int64: [PersonRecord]] {
        groups(people).reduce(into: [:]) { result, group in
            for person in group { result[person.id] = group }
        }
    }

    /// The same as groups, by name.
    static func groups(_ people: [PersonRecord]) -> [[PersonRecord]] {
        Dictionary(grouping: people.filter { !key($0.name).isEmpty }) { key($0.name) }
            .filter { $0.value.count > 1 }.sorted { $0.key < $1.key }.map(\.value)
    }

    /// "Carlos Prates is listed twice, and 2 other names"; nil without any.
    static func doublesLine(_ groups: [[PersonRecord]]) -> String? {
        guard let first = groups.first, let person = first.first else { return nil }
        let times = first.count == 2 ? "twice" : "\(first.count) times"
        return "\(person.name) is listed \(times)" + (groups.count == 1 ? "" : ", and \(groups.count - 1) other name\(groups.count == 2 ? "" : "s")")
    }

    private static func key(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    /// Reels made with any of these scenes, and how many were posted.
    static func reels(_ videos: [GeneratedVideoRecord], sceneIDs: Set<Int64>) -> (made: Int, posted: Int) {
        let made = videos.filter { !scenes(in: $0.planClipsJSON).isDisjoint(with: sceneIDs) }
        return (made.count, made.count { $0.instagramMediaID != nil })
    }

    static func reelsLine(_ count: (made: Int, posted: Int)) -> String {
        count.made == 0 ? "No reels yet" : "\(count.made) reel\(count.made == 1 ? "" : "s") made, \(count.posted) posted"
    }

    private static func scenes(in json: String?) -> Set<Int64> {
        struct Clip: Decodable { var scene_id: Int64? }
        guard let data = json?.data(using: .utf8), let clips = try? JSONDecoder().decode([Clip].self, from: data) else { return [] }
        return Set(clips.compactMap(\.scene_id))
    }
}
