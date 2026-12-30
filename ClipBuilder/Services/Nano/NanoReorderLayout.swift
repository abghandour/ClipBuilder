import Foundation

/// Where a passage dragged by its card lands (docs/Nano-Step3-Plan.md).
/// Cards are as tall as their words, so while one is dragged the reel is
/// drawn as a list of equal rows over them. The dragged row stays under the
/// pointer, and the list slides so that its first row shows when the
/// pointer is at the top and its last when it is at the bottom.
nonisolated struct NanoReorderLayout: Equatable, Sendable {
    var from: Int
    var count: Int
    /// The pointer when the drag began, in the list's space.
    var startY: Double
    var height: Double
    static let pitch = 34.0

    /// The top of the first row with the pointer at `y`.
    func top(at y: Double) -> Double {
        let start = startY - (Double(from) + 0.5) * Self.pitch
        let whole = Double(count) * Self.pitch
        if y < startY {
            let share = startY > 0 ? min(1, (startY - y) / startY) : 1
            return start + (max(start, 0) - start) * share
        }
        let room = height - startY
        let share = room > 0 ? min(1, (y - startY) / room) : 1
        return start + (min(start, height - whole) - start) * share
    }

    /// The place the passage takes when let go at `y`.
    func place(at y: Double) -> Int {
        let row = ((y - top(at: y)) / Self.pitch - 0.5).rounded()
        return min(count - 1, max(0, Int(row)))
    }

    /// The row another passage takes while the dragged one is over `place`:
    /// those between move over by one, which leaves the gap it lands in.
    func row(of index: Int, making place: Int) -> Int {
        if index > from, index <= place { return index - 1 }
        if index < from, index >= place { return index + 1 }
        return index
    }

    /// Where each card is when they begin to fold, from what was last
    /// measured. A card scrolled away may hold a place from before a move:
    /// each one is kept on its own side of the next, going out from the
    /// pressed card, so none crosses the list on its way.
    static func places(tops: [Double?], bottoms: [Double?], from: Int, height: Double) -> [ClosedRange<Double>] {
        guard tops.indices.contains(from), bottoms.count == tops.count else { return [] }
        let least = pitch - 4
        var places = tops.map { _ in 0.0...least }
        let start = tops[from] ?? 0
        places[from] = start...max(start + least, bottoms[from] ?? 0)
        for index in stride(from: from - 1, through: 0, by: -1) {
            let bottom = min(bottoms[index] ?? 0, places[index + 1].lowerBound)
            places[index] = min(tops[index] ?? bottom, bottom - least)...bottom
        }
        for index in (from + 1)..<max(from + 1, tops.count) {
            let top = max(tops[index] ?? height, places[index - 1].upperBound)
            places[index] = top...max(top + least, bottoms[index] ?? 0)
        }
        return places
    }
}
