import Foundation
import Testing
@testable import Clip_Builder

/// Nano step 4's language choices are saved with the reel.
@Suite("Nano languages saved with the reel")
struct NanoLanguagesSavedTests {
    @Test func theChoicesComeBackAndKeepTheClips() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 1)
        let projectID = try await temp.database.createProject(profileName: "Test", name: "P", videoIDs: [videoID])
        #expect(try await temp.database.nanoSkippedLanguages(projectID: projectID, videoID: videoID).isEmpty)

        let clip = NanoClip(start: 1, end: 3, title: nil)
        try await temp.database.saveNeoDraft(projectID: projectID, videoID: videoID, clips: [clip])
        try await temp.database.saveNanoSkippedLanguages(projectID: projectID, videoID: videoID, skipped: ["native", "es"])
        #expect(try await temp.database.nanoSkippedLanguages(projectID: projectID, videoID: videoID) == ["native", "es"])
        #expect(try await temp.database.nanoDraft(projectID: projectID, videoID: videoID)?.map(\.range) == [1...3])

        // Saving the clips again leaves the choices alone; all back on clears them.
        try await temp.database.saveNeoDraft(projectID: projectID, videoID: videoID, clips: [])
        #expect(try await temp.database.nanoSkippedLanguages(projectID: projectID, videoID: videoID) == ["native", "es"])
        try await temp.database.saveNanoSkippedLanguages(projectID: projectID, videoID: videoID, skipped: [])
        #expect(try await temp.database.nanoSkippedLanguages(projectID: projectID, videoID: videoID).isEmpty)
    }
}
