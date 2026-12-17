import SwiftUI

/// Profile-wide caption choices for the people in this run's footage.
struct CaptionSpeakerStylesEditor: View {
    @Environment(AppStore.self) private var store
    var people: [PersonRecord]?
    var videoIDs: [Int64]?
    let runStyleID: String?
    let profile: BrandProfile
    @Binding var positions: [String: String]?
    var ordinals: [String: Int] = [:]
    /// Express: styles by speaking order too, saved with the settings and the
    /// recipe; a person's profile style shows until a slot has its own.
    /// Nil keeps the profile-wide styles (the Full wizard).
    var styles: Binding<[String: String]?>? = nil

    @State private var rosterKeys: Set<String>?
    @State private var loadedOrdinals: [String: Int] = [:]

    private var effectiveOrdinals: [String: Int] { ordinals.isEmpty ? loadedOrdinals : ordinals }

    private var listed: [PersonRecord] {
        let candidates = people ?? store.people.filter { rosterKeys?.contains($0.key) == true }
        return candidates.filter { !$0.hidden }.sorted {
            let lhs = effectiveOrdinals[$0.key] ?? Int.max, rhs = effectiveOrdinals[$1.key] ?? Int.max
            return lhs == rhs ? $0.key < $1.key : lhs < rhs
        }
    }

    private var runStyleName: String {
        profile.namedCaptionStyle(id: runStyleID)?.name ?? "Profile default"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            if rosterKeys == nil && people == nil {
                FormCaption("Looking up who appears in the footage…")
            }
            ForEach(listed) { person in
                HStack(spacing: Theme.spaceM) {
                    // The person is the row's label: same column as the other labels.
                    HStack(spacing: Theme.spaceS) {
                        PersonFaceAvatar(person: person, size: 28)
                        Text(person.displayName)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    .frame(width: SettingsRowMetrics.labelWidth, alignment: .trailing)
                    CaptionPositionPicker(selection: positionSelection(for: person.key), runLabel: "Run position")
                        .pickerStyle(.menu).labelsHidden().lineLimit(1).fixedSize()
                        .disabled(effectiveOrdinals[person.key] == nil)
                        .accessibilityLabel("Caption position for \(person.displayName)")
                    CaptionStylePicker(selection: selection(for: person.key), profile: profile,
                                       fallbackName: "Run style", fallbackStyleID: runStyleID)
                    .accessibilityLabel("Caption style for \(person.displayName)")
                    .help("Run style follows \(runStyleName), selected above")
                    let changed = positionSelection(for: person.key).wrappedValue != nil
                        || selection(for: person.key).wrappedValue != nil
                    Button("Reset", systemImage: "arrow.uturn.backward") {
                        positionSelection(for: person.key).wrappedValue = nil
                        selection(for: person.key).wrappedValue = nil
                    }
                    .labelStyle(.iconOnly).controlSize(.small)
                    .disabled(!changed)
                    .help("Back to the run's caption position and style")
                    .accessibilityLabel("Reset caption choices for \(person.displayName)")
                }
            }
            if !listed.isEmpty {
                FormCaption(styles == nil
                    ? "People without a choice use the Caption position and style above. Positions are saved by speaking order (speaker 1, speaker 2, …) so presets apply to other footage; styles are saved with the profile."
                    : "People without a choice use the Caption position and style above. Positions and styles are saved by speaking order (speaker 1, speaker 2, …), with the recipe, so they apply to other footage.")
            }
        }
        .task(id: "\(store.profileGeneration)|\(store.transcriptCountsVersion)|\(videoIDs ?? [])") { await load() }
    }

    private func positionSelection(for key: String) -> Binding<String?> {
        Binding(get: {
            effectiveOrdinals[key].flatMap { positions?[CaptionSpeakerOrder.slot($0)] }
        }, set: { position in
            guard let ordinal = effectiveOrdinals[key] else { return }
            var choices = positions ?? [:]
            choices[CaptionSpeakerOrder.slot(ordinal)] = position
            positions = choices.isEmpty ? nil : choices
        })
    }

    private func selection(for key: String) -> Binding<String?> {
        if let styles, let ordinal = effectiveOrdinals[key] {
            let slot = CaptionSpeakerOrder.slot(ordinal)
            return Binding(get: {
                if let id = styles.wrappedValue?[slot] {
                    if id == CaptionSpeakerOrder.runStyle { return nil }
                    if let uuid = UUID(uuidString: id), profile.namedCaptionStyle(id: id) != nil { return uuid.uuidString }
                }
                return profileSelection(for: key).wrappedValue
            }, set: { id in
                var choices = styles.wrappedValue ?? [:]
                // Back to the run's style over a person's profile style: said
                // in these settings, the profile left as it is.
                choices[slot] = id ?? (profileSelection(for: key).wrappedValue != nil ? CaptionSpeakerOrder.runStyle : nil)
                styles.wrappedValue = choices.isEmpty ? nil : choices
            })
        }
        return profileSelection(for: key)
    }

    private func profileSelection(for key: String) -> Binding<String?> {
        Binding(get: {
            guard let id = store.activeProfile.personCaptionStyles?[key],
                  let uuid = UUID(uuidString: id),
                  profile.captionStyles?.contains(where: { $0.id == uuid }) == true else { return nil }
            return uuid.uuidString
        }, set: { id in
            var choices = store.activeProfile.personCaptionStyles ?? [:]
            choices[key] = id
            store.activeProfile.personCaptionStyles = choices.isEmpty ? nil : choices
            store.saveActiveProfile()
        })
    }

    private func load() async {
        guard people == nil else { return }
        rosterKeys = nil
        loadedOrdinals = [:]
        guard let database = store.database else { rosterKeys = []; return }
        let evidence = await CaptionSpeakerEvidence.load(database: database, videoIDs: videoIDs ?? [])
        let resolved = await Task.detached {
            CaptionSpeakerOrder.ordinals(turns: evidence.turns, rows: evidence.rows, roster: evidence.rosterKeys)
        }.value
        guard !Task.isCancelled, store.database === database else { return }
        loadedOrdinals = resolved
        rosterKeys = Set(evidence.rosterKeys)
    }
}
