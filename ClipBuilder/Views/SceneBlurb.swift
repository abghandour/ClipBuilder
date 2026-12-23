import SwiftUI

/// What a scene is about, in a line or two: the analysis narrative when a
/// model wrote one (podcast exchanges carry "title — summary"), else the
/// first words of transcript inside the scene.
nonisolated struct SceneBlurb: Sendable, Equatable {
    var title: String?
    var text: String
    /// True when the text is transcript, not a written summary.
    var isExcerpt: Bool

    /// Split "title — summary" into its parts; a narrative without the
    /// dash is all text.
    static func fromNarrative(_ narrative: String) -> SceneBlurb {
        let trimmed = narrative.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: " — "), !trimmed[..<range.lowerBound].isEmpty,
           trimmed[..<range.lowerBound].count <= 80 {
            return SceneBlurb(title: String(trimmed[..<range.lowerBound]),
                              text: String(trimmed[range.upperBound...]), isExcerpt: false)
        }
        return SceneBlurb(title: nil, text: trimmed, isExcerpt: false)
    }

    /// The first `words` words of the transcript rows overlapping the range.
    static func fromTranscript(_ rows: [TranscriptRow], start: Double, end: Double, words: Int = 40) -> SceneBlurb? {
        let inside = rows.filter { !$0.isTranslation && $0.endTime > start && $0.startTime < end }
            .sorted { $0.startTime < $1.startTime }
        let all = inside.flatMap { $0.text.split(whereSeparator: \.isWhitespace) }
        guard !all.isEmpty else { return nil }
        let text = all.prefix(words).joined(separator: " ") + (all.count > words ? "…" : "")
        return SceneBlurb(title: nil, text: text, isExcerpt: true)
    }

    var accessibilityText: String {
        [title, text].compactMap { $0 }.joined(separator: ". ")
    }
}

/// Who is speaking during a transcript line, from the speaker turns: the
/// person named on the turn that overlaps the line most, else the feed the
/// turn was seen in, else the voice cluster.
nonisolated enum TranscriptSpeakers {
    static let unknownLabel = "Unknown"

    /// The user's attribution wins; otherwise the person of the turn that
    /// overlaps the line most, else its feed or voice cluster; nil when no
    /// turn covers the line. `people` names a person the user attributed a
    /// line to who is not in this video's roster.
    /// Turns with roster names filled in for unnamed clusters, computed once
    /// per transcript so each row's label is a lookup (`automaticLabel` still
    /// names a stray unnamed turn on its own).
    static func named(_ turns: [SpeakerTurn], roster: [VideoPersonRecord]) -> [SpeakerTurn] {
        // A non-grid map the resolver named can deliberately leave an
        // unsupported cluster unnamed; roster-order guesses would undo that.
        // Legacy maps with no names at all keep the fallback until the
        // "Name speakers" step re-maps them.
        if turns.allSatisfy({ $0.tile == nil }), turns.contains(where: { $0.personKey != nil }) {
            return turns
        }
        return DubPlanning.namingTurns(turns, roster: roster)
    }

    static func label(for row: TranscriptRow, turns: [SpeakerTurn], roster: [VideoPersonRecord],
                      people: [PersonRecord] = []) -> String? {
        switch row.speaker {
        case .unknown: return unknownLabel
        case .person(let key): return name(forKey: key, roster: roster, people: people)
        case .automatic: return automaticLabel(for: row, turns: turns, roster: roster)
        }
    }

    static func name(forKey key: String, roster: [VideoPersonRecord], people: [PersonRecord]) -> String {
        if let person = roster.first(where: { $0.key == key }) { return person.displayName }
        if let person = people.first(where: { $0.key == key }) { return person.displayName }
        return key
    }

    /// Every turn as a named span, for splitting rows where the speaker
    /// changes mid-row. `turns` should already be named (`named(_:roster:)`).
    static func spans(turns: [SpeakerTurn], roster: [VideoPersonRecord]) -> [TranscriptQATrim.SpeakerSpan] {
        turns.filter { $0.end > $0.start }.map {
            TranscriptQATrim.SpeakerSpan(start: $0.start, end: $0.end, label: turnLabel($0, roster: roster))
        }
    }

    /// The name a named turn shows: the roster person, a leftover "Speaker N", a feed or a cluster.
    static func turnLabel(_ turn: SpeakerTurn, roster: [VideoPersonRecord]) -> String {
        if let key = turn.personKey, let person = roster.first(where: { $0.key == key }) { return person.displayName }
        if let name = turn.personName { return name }
        if let key = turn.personKey { return key.hasPrefix("speaker-") ? DubPlanning.speakerLabel(key) : key }
        if let tile = turn.tile { return "Feed \(tile + 1)" }
        return "Speaker \(turn.cluster + 1)"
    }

    /// What the speaker turns say, ignoring the user's attribution.
    static func automaticLabel(for row: TranscriptRow, turns: [SpeakerTurn], roster: [VideoPersonRecord]) -> String? {
        var best: (turn: SpeakerTurn, overlap: Double)?
        for turn in turns {
            let overlap = min(turn.end, row.endTime) - max(turn.start, row.startTime)
            guard overlap > 0, overlap > (best?.overlap ?? 0) else { continue }
            best = (turn, overlap)
        }
        guard var turn = best?.turn else { return nil }
        if turn.personKey == nil {
            // Turns from a transcription that ran before the people pass carry
            // only a voice cluster and a feed. Name them from the roster the
            // way dubbing does: the longest-talking cluster is the VIP, the
            // rest take the remaining people in talking order.
            let named = Self.named(turns, roster: roster)
            if let match = named.first(where: { $0.cluster == turn.cluster && $0.start == turn.start && $0.end == turn.end }) {
                turn = match
            }
        }
        // Leftover clusters with nobody left on the roster read "Speaker N".
        return turnLabel(turn, roster: roster)
    }

    /// Lines the user attributed to a person that the speaker map does not
    /// agree with: the turn covering the line most names someone else, a
    /// bare tile, or nobody. Until the speakers are mapped again these
    /// lines have taught the tracker nothing.
    static func unlearnedCorrections(rows: [TranscriptRow], turns: [SpeakerTurn]) -> Int {
        rows.count { row in
            guard !row.isTranslation, case .person(let key) = row.speaker else { return false }
            var best: (turn: SpeakerTurn, overlap: Double)?
            for turn in turns {
                let overlap = min(turn.end, row.endTime) - max(turn.start, row.startTime)
                guard overlap > 0, overlap > (best?.overlap ?? 0) else { continue }
                best = (turn, overlap)
            }
            return best?.turn.personKey != key
        }
    }

    /// Lines whose speaker differs between two maps, with the label the
    /// earlier map gave them ("no speaker" where it had none). Lines
    /// attributed by hand never change. Empty when there is no earlier map.
    static func changedLabels(rows: [TranscriptRow], before: [SpeakerTurn], after: [SpeakerTurn],
                              roster: [VideoPersonRecord], people: [PersonRecord] = []) -> [Int64: String] {
        guard !before.isEmpty else { return [:] }
        var result: [Int64: String] = [:]
        for row in rows where !row.isTranslation {
            let old = label(for: row, turns: before, roster: roster, people: people)
            let new = label(for: row, turns: after, roster: roster, people: people)
            if old != new { result[row.id] = old ?? "no speaker" }
        }
        return result
    }

    /// Labels per row, blank where the speaker is the same as on the line
    /// before, so a run of lines reads as one turn.
    static func labels(for rows: [TranscriptRow], turns: [SpeakerTurn], roster: [VideoPersonRecord],
                       people: [PersonRecord] = []) -> [Int64: String] {
        var result: [Int64: String] = [:]
        var previous: String?
        let turns = named(turns, roster: roster)
        for row in rows.sorted(by: { $0.startTime < $1.startTime }) {
            let label = label(for: row, turns: turns, roster: roster, people: people)
            if let label, label != previous { result[row.id] = label }
            if let label { previous = label }
        }
        return result
    }
}

/// Talk footage: a podcast or interview file, or a podcast exchange scene.
extension SceneRecord {
    func isTalk(videoType: VideoType?) -> Bool {
        videoType == .podcast || videoType == .interview || tags.contains { $0.hasPrefix("podcast") }
    }
}

/// Which frame stands for a scene on a card: the middle of the scene, or
/// for talk footage half a second in, cropped to the person speaking then
/// (the scene's stored camera path, framed for a 9:16 card).
extension SceneRecord {
    func posterFrame(videoType: VideoType?) -> (time: Double, window: FreeCropRect?) {
        guard isTalk(videoType: videoType), let path = centerStagePath, path.keyframes.count >= 2 else {
            return ((startTime + endTime) / 2, nil)
        }
        let offset = min(0.5, max(0, duration / 2))
        guard let rect = CenterStageService.interpolated(path.keyframes, at: offset) else {
            return ((startTime + endTime) / 2, nil)
        }
        return (startTime + offset, FreeCropRect(xFrac: rect.x, yFrac: rect.y, wFrac: rect.w, hFrac: rect.h))
    }
}

/// A panel over the lower part of a thumbnail that fades in while the
/// pointer rests on the card, with the scene's title and summary. Apply it
/// first, under every control; the card reports the hover from its
/// outermost layer, because SwiftUI hands hover to the topmost view and
/// the drag handle and buttons sit above the thumbnail.
struct SceneBlurbPanel: ViewModifier {
    @Environment(AppStore.self) private var store
    let scene: SceneRecord
    let hovering: Bool
    @State private var shown = false
    @State private var blurb: SceneBlurb?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if shown, let blurb {
                    VStack(alignment: .leading, spacing: 2) {
                        if let title = blurb.title {
                            Text(title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(2)
                        }
                        Text(blurb.text)
                            .font(.caption2)
                            .lineLimit(blurb.title == nil ? 4 : 3)
                        if blurb.isExcerpt {
                            Text("Transcript")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.top, 10)
                    .padding(.bottom, 34)   // clear of the duration badge and the plus button
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.75), .black.opacity(0.85)],
                                               startPoint: .top, endPoint: .bottom))
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .task(id: hovering) {
                guard hovering else {
                    withAnimation(.easeOut(duration: 0.15)) { shown = false }
                    return
                }
                if blurb == nil { blurb = await store.sceneBlurb(scene) }
                guard blurb != nil else { return }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, hovering else { return }
                withAnimation(.easeIn(duration: 0.15)) { shown = true }
            }
            .accessibilityLabel(Text(blurb?.accessibilityText ?? scene.narrative ?? scene.videoFilename))
    }
}

extension View {
    /// The scene's title and summary over the thumbnail while `hovering`.
    func sceneBlurbPanel(_ scene: SceneRecord, hovering: Bool) -> some View {
        modifier(SceneBlurbPanel(scene: scene, hovering: hovering))
    }
}
