import Foundation
import Testing
@testable import Clip_Builder

/// Nano's AI buttons: a mood or the user's prompt reaches the AI's prompt.
@Suite("Nano AI direction")
struct NanoAIDirectionTests {
    @Test func theDefaultAsksForNothingMore() {
        let direction = NanoAIDirection.strongest
        #expect(direction.isDefault && direction.forPassages == nil && direction.forTitle == nil)
        #expect(direction.label == "Strongest Moments")
    }

    @Test func everyOtherMoodSaysWhatItWants() {
        for mood in NanoMood.allCases where mood != .strongest {
            let direction = NanoAIDirection(mood: mood)
            #expect(!direction.isDefault)
            #expect(direction.forPassages?.isEmpty == false)
            #expect(direction.forTitle?.isEmpty == false)
        }
    }

    @Test func aTypedPromptWinsOverTheMoodAndABlankOneIsIgnored() {
        let typed = NanoAIDirection(mood: .funny, prompt: "  only the part about his daughter ")
        #expect(typed.label == "Your Prompt")
        #expect(typed.forPassages?.contains("only the part about his daughter") == true)
        #expect(typed.forTitle?.contains("only the part about his daughter") == true)
        #expect(typed.forPassages?.contains("funny") == false)
        let blank = NanoAIDirection(mood: .funny, prompt: "   ")
        #expect(blank.label == "Funny" && blank.forPassages == NanoMood.funny.passages)
    }

    @Test func theDirectionReachesBothPrompts() {
        let row = TranscriptRow(id: 1, videoID: 1, language: "en", isTranslation: false, startTime: 0, endTime: 4,
                                text: "We trained every day.", originalText: nil, wordsJSON: nil, provider: nil, model: nil)
        let plain = SoundbiteFinder.prompt(video: Fixtures.video(), transcript: [row])
        #expect(!plain.contains("WHAT THIS REEL IS AFTER"))
        let wanted = NanoMood.uplifting.passages!
        let moody = SoundbiteFinder.prompt(video: Fixtures.video(), transcript: [row], direction: wanted)
        #expect(moody.contains("WHAT THIS REEL IS AFTER") && moody.contains(wanted))
        let title = OverlayTextFill.prompt(template: "Reel title", design: ["The Night Everything Changed"], hints: [],
                                           footage: [], direction: NanoMood.controversial.title)
        #expect(title.contains(NanoMood.controversial.title!))
    }

    @Test func theTitlePromptAsksForTheSpokenLanguageAndJSON() {
        var footage = OverlayTextFill.Footage(title: "interview")
        footage.transcript = "Eu treinava todo dia."
        let prompt = NanoTitleWriting.prompt(footage: [footage], language: "Portuguese", direction: NanoMood.funny.title)
        #expect(prompt.contains("in Portuguese") && prompt.contains("Eu treinava todo dia.") && prompt.contains("{\"title\""))
        #expect(prompt.contains(NanoMood.funny.title!))
    }

    @Test func aTitleReplyIsReadOrSaysWhyNot() {
        #expect(NanoTitleWriting.parse(#"{"title": "Built from Nothing"}"#) == .success("Built from Nothing"))
        #expect(NanoTitleWriting.parse("```json\n{\"title\": \"“Feito do Zero”\"}\n```") == .success("Feito do Zero"))
        #expect(NanoTitleWriting.parse("Built from Nothing") == .success("Built from Nothing"))
        #expect(NanoTitleWriting.parse(#"{"texts": ["a"]}"#) == .failure(.noTitleField))
        #expect(NanoTitleWriting.parse(#"{"title": "  "}"#) == .failure(.empty))
        #expect(NanoTitleWriting.parse("Here is a title:\nBuilt from Nothing") == .failure(.notJSON))
    }

    @Test func aTranslationReplySaysWhyItCannotBeUsed() {
        #expect(DubOverlayTranslation.problem(#"{"texts": ["Built from Nothing"]}"#, count: 1) == nil)
        #expect(DubOverlayTranslation.problem("Sure!", count: 1)?.contains("not the JSON") == true)
        #expect(DubOverlayTranslation.problem(#"{"text": "x"}"#, count: 1)?.contains("no \"texts\"") == true)
        #expect(DubOverlayTranslation.problem(#"{"texts": ["a", "b"]}"#, count: 1)?.contains("2 usable") == true)
    }
}
