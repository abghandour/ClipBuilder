import Foundation

nonisolated struct ProjectRecord: Identifiable, Sendable, Hashable {
    var id: Int64
    var profileName: String
    var name: String
    var createdAt: String?
    var lastOpenedAt: String?
    var archived: Bool
    var isHome: Bool
    var thumbnailVideoID: Int64?
    var uiStateJSON: String?
    var sourceCount: Int
    var timelineCount: Int
    var outputCount: Int
    /// Up to three videos whose files are on this Mac, for the card's pictures.
    var thumbnailPaths: [String]
    /// The project's first source filenames (not Home's): what tells two
    /// projects with the same name apart.
    var sourceNames: [String] = []
    var languages: ProjectLanguages? = nil

    var lastOpenedDate: Date? { Database.parseSQLiteDate(lastOpenedAt) }

    /// One quiet line under the project's name on its card.
    var sourceSummary: String {
        if isHome { return "Everything in this profile" }
        guard let first = sourceNames.first else { return "No videos yet" }
        return sourceCount > 1 ? "\(first) + \(sourceCount - 1) more" : first
    }
}
