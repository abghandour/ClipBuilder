import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

@Suite("Overlay avoidance")
struct OverlayAvoidanceTests {
    private let frame = CGRect(x: 0, y: 60, width: 1080, height: 1800)

    private func box(_ y: CGFloat, _ height: CGFloat, _ start: Double = 0, _ end: Double = 3,
                     x: CGFloat = 100, width: CGFloat = 800) -> OverlayAvoidance.Box {
        .init(rect: CGRect(x: x, y: y, width: width, height: height), start: start, end: end)
    }

    @Test func titleMovesJustAboveTheCaptionItOverlaps() {
        #expect(OverlayAvoidance.resolve(design: [box(700, 300)], obstacles: [box(950, 200)], frame: frame) == .move(-77))
    }

    @Test func onlyWhatIsOnScreenTogetherCounts() {
        #expect(OverlayAvoidance.resolve(design: [box(700, 300)], obstacles: [box(950, 200, 3, 6)], frame: frame) == .clear,
                "the caption comes in as the title goes")
        #expect(OverlayAvoidance.resolve(design: [box(700, 300)], obstacles: [box(950, 200, 2.5, 6)], frame: frame) == .move(-77))
        // The design's own late item does not clash with an early caption.
        #expect(OverlayAvoidance.resolve(design: [box(200, 100), box(950, 100, 2, 3)],
                                         obstacles: [box(950, 200, 0, 2)], frame: frame) == .clear)
    }

    @Test func sideBySideTextStaysPut() {
        #expect(OverlayAvoidance.resolve(design: [box(700, 300, width: 300)],
                                         obstacles: [box(700, 300, x: 500, width: 300)], frame: frame) == .clear)
    }

    @Test func itClearsEveryCaptionAndStaysInTheFrame() {
        // Up is the shorter way but runs out of the frame.
        #expect(OverlayAvoidance.resolve(design: [box(100, 300)], obstacles: [box(300, 200)], frame: frame) == .move(427))
        // Just above the first caption is another one.
        #expect(OverlayAvoidance.resolve(design: [box(900, 200)], obstacles: [box(1000, 200), box(700, 150, 1, 2)],
                                         frame: frame) == .move(327))
        #expect(OverlayAvoidance.resolve(design: [box(100, 300)], obstacles: [box(60, 1800)], frame: frame) == .blocked)
    }

    @Test func theLogoOnlySteersTheMove() {
        let logo = box(500, 100)
        #expect(OverlayAvoidance.resolve(design: [box(500, 100)], obstacles: [], brand: [logo], frame: frame) == .clear)
        #expect(OverlayAvoidance.resolve(design: [box(650, 300)], obstacles: [box(900, 200)], brand: [logo], frame: frame)
            == .move(-477), "past the logo, not onto it")
    }

    @Test func theChoiceTravelsFromExpressToTheRender() throws {
        var settings = MiniWizardSettings()
        settings.overlay = true
        settings.overlayTemplate = "Title"
        #expect(settings.previewOptions(profile: Fixtures.brand(name: "P")).fixedOverlayAvoidOverlap == nil)
        settings.overlayAvoidOverlap = true
        let options = settings.previewOptions(profile: Fixtures.brand(name: "P"))
        #expect(options.fixedOverlayAvoidOverlap == true)
        let decoded = try JSONDecoder().decode(WizardOptions.self, from: JSONEncoder().encode(options))
        #expect(decoded.fixedOverlayAvoidOverlap == true)
        #expect(MiniWizardSettings().adoptingOverlays(from: settings).overlayAvoidOverlap)
        // Recipes no longer carry the retired switch: the overlay's own
        // "Avoid text and faces" switch travels instead.
        settings.textAvoidance.set(.overlays, false)
        let fields = WizardPresetBridge.wizardFields(from: settings)
        #expect(fields["fixedOverlayAvoidOverlap"] == nil)
        #expect(WizardPresetBridge.miniSettings(from: fields).textAvoidance.overlays == false)
    }
}
