import Testing
import Foundation
@testable import Clip_Builder

struct DetectedPeopleMergeTests {
    private func person(_ key: String, _ name: String?) -> DetectedNewPerson {
        DetectedNewPerson(key: key, descriptor: "", suggestedName: name,
                          videoURL: URL(fileURLWithPath: "/tmp/a.mov"), videoFilename: "a.mov", sampleTime: 1)
    }

    @Test func tagPassNameFillsAPeoplePassEntryWithout() {
        let merged = DetectedPeopleMerge.merged(pass: [person("ann", nil), person("bob", "Bob Ray")],
                                                visual: [person("ann", "Ann Lee"), person("bob", "Robert"), person("cy", "Cy")])
        #expect(merged.map(\.key) == ["ann", "bob", "cy"])
        #expect(merged.map(\.suggestedName) == ["Ann Lee", "Bob Ray", "Cy"])
    }
}
