import SwiftUI

/// Under the reel's passages: the others the AI found for the chosen mood,
/// each to hear, see in the transcript, or add. Find More asks the AI.
struct NanoFoundList: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if let found = store.nanoFoundPassages {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.spaceS) {
                    Text(title(found.mood, total: found.total, others: found.others.count))
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button("Find More", systemImage: "sparkles") { store.nanoSuggestPassages(askAI: true) }
                        .font(.caption).buttonStyle(.borderlessHover)
                        .lineLimit(1).fixedSize()
                        .disabled(store.nanoIsSuggesting || store.nano.draftKey == nil)
                        .help("Ask the AI for more \(found.mood.label) passages. They are added here; your reel stays as it is.")
                }
                .padding(.top, Theme.spaceS)
                ForEach(found.others, id: \.self) { row($0) }
            }
            .padding(.bottom, Theme.spaceS)
        }
    }

    private func title(_ mood: NanoMood, total: Int, others: Int) -> String {
        if others == 0 { return "All \(total) found are in your reel · \(mood.label)" }
        return others == total ? "\(total) found · \(mood.label)" : "\(others) more · \(mood.label)"
    }

    private func row(_ range: ClosedRange<Double>) -> some View {
        let nano = store.nano
        let range = TranscriptQATrim.clamped(range, limits: nano.limits)
        let name = NanoPlan.label(NanoClip(start: range.lowerBound, end: range.upperBound), words: nano.words, number: 1)
        let playing = nano.playback.isPlaying && nano.playback.stopTime == range.upperBound
        return HStack(spacing: Theme.spaceS) {
            Button(playing ? "Stop" : "Play", systemImage: playing ? "stop.fill" : "play.fill") {
                store.nanoStopReelPlay()
                if !playing { nano.playback.play(from: range.lowerBound, until: range.upperBound, alwaysStop: true) }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderlessHover)
            .help(playing ? "Stop" : "Hear it: \(range.lowerBound.timecode) – \(range.upperBound.timecode)")
            Text(name).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Text((range.upperBound - range.lowerBound).timecode)
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            Button("Add to reel", systemImage: "plus") { store.nanoAdd(range) }
                .labelStyle(.iconOnly).buttonStyle(.borderlessHover)
                .help("Add it to the end of your reel")
        }
        .frame(height: 26)
        .padding(.horizontal, Theme.spaceXS)
        .background(nano.wordRange == range ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture {
            store.nanoStopReelPlay()
            store.nanoSelectWords(range)
            nano.jump += 1
        }
        .help("Click to see it in the transcript")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}
