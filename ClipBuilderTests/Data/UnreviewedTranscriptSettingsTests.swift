import Foundation
import Testing
@testable import Clip_Builder

struct UnreviewedTranscriptSettingsTests {
    @Test func profileWarningIsOnUnlessTurnedOff() throws {
        var editing = try JSONDecoder().decode(ProfileEditingDefaults.self, from: Data("{}".utf8))
        #expect(editing.warnUnreviewedTranscripts == nil)
        #expect(editing.warnsUnreviewedTranscripts)
        editing.warnsUnreviewedTranscripts = false
        let decoded = try JSONDecoder().decode(ProfileEditingDefaults.self, from: JSONEncoder().encode(editing))
        #expect(decoded.warnUnreviewedTranscripts == false)
        editing.warnsUnreviewedTranscripts = true
        #expect(editing.warnUnreviewedTranscripts == nil)
    }

    @Test func projectSkipRoundTripsAndOldStateDecodes() throws {
        let old = try JSONDecoder().decode(ProjectUIState.self, from: Data(#"{"section":"outputs"}"#.utf8))
        #expect(old.skipUnreviewedTranscriptWarning == nil)
        let state = ProjectUIState(skipUnreviewedTranscriptWarning: true)
        let decoded = try JSONDecoder().decode(ProjectUIState.self, from: JSONEncoder().encode(state))
        #expect(decoded.skipUnreviewedTranscriptWarning == true)
    }
}
