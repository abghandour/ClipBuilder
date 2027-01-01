import Testing
@testable import Clip_Builder

@MainActor struct LearnedPreferencesViewTests {
    /// AI Lessons is a page of Settings › Taste, no longer a sidebar row.
    @Test func lessonsOpenInSettings() {
        #expect(!SidebarSection.visibleSections(social: []).contains(.learned))
        #expect(SettingsTab.resolve("lessons").tab == .taste && SettingsTab.resolve("lessons").page == .lessons)
        #expect(SidebarSection.learned.title == "AI Lessons")
    }
}
