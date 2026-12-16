import SwiftUI

/// The profile's dub languages (docs/Dub-Project-Languages-Plan.md, phase 0),
/// built like the project languages editor: one row per language with a
/// remove button and an Add Language menu. Writing the list also writes the
/// single `dub_language` older builds read.
struct ProfileDubLanguagesSection: View {
    @Environment(AppStore.self) private var store
    @State private var choices: [String] = []

    private var languages: [String] { store.editingDefaults.footage.profileDubLanguages }

    var body: some View {
        Section("Dub languages") {
            ForEach(languages, id: \.self) { language in
                HStack {
                    Text(DubLanguageChoices.name(language))
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") {
                        set(languages.filter { !LanguageTarget.sameCode($0, language) })
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderlessHover)
                    .help("Remove \(DubLanguageChoices.name(language))")
                }
            }
            if languages.isEmpty { Text("None").foregroundStyle(.secondary) }
            Menu("Add Language…") {
                ForEach(choices.filter { choice in !languages.contains { LanguageTarget.sameCode($0, choice) } },
                        id: \.self) { language in
                    Button(DubLanguageChoices.name(language)) { set(languages + [language]) }
                }
            }
            .fixedSize()
            Text("Projects without their own dub languages, and recipes set to Project's languages, dub into these.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task(id: store.editingDefaults.footage.dubEngine) {
            let engine = store.editingDefaults.footage.dubEngine.flatMap(DubVoiceEngine.init(rawValue:))
            let voices = await DubLanguageChoices.voices(engine: engine)
            guard !Task.isCancelled else { return }
            // The engine, not only the voices: ElevenLabs offers its languages with no voices read.
            choices = DubLanguageChoices.languages(voices: voices, engine: engine)
        }
    }

    private func set(_ list: [String]) {
        var editing = store.editingDefaults
        editing.footage.setDubLanguages(list)
        store.activeProfile.editing = editing
        store.scheduleActiveProfileSave()
    }
}
