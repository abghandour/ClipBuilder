import AVFoundation
import SwiftUI

/// A compact button (picture, voice name, chevron) that opens the voices in a
/// popover, the way `SourcePickerButton` does for videos. Voices that belong to
/// the speaker lead under Suggested; then come the clones,
/// each with the person it was made from and its date; stock voices follow,
/// each with a drawn face.
struct VoicePickerButton<PersonAvatar: View>: View {
    /// What the control is for: "Voice for Alice Pereira".
    var title: String
    var sections: VoicePickerRules.Sections
    var selection: String
    /// Shown when `selection` is not in `sections`: "Loading voices…".
    var placeholder: String
    /// Under the Cloned heading when there are no clones; nil hides the section.
    var noClonesHint: String?
    /// Lets the popover speak a phrase in a voice before it is chosen; nil hides the play buttons.
    var preview: VoicePreview?
    /// Who a clone can be assigned to; empty hides the assign buttons.
    var people: [(key: String, name: String)] = []
    /// Voice identifier and person key, or nil for nobody.
    var assign: (String, String?) -> Void = { _, _ in }
    var select: (String) -> Void
    /// The face of the person a clone was made from, by person key and size.
    @ViewBuilder var personAvatar: (String, CGFloat) -> PersonAvatar
    @State private var showing = false

    private var current: VoiceChoice? { sections.choice(selection) }

    /// The name alone, unless another voice shares it: then what tells them
    /// apart (a clone's date, "Premium") rides along on the closed control.
    private var currentLabel: String? {
        guard let current else { return nil }
        let caption = current.isCloned ? VoicePickerRules.cloneCaption(current) : current.detail
        let shared = sections.all.filter { $0.title == current.title }.count > 1
        return shared && !caption.isEmpty ? "\(current.title) · \(caption)" : current.title
    }

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            HStack(spacing: Theme.spaceS) {
                if let current {
                    VoiceChoicePicture(choice: current, size: 18, personAvatar: personAvatar)
                } else {
                    Image(systemName: "waveform").foregroundStyle(.secondary)
                }
                Text(currentLabel ?? placeholder)
                    .lineLimit(1).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(current.map { $0.detail.isEmpty ? $0.title : "\($0.title), \($0.detail)" } ?? placeholder)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VoicePickerPopover(latest: sections, selection: selection, noClonesHint: noClonesHint, preview: preview,
                               people: people, assign: assign, select: { id in
                select(id)
                showing = false
            }, personAvatar: personAvatar)
        }
    }
}

/// The scrolling popover. It holds keyboard focus as one control, like a menu:
/// arrows move a highlight through the grid, Return or Space picks it, typing
/// a name jumps to it, Escape closes.
struct VoicePickerPopover<PersonAvatar: View>: View {
    /// The voices as they are now; `sections` keeps the places they opened in.
    var latest: VoicePickerRules.Sections
    var selection: String
    var noClonesHint: String?
    var preview: VoicePreview?
    var people: [(key: String, name: String)]
    var assign: (String, String?) -> Void
    var select: (String) -> Void
    @ViewBuilder var personAvatar: (String, CGFloat) -> PersonAvatar
    @State private var opened: VoicePickerRules.Sections?
    @State private var highlighted: String?
    @State private var typed = ""
    @State private var lastTyped = Date.distantPast
    @State private var player = VoicePreviewPlayer()
    /// The user's own phrase, kept per profile; empty means the standard one.
    @State private var customPhrase = ""
    /// Play says the phrase, which can cost credits, instead of the free sample.
    @State private var saysPhrase = false
    @FocusState private var focused: Bool

    private var sections: VoicePickerRules.Sections { opened.map { latest.keepingPlaces(of: $0) } ?? latest }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VoicePickerList(sections: sections, selection: selection, highlighted: highlighted,
                                    noClonesHint: noClonesHint, loadingPreview: player.loadingID,
                                    playingPreview: player.playingID,
                                    togglePreview: preview == nil ? nil : { togglePreview($0) },
                                    people: people, assign: assign,
                                    select: select, personAvatar: personAvatar)
                        .padding(Theme.spaceL)
                }
                .frame(minHeight: 120, maxHeight: 520)
                .focusable()
                .focusEffectDisabled()
                .focused($focused)
                .onKeyPress(.upArrow) { move(.up, proxy) }
                .onKeyPress(.downArrow) { move(.down, proxy) }
                .onKeyPress(.leftArrow) { move(.left, proxy) }
                .onKeyPress(.rightArrow) { move(.right, proxy) }
                .onKeyPress(.return) { pick() }
                .onKeyPress(.space) { preview == nil ? pick() : listen() }
                .onKeyPress(characters: .alphanumerics) { press in type(press.characters, proxy) }
                .onAppear {
                    highlighted = sections.choice(selection)?.id
                    focused = true
                    // Suggested sits at the top; scrolling to a voice further down would hide it.
                    let hidesSuggested = !sections.suggested.isEmpty && !sections.suggested.contains { $0.id == highlighted }
                    if let highlighted, !hidesSuggested { proxy.scrollTo(highlighted, anchor: .center) }
                }
                .accessibilityLabel("Voices")
            }
            if let preview {
                Divider()
                phraseBar(preview)
            }
        }
        .frame(width: 580)
        // Opened while voices still load, the first ones to arrive set the order.
        .onChange(of: latest, initial: true) { _, now in
            if opened == nil, !now.all.isEmpty { opened = now }
        }
        .onAppear {
            if let key = preview?.phraseKey { customPhrase = UserDefaults.standard.string(forKey: key) ?? "" }
        }
        .onChange(of: customPhrase) { _, phrase in
            guard let key = preview?.phraseKey else { return }
            UserDefaults.standard.set(phrase.isEmpty ? nil : phrase, forKey: key)
        }
        .onDisappear { player.stop() }
    }

    private var hasSamples: Bool { sections.all.contains { ElevenLabsVoices.isElevenLabs($0.id) } }

    /// What the play buttons say, and what a preview costs.
    private func phraseBar(_ preview: VoicePreview) -> some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceS) {
                Image(systemName: "quote.bubble").foregroundStyle(.secondary).accessibilityHidden(true)
                if hasSamples {
                    Toggle("Say my phrase", isOn: $saysPhrase).toggleStyle(.checkbox).lineLimit(1).fixedSize()
                        .help("Off, play is the voice's own sample, which is free")
                }
                TextField("Phrase to hear", text: $customPhrase, prompt: Text(preview.samplePhrase))
                    .textFieldStyle(.roundedBorder)
                    .disabled(hasSamples && !saysPhrase)
                    .accessibilityLabel("Phrase the play buttons speak")
                    .help("Type your own phrase. It is remembered for this profile; leave it empty for the standard one")
                if !customPhrase.isEmpty {
                    Button("Use the standard phrase", systemImage: "arrow.uturn.backward") { customPhrase = "" }
                        .labelStyle(.iconOnly).lineLimit(1).fixedSize()
                        .help("Go back to “\(preview.samplePhrase)”")
                }
            }
            if let error = player.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(VoicePreview.caption(hasSamples: hasSamples, saysPhrase: saysPhrase, note: preview.note))
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Theme.spaceL).padding(.vertical, Theme.spaceM)
    }

    /// The voice's own free sample first. The phrase, which may cost
    /// credits, only when asked for, or for a voice without a sample.
    private func togglePreview(_ id: String) {
        guard let preview else { return }
        highlighted = id
        guard !saysPhrase, ElevenLabsVoices.isElevenLabs(id) else { return sayPhrase(id) }
        player.toggle(id, phrase: VoicePreview.phrase(custom: customPhrase, sample: preview.samplePhrase)) { id, _ in
            guard let url = VoiceSampleCache.sample(of: id, in: try await ElevenLabsVoiceCache.shared.voices()) else {
                throw ScriptError.invalid("This voice has no free sample. Turn on “Say my phrase” to hear it.")
            }
            return try await VoiceSampleCache.download(url)
        }
    }

    private func sayPhrase(_ id: String) {
        guard let preview else { return }
        player.toggle(id, phrase: VoicePreview.phrase(custom: customPhrase, sample: preview.samplePhrase),
                      synthesize: preview.synthesize)
    }

    private func listen() -> KeyPress.Result {
        guard let highlighted else { return .ignored }
        togglePreview(highlighted)
        return .handled
    }

    private func move(_ move: VoicePickerRules.Move, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        if let next = VoicePickerRules.move(move, from: highlighted, in: sections) {
            highlighted = next
            proxy.scrollTo(next)
        }
        return .handled
    }

    private func pick() -> KeyPress.Result {
        guard let highlighted else { return .ignored }
        select(highlighted)
        return .handled
    }

    /// Letters typed within a second of each other build one prefix.
    private func type(_ characters: String, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let now = Date()
        typed = now.timeIntervalSince(lastTyped) < 1 ? typed + characters : characters
        lastTyped = now
        if let match = VoicePickerRules.match(typed: typed, in: sections) {
            highlighted = match
            proxy.scrollTo(match)
        }
        return .handled
    }
}

/// The popover's content: the Suggested, Cloned and Stock sections.
struct VoicePickerList<PersonAvatar: View>: View {
    var sections: VoicePickerRules.Sections
    var selection: String
    /// Where the keyboard is; drawn like a hover.
    var highlighted: String?
    var noClonesHint: String?
    var loadingPreview: String?
    var playingPreview: String?
    /// Nil when voices cannot be previewed here: the cells then have no play button.
    var togglePreview: ((String) -> Void)?
    var people: [(key: String, name: String)] = []
    var assign: (String, String?) -> Void = { _, _ in }
    var select: (String) -> Void
    @ViewBuilder var personAvatar: (String, CGFloat) -> PersonAvatar

    private let columns = [GridItem(.flexible(), spacing: Theme.spaceS, alignment: .top),
                           GridItem(.flexible(), spacing: Theme.spaceS, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceL) {
            if !sections.suggested.isEmpty {
                section("Suggested", count: sections.suggested.count) { grid(sections.suggested, columns: [columns[0]]) }
            }
            if !sections.cloned.isEmpty || (noClonesHint != nil && !sections.suggested.contains(where: \.isCloned)) {
                section("Cloned voices", count: sections.cloned.count) {
                    if sections.cloned.isEmpty, let noClonesHint {
                        Text(noClonesHint).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        grid(sections.cloned, columns: [columns[0]])
                    }
                }
            }
            if !sections.stock.isEmpty {
                section("Stock voices", count: sections.stock.count) { grid(sections.stock) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section(_ title: String, count: Int, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            HStack(spacing: Theme.spaceS) {
                SectionLabel(title)
                if count > 0 {
                    Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func grid(_ choices: [VoiceChoice], columns: [GridItem]? = nil) -> some View {
        LazyVGrid(columns: columns ?? self.columns, alignment: .leading, spacing: Theme.spaceXS) {
            ForEach(choices) { choice in
                VoiceChoiceCell(choice: choice, selected: choice.id == selection, highlighted: choice.id == highlighted,
                                previewState: choice.id == playingPreview ? .playing
                                    : choice.id == loadingPreview ? .loading : .idle,
                                togglePreview: togglePreview.map { toggle in { toggle(choice.id) } },
                                people: people, assign: { assign(choice.id, $0) },
                                action: { select(choice.id) }, personAvatar: personAvatar)
                    .id(choice.id)
            }
        }
    }
}

/// One voice: picture, name, what tells it apart (a clone's date, a stock
/// voice's character), and a play button to hear it.
private struct VoiceChoiceCell<PersonAvatar: View>: View {
    enum PreviewState { case idle, loading, playing }

    let choice: VoiceChoice
    let selected: Bool
    var highlighted = false
    var previewState = PreviewState.idle
    var togglePreview: (() -> Void)?
    var people: [(key: String, name: String)] = []
    var assign: (String?) -> Void = { _ in }
    let action: () -> Void
    @ViewBuilder var personAvatar: (String, CGFloat) -> PersonAvatar
    @State private var hovering = false
    @Environment(AppStore.self) private var store: AppStore?
    /// The person an already assigned clone is about to go to; empty for nobody.
    @State private var moving: String?

    private var caption: String {
        let detail = choice.isCloned ? VoicePickerRules.cloneCaption(choice) : choice.detail
        guard let suggestion = choice.suggestion else { return detail }
        return detail.isEmpty ? suggestion : "\(suggestion) · \(detail)"
    }
    /// Name, caption and use count, for the tooltip and VoiceOver.
    private func described(separator: String) -> String {
        [choice.title, caption, choice.madeInClipBuilder ? "Made in Clip Builder" : "",
         choice.personIsGuess ? "Not sure whose voice this is" : "",
         VoicePickerRules.useDescription(choice) ?? ""].filter { !$0.isEmpty }
            .joined(separator: separator)
    }

    var body: some View {
        HStack(spacing: Theme.spaceXS) {
            Button(action: action) {
                HStack(spacing: Theme.spaceS) {
                    VoiceChoicePicture(choice: choice, size: 36, personAvatar: personAvatar)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(choice.title).lineLimit(1).truncationMode(.tail)
                        if !caption.isEmpty {
                            Text(caption)
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: 0)
                    if let uses = VoicePickerRules.useLabel(choice) {
                        Text(uses)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize()
                    }
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white, Color.accentColor)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(described(separator: ", "))
            .accessibilityValue(selected ? "Selected" : "Not selected")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(described(separator: " · "))
            if choice.isCloned, !people.isEmpty { assignMenu }
            if choice.isCloned, let store { DeleteClonedVoiceButton(store: store, choice: choice) }
            if let togglePreview { playButton(togglePreview) }
        }
        .padding(.leading, Theme.spaceS).padding(.trailing, togglePreview == nil ? Theme.spaceS : Theme.spaceXS)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: Theme.mediaRadius)
                .fill(selected ? AnyShapeStyle(Color.accentColor.opacity(0.18))
                      : hovering || highlighted ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
        }
        .overlay {
            // The keyboard's place needs more than a tint to be found: a ring,
            // solid on the chosen voice, quieter on any other.
            if selected || highlighted {
                RoundedRectangle(cornerRadius: Theme.mediaRadius)
                    .strokeBorder(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary),
                                  lineWidth: highlighted ? 2 : 1.5)
                    .allowsHitTesting(false)
            }
        }
        .onHover { hovering = $0 }
    }

    private var ownerName: String? { people.first { $0.key == choice.personKey }?.name }

    /// Taking a clone from someone asks first.
    private func reassign(to key: String?) {
        if choice.personKey != nil, !choice.personIsGuess, choice.personKey != key { moving = key ?? "" } else { assign(key) }
    }

    /// Says whose voice a clone is.
    private var assignMenu: some View {
        let sure = choice.personKey != nil && !choice.personIsGuess
        return Menu {
            if choice.personIsGuess, let key = choice.personKey, let ownerName {
                Button("Yes, It’s \(ownerName)") { assign(key) }
                Divider()
            }
            ForEach(people, id: \.key) { person in
                Toggle(person.name, isOn: Binding(get: { sure && person.key == choice.personKey },
                                                  set: { if $0 { reassign(to: person.key) } }))
            }
            Divider()
            Button("No One (Keep on ElevenLabs)") { reassign(to: nil) }
        } label: {
            Image(systemName: sure ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.questionmark")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .confirmationDialog(moving == "" ? "Take \(choice.title) away from \(ownerName ?? "its person")?"
                            : "Give \(choice.title) to \(people.first { $0.key == moving }?.name ?? "someone else")?",
                            isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } }), presenting: moving) { key in
            Button(key.isEmpty ? "Unassign" : "Give") { assign(key.isEmpty ? nil : key) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("\(ownerName ?? "Its person") has it now. Their dubs stop using it. It stays on ElevenLabs.")
        }
        .accessibilityLabel("Assign \(choice.title) to a person")
        .help(sure ? "Assigned to \(ownerName ?? "someone"). Click to change" : "Say whose voice this is")
    }

    private func playButton(_ toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            ZStack {
                switch previewState {
                case .idle:
                    Image(systemName: "play.circle").font(.title2)
                        .foregroundStyle(hovering || highlighted ? .primary : .secondary)
                case .loading:
                    ProgressView().controlSize(.small)
                case .playing:
                    Image(systemName: "stop.circle.fill").font(.title2).foregroundStyle(Color.accentColor)
                }
            }
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(previewState == .idle ? "Play \(choice.title)" : "Stop \(choice.title)")
        .help(previewState == .idle ? "Hear \(choice.title) say the phrase below" : "Stop")
    }
}

/// A clone shows the person it was made from, with a "?" when that is a
/// guess or nobody is known; a drawn face is only ever a stock voice.
private struct VoiceChoicePicture<PersonAvatar: View>: View {
    let choice: VoiceChoice
    let size: CGFloat
    @ViewBuilder var personAvatar: (String, CGFloat) -> PersonAvatar

    var body: some View {
        if choice.isCloned {
            Group {
                if let key = choice.personKey {
                    personAvatar(key, size)
                } else {
                    Circle().fill(.quaternary).overlay {
                        Image(systemName: "person.fill").font(.system(size: size * 0.4)).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: size, height: size)
            .overlay(alignment: .topLeading) {
                if choice.madeInClipBuilder {
                    ClipBuilderVoiceMark(size: max(10, size * 0.45))
                        .offset(x: -size * 0.1, y: -size * 0.1)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if choice.personKey == nil || choice.personIsGuess {
                    Image(systemName: "questionmark.circle.fill")
                        .font(.system(size: max(9, size * 0.42)))
                        .symbolRenderingMode(.palette).foregroundStyle(.black, .yellow)
                        .offset(x: size * 0.08, y: size * 0.08)
                }
            }
            .accessibilityHidden(true)
        } else {
            VoiceFaceView(face: choice.face, size: size)
        }
    }
}

/// How a picker speaks a phrase in a voice that has not been chosen yet.
struct VoicePreview {
    /// Spoken when the user has typed no phrase of their own: "Hello from Peace Grappler".
    var samplePhrase: String
    /// Where the user's own phrase is kept, one per profile.
    var phraseKey: String
    /// What a preview costs, when it costs anything.
    var note: String?
    /// Voice identifier and phrase to an audio file.
    var synthesize: @Sendable (String, String) async throws -> URL

    /// Previews are for telling voices apart, not for reading paragraphs.
    static let phraseLimit = 200

    nonisolated static func standardPhrase(brand: String) -> String {
        let brand = brand.trimmingCharacters(in: .whitespacesAndNewlines)
        return brand.isEmpty ? "Hello, this is how I sound." : "Hello from \(brand)"
    }

    /// Under the phrase: what play does now, and what it costs.
    nonisolated static func caption(hasSamples: Bool, saysPhrase: Bool, note: String?) -> String {
        if hasSamples, !saysPhrase { return "Play is the voice's own sample, free. Space plays the highlighted one." }
        return ["Play speaks this phrase in a voice. Space plays the highlighted one.", note].compactMap { $0 }.joined(separator: " ")
    }

    nonisolated static func phraseKey(profileName: String) -> String { "voicePreviewPhrase.\(profileName)" }

    nonisolated static func phrase(custom: String, sample: String) -> String {
        let custom = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        let sample = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        let phrase = !custom.isEmpty ? custom : !sample.isEmpty ? sample : "This is how I sound in your video."
        return String(phrase.prefix(phraseLimit))
    }
}

/// One preview at a time: starting another, or playing the same again, stops the first.
@Observable
final class VoicePreviewPlayer {
    private(set) var loadingID: String?
    private(set) var playingID: String?
    private(set) var error: String?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var task: Task<Void, Never>?

    func toggle(_ id: String, phrase: String, synthesize: @escaping @Sendable (String, String) async throws -> URL) {
        let wasActive = loadingID == id || playingID == id
        stop()
        guard !wasActive else { return }
        error = nil
        loadingID = id
        task = Task {
            do {
                let url = try await synthesize(id, phrase)
                guard !Task.isCancelled else { return }
                let player = try AVAudioPlayer(contentsOf: url)
                self.player = player
                loadingID = nil
                playingID = id
                player.play()
                try await Task.sleep(for: .seconds(player.duration + 0.15))
                guard !Task.isCancelled else { return }
                playingID = nil
                self.player = nil
            } catch {
                guard !Task.isCancelled else { return }
                loadingID = nil
                playingID = nil
                self.error = error.userMessage
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
        loadingID = nil
        playingID = nil
    }
}
