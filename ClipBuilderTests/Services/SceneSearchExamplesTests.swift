import Testing
@testable import Clip_Builder

@Suite("SceneSearchExamples")
struct SceneSearchExamplesTests {
    @Test("the most common footage type picks the example")
    func majorityType() {
        #expect(SceneSearchExamples.placeholder(types: [.podcast, .podcast, .fight])
                == SceneSearchExamples.example(for: .podcast))
        #expect(SceneSearchExamples.placeholder(types: [.fight, nil, nil])
                == SceneSearchExamples.example(for: .fight))
    }

    @Test("a tie or no typed footage gets the general example")
    func tieOrUntyped() {
        let general = SceneSearchExamples.example(for: nil)
        #expect(SceneSearchExamples.placeholder(types: [.fight, .podcast]) == general)
        #expect(SceneSearchExamples.placeholder(types: [nil, nil]) == general)
        #expect(SceneSearchExamples.placeholder(types: []) == general)
    }
}
