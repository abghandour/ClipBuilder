import SwiftUI

/// The profile's Dub Words: how terms and names are said in each language.
/// Opened from Nano's step 3 and from Settings, and, with `suggested`, as
/// the review of Suggest From This Video.
struct DubWordsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// The video Suggest reads; none in Settings.
    var video: VideoRecord?
    var suggested: [DubWord] = []
    /// The finished job this reviews, and the profile it was for.
    var job: (id: UUID, generation: Int)?
    @State private var words: [DubWord] = []
    @State private var kept: Set<UUID> = []
    @State private var query = ""
    @State private var languages: [String] = []
    @FocusState private var focused: UUID?

    private var shown: [DubWord] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return words }
        return words.filter { word in ([word.term] + word.says.values).contains { $0.localizedStandardContains(query) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            HStack(spacing: Theme.spaceS) {
                Text("Dub Words").font(.title3.weight(.semibold)).lineLimit(1).fixedSize()
                Text(store.activeProfile.profileName).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: Theme.spaceM)
                TextField("Search", text: $query).textFieldStyle(.roundedBorder).frame(width: 180)
            }
            Text("How your sport's terms and names are said in each language. Used in every new dub translation of this profile, on this Mac.")
                .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            if !suggested.isEmpty { suggestions }
            table
            HStack(spacing: Theme.spaceS) {
                Button("Add Word", systemImage: "plus") { add() }.lineLimit(1).fixedSize()
                if let video, job == nil {
                    Button("Suggest From This Video", systemImage: "sparkles") {
                        store.saveDubWords(words)
                        store.suggestDubWords(video, languages: languages)
                        dismiss()
                    }
                    .lineLimit(1).fixedSize()
                    .help("Saves this list, then lets the AI look for words in \(video.filename) a translator would get wrong. It runs in the background and you choose which to keep.")
                }
                Spacer(minLength: 0)
            }
            Divider()
            HStack(spacing: Theme.spaceS) {
                Text("Voices you already paid for keep their words until you press Translate Again.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).lineLimit(1).fixedSize()
                Button("Save") {
                    if job == nil || job?.generation == store.profileGeneration {
                        store.saveDubWords(words + suggested.filter { kept.contains($0.id) })
                    }
                    finish()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).lineLimit(1).fixedSize()
            }
        }
        .padding(Theme.spaceL)
        .frame(width: 760, height: 520)
        .onAppear {
            words = store.activeProfile.dubWords ?? []
            languages = store.dubWordLanguages(words + suggested)
            kept = Set(suggested.map(\.id))
        }
    }

    private func finish() {
        if let job { store.jobs.dismiss(job.id) }
        dismiss()
    }

    private func add() {
        query = ""
        let word = DubWord(term: "", spokenIn: video.flatMap { store.runSpokenLanguages(videos: [$0]).first })
        words.append(word)
        focused = word.id
    }

    private func binding(_ id: UUID, _ language: String) -> Binding<String> {
        Binding(get: { words.first { $0.id == id }?.said(in: language) ?? "" }, set: { text in
            guard let index = words.firstIndex(where: { $0.id == id }) else { return }
            // Kept under the language alone: a region's own spelling goes with it.
            for code in words[index].says.keys where ProjectLanguageResolver.languageCode(code) == language { words[index].says[code] = nil }
            words[index].says[language] = text
        })
    }

    /// What the job found, each to keep or not.
    private var suggestions: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            Text("Found in the video").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(suggested) { word in
                        Toggle(isOn: Binding(get: { kept.contains(word.id) },
                                             set: { if $0 { kept.insert(word.id) } else { kept.remove(word.id) } })) {
                            Text("\(Text(word.term).bold())  \(word.says.sorted { $0.key < $1.key }.map { "\(DubLanguageChoices.languageName($0.key)): \($0.value)" }.joined(separator: " · "))")
                                .lineLimit(1).truncationMode(.tail)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 170)
        }
        .padding(Theme.spaceS)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }

    private var table: some View {
        ScrollView([.vertical, .horizontal]) {
            Grid(alignment: .leading, horizontalSpacing: Theme.spaceS, verticalSpacing: 6) {
                if !shown.isEmpty {
                    GridRow {
                        Text("When they say")
                        Text("Spoken in")
                        ForEach(languages, id: \.self) { Text(DubLanguageChoices.languageName($0)) }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                ForEach(shown) { word in
                    GridRow {
                        TextField("Term or name", text: Binding(get: { words.first { $0.id == word.id }?.term ?? "" }, set: { text in
                            if let index = words.firstIndex(where: { $0.id == word.id }) { words[index].term = text }
                        }))
                        .focused($focused, equals: word.id).frame(width: 190)
                        spokenIn(word)
                        ForEach(languages, id: \.self) { language in
                            TextField(DubLanguageChoices.languageName(language), text: binding(word.id, language)).frame(width: 170)
                        }
                        Button("Remove \(word.term)", systemImage: "xmark") { words.removeAll { $0.id == word.id } }
                            .labelStyle(.iconOnly).buttonStyle(.borderlessHover).help("Remove this word")
                    }
                    .textFieldStyle(.roundedBorder)
                }
            }
            .padding(.vertical, 2)
        }
        .overlay {
            if words.isEmpty, suggested.isEmpty {
                Text("No words yet. Add “faixa branca” with “white belt”, and a dub never says “white band” again.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(3).padding(Theme.spaceL)
            } else if shown.isEmpty, !words.isEmpty {
                Text("Nothing matches “\(query)”.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func spokenIn(_ word: DubWord) -> some View {
        let spoken = store.nano.video.map { store.runSpokenLanguages(videos: [$0]) } ?? []
        var known: Set<String> = []
        let codes = (words.compactMap(\.spokenIn) + spoken + languages + ["pt", "en", "es"])
            .map { ProjectLanguageResolver.languageCode($0) }.filter { known.insert($0).inserted }
        return Picker("Spoken in", selection: Binding(get: { word.spokenIn.map { ProjectLanguageResolver.languageCode($0) } ?? "" }, set: { code in
            if let index = words.firstIndex(where: { $0.id == word.id }) { words[index].spokenIn = code.isEmpty ? nil : code }
        })) {
            Text("Any").tag("")
            ForEach(codes, id: \.self) { Text(DubLanguageChoices.languageName($0)).tag($0) }
        }
        .labelsHidden().frame(width: 130)
    }
}
