import Foundation
import Testing
@testable import Clip_Builder

/// Each dub's own passages in Nano (docs/Nano-Languages-Plan.md).
@Suite("Nano language passages")
struct NanoLanguageCutsTests {
    /// One word a second from `start`, each 0.8 s long.
    private static func row(_ text: String, start: Double, id: Int64 = 1) throws -> TranscriptRow {
        let words = text.split(separator: " ").enumerated().map {
            TranscriptWord(word: String($0.element), start: start + Double($0.offset), end: start + Double($0.offset) + 0.8)
        }
        return TranscriptRow(id: id, videoID: 7, language: "pt", isTranslation: false, startTime: start,
            endTime: words.last?.end ?? start, text: text, originalText: nil,
            wordsJSON: String(decoding: try JSONEncoder().encode(words), as: UTF8.self), provider: nil, model: nil)
    }

    private let speech: DubClipExtension.Speech
    /// Stops two words before its sentence ends.
    private let cut = NanoClip(start: 10, end: 12.9)
    private let whole = NanoClip(start: 20, end: 22.9)

    init() throws {
        speech = .init([try Self.row("um dois três quatro cinco.", start: 10), try Self.row("seis sete oito.", start: 20, id: 2)])
    }

    private func passages(_ clips: [NanoClip], _ edits: [UUID: NanoPassageEdit]? = nil) -> [NanoLanguagePassage] {
        NanoLanguageCuts.passages(clips, edits: edits, speech: speech)
    }

    @Test func anUntouchedDubFollowsTheOriginalWithWholeSentences() {
        let found = passages([cut, whole])
        #expect(found.map(\.state) == [.suggested, .same])
        #expect(found[0].clip.start == 10 && abs(found[0].clip.end - 14.95) < 1e-6)
        #expect(found[0].original == cut && found.map(\.id) == [cut.id, whole.id])
        // The original moves: so does the dub.
        var moved = whole
        moved.end = 21.9
        #expect(passages([cut, moved])[1].state == .suggested)
    }

    @Test func theUsersEndsStayAndSayWhenTheOriginalMoved() {
        let edits = [cut.id: NanoPassageEdit.custom(10...11.9, of: cut)]
        let found = passages([cut, whole], edits)
        #expect(found[0].state == .custom && found[0].clip.range == 10...11.9 && !found[0].originalChanged)
        var moved = cut
        moved.end = 11.9
        let after = passages([moved, whole], edits)
        #expect(after[0].clip.range == 10...11.9 && after[0].originalChanged)
        #expect(after[0].difference == 0)
    }

    @Test func matchOriginalAndLeaveOut() {
        let found = passages([cut, whole], [cut.id: .choice(.original, of: cut), whole.id: .choice(.leftOut, of: whole)])
        #expect(found.map(\.state) == [.matched, .leftOut])
        #expect(found[0].clip.range == cut.range)
        #expect(NanoLanguageCuts.clips(found).map(\.id) == [cut.id])
    }

    /// The next passage goes on with the sentence, so nothing is heard twice.
    @Test func aSuggestionNeverRunsIntoAPassageTheUserSet() {
        let next = NanoClip(start: 30, end: 31)
        let found = passages([cut, next], [next.id: .custom(13...14.8, of: next)])
        #expect(found[0].state == .same && found[1].clip.range == 13...14.8)
    }

    @Test func brollStaysInsideADubsShorterPassage() {
        var clip = whole
        clip.brollCuts = [BRollCut(id: UUID(), start: 21, end: 22.9, sceneID: 3, sceneOffset: 0, reason: "", origin: .user)]
        let found = passages([clip], [clip.id: .custom(20...21.9, of: clip)])
        #expect(found[0].clip.brollCuts?.map(\.end) == [21.9])
        #expect(clip.brollCuts?.map(\.end) == [22.9])
    }

    @Test func aDubsChangeIsOneUndoStepAndLeavesTheRest() {
        var draft = NanoDraft(clips: [cut, whole])
        let edit = NanoPassageEdit.custom(10...11.9, of: cut)
        let first = draft.setEdit(edit, for: cut.id, language: "en")
        let second = draft.setEdit(edit, for: cut.id, language: "en")
        #expect(first && !second)
        #expect(draft.clips == [cut, whole] && draft.edits["es"] == nil)
        draft.undo()
        #expect(draft.edits.isEmpty)
        draft.redo()
        #expect(draft.edits["en"]?[cut.id] == edit)
        // A passage taken out takes the dubs' changes with it; Undo brings both back.
        draft.remove(cut.id)
        #expect(draft.edits.isEmpty)
        draft.undo()
        #expect(draft.clips.count == 2 && draft.edits["en"]?[cut.id] == edit)
        // A dub never has a passage the original does not.
        let unknown = draft.setEdit(edit, for: UUID(), language: "en")
        #expect(!unknown)
        draft.setEdit(nil, for: cut.id, language: "en")
        #expect(draft.edits.isEmpty)
    }

    @Test func thePlanGivesEachLanguageItsOwnClips() throws {
        var english = cut
        english.end = 14.95
        let plan = NanoPlan.plan(clips: [cut, whole], sceneIDs: [5, 6], name: "R", headline: nil, languages: ["en": [english], "es": [whole]])
        #expect(plan.clips.map(\.end) == [12.9, 22.9])
        #expect(plan.version(.native).clips.map(\.end) == [12.9, 22.9])
        #expect(plan.version(.dub("en-US")).clips.map(\.end) == [14.95])
        #expect(plan.version(.dub("en-US")).clips.map(\.sceneID) == [5] && plan.version(.dub("en-US")).transitions.isEmpty)
        #expect(plan.version(.dub("es")).clips.map(\.sceneID) == [6])
        // A language nobody checked plays the original's, for the render to finish.
        #expect(plan.ownClips(.dub("fr")) == nil && plan.version(.dub("fr")).clips.count == 2)
        let saved = try JSONDecoder().decode(WizardPlan.self, from: JSONEncoder().encode(plan))
        #expect(saved.ownClips(.dub("en"))?.map(\.end) == [14.95])
        // A take saved before there were any.
        let old = try JSONDecoder().decode(WizardPlan.self, from: JSONEncoder().encode(Fixtures.plan(clips: [Fixtures.planClip()])))
        #expect(old.languageClips == nil)
    }

    @Test func savedWithTheReelAndAbsentInOlderOnes() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 1)
        let projectID = try await temp.database.createProject(profileName: "Test", name: "P", videoIDs: [videoID])
        try await temp.database.saveNeoDraft(projectID: projectID, videoID: videoID, clips: [cut])
        #expect(try await temp.database.nanoReelLanguages(projectID: projectID, videoID: videoID).isEmpty)

        let languages = NanoReelLanguages(added: ["es"], edits: ["en": [cut.id: .custom(10...11.9, of: cut)]])
        try await temp.database.saveNanoReel(projectID: projectID, videoID: videoID, clips: [cut], languages: languages)
        #expect(try await temp.database.nanoReelLanguages(projectID: projectID, videoID: videoID) == languages)
        #expect(try await temp.database.nanoDraft(projectID: projectID, videoID: videoID) == [cut])
        // The step 4 switches are saved beside them and leave them alone.
        try await temp.database.saveNanoSkippedLanguages(projectID: projectID, videoID: videoID, skipped: ["es"])
        #expect(try await temp.database.nanoReelLanguages(projectID: projectID, videoID: videoID) == languages)
    }

    /// Try Again renders the saved request once more: the same passages.
    @Test func theTakeKeepsTheFrozenPassages() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 1)
        let projectID = try await temp.database.createProject(profileName: "Test", name: "P", videoIDs: [videoID])
        let video = try #require(try await temp.database.fetchVideos().first { $0.id == videoID })
        let original = NanoClip(start: 1, end: 3)
        var english = original
        english.end = 4
        let request = NanoReelRequest(projectID: projectID, video: video, clips: [original], settings: NanoSettings(), title: "R",
                                      passages: ["en": [english]])
        let take = try await temp.database.nanoTake(request, options: WizardOptions().step1)
        #expect(take.plan.clips.map(\.end) == [3] && take.plan.ownClips(.dub("en-US"))?.map(\.end) == [4])
        #expect(take.plan.ownClips(.dub("en-US"))?.map(\.sceneID) == take.plan.clips.map(\.sceneID))
        var again = request
        again.id = UUID()
        again.targets = [.dub("en-US")]
        let second = try await temp.database.nanoTake(again, options: WizardOptions().step1)
        #expect(second.id != take.id && second.plan.ownClips(.dub("en"))?.map(\.end) == [4])
    }

    /// Languages picked in step 2 must not make an untouched reel look cleared.
    @Test func languagesAloneDoNotBeginAReel() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo(sceneCount: 1)
        let projectID = try await temp.database.createProject(profileName: "Test", name: "P", videoIDs: [videoID])
        let languages = NanoReelLanguages(added: ["es"])
        try await temp.database.saveNanoSkippedLanguages(projectID: projectID, videoID: videoID, skipped: ["en"])
        #expect(try await temp.database.nanoDraft(projectID: projectID, videoID: videoID) == nil)
        try await temp.database.saveNanoReel(projectID: projectID, videoID: videoID, clips: nil, languages: languages)
        #expect(try await temp.database.nanoDraft(projectID: projectID, videoID: videoID) == nil)
        #expect(try await temp.database.nanoReelLanguages(projectID: projectID, videoID: videoID) == languages)
        #expect(try await temp.database.nanoSkippedLanguages(projectID: projectID, videoID: videoID) == ["en"])
        try await temp.database.saveNanoReel(projectID: projectID, videoID: videoID, clips: [], languages: languages)
        #expect(try await temp.database.nanoDraft(projectID: projectID, videoID: videoID) == [])
        try await temp.database.saveNeoDraft(projectID: projectID, videoID: videoID, clips: [cut])
        try await temp.database.saveNeoDraft(projectID: projectID, videoID: videoID, clips: nil)
        #expect(try await temp.database.nanoDraft(projectID: projectID, videoID: videoID) == [cut])
    }

    /// Analyzing the video again gives its scenes new IDs.
    @Test func aDubsClipsFollowTheirScenesToNewIDs() throws {
        var plan = Fixtures.plan(clips: [Fixtures.planClip(sceneID: 5, start: 1, end: 3)])
        plan.languageClips = ["en": [Fixtures.planClip(sceneID: 5, start: 1, end: 9)]]
        #expect(SceneReferences.ids(in: plan) == [5])
        let old = Fixtures.scene(id: 5, start: 0, end: 4), new = Fixtures.scene(id: 50, start: 0, end: 4)
        plan = WizardSelectionRules.snapshot(plan, scenes: [old])
        let resolved = try #require(WizardSelectionRules.resolvedPlan(plan, scenes: [new]))
        #expect(resolved.clips.map(\.sceneID) == [50])
        #expect(resolved.languageClips?["en"]?.map(\.sceneID) == [50] && resolved.languageClips?["en"]?.map(\.end) == [9])
    }

    @Test func theBuilderGetsOneVersion() {
        var options = WizardOptions()
        options.dubLanguages = ["en-US", "es"]
        options.dubLanguage = "en-US"
        options.lipSync = true
        let spanish = NanoLanguagePick.only(.dub("es"), options)
        #expect(LanguageTarget.legacy(for: spanish) == [.dub("es")] && spanish.lipSync == true)
        let original = NanoLanguagePick.only(.native, options)
        #expect(LanguageTarget.legacy(for: original) == [.native] && original.lipSync == nil)
    }

    /// The recipe's only dub is the language spoken: an added one is still synced.
    @Test func anAddedLanguageKeepsTheRecipesLipSync() {
        var settings = NanoSettings()
        settings.fields["dubLanguages"] = .array([.string("en-US")])
        settings.fields["dubLanguage"] = .string("en-US")
        settings.fields["lipSync"] = .bool(true)
        func options(_ added: [String]) -> WizardOptions {
            AppStore.nanoReelOptions(settings, video: Fixtures.video(), profile: Fixtures.brand(), conversational: true, bumpers: [],
                                     languages: ProjectLanguages(), transcriptLanguage: "en", added: added)
        }
        #expect(options([]).effectiveDubLanguages.isEmpty && options([]).lipSync != true)
        #expect(options(["es"]).effectiveDubLanguages == ["es"] && options(["es"]).lipSync == true)
    }

    // MARK: Languages for this reel

    @Test func theListStartsFromTheRecipeAndOffersTheProjects() {
        func rows(recipe: [String], added: [String] = [], skipped: Set<String> = []) -> [NanoLanguagePick.Row] {
            NanoLanguagePick.rows(recipe: recipe, followsProject: false, added: added, offered: ["es", "pt-BR", "en-US"],
                                  spoken: ["pt"], skipped: skipped)
        }
        #expect(rows(recipe: ["en-US"], added: ["fr", "en-GB"], skipped: ["fr"]).map(\.source) == [.original, .recipe, .added])
        #expect(rows(recipe: ["en-US"], added: ["fr"], skipped: ["fr"]).map(\.isOn) == [true, true, false])
        // A recipe that does not dub never starts by itself.
        let off = rows(recipe: [])
        #expect(off.map(\.id) == ["native", "es", "en"] && off.map(\.isOn) == [true, false, false])
        #expect(rows(recipe: [], added: ["es"]).map(\.source) == [.original, .added, .offered])
    }

    @Test func addedLanguagesReachTheOptions() {
        var options = WizardOptions()
        options.dubLanguages = ["en-US"]
        #expect(NanoLanguagePick.adding(["es", "en-GB", "pt-BR"], to: options, spoken: ["pt"]).effectiveDubLanguages == ["en-US", "es"])
        #expect(NanoLanguagePick.adding(["es"], to: WizardOptions(), spoken: ["pt"]).effectiveDubLanguages == ["es"])
        #expect(NanoLanguagePick.adding([], to: options, spoken: []) .effectiveDubLanguages == ["en-US"])
        options.muteSource = true
        #expect(NanoLanguagePick.adding(["es"], to: options, spoken: []).effectiveDubLanguages == ["en-US"])
    }
}

@Suite("Dub versions never mix")
struct DubVersionCheckTests {
    private func document(language: String = "en-US", source: String = "en-US", lineStart: Double = 10, lineEnd: Double = 12) -> TimelineDocument {
        var clip = Fixtures.timelineClip()
        clip.sceneID = 5
        clip.sourceStart = 10
        clip.sourceEnd = 14
        var document = Fixtures.timelineDocument(clips: [clip])
        document.dub = DubSettings(language: language)
        document.dubLines = [DubLine(clipUID: clip.uid, speakerKey: "a", voice: "v", text: "Hi", sourceStart: lineStart, sourceEnd: lineEnd,
            start: 0, duration: 2, takeSource: DubTakeSource(videoID: 1, transcriptionKey: "", rowStart: 10, rowEnd: 12, language: source,
                                                            text: "Hi", wordsJSON: nil))]
        return document
    }
    private let own = [Fixtures.planClip(sceneID: 5, start: 10, end: 14)]

    @Test func itsOwnSpeechPasses() {
        #expect(DubVersionCheck.problem(document(), language: "en-US", passages: own) == nil)
        #expect(DubVersionCheck.problem(document(lineEnd: 14.1), language: "en_us", passages: own) == nil)
        #expect(DubVersionCheck.problem(document(), language: "en-US", passages: nil) == nil)
    }

    @Test func anotherLanguagesSpeechStopsIt() {
        #expect(DubVersionCheck.problem(document(source: "es"), language: "en-US", passages: own) != nil)
        #expect(DubVersionCheck.problem(document(language: "es"), language: "en-US", passages: own) != nil)
    }

    @Test func aLineOutsideItsPassagesStopsIt() {
        #expect(DubVersionCheck.problem(document(lineEnd: 15), language: "en-US", passages: own) != nil)
        #expect(DubVersionCheck.problem(document(), language: "en-US", passages: [Fixtures.planClip(sceneID: 6, start: 10, end: 14)]) != nil)
        var stray = document()
        stray.dubLines?[0].clipUID = UUID()
        #expect(DubVersionCheck.problem(stray, language: "en-US", passages: own) != nil)
    }
}

@Suite("Nano passage check")
struct NanoPassageCheckTests {
    private let item = NanoPassageCheck.Item(key: "k", range: 1...4, original: "eu acordava", spoken: "I woke up")

    @Test func aReplyMustCoverEveryPassage() {
        let reply = #"{"passages": [{"sense": false, "meaning": "Eu acordava", "problem": "It stops before saying when."}]}"#
        #expect(NanoPassageCheck.parse(reply, items: [item], sameLanguage: false)?["k"]
            == .init(spoken: "I woke up", meaning: "Eu acordava", makesSense: false, problem: "It stops before saying when."))
        #expect(NanoPassageCheck.parse(reply, items: [item], sameLanguage: true)?["k"]?.meaning == nil)
        let other = #"{"passages": [{"sense": true, "problem": "", "faithful": false, "differs": "He won."}]}"#
        #expect(NanoPassageCheck.parse(other, items: [item], sameLanguage: true)?["k"]?.differs == "He won.")
        #expect(NanoPassageCheck.prompt([item], language: "en", original: "pt", meaning: "en").contains("faithful"))
        #expect(!NanoPassageCheck.prompt([item], language: nil, original: "pt", meaning: "en").contains("faithful"))
        #expect(NanoPassageCheck.parse(reply, items: [item, item], sameLanguage: false) == nil)
        #expect(NanoPassageCheck.parse(#"{"passages": [{"meaning": "x"}]}"#, items: [item], sameLanguage: false) == nil)
    }

    @Test func aChangedPassageIsAskedAboutAgain() {
        func key(_ range: ClosedRange<Double>, _ language: String?, _ words: String = "a") -> String {
            NanoPassageCheck.key(range, language: language, meaning: "en", original: words, rows: [])
        }
        #expect(key(1...4, "es") == key(1...4, "es"))
        #expect(Set([key(1...4, "es"), key(1...4.2, "es"), key(1...4, "en"), key(1...4, nil), key(1...4, "es", "b")]).count == 5)
    }

    @Test func warnings() {
        let clip = NanoClip(start: 1, end: 4)
        func entry(_ state: NanoLanguagePassage.State = .same, cutsEnd: Bool = false, changed: Bool = false) -> NanoLanguageReading.Entry {
            .init(passage: .init(clip: clip, original: clip, state: state, originalChanged: changed), words: "w", key: "k",
                  cutsStart: false, cutsEnd: cutsEnd)
        }
        let good = NanoPassageCheck.Note(spoken: "w", meaning: nil, makesSense: true, problem: nil)
        var bad = good
        bad.makesSense = false
        bad.problem = "Why."
        #expect(NanoLanguageReading.warning(entry(), note: nil, isDub: true) == nil)
        #expect(NanoLanguageReading.warning(entry(), note: bad, isDub: true) == "Why.")
        var other = good
        other.differs = "He won."
        #expect(NanoLanguageReading.warning(entry(), note: other, isDub: true)?.contains("He won.") == true)
        #expect(good.remark == nil && bad.remark == "Why." && other.remark?.contains("He won.") == true)
        var typed = entry()
        typed.edited = true
        #expect(NanoLanguageReading.warning(typed, note: other, isDub: true) == nil)
        // The original is told of a cut sentence whatever the AI thinks.
        #expect(NanoLanguageReading.warning(entry(cutsEnd: true), note: good, isDub: false) != nil)
        #expect(NanoLanguageReading.warning(entry(cutsEnd: true), note: good, isDub: true) == nil)
        #expect(NanoLanguageReading.warning(entry(cutsEnd: true), note: nil, isDub: true) != nil)
        #expect(NanoLanguageReading.warning(entry(.custom, changed: true), note: good, isDub: true) != nil)
        #expect(NanoLanguageReading.warning(entry(.leftOut), note: bad, isDub: true) == nil)
    }

    @Test func remembered() async throws {
        let temp = try await TempDatabase()
        let file = NanoPassageCheck.file(database: temp.database.path)
        let note = NanoPassageCheck.Note(spoken: "w", meaning: "m", makesSense: true, problem: nil)
        try NanoPassageCheck.remember(["a": note], file: file)
        try NanoPassageCheck.remember(["b": note], file: file)
        #expect(NanoPassageCheck.load(file) == ["a": note, "b": note])
    }

    /// The tabs and the transcript handles work on the open language alone.
    @MainActor @Test func theModelShowsTheOpenLanguagesPassages() {
        let nano = NanoModel()
        let clip = NanoClip(start: 1, end: 4)
        nano.draft = NanoDraft(clips: [clip])
        nano.draft.setEdit(.custom(1...3, of: clip), for: clip.id, language: "en")
        nano.selectedClipID = clip.id
        #expect(nano.shownClips.map(\.range) == [1...4])
        nano.language = "en-US"
        #expect(nano.shownClips.map(\.range) == [1...3] && nano.markedRange == 1...3)
        nano.language = "es"
        #expect(nano.shownClips.map(\.range) == [1...4])
        // Two kinds of Spanish share passages, not what was heard in them.
        let mexico = nano.reading("es-MX").entries.map(\.key)
        #expect(mexico != nano.reading("es-ES").entries.map(\.key))
        nano.draft.undo()
        nano.language = "en-US"
        #expect(nano.shownClips.map(\.range) == [1...4])
    }
}
