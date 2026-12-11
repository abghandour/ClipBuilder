import AppKit
import SwiftUI

/// Where a voice over recorded in the drawing editor belongs: the Express
/// reel's recordings, and the clip the editor was opened from.
struct TelestratorVoice: Equatable {
    var owner: VoiceOverLibrary.Owner
    var videoID: Int64
}

/// Record Voice Over in the drawing editor: the clip plays in real time up to
/// the finished drawing and waits there while the microphone records. The recording joins the
/// reel's Voice Over list, anchored to the clip's first frame.
struct TelestratorVoiceControls: View {
    @Environment(AppStore.self) private var store
    let editor: TelestratorEditor
    let videoURL: URL
    let voice: TelestratorVoice
    /// Source seconds the recording in progress started over.
    @State private var recordStart: Double?
    @State private var voicesRevision = 0
    @State private var voices: [DubSynthesizer.Voice] = []
    @State private var generating = false
    @State private var generateNote: String?

    private var library: VoiceOverLibrary { store.voiceOver }
    private var recording: Bool { editor.playMode == .voice }
    private var clip: ClosedRange<Double> { editor.clipRange ?? editor.drawing.time...editor.footageEnd }
    private var takes: [VoiceTake] {
        guard library.owner == voice.owner else { return [] }
        return library.takes.filter { $0.videoID == voice.videoID && clip.contains($0.sourceTime) }
    }
    private var spokenLanguage: String {
        ProjectLanguageResolver.resolve(project: nil, profile: store.activeProfile).spoken.first ?? ""
    }
    private var blocked: String? {
        switch library.recorder.access {
        case .unavailable: return "This build cannot use the microphone: it has no microphone permission text."
        case .denied: return "Clip Builder is not allowed to use the microphone. Allow it in System Settings › Privacy & Security › Microphone."
        default: break
        }
        if editor.drawing.figures.isEmpty { return "Draw a figure first: the recording plays over the clip with the drawing in it." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button { if recording { stop() } else { begin() } } label: {
                    Label(recording ? "Stop Recording \(WizardPreviewClips.clock(library.recorder.elapsed))" : "Record Voice Over",
                          systemImage: recording ? "stop.fill" : "mic.fill")
                        .monospacedDigit().lineLimit(1).fixedSize()
                        .foregroundStyle(recording ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
                }
                .disabled(!recording && (blocked != nil || !editor.ready || editor.isDragging || editor.isPlaying
                                         || library.owner != voice.owner || store.database == nil))
                .help("Plays this clip in real time with the drawing in it and records your voice over it. A recording is saved as it is made, also if you cancel the drawing.")
                LevelMeter(level: library.recorder.isRecording ? library.recorder.level : 0)
                Text(blocked ?? (recording ? "Talk over the clip. The picture waits on the drawing until you press Stop, and the drawing stays that long in the reel."
                                 : "Plays the clip and waits on the drawing while you talk."))
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if library.recorder.access == .denied {
                    Button("Open Microphone Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .lineLimit(1).fixedSize()
                }
            }
            generateRow
            if let message = library.message {
                Text(message).font(.callout).foregroundStyle(.orange)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(takes) { take in
                HStack(spacing: 8) {
                    Button(library.auditioning == take.id ? "Stop" : "Listen",
                           systemImage: library.auditioning == take.id ? "stop.fill" : "play.fill") {
                        if let database = store.database { library.toggleAudition(take, database: database) }
                    }
                    .labelStyle(.iconOnly)
                    .help(library.auditioning == take.id ? "Stop this recording" : "Listen to this recording")
                    Text(String(format: "%.1f s", take.duration))
                        .monospacedDigit().lineLimit(1).fixedSize()
                    if TelestrationVoice.isGenerated(take) {
                        Image(systemName: "waveform").foregroundStyle(.secondary)
                            .help("Generated from the script")
                            .accessibilityLabel("Generated voice")
                    }
                    Text(take.state == .pending ? "Writing its caption…" : take.text.isEmpty ? "No words heard" : take.text)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    if TelestrationVoice.isStale(take, drawing: TelestrationScript.tidied(editor.drawing)) {
                        Text("Script changed").font(.caption).foregroundStyle(.orange).lineLimit(1).fixedSize()
                            .help("This sentence is no longer in the script. Generate Voice says the script as it is now.")
                    }
                    Spacer(minLength: 0)
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        if let database = store.database { library.delete(take, database: database) }
                    }
                    .labelStyle(.iconOnly)
                    .help("Delete this recording")
                }
                .disabled(recording || generating)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ElevenLabsVoices.settingsChanged)) { _ in voicesRevision += 1 }
        .task(id: voicesRevision) {
            let language = spokenLanguage
            var found = DubSynthesizer.installedVoices(language: language.isEmpty ? nil : language)
            found += await SiriDubVoices.readyVoices()
            found += await DubLanguageChoices.voices(engine: .elevenLabs, language: language.isEmpty ? DubLanguageChoices.defaultLanguage : language)
            guard !Task.isCancelled else { return }
            voices = found
        }
        .task(id: voice) {
            library.recorder.refreshAccess()
            await library.load(voice.owner, database: store.database, language: spokenLanguage, ai: store.ai)
        }
        .onDisappear {
            // Closed mid-recording: nothing is kept.
            if recordStart != nil { library.cancelRecording() }
            recordStart = nil
            library.stopAudition()
        }
    }

    private var commentaryVoice: String { store.editingDefaults.commentaryVoice ?? "" }
    private var hasScript: Bool { TelestrationScript.hasScript(TelestrationScript.tidied(editor.drawing)) }

    /// Says the script written in the Commentary card, in the profile's
    /// commentary voice, as takes inside this pause.
    private var generateRow: some View {
        HStack(spacing: 10) {
            Button { generate() } label: {
                Label(generating ? "Generating…" : "Generate Voice", systemImage: "waveform.badge.plus")
                    .lineLimit(1).fixedSize()
            }
            .disabled(generating || recording || !hasScript || commentaryVoice.isEmpty || editor.drawing.figures.isEmpty
                      || editor.drawing.motion != nil || library.owner != voice.owner || store.database == nil)
            .help(editor.drawing.motion != nil
                  ? "A generated voice needs a paused picture: set Picture while drawing to Paused"
                  : "Says the script in the Commentary card and times the figures and the pause to the voice. Stop is in the status bar.")
            VoicePickerButton(
                title: "Commentary voice",
                sections: VoicePickerRules.sections(voices: voices, clones: store.editingDefaults.clonedVoices ?? [:],
                                                    people: store.voicePeople, owners: store.editingDefaults.voiceOwners ?? [:]),
                selection: commentaryVoice,
                placeholder: voices.isEmpty ? "Loading voices…" : commentaryVoice.isEmpty ? "Choose a voice" : "Voice not available",
                noClonesHint: nil,
                preview: VoicePreview(samplePhrase: VoicePreview.standardPhrase(brand: store.activeProfile.brandName),
                                      phraseKey: VoicePreview.phraseKey(profileName: store.activeProfile.profileName),
                                      note: voices.contains { ElevenLabsVoices.isElevenLabs($0.identifier) }
                                          ? "ElevenLabs voices use credits for a phrase they have not said yet." : nil,
                                      synthesize: { voice, phrase in
                                          try await DubSynthesizer.shared.synthesize(text: phrase, voice: voice, rate: 1)
                                      }),
                people: store.assignablePeople, assign: { store.assignVoice($0, to: $1) },
                select: { store.setCommentaryVoice($0) }
            ) { personKey, size in
                if let person = store.people.first(where: { $0.key == personKey }) {
                    PersonFaceAvatar(person: person, size: size).environment(store)
                }
            }
            .frame(minWidth: 150, maxWidth: 240, alignment: .leading)
            .disabled(generating)
            .help("The voice that says commentary in this profile")
            Text(generateNote ?? (hasScript ? "Said over silence inside the pause. Save the drawing to keep its new timing."
                                  : "Write the sentences in the Commentary card first."))
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func generate() {
        guard !generating, hasScript, !commentaryVoice.isEmpty else { return }
        generating = true
        generateNote = nil
        let drawing = TelestrationScript.tidied(editor.drawing)
        let voiceID = commentaryVoice, language = spokenLanguage
        Task {
            defer { generating = false }
            do {
                let made = try await store.generateDrawingVoice(drawing, voice: voice, voiceID: voiceID, language: language)
                // The script may have been edited meanwhile: the timing is taken only for the script that was said.
                if TelestrationScript.tidied(editor.drawing) == drawing {
                    editor.remember()
                    editor.drawing = made.drawing
                }
                generateNote = made.failed > 0
                    ? "\(made.failed) sentence(s) could not be said and have no voice. Save the drawing to keep its new timing."
                    : "Voice added. Save the drawing to keep its new timing."
            } catch is CancellationError {
                generateNote = "Stopped; the voice was not changed."
            } catch {
                generateNote = "The voice was not made: \(error.userMessage)"
            }
        }
    }

    private func begin() {
        guard let database = store.database, blocked == nil else { return }
        let library = library
        let start = clip.lowerBound
        editor.play(url: videoURL, mode: .voice, ready: {
            // The picture is in place: the microphone starts with the clock.
            guard await library.beginRecording(database: database) else { return false }
            // Stopped while the system asked for the microphone: nothing to record.
            guard !Task.isCancelled else { library.cancelRecording(); return false }
            recordStart = start
            return true
        }, ended: { finish() })
    }

    private func stop() {
        editor.stopRecordingPlayback()
        finish()
    }

    /// Keeps the recording, anchored to the clip's first frame so it follows
    /// that footage in the reel.
    private func finish() {
        guard let start = recordStart, let database = store.database else {
            library.cancelRecording()
            recordStart = nil
            return
        }
        recordStart = nil
        library.finishRecording(anchor: (videoID: voice.videoID, sourceTime: start, holdOffset: nil, occurrence: 0),
                                reelTime: 0, language: spokenLanguage, captionLanguage: nil,
                                ai: store.ai, database: database)
    }
}
