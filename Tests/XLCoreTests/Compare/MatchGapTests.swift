import Testing

@testable import XLCore

/// Empty lines keep their places: no more lines came than the data behind them moved.
@Suite("Match: empty lines")
struct MatchGapTests {
    /// A table of four columns in C:F, rows 3...22; A and B, rows 1 and 2 are empty.
    private static func table() -> [[Any?]] {
        [[], []]
            + (1...20).map { [nil, nil, "товар \($0)", $0 * 3, $0 * $0, "место \($0 * 7)"] as [Any?] }
    }

    @Test func columnAmongEmptyOnes() throws {
        var new = Self.table().map { row -> [Any?] in
            row.isEmpty ? [] : Array(row[0..<2]) + [nil] + Array(row[2...])
        }
        new[0] = [nil, nil, "новый столбец"]
        new.insert(["слева", "рядом"], at: 11)
        check(try TestBook(Self.table(), new).words(), ["row added 0>12", "column added 0>3"])
        check(try TestBook(new, Self.table()).words(), ["row removed 12>0", "column removed 3>0"])
    }

    @Test func emptyColumnsAreFilledAtTheirPlace() throws {
        var new = Self.table()
        new[5][0] = "а"
        new[6][0] = "б"
        new[7][0] = "в"
        check(try TestBook(Self.table(), new).words(), ["filled A6>A6", "filled A7>A7", "filled A8>A8"])
        check(try TestBook(new, Self.table()).words(), ["cleared A6>A6", "cleared A7>A7", "cleared A8>A8"])
    }

    @Test func emptyRowIsFilledAtItsPlace() throws {
        var old = Self.table()
        old.insert([], at: 10)
        var new = old
        new[10] = [nil, nil, "вписано", 5]
        new[0] = [nil, nil, "заголовок"]
        check(try TestBook(old, new).words(), ["filled C1>C1", "filled C11>C11", "filled D11>D11"])
        check(try TestBook(new, old).words(), ["cleared C1>C1", "cleared C11>C11", "cleared D11>D11"])
    }

    @Test func rowInsertedNextToAnEmptyOne() throws {
        var old = Self.table()
        old.insert([], at: 10)
        var new = old
        new.insert([nil, nil, "вставлено", 5], at: 10)
        check(try TestBook(old, new).words(), ["row added 0>11"])
        check(try TestBook(new, old).words(), ["row removed 11>0"])
    }

    @Test func emptyRowThatCameBetweenOthers() throws {
        var new = Self.table()
        new.insert([], at: 10)
        check(try TestBook(Self.table(), new).words(), ["row added 0>11"])
        check(try TestBook(new, Self.table()).words(), ["row removed 11>0"])
        // the whole table one row down, and only the empty rows under it
        check(try TestBook(Self.table(), [[]] + Self.table()).words(), ["row added 0>3"])
        check(try TestBook(Self.table(), Self.table() + [[], []]).words(), [])
        let wide = Self.table().map { row in row.isEmpty ? [] : Array(row[0..<4]) + [nil] + Array(row[4...]) }
        check(try TestBook(Self.table(), wide).words(), ["column added 0>5"])
        // one number moved up by hand
        check(try TestBook([[], [], [nil, 5]], [[], [nil, 5]]).words(), ["row removed 2>0"])
    }

    @Test func lastCellsClearedAreTold() throws {
        let table = Self.table()
        var old = table
        old += [[], [], [nil, nil, nil, nil, nil, nil, nil, "заметка"]]
        check(try TestBook(old, table).words(), ["row removed 25>0"])
        check(try TestBook(table, old).words(), ["row added 0>25"])
    }

    @Test func numbersTypedInAreExact() throws {
        check(try TestBook([["а", 304_500_116_000_157]], [["а", 304_500_116_000_158]]).words(), ["value B1>B1"])
    }

    @Test func ofEqualRowsTheOneAtItsPlaceStays() throws {
        check(try TestBook([[true], [true]], [[true]]).words(), ["row removed 2>0"])
        check(try TestBook([[7], [7], [7]], [[], [7], [7]]).words(), ["cleared A1>A1"])
    }

    /// One formula of many references in many cells: what it looks like is found once.
    @Test func longFormulaInManyCells() throws {
        func sheet(_ pool: ComparePool, _ rows: [Int]) -> SheetGrid {
            let formula = pool.number("SUM(" + repeatElement("A:A", count: 4_000).joined(separator: ",") + ")")
            var grid = SheetGrid(name: "Лист1", sheetID: 1, state: .visible)
            for (index, row) in rows.enumerated() {
                grid.cells.append(GridCell(row: Int32(index + 1), column: 1, value: .number(Double(row))))
                grid.cells.append(GridCell(row: Int32(index + 1), column: 2, value: .number(1), formula: formula))
            }
            return grid
        }
        var book = TestBook()
        let rows = Array(1...100_000)
        book.old.sheets = [sheet(book.pool, rows)]
        book.new.sheets = [sheet(book.pool, [0] + rows)]
        check(try book.words(), ["row added 0>1"])
    }

    private static func area(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32) -> GridArea {
        GridArea(firstRow: a, firstColumn: b, lastRow: c, lastColumn: d)
    }

    @Test func mergesGoWithRemovedLines() throws {
        var new = Self.table()
        new.remove(at: 9)
        var book = TestBook(Self.table(), new)
        // D10:D11 had two cells; E10:F10 stood in the row; C9:C11 lost one of three; C15:D15 was taken apart
        book.old.sheets[0].merges = [
            Self.area(10, 4, 11, 4), Self.area(10, 5, 10, 6), Self.area(9, 3, 11, 3), Self.area(15, 3, 15, 4),
        ]
        book.new.sheets[0].merges = [Self.area(9, 3, 10, 3)]
        check(try book.words(), ["row removed 10>0", "merge C15:D15 C15:D15>-"])
        (book.old, book.new) = (book.new, book.old)
        check(try book.words(), ["row added 0>10", "merge D10:D11 ->D10:D11", "merge C15:D15 ->C15:D15"])
    }

    @Test func mergeOverTheLastColumnThatWent() throws {
        var old = Self.table()
        old[4].append("один")
        var book = TestBook(old, Self.table())
        book.old.sheets[0].merges = [Self.area(1, 3, 1, 7), Self.area(8, 6, 8, 7), Self.area(12, 7, 14, 7)]
        book.new.sheets[0].merges = [Self.area(1, 3, 1, 6)]
        check(try book.words(), ["cleared G5>G5"])
        // the column is still there: a shorter area is an edit
        book.new.sheets[0].cells = book.old.sheets[0].cells
        check(
            try book.words(),
            ["merge C1:F1 C1:G1>C1:F1", "merge F8:G8 F8:G8>-", "merge G12:G14 G12:G14>-"])
    }
}
