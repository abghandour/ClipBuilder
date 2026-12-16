import Foundation
import Testing
@testable import Clip_Builder

struct CaptionMinorWordsTests {
    @Test func connectingWordsAndPronounsAreMinorAndNegationsAreNot() {
        let text = "So he is one of the best and I will not stop"
        let minor = CaptionMinorWords.indices(in: text, language: "en")
        let words = text.split(separator: " ").map(String.init)
        for word in ["So", "he", "is", "of", "the", "and", "I"] {
            #expect(minor.contains(words.firstIndex(of: word)!), "\(word) should be minor")
        }
        for word in ["best", "not", "stop"] {
            #expect(!minor.contains(words.firstIndex(of: word)!), "\(word) should keep its size")
        }
    }

    @Test func punctuationAndCaseAreIgnoredAndNumbersAreNeverMinor() {
        #expect(CaptionMinorWords.indices(in: "AND, The 200", language: "en") == [0, 1])
        #expect(CaptionMinorWords.indices(in: "", language: "en").isEmpty)
    }

    @Test func languageOverridesApply() {
        // Spanish "no" carries the sentence; "de" and "la" connect.
        let minor = CaptionMinorWords.indices(in: "no es de la casa", language: "es-ES")
        #expect(!minor.contains(0))
        #expect(minor.isSuperset(of: [1, 2, 3]))
    }

    @Test func rowFitUsesTheSameClassifier() {
        let text = "and the fight of the year"
        #expect(CaptionRowFit.smallWords(in: text) == CaptionMinorWords.indices(in: text))
    }

    @Test func onlyAStyleWithAScaleShrinksWordsAndEmphasisWins() {
        var style = CaptionStyle()
        #expect(CaptionMinorWords.scaled(in: "the fight of the year", style: style).isEmpty)
        style.minorWordScale = 0.6
        #expect(CaptionMinorWords.scaled(in: "the fight of the year", style: style) == [0, 2, 3])
        style.emphasis = "color"
        #expect(CaptionMinorWords.scaled(in: "the fight of the year", style: style, emphasis: [0]) == [2, 3])
        style.minorWordScale = 1
        #expect(style.resolvedMinorWordScale == nil)
        style.minorWordScale = 0.1
        #expect(style.resolvedMinorWordScale == 0.4)
    }

    @Test func planCarriesMinorWordsOnTheRaster() throws {
        var style = CaptionStyle()
        style.minorWordScale = 0.6
        let plan = try CaptionOverlayPlan.plan(pages: [
            .init(caption: CaptionPage(text: "the fight of the year", start: 0, end: 2), position: "bottom", language: "en")],
            style: style)
        #expect(plan.overlays.first?.raster.minorWords == [0, 2, 3])
        let plain = try CaptionOverlayPlan.plan(pages: [
            .init(caption: CaptionPage(text: "the fight of the year", start: 0, end: 2), position: "bottom", language: "en")],
            style: CaptionStyle())
        #expect(plain.overlays.first?.raster.minorWords.isEmpty == true)
    }

    @Test func minorWordsDrawNarrowerThanFullSize() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var style = CaptionStyle()
        style.minorWordScale = 0.5
        let small = CaptionRenderer(videoWidth: 1080, videoHeight: 1920, style: style, safeArea: nil)
        let full = CaptionRenderer(videoWidth: 1080, videoHeight: 1920, style: CaptionStyle(), safeArea: nil)
        let text = "the cat and the dog"
        let shrunk = try small.render(text: text, minorWords: [0, 2, 3], to: scratch)
        let whole = try full.render(text: text, to: scratch)
        #expect(shrunk.width < whole.width)
        // Without a scale on the style, the words keep their size.
        let ignored = try full.render(text: text, minorWords: [0, 2, 3], to: scratch)
        #expect(ignored.width == whole.width)
        #expect(small.rowCount(for: text, minorWords: [0, 2, 3]) <= full.rowCount(for: text))
    }
}
