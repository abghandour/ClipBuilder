import Foundation

/// What a finished Team Sync cycle says, in plain words. A cycle that sent
/// and received nothing returns nil: it updates the status chip and stays
/// out of the App Log, so frequent syncs do not fill it.
nonisolated enum TeamSyncSummary {
    /// Lines that update a job's status row without going into the App Log.
    static let statusPrefix = "STATUS:"

    /// The area a synced table belongs to, as the user knows it.
    static func area(_ table: String) -> String {
        switch table {
        case "people", "voice_profiles", "video_people", "person_markers": return "people"
        case "wizard_lessons": return "AI lessons"
        case "library_asset_metadata": return "library"
        case "profile_documents", "text_overlay_presets", "taste_studies": return "profile settings"
        case _ where table.hasPrefix("ig_") || table == "reel_traits" || table == "reel_outcomes": return "Instagram"
        case _ where history.contains(table): return "picks"
        case _ where footage.contains(table): return "footage"
        default: return "profile settings"
        }
    }

    /// Areas with incoming changes, in sync order, each named once.
    static func areas(_ tables: some Collection<String>) -> [String] {
        let changed = Set(tables)
        var seen: Set<String> = []
        return SyncTable.all.map(\.name).filter(changed.contains).map(area).filter { seen.insert($0).inserted }
    }

    /// The cycle's closing line, or nil when nothing moved either way.
    static func line(sent: Int, changedTables: some Collection<String>, pending: Int) -> String? {
        var parts: [String] = []
        if sent > 0 { parts.append(sent == 1 ? "Sent 1 change" : "Sent \(sent) changes") }
        let received = areas(changedTables)
        if !received.isEmpty { parts.append("received \(list(received))") }
        if pending > 0 { parts.append(pending == 1 ? "1 change still waiting" : "\(pending) changes still waiting") }
        guard !parts.isEmpty else { return nil }
        let text = parts.joined(separator: " · ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// The chip's tooltip and the status row's closing words for a quiet cycle.
    static let upToDate = "Up to date"

    private static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        case 3: return "\(items[0]), \(items[1]) and \(items[2])"
        default: return "\(items[0]), \(items[1]) and \(items.count - 2) more"
        }
    }

    private static let footage = Set(SyncTable.footage.map(\.name))
    private static let history = Set(SyncTable.history.map(\.name))
}
