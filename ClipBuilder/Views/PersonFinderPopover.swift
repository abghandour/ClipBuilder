import SwiftUI

/// Everyone in People as a wall of faces: for finding someone by how they
/// look or what they do when the name does not come to mind.
struct PersonFinderPopover: View {
    @Environment(AppStore.self) private var store
    let title: String
    /// Keys of the people already in this video, shown first.
    var inVideo: Set<String> = []
    let onPick: (PersonRecord) -> Void

    @State private var query = ""
    @State private var category: PersonCategory?
    @State private var hovered: Int64?
    @State private var creating = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        let everyone = store.people.filter { !$0.hidden }
        let found = PersonFinder.results(everyone, query: query, category: category, inVideo: inVideo)
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text(title).font(.headline).lineLimit(1)
            HStack(spacing: Theme.spaceS) {
                TextField("Name or description", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .onSubmit { if !typed.isEmpty, let first = found.first { onPick(first) } }
                Picker("Role", selection: $category) {
                    Text("Everyone").tag(PersonCategory?.none)
                    ForEach(PersonCategory.allCases.filter { role in everyone.contains { $0.category == role } }, id: \.self) {
                        Text($0.pluralLabel).tag(PersonCategory?.some($0))
                    }
                }
                .labelsHidden().fixedSize()
                .help("Show one role only, as filed in People")
            }
            if found.isEmpty {
                ContentUnavailableView("Nobody found", systemImage: "person.fill.questionmark",
                                       description: Text("Try another name, or Everyone."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: Theme.spaceS)], spacing: Theme.spaceS) {
                        ForEach(found) { face($0) }
                    }
                }
            }
            if !typed.isEmpty, !everyone.contains(where: { $0.displayName.localizedCaseInsensitiveCompare(typed) == .orderedSame }) {
                Button("Add “\(typed)” as a New Person", systemImage: "person.badge.plus") {
                    guard !creating else { return }
                    creating = true
                    Task {
                        if let person = await store.createPerson(named: typed) { onPick(person) }
                        creating = false
                    }
                }
                .disabled(creating)
                .lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(Theme.spaceL)
        .frame(width: 560, height: 480)
        .onAppear { searchFocused = true }
    }

    private func face(_ person: PersonRecord) -> some View {
        Button { onPick(person) } label: {
            VStack(spacing: 4) {
                PersonFaceAvatar(person: person, size: 68)
                Text(person.displayName)
                    .font(.caption).lineLimit(2).multilineTextAlignment(.center)
                Text(inVideo.contains(person.key) ? "In this video" : person.category?.label ?? " ")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 122, alignment: .top)
            .padding(6)
            .background(hovered == person.id ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = person.id } else if hovered == person.id { hovered = nil }
        }
        .help(person.descriptor.isEmpty ? person.displayName : "\(person.displayName): \(person.descriptor)")
    }
}

nonisolated enum PersonFinder {
    /// Names that match first, then descriptions ("red shorts"). With no
    /// query: who is in the video, then named people, each by name.
    static func results(_ people: [PersonRecord], query: String, category: PersonCategory?, inVideo: Set<String>) -> [PersonRecord] {
        func rank(_ person: PersonRecord) -> Int { inVideo.contains(person.key) ? 0 : person.isUnnamed ? 2 : 1 }
        let sorted = people.filter { category == nil || $0.category == category }.sorted {
            rank($0) != rank($1) ? rank($0) < rank($1)
                : $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sorted }
        let named = PersonNameMatcher.rank(sorted, query: query)
        let ids = Set(named.map(\.id))
        return named + sorted.filter { !ids.contains($0.id) && $0.descriptor.localizedStandardContains(query) }
    }
}
