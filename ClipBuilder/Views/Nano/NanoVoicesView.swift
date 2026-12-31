import SwiftUI

/// Step 4, beside a dub's picture: its lines with a play button each, the
/// ones worth a second listen marked, and Make Voices while some have no
/// voice (docs/Better-Dubs-Plan.md, part 4).
struct NanoVoicesList: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let language: String
    let playback: NanoRoughCutPlayback

    var body: some View {
        let nano = store.nano
        let listing = store.nanoShownVoices(language, video: video)
        let clips = nano.reading(language).clips
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            header(listing)
            if case .failed(let message)? = store.nanoVoicesJob(language, video: video)?.status, listing?.isReady != true {
                Text("The voices could not be made: \(message)").font(.caption).foregroundStyle(.orange).lineLimit(3).help(message)
            }
            if let listing {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: Theme.spaceS) {
                            ForEach(Array(nano.reading(language).entries.enumerated()), id: \.element.id) { index, entry in
                                let lines = listing.lines.filter { $0.passage == entry.id }
                                if let clip = clips.first(where: { $0.id == entry.id }), !lines.isEmpty {
                                    passage(index + 1, clip: clip, lines: lines)
                                    ForEach(lines) { line in
                                        NanoVoiceLine(video: video, language: language, line: line, playback: playback)
                                            .id(line.id)
                                    }
                                }
                            }
                        }
                        .padding(.trailing, Theme.spaceS)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: nano.selectedLineID) { _, id in
                        if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                    }
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func passage(_ number: Int, clip: NanoClip, lines: [NanoVoices.Line]) -> some View {
        var known: Set<String> = []
        let speakers = lines.map(\.speaker).filter { known.insert($0).inserted }
        return HStack(spacing: Theme.spaceS) {
            Text("\(number)").font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(.black)
                .frame(minWidth: 18, minHeight: 18)
                .background(RangeReviewPalette.bar(RangeReviewPalette.slot(number - 1, family: .transcript)),
                            in: RoundedRectangle(cornerRadius: 4))
            Text("\(speakers.joined(separator: ", ")) · \(clip.duration.formatted(.number.precision(.fractionLength(1)))) s")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
        .padding(.top, number == 1 ? 0 : Theme.spaceXS)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Passage \(number), \(speakers.joined(separator: ", "))")
    }

    @ViewBuilder
    private func header(_ listing: NanoVoices.Listing?) -> some View {
        let job = store.nanoVoicesJob(language, video: video)
        HStack(spacing: Theme.spaceS) {
            Text("Lines").font(.headline).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            if let job, job.status == .running {
                ProgressView().controlSize(.small)
                Text(job.statusLine.isEmpty ? "Making the voices…" : job.statusLine)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Button("Stop") { store.jobs.cancel(job.id) }.controlSize(.small).fixedSize()
            } else if store.nanoIsChecking(language) {
                ProgressView().controlSize(.small)
                Text("Preparing the words…").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            } else if let listing, listing.missing > 0 {
                let some = listing.missing < listing.lines.count
                let title = some ? "Make \(listing.missing) Voice\(listing.missing == 1 ? "" : "s")" : "Make Voices"
                Button { store.nanoMakeVoices(language, video: video) } label: {
                    Text(listing.credits > 0 ? "\(title) · \(NanoVoices.credits(listing.credits))" : title).lineLimit(1).fixedSize()
                }
                .help(listing.credits > 0 ? "Make the \(name) voices now and hear them here, before paying for lip sync. Generate uses the same voices."
                      : "Make the \(name) voices now and hear them here. They are free, and Generate uses the same ones.")
            } else if let listing, listing.isReady {
                if listing.problems > 0 {
                    Text("\(listing.problems) line\(listing.problems == 1 ? "" : "s") to look at").foregroundStyle(.orange)
                        .font(.callout).lineLimit(1).fixedSize()
                } else {
                    Label("Voices ready", systemImage: "checkmark").foregroundStyle(.green).font(.callout).lineLimit(1).fixedSize()
                }
            }
        }
        // As tall with a button as without: the lines below stay put.
        .frame(minHeight: 24)
    }

    private var name: String { DubLanguageChoices.languageName(language) }
}

/// One line of the dub: play it, read what is wrong with it, and change its
/// words or have it said again.
private struct NanoVoiceLine: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let language: String
    let line: NanoVoices.Line
    let playback: NanoRoughCutPlayback

    var body: some View {
        let nano = store.nano
        let selected = nano.selectedLineID == line.id
        let playing = playback.playingLineID == line.id
        let busy = store.nanoIsSayingAgain(line, language: language)
        // Open until saved or cancelled, whichever line is picked meanwhile.
        let draft = nano.wordsDraft.flatMap { draft in
            draft.language == language && draft.passage == line.passage && (draft.lineID ?? line.id) == line.id && draft.lines.first?.id == line.words?.id && draft.lines.count == 1 ? draft : nil
        }
        HStack(alignment: .top, spacing: Theme.spaceS) {
            Button {
                nano.selectedLineID = line.id
                if playing { playback.pause() } else if let voice = line.voice {
                    playback.play(voice, id: line.id, overPicture: nano.roughCutShown && store.nanoRoughCutURL != nil)
                }
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.caption)
                    .frame(width: 22, height: 22)
                    .background(playing ? Color.accentColor : Color.primary.opacity(0.1), in: Circle())
                    .foregroundStyle(playing ? Color.white : Color.primary)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(line.voice == nil)
            .opacity(line.voice == nil ? 0.35 : 1)
            .help(line.voice == nil ? "No voice yet" : playing ? "Pause" : "Hear this line")
            .accessibilityLabel(playing ? "Pause" : "Play line")
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                if let draft {
                    NanoWordsEditor(draft: draft, note: note) { store.nanoSaveLine(language, video: video) }
                } else {
                    Text(line.text).font(.callout).foregroundStyle(line.isTranslated ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .opacity(busy ? 0.3 : 1)
                    if !line.isTranslated {
                        Text("Not translated yet. Make Voices does that first.").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !line.tags.isEmpty {
                        Label(line.tags.formatted(.list(type: .and)), systemImage: "theatermasks").font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                            .help("How the voice is told to say it. Never shown in captions.")
                    }
                    if let problem = line.problem {
                        Text(NanoVoices.message(problem, speaker: line.speaker)).font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let failure = store.nanoSayAgainProblem(line, language: language) {
                        Text("Could not say it again: \(failure)").font(.caption).foregroundStyle(.orange)
                            .lineLimit(3).help(failure)
                    }
                    if selected { actions(busy: busy) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Theme.spaceXS) {
                Text(NanoPassagePick.clock(ReelSpeed.map(line.start, store.nanoSpeedPieces(language, video: video)))).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                Group {
                    if busy {
                        ProgressView().controlSize(.mini).accessibilityLabel("Saying it again")
                    } else if line.problem != nil {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityLabel("Worth a listen")
                    } else if line.voice != nil {
                        Image(systemName: "checkmark").foregroundStyle(.green).accessibilityLabel("Voice ready")
                    }
                }
                .font(.caption).frame(width: 16)
            }
            .padding(.top, 3)
        }
        .padding(Theme.spaceS)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5)
        }
        .contentShape(Rectangle())
        .onTapGesture { nano.selectedLineID = line.id }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Select") { nano.selectedLineID = line.id }
    }

    /// What a new voice costs besides itself.
    private var note: String {
        guard store.nanoLipSyncIsPaid(line.passage, language: language),
              let clip = store.nano.reading(language).clips.first(where: { $0.id == line.passage }) else {
            return store.dubEngine == .elevenLabs ? "New words need a new voice for this line, paid with your credits."
                : "The new words are said again right away, free."
        }
        let price = LipSync.estimateLabel(seconds: clip.duration, model: LipSync.model(store.settings.ai.lipSync?.model))
        return "This passage is lip-synced already. A new voice means paying \(price) for it again."
    }

    @ViewBuilder
    private func actions(busy: Bool) -> some View {
        let again = line.credits > 0 && line.voice.map { ElevenLabsVoices.isElevenLabs($0.voice) } == true
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.spaceS) { buttons(again: again) }
            VStack(alignment: .leading, spacing: Theme.spaceXS) { buttons(again: again) }
        }
        .controlSize(.small)
        .disabled(busy)
        if line.readings.count > 1, let index = line.reading {
            HStack(spacing: Theme.spaceXS) {
                step(-1, from: index, "chevron.left", "The voice before")
                Text("Voice \(index + 1) of \(line.readings.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
                step(1, from: index, "chevron.right", "The next voice")
            }
            .disabled(busy)
            .help("Every voice made for these words is kept. Going back is free.")
        }
        if store.nanoLipSyncIsPaid(line.passage, language: language) {
            Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func buttons(again: Bool) -> some View {
        if line.words != nil {
            Button("Edit Words") { store.nanoEditLine(line, language: language, video: video) }.lineLimit(1).fixedSize()
                .help("Change what the dub says here")
        }
        if again {
            Button("Say Again · \(NanoVoices.credits(line.credits))") {
                playback.pause()
                store.nanoSayAgain(line, language: language)
            }
            .lineLimit(1).fixedSize()
            .help("Have the same words said once more. The voice it has now is kept.")
        }
    }

    private func step(_ by: Int, from index: Int, _ icon: String, _ label: String) -> some View {
        Button(label, systemImage: icon) {
            playback.pause()
            store.nanoUseVoice(line.readings[index + by])
        }
        .labelStyle(.iconOnly).buttonStyle(.borderlessHover).controlSize(.small)
        .disabled(!line.readings.indices.contains(index + by))
    }
}

/// Under a dub's picture: Play (over a quick rough cut), the dub or the
/// original, the speed, and back to the still.
struct NanoDubBar: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let language: String
    let playback: NanoRoughCutPlayback
    @AppStorage(PlaybackSpeed.key) private var speed = 1.0

    var body: some View {
        let nano = store.nano
        let listing = store.nanoShownVoices(language, video: video)
        let hasVoices = listing?.heard.isEmpty == false
        let job = store.nanoRoughCutJob
        let making = job?.status == .running
        let url = store.nanoRoughCutURL
        let shown = nano.roughCutShown && url != nil
        // The player may still hold another dub, or this one's earlier voices.
        let isLoaded = url.map {
            playback.source == .init(url: $0, dub: listing?.heard ?? [], keepsRoom: hasVoices && store.nanoKeepsRoom(video),
                                     pieces: store.nanoSpeedPieces(language, video: video))
        } ?? false
        VStack(spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceS) {
                if making {
                    ProgressView().controlSize(.small)
                    Text("Making the picture…").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        .help(job?.statusLine ?? "")
                    Spacer(minLength: 0)
                    Button("Stop") {
                        if let job { store.jobs.cancel(job.id) }
                        playback.playWhenLoaded = false
                    }
                    .controlSize(.small).fixedSize()
                } else {
                    let playing = playback.isPlaying && shown && playback.playingLineID == nil
                    Button(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") {
                        if playing {
                            playback.pause()
                            playback.playWhenLoaded = false
                        } else if shown, isLoaded {
                            playback.play()
                        } else if isLoaded {
                            store.nano.roughCutShown = true
                            playback.play()
                        } else if shown, !playback.isLoading {
                            // It could not be put together: tried once more.
                            playback.retry()
                        } else {
                            playback.playWhenLoaded = store.nanoPlayRoughCut()
                        }
                    }
                    .labelStyle(.iconOnly).fixedSize()
                    .disabled(nano.draft.clips.isEmpty || store.isWizardBatchJobRunning(projectID: store.activeProjectID))
                    .help(shown ? "Play the reel" : "Make a quick rough cut and play it here with the dub")
                    Picker("Sound", selection: Binding(get: { hasVoices && playback.hearsDub }, set: { playback.hearsDub = $0 })) {
                        Text("Dub").tag(true)
                        Text("Original").tag(false)
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                    .disabled(!hasVoices)
                    .help(hasVoices ? "Hear the dub or the original" : "Make the voices to hear the dub")
                    Spacer(minLength: 0)
                    if shown {
                        PlaybackSpeedControl(rate: $speed).fixedSize()
                        Button("Still") {
                            playback.pause()
                            playback.playWhenLoaded = false
                            store.nano.roughCutShown = false
                        }
                        .controlSize(.small).lineLimit(1).fixedSize()
                        .help("Back to the still with the recipe on")
                    }
                }
            }
            if shown {
                HStack(spacing: Theme.spaceS) {
                    Text(playback.time.timecode)
                    Slider(value: Binding(get: { playback.time }, set: { playback.seek(to: $0) }), in: 0...max(0.1, playback.duration))
                        .controlSize(.small).accessibilityLabel("Playhead")
                    Text(playback.duration.timecode)
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(note(job, shown: shown, hasVoices: hasVoices, missing: listing?.missing ?? 0))
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
        }
        .onChange(of: speed) { _, new in playback.setSpeed(new) }
        // Stopped or failed: nothing will load, so nothing waits to play.
        .onChange(of: making) { _, now in
            if !now, store.nanoRoughCutURL == nil { playback.playWhenLoaded = false }
        }
        .onChange(of: url) { _, new in
            if new == nil { playback.tearDown() }
        }
    }

    private func note(_ job: AppJob?, shown: Bool, hasVoices: Bool, missing: Int) -> String {
        if let problem = playback.problem { return problem }
        if case .failed(let message)? = job?.status { return "Could not make the picture: \(message)" }
        guard hasVoices else { return "Make the voices to hear the dub here." }
        if missing > 0 { return "\(missing) line\(missing == 1 ? " has" : "s have") no voice yet." }
        return shown ? "Plain framing. The mouth matches after lip sync." : "Play makes a quick rough cut and plays the dub over it."
    }
}
