import CoreGraphics
import Foundation

/// What a technique analysis job hands to its review sheet. Nothing in it
/// is saved until the user adds it.
nonisolated struct TechniqueReview: Equatable, Sendable {
    nonisolated struct Item: Equatable, Codable, Sendable, Identifiable {
        var id: Int
        var moment: TechniqueAnalysis.Moment
        /// The moment as a drawing: placed figures, overlay text, script.
        var drawing: Telestration
        /// Figures the model described, and how many of them could be placed.
        var described: Int

        var isTextOnly: Bool { drawing.figures.isEmpty }
    }

    var video: VideoRecord
    /// Width over height of the picture as shown.
    var aspect: CGFloat
    /// The analysed segment; nil for the whole video.
    var range: ClosedRange<Double>?
    var depth: TechniqueAnalysis.Depth
    var items: [Item]
    var provenance: AIProvenance?
    /// Parts of the footage whose call failed.
    var failedWindows: Int = 0
    var windows: Int = 0
    /// The saved row this review is; nil until the job has stored it.
    var recordID: Int64?
    /// The fighter the analysis was asked to follow (people.key); nil for both.
    var focusKey: String?
    var createdAt: Date?

    /// What is stored and shared with the team: everything but the local
    /// video row. Times, fighter keys and 0…1 coordinates are portable.
    nonisolated struct Stored: Equatable, Codable, Sendable {
        var aspect: Double
        var items: [Item]
        var failedWindows: Int?
        var windows: Int?
    }

    var stored: Stored {
        Stored(aspect: Double(aspect), items: items, failedWindows: failedWindows, windows: windows)
    }

    /// Two runs over the same footage with the same settings: the later
    /// one replaces the earlier.
    static let sameRange = 0.05

    /// Commentary from a small model reads as general advice.
    var smallModel: Bool { TechniqueAnalysis.isSmallModel(provenance?.model) }

    /// A drawing already saved this close to a moment is the same pause.
    static let sameMoment = 0.25
}
