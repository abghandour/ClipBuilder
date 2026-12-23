import SwiftUI

/// Under the transcript's toolbar: each voice nobody on screen owns, to hear
/// and to name as someone in the library or a new person.
struct UnseenVoicesStrip: View {
    let voices: [UnseenVoices.Voice]
    let people: [PersonRecord]
    let playing: Int?
    let onPlay: (UnseenVoices.Voice) -> Void
    let onPick: (UnseenVoices.Voice, PersonRecord?) -> Void
    let onNewPerson: (UnseenVoices.Voice, String) -> Void

    @State private var naming: Int?
    @State private var needsName = false

    var body: some View {
        let unnamed = voices.count { $0.name == nil }
        HStack(spacing: 8) {
            Label(unnamed == 0 ? "Off camera:" : unnamed == 1 ? "1 voice has no name:" : "\(unnamed) voices have no name:",
                  systemImage: "person.wave.2")
                .foregroundStyle(unnamed == 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.orange))
                .fixedSize()
                .help("Heard, but not matched to anyone on screen. Name a voice once and it is recognised in other videos too.")
            ScrollView(.horizontal) {
                HStack(spacing: 8) { ForEach(voices) { chip($0) } }
            }
            .scrollIndicators(.never)
        }
        .font(.caption).lineLimit(1)
    }

    private func chip(_ voice: UnseenVoices.Voice) -> some View {
        HStack(spacing: 2) {
            Button(playing == voice.cluster ? "Stop" : "Hear \(voice.label)",
                   systemImage: playing == voice.cluster ? "stop.fill" : "play.fill") { onPlay(voice) }
                .labelStyle(.iconOnly).buttonStyle(.borderlessHover)
                .help("Hear \(voice.label): its longest line")
            Button {
                needsName = false
                naming = voice.cluster
            } label: {
                Text(voice.name == nil ? "\(voice.label) · \(voice.seconds.timecode) · Name…" : "\(voice.label) · Change…")
            }
            .controlSize(.small).fixedSize()
            .help(voice.name == nil ? "Say who \(voice.label) is: someone in People, or a new person"
                  : "\(voice.label) was matched by voice or named by you. Change who it is.")
            .popover(isPresented: Binding(get: { naming == voice.cluster }, set: { if !$0 { naming = nil } })) {
                VStack(alignment: .leading, spacing: 0) {
                    PersonPickerPopover(people: people, title: "Who is \(voice.label)? Pick someone, or type a new name.",
                                        onPick: { naming = nil; onPick(voice, $0) },
                                        onNewPerson: { typed in
                                            let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                                            guard !name.isEmpty else { needsName = true; return }
                                            naming = nil
                                            onNewPerson(voice, name)
                                        },
                                        onNobody: voice.name == nil ? nil : { naming = nil; onPick(voice, nil) },
                                        nobodyTitle: "Not \(voice.label) (back to Speaker \(voice.cluster + 1))")
                    if needsName {
                        Text("Type the new person's name above first.")
                            .font(.caption).foregroundStyle(.orange)
                            .padding([.horizontal, .bottom], 12)
                    }
                }
            }
        }
    }
}
