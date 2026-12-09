import Testing
@testable import Clip_Builder

@Suite("Recipe shelf rows")
struct RecipeShelfRowsTests {
    static let tall = 9.0 / 16
    static let wide = 16.0 / 9

    @Test("Portrait posters go three to a row; a wide one takes a row of its own")
    func layout() {
        let rows = RecipeShelfRows.rows(aspects: [Self.tall, Self.tall, Self.tall, Self.wide, Self.tall, 1])
        #expect(rows == [.tiles([0, 1, 2]), .wide(3), .tiles([4, 5])])
    }

    @Test("A wide poster met mid-row waits for that row to fill, so no row has a gap")
    func waitsForRow() {
        let rows = RecipeShelfRows.rows(aspects: [Self.tall, Self.wide, Self.tall, Self.tall, Self.tall])
        #expect(rows == [.tiles([0, 2, 3]), .wide(1), .tiles([4])])
    }

    @Test("Wide posters still waiting at the end follow the last row")
    func trailingWide() {
        let rows = RecipeShelfRows.rows(aspects: [Self.wide, Self.tall, Self.wide])
        #expect(rows == [.wide(0), .tiles([1]), .wide(2)])
    }
}
