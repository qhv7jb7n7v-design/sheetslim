import Testing

@testable import XLCore

/// What the second review of the comparison found.
@Suite("Match: review")
struct MatchReviewTests {
    // MARK: a calculation is no exchange of rows

    /// A calendar without a typed value: today, then a day more in every row, and the day of the week.
    private static func calendar(_ today: Int) -> [[Any?]] {
        (1...31).map { row in
            [
                row == 1 ? "=TODAY()|\(today)" : "=A\(row - 1)+1|\(today + row - 1)",
                "=WEEKDAY(A\(row),2)|\((today + row) % 7 + 1)",
            ]
        }
    }

    @Test func calendarOfAnotherDayHasNoMovedRows() throws {
        for days in [1, 7, 40] {
            let words = try TestBook(Self.calendar(46_000), Self.calendar(46_000 + days)).words()
            #expect(!words.isEmpty && words.allSatisfy { $0.hasPrefix("recalculated") }, "\(days)")
        }
    }

    private static func data(_ order: [Int]) -> [[Any?]] { order.map { ["n\($0)", $0 * 3] } }
    private static func report(_ order: [Int], from row: Int = 1) -> [[Any?]] {
        order.enumerated().map { ["=Data!B\($0.offset + row)|\($0.element * 3)"] }
    }

    @Test func reportOverSortedDataHasNoMovedRows() throws {
        let before = Array(1...20)
        let after = (0..<20).map { ($0 * 7) % 20 + 1 }
        let book = TestBook(
            old: [("Data", Self.data(before)), ("Report", Self.report(before))],
            new: [("Data", Self.data(after)), ("Report", Self.report(after))])
        #expect(try book.compare().sheets[1].counts.rows.isEmpty)
        #expect(try book.words(1).allSatisfy { $0.hasPrefix("recalculated") })
    }

    @Test func reportOverDataWithANewRowIsTheSame() throws {
        let before = Array(1...20)
        var new = Self.data(before)
        new.insert(["новая", 1], at: 9)
        let report = before.map { ["=Data!B\($0 < 10 ? $0 : $0 + 1)|\($0 * 3)"] as [Any?] }
        let book = TestBook(
            old: [("Data", Self.data(before)), ("Report", Self.report(before))],
            new: [("Data", new), ("Report", report)])
        check(try book.words(1), [])
    }

    /// The rows of the report itself changed places: their formulas went with them.
    @Test func sortedReportHasMovedRows() throws {
        let before = Array(1...20)
        let sorted = before.reversed().map { ["=Data!B\($0)|\($0 * 3)"] as [Any?] }
        let book = TestBook(
            old: [("Data", Self.data(before)), ("Report", Self.report(before))],
            new: [("Data", Self.data(before)), ("Report", sorted)])
        #expect(try book.compare().sheets[1].counts.rows == ["moved": 19])
    }

    // MARK: lines painted as a whole

    private static func lines(_ first: Int32, _ last: Int32, _ look: Int32) -> GridLineLooks.Lines {
        GridLineLooks.Lines(first: first, last: last, look: look)
    }

    private static func painted(
        columns: [GridLineLooks.Lines] = [], rows: [GridLineLooks.Lines] = []
    ) -> TestBook {
        let cells = (1...5).map { [$0 * 10, $0 * 10 + 1] as [Any?] }
        var book = TestBook(cells, cells)
        book.options.comparesFormats = true
        book.new.sheets[0].lineLooks.columns = columns
        book.new.sheets[0].lineLooks.rows = rows
        return book
    }

    @Test func paintedEmptyLinesAreTold() throws {
        var column = Self.painted(columns: [Self.lines(3, 3, 7)])
        check(try column.words(), ["format C1>C1"])
        (column.old, column.new) = (column.new, column.old)
        check(try column.words(), ["format C1>C1"])
        check(try Self.painted(rows: [Self.lines(8, 8, 7)]).words(), ["format A8>A8"])
        // beside the cells: the first place where the column itself is seen
        check(try Self.painted(columns: [Self.lines(2, 2, 7)]).words(), ["format B6>B6"])
        check(
            try Self.painted(columns: [Self.lines(3, 5, 7)]).words(), ["format C1>C1", "format D1>D1", "format E1>E1"])
        // to the edge of the sheet, and far from the data
        check(try Self.painted(columns: [Self.lines(3, 16_384, 7)]).words(), ["format C1>C1"])
        check(try Self.painted(columns: [Self.lines(900, 950, 7)]).words(), ["format AHP1>AHP1"])
        check(try Self.painted(rows: [Self.lines(2_000, 1_048_576, 7)]).words(), ["format A2000>A2000"])
        // nothing of it is seen
        check(try Self.painted(columns: [Self.lines(1, 16_384, -1)]).words(), [])
        var unasked = Self.painted(columns: [Self.lines(3, 3, 7)])
        unasked.options.comparesFormats = false
        check(try unasked.words(), [])
    }

    @Test func paintedLineGoesOnWithItsPlace() throws {
        let rows = (1...12).map { ["строка \($0)", $0] as [Any?] }
        var new = rows
        new.insert(["новая", 99], at: 3)
        var book = TestBook(rows, new)
        book.options.comparesFormats = true
        book.old.sheets[0].lineLooks.rows = [Self.lines(9, 9, 7), Self.lines(20, 30, 8)]
        book.new.sheets[0].lineLooks.rows = [Self.lines(10, 10, 7), Self.lines(21, 31, 8)]
        check(try book.words(), ["row added 0>4"])
    }

    // MARK: limits and keys

    /// Tables side by side, each in an order of its own.
    private static func tables(_ count: Int, isSorted: Bool, last: Int32?) -> SheetGrid {
        var grid = SheetGrid(name: "Лист1", sheetID: 1, state: .visible)
        for row in 1...10 {
            for table in 0..<count {
                let value = isSorted ? row : (row * 3 + table) % 11
                let number = Double(table * 1000 + value)
                grid.cells.append(GridCell(row: Int32(row), column: Int32(table * 2 + 1), value: .number(number)))
            }
        }
        if let last { grid.cells.append(GridCell(row: last, column: 1, value: .number(-1))) }
        return grid
    }

    @Test func manyTablesOverALongSheetAreOne() throws {
        func bands(_ last: Int32?) throws -> Int {
            let pool = ComparePool()
            return try LayoutFinder(
                old: GridIndex(Self.tables(200, isSorted: true, last: last).cells),
                new: GridIndex(Self.tables(200, isSorted: false, last: last).cells),
                reader: FormulaReader(pool: pool), pool: pool
            ).find(keyColumn: nil).layout.bands.count
        }
        #expect(try bands(nil) > 1)
        #expect(try bands(1_048_576) == 1)
    }

    @Test func keyColumnWithNothingInItIsTold() throws {
        let rows = (1...6).map { [$0, "n\($0)"] as [Any?] }
        func cautions(_ column: Int, _ sheet: String = "Лист1") throws -> [CompareCaution] {
            var book = TestBook(rows, rows)
            book.options.keyColumns = [sheet: column]
            return try book.compare().cautions
        }
        #expect(try cautions(1).isEmpty)
        #expect(try cautions(26) == [.keyUnused])
        #expect(try cautions(0) == [.keyUnused])
        #expect(try cautions(1, "Нет") == [.keyUnused])
    }
}
