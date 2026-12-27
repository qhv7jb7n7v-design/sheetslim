import Testing

@testable import XLCore
@testable import XLPackage

private let part = PartName(rawValue: "/xl/worksheets/sheet1.xml")
private let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"

/// Data in A1:B2; style 0 and 1 look alike, 2 is filled.
private func found(
    _ rows: String, before: String = "", after: String = "", keep: [KeepArea] = [], merged: [CellArea] = [],
    cells: Int64? = nil, damage: ([UInt8]) -> [UInt8] = { $0 }
) throws -> HealListRows.Found {
    let bytes = Array(
        """
        <worksheet xmlns="\(main)">\(before)<sheetData><row r="1"><c r="A1"><v>1</v></c></row>\
        <row r="2"><c r="B2"><v>1</v></c></row>\(rows)</sheetData>\(after)</worksheet>
        """.utf8)
    let basis = SheetBasis(
        boundary: DataBoundary(maxRow: 2, maxColumn: 2), styleClasses: [0, 0, 1], fonts: [.quiet, .quiet, .quiet],
        keep: keep, merged: merged)
    let tally = try SheetCutter.count(basis: basis, input: nil, in: MemoryByteSource(bytes), limits: ReadLimits())
    var counts = tally.cellCounts
    if let cells { counts = CellTrimCounts(cells: cells, rows: counts.rows) }
    let edit = SheetEdit(basis: basis, cells: CellTrim(expected: counts))
    return try HealListRows.read(edit, in: part, limits: ReadLimits()) { MemoryByteSource(damage(bytes)) }
}

private func row(_ number: Int, _ attributes: String = "", _ cells: String = "") -> String {
    "<row r=\"\(number)\"\(attributes)>\(cells.isEmpty ? "<c r=\"A\(number)\"/>" : cells)</row>"
}

@Suite struct HealListRowsTests {
    @Test func neighboursAreOneTask() throws {
        let rows = row(3) + row(4) + row(7) + row(9) + row(10) + row(11)
        #expect(try found(rows) == .init(rows: [3...4, 7...7, 9...11], leftOut: 0))
    }

    /// The gap is not in the plan, so it is not in the list.
    @Test func rowsWithoutCellsAreNoTask() throws {
        #expect(try found(row(3) + "<row r=\"4\"/>" + row(5)) == .init(rows: [3...3, 5...5], leftOut: 0))
    }

    @Test func rowsWithoutNumbers() throws {
        let bare = "<row><c/></row>"
        #expect(try found(bare + bare + row(8) + bare) == .init(rows: [3...4, 8...9], leftOut: 0))
    }

    @Test func aRowThatKeepsACell() throws {
        // a fill in C4 stays, and the row with it; the empty cell next to it goes in a copy
        let rows = row(3) + row(4, "", "<c r=\"A4\"/><c r=\"C4\" s=\"2\"/>") + row(5)
        #expect(try found(rows) == .init(rows: [3...3, 5...5], leftOut: 0))
    }

    /// Clearing would take the look of the row.
    @Test(arguments: [" s=\"1\"", " s=\"2\" customFormat=\"1\"", " customFormat=\"true\"", " s=\"x\""])
    func aRowWithAStyle(_ attributes: String) throws {
        let cell = attributes.contains("2") ? "<c r=\"A3\" s=\"2\"/>" : ""
        let answer = try found(row(3, attributes, cell) + row(4))
        #expect(answer.rows == [4...4])
    }

    @Test func aHeightIsNoStyle() throws {
        #expect(try found(row(3, " ht=\"30\" customHeight=\"1\" hidden=\"1\"")).rows == [3...3])
    }

    /// Excel puts the default style into cleared cells, and the column would lose its look there.
    @Test func aColumnWithAStyle() throws {
        let columns = "<cols><col min=\"9\" max=\"9\" width=\"9\" style=\"2\"/></cols>"
        let answer = try found(row(3) + row(4), before: columns)
        #expect(answer.rows.isEmpty)
        #expect(try found(row(3), before: "<cols><col min=\"9\" max=\"9\" width=\"9\"/></cols>").rows == [3...3])
    }

    @Test func aColumnWithTheDefaultStyle() throws {
        let columns = "<cols><col min=\"9\" max=\"9\" width=\"9\" style=\"0\"/></cols>"
        #expect(try found(row(3), before: columns).rows == [3...3])
    }

    /// Something stands in the row that has no cell there: a link in F4, a merge F5:F8.
    @Test func whatHasNoCells() throws {
        let rows = (3...10).map { row($0) }.joined()
        let link = KeepArea(area: CellArea(firstRow: 4, firstColumn: 6, lastRow: 4, lastColumn: 6), reason: .hyperlink)
        let merge = CellArea(firstRow: 5, firstColumn: 6, lastRow: 8, lastColumn: 6)
        #expect(try found(rows, keep: [link], merged: [merge]) == .init(rows: [3...3, 9...10], leftOut: 5))
    }

    /// Wide areas come before narrow ones, and the end of the longest counts.
    @Test func areasInsideAreas() throws {
        let rows = (3...10).map { row($0) }.joined()
        let areas = [
            KeepArea(area: CellArea(firstRow: 1, firstColumn: 9, lastRow: 7, lastColumn: 9), reason: .table),
            KeepArea(area: CellArea(firstRow: 2, firstColumn: 9, lastRow: 2, lastColumn: 9), reason: .hyperlink),
        ]
        #expect(try found(rows, keep: areas).rows == [8...10])
    }

    /// Excel would clear what this program does not know.
    @Test func foreignMarkupInARow() throws {
        let answer = try found(row(3) + row(4, "", "<c r=\"A4\"/><extLst/>") + row(5))
        #expect(answer.rows == [3...3, 5...5])
    }

    /// After the cells, and found all the same; the rows are told so that somebody can say how many stay.
    @Test func protectedSheets() throws {
        for (attributes, isOn) in [
            ("sheet=\"1\"", true), ("sheet=\"true\" objects=\"1\"", true), ("sheet=\"?\"", true),
            ("sheet=\"0\"", false), ("sheet=\"false\"", false), ("objects=\"1\"", false),
        ] {
            let answer = try found(row(3), after: "<sheetProtection \(attributes)/>")
            #expect(answer == .init(rows: [3...3], leftOut: 0, isProtected: isOn), "\(attributes)")
        }
    }

    @Test func anotherSheetThanThePlans() {
        #expect(throws: HealListError.countsDiffer(part)) { try found(row(3), cells: 7) }
    }

    @Test func brokenMarkup() {
        #expect(throws: HealListError.unreadable(part)) { try found(row(3), damage: { Array($0.dropLast(20)) }) }
    }
}
