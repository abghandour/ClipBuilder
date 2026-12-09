import Foundation

/// Rows of the Load Recipe sheet: portrait and square posters three to a
/// row, a wide (landscape) poster alone across the whole row. A wide recipe
/// waits for the row being filled to close, so no row is left with a gap
/// before the end; otherwise the list keeps its order.
nonisolated enum RecipeShelfRows {
    enum Row: Equatable {
        /// One wide poster across every column.
        case wide(Int)
        /// Up to `columns` posters side by side.
        case tiles([Int])
    }

    static func isWide(_ aspect: Double) -> Bool { aspect > 1.01 }

    /// Indices into `aspects`, laid out in rows.
    static func rows(aspects: [Double], columns: Int = 3) -> [Row] {
        var rows: [Row] = []
        var open: [Int] = []
        var waiting: [Int] = []
        for (index, aspect) in aspects.enumerated() {
            if isWide(aspect) {
                if open.isEmpty { rows.append(.wide(index)) } else { waiting.append(index) }
                continue
            }
            open.append(index)
            if open.count == columns {
                rows.append(.tiles(open))
                open = []
                rows += waiting.map(Row.wide)
                waiting = []
            }
        }
        if !open.isEmpty { rows.append(.tiles(open)) }
        rows += waiting.map(Row.wide)
        return rows
    }
}
