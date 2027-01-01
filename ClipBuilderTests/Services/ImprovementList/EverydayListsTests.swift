import Foundation
import Testing
@testable import Clip_Builder

/// Items 16, 17, 18, 20 and 22 of docs/Improvement-List-Plan.md.
@Suite struct EverydayListsTests {
    private func video(_ id: Int64, _ name: String, type: VideoType? = nil, drive: String? = nil) -> VideoRecord {
        var video = Fixtures.video(id: id)
        video.filename = name
        video.videoType = type?.rawValue
        video.driveFileID = drive
        return video
    }

    // MARK: 16

    @Test func downloadableVideosComeBeforeTheOnesNobodyUploaded() {
        let here = video(1, "alice.mp4"), drive = video(2, "bruno.mp4", drive: "x")
        #expect(NanoVideoFilter.away([here, drive], search: "").map(\.id) == [2, 1])
        #expect(NanoVideoFilter.away([here, drive], search: "alice").map(\.id) == [1])
        #expect(NanoVideoFilter.awayText(drive).contains("Download"))
        #expect(!NanoVideoFilter.awayText(here).contains("Download"))
        #expect(NanoVideoFilter.whereLine(here: 3, away: [here, drive]) == "3 on this Mac · 1 on Google Drive · 1 never uploaded")
        #expect(NanoVideoFilter.whereLine(here: 3, away: []) == nil)
    }

    // MARK: 17

    @Test func everyTypedWordHasToMatch() {
        let interview = video(1, "Entrevista_José.mp4", type: .interview)
        #expect(SourcesList.matches(interview, people: ["Alice Pereira"], search: "jose alice"))
        #expect(!SourcesList.matches(interview, people: ["Alice Pereira"], search: "jose bruno"))
        #expect(SourcesList.matches(interview, people: [], search: "  "))
        #expect(SourcesList.matches(interview, people: [], search: VideoType.interview.label))
        #expect(SourcesList.Filter.inDrive.takes(video(2, "a", drive: "x")) && !SourcesList.Filter.inDrive.takes(interview))
    }

    @Test func hiddenFilesAreCounted() {
        #expect(SourcesList.hiddenLine(0) == nil)
        #expect(SourcesList.hiddenLine(1)?.hasPrefix("1 more is") == true)
        #expect(SourcesList.hiddenLine(4)?.hasPrefix("4 more are") == true)
    }

    @Test func theStatusIsAFewWords() {
        func chip(_ state: AnalysisStepPresentation.State, _ title: String = "Transcript") -> AnalysisStepPresentation.Chip {
            .init(step: .transcript, state: state, title: title, help: "")
        }
        #expect(SourcesList.status(type: nil, chips: [chip(.missing)], sceneCount: 0).text == "Choose a type")
        #expect(SourcesList.status(type: .podcast, chips: [chip(.missing), chip(.missing)], sceneCount: 0).text == "Not analyzed")
        #expect(SourcesList.status(type: .podcast, chips: [chip(.done), chip(.missing)], sceneCount: 0).text == "1 step missing")
        #expect(SourcesList.status(type: .podcast, chips: [chip(.done), chip(.outdated)], sceneCount: 2).text == "Needs an update")
        #expect(SourcesList.status(type: .podcast, chips: [chip(.done)], sceneCount: 2) == .init(text: "Ready · 2 scenes", tone: .ready))
        #expect(SourcesList.status(type: nil, chips: [chip(.running, "Transcribing")], sceneCount: 0) == .init(text: "Transcribing", tone: .working))
    }

    @Test func aProjectNameIsTakenWhateverItsCaseOrAccents() {
        let project = ProjectRecord(id: 4, profileName: "test", name: "São Paulo", archived: true, isHome: false,
                                    sourceCount: 0, timelineCount: 0, outputCount: 0, thumbnailPaths: [])
        #expect(ProjectNames.taken(" sao paulo ", in: [project])?.id == 4)
        #expect(ProjectNames.taken("São Paulo", in: [project], except: 4) == nil)
        #expect(ProjectNames.taken("Rio", in: [project]) == nil)
        let question = ProjectNames.Question(name: "sao paulo", existing: project, action: .create(videoIDs: []))
        #expect(question.message.contains("in the archive"))
    }

    // MARK: 18

    @Test func onlyLongWorkInTheBackgroundIsAnnounced() {
        func notice(_ outcome: WorkNotices.Outcome, seconds: Double = 180, active: Bool = false, on: Bool = true) -> WorkNotices.Notice? {
            WorkNotices.notice("Analysis", outcome: outcome, seconds: seconds, appIsActive: active, isOn: on)
        }
        #expect(notice(.done) == .init(title: "Analysis: done", body: "It took 3 minutes."))
        #expect(notice(.done, seconds: 12) == nil && notice(.done, active: true) == nil && notice(.done, on: false) == nil)
        #expect(notice(.stopped) == nil)
        #expect(notice(.failed("No network\nstack")) == .init(title: "Analysis stopped with a problem", body: "No network"))
        #expect(notice(.failed(""))?.body.isEmpty == false)
        #expect(WorkNotices.quiet.contains(.teamSync))
    }

    // MARK: 20

    private func picks(_ mood: NanoMood, _ ranges: [(Double, Double)]) -> NanoSavedPicks {
        NanoSavedPicks(mood: mood, target: 30, transcript: "t", passages: ranges.map { .init(start: $0.0, end: $0.1) })
    }

    @Test func aPassageIsInOneReelOnly() {
        let moods = [picks(NanoMood.allCases[0], [(0, 28), (100, 128)]), picks(NanoMood.allCases[1], [(10, 38), (200, 228)])]
        let reels = NanoSeveral.candidates(moods, target: 30)
        #expect(reels.count == 3)
        let all = reels.flatMap(\.ranges)
        for (index, range) in all.enumerated() {
            #expect(!all.dropFirst(index + 1).contains { NanoPassagePick.overlap($0, range) })
        }
        // What step 3 holds is in none of them.
        #expect(!NanoSeveral.candidates(moods, target: 30, inReel: [90...140]).flatMap(\.ranges).contains { $0.lowerBound == 100 })
        #expect(NanoSeveral.candidates([picks(NanoMood.allCases[0], [(0, 3)])], target: 30).isEmpty)
    }

    @Test func reelsAreTitledByTheirTopic() {
        func topic(_ title: String, _ start: Double, _ end: Double) -> TopicRange {
            TopicRange(id: 1, videoID: 1, title: title, startTime: start, endTime: end, summary: "", speakerKeys: [])
        }
        #expect(NanoSeveral.title([20...50], topics: [topic("Early days", 0, 25), topic("Her first fight", 25, 90)], words: []) == "Her first fight")
        #expect(NanoSeveral.title([20...50], topics: [topic("Topic 2", 0, 90)], words: []) != "Topic 2")
        #expect(NanoSeveral.numbered(["A", "B", "A"]) == ["A", "B", "A 2"])
    }

    @Test func theTotalCountsEveryLanguageAndCharge() {
        let total = NanoSeveral.total([(30, 400), (20, 200)], versions: 2, dubs: [.init(creditsPerCharacter: 0.5, dollarsPerSecond: 0.05)])
        #expect(total.reels == 4 && total.credits == 300 && abs(total.dollars - 2.5) < 0.001)
        #expect(total.button == "Generate 4 Reels")
        #expect(total.line == "4 reels · about 300 credits · about $2.50 of lip sync")
        #expect(NanoSeveral.total([(30, 400)], versions: 1, dubs: []).line == "1 reel · nothing to pay")
        #expect(NanoSeveral.Total().line == "Tick the reels to make")
    }

    // MARK: 22

    @Test func aSceneCardSaysWhatHappens() {
        var scene = Fixtures.scene(start: 124, end: 168)
        #expect(SceneCardText.title(scene) == "Fixture scene")
        #expect(SceneCardText.place(scene) == "2:04–2:48 · fixture.mp4")
        scene.narrative = " "
        scene.parentSceneID = 9
        #expect(SceneCardText.title(scene) == "fixture")
        #expect(SceneCardText.place(scene).contains("part of a sequence"))
    }
}
