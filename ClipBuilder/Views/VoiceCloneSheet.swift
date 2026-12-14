import SwiftUI

/// Clone a person's voice from clips the user can see and hear: every clean
/// stretch of them alone, grouped by video, the app's pick ticked. What is
/// ticked is exactly what goes to ElevenLabs. Reading the clips is a database
/// read; the clone itself runs as a background job after the sheet closes.
struct VoiceCloneSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: AppStore
    let personKey: String
    let name: String
    /// The video to take their speech from first.
    var preferredVideoID: Int64?
    /// The ElevenLabs voice id to replace, chosen from a voice's ••• menu.
    var replaceID: String?

    @State private var listing: VoiceCloneWork.Listing?
    @State private var loadError: String?
    @State private var ticked: Set<String> = []
    @State private var openVideos: Set<Int64> = []
    @State private var expandedVideos: Set<Int64> = []
    @State private var player = ReelClipAudioPlayer()
    /// Clip Builder clones of this person on the account, newest first.
    @State private var replaceable: [(id: String, title: String)] = []
    /// nil: a new clone; else the voice id the new clone replaces.
    @State private var replacing: String?
    @State private var voiceName = ""
    @State private var removeNoise = false
    /// The noise box was set by hand: suggestions no longer change it.
    @State private var removeNoiseEdited = false
    /// Bumped when new sound measurements arrive; reloads cancel with the sheet.
    @State private var reloadRevision = 0
    @State private var loaded = false
    @State private var reloadAfterLoad = false
    @State private var permission = false
    /// The ticks were changed: the sheet's own cut replaces the app's pick.
    @State private var edited = false
    /// The account's voices were read (or failed to be): until then the
    /// clone to replace is unknown.
    @State private var voicesLoaded = false
    @State private var voicesError: String?

    private static let shownClips = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(Theme.spaceL)
            Divider()
            if let listing {
                meter(listing).padding(.horizontal, Theme.spaceL).padding(.vertical, Theme.spaceM)
                Divider()
                clipList(listing)
                Divider()
                options(listing).padding(Theme.spaceL)
            } else if let loadError {
                Label(loadError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).padding(Theme.spaceL)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ProgressView("Finding \(name) speaking alone…")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
            Divider()
            footer.padding(Theme.spaceL)
        }
        .frame(width: 640)
        .environment(store)
        .task { await load() }
        .task(id: reloadRevision) {
            guard reloadRevision > 0 else { return }
            await reloadListing()
        }
        .onReceive(NotificationCenter.default.publisher(for: VoiceAudioQuality.measuredNotification)) { _ in
            // A measurement during the first load is read once it is done.
            if loaded { reloadRevision += 1 } else { reloadAfterLoad = true }
        }
        .onDisappear { player.stop() }
    }

    // MARK: Header and meter

    private var header: some View {
        HStack(spacing: Theme.spaceM) {
            if let person = store.people.first(where: { $0.key == personKey }) {
                PersonFaceAvatar(person: person, size: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Clone \(name)'s voice").font(.headline)
                Text("Pick clean speech of \(firstName) alone. What is ticked is exactly what goes to ElevenLabs.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var firstName: String { name.split(separator: " ").first.map(String.init) ?? name }

    /// The ticked clips in list order: best video first, the best clips first,
    /// so the two-minute cut drops the weakest.
    private func pickedClips(_ listing: VoiceCloneWork.Listing) -> [VoiceCloneSampler.Clip] {
        listing.candidates.videos.flatMap { video in video.clips.filter { ticked.contains($0.id) } }
    }

    /// What goes to ElevenLabs: the app's own pick until the ticks are
    /// changed, then the ticked clips cut to two minutes. In video order, then
    /// time order, so the joins follow the speech.
    private func selection(_ listing: VoiceCloneWork.Listing) -> VoiceCloneSampler.Selection {
        let picked = edited ? VoiceCloneSampler.selection(from: pickedClips(listing), name: name) : listing.candidates.selection
        let order = Dictionary(uniqueKeysWithValues: listing.candidates.videos.enumerated().map { ($1.videoID, $0) })
        return VoiceCloneSampler.Selection(ranges: picked.ranges.sorted {
            $0.videoID == $1.videoID ? $0.start < $1.start : (order[$0.videoID] ?? 0) < (order[$1.videoID] ?? 0)
        }, reason: picked.reason)
    }

    /// The seconds of each clip that are sent, by clip id.
    private func sentSeconds(_ selection: VoiceCloneSampler.Selection) -> [String: Double] {
        Dictionary(selection.ranges.map { ("\($0.videoID)|\($0.start)", $0.duration) }, uniquingKeysWith: +)
    }

    /// The clips that are sent, whole or in part.
    private func sentClips(_ listing: VoiceCloneWork.Listing) -> [VoiceCloneSampler.Clip] {
        let sent = sentSeconds(selection(listing))
        return listing.candidates.videos.flatMap(\.clips).filter { (sent[$0.id] ?? 0) > 0 }
    }

    private func setTicked(_ ids: [String], _ on: Bool) {
        if on { ticked.formUnion(ids) } else { ticked.subtract(ids) }
        edited = true
    }

    private func meter(_ listing: VoiceCloneWork.Listing) -> some View {
        let selection = selection(listing)
        let seconds = selection.seconds
        let videos = Set(selection.ranges.map(\.videoID)).count
        let enough = seconds >= VoiceCloneSampler.minimum
        let status = !enough ? "Need at least \(Int(VoiceCloneSampler.minimum)) s"
            : videos > 1 ? "From \(videos) videos" : seconds >= 60 ? "Good, from one video" : "Enough, more is better"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.spaceS) {
                Image(systemName: enough ? "checkmark" : "exclamationmark.triangle.fill")
                    .foregroundStyle(enough ? .green : .orange)
                Text(Self.duration(seconds)).font(.title3.weight(.semibold)).monospacedDigit()
                Text("of 2 min · \(status)").foregroundStyle(.secondary)
                Spacer(minLength: Theme.spaceS)
                Button {
                    player.toggleAll(playItems(selection, listing))
                } label: {
                    Label(player.playsAll ? "Stop" : "Hear Selection", systemImage: player.playsAll ? "stop.fill" : "play.fill")
                }
                .disabled(selection.ranges.isEmpty && !player.playsAll)
                Button("Reset") { resetPicks(listing) }
                    .buttonStyle(.borderlessHover)
                    .help("Tick the app's pick again")
            }
            .lineLimit(1).fixedSize(horizontal: false, vertical: true)
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(enough ? Color.green : Color.orange)
                        .frame(width: width * min(1, seconds / VoiceCloneSampler.target))
                    ForEach([VoiceCloneSampler.minimum, 60], id: \.self) { mark in
                        Rectangle().fill(.secondary).frame(width: 1, height: 12)
                            .offset(x: width * mark / VoiceCloneSampler.target)
                    }
                }
            }
            .frame(height: 8)
            .accessibilityElement()
            .accessibilityLabel("\(Self.duration(seconds)) picked of 2 minutes")
            HStack {
                Text("10 s minimum")
                Spacer()
                Text("1 min")
                Spacer()
                Text("2 min")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Clips

    private func clipList(_ listing: VoiceCloneWork.Listing) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                if listing.candidates.videos.isEmpty {
                    Text("No clean speech of \(name) alone on this Mac yet. Analyze their footage, or give them lines in a transcript.")
                        .foregroundStyle(.secondary).padding(.vertical, Theme.spaceL)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(listing.candidates.videos.enumerated()), id: \.element.id) { index, video in
                    videoGroup(video, best: index == 0, listing: listing)
                }
                if !listing.unmeasured.isEmpty {
                    HStack(spacing: Theme.spaceS) {
                        Label(listing.unmeasured.count == 1
                              ? "The sound of 1 video is not measured yet, so its clips are ranked without noise or music."
                              : "The sound of \(listing.unmeasured.count) videos is not measured yet, so their clips are ranked without noise or music.",
                              systemImage: "waveform.badge.magnifyingglass")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Theme.spaceS)
                        if store.isMeasuringVoiceQuality(personKey: personKey) {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Measure Audio") {
                                store.measureVoiceQuality(videoIDs: listing.unmeasured, personKey: personKey)
                            }
                            .controlSize(.small).lineLimit(1).fixedSize()
                            .help("Measures noise, music and crowd in the background; follow it in the status row")
                        }
                    }
                }
                if !listing.driveOnly.isEmpty {
                    Label(listing.driveOnly.count == 1
                          ? "1 more video with \(firstName) is on Google Drive only. Download it in Sources to use it."
                          : "\(listing.driveOnly.count) more videos with \(firstName) are on Google Drive only. Download them in Sources to use them.",
                          systemImage: "icloud")
                        .font(.caption).foregroundStyle(.secondary)
                        .help(listing.driveOnly.joined(separator: "\n"))
                }
            }
            .padding(Theme.spaceM)
        }
        .frame(minHeight: 220, maxHeight: 440)
    }

    private func videoGroup(_ video: VoiceCloneSampler.VideoClips, best: Bool, listing: VoiceCloneWork.Listing) -> some View {
        let record = listing.videos[video.videoID]
        let open = openVideos.contains(video.videoID)
        let pickedCount = video.clips.filter { ticked.contains($0.id) }.count
        let sent = sentSeconds(selection(listing))
        let state: Bool? = pickedCount == 0 ? false : pickedCount == video.clips.count ? true : nil
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.spaceS) {
                Button {
                    if open { openVideos.remove(video.videoID) } else { openVideos.insert(video.videoID) }
                } label: {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption.weight(.semibold)).frame(width: 12)
                }
                .buttonStyle(.borderlessHover)
                .accessibilityLabel(open ? "Hide clips" : "Show clips")
                Button {
                    setTicked(video.clips.map(\.id), state != true)
                } label: {
                    Image(systemName: state == true ? "checkmark.square.fill" : state == nil ? "minus.square.fill" : "square")
                        .foregroundStyle(state == false ? Color.secondary : Color.accentColor).font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state == true ? "Untick every clip of this video" : "Tick every clip of this video")
                if let path = record?.path {
                    VideoThumbnail(url: URL(fileURLWithPath: path), time: video.clips.first?.start ?? 0, cornerRadius: 5)
                        .frame(width: 56, height: 32).clipped()
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(record?.filename ?? "Video \(video.videoID)").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(groupCaption(video, record: record, picked: pickedCount,
                                          sent: video.clips.filter { (sent[$0.id] ?? 0) > 0 }.count, best: best))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if best && listing.candidates.videos.count > 1 && video.clearSeconds > 0 {
                            chip("Best source", systemImage: "sparkle", tint: .green)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.spaceS)
            if open {
                let expanded = expandedVideos.contains(video.videoID)
                let shown = expanded ? video.clips
                    : video.clips.enumerated().filter { $0.offset < Self.shownClips || ticked.contains($0.element.id) }.map(\.element)
                ForEach(shown) { clip in
                    Divider().opacity(0.5)
                    clipRow(clip, url: record?.path.map(URL.init(fileURLWithPath:)), sent: sent[clip.id] ?? 0)
                }
                let hidden = video.clips.count - shown.count
                if hidden > 0 {
                    Button("Show \(hidden) more clips (\(Self.duration(video.clips.filter { c in !shown.contains(c) }.reduce(0) { $0 + $1.duration })))") {
                        expandedVideos.insert(video.videoID)
                    }
                    .buttonStyle(.borderlessHover).foregroundStyle(Color.accentColor)
                    .padding(.leading, 44).padding(.vertical, Theme.spaceS)
                }
            }
        }
        .background(.quinary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func groupCaption(_ video: VoiceCloneSampler.VideoClips, record: VideoRecord?, picked: Int, sent: Int, best: Bool) -> String {
        var parts: [String] = []
        if let type = record?.type { parts.append(type.label) }
        parts.append("\(Self.duration(video.clips.reduce(0) { $0 + $1.duration })) of \(firstName) alone")
        parts.append(picked == 0 ? "none picked" : "\(picked) of \(video.clips.count) picked")
        // Ticked past the two-minute cut: say what is actually sent.
        if picked > sent { parts.append(sent == 0 ? "none sent, over 2 min" : "\(sent) sent") }
        if !best, picked == 0 { parts.append("another room") }
        return parts.joined(separator: " · ")
    }

    private func clipRow(_ clip: VoiceCloneSampler.Clip, url: URL?, sent: Double) -> some View {
        let playing = player.playingID == clip.id
        return HStack(spacing: Theme.spaceS) {
            Toggle("", isOn: Binding(get: { ticked.contains(clip.id) }, set: { setTicked([clip.id], $0) }))
                .toggleStyle(.checkbox).labelsHidden()
                .accessibilityLabel("Use \(Self.clock(clip.start)) to \(Self.clock(clip.end))")
            Button {
                if playing { player.stop() }
                else if let url { player.toggle(.init(id: clip.id, url: url, start: clip.start, end: clip.end)) }
            } label: {
                Image(systemName: playing ? "stop.circle.fill" : "play.circle").font(.title2)
                    .foregroundStyle(playing ? Color.accentColor : .primary)
            }
            .buttonStyle(.borderlessHover)
            .disabled(url == nil)
            .accessibilityLabel(playing ? "Stop" : "Play \(Self.clock(clip.start)) to \(Self.clock(clip.end))")
            VStack(alignment: .leading, spacing: 2) {
                Text(clip.text.isEmpty ? "No transcript here" : "“\(clip.text)”")
                    .foregroundStyle(clip.text.isEmpty ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.tail)
                FlowLayout(spacing: 6, rowSpacing: 3) {
                    Text("\(Self.clock(clip.start))–\(Self.clock(clip.end))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    switch clip.basis {
                    case .setByHand: chip("You set", tint: .accentColor)
                    case .sure: chip("Sure \(clip.confidence.formatted(.number.precision(.fractionLength(2))))")
                    case .unsure: chip("Unsure \(clip.confidence.formatted(.number.precision(.fractionLength(2))))", tint: .orange)
                    }
                    if let quality = clip.quality {
                        if quality.problems.isEmpty {
                            chip("Clean audio · \(Int(quality.snr.rounded())) dB", tint: .green)
                        } else {
                            ForEach(quality.problems, id: \.self) { chip($0, tint: .orange) }
                        }
                    }
                    if clip.trimmed { chip("Edge trimmed: another voice near", tint: .orange) }
                    if clip.duration >= 20 { chip("Long, uninterrupted") }
                    if ticked.contains(clip.id) {
                        if sent == 0 { chip("Over 2 min: not sent", tint: .orange) }
                        else if sent < clip.duration - 0.05 { chip("First \(Self.duration(sent)) sent") }
                    }
                }
            }
            Spacer(minLength: Theme.spaceS)
            Text(Self.duration(clip.duration)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.horizontal, Theme.spaceS).padding(.leading, 22).padding(.vertical, 6)
        .background(playing ? Color.accentColor.opacity(0.08) : .clear)
    }

    private func chip(_ text: String, systemImage: String? = nil, tint: Color = .secondary) -> some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption).lineLimit(1).fixedSize()
        .padding(.horizontal, 6).padding(.vertical, 1)
        .foregroundStyle(tint == .secondary ? Color.secondary : tint)
        .background((tint == .secondary ? Color.secondary : tint).opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
    }

    // MARK: Options and footer

    private func options(_ listing: VoiceCloneWork.Listing) -> some View {
        let sent = sentClips(listing)
        let videos = Set(sent.map(\.videoID)).count
        let unsure = sent.filter { $0.basis == .unsure }.count
        let suggestion = noiseSuggestion(listing)
        return VStack(alignment: .leading, spacing: Theme.spaceS) {
            if videos > 1 {
                Label("Clips from \(videos) videos: a second room or microphone can blur the voice.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if unsure > 0 {
                Label("\(unsure == 1 ? "1 clip is" : "\(unsure) clips are") unsure: the speaker map is not sure it is \(firstName). Hear \(unsure == 1 ? "it" : "them") first.",
                      systemImage: "questionmark.circle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leading, horizontalSpacing: Theme.spaceM, verticalSpacing: Theme.spaceS) {
                if !replaceable.isEmpty {
                    GridRow {
                        Text("Voice").foregroundStyle(.secondary)
                        Picker("Voice", selection: $replacing) {
                            Text("New clone").tag(String?.none)
                            ForEach(replaceable, id: \.id) { voice in
                                Text("Replace \(voice.title)").tag(Optional(voice.id))
                            }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
                GridRow {
                    Text("Name").foregroundStyle(.secondary)
                    TextField("Name on ElevenLabs", text: $voiceName, prompt: Text(name))
                        .textFieldStyle(.roundedBorder)
                }
            }
            if let replacing, let title = replaceable.first(where: { $0.id == replacing })?.title {
                let footage = store.editingDefaults.clonedVoiceSources?[replacing]?.summary.map { ", made from \($0)," } ?? ""
                Label("When the new clone is ready, \(title)\(footage) is deleted from ElevenLabs\(store.activeProfile.teamID == nil ? "" : " for everyone on your team"). It cannot be brought back.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.spaceS) {
                    Toggle("Remove background noise", isOn: Binding(
                        get: { removeNoise },
                        set: { removeNoise = $0; removeNoiseEdited = true })).toggleStyle(.checkbox)
                    if let suggestion {
                        Text(suggestion.why).font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.quinary, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                FormCaption("Turn on for music, crowd or traffic. On a clean recording it makes the voice worse.")
            }
            Toggle("I have permission from \(name) to clone their voice", isOn: $permission).toggleStyle(.checkbox)
        }
    }

    private var footer: some View {
        let selection = listing.map(selection)
        let seconds = selection?.seconds ?? 0
        let note = selection?.reason
            ?? (listing != nil && !voicesLoaded ? "Checking your ElevenLabs voices…" : nil)
            ?? (replacing == nil ? voicesError : nil)
        return HStack(spacing: Theme.spaceS) {
            Text(note ?? "Runs in the background; follow or stop it from the status row.")
                .font(.caption).foregroundStyle(note == nil ? Color.secondary : Color.orange)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.spaceS)
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).lineLimit(1).fixedSize()
            Button(replacing == nil ? "Clone \(Self.duration(seconds))" : "Replace with \(Self.duration(seconds))") {
                guard let selection, selection.reason == nil, permission else { return }
                player.stop()
                store.startVoiceClone(personKey: personKey, preferredVideoID: preferredVideoID, removeBackgroundNoise: removeNoise,
                                      picked: selection.ranges, voiceName: voiceName,
                                      replacing: replacing.map { .voice($0) } ?? .keep)
                dismiss()
            }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            .disabled(!permission || selection == nil || selection?.reason != nil || store.isVoiceCloneBusy(personKey: personKey)
                      || !voicesLoaded
                      || replacing.map { store.isDeletingVoice(ElevenLabsVoices.identifierPrefix + $0) } == true)
            .lineLimit(1).fixedSize()
        }
    }

    // MARK: Loading

    private func load() async {
        guard let database = store.database else { loadError = "No profile is open."; return }
        // The account's voices load beside the clips; Clone waits for both,
        // so a replace chosen from a menu cannot be skipped by a quick click.
        async let voices: Void = loadReplaceable()
        do {
            let listing = try await VoiceCloneWork.loadCandidates(personKey: personKey, name: name,
                                                                  preferredVideoID: preferredVideoID, database: database)
            guard !Task.isCancelled else { return }
            self.listing = listing
            resetPicks(listing)
            openVideos = picksOpen(listing)
            if let suggestion = noiseSuggestion(listing) {
                removeNoise = suggestion.on
            }
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.userMessage
        }
        // The clips are in: a measurement can reload them while the voices load.
        if !Task.isCancelled {
            loaded = true
            if reloadAfterLoad { reloadAfterLoad = false; reloadRevision += 1 }
        }
        await voices
    }

    /// The best video and every video the app's pick uses.
    private func picksOpen(_ listing: VoiceCloneWork.Listing) -> Set<Int64> {
        Set(listing.candidates.videos.prefix(1).map(\.videoID))
            .union(listing.candidates.videos.filter { $0.pickedSeconds > 0 }.map(\.videoID))
    }

    /// Reads the clips again after their sound was measured. The app's pick
    /// is redone unless the ticks were changed; changed ticks are kept.
    private func reloadListing() async {
        guard let database = store.database,
              let fresh = try? await VoiceCloneWork.loadCandidates(personKey: personKey, name: name,
                                                                   preferredVideoID: preferredVideoID, database: database)
        else { return }
        guard !Task.isCancelled else { return }
        let ids = Set(fresh.candidates.videos.flatMap { $0.clips.map(\.id) })
        listing = fresh
        if edited {
            ticked = ticked.intersection(ids)
        } else {
            resetPicks(fresh)
            openVideos.formUnion(picksOpen(fresh))
        }
        if !removeNoiseEdited, let suggestion = noiseSuggestion(fresh) { removeNoise = suggestion.on }
    }

    /// From the measured sound of what is sent when that covers most of it,
    /// else from the type of the video most of it comes from.
    private func noiseSuggestion(_ listing: VoiceCloneWork.Listing) -> (on: Bool, why: String)? {
        let sent = sentSeconds(selection(listing))
        let measured = listing.candidates.videos.flatMap(\.clips).compactMap { clip -> (quality: VoiceAudioQuality.Clip, seconds: Double)? in
            guard let quality = clip.quality, let seconds = sent[clip.id], seconds > 0 else { return nil }
            return (quality, seconds)
        }
        let measuredSeconds = measured.reduce(0) { $0 + $1.seconds }
        let sentTotal = sent.values.reduce(0, +)
        if sentTotal > 0, measuredSeconds * 2 >= sentTotal, let suggestion = VoiceAudioQuality.noiseSuggestion(measured) {
            return suggestion
        }
        return VoiceCloneSampler.noiseSuggestion(for: noiseVideoType(listing))
    }

    /// The type of the video most of what is sent comes from.
    private func noiseVideoType(_ listing: VoiceCloneWork.Listing) -> VideoType? {
        let ranges = selection(listing).ranges
        var main = listing.candidates.videos.first?.videoID
        var most = 0.0
        // In list order with a strict >, so the better video wins a tie.
        for video in listing.candidates.videos {
            let seconds = ranges.filter { $0.videoID == video.videoID }.reduce(0) { $0 + $1.duration }
            if seconds > most { most = seconds; main = video.videoID }
        }
        return main.flatMap { listing.videos[$0]?.type }
    }

    private func resetPicks(_ listing: VoiceCloneWork.Listing) {
        ticked = Set(listing.candidates.videos.flatMap { $0.clips.filter { $0.picked > 0 }.map(\.id) })
        edited = false
    }

    /// Clip Builder clones on this account that are this person's.
    private func loadReplaceable() async {
        defer { voicesLoaded = true }
        let account: [ElevenLabsVoice]
        do {
            account = try await ElevenLabsVoiceCache.shared.voices()
        } catch {
            if replaceID != nil {
                voicesError = "Could not read your ElevenLabs voices, so this makes a new clone and replaces none. \(error.userMessage)"
            }
            return
        }
        guard !Task.isCancelled else { return }
        let editing = store.editingDefaults
        // The same rule as the voices list: what the user said, the profile's clones, an exact name.
        let theirs = VoicePickerRules.sections(
            voices: ElevenLabsVoices.voices(from: account, language: "en").filter(\.isCloned),
            clones: editing.clonedVoices ?? [:], people: store.voicePeople, owners: editing.voiceOwners ?? [:]).cloned
            .filter { $0.personKey == personKey && !$0.personIsGuess && ($0.madeInClipBuilder || $0.isRememberedClone) }
            .sorted { ($0.clonedAt ?? .distantPast) > ($1.clonedAt ?? .distantPast) }
        replaceable = theirs.compactMap { choice in
            guard let id = ElevenLabsVoices.voiceID(choice.id) else { return nil }
            let date = choice.clonedAt.map { $0.formatted(.dateTime.month(.abbreviated).day()) }
            return (id, date.map { "\(choice.title) (\($0))" } ?? choice.title)
        }
        if let replaceID {
            if replaceable.contains(where: { $0.id == replaceID }) { replacing = replaceID }
            else { voicesError = "The clone to replace is no longer on your ElevenLabs account; this makes a new clone." }
        }
    }

    /// Exactly what is sent, in the order it is joined.
    private func playItems(_ selection: VoiceCloneSampler.Selection, _ listing: VoiceCloneWork.Listing) -> [ReelClipAudioPlayer.Item] {
        selection.ranges.compactMap { range in
            listing.videos[range.videoID]?.path.map {
                .init(id: "\(range.videoID)|\(range.start)", url: URL(fileURLWithPath: $0), start: range.start, end: range.end)
            }
        }
    }

    static func duration(_ seconds: Double) -> String {
        // Down below the minimum, so 9.6 s never reads as the 10 s it falls short of.
        let whole = Int(seconds < VoiceCloneSampler.minimum ? seconds.rounded(.down) : seconds.rounded())
        return whole < 60 ? "\(whole) s" : whole % 60 == 0 ? "\(whole / 60)m" : "\(whole / 60)m \(whole % 60)s"
    }

    static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded(.down))
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
