// MAP
// State and change tracking ........ top of TranscriptSheet
// Find, speaker filter, doubtful words (state, rules glue, Replace, Fix) .. "MARK: - Find and fix"
// Body, sheets and dialogs ......... `body`, `editableBody`
// Title bar, toolbar, edit bar, notices, Show menu, Fix Speakers
// One line (`segmentRow`), its texts and compare view
// Video panel, tags, Topics view, re-cut by speaker, playback
// Speaker menu, load, save, revert
// Views in their own files: TranscriptFindRow.swift (find row, replace strip),
// TranscriptWordFixStrip.swift (fix strip, corrections sheet)

import AVKit
import SwiftUI
import UniformTypeIdentifiers

/// The whole transcript of one video, every segment editable in place.
/// Save writes all changed segments at once; a segment edited before can
/// be reverted to what the transcriber produced. Opened from the Raw
/// Videos detail pane and from batch/scene context menus.
struct TranscriptSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let video: VideoRecord
    var focusSetsPicker = false
    /// Languages to check (codes, e.g. from Generate's unreviewed-transcript
    /// alert): offered for translation when missing, and on open the list
    /// shows only them when present.
    var focusLanguages: [String] = []

    private var currentVideo: VideoRecord {
        store.videos.first { $0.id == video.id } ?? video
    }

    private var coverage: AnalysisCoverage.Report {
        AnalysisCoverage.report(video: currentVideo, activeRun: store.activeLayer(videoID: video.id).run,
                                scenes: currentVideoScenes, transcriptCount: rows.count, passes: store.analysisPasses)
    }

    @State private var rows: [TranscriptRow] = []
    @State private var transcriptionSets: [TranscriptionSet] = []
    @State private var selectedTranscriptionKey = ""
    @State private var activeTranscriptionKey: String?
    @State private var pinnedTranscriptionKey: String?
    @State private var missingTranscriptionPin = false
    @FocusState private var setsPickerFocused: Bool
    /// Edited text per segment id; only segments whose text differs from
    /// the stored row are written on Apply.
    @State private var drafts: [Int64: String] = [:]
    /// Each line's translations, shown under it (by original row id).
    @State private var translationsByRow: [Int64: [TranscriptRow]] = [:]
    /// The languages the pills turned off; never all of them.
    @State private var hiddenLanguages: Set<TranscriptTranslationRows.Language> = []
    private var languages: [TranscriptTranslationRows.Language] { TranscriptTranslationRows.languages(rows) }
    private var missingLanguages: [String] {
        let languages = store.projectLanguages
        return TranscriptTranslationRows.missing(captions: languages.captions + languages.dub + focusLanguages, rows: rows)
    }
    /// Review state per language of the set on show (TranscriptReview).
    @State private var reviewStates: [TranscriptTranslationRows.Language: TranscriptReview.State] = [:]
    /// `focusLanguages` filtered the list once; later loads leave the pills alone.
    @State private var appliedFocus = false
    private func shows(_ row: TranscriptRow) -> Bool {
        !hiddenLanguages.contains(.init(code: row.language, isTranslation: row.isTranslation))
    }
    /// Who says a line, as changed here and not yet applied.
    @State private var speakerDrafts: [Int64: TranscriptRow.SpeakerAttribution] = [:]
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var confirmDiscard = false
    @State private var showTools = false
    /// The New Transcript chooser in the title bar.
    @State private var showNewTranscript = false
    @State private var editMode = false
    @State private var compareMode = false
    /// The version being renamed from the version menu, and the name typed.
    @State private var renamingSet: TranscriptionSet?
    @State private var renameText = ""
    @State private var confirmRevertAll = false
    @State private var confirmDeleteSet = false
    @State private var confirmDeleteAllSets = false
    @State private var confirmUndoRecut = false
    @State private var undoRecutEditCount = 0
    @State private var showsQA = false
    /// The topics of the active transcript, as a third view beside Lines and Q&A.
    @State private var showsTopics = false
    @State private var topics: [TopicRange] = []
    /// Cleanup cuts still waiting for a decision, shown on their button.
    @State private var pendingCuts = 0
    /// The line a picked topic starts at; the list scrolls to it.
    @State private var scrollTarget: Int64?
    private var analysisJob: AppJob? { store.jobs.latest(.transcriptAnalysis, subjectID: String(video.id)) }
    /// Lines on show: the controls that act on lines hide in the other views.
    private var showsLines: Bool { !showsQA && !(showsTopics && !topics.isEmpty) }
    @State private var videoScenes: [SceneRecord] = []
    /// Who is talking: the podcast pass's speaker turns and this video's
    /// roster, for the speaker column and its menu.
    @State private var turns: [SpeakerTurn] = []
    @State private var roster: [VideoPersonRecord] = []
    /// Who says each line, worked out once per load (a row's menu asks
    /// about every other row for "all lines by …").
    @State private var speakerLabels: [Int64: String] = [:]
    /// The scenes of this video that cover each line (by the line's
    /// midpoint) and the tags they carry, housekeeping tags dropped —
    /// worked out once per load. Tags are read-only here; the Scenes
    /// screen edits them.
    @State private var lineScenes: [Int64: [SceneRecord]] = [:]
    @State private var lineTags: [Int64: [String]] = [:]
    /// Only lines inside scenes carrying this tag are listed; "" = all.
    @State private var tagFilter = ""
    /// What the video panel is playing: a line's range or a tagged scene.
    @State private var playing: PlayingRange?
    /// The player's clock while something plays, for following the line.
    @State private var playbackTime: Double?
    @State private var timeObserver: Any?

    struct PlayingRange: Equatable {
        var start: Double
        /// nil: on to the end of the file.
        var end: Double?
        var label: String
        /// The line whose ▶ started it (nil for a tag's scene).
        var rowID: Int64?
        /// The unnamed voice whose sample this is.
        var voice: Int?
    }
    /// One player for the whole sheet, shown in the right panel: a line's
    /// play button (or a tag chip) seeks it to the range and a boundary
    /// observer stops it at the range's end.
    @State private var player: AVPlayer?
    @AppStorage(PlaybackSpeed.key) private var speed = 1.0
    @State private var boundaryObserver: Any?
    @State private var endObserver: NSObjectProtocol?
    /// The player being opened, shared by every request that arrives meanwhile.
    @State private var preparing: Task<AVPlayer?, Never>?
    /// Bumped by each play request and on release: a stale request stops.
    @State private var playToken = 0
    /// Bumped when the player is released (sheet closed).
    @State private var playerEpoch = 0
    /// The file is not on this Mac (a Drive copy not downloaded), so the
    /// play buttons stay off.
    @State private var playbackUnavailable = false
    /// A re-cut by speaker happened (the transcriber's rows are backed up).
    @State private var hasRecut = false
    /// What the last Re-cut did, shown briefly under the header.
    @State private var recutNote: String?
    /// The lines waiting for a person from the face finder, opened at a line's speaker.
    @State private var findingSpeaker: SpeakerSearch?

    private struct SpeakerSearch: Equatable {
        var rowID: Int64
        var lines: [Int64]
        var title: String
    }
    /// Voices nobody on screen owns, with or without a name.
    @State private var unseenVoices: [UnseenVoices.Voice] = []
    /// The voice whose sample is playing.
    private var mappingJob: AppJob? { store.jobs.latest(.mapSpeakers, subjectID: String(video.id)) }
    /// True until the job's task has really ended: Stop marks the job
    /// cancelled at once, while its last writes may still be landing.
    private var isMappingSpeakers: Bool {
        mappingJob?.status == .running || store.speakerMappingVideoIDs.contains(video.id)
    }
    private var translationJob: AppJob? {
        store.jobs.latest(.transcriptTranslation, subjectID: "\(video.id):\(selectedTranscriptionKey)")
    }
    /// Lines attributed by hand that the speaker map does not agree with.
    @State private var unlearnedCorrections = 0
    /// The map's latest log line while it runs.
    private var mappingStatus: String? { mappingJob?.statusLine }
    /// Lines whose speaker the last Fix Speakers changed, with the
    /// name they had before.
    @State private var changedByMap: [Int64: String] = [:]

    // Find, the one-speaker filter and doubtful words (see "Find and fix").
    @State private var searchText = ""
    @State private var searchMatches: [TranscriptSearchRules.Match] = []
    @State private var currentMatch: Int?
    @FocusState private var searchFocused: Bool
    @State private var showsReplace = false
    @State private var replaceText = ""
    @State private var replaceNote: String?
    /// The only speaker whose lines show; nil shows everyone.
    @State private var speakerFilter: String?
    /// Every doubtful word of the loaded lines, in transcript order, and per line.
    @State private var doubts: [TranscriptWordRules.Doubt] = []
    @State private var doubtsByRow: [Int64: [TranscriptWordRules.Doubt]] = [:]
    @State private var rowsByID: [Int64: TranscriptRow] = [:]
    /// Word fixes not applied yet: line, token position in the stored
    /// text, the new token ("" removes it). The line's draft is built
    /// from these; typing over the draft in Edit Text retires them.
    @State private var wordFixes: [Int64: [Int: String]] = [:]
    /// Words marked right, not applied yet: line, position, the word.
    @State private var emphasisDrafts: [Int64: TranscriptEmphasisRules.Edit] = [:]
    @State private var emphasisRow: Int64?
    @State private var confirmDiscardEdits = false
    /// The line clicked last: the panel shows it while nothing plays.
    @State private var selectedRowID: Int64?
    /// The list has the keys: Space plays the selected line, arrows move it.
    @FocusState private var listFocused: Bool
    @AppStorage("TranscriptPlayerHidden") private var playerHidden = false
    /// The "set by hand" notice was closed for this sheet.
    @State private var hidesLearnNotice = false
    @State private var confirmedWords: [Int64: [Int: String]] = [:]
    @State private var fixingWord: TranscriptWordRules.WordID?
    @State private var showCorrections = false
    static let doubtfulFilter = "doubtful:words"
    /// Consecutive lines by one speaker read as one block.
    @AppStorage("transcript.groupBySpeaker") private var groupBySpeaker = false

    static let editedFilter = "edited:text"
    private var editedCount: Int { rows.count { !$0.isTranslation && $0.originalText != nil } }
    private var canCompare: Bool { editedCount > 0 || !changedIDs.isEmpty }

    static let changedByMapFilter = "changed:map"

    private var changedIDs: [Int64] {
        rows.compactMap { row in
            (drafts[row.id] ?? row.text) != row.text ? row.id : nil
        }
    }

    private var changedSpeakerIDs: [Int64] {
        rows.compactMap { row in
            guard let draft = speakerDrafts[row.id] else { return nil }
            return draft != row.speaker ? row.id : nil
        }
    }

    private var markedRightCount: Int { confirmedWords.values.reduce(0) { $0 + $1.count } }

    private var hasChanges: Bool { !changedIDs.isEmpty || !changedSpeakerIDs.isEmpty || markedRightCount > 0 || !emphasisDrafts.isEmpty }

    private var changeSummary: String {
        var parts: [String] = []
        let changed = rows.filter { (drafts[$0.id] ?? $0.text) != $0.text }
        let lines = changed.count { !$0.isTranslation }, translations = changed.count - lines
        if lines > 0 { parts.append("\(lines) line\(lines == 1 ? "" : "s") changed") }
        if translations > 0 { parts.append("\(translations) translation\(translations == 1 ? "" : "s") changed") }
        if !changedSpeakerIDs.isEmpty { parts.append("\(changedSpeakerIDs.count) speaker change\(changedSpeakerIDs.count == 1 ? "" : "s")") }
        if markedRightCount > 0 { parts.append("\(markedRightCount) word\(markedRightCount == 1 ? "" : "s") marked right") }
        if !emphasisDrafts.isEmpty { parts.append("\(emphasisDrafts.count) line emphasis change(s)") }
        return parts.joined(separator: " · ")
    }

    /// The line with its pending speaker change applied.
    private func effective(_ row: TranscriptRow) -> TranscriptRow {
        guard let draft = speakerDrafts[row.id] else { return row }
        var row = row
        row.speaker = draft
        return row
    }

    private func speakerLabel(_ row: TranscriptRow) -> String? {
        guard speakerDrafts[row.id] != nil else { return speakerLabels[row.id] }
        return TranscriptSpeakers.label(for: effective(row), turns: turns, roster: roster, people: store.people)
    }

    /// The speaker turn under most of the line — the app's own guess.
    private func bestTurn(for row: TranscriptRow) -> SpeakerTurn? {
        var best: (turn: SpeakerTurn, overlap: Double)?
        for turn in turns {
            let overlap = min(turn.end, row.endTime) - max(turn.start, row.startTime)
            if overlap > 0, overlap > (best?.overlap ?? 0) { best = (turn, overlap) }
        }
        return best?.turn
    }

    private var showChoice: TranscriptLineFilter.Show {
        tagFilter.isEmpty ? .all
            : tagFilter == Self.editedFilter ? .edited
            : tagFilter == Self.changedByMapFilter ? .changedByMap
            : tagFilter == Self.doubtfulFilter ? .doubtful : .tag(tagFilter)
    }

    /// The lines on show: the Show menu's choice and the speaker filter.
    private var visibleRows: [TranscriptRow] {
        TranscriptLineFilter.lines(rows, show: showChoice, speaker: speakerFilter, label: speakerLabel,
                                   tags: { lineTags[$0] ?? [] }, changedByMap: Set(changedByMap.keys),
                                   doubtful: showChoice == .doubtful ? Set(allOpenDoubts.map(\.id.rowID)) : [])
    }

    // MARK: - Find and fix

    private var speakerChoices: [TranscriptLineFilter.Speaker] {
        TranscriptLineFilter.speakers(rows, label: speakerLabel)
    }

    /// Fixing words waits while Apply writes (it clears what is pending)
    /// and while Fix Speakers runs (it replaces the lines).
    private var wordEditsBlocked: Bool { isSaving || isMappingSpeakers }

    /// The word fixes standing for a line; nil once its draft was typed
    /// over in Edit Text (its doubtful words then wait for Apply).
    private func standingFixes(_ row: TranscriptRow) -> [Int: String]? {
        guard let draft = drafts[row.id], draft != row.text else { return [:] }
        let fixes = wordFixes[row.id] ?? [:]
        return TranscriptWordRules.replacing(text: row.text, fixes: fixes) == draft ? fixes : nil
    }

    private func isOpen(_ doubt: TranscriptWordRules.Doubt) -> Bool {
        guard let row = rowsByID[doubt.id.rowID], let fixes = standingFixes(row) else { return false }
        return fixes[doubt.id.index] == nil && confirmedWords[row.id]?[doubt.id.index] == nil
    }

    /// Doubtful words nothing was decided about yet, hidden lines included.
    private var allOpenDoubts: [TranscriptWordRules.Doubt] { doubts.filter(isOpen) }

    /// The same, on the lines on show: what the stepper walks.
    private var openDoubts: [TranscriptWordRules.Doubt] {
        guard !doubts.isEmpty else { return [] }
        let shown = Set(visibleRows.map(\.id))
        return allOpenDoubts.filter { shown.contains($0.id.rowID) }
    }

    private func openDoubts(in row: TranscriptRow) -> [TranscriptWordRules.Doubt] {
        (doubtsByRow[row.id] ?? []).filter(isOpen)
    }

    private static func wordURL(_ id: TranscriptWordRules.WordID) -> URL? {
        URL(string: "clipbuilder-word://fix/\(id.rowID)/\(id.index)")
    }

    private static func wordID(_ url: URL) -> TranscriptWordRules.WordID? {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard url.scheme == "clipbuilder-word", parts.count == 2,
              let row = Int64(parts[0]), let index = Int(parts[1]) else { return nil }
        return .init(rowID: row, index: index)
    }

    /// The spoken line as it reads now: fixes in place, doubtful words
    /// underlined and clickable, search matches marked.
    private func spokenText(_ row: TranscriptRow) -> AttributedString {
        let open = openDoubts(in: row)
        let fixes = standingFixes(row) ?? [:]
        var result: AttributedString
        if open.isEmpty && fixes.isEmpty {
            result = AttributedString(drafts[row.id] ?? row.text)
        } else {
            let doubtAt = Dictionary(open.map { ($0.id.index, $0) }, uniquingKeysWith: { first, _ in first })
            result = AttributedString()
            for (index, token) in TranscriptWordRules.tokens(row.text).enumerated() {
                let shown = fixes[index] ?? token
                if shown.isEmpty { continue }
                if !result.characters.isEmpty { result += AttributedString(" ") }
                var part = AttributedString(shown)
                if fixes[index] != nil {
                    part.foregroundColor = .accentColor
                } else if let doubt = doubtAt[index] {
                    // Blue: Proofread has a suggestion. Grey: the transcriber was unsure.
                    part.underlineStyle = Text.LineStyle(pattern: .dot, color: doubt.suggestion != nil ? .accentColor : .secondary)
                    part.link = Self.wordURL(doubt.id)
                    part.foregroundColor = .primary
                    if fixingWord == doubt.id { part.backgroundColor = Color.accentColor.opacity(0.3) }
                }
                result += part
            }
        }
        markEmphasis(in: &result, row: row)
        markMatches(in: &result, rowID: row.id)
        return result
    }

    private func emphasisWords(_ row: TranscriptRow) -> [TranscriptWord]? {
        TranscriptEmphasisRules.applying(emphasisDrafts[row.id] ?? .init(text: row.text, marks: [:]),
            text: row.text, words: row.words, start: row.startTime, end: row.endTime)
    }

    /// Caption emphasis for one text of a line. The button shows on the
    /// selected line and wherever words carry a mark or an unapplied change;
    /// other lines stay text only. Never on hover: a row that grows under
    /// the pointer moves the next one away from the click.
    @ViewBuilder private func emphasisControl(_ row: TranscriptRow, lineID: Int64, hovered: Bool) -> some View {
        if !editMode, !compareMode, let words = emphasisWords(row) {
            let marked = words.count { $0.emphasis != nil }
            let open = emphasisRow == row.id
            if open || selectedRowID == lineID || marked > 0 || emphasisDrafts[row.id] != nil {
            HStack(spacing: 6) {
                Button(open ? "Hide emphasis"
                       : marked > 0 ? "Emphasis on \(marked) word\(marked == 1 ? "" : "s")…" : "Emphasis…") {
                    emphasisRow = open ? nil : row.id
                }.controlSize(.mini).fixedSize()
                .help("Choose which words the captions emphasise in this text")
                if emphasisDrafts[row.id] != nil {
                    Text("Changed, not applied").foregroundStyle(.orange).fixedSize()
                    Button("Undo emphasis") { emphasisDrafts[row.id] = nil }.controlSize(.mini).fixedSize()
                }
            }.font(.caption).lineLimit(1)
                .disabled(wordEditsBlocked || (drafts[row.id] ?? row.text) != row.text)
            if open {
                TranscriptEmphasisStrip(words: words) { selected, mark in
                    var edit = emphasisDrafts[row.id] ?? .init(text: row.text, marks: [:])
                    for index in selected { edit.marks[index] = mark }
                    emphasisDrafts[row.id] = edit
                }.disabled(wordEditsBlocked || (drafts[row.id] ?? row.text) != row.text)
            }
            }
        }
    }

    private func markEmphasis(in text: inout AttributedString, row: TranscriptRow) {
        guard (drafts[row.id] ?? row.text) == row.text, let words = emphasisWords(row) else { return }
        var cursor = text.startIndex
        for word in words {
            guard let range = text[cursor...].range(of: word.word) else { continue }
            cursor = range.upperBound
            switch word.emphasis {
            case "primary":
                text[range].font = .body.bold()
                text[range].underlineStyle = Text.LineStyle(pattern: .solid, color: .accentColor)
            case "alternate":
                text[range].font = .body.italic()
                text[range].underlineStyle = Text.LineStyle(pattern: .dash, color: .accentColor)
            case "none":
                // Dimmed, not dotted: a dotted underline is a doubtful word.
                // Translations are already secondary, so they go fainter.
                text[range].foregroundColor = row.isTranslation ? Color.secondary.opacity(0.5) : .secondary
            default: break
            }
        }
    }

    private func markMatches(in text: inout AttributedString, rowID: Int64) {
        guard !searchMatches.isEmpty else { return }
        let plain = String(text.characters)
        let current = currentMatch.flatMap { searchMatches.indices.contains($0) ? searchMatches[$0] : nil }
        for (ordinal, range) in TranscriptSearchRules.ranges(of: searchText, in: plain).enumerated() {
            guard let found = Range(range, in: text) else { continue }
            let isCurrent = current?.rowID == rowID && current?.ordinal == ordinal
            text[found].backgroundColor = isCurrent ? Color.yellow : Color.yellow.opacity(0.3)
            if isCurrent { text[found].foregroundColor = .black }
        }
    }

    private func matchedText(_ row: TranscriptRow) -> AttributedString {
        var text = AttributedString(drafts[row.id] ?? row.text)
        markEmphasis(in: &text, row: row)
        markMatches(in: &text, rowID: row.id)
        return text
    }

    /// What Find reads: every line on show with the texts drawn under it.
    @State private var loadRevision = 0

    private nonisolated struct SearchInput: Equatable {
        var query: String
        var lines: [Int64]
        var drafts: [Int64: String]
        var hidden: Set<TranscriptTranslationRows.Language>
        var loaded: Int
    }

    private var searchInput: SearchInput {
        let query = TranscriptSearchRules.query(searchText)
        // Nothing to track while the field is empty.
        guard !query.isEmpty else { return SearchInput(query: "", lines: [], drafts: [:], hidden: [], loaded: 0) }
        return SearchInput(query: query, lines: visibleRows.map(\.id), drafts: drafts, hidden: hiddenLanguages, loaded: loadRevision)
    }

    private func refreshSearch(queryChanged: Bool) {
        let previous = currentMatch.flatMap { searchMatches.indices.contains($0) ? searchMatches[$0] : nil }
        let visible = visibleRows
        let lines = visible.map { row in
            TranscriptSearchRules.Line(id: row.id, texts: ([row] + (translationsByRow[row.id] ?? [])).filter(shows).map {
                ($0.id, drafts[$0.id] ?? $0.text)
            })
        }
        searchMatches = TranscriptSearchRules.matches(query: searchText, lines: lines)
        currentMatch = TranscriptSearchRules.settle(previous: queryChanged ? nil : previous, in: searchMatches,
                                                    lineOrder: visible.map(\.id))
        if queryChanged, let currentMatch { scrollTarget = searchMatches[currentMatch].lineID }
        if searchMatches.isEmpty { replaceNote = nil }
    }

    private func stepMatch(forward: Bool) {
        if !showsLines { viewChoice.wrappedValue = 0 }
        guard let next = TranscriptSearchRules.step(from: currentMatch, count: searchMatches.count, forward: forward) else { return }
        currentMatch = next
        scrollTarget = searchMatches[next].lineID
    }

    /// The correction Replace would make: nil unless the search is one whole word.
    private var replaceRule: TranscriptCorrectionRules.Rule? {
        TranscriptCorrectionRules.rule(from: searchText, to: replaceText.isEmpty ? "x" : replaceText)
    }

    /// The current match as a whole word of a spoken line: the line and
    /// the token's position in the text on show.
    private var replaceTarget: (row: TranscriptRow, index: Int)? {
        guard let currentMatch, searchMatches.indices.contains(currentMatch) else { return nil }
        let match = searchMatches[currentMatch]
        guard let row = rowsByID[match.rowID], !row.isTranslation,
              let index = TranscriptSearchRules.replaceableToken(query: searchText, text: drafts[row.id] ?? row.text,
                                                                 ordinal: match.ordinal) else { return nil }
        return (row, index)
    }

    private func occurrences(of word: String) -> Int {
        let key = TranscriptCorrectionRules.key(word)
        guard !key.isEmpty else { return 0 }
        return rows.reduce(0) { total, row in
            guard !row.isTranslation else { return total }
            return total + TranscriptWordRules.tokens(drafts[row.id] ?? row.text).count { TranscriptCorrectionRules.key($0) == key }
        }
    }

    /// Put a new token at a position of the text on show. While every
    /// standing fix is one word for one word the positions are those of the
    /// stored text and the line stays a list of word fixes; otherwise the
    /// draft is rewritten as if typed.
    private func setToken(_ token: String, at index: Int, in row: TranscriptRow) {
        // The position on show back to the stored word it came from, so the
        // line stays a list of word fixes after a word was removed, split
        // or already replaced.
        if var fixes = standingFixes(row),
           let origin = TranscriptWordRules.origin(of: index, tokenCount: TranscriptWordRules.tokens(row.text).count, fixes: fixes) {
            if let standing = fixes[origin.position] {
                fixes[origin.position] = TranscriptWordRules.replacing(text: standing, fixes: [origin.offset: token])
            } else {
                fixes[origin.position] = token
            }
            setFixes(fixes, for: row)
        } else {
            drafts[row.id] = TranscriptWordRules.replacing(text: drafts[row.id] ?? row.text, fixes: [index: token])
            wordFixes[row.id] = nil
        }
    }

    private func setFixes(_ fixes: [Int: String], for row: TranscriptRow) {
        let fixes = fixes.filter { index, token in TranscriptWordRules.tokens(row.text).indices.contains(index)
            && TranscriptWordRules.tokens(row.text)[index] != token }
        wordFixes[row.id] = fixes.isEmpty ? nil : fixes
        drafts[row.id] = fixes.isEmpty ? nil : TranscriptWordRules.replacing(text: row.text, fixes: fixes)
    }

    /// Fix every whole-word occurrence in the spoken text. Returns how many changed.
    @discardableResult
    private func replaceAll(_ rule: TranscriptCorrectionRules.Rule) -> Int {
        var count = 0
        for row in rows where !row.isTranslation {
            // Right to left, so a several-word replacement never moves a position still to visit.
            let tokens = TranscriptWordRules.tokens(drafts[row.id] ?? row.text)
            for (index, token) in tokens.enumerated().reversed() {
                guard let fixed = TranscriptCorrectionRules.replacement(token, rule: rule), fixed != token else { continue }
                setToken(fixed, at: index, in: rowsByID[row.id] ?? row)
                count += 1
            }
        }
        return count
    }

    private func replaceCurrent() {
        guard !wordEditsBlocked, let target = replaceTarget, let rule = TranscriptCorrectionRules.rule(from: searchText, to: replaceText) else { return }
        let tokens = TranscriptWordRules.tokens(drafts[target.row.id] ?? target.row.text)
        guard tokens.indices.contains(target.index),
              let fixed = TranscriptCorrectionRules.replacement(tokens[target.index], rule: rule) else { return }
        setToken(fixed, at: target.index, in: target.row)
        replaceNote = "Replaced 1. Apply saves it."
    }

    private func replaceEvery(always: Bool) {
        guard !wordEditsBlocked, let rule = TranscriptCorrectionRules.rule(from: searchText, to: replaceText) else { return }
        let count = replaceAll(rule)
        if always { store.alwaysFixTranscriptWord(rule) }
        replaceNote = "Replaced \(count). Apply saves \(count == 1 ? "it" : "them")."
            + (always ? " \"\(rule.from) → \(rule.to)\" is now in this profile's corrections." : "")
    }

    private var fixingDoubt: TranscriptWordRules.Doubt? {
        guard let fixingWord, !wordEditsBlocked else { return nil }
        return doubtsByRow[fixingWord.rowID]?.first { $0.id == fixingWord && isOpen($0) }
    }

    /// Open the next (or previous) undecided doubtful word on show, after
    /// `id` in transcript order; wraps round.
    private func stepDoubt(from id: TranscriptWordRules.WordID?, forward: Bool) {
        if !showsLines { viewChoice.wrappedValue = 0 }
        let open = openDoubts
        guard !open.isEmpty else { fixingWord = nil; return }
        let openIDs = Set(open.map(\.id))
        var next = forward ? open.first : open.last
        if let id, let at = doubts.firstIndex(where: { $0.id == id }) {
            let ordered = forward ? Array(doubts[(at + 1)...]) + Array(doubts[..<at])
                : Array(doubts[..<at].reversed()) + Array(doubts[(at + 1)...].reversed())
            next = ordered.first { openIDs.contains($0.id) }
        }
        fixingWord = next?.id
        if let next { scrollTarget = next.id.rowID }
    }

    private func fix(_ doubt: TranscriptWordRules.Doubt, with text: String) {
        guard !wordEditsBlocked, let row = rowsByID[doubt.id.rowID], var fixes = standingFixes(row) else { return }
        fixes[doubt.id.index] = TranscriptWordRules.replacement(for: doubt.text, with: text)
        setFixes(fixes, for: row)
        stepDoubt(from: doubt.id, forward: true)
    }

    private func fixAll(_ doubt: TranscriptWordRules.Doubt, to text: String, always: Bool) {
        guard !wordEditsBlocked,
              let rule = TranscriptCorrectionRules.rule(from: TranscriptWordRules.parts(doubt.text).core, to: text) else { return }
        replaceAll(rule)
        if always { store.alwaysFixTranscriptWord(rule) }
        stepDoubt(from: doubt.id, forward: true)
    }

    private func markRight(_ doubt: TranscriptWordRules.Doubt) {
        guard !wordEditsBlocked else { return }
        confirmedWords[doubt.id.rowID, default: [:]][doubt.id.index] = doubt.text
        stepDoubt(from: doubt.id, forward: true)
    }

    private func hear(_ doubt: TranscriptWordRules.Doubt) {
        let range = TranscriptWordRules.listenRange(start: doubt.start, end: doubt.end, duration: video.duration)
        Task {
            await play(start: range.lowerBound, end: range.upperBound,
                       label: "\"\(TranscriptWordRules.parts(doubt.text).core)\" at \(doubt.start.timecode)", rowID: doubt.id.rowID)
        }
    }

    private func dropPendingWordWork() {
        wordFixes = [:]
        confirmedWords = [:]
        emphasisDrafts = [:]
        emphasisRow = nil
        fixingWord = nil
        replaceNote = nil
    }

    private var proofreadJob: AppJob? {
        store.proofreadJob(videoID: video.id, setKey: selectedTranscriptionKey.isEmpty ? activeTranscriptionKey : selectedTranscriptionKey)
    }

    private func proofread() {
        store.startProofreading(video: currentVideo,
                                setKey: selectedTranscriptionKey.isEmpty ? activeTranscriptionKey : selectedTranscriptionKey)
    }

    /// Find's keys, the reloads and the sheet the find row needs: apart from
    /// `editableBody`, whose modifier chain is at the type checker's limit.
    private func findSupport(_ content: some View) -> some View {
        content
        // Proofread saved a part's suggestions: underline them.
        .onChange(of: store.transcriptMarksRevision[video.id]) { _, _ in
            Task { await load() }
        }
        .onChange(of: searchInput) { old, new in
            refreshSearch(queryChanged: old.query != new.query)
        }
        .onChange(of: editMode) { _, editing in
            if editing { fixingWord = nil }
        }
        .background {
            // Find's keys, wherever the focus is in the sheet.
            Group {
                Button("Find in Transcript") {
                    if !showsLines { viewChoice.wrappedValue = 0 }
                    searchFocused = true
                }
                .keyboardShortcut("f", modifiers: .command)
                Button("Next Match") { stepMatch(forward: true) }.keyboardShortcut("g", modifiers: .command)
                Button("Previous Match") { stepMatch(forward: false) }.keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Edit Text") {
                    if showsLines, !editMode, !isSaving, !rows.isEmpty, !isMappingSpeakers { editMode = true }
                }
                .keyboardShortcut("e", modifiers: .command)
            }
            .opacity(0).accessibilityHidden(true).allowsHitTesting(false)
        }
        .sheet(isPresented: $showCorrections) { TranscriptCorrectionsSheet() }
    }

    @ViewBuilder
    private var findRow: some View {
        TranscriptFindRow(searchText: $searchText, matchCount: searchMatches.count, currentMatch: currentMatch,
                          focused: $searchFocused, showsReplace: $showsReplace, canReplace: !wordEditsBlocked && !editMode,
                          speakers: speakerChoices, speakerFilter: $speakerFilter, doubtCount: openDoubts.count,
                          onStep: stepMatch, onDoubtStep: { stepDoubt(from: fixingWord, forward: $0) },
                          doubtFilterOn: tagFilter == Self.doubtfulFilter,
                          onDoubtFilter: { tagFilter = tagFilter == Self.doubtfulFilter ? "" : Self.doubtfulFilter },
                          onClearFilters: tagFilter.isEmpty && speakerFilter == nil ? nil : {
                              tagFilter = ""
                              speakerFilter = nil
                          })
        if showsReplace, !TranscriptSearchRules.query(searchText).isEmpty, !editMode, !wordEditsBlocked {
            TranscriptReplaceStrip(query: TranscriptSearchRules.query(searchText), replaceText: $replaceText,
                                   canReplaceCurrent: replaceTarget != nil,
                                   allCount: replaceRule == nil ? nil : occurrences(of: searchText), note: replaceNote,
                                   onReplace: replaceCurrent, onReplaceAll: { replaceEvery(always: false) },
                                   onAlways: { replaceEvery(always: true) })
        }
    }

    /// Proofread's progress and outcome, under the toolbar.
    @ViewBuilder
    private var proofreadStrip: some View {
        if let job = proofreadJob, job.status == .running {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text(job.statusLine.isEmpty ? "Proofreading this transcript…" : job.statusLine)
                    .foregroundStyle(.secondary).truncationMode(.tail)
                Text("Doubtful words are underlined as each part finishes.").foregroundStyle(.tertiary).layoutPriority(-1)
                Button("Stop") { store.jobs.cancel(job.id) }
                    .controlSize(.small).fixedSize().help("Stop proofreading. Words already underlined stay.")
            }
            .font(.caption).lineLimit(1)
        } else if let job = proofreadJob, job.status == .done, showsLines {
            let count = allOpenDoubts.count
            HStack(spacing: 8) {
                Label(count == 0 ? "Proofread finished: nothing to check."
                      : "Proofread finished: \(count) word\(count == 1 ? "" : "s") to check.", systemImage: "sparkles")
                    .foregroundStyle(.secondary).truncationMode(.tail)
                if count > 0 {
                    Button("Review") { stepDoubt(from: nil, forward: true) }
                        .controlSize(.small).fixedSize().help("Open the first doubtful word")
                }
            }
            .font(.caption).lineLimit(1)
        }
    }

    /// Where each speaker block ends (the end time of its last visible
    /// line), per visible row, for the grouped reading.
    nonisolated static func blockEnds(_ rows: [TranscriptRow], sameSpeaker: (TranscriptRow, TranscriptRow) -> Bool) -> [Double] {
        var ends = [Double](repeating: 0, count: rows.count)
        var index = rows.count - 1
        while index >= 0 {
            let end = rows[index].endTime
            var start = index
            while start > 0, sameSpeaker(rows[start - 1], rows[start]) { start -= 1 }
            for i in start...index { ends[i] = end }
            index = start - 1
        }
        return ends
    }

    /// Bracket edges for consecutive visible lines in the same Q&A scene.
    /// Hidden lines do not split a run; visible lines without an exchange do.
    nonisolated static func exchangeSpans(_ rows: [TranscriptRow], exchange: (TranscriptRow) -> Int64?) -> [Int: ExchangeEdge] {
        let exchanges = rows.map(exchange)
        var edges: [Int: ExchangeEdge] = [:]
        for index in exchanges.indices {
            guard let id = exchanges[index] else { continue }
            let continuesBefore = index > 0 && exchanges[index - 1] == id
            let continuesAfter = index + 1 < exchanges.count && exchanges[index + 1] == id
            switch (continuesBefore, continuesAfter) {
            case (false, false): edges[index] = .only
            case (false, true): edges[index] = .first
            case (true, true): edges[index] = .middle
            case (true, false): edges[index] = .last
            }
        }
        return edges
    }

    private func exchangeScene(_ row: TranscriptRow) -> SceneRecord? {
        lineScenes[row.id]?.first { !$0.ignored && $0.tags.contains("q&a") }
    }

    /// Every tag any line carries, Reel first, then alphabetical.
    private var allLineTags: [String] {
        Self.orderTags(Array(Set(lineTags.values.flatMap { $0 })))
    }

    /// Scene tags worth reading beside a transcript line: the analyzer's
    /// content tags, not people (the speaker column has them), layout or
    /// framing bookkeeping.
    nonisolated static func lineTags(_ tags: [String]) -> [String] {
        orderTags(tags.filter { tag in
            !tag.hasPrefix("person:") && !tag.hasPrefix("vip:") && !tag.hasPrefix("podcast")
                && !tag.hasPrefix("portrait-fit:") && !tag.hasPrefix("center-stage:")
                && tag != "auto-hidden"
        })
    }

    nonisolated static func orderTags(_ tags: [String]) -> [String] {
        let unique = Array(Set(tags))
        return unique.filter { $0 == "reel-highlight" } + unique.filter { $0 != "reel-highlight" }.sorted()
    }

    /// The scenes whose range holds the line's midpoint.
    nonisolated static func scenes(covering row: TranscriptRow, in scenes: [SceneRecord]) -> [SceneRecord] {
        let mid = (row.startTime + row.endTime) / 2
        return scenes.filter { $0.startTime <= mid && mid < $0.endTime }
    }

    /// The lines that currently read as the same speaker as `row` (the
    /// same person, feed, voice cluster or Unknown), for "all lines by …".
    private func sameSpeakerRows(as row: TranscriptRow) -> [TranscriptRow] {
        guard let label = speakerLabel(row) else { return [row] }
        return rows.filter { $0.isTranslation == row.isTranslation && speakerLabel($0) == label }
    }

    /// People the user can attribute a line to: this video's roster first,
    /// then everyone else in the library.
    private var otherPeople: [PersonRecord] {
        let rosterKeys = Set(roster.map(\.key))
        return store.people.filter { !rosterKeys.contains($0.key) && !$0.hidden }
    }

    /// One check-pill per language on show (the spoken one first); with
    /// `allowAdd`, a dashed pill per project caption language still missing.
    /// The pills when they fit the bar, else the same choices in a menu.
    private func languageControls(allowAdd: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            languagePills(allowAdd: allowAdd)
            languageMenu(allowAdd: allowAdd)
        }
    }

    @ViewBuilder
    private func languageMenu(allowAdd: Bool) -> some View {
        let all = languages
        let missing = allowAdd && !rows.isEmpty && translationJob?.status != .running ? missingLanguages : []
        if all.count > 1 || !missing.isEmpty {
            Menu(languageMenuTitle) {
                if all.count > 1 {
                    ForEach(all, id: \.self) { language in
                        Toggle(DubLanguageChoices.name(language.code) + (language.isTranslation ? "" : " (spoken)")
                               + " — " + TranscriptReview.phrase(reviewStates[language] ?? .notReviewed), isOn: Binding(
                            get: { !hiddenLanguages.contains(language) },
                            set: { _ in hiddenLanguages = TranscriptTranslationRows.toggling(language, hidden: hiddenLanguages, all: all) }))
                    }
                }
                if !missing.isEmpty {
                    Divider()
                    ForEach(missing, id: \.self) { language in
                        Button("Add \(DubLanguageChoices.name(language)) Translation") {
                            store.addTranscriptTranslations(videoID: video.id, transcriptionKey: selectedTranscriptionKey, languages: [language])
                        }
                        .disabled(selectedTranscriptionKey.isEmpty)
                    }
                }
            }
            .lineLimit(1).fixedSize()
            .help("Show or hide a language of this transcript")
        }
    }

    /// The menu fallback still says which languages are on show.
    private var languageMenuTitle: String {
        let all = languages
        let shown = all.filter { !hiddenLanguages.contains($0) }
        guard all.count > 1 else { return "Languages" }
        return "Languages: " + shown.map { TranscriptTranslationRows.shortLabel($0, among: all) }.joined(separator: " + ")
    }

    @ViewBuilder
    private func languagePills(allowAdd: Bool) -> some View {
        let all = languages
        let missing = allowAdd && !rows.isEmpty ? missingLanguages : []
        if all.count > 1 || !missing.isEmpty {
            HStack(spacing: 6) {
                if all.count > 1 {
                    ForEach(all, id: \.self) { language in
                        let shown = !hiddenLanguages.contains(language)
                        let name = DubLanguageChoices.name(language.code)
                        Button {
                            hiddenLanguages = TranscriptTranslationRows.toggling(language, hidden: hiddenLanguages, all: all)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "checkmark").font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.accentColor).opacity(shown ? 1 : 0)
                                    .accessibilityHidden(true)
                                Text(TranscriptTranslationRows.shortLabel(language, among: all))
                                    .foregroundStyle(shown ? .primary : .secondary)
                                if !language.isTranslation { Text("spoken").foregroundStyle(.secondary) }
                                reviewBadge(language)
                            }
                            .font(.callout).lineLimit(1).fixedSize()
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .background(.quaternary.opacity(shown ? 1 : 0.4), in: Capsule())
                            .overlay(Capsule().strokeBorder(shown ? Color.accentColor.opacity(0.8) : Color.secondary.opacity(0.35)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(shown ? "Hide the \(name) \(language.isTranslation ? "translation" : "text")"
                              : "Show the \(name) \(language.isTranslation ? "translation" : "text")")
                        .accessibilityLabel(name + (language.isTranslation ? "" : ", spoken")
                                            + ", " + TranscriptReview.phrase(reviewStates[language] ?? .notReviewed))
                        .accessibilityAddTraits(shown ? .isSelected : [])
                    }
                }
                if translationJob?.status == .running {
                    ProgressView().controlSize(.small)
                        .help(translationJob?.statusLine ?? "Translating…")
                } else {
                    ForEach(missing, id: \.self) { language in
                        let name = DubLanguageChoices.name(language)
                        Button {
                            store.addTranscriptTranslations(videoID: video.id, transcriptionKey: selectedTranscriptionKey, languages: [language])
                        } label: {
                            Label(name, systemImage: "plus")
                                .font(.callout).lineLimit(1).fixedSize()
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10).padding(.vertical, 3)
                                .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(selectedTranscriptionKey.isEmpty)
                        .help("Translate this transcript into \(name), a caption language of the project. Runs in the background; correct the result with Edit Text.")
                        .accessibilityLabel("Add \(name) translation")
                    }
                }
            }
            .fixedSize()
        }
    }

    private var selectedSet: TranscriptionSet? {
        transcriptionSets.first { $0.id == selectedTranscriptionKey } ?? transcriptionSets.first(where: \.isActive)
    }

    private func versionTitle(_ set: TranscriptionSet) -> String {
        set.name ?? TranscriptSetSwitch.date(set.createdAt)
    }

    private func versionState(_ set: TranscriptionSet) -> String {
        set.isPinned ? "Pinned" : set.isActive ? "In use" : "Read only"
    }

    private func versionDetail(_ set: TranscriptionSet) -> String {
        var parts: [String] = []
        if set.name != nil { parts.append(TranscriptSetSwitch.date(set.createdAt)) }
        parts.append("\(set.segmentCount) lines")
        if let language = set.language, !language.isEmpty {
            parts.append(DubLanguageChoices.name(language) + (set.hasTranslations ? " + translation" : ""))
        }
        if set.editedCount > 0 { parts.append("\(set.editedCount) edited") }
        if set.model != nil { parts.append(TranscriptSetSwitch.modelName(set)) }
        return parts.joined(separator: " · ")
    }

    /// The transcript versions of this video and what can be done with the
    /// one on show, beside the title.
    @ViewBuilder
    private var versionMenu: some View {
        if !transcriptionSets.isEmpty || missingTranscriptionPin {
            Menu {
                Section("Transcript Versions") {
                    Picker("Version", selection: $selectedTranscriptionKey) {
                        ForEach(transcriptionSets) { set in
                            ProviderMenuLabel(title: "\(versionTitle(set)) — \(versionState(set)) · \(versionDetail(set))",
                                              brand: TranscriptSetSwitch.brand(set)).tag(set.id)
                        }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                Divider()
                Button("Always Use This Version") { changePin(selectedTranscriptionKey) }
                    .disabled(selectedTranscriptionKey.isEmpty || pinnedTranscriptionKey == selectedTranscriptionKey)
                Button("Choose Automatically") { changePin(nil) }
                    .disabled(pinnedTranscriptionKey == nil)
                Button("Rename…") {
                    renameText = selectedSet?.name ?? ""
                    renamingSet = selectedSet
                }
                .disabled(selectedSet == nil)
                Button("New Transcript…") { showNewTranscript = true }
                    .disabled(!currentVideo.isPresent || store.transcribingVideoIDs.contains(video.id))
                Divider()
                Button("Delete This Version…", role: .destructive) { confirmDeleteSet = true }
                    .disabled(selectedTranscriptionKey.isEmpty || store.transcribingVideoIDs.contains(video.id))
                Button("Delete All \(transcriptionSets.count) Versions…", role: .destructive) { confirmDeleteAllSets = true }
                    .disabled(store.transcribingVideoIDs.contains(video.id))
            } label: {
                if let set = selectedSet {
                    ProviderMenuLabel(title: "Version  \(versionTitle(set))  ·  \(versionState(set))",
                                      brand: TranscriptSetSwitch.brand(set))
                        .lineLimit(1).truncationMode(.middle)
                } else {
                    Text("Version").lineLimit(1)
                }
            }
            // A long version name is cut short rather than pushing Done out.
            .frame(maxWidth: 340)
            .fixedSize(horizontal: true, vertical: false)
            .focused($setsPickerFocused)
            .disabled(hasChanges || isSaving || editMode)
            .help(hasChanges || editMode ? "Apply or discard your changes to switch versions"
                  : missingTranscriptionPin ? "The pinned version is not on this Mac yet"
                  : "Switch transcript version, choose which one the app uses, rename or delete")
        }
    }

    /// Transcribe again with a chosen model, beside the version menu.
    private var newTranscriptControl: some View {
        NewTranscriptControl(video: currentVideo, editedCount: editedCount, blocked: hasChanges || isSaving || editMode,
                             isPresented: $showNewTranscript)
    }

    /// A transcription of this video ended: the new version is the one in
    /// use, so it is the one shown. Unsaved work on the old one stays put.
    private func transcriptionEnded() {
        guard !hasChanges, !editMode else { return }
        selectedTranscriptionKey = ""
        Task { await load() }
    }

    /// Deletes the set shown (or, with nil, every transcript of the video).
    /// With nothing left there is nothing to edit, so the sheet closes.
    private func deleteSets(_ key: String?) {
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await store.deleteTranscriptSets(video: video, key: key)
                let remaining = (try? await store.database?.transcriptionSets(videoID: video.id)) ?? []
                if remaining.isEmpty { dismiss(); return }
                selectedTranscriptionKey = ""
                await load()
            } catch { store.presentError("Could not delete the transcript", error) }
        }
    }

    private func changePin(_ key: String?) {
        guard let database = store.database else { return }
        Task {
            do {
                try await database.setActiveTranscriptionKey(videoID: video.id, key: key)
                // Express shows the rows, picks and Highlights of the active set.
                await store.transcriptSetChanged(videoID: video.id)
                selectedTranscriptionKey = ""
                await load()
            } catch { store.presentError("Could not change the active transcript", error) }
        }
    }

    var body: some View {
        Group {
        if video.isPresent && (selectedTranscriptionKey.isEmpty || selectedTranscriptionKey == activeTranscriptionKey) {
            findSupport(editableBody)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(video.filename).font(.headline).lineLimit(1)
                    Spacer()
                    Button("Done") { dismiss() }.lineLimit(1).fixedSize()
                }
                HStack(spacing: 12) {
                    versionMenu
                    newTranscriptControl
                }
                Label(video.isPresent ? "Saved transcription · Read-only" : "Not on this Mac · Read-only transcript", systemImage: "text.quote")
                    .foregroundStyle(.secondary)
                if !video.isPresent { MissingFootageDownloadButton(video: video) }
                List(rows) { row in
                    HStack(alignment: .top) {
                        Text(row.startTime.timecode).monospacedDigit()
                        Text(row.text).textSelection(.enabled)
                    }
                }
            }
            .padding().frame(minWidth: 600, minHeight: 400)
        }
        }
        .task(id: selectedTranscriptionKey) { await load() }
        // Edits, AI rewrites, marks and Team Sync pulls all bump the version.
        .task(id: "\(selectedTranscriptionKey)|\(store.transcriptReviewsVersion)") { await loadReviewStates() }
        .speakerColors(for: Set(speakerLabels.values))
        // The version menu's dialogs: here, because the read-only body shows the menu too.
        .onChange(of: store.transcribingVideoIDs.contains(video.id)) { _, transcribing in
            if !transcribing { transcriptionEnded() }
        }
        .confirmationDialog("Delete this transcript?", isPresented: $confirmDeleteSet) {
            Button("Delete Transcript", role: .destructive) { deleteSets(selectedTranscriptionKey) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes the selected transcript set with its edits, translations, speaker map and topics"
                 + (transcriptionSets.count > 1 ? "; the newest remaining set becomes active." : ". This video will have no transcript.")
                 + " Picks and clips already made from it stay. This cannot be undone.")
        }
        .confirmationDialog("Delete all transcripts of this video?", isPresented: $confirmDeleteAllSets) {
            Button("Delete All \(transcriptionSets.count) Transcripts", role: .destructive) { deleteSets(nil) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes every transcript set of this video with its edits, translations, speaker maps and topics, "
                 + "and closes this sheet. Picks and clips already made from them stay. This cannot be undone.")
        }
        .alert("Rename Transcript Version", isPresented: Binding(get: { renamingSet != nil }, set: { if !$0 { renamingSet = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                guard let set = renamingSet else { return }
                let name = renameText
                Task {
                    await store.renameTranscriptSet(videoID: video.id, key: set.id, name: name)
                    transcriptionSets = (try? await store.database?.transcriptionSets(videoID: video.id)) ?? transcriptionSets
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave the name empty to show the date it was made.")
        }
    }

    private var editableBody: some View {
        VStack(spacing: 0) {
            titleBar
                .padding(.horizontal).padding(.top, 14).padding(.bottom, 10)
            // The toolbar stays while text is edited; what waits for Apply
            // sits in the footer at the bottom.
            toolbar
                .padding(.horizontal).padding(.vertical, 8)
            if showsLines, !rows.isEmpty, !isLoading {
                VStack(alignment: .leading, spacing: 6) { findRow }
                    .padding(.horizontal).padding(.bottom, 8)
            }
            notices
            // No rule under the controls: a little air instead.
            Color.clear.frame(height: 6)

            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if showsQA, !qaSections.isEmpty {
                TranscriptQAView(video: video, sections: qaSections, rows: rows, labels: qaLabels,
                                 preferredTranslationLanguage: store.activeProfile.captionLanguages.first) { scene, start, end in
                    store.setSceneEditRange(scene, start: start, end: end)
                }
            } else if showsTopics, !topics.isEmpty {
                topicsView
            } else if rows.isEmpty {
                ContentUnavailableView(
                    "No Transcript",
                    systemImage: "text.quote",
                    description: Text("Transcribe this video from the Raw Videos screen."))
                    // Fill the sheet's remaining height so the header stays
                    // pinned to the top instead of centering with it.
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    linesList
                    if playerHidden {
                        Divider()
                        Button("Show Player", systemImage: "sidebar.right") {
                            playerHidden = false
                            // The frame under the panel belongs to the line selected now.
                            if let row = selectedRow { select(row) }
                        }
                            .labelStyle(.iconOnly).buttonStyle(.borderlessHover)
                            .padding(8).frame(maxHeight: .infinity, alignment: .top)
                            .help("Show the player and who says the selected line")
                    } else {
                        Divider()
                        videoPanel
                            .frame(width: 400)
                    }
                }
            }
            if editMode || hasChanges {
                Divider()
                editBar
                    .padding(.horizontal).padding(.vertical, 8)
                    .background(Color.orange.opacity(0.12))
            }
        }
        .frame(minWidth: 900, idealWidth: 1320, maxWidth: .infinity,
               minHeight: 480, idealHeight: 680, maxHeight: .infinity)
        .presentationSizing(.fitted)
        .modalCloseButton {
            if hasChanges { confirmDiscard = true } else { dismiss() }
        }
        .onChange(of: mappingJob?.status) { _, status in
            if status == .done { Task { await refreshSpeakerMapping() } }
        }
        .onChange(of: translationJob?.status) { _, status in
            if status == .done { Task { await load() } }
        }
        // Q&A has its own player and Topics has none: nothing keeps
        // playing behind either.
        .onChange(of: showsLines) { _, lines in
            if !lines { stopPlayback(releasePlayer: true) }
        }
        .onChange(of: currentVideoScenes) { _, scenes in
            refreshSceneMapping(scenes)
        }
        .onChange(of: store.analysisRunsVersion) { _, _ in
            Task { await load() }
        }
        .appJobSetupPresentation()
        .onDisappear { stopPlayback(releasePlayer: true) }
        .sheet(isPresented: $showTools, onDismiss: { Task { await loadAnalysis() } }) { CleanupCutsSheet(video: video) }
        .onChange(of: analysisJob?.status) { _, status in
            if status != .running { Task { await loadAnalysis() } }
        }
        .confirmationDialog("Undo re-cut?", isPresented: $confirmUndoRecut) {
            Button("Undo Re-cut", role: .destructive) { undoRecut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Undoing the re-cut throws away \(undoRecutEditCount) edited lines. Undo anyway?")
        }
        .confirmationDialog("Revert all transcript edits?", isPresented: $confirmRevertAll) {
            Button("Revert All Edits", role: .destructive) { revertAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Put the transcriber's text back on \(editedCount) lines? Their word timings and any translations and topics derived from the edits are refreshed too.")
        }
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscardEdits) {
            Button("Discard", role: .destructive) { discardEdits() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(changeSummary + " not applied yet. Discarding them can't be undone.")
        }
        .confirmationDialog("Discard unsaved transcript changes?", isPresented: $confirmDiscard) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Apply and Close") { save(thenDismiss: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(changeSummary + " not applied yet.")
        }
    }

    private var qaLabels: [Int64: String] {
        rows.reduce(into: [:]) { result, row in result[row.id] = speakerLabel(row) }
    }

    private var qaSections: [TranscriptQASections.Section] {
        TranscriptQASections.sections(scenes: videoScenes, rows: rows, labels: qaLabels)
    }

    // MARK: Review

    private func loadReviewStates() async {
        let key = editedSetKey
        let states = await store.transcriptReviewStates(videoID: video.id, transcriptionKey: key)
        guard !Task.isCancelled, key == editedSetKey else { return }
        reviewStates = states
    }

    /// The review mark after a language pill's name, apart from the
    /// visibility checkmark.
    @ViewBuilder
    private func reviewBadge(_ language: TranscriptTranslationRows.Language) -> some View {
        switch reviewStates[language] ?? .notReviewed {
        case .reviewed:
            Image(systemName: "checkmark.seal.fill").font(.caption2).foregroundStyle(.green)
                .help("Reviewed")
                .accessibilityHidden(true)
        case .changedSinceReview:
            Image(systemName: "exclamationmark").font(.caption2.weight(.bold)).foregroundStyle(.orange)
                .help("Changed since it was reviewed")
                .accessibilityHidden(true)
        case .notReviewed, .missing:
            Image(systemName: "circle.fill").font(.system(size: 5)).foregroundStyle(.secondary)
                .help("Not reviewed")
                .accessibilityHidden(true)
        }
    }

    /// Mark Reviewed or Unmark per language of the set on show. Outside
    /// the edit bar, so it shows on a clean transcript; waits for Apply.
    @ViewBuilder
    private var reviewMenu: some View {
        let all = languages
        if !rows.isEmpty, !all.isEmpty {
            let shown = all.reduce(into: [TranscriptTranslationRows.Language: TranscriptReview.State]()) {
                $0[$1] = reviewStates[$1] ?? .notReviewed
            }
            let allReviewed = shown.values.allSatisfy { $0 == .reviewed }
            Menu {
                ForEach(all, id: \.self) { language in
                    let name = DubLanguageChoices.name(language.code) + (language.isTranslation ? "" : " (spoken)")
                    let state = shown[language] ?? .notReviewed
                    if state == .reviewed {
                        Button("Unmark \(name)") { setReviewed(false, language) }
                    } else {
                        Button("Mark \(name) Reviewed" + (state == .changedSinceReview ? " Again" : "")) { setReviewed(true, language) }
                    }
                }
            } label: {
                Label(TranscriptReview.menuTitle(shown), systemImage: allReviewed ? "checkmark.seal.fill" : "checkmark.seal")
            }
            .lineLimit(1).fixedSize()
            .disabled(hasChanges || isSaving || isLoading)
            .help(hasChanges ? "Apply your edits first"
                  : "Review: mark each language reviewed once you have read it. Captions and dubs use the AI's wording as is otherwise. An AI rewrite clears the mark; your own edits keep it. Shared with your team.")
        }
    }

    private func setReviewed(_ reviewed: Bool, _ language: TranscriptTranslationRows.Language) {
        let key = editedSetKey
        Task {
            await store.setTranscriptReviewed(reviewed, videoID: video.id, transcriptionKey: key, language: language)
        }
    }

    /// What this is, which version, and the way out.
    private var titleBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                SectionLabel("Transcript")
                Text(video.filename)
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                    .help(video.filename)
            }
            .layoutPriority(-1)
            AIInfoButton(video: video)
            versionMenu
            reviewMenu
            // The Version menu has New Transcript…; with no version yet there
            // is no menu, so the button shows. Otherwise only progress shows
            // and this anchors the chooser.
            NewTranscriptControl(video: currentVideo, editedCount: editedCount, blocked: hasChanges || isSaving || editMode,
                                 isPresented: $showNewTranscript,
                                 showsButton: transcriptionSets.isEmpty && !missingTranscriptionPin)
            Text(editMode || hasChanges ? "Apply or discard your changes to switch versions."
                 : titleSummary)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail)
                .help(editMode || hasChanges ? "" : titleSummary)
                .layoutPriority(-2)
            Spacer(minLength: 8)
            // A plain button without Return: Return belongs to the work in
            // the sheet, and closing with changes asks what to do with them.
            Button("Done") {
                if hasChanges { confirmDiscard = true } else { dismiss() }
            }
            .lineLimit(1).fixedSize()
            .disabled(isSaving)
            .help(hasChanges ? "Close, after choosing to apply or discard your changes" : "Close the transcript")
        }
    }

    private var titleSummary: String {
        guard !rows.isEmpty else { return "" }
        let lines = rows.count { !$0.isTranslation }
        let shown = visibleRows.count
        let filtered = showsLines && (!tagFilter.isEmpty || speakerFilter != nil)
        var parts = [filtered ? "\(shown) of \(lines) lines" : "\(lines) lines"]
        if showsLines, let speakerFilter { parts.append("\(speakerFilter) only") }
        let all = languages
        parts.append(all.map { TranscriptTranslationRows.shortLabel($0, among: all) + ($0.isTranslation ? "" : " spoken") }
            .joined(separator: " · "))
        if editedCount > 0 { parts.append("\(editedCount) edited") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// One row: what is on show at the left, what can be done at the right.
    /// When the sheet is too narrow for every title, the actions keep their
    /// icons and say what they are in their tooltips.
    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            toolbar(level: 0)
            toolbar(level: 1)
            toolbar(level: 2)
        }
    }

    /// Level 0 names every action; level 1 drops the titles of Cleanup Cuts
    /// and Tools; level 2 leaves only icons, Fix Speakers and Edit Text last.
    private func toolbar(level: Int) -> some View {
        let compact = level >= 2
        return HStack(spacing: 10) {
            Picker("View", selection: viewChoice) {
                Text("Lines").tag(0)
                if !qaSections.isEmpty { Text("Q&A \(qaSections.count)").tag(1) }
                if !topics.isEmpty { Text("Topics \(topics.count)").tag(2) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            // The edit footer belongs to Lines: apply or discard first.
            .disabled(editMode || hasChanges)
            if showsLines {
                Divider().frame(height: 18)
                showMenu
                languageControls(allowAdd: !editMode && !hasChanges)
                groupToggle(compact: compact)
            }
            Spacer(minLength: 8)
            speakerActions(compact: compact)
            Button {
                showTools = true
            } label: {
                HStack(spacing: 5) {
                    Label("Cleanup Cuts", systemImage: "scissors").modifier(CompactLabel(compact: level >= 1))
                    if pendingCuts > 0 {
                        Text(pendingCuts.formatted()).fontWeight(.semibold).foregroundStyle(.orange).monospacedDigit()
                    }
                }
                .lineLimit(1)
            }
            .fixedSize()
            .disabled(rows.isEmpty || editMode || hasChanges)
            .accessibilityLabel("Cleanup Cuts")
            .help(pendingCuts > 0
                  ? "Cleanup Cuts: \(pendingCuts) pause, filler and repeat cut\(pendingCuts == 1 ? "" : "s") waiting for a decision"
                  : "Cleanup Cuts: decide which pauses, filler words, repeats and false starts are cut from this video")
            Menu {
                Menu("Export Captions (SRT)") {
                    ForEach(languages, id: \.self) { language in
                        Button(DubLanguageChoices.name(language.code) + (language.isTranslation ? "" : " (spoken)") + "…") {
                            exportSRT(language)
                        }
                    }
                }
                // Exports what is saved: apply changes first.
                .disabled(rows.isEmpty || hasChanges)
                Button(analysisJob?.status == .running ? "Finding Topics & Cuts…" : "Find Topics & Cuts Again") {
                    store.startTranscriptAnalysis(video: video)
                }
                .disabled(rows.isEmpty || analysisJob?.status == .running || hasChanges || editMode || isSaving)
                Divider()
                Button(proofreadJob?.status == .running ? "Proofreading…"
                       : proofreadJob != nil || doubts.contains(where: { $0.suggestion != nil }) ? "Proofread Again" : "Proofread") {
                    proofread()
                }
                .disabled(rows.isEmpty || proofreadJob?.status == .running || hasChanges || editMode || isSaving || isMappingSpeakers)
                Button("Corrections…") { showCorrections = true }
                Divider()
                Button("Revert All Edits… (\(editedCount))") { confirmRevertAll = true }
                    .disabled(editedCount == 0 || hasChanges || editMode || isSaving)
            } label: {
                Label("Tools", systemImage: "ellipsis.circle").modifier(CompactLabel(compact: level >= 1, full: .titleOnly))
            }
            .fixedSize()
            .help("Tools: export this transcript's captions, look for topics and cleanup cuts again, have AI proofread it for misheard words, manage the words this profile always fixes, or put every edited line back")
            if showsLines {
                Button("Edit Text", systemImage: "pencil") { editMode = true }
                    .modifier(CompactLabel(compact: compact))
                    .lineLimit(1).fixedSize()
                    .disabled(editMode || isSaving || rows.isEmpty || isMappingSpeakers)
                    .help(isMappingSpeakers ? "Wait for Fix Speakers to finish; it replaces the lines"
                          : "Edit Text (Command-E): correct lines and their translations; nothing is saved until you apply")
            }
        }
        .lineLimit(1)
    }

    /// The toolbar's place while text is being edited or a change waits:
    /// what changed, and the only way out (apply or discard).
    private var editBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "pencil").foregroundStyle(Color.orange).accessibilityHidden(true)
            Text(editMode ? "Editing text" : "Changes not applied").fontWeight(.semibold).fixedSize()
            Text(hasChanges ? changeSummary : "Type in a line or a translation.")
                .foregroundStyle(.secondary).truncationMode(.tail)
                .help(hasChanges ? changeSummary : "")
                .layoutPriority(-1)
            if showsLines {
                Toggle("Show what changed", isOn: $compareMode)
                    .toggleStyle(.checkbox).fixedSize()
                    .disabled(!canCompare)
                    .help("Show each changed line's earlier text under it")
            }
            Spacer(minLength: 8)
            Button(hasChanges ? "Discard…" : "Stop Editing") {
                if hasChanges { confirmDiscardEdits = true } else { discardEdits() }
            }
            .lineLimit(1).fixedSize()
            .disabled(isSaving)
            .help(hasChanges ? "Throw away every change not applied yet (asks first)" : "Stop editing text")
            // ⌘S, not Return: Return belongs to Find, Replace and the word fix.
            Button(applyTitle) { save(thenDismiss: false) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s", modifiers: .command)
                .lineLimit(1).fixedSize()
                .disabled(!hasChanges || isSaving)
                .help("Save every changed line, translation and speaker at once (⌘S)")
        }
        .lineLimit(1)
    }

    private func discardEdits() {
        drafts = [:]
        speakerDrafts = [:]
        dropPendingWordWork()
        editMode = false
    }

    private var applyTitle: String {
        let count = changedIDs.count + changedSpeakerIDs.count + markedRightCount + emphasisDrafts.count
        return count == 0 ? "Apply" : "Apply \(count) Change\(count == 1 ? "" : "s")"
    }

    /// Coverage and speaker-map messages, under the toolbar only while there is one.
    @ViewBuilder
    private var notices: some View {
        VStack(alignment: .leading, spacing: 6) {
            coverageControls
            statusStrip
            voicesStrip
            proofreadStrip
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .lineLimit(1)
    }

    @ViewBuilder
    private var coverageControls: some View {
        if currentVideo.type == nil {
            HStack(spacing: 8) {
                Text("Podcast exchanges run only for videos typed Podcast or Interview.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                VideoTypePicker(video: currentVideo)
                    .disabled(store.isAnalyzing)
            }
        } else if qaSections.isEmpty && currentVideo.type?.usesPodcastPass == true {
            HStack(spacing: 8) {
                Text(AnalysisCoverage.message(for: coverage, type: currentVideo.type))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(AnalysisCoverage.message(for: coverage, type: currentVideo.type))
                Button("Run exchanges") { store.rerun(.exchanges, video: currentVideo) }
                    .disabled(hasChanges || editMode || isSaving)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .lineLimit(1)
                    .fixedSize()
                    .disabled(store.isAnalyzing || isLoading || isSaving || hasChanges || !currentVideo.isPresent)
                    .help(hasChanges ? "Apply transcript edits before running exchanges" : "Run podcast exchanges to add the Q&A view")
            }
        }
    }

    private var showLabel: String {
        tagFilter.isEmpty ? "All lines"
            : tagFilter == Self.changedByMapFilter ? "Changed by Fix Speakers"
            : tagFilter == Self.editedFilter ? "Edited (\(editedCount))"
            : tagFilter == Self.doubtfulFilter ? "Doubtful words"
            : TagChip.label(tagFilter)
    }

    private var showMenu: some View {
        Menu("Show  \(showLabel)") {
            Button("All lines") { tagFilter = "" }
            Button("Edited (\(editedCount))") { tagFilter = Self.editedFilter }
                .disabled(editedCount == 0)
            Button("Doubtful words (\(allOpenDoubts.count))") { tagFilter = Self.doubtfulFilter }
                .disabled(allOpenDoubts.isEmpty)
            Divider()
            ForEach(allLineTags, id: \.self) { tag in
                let count = rows.count { lineTags[$0.id]?.contains(tag) == true }
                Button("\(TagChip.label(tag)) (\(count))") { tagFilter = tag }
            }
            if !changedByMap.isEmpty {
                Divider()
                Button("Changed by Fix Speakers (\(changedByMap.count))") { tagFilter = Self.changedByMapFilter }
            }
        }
        .lineLimit(1).fixedSize()
        .help("Show every line, only edited lines, lines with a doubtful word, lines carrying a tag, or lines the last speaker map changed")
    }

    @ViewBuilder
    private func groupToggle(compact: Bool) -> some View {
        if rows.contains(where: { speakerLabels[$0.id] != nil }) {
            Toggle(compact ? "Group" : "Group by speaker", isOn: $groupBySpeaker)
                .toggleStyle(.checkbox)
                .lineLimit(1).fixedSize()
                .accessibilityLabel("Group by speaker")
                .help("Group by speaker: read each speaker's uninterrupted run as one block with one play button; turn it off to play, time or re-attribute single lines")
        }
    }

    /// One control for the whole speaker repair: the button maps who is
    /// talking again (which also splits rows where the speaker changes);
    /// the arrow holds the single steps and their undos. A transcript
    /// nobody has been mapped on yet has the button too: it is how its
    /// speakers are found the first time.
    @ViewBuilder
    private func speakerActions(compact: Bool) -> some View {
        if !rows.isEmpty, video.isPresent {
            let busy = hasChanges || editMode || isSaving || isMappingSpeakers
            Menu {
                Button("Split Lines by Speaker Only") { recut() }
                    .disabled(turns.isEmpty)
                if store.previousSpeakerMaps[video.id] != nil || hasRecut { Divider() }
                if store.previousSpeakerMaps[video.id] != nil {
                    Button("Put the Previous Speakers Back") { undoMap() }
                }
                if hasRecut {
                    Button("Put the Transcriber's Lines Back") { requestUndoRecut() }
                }
            } label: {
                Label(isMappingSpeakers ? "Fixing Speakers…" : "Fix Speakers", systemImage: "person.wave.2")
                    .modifier(CompactLabel(compact: compact))
                    .lineLimit(1)
            } primaryAction: {
                fixSpeakers()
            }
            .fixedSize()
            .disabled(busy)
            // Speakers set by hand that the map has not learned yet (a menu
            // label draws only its title, so the count sits on the button).
            .overlay(alignment: .topTrailing) {
                if unlearnedCorrections > 0, !turns.isEmpty, !isMappingSpeakers {
                    Text(unlearnedCorrections.formatted())
                        .font(.caption2.weight(.bold)).monospacedDigit()
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.orange, in: Capsule())
                        .offset(x: 6, y: -7)
                        .allowsHitTesting(false)
                        .accessibilityLabel("\(unlearnedCorrections) speakers set by hand not learned yet")
                }
            }
            .help(hasChanges || editMode ? "Apply or discard your text changes first"
                  : isMappingSpeakers ? "Working out who is talking…"
                  : turns.isEmpty ? "Fix Speakers: work out who is talking from the picture and the voices, name each line's speaker, and split every line where the speaker changes. Nothing changes when only one voice or no speech is found."
                  : "Fix Speakers: work out who is talking again from the picture and the voices, then split every line where the speaker changes so each line has one speaker. Lines you attributed by hand are kept and teach it their voices; lines whose text you edited are never split. The arrow has the split-only step and the ways back: the previous speakers (voices it learned stay learned) and the transcriber's own lines.")
        }
    }

    @ViewBuilder
    private var statusStrip: some View {
        if isMappingSpeakers {
            let message = mappingJob?.status == .running ? (mappingStatus ?? "Fixing speakers…") : "Stopping…"
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text(message).foregroundStyle(.secondary)
                    .truncationMode(.tail).help(message)
                    .fixedSize(horizontal: false, vertical: true)
                if let mappingJob, mappingJob.status == .running {
                    Button("Stop") { store.jobs.cancel(mappingJob.id) }
                        .fixedSize().help("Stop fixing speakers")
                }
            }
            .font(.caption).lineLimit(1)
        } else if unlearnedCorrections > 0, !turns.isEmpty, !hidesLearnNotice {
            let pending = unlearnedCorrections
            let message = pending == 1 ? "1 speaker you set by hand isn't used on the other lines yet."
                : "\(pending) speakers you set by hand aren't used on the other lines yet."
            HStack(spacing: 8) {
                Label(message, systemImage: "waveform.badge.exclamationmark")
                    .foregroundStyle(Color.orange).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(message + " Fix Speakers takes the speakers you set as right, works out every other line again, splits lines where the speaker changes, and remembers the voices for other files.")
                Button("Fix Speakers") { fixSpeakers() }
                    .disabled(hasChanges || editMode || isSaving || isMappingSpeakers)
                    .controlSize(.small).fixedSize()
                    .help("Work out who is talking again, keeping the speakers you set by hand")
                Spacer(minLength: 0)
                Button("Hide", systemImage: "xmark") { hidesLearnNotice = true }
                    .labelStyle(.iconOnly).buttonStyle(.borderlessHover).foregroundStyle(.secondary)
                    .help("Hide this note. The count stays on the Fix Speakers button.")
            }
            .font(.caption).lineLimit(1)
        } else if let recutNote {
            Text(recutNote).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail).help(recutNote)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var voicesStrip: some View {
        if !unseenVoices.isEmpty, !isMappingSpeakers, let key = editedSetKey {
            UnseenVoicesStrip(voices: unseenVoices, people: store.people.filter { !$0.hidden && !$0.name.isEmpty } + store.people.filter { !$0.hidden && $0.name.isEmpty },
                              playing: playing?.voice,
                              onPlay: { voice in Task { await playVoice(voice) } },
                              onPick: { voice, person in nameVoice(voice, person, key: key) },
                              onNewPerson: { voice, name in
                                  Task {
                                      guard let person = await store.createPerson(named: name) else { return }
                                      nameVoice(voice, person, key: key)
                                  }
                              })
                .disabled(hasChanges || editMode || isSaving)
                .help(hasChanges || editMode ? "Apply or discard your edits first" : "")
        }
    }

    private func nameVoice(_ voice: UnseenVoices.Voice, _ person: PersonRecord?, key: String) {
        Task {
            guard await store.nameVoice(video: video, transcriptionKey: key, cluster: voice.cluster, person: person) else { return }
            recutNote = person.map { "\(voice.label) is \($0.displayName). The voice is being learned for other videos." }
                ?? "\(voice.label) has no name again."
            await load()
        }
    }

    private func playVoice(_ voice: UnseenVoices.Voice) async {
        if playing?.voice == voice.cluster {
            stopPlayback(releasePlayer: false)
            return
        }
        guard !playbackUnavailable else { return }
        // The row under it keeps the panel and the list in step.
        let row = rows.first { !$0.isTranslation && $0.endTime > voice.sample.lowerBound && $0.startTime < voice.sample.upperBound }
        await play(start: voice.sample.lowerBound, end: voice.sample.upperBound, label: voice.label, rowID: row?.id ?? -1, voice: voice.cluster)
    }

    /// One line: play, then who / when / tags and the line's state, then
    /// the text column, which holds text only (the spoken line and its
    /// translations, each behind its language code).
    private func segmentRow(_ row: TranscriptRow, showTags: Bool, current: Bool, repeatedSpeaker: Bool,
                            grouped: Bool = false, blockEnd: Double? = nil, gutter: Bool = false,
                            hovered: Bool = false) -> some View {
        let playing = self.playing?.rowID == row.id
        // Grouped: only the block's first line carries playback, time
        // and speaker controls; empty columns keep the rest aligned.
        let continuation = grouped && repeatedSpeaker
        let end = grouped ? (blockEnd ?? row.endTime) : row.endTime
        let translations = (translationsByRow[row.id] ?? []).filter(shows)
        let changed = isChanged(row) || (translationsByRow[row.id] ?? []).contains(where: isChanged)
        return HStack(alignment: .top, spacing: 12) {
            if continuation {
                Spacer(minLength: 0).frame(width: 22)
            } else {
                Button {
                    Task { await togglePlayback(row, end: grouped ? end : nil) }
                } label: {
                    Image(systemName: playing ? "stop.fill" : "play.fill")
                        .font(.caption)
                        .frame(width: 22, height: 22)
                        // A filled chip, so it reads as a button and keeps the 22-point column.
                        .background(playing ? AnyShapeStyle(Color.accentColor.opacity(0.22)) : AnyShapeStyle(.quaternary),
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(playing ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                .disabled(playbackUnavailable)
                .help(playbackUnavailable ? "The video is not on this Mac — download it from the Drive menu to watch it"
                      : playing ? "Stop"
                      : grouped ? "Watch this speaker's run (\(row.startTime.timecode)–\(end.timecode)) in the panel on the right"
                      : "Watch this line in the panel on the right")
                .accessibilityLabel(playing ? "Stop"
                                    : grouped ? "Play \(speakerLabel(row) ?? "speaker") from \(row.startTime.timecode) to \(end.timecode)"
                                    : "Play line at \(row.startTime.timecode)")
            }

            VStack(alignment: .leading, spacing: 5) {
                if !continuation {
                    speakerMenu(row, quiet: repeatedSpeaker && !grouped)
                        .disabled(isSaving || isMappingSpeakers)
                }
                let tags = showTags ? lineTags[row.id] ?? [] : []
                if !continuation || !tags.isEmpty {
                    HStack(spacing: 8) {
                        if !continuation {
                            Text("\(row.startTime.timecode)–\(end.timecode)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if !tags.isEmpty { tagsLink(row, tags: tags) }
                    }
                    .lineLimit(1).fixedSize()
                }
                if changed {
                    Text("Changed, not applied")
                        .font(.caption).foregroundStyle(Color.orange).lineLimit(1)
                    Button("Undo line") {
                        drafts[row.id] = nil
                        wordFixes[row.id] = nil
                        confirmedWords[row.id] = nil
                        for translation in translationsByRow[row.id] ?? [] { drafts[translation.id] = nil }
                    }
                    .controlSize(.mini).lineLimit(1).fixedSize()
                    .disabled(isSaving)
                    .help("Drop what you typed in this line and its translations")
                } else if row.originalText != nil {
                    HStack(spacing: 5) {
                        Circle().fill(Color.orange).frame(width: 6, height: 6).accessibilityHidden(true)
                        Text("Edited").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Use transcriber's text") { revert(row) }
                        .controlSize(.mini).lineLimit(1).fixedSize()
                        .disabled(isSaving || hasChanges)
                        .help("Restore the transcriber's original text for this line")
                }
                if !editMode, let first = openDoubts(in: row).first {
                    let count = openDoubts(in: row).count
                    Button("\(count) to check") { fixingWord = first.id }
                        .controlSize(.mini).lineLimit(1).fixedSize()
                        .disabled(wordEditsBlocked)
                        .help(isMappingSpeakers ? "Wait for Fix Speakers to finish; it replaces the lines"
                              : "\(count) doubtful word\(count == 1 ? "" : "s") in this line: underlined in the text. Click to check \(count == 1 ? "it" : "the first").")
                }
                if let marked = confirmedWords[row.id]?.count, marked > 0 {
                    Text("\(marked) marked right, not applied")
                        .font(.caption).foregroundStyle(Color.orange).lineLimit(1)
                    if !changed {
                        Button("Undo marks") { confirmedWords[row.id] = nil }
                            .controlSize(.mini).lineLimit(1).fixedSize()
                            .disabled(wordEditsBlocked)
                            .help("Underline these words again")
                    }
                }
                ForEach(translations.filter { $0.originalText != nil && !isChanged($0) }) { translation in
                    Button(translations.count > 1 ? "Use machine \(languageCode(translation))" : "Use machine text") { revert(translation) }
                        .controlSize(.mini).lineLimit(1).fixedSize()
                        .disabled(isSaving || hasChanges)
                        .help("Replace your \(DubLanguageChoices.name(translation.language)) wording with the machine translation")
                }
            }
            .frame(width: 150, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                if shows(row) {
                    textLine(code: languageCode(row)) { originalText(row) }
                    emphasisControl(row, lineID: row.id, hovered: hovered).padding(.leading, 34)
                }
                if !editMode, let doubt = fixingDoubt, doubt.id.rowID == row.id {
                    let open = openDoubts
                    TranscriptWordFixStrip(
                        doubt: doubt,
                        occurrences: occurrences(of: TranscriptWordRules.parts(doubt.text).core),
                        position: "\((open.firstIndex { $0.id == doubt.id } ?? 0) + 1) of \(open.count)",
                        canPlay: !playbackUnavailable,
                        onPlay: { hear(doubt) },
                        onFix: { fix(doubt, with: $0) },
                        onFixAll: { fixAll(doubt, to: $0, always: $1) },
                        onMarkRight: { markRight(doubt) },
                        onStep: { stepDoubt(from: doubt.id, forward: $0) },
                        onClose: { fixingWord = nil })
                        .padding(.leading, 34)
                }
                ForEach(translations) { translation in
                    textLine(code: languageCode(translation)) { translationText(translation, of: row) }
                    emphasisControl(translation, lineID: row.id, hovered: hovered).padding(.leading, 34)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal)
        .padding(.leading, gutter ? 18 : 0)
        .padding(.top, continuation ? 1 : 10)
        .padding(.bottom, grouped ? 2 : 10)
        .background(current ? Color.accentColor.opacity(0.16) : changed ? Color.orange.opacity(0.07)
                    : selectedRowID == row.id ? Color.accentColor.opacity(0.08) : Color.clear)
        .overlay(alignment: .leading) {
            if current || changed {
                Rectangle().fill(current ? Color.accentColor : Color.orange).frame(width: 3)
                    .accessibilityHidden(true)
            }
        }
        // A click selects the line: the panel shows its frame and speaker.
        .contentShape(Rectangle())
        // Not simultaneous: a click on the line's Play, a tag or the word fix
        // is theirs, and must not also select the line and move the frame.
        .onTapGesture { select(row) }
    }

    private func isChanged(_ row: TranscriptRow) -> Bool { (drafts[row.id] ?? row.text) != row.text }

    private func languageCode(_ row: TranscriptRow) -> String {
        ProjectLanguageResolver.languageCode(row.language).uppercased()
    }

    /// The language code in its own narrow column, so every text starts at one edge.
    private func textLine(code: String, @ViewBuilder text: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(code)
                .font(.caption2.weight(.bold).monospaced())
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .leading)
                .accessibilityLabel(DubLanguageChoices.name(code.lowercased()))
            VStack(alignment: .leading, spacing: 4) { text() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func editField(_ row: TranscriptRow, prompt: String) -> some View {
        TextField(prompt, text: Binding(
            get: { drafts[row.id] ?? row.text },
            set: { drafts[row.id] = $0 }
        ), axis: .vertical)
        .textFieldStyle(.plain)
        .lineLimit(1...8)
        .disabled(isSaving || isMappingSpeakers)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
    }

    @ViewBuilder
    private func originalText(_ row: TranscriptRow) -> some View {
        if editMode {
            editField(row, prompt: "Line text").font(.body)
        } else if compareMode && isCompared(row) {
            Text(comparedText(row, original: false)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(spokenText(row))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if compareMode && isCompared(row) {
            Text(AttributedString("Was: ") + comparedText(row, original: true))
                .font(.callout).foregroundStyle(.secondary)
                .textSelection(.enabled)
                .accessibilityLabel("Transcriber's original: \(row.originalText ?? row.text)")
        }
    }

    /// A line's translation: editable with Edit Text like the line itself.
    @ViewBuilder
    private func translationText(_ row: TranscriptRow, of original: TranscriptRow) -> some View {
        if editMode {
            editField(row, prompt: "\(DubLanguageChoices.name(row.language)) translation")
            if row.originalText != nil || isChanged(row) {
                Label("Your wording. Kept when the \(DubLanguageChoices.name(original.language)) changes.", systemImage: "lock")
                    .font(.caption).foregroundStyle(.secondary)
            } else if isChanged(original) {
                Text("Will be re-translated from the new text when you apply. Type in it to keep your own wording.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Text(matchedText(row))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func isCompared(_ row: TranscriptRow) -> Bool {
        !row.isTranslation && (row.originalText != nil || (drafts[row.id] ?? row.text) != row.text)
    }

    private func comparedText(_ row: TranscriptRow, original: Bool) -> AttributedString {
        let tokens = TranscriptTextDiff.diff(original: row.originalText ?? row.text, edited: drafts[row.id] ?? row.text)
        var result = AttributedString()
        for token in tokens where original ? token.kind != .inserted : token.kind != .deleted {
            if !result.characters.isEmpty { result += AttributedString(" ") }
            var part = AttributedString(token.text)
            if token.kind == .deleted {
                part.foregroundColor = .red.opacity(0.75)
                part.strikethroughStyle = .single
            } else if token.kind == .inserted {
                part.foregroundColor = .accentColor
            }
            result += part
        }
        return result
    }

    /// The scenes a line sits in, for tag-line boundaries.
    private func sceneIDs(_ row: TranscriptRow) -> Set<Int64>? {
        lineScenes[row.id].map { Set($0.map(\.id)) }
    }

    /// The line being spoken in the panel; the ▶ line before the clock moves.
    private var currentRowID: Int64? {
        guard let playing else { return nil }
        guard let time = playbackTime else { return playing.rowID }
        return rows.first { !$0.isTranslation && $0.startTime <= time && time < $0.endTime }?.id ?? playing.rowID
    }

    // MARK: - Video panel

    /// The right-hand player: a line's ▶ or a tag chip plays its range here;
    /// the player's own controls take over from there.
    private var videoPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                PlayerView(player: player)
                    .background(.black)
                    .overlay { talkerOverlay }
                if playing == nil && (selectedRow == nil || player == nil) {
                    Button {
                        Task { await play(start: 0, end: nil, label: "Whole video", rowID: nil) }
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "play.circle")
                                .font(.system(size: 36))
                            Text(playbackUnavailable
                                 ? "The video is not on this Mac — download it from the Drive menu"
                                 : "Click a line to see it here, or ▶ to watch it.\nClick here to watch from the start.")
                                .font(.caption)
                                .multilineTextAlignment(.center)
                        }
                        .foregroundStyle(.secondary)
                        .padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(playbackUnavailable)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
            if let playing {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playing.label)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text(playing.end.map { "\(playing.start.timecode)–\($0.timecode)" } ?? "from \(playing.start.timecode)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    PlaybackSpeedControl(rate: $speed)
                        .onChange(of: speed) { _, speed in player?.setReviewSpeed(speed) }
                    Button("Stop") { stopPlayback(releasePlayer: false) }
                        .controlSize(.small)
                }
                if let row = currentRow {
                    whoIsTalking(row).padding(.top, 4).disabled(isSaving || isMappingSpeakers)
                }
            } else if let row = selectedRow {
                // Selected, not playing: the line, its controls and its speaker.
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(speakerLabel(row) ?? "Line").font(.caption.weight(.semibold)).lineLimit(1)
                        Text("\(row.startTime.timecode)–\(row.endTime.timecode)")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    PlaybackSpeedControl(rate: $speed)
                        .onChange(of: speed) { _, speed in player?.setReviewSpeed(speed) }
                    Button("Play Line", systemImage: "play.fill") { Task { await togglePlayback(row) } }
                        .controlSize(.small).lineLimit(1).fixedSize()
                        .disabled(playbackUnavailable)
                        .help("Play this line (Space)")
                }
                if !editMode, !compareMode, !row.isTranslation, shows(row), emphasisWords(row) != nil {
                    Button(emphasisRow == row.id ? "Hide Caption Emphasis" : "Caption Emphasis…") {
                        emphasisRow = emphasisRow == row.id ? nil : row.id
                        if emphasisRow != nil { scrollTarget = row.id }
                    }
                    .controlSize(.small).lineLimit(1).fixedSize()
                    .disabled(wordEditsBlocked || (drafts[row.id] ?? row.text) != row.text)
                    .help("Choose which words of this line the captions emphasise")
                }
                whoIsTalking(row).padding(.top, 4).disabled(isSaving || isMappingSpeakers)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .overlay(alignment: .topTrailing) {
            Button("Hide Player", systemImage: "sidebar.right") {
                // Also cancels a play or frame still opening.
                stopPlayback(releasePlayer: false)
                playerHidden = true
            }
            .labelStyle(.iconOnly).buttonStyle(.borderlessHover)
            .padding(16)
            .help("Hide the player; the transcript takes the room")
        }
    }

    private var currentRow: TranscriptRow? {
        guard let id = currentRowID else { return nil }
        return rows.first { $0.id == id }
    }

    private var selectedRow: TranscriptRow? {
        selectedRowID.flatMap { id in rows.first { $0.id == id } }
    }

    /// The line the panel is about: the one playing, else the one selected.
    private var panelRow: TranscriptRow? { currentRow ?? selectedRow }

    /// Select a line and, while nothing plays, show its first frame.
    private func select(_ row: TranscriptRow) {
        selectedRowID = row.id
        // Typing in a line or a word fix keeps its field; otherwise the list takes the keys.
        if !editMode, fixingWord == nil { listFocused = true }
        guard playing == nil, !playerHidden, !playbackUnavailable else { return }
        Task { await showFrame(at: row.startTime) }
    }

    /// Space and the arrows drive the list only when it has the keys and
    /// no modifier is held (⇧↑ extends a selection, ⌘↑ jumps).
    /// The transcript lines, with the keys that play and move through them.
    private var linesList: some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                let visible = visibleRows
                let current = currentRowID
                let blockEnds = groupBySpeaker
                    ? Self.blockEnds(visible) { speakerLabel($0) == speakerLabel($1) && $0.isTranslation == $1.isTranslation }
                    : []
                let exchangeSpans = Self.exchangeSpans(visible) { exchangeScene($0)?.id }
                // Room at the leading edge for the Q&A bracket.
                let gutter = groupBySpeaker || !exchangeSpans.isEmpty
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, row in
                    // Tags print where the line enters a
                    // different scene, so a run of lines in one
                    // exchange reads as one block under its tags.
                    let previous = index > 0 ? sceneIDs(visible[index - 1]) : nil
                    let sameSpeaker: Bool = continuesSpeaker(index, in: visible)
                    let grouped = groupBySpeaker && speakerLabel(row) != nil
                    VStack(alignment: .leading, spacing: 0) {
                        // A hairline between lines; none inside one speaker's grouped run.
                        if index > 0, !(grouped && sameSpeaker) {
                            Divider().opacity(0.5).padding(.leading, gutter ? 18 : 0)
                        }
                        // Hover lives in the row, so moving the pointer
                        // redraws one line, not the sheet.
                        HoverTracking { hovered in
                            segmentRow(row, showTags: index == 0 || previous != sceneIDs(row),
                                       current: current == row.id, repeatedSpeaker: sameSpeaker,
                                       grouped: grouped, blockEnd: grouped && !sameSpeaker ? blockEnds[index] : nil,
                                       gutter: gutter, hovered: hovered)
                        }
                    }
                    // Include the padding and divider so the bracket has no gaps.
                    .overlay(alignment: .leading) {
                        if let edge = exchangeSpans[index] {
                            let bracket = ExchangeBracket(edge: edge)
                                .frame(width: 18)
                                .frame(maxHeight: .infinity)
                                .contentShape(Rectangle())
                            if (edge == .first || edge == .only), let scene = exchangeScene(row) {
                                bracket.help("Q&A exchange \(scene.startTime.timecode)–\(scene.endTime.timecode)")
                            } else {
                                bracket
                            }
                        }
                    }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($listFocused)
        .onKeyPress(.space, phases: .down) { (press: KeyPress) -> KeyPress.Result in spaceKey(press) }
        .onKeyPress(.upArrow, phases: [.down, .repeat]) { (press: KeyPress) -> KeyPress.Result in
            arrowKey(press, step: -1, proxy: proxy)
        }
        .onKeyPress(.downArrow, phases: [.down, .repeat]) { (press: KeyPress) -> KeyPress.Result in
            arrowKey(press, step: 1, proxy: proxy)
        }
        .onChange(of: scrollTarget) { _, target in
            guard let target else { return }
            proxy.scrollTo(target, anchor: .top)
            scrollTarget = nil
        }
        // A click on an underlined word opens its fix strip.
        .environment(\.openURL, OpenURLAction { url in
            guard let id = Self.wordID(url) else { return .systemAction }
            fixingWord = fixingWord == id ? nil : id
            return .handled
        })
        .onAppear {
            // A topic picked in the Topics view lands here.
            if let target = scrollTarget {
                proxy.scrollTo(target, anchor: .top)
                scrollTarget = nil
            }
        }
        }
    }

    /// The line continues the one before it: the same known speaker, both
    /// spoken or both translated. Unknown speakers never run together.
    private func continuesSpeaker(_ index: Int, in visible: [TranscriptRow]) -> Bool {
        guard index > 0, let speaker = speakerLabel(visible[index]) else { return false }
        let previous = visible[index - 1]
        return speakerLabel(previous) == speaker && previous.isTranslation == visible[index].isTranslation
    }

    private func listKeys(_ press: KeyPress) -> Bool {
        listFocused && !editMode && fixingWord == nil
            && press.modifiers.isDisjoint(with: [.command, .control, .option, .shift])
    }

    private func spaceKey(_ press: KeyPress) -> KeyPress.Result {
        guard listKeys(press), !playbackUnavailable, let row = selectedRow else { return .ignored }
        Task { await togglePlayback(row) }
        return .handled
    }

    private func arrowKey(_ press: KeyPress, step: Int, proxy: ScrollViewProxy) -> KeyPress.Result {
        guard listKeys(press) else { return .ignored }
        return moveSelection(by: step, proxy: proxy)
    }

    private func moveSelection(by step: Int, proxy: ScrollViewProxy) -> KeyPress.Result {
        let visible = visibleRows
        guard !visible.isEmpty else { return .ignored }
        let index = selectedRowID.flatMap { id in visible.firstIndex { $0.id == id } }
        let next = index.map { min(max($0 + step, 0), visible.count - 1) } ?? (step > 0 ? 0 : visible.count - 1)
        if next == index { return .handled }
        select(visible[next])
        proxy.scrollTo(visible[next].id)
        return .handled
    }

    /// Seek the paused player to a time, so the panel shows that frame.
    private func showFrame(at time: Double) async {
        guard playing == nil, !playerHidden, showsLines else { return }
        playToken &+= 1
        let token = playToken
        guard let player = await preparedPlayer(), token == playToken, playing == nil,
              !playerHidden, showsLines, player === self.player else { return }
        // The player's own Play may be running: a frame is shown paused.
        player.pause()
        await player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// The key the line is attributed to right now (draft, override, or the
    /// app's guess); nil for Unknown or no guess.
    private func attributedKey(_ row: TranscriptRow) -> String? {
        switch speakerDrafts[row.id] ?? row.speaker {
        case .person(let key): return key
        case .unknown: return nil
        case .automatic: return bestTurn(for: row)?.personKey
        }
    }

    /// Who says the line being played: one choice per person of this video
    /// plus nobody known. The marked one is the current attribution;
    /// choosing another stages a change for Apply.
    private func whoIsTalking(_ row: TranscriptRow) -> some View {
        let guess = bestTurn(for: row)
        let attribution = speakerDrafts[row.id] ?? row.speaker
        let checkedKey = attributedKey(row)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionLabel("Who says this line")
                Spacer()
                if attribution != .automatic {
                    Button("Use Detected") { attribute([row], .automatic) }
                        .controlSize(.mini).lineLimit(1).fixedSize()
                        .help("Go back to the speaker the app detected")
                }
            }
            if guess == nil {
                Text("No speaker detected under this line.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if guess?.personKey == nil {
                Text("A voice was detected that matches nobody yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(roster) { entry in
                speakerChoice(selected: checkedKey == entry.key,
                              detected: guess?.personKey == entry.key,
                              help: "This person says the line — the blue frame shows their feed") {
                    attribute([row], .person(key: entry.key))
                } label: {
                    VideoPersonAvatar(record: entry, videoURL: video.url, size: 22)
                    Text(entry.displayName).font(.callout).lineLimit(1)
                }
            }
            speakerChoice(selected: attribution == .unknown, detected: false,
                          help: "Nobody the app knows says this line") {
                attribute([row], .unknown)
            } label: {
                Text("Nobody known").font(.callout).lineLimit(1)
            }
            Text("Correcting a few lines teaches the speaker map. Fix Speakers applies it everywhere.")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
    }

    private func speakerChoice(selected: Bool, detected: Bool, help: String, action: @escaping () -> Void,
                               @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                label()
                Spacer(minLength: 4)
                if detected {
                    Text("detected").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(selected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The feed of whoever the line is attributed to, framed in blue over
    /// the picture; the app's guess dashed when the user picked someone
    /// else. Grid layouts frame the person's tile; split layouts the side
    /// the guess was heard on.
    @ViewBuilder
    private var talkerOverlay: some View {
        if let row = panelRow {
            GeometryReader { proxy in
                let frame = Self.videoRect(in: proxy.size, videoWidth: video.width, videoHeight: video.height)
                let chosen = attributedKey(row).flatMap { feedRect(personKey: $0, row: row) }
                let guessKey = bestTurn(for: row)?.personKey
                let guess = guessKey.flatMap { feedRect(personKey: $0, row: row) }
                if let chosen {
                    Rectangle()
                        .strokeBorder(Color.blue, lineWidth: 3)
                        .frame(width: chosen.width * frame.width, height: chosen.height * frame.height)
                        .position(x: frame.minX + (chosen.midX) * frame.width,
                                  y: frame.minY + (chosen.midY) * frame.height)
                }
                if let guess, guessKey != attributedKey(row) {
                    Rectangle()
                        .strokeBorder(Color.blue.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .frame(width: guess.width * frame.width, height: guess.height * frame.height)
                        .position(x: frame.minX + guess.midX * frame.width,
                                  y: frame.minY + guess.midY * frame.height)
                }
            }
            .allowsHitTesting(false)
        }
    }

    /// Where a person's feed sits in the source frame (fractions), from the
    /// podcast layout: their tile in a grid, else the side the speaker turn
    /// resolved to in a split, else the whole frame for one camera.
    private func feedRect(personKey: String, row: TranscriptRow) -> CGRect? {
        if let tile = video.podcastTiles.first(where: { $0.personKey == personKey }) {
            return CGRect(x: tile.x, y: tile.y, width: tile.w, height: tile.h)
        }
        guard let layout = video.podcastLayout.flatMap(PodcastLayout.init(rawValue:)) else { return nil }
        switch layout {
        case .singleCamera:
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        case .splitHorizontal:
            guard let turn = bestTurn(for: row), turn.personKey == personKey else { return nil }
            let seam = video.podcastSeamX ?? 0.5
            switch turn.resolvedSide {
            case .left: return CGRect(x: 0, y: 0, width: seam, height: 1)
            case .right: return CGRect(x: seam, y: 0, width: 1 - seam, height: 1)
            case .full: return CGRect(x: 0, y: 0, width: 1, height: 1)
            case .unknown, .offCamera: return nil
            }
        case .grid:
            return nil
        }
    }

    /// The picture's rectangle inside a letterboxed player of `size`.
    nonisolated static func videoRect(in size: CGSize, videoWidth: Int, videoHeight: Int) -> CGRect {
        guard size.width > 0, size.height > 0, videoWidth > 0, videoHeight > 0 else {
            return CGRect(origin: .zero, size: size)
        }
        let aspect = CGFloat(videoWidth) / CGFloat(videoHeight)
        var width = size.width, height = size.width / aspect
        if height > size.height { height = size.height; width = size.height * aspect }
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    /// The scene tags of a line, behind a link: each a button that plays
    /// the scene carrying the tag.
    private func tagsLink(_ row: TranscriptRow, tags: [String]) -> some View {
        TranscriptTagsLink(tags: tags) { tag in
            let scene = lineScenes[row.id]?.first { $0.tags.contains(tag) }
            Button {
                guard let scene else { return }
                Task {
                    await play(start: scene.startTime, end: scene.endTime,
                               label: "Scene tagged \(TagChip.label(tag))", rowID: nil)
                }
            } label: {
                TagChip(tag: tag, plays: scene != nil).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: 146, alignment: .leading)
            }
            .buttonStyle(.plain)
            .disabled(scene == nil)
            .help(scene.map { "Watch the scene tagged \(TagChip.label(tag)) (\($0.startTime.timecode)–\($0.endTime.timecode)) in the panel" } ?? tag)
        }
    }

    // MARK: - Views, topics and caption export

    /// Lines, Q&A or Topics, as one segmented choice over the two flags.
    private var viewChoice: Binding<Int> {
        Binding(get: { showsQA ? 1 : showsTopics && !topics.isEmpty ? 2 : 0 },
                set: { choice in
                    showsQA = choice == 1
                    showsTopics = choice == 2
                })
    }

    /// The topics the analysis found: pick one to read its lines.
    private var topicsView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(topics) { topic in
                    Button {
                        showTopic(topic)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(topic.startTime.timecode)–\(topic.endTime.timecode)")
                                Text(Self.topicLength(topic.duration)).foregroundStyle(.tertiary)
                            }
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: 96, alignment: .leading)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(topic.title).fontWeight(.semibold).lineLimit(1)
                                if !topic.summary.isEmpty {
                                    Text(topic.summary).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal).padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Show the lines of this topic")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static func topicLength(_ seconds: Double) -> String {
        seconds < 60 ? "\(Int(seconds.rounded())) s" : "\(seconds.timecode) min"
    }

    /// Back to Lines, at the first line of the topic, with every line on show.
    private func showTopic(_ topic: TopicRange) {
        tagFilter = ""
        let spoken = rows.filter { !$0.isTranslation }
        scrollTarget = (spoken.first { $0.endTime > topic.startTime } ?? spoken.last)?.id
        showsTopics = false
    }

    /// Topics and the count of undecided cuts. Both belong to the
    /// transcript in use, so another version on show has neither.
    private func loadAnalysis() async {
        guard let database = store.database else { return }
        let inUse = selectedTranscriptionKey.isEmpty || selectedTranscriptionKey == activeTranscriptionKey
        let loadedTopics = inUse ? ((try? await database.fetchTopicRanges(videoID: video.id)) ?? []) : []
        let proposals = (try? await database.fetchEditProposals(videoID: video.id)) ?? []
        guard !Task.isCancelled else { return }
        topics = loadedTopics
        pendingCuts = CleanupCutReview.summary(CleanupCutReview.cuts(proposals)).pending
        if topics.isEmpty { showsTopics = false }
    }

    private func exportSRT(_ language: TranscriptTranslationRows.Language) {
        let lines = rows.filter { $0.isTranslation == language.isTranslation && $0.language == language.code }
        guard !lines.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
        panel.nameFieldStringValue = "\(video.url.deletingPathExtension().lastPathComponent)-\(language.code).srt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SubRipExport.document(lines).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            store.presentError("Could not export SRT", error)
        }
    }

    // MARK: - Re-cut by speaker

    private func recut() {
        Task {
            guard let split = await store.recutTranscriptBySpeaker(videoID: video.id) else { return }
            recutNote = split == 0 ? "No lines were split. Lines whose text you edited are left whole."
                : "\(split) row\(split == 1 ? "" : "s") split where the speaker changed."
            await load()
        }
    }

    private func requestUndoRecut() {
        guard let database = store.database else { return }
        Task {
            do {
                let current = try await database.fetchTranscripts(videoID: video.id)
                guard let backup = try await database.transcriptBackup(videoID: video.id) else { return }
                if TranscriptSpeakerRecut.hasEdits(current, beyond: backup) {
                    undoRecutEditCount = TranscriptSpeakerRecut.editedCount(current, beyond: backup)
                    confirmUndoRecut = true
                } else {
                    undoRecut()
                }
            } catch { store.presentError("Could not check the re-cut backup", error) }
        }
    }

    private func undoRecut() {
        Task {
            if await store.undoTranscriptRecut(videoID: video.id) {
                recutNote = "The transcriber's rows are back."
                await load()
            }
        }
    }

    /// Map who is talking again; the job re-cuts the rows by the new turns.
    private func fixSpeakers() {
        store.startSpeakerMapping(video: video)
    }

    private func refreshSpeakerMapping() async {
        await load()
        guard mappingJob?.status == .done else { return }
        let changed = changedByMap.count
        recutNote = turns.isEmpty ? "No speakers were found: the lines are as they were."
            : changed == 0 ? "Speakers fixed — no line changed speaker."
            : "Speakers fixed — \(changed) line\(changed == 1 ? "" : "s") changed speaker. Show ▸ Changed by Fix Speakers lists them."
    }

    /// A log line as the header shows it: the filename prefix dropped.
    nonisolated static func statusLine(_ line: String) -> String {
        if let colon = line.firstIndex(of: ":"), line[..<colon].contains(".") {
            return String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        return line
    }

    private func undoMap() {
        Task {
            if await store.undoSpeakerMap(video: video) {
                recutNote = "The previous speakers are back. Voices learned since stay learned."
                await load()
            }
        }
    }

    // MARK: - Playback

    /// Play the line or speaker block in the panel, or stop it when it is the one playing.
    private func togglePlayback(_ row: TranscriptRow, end: Double? = nil) async {
        selectedRowID = row.id
        if playing?.rowID == row.id {
            stopPlayback(releasePlayer: false)
            return
        }
        let who = speakerLabel(row).map { "\($0) · " } ?? ""
        let range = end.map { "\(row.startTime.timecode)–\($0.timecode)" } ?? "line at \(row.startTime.timecode)"
        await play(start: row.startTime, end: end ?? row.endTime, label: who + range, rowID: row.id)
    }

    /// Seek the panel's player to a range and play it; a boundary observer
    /// stops it at `end` (nil plays on to the end of the file).
    private func play(start: Double, end: Double?, label: String, rowID: Int64?, voice: Int? = nil) async {
        playToken &+= 1
        let token = playToken
        // Playing shows the panel, so its Stop is in sight.
        playerHidden = false
        guard let player = await preparedPlayer(), token == playToken else { return }
        stopPlayback(releasePlayer: false, cancelPending: false)
        await player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                          toleranceBefore: .zero, toleranceAfter: .zero)
        // A newer request or a closed sheet wins.
        guard token == playToken, player === self.player else { return }
        // A pending preview must not start behind the Q&A player.
        guard showsLines else { stopPlayback(releasePlayer: true); return }
        if let end {
            let stopAt = CMTime(seconds: max(end, start + 0.2), preferredTimescale: 600)
            // At the end the play is over: the panel goes back to the selected
            // line, and Space plays it again in one press.
            boundaryObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: stopAt)], queue: .main) {
                Task { @MainActor in
                    if token == playToken { stopPlayback(releasePlayer: false) }
                }
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { time in
            Task { @MainActor in playbackTime = time.seconds }
        }
        playing = PlayingRange(start: start, end: end, label: label, rowID: rowID, voice: voice)
        playbackTime = start
        player.play()
    }

    /// The sheet's player, opened on first use and kept ready for every
    /// later line (a seek on an item that is not ready yet is dropped, so
    /// the first play waits for readiness).
    private func preparedPlayer() async -> AVPlayer? {
        if let player { return player }
        // Two clicks while the file opens share one player; a second player
        // would own observers the first one's cleanup then removes.
        if let preparing { return await preparing.value }
        let epoch = playerEpoch
        let url = video.url
        let task = Task<AVPlayer?, Never> { @MainActor in
            guard await DrivePlayback.prepare(url),
                  let asset = try? await DriveLocalAsset.make(url) else {
                if epoch == playerEpoch { playbackUnavailable = true }
                return nil
            }
            let item = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: item)
            player.setReviewSpeed(speed)
            for _ in 0..<100 where item.status != .readyToPlay {
                if item.status == .failed {
                    if epoch == playerEpoch { playbackUnavailable = true }
                    return nil
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            // The sheet closed while the file opened.
            guard epoch == playerEpoch else { return nil }
            // A line that runs to the end of the file stops with the file.
            endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in
                Task { @MainActor in stopPlayback(releasePlayer: false) }
            }
            self.player = player
            return player
        }
        preparing = task
        let player = await task.value
        if epoch == playerEpoch { preparing = nil }
        return player
    }

    /// Stops what plays and, unless `cancelPending` is false (a play
    /// clearing the way for itself), a play still opening the file.
    private func stopPlayback(releasePlayer: Bool, cancelPending: Bool = true) {
        if cancelPending { playToken &+= 1 }
        player?.pause()
        if let boundaryObserver { player?.removeTimeObserver(boundaryObserver) }
        boundaryObserver = nil
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        playing = nil
        playbackTime = nil
        if releasePlayer {
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            endObserver = nil
            player = nil
            preparing = nil
            playerEpoch &+= 1
            playToken &+= 1
        }
    }

    /// The speaker column: who says the line, and a menu to say otherwise —
    /// a person of this video, anyone else in the library, or Unknown; the
    /// same choices for every line that reads as this speaker; and back to
    /// automatic once overridden. Attribution saves at once, like Revert.
    /// `quiet`: the line continues the speaker of the line above (lines not
    /// grouped), so the name reads as plain text and only turns stand out.
    private func speakerMenu(_ row: TranscriptRow, compact: Bool = false, quiet: Bool = false) -> some View {
        let label = speakerLabel(row)
        let attribution = speakerDrafts[row.id] ?? row.speaker
        let overridden = attribution != .automatic
        let pending = speakerDrafts[row.id] != nil && speakerDrafts[row.id] != row.speaker
        let group = sameSpeakerRows(as: row)
        return Menu {
            speakerChoices(current: attribution, label: label, find: {
                findingSpeaker = SpeakerSearch(rowID: row.id, lines: [row.id], title: "Who says this line?")
            }) { speaker in
                attribute([row], speaker)
            }
            if group.count > 1, let label {
                Divider()
                Menu("All \(group.count) Lines by \(label)") {
                    speakerChoices(current: nil, label: nil, find: {
                        findingSpeaker = SpeakerSearch(rowID: row.id, lines: group.map(\.id), title: "Who says all \(group.count) lines by \(label)?")
                    }) { speaker in
                        attribute(group, speaker)
                    }
                }
            }
        } label: {
            // Every line names its speaker in the speaker's colour.
            VStack(alignment: .leading, spacing: 2) {
                let color = pending ? Color.orange : label.map { SpeakerColors.color(for: $0) } ?? Color.gray
                let plain = quiet && !pending && !overridden
                HStack(spacing: 4) {
                    if overridden {
                        Image(systemName: "checkmark").font(.caption2.weight(.bold)).accessibilityHidden(true)
                    }
                    Text(label ?? "Speaker?")
                        .font(plain ? .caption : .caption.weight(.semibold))
                        .lineLimit(1).truncationMode(.tail)
                    // A pop-up menu says so: the pill is a choice, not a tag.
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 7, weight: .bold))
                        .opacity(plain ? 0 : 0.7)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(plain ? AnyShapeStyle(.secondary) : AnyShapeStyle(color))
                .padding(.horizontal, plain ? 0 : 9).padding(.vertical, 2)
                .background(color.opacity(plain ? 0 : 0.18), in: Capsule())
                if let before = changedByMap[row.id], before != label {
                    // What the previous map said, for judging the change.
                    Text(before)
                        .font(.caption2)
                        .strikethrough()
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help("The previous speaker map said \(before)")
                }
            }
        }
        // A borderless menu flattens its label to plain text; a plain
        // button keeps the coloured pill.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(pending ? "Changed here — Apply saves it"
              : overridden ? "You set who says this line — click to change it or go back to automatic"
              : "Who the speaker detection says is talking — click to correct it")
        .accessibilityLabel("Speaker: \(label ?? "not known")")
        .popover(isPresented: Binding(get: { findingSpeaker?.rowID == row.id }, set: { if !$0 { findingSpeaker = nil } }),
                 arrowEdge: .trailing) {
            if let search = findingSpeaker {
                PersonFinderPopover(title: search.title, inVideo: Set(roster.map(\.key))) { person in
                    findingSpeaker = nil
                    let ids = Set(search.lines)
                    attribute(rows.filter { ids.contains($0.id) }, .person(key: person.key))
                }
            }
        }
    }

    @ViewBuilder
    private func speakerChoices(current: TranscriptRow.SpeakerAttribution?, label: String?, find: @escaping () -> Void,
                                pick: @escaping (TranscriptRow.SpeakerAttribution) -> Void) -> some View {
        ForEach(roster) { entry in
            choice(entry.displayName, .person(key: entry.key), current: current, pick: pick)
        }
        if !otherPeople.isEmpty {
            Menu("Other People") {
                ForEach(otherPeople) { person in
                    choice(person.displayName, .person(key: person.key), current: current, pick: pick)
                }
            }
        }
        Button("Find Person…", systemImage: "person.crop.rectangle.stack", action: find)
        choice(TranscriptSpeakers.unknownLabel, .unknown, current: current, pick: pick)
        if let current, current != .automatic {
            Divider()
            Button("Automatic") { pick(.automatic) }
        }
    }

    private func choice(_ title: String, _ speaker: TranscriptRow.SpeakerAttribution,
                        current: TranscriptRow.SpeakerAttribution?,
                        pick: @escaping (TranscriptRow.SpeakerAttribution) -> Void) -> some View {
        Button {
            pick(speaker)
        } label: {
            if current == speaker {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    /// Stage a speaker change; Apply writes every staged change at once.
    private func attribute(_ lines: [TranscriptRow], _ speaker: TranscriptRow.SpeakerAttribution) {
        for line in lines {
            if speaker == line.speaker { speakerDrafts[line.id] = nil } else { speakerDrafts[line.id] = speaker }
        }
    }

    private func load() async {
        guard let database = store.database else { return }
        let selected = selectedTranscriptionKey
        let resolution = try? await database.activeTranscription(videoID: video.id)
        let key: String? = selected.isEmpty ? resolution?.key : selected
        let sets = (try? await database.transcriptionSets(videoID: video.id)) ?? []
        let loadedRows = (try? await database.fetchTranscripts(videoID: video.id, transcriptionKey: key)) ?? []
        let loadedTurns = (try? await database.fetchSpeakerTurns(videoID: video.id, transcriptionKey: key)) ?? []
        let loadedRoster = await store.videoPeople(for: video.id)
        guard !Task.isCancelled, selected == selectedTranscriptionKey else { return }
        activeTranscriptionKey = resolution?.key
        missingTranscriptionPin = resolution?.missingPin ?? false
        pinnedTranscriptionKey = (try? await database.video(id: video.id))?.activeTranscriptionKey
        transcriptionSets = sets
        if selected.isEmpty, let key {
            selectedTranscriptionKey = key
            return
        }
        if focusSetsPicker { setsPickerFocused = true }
        // Decoding every line's words is CPU work: off the main actor.
        let loadedDoubts = await Task.detached { TranscriptWordRules.doubts(in: loadedRows) }.value
        guard !Task.isCancelled, selected == selectedTranscriptionKey else { return }
        rows = loadedRows
        // Fix Speakers and recuts give lines new ids: a gone line is not selected.
        if let id = selectedRowID, !loadedRows.contains(where: { $0.id == id }) { selectedRowID = nil }
        // Find reads the loaded text: a Revert changes it under the same ids.
        loadRevision &+= 1
        rowsByID = Dictionary(loadedRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        doubts = loadedDoubts
        doubtsByRow = Dictionary(grouping: loadedDoubts, by: \.id.rowID)
        // Pending word work on lines that changed underneath no longer points at the same words.
        wordFixes = wordFixes.filter { id, _ in rowsByID[id] != nil }
        confirmedWords = confirmedWords.filter { id, _ in rowsByID[id] != nil }
        emphasisDrafts = emphasisDrafts.filter { id, edit in rowsByID[id]?.text == edit.text }
        if let fixingWord, doubtsByRow[fixingWord.rowID]?.contains(where: { $0.id == fixingWord }) != true {
            self.fixingWord = nil
        }
        translationsByRow = TranscriptTranslationRows.attached(loadedRows)
        // Another set may have fewer languages: one always stays on show.
        let loadedLanguages = TranscriptTranslationRows.languages(loadedRows)
        hiddenLanguages.formIntersection(loadedLanguages)
        if hiddenLanguages.count >= loadedLanguages.count { hiddenLanguages = [] }
        // Opened to check given languages: only those on show, once.
        if !appliedFocus, !focusLanguages.isEmpty, !loadedRows.isEmpty {
            appliedFocus = true
            let focused = Set(focusLanguages.compactMap { TranscriptReview.resolve($0, among: loadedLanguages) })
            if !focused.isEmpty { hiddenLanguages = Set(loadedLanguages).subtracting(focused) }
        }
        turns = loadedTurns
        roster = loadedRoster
        let people = store.people
        // Labels read the roster-named turns; the correction logic below keeps the raw map.
        let namedTurns = TranscriptSpeakers.named(turns, roster: roster)
        unseenVoices = rows.isEmpty ? [] : UnseenVoices.list(turns: namedTurns, roster: roster)
        speakerLabels = rows.reduce(into: [:]) { labels, row in
            labels[row.id] = TranscriptSpeakers.label(for: row, turns: namedTurns, roster: roster, people: people)
        }
        unlearnedCorrections = TranscriptSpeakers.unlearnedCorrections(rows: rows, turns: turns)
        changedByMap = TranscriptSpeakers.changedLabels(rows: rows, before: store.previousSpeakerMaps[video.id] ?? [],
                                                        after: turns, roster: roster, people: people)
        if tagFilter == Self.changedByMapFilter, changedByMap.isEmpty { tagFilter = "" }
        if tagFilter == Self.editedFilter, editedCount == 0 { tagFilter = "" }
        if tagFilter == Self.doubtfulFilter, allOpenDoubts.isEmpty { tagFilter = "" }
        // A speaker the reloaded lines no longer name cannot stay the filter.
        if let speakerFilter, !speakerChoices.contains(where: { $0.name == speakerFilter }) { self.speakerFilter = nil }
        hasRecut = await store.hasTranscriptRecut(videoID: video.id)
        await loadAnalysis()
        refreshSceneMapping(currentVideoScenes)
        isLoading = false
    }

    private var currentVideoScenes: [SceneRecord] {
        store.scenes.filter { $0.videoID == video.id && !$0.ignored }
    }

    private func refreshSceneMapping(_ scenes: [SceneRecord]) {
        videoScenes = scenes
        lineScenes = rows.reduce(into: [:]) { result, row in
            let covering = Self.scenes(covering: row, in: scenes)
            if !covering.isEmpty { result[row.id] = covering }
        }
        lineTags = lineScenes.mapValues { Self.lineTags($0.flatMap(\.tags)) }
        if !scenes.contains(where: { $0.tags.contains("q&a") }) { showsQA = false }
    }

    /// Apply: every edited line and every staged speaker change, in one go.
    private func save(thenDismiss: Bool) {
        guard let database = store.database else { return }
        let changes = rows.compactMap { row -> (id: Int64, text: String)? in
            guard let draft = drafts[row.id] else { return nil }
            let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed != row.text ? (row.id, trimmed) : nil
        }
        // One write per distinct attribution.
        var speakerChanges: [TranscriptRow.SpeakerAttribution: [Int64]] = [:]
        for row in rows {
            if let draft = speakerDrafts[row.id], draft != row.speaker { speakerChanges[draft, default: []].append(row.id) }
        }
        let emphasis = emphasisDrafts
        let confirming = confirmedWords
        let editedLanguages = Set(changes.compactMap { rowsByID[$0.id] }.map { TranscriptReview.language(of: $0, in: rows) })
        // Lines whose change is still a list of word fixes: the save can
        // then tell a repeated word's occurrences apart.
        var fixes: [Int64: [Int: String]] = [:]
        for change in changes {
            if let row = rowsByID[change.id], let standing = standingFixes(row), !standing.isEmpty { fixes[change.id] = standing }
        }
        guard !changes.isEmpty || !speakerChanges.isEmpty || !confirming.isEmpty || !emphasis.isEmpty else { if thenDismiss { dismiss() }; return }
        isSaving = true
        Task {
            do {
                if !changes.isEmpty || !confirming.isEmpty || !emphasis.isEmpty {
                    // Marked-right words are written first, in the same transaction.
                    // A reviewed language the user corrected stays reviewed.
                    try await store.restampingTranscriptReviews(videoID: video.id, transcriptionKey: editedSetKey,
                                                                languages: editedLanguages) {
                        try await database.updateTranscriptTexts(changes, confirming: confirming, fixes: fixes, emphasis: emphasis)
                    }
                }
                if !changes.isEmpty {
                    await store.transcriptTextsChanged(videoID: video.id, transcriptionKey: editedSetKey,
                                                       rowIDs: changes.map(\.id))
                }
                if !emphasis.isEmpty { store.transcriptEdited(videoID: video.id) }
                for (speaker, ids) in speakerChanges {
                    await store.setTranscriptSpeaker(rowIDs: ids, videoID: video.id, speaker: speaker)
                }
                drafts = [:]
                speakerDrafts = [:]
                dropPendingWordWork()
                editMode = false
                await load()
                if thenDismiss { dismiss() }
            } catch {
                store.presentError("Could not save the transcript", error)
            }
            isSaving = false
        }
    }

    private func revert(_ row: TranscriptRow) {
        guard let database = store.database else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await store.restampingTranscriptReviews(videoID: video.id, transcriptionKey: editedSetKey,
                                                            languages: [TranscriptReview.language(of: row, in: rows)]) {
                    try await database.revertTranscriptText(id: row.id)
                }
                drafts[row.id] = nil
                await store.transcriptTextsChanged(videoID: video.id, transcriptionKey: editedSetKey, rowIDs: [row.id])
                await load()
            } catch { store.presentError("Could not revert the transcript line", error) }
        }
    }

    /// The set on show, as the database wants it: nil means the active set.
    private var editedSetKey: String? { selectedTranscriptionKey.isEmpty ? nil : selectedTranscriptionKey }

    private func revertAll() {
        guard let database = store.database else { return }
        let ids = rows.filter { !$0.isTranslation && $0.originalText != nil }.map(\.id)
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                // Revert All puts back the spoken lines only.
                let spoken = rows.first { !$0.isTranslation }.map { TranscriptReview.language(of: $0, in: rows) }
                try await store.restampingTranscriptReviews(videoID: video.id, transcriptionKey: editedSetKey,
                                                            languages: spoken.map { [$0] } ?? []) {
                    try await database.revertTranscriptTexts(videoID: video.id, transcriptionKey: editedSetKey)
                }
                await store.transcriptTextsChanged(videoID: video.id, transcriptionKey: editedSetKey, rowIDs: ids)
                await load()
            } catch { store.presentError("Could not revert transcript edits", error) }
        }
    }

}

nonisolated enum ExchangeEdge: Equatable, Sendable {
    case only, first, middle, last
}

private struct ExchangeBracket: View {
    var edge: ExchangeEdge

    var body: some View {
        GeometryReader { geometry in
            Path { path in
                let x: CGFloat = 6
                let top = edge == .first || edge == .only
                let bottom = edge == .last || edge == .only
                let startY = top ? 1.5 : 0
                let endY = geometry.size.height - (bottom ? 1.5 : 0)
                path.move(to: CGPoint(x: x, y: startY))
                path.addLine(to: CGPoint(x: x, y: endY))
                if top {
                    path.move(to: CGPoint(x: x + 8, y: startY))
                    path.addLine(to: CGPoint(x: x, y: startY))
                }
                if bottom {
                    path.move(to: CGPoint(x: x + 8, y: endY))
                    path.addLine(to: CGPoint(x: x, y: endY))
                }
            }
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Tracks the pointer over its content in its own state, so a hover
/// change redraws this content only.
private struct HoverTracking<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovered = false

    var body: some View {
        content(hovered).onHover { hovered = $0 }
    }
}

/// A toolbar label that drops its title when the bar is short of room.
private struct CompactLabel: ViewModifier {
    enum Full { case titleAndIcon, titleOnly }

    let compact: Bool
    var full = Full.titleAndIcon

    func body(content: Content) -> some View {
        if compact {
            content.labelStyle(.iconOnly)
        } else if full == .titleOnly {
            content.labelStyle(.titleOnly)
        } else {
            content.labelStyle(.titleAndIcon)
        }
    }
}

/// A line's tags behind one link, so they never make its row taller.
private struct TranscriptTagsLink<Chip: View>: View {
    let tags: [String]
    @ViewBuilder let chip: (String) -> Chip
    @State private var isOpen = false

    var body: some View {
        Button("Tags") { isOpen = true }
            .buttonStyle(.link).font(.caption)
            .help("Show this line's \(tags.count) scene tag\(tags.count == 1 ? "" : "s")")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                FlowLayout(spacing: 6) {
                    ForEach(tags, id: \.self) { chip($0) }
                }
                .padding(12)
                .frame(width: 300, alignment: .leading)
            }
    }
}
