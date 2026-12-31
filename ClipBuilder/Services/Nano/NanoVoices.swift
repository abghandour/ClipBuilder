import Foundation

/// A dub's lines in step 4: what is said, the voice each one has, what is
/// left to pay and which lines to listen to again (docs/Better-Dubs-Plan.md,
/// part 4). Reading never buys a voice or starts one. The lines are planned
/// the way Generate plans them, so a voice made here is the one it uses.
nonisolated enum NanoVoices {
    struct Line: Identifiable, Equatable, Sendable {
        var id: String
        var passage: UUID
        /// The speaker's name.
        var speaker: String
        /// The words the dub says, or the original's while there are none.
        var text: String
        var isTranslated = true
        /// Where it starts in the reel.
        var start: Double
        /// As it will be heard; nil until its voice is made.
        var voice: DubLine?
        var problem: Problem?
        /// The acting tags its voice was, or will be, given.
        var tags: [String] = []
        /// For editing its words.
        var words: NanoDubWords.Line?
        /// ElevenLabs credits to say it (again); 0 for the Mac's voices.
        var credits = 0
        /// The voices these words have on this Mac, the first one first.
        var readings: [DubTake] = []

        /// Which of them it says now.
        var reading: Int? { readings.firstIndex { $0.alignment?.reading == voice?.takeReading } }
    }

    /// What is heard in a voice that was made; nothing is guessed from its words.
    enum Problem: Equatable, Sendable {
        /// Seconds the speaker goes on talking after the line is over.
        case quiet(Double)
        /// Said this much faster than it was spoken (0.3: 30%).
        case rushed(Double)
        /// Seconds it runs into what comes next.
        case over(Double)
    }

    struct Listing: Equatable, Sendable {
        var lines: [Line] = []
        /// To say the lines with no voice yet.
        var credits = 0
        /// The names of the voices that speak.
        var voices: [String] = []

        var missing: Int { lines.count { $0.voice == nil } }
        var isReady: Bool { !lines.isEmpty && missing == 0 }
        var problems: Int { lines.count { $0.problem != nil } }
        /// The lines with a voice, for playing over the reel.
        var heard: [DubLine] { lines.compactMap(\.voice) }
    }

    struct Source: Sendable {
        var clips: [NanoClip]
        var video: VideoRecord
        var language: String
        var rows: [TranscriptRow]
        var edits: DubLineEdits.Stored
        var settings: DubSettings
        var elevenLabs = ElevenLabsSettings()
    }

    /// Louder than a detail: less than this over is not heard.
    static let overlong = 0.3

    static func problem(_ line: DubLine, slot: Double, overlapping: Bool) -> Problem? {
        guard line.audio != nil, line.draft != true else { return nil }
        let over = line.duration - slot
        // People who talk over each other in the original do so in the dub.
        if !overlapping, over >= overlong { return .over(over) }
        let speed = line.rate * line.stretch
        if speed > NanoDubWords.comfortable + 0.005 { return .rushed(speed - 1) }
        if let pacing = line.pacing {
            let left = pacing.span - line.duration
            if left >= NanoDubWords.quiet, left >= pacing.voiced * NanoDubWords.quietShare { return .quiet(left) }
        }
        return nil
    }

    /// How long this voice takes to say its words, against the estimate, so
    /// new words are judged by the voice that will say them.
    static func pace(_ line: DubLine) -> Double {
        let estimate = NanoPassageCheck.estimatedSeconds(line.text)
        // A few words say little about a voice.
        guard estimate >= 1.5 else { return 1 }
        // A paced voice names its last sound; what follows is silence.
        let natural = line.pacing?.made?.pieces.last?.to ?? line.duration * line.rate * line.stretch
        return min(2, max(0.5, natural / estimate))
    }

    static func message(_ problem: Problem, speaker: String) -> String {
        let name = speaker.split(separator: " ").first.map(String.init) ?? "The speaker"
        return switch problem {
        case .quiet(let seconds): String(format: "\(name) keeps talking for %.1f s after this line ends.", seconds)
        case .rushed(let share): "Said \(Int((share * 100).rounded()))% faster to fit: it sounds rushed."
        case .over(let seconds): String(format: "Runs %.1f s into what comes next.", seconds)
        }
    }

    static func credits(_ count: Int) -> String { "about \(count.formatted()) credit\(count == 1 ? "" : "s")" }

    @concurrent
    static func read(_ source: Source, speech: DubPreparation.Speech, database: Database,
                     takeStore: DubTakeStore = .shared, directory: URL = DubSynthesizer.cacheDirectory) async throws -> Listing {
        let language = source.language, path = source.video.path
        let originals = source.rows.filter { !$0.isTranslation }
        let translated = source.rows.filter { $0.isTranslation && $0.language == language }
        let document = NanoDubWords.document(source.clips, path: path)
        let rows = Dictionary(uniqueKeysWithValues: source.clips.map { ($0.id, translated) }), spoken = rows.mapValues { _ in originals }
        let roster = try await database.fetchVideoPeople(videoID: source.video.id), people = try await database.fetchPeople()
        let turns = DubPlanning.namingTurns(try await database.fetchSpeakerTurns(videoID: source.video.id), roster: roster)
        var names = Dictionary(roster.map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
        for person in people { names[person.key] = person.displayName }
        let genders = Dictionary(people.map { ($0.key, DubVoiceGender.inferred(from: $0.descriptor)) }, uniquingKeysWith: { first, _ in first })
        func name(_ key: String) -> String { names[key].flatMap { $0.isEmpty ? nil : $0 } ?? DubPlanning.speakerLabel(key) }

        var phrases = DubClipPhrases.find(document: document, rows: rows, originals: spoken, language: language)
        phrases = DubLineEdits.applied(to: phrases, document: document, rows: rows, language: language, edits: source.edits)
        phrases = DubClipPhrases.filled(phrases, stored: DubClipPhrases.load(DubClipPhrases.file(database: database.path)), language: language)
        let planned = DubPlanning.lines(document: document, rows: rows, turns: rows.mapValues { _ in turns }, settings: source.settings, phrases: phrases)
        let bases = Dictionary(planned.map { ($0.id, $0.takeSource?.text ?? "") }, uniquingKeysWith: { first, _ in first })
        var lines = try await DubTakeStore.applyingReviews(DubPacing.planned(planned, document: document, originals: spoken), database: database)
        lines = DubDelivery.planned(lines, asked: .init(context: source.settings.context, expressive: source.settings.expressive,
                                                        engine: source.settings.engine, model: source.elevenLabs.model),
                                    spoken: DubDelivery.load(DubDelivery.file(database: database.path)))

        // The voices it will be made with, as `DubPreparation.synthesize` gives them out.
        let installed = try await DubPreparation.includingReusableVoices(await speech.voices(language), lines: lines, settings: source.settings,
                                                                          genders: genders, database: database, elevenLabs: source.elevenLabs)
        let settings = lines.isEmpty || installed.isEmpty ? source.settings
            : try DubPreparation.assigningVoices(lines: lines, settings: source.settings, installed: installed, genders: genders)
        for index in lines.indices { lines[index].voice = settings.voices[lines[index].speakerKey] ?? "" }

        let paid = settings.engine == .elevenLabs, perCharacter = ElevenLabsDubUsage.creditsPerCharacter(source.elevenLabs.model)
        // A voice that came from a teammate has no kept copy of its own yet.
        let kept = paid ? try await database.fetchDubTakeVersions(videoID: source.video.id) : []
        let versions = paid ? try await database.fetchDubTakes(videoID: source.video.id).filter { take in
            !kept.contains { $0.id == take.id && $0.text == take.text && $0.alignment?.reading == take.alignment?.reading }
        } + kept : []
        let folder = await database.dubTakesDirectory
        func cost(_ text: String) -> Int { paid ? Int((Double(text.count) * perCharacter).rounded(.up)) : 0 }

        var result = Listing()
        var missing: [DubLine] = [], known: Set<String> = []
        for (index, line) in lines.enumerated() {
            try Task.checkCancellation()
            guard let rowSource = line.takeSource else { continue }
            let slot = DubPlanning.slot(for: line, next: lines[safe: index + 1])
            // A sentence cut by its passage that nobody translated yet.
            let row = translated.first { $0.startTime == rowSource.rowStart && $0.endTime == rowSource.rowEnd }
            let isOpen = row.map { phrases[line.clipUID]?[$0.id] }.flatMap { $0 }.map { $0.text == nil } ?? false
            let voice = isOpen || line.voice.isEmpty || DubDelivery.isPending(line) ? nil
                : try await DubPreparation.made(line, slot: slot, overlapping: line.tight, speech: speech, database: database,
                                                takeStore: takeStore, directory: directory)
            var item = Line(id: "\(line.clipUID)|\(DubPlanning.number(line.sourceStart))|\(line.speakerKey)", passage: line.clipUID,
                            speaker: name(line.speakerKey), text: line.text, isTranslated: !isOpen, start: line.start, voice: voice)
            item.problem = voice.flatMap { problem($0, slot: slot, overlapping: line.tight) }
            item.tags = line.delivery?.tags(for: DubDelivery.said(line)) ?? []
            item.credits = cost(DubTakeStore.requestSource(line)?.text ?? line.text)
            if voice?.takeID != nil {
                item.readings = await DubTakeStore.readings(of: line, versions: versions, folder: folder, settings: source.elevenLabs)
            }
            if !isOpen, let key = DubLineEdits.key(line) {
                let base = bases[line.id] ?? ""
                let heard = line.cut?.heard
                    ?? originals.first { abs($0.startTime - rowSource.rowStart) < 0.02 && abs($0.endTime - rowSource.rowEnd) < 0.02 }?.text
                item.words = NanoDubWords.Line(id: key, text: line.text, base: base, original: heard ?? "", seconds: slot,
                                               edit: line.wordsEdit == nil ? nil : DubLineEdits.current(key, translation: base, in: source.edits),
                                               spoken: line.pacing, kept: DubLineEdits.kept(key, translation: base, in: source.edits), pace: voice.map(pace) ?? 1)
            }
            if voice == nil { missing.append(line) }
            // Two rows of one moment (a re-transcription) are still two lines.
            while !known.insert(item.id).inserted { item.id += "+" }
            result.lines.append(item)
        }
        if paid, !missing.isEmpty {
            result.credits = try await ElevenLabsDubUsage.estimate(lines: missing, voices: settings.voices, database: database,
                                                                   settings: source.elevenLabs, directory: directory).credits
        }

        // What nobody translated yet: the words it comes from, and roughly their price.
        for clip in document.videoTrack {
            guard let from = clip.sourceStart, let to = clip.sourceEnd else { continue }
            for original in originals where original.startTime < to - 0.05 && original.endTime > from + 0.05
                && !translated.contains(where: { $0.startTime <= original.startTime + 0.02 && $0.endTime >= original.endTime - 0.02 }) {
                let text = DubPlanning.trimmedText(original, start: max(from, original.startTime), end: min(to, original.endTime))
                guard !text.isEmpty else { continue }
                let key = DubPlanning.speaker(of: original, turns: turns), start = max(from, original.startTime)
                var item = Line(id: "\(clip.uid)|\(DubPlanning.number(start))|open", passage: clip.uid, speaker: name(key), text: text,
                                isTranslated: false, start: clip.startTime + start - from, credits: cost(text))
                while !known.insert(item.id).inserted { item.id += "+" }
                result.lines.append(item)
                result.credits += cost(text)
            }
        }
        result.lines.sort { $0.start < $1.start }
        // Only voices somebody chose: the others are asked for first.
        var speaking: Set<String> = []
        result.voices = lines.filter { source.settings.voices[$0.speakerKey] == $0.voice }.map(\.voice)
            .filter { !$0.isEmpty && speaking.insert($0).inserted }.compactMap { id in
            installed.first { $0.identifier == id }?.name
        }
        return result
    }
}
