import Testing
@testable import Clip_Builder

@Suite("First-run setup")
struct FirstRunSetupTests {
    @Test("a step is done when the app has what it needs")
    func steps() {
        func make(_ tools: Int, brand: String, logo: String = "", accent: String = "", videos: Int = 0) -> FirstRunSetup {
            .make(signedInTools: tools, profileName: "Default", brandName: brand, logoPath: logo, accentColor: accent, videos: videos)
        }
        #expect(make(0, brand: " ").done.isEmpty)
        #expect(make(0, brand: "Default").done.isEmpty, "a new profile's own name is not a brand kit")
        #expect(make(1, brand: "Default", logo: "/logo.png").done == [.aiTools, .brandKit])
        #expect(make(0, brand: "", accent: "#FF0000").done == [.brandKit])
        #expect(make(2, brand: "Brand", videos: 3).isComplete)
    }

    @Test("it opens unasked only on a new install, once")
    func opening() {
        #expect(FirstRunSetup.opensByItself(seen: false, videos: 0, projects: 1, inTeam: false))
        #expect(!FirstRunSetup.opensByItself(seen: true, videos: 0, projects: 1, inTeam: false))
        #expect(!FirstRunSetup.opensByItself(seen: false, videos: 2, projects: 1, inTeam: false))
        #expect(!FirstRunSetup.opensByItself(seen: false, videos: 0, projects: 3, inTeam: false))
        #expect(!FirstRunSetup.opensByItself(seen: false, videos: 0, projects: 1, inTeam: true))
    }
}
