import Foundation

/// The new people an analysis offers for review: the people pass's roster
/// first, then anyone only the tagging pass reported. A name the tagging
/// pass read fills a people-pass entry that has none.
nonisolated enum DetectedPeopleMerge {
    static func merged(pass: [DetectedNewPerson], visual: [DetectedNewPerson]) -> [DetectedNewPerson] {
        let passKeys = Set(pass.map(\.key))
        let visualNames = Dictionary(visual.compactMap { person in person.suggestedName.map { (person.key, $0) } },
                                     uniquingKeysWith: { first, _ in first })
        return pass.map { person in
            var person = person
            if person.suggestedName == nil { person.suggestedName = visualNames[person.key] }
            return person
        } + visual.filter { !passKeys.contains($0.key) }
    }
}
