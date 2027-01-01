import Testing

@testable import XLCore

@Suite("Match: sheets, formulas, names") struct MatchBookTests {
    private static func table(_ prefix: String, _ count: Int = 20) -> [[Any?]] {
        [["Имя", "Шт"]] + (1...count).map { ["\(prefix)-\($0)", $0 * 7 + prefix.utf8.count * 1000] }
    }

    private static func words(_ diff: BookDiff) -> [String] {
        diff.sheets.map { sheet in
            var words = "\(sheet.kind) \(sheet.oldName ?? "-")>\(sheet.newName ?? "-")"
            if sheet.isMoved { words += " moved" }
            if sheet.isStateChanged { words += " state" }
            if sheet.isOpaque { words += " opaque" }
            return words
        }
    }

    // MARK: sheets

    @Test func sheetsByNameWhateverTheCase() throws {
        let book = TestBook(
            old: [("Итог", Self.table("a")), ("Data", Self.table("b"))],
            new: [("ИТОГ", Self.table("a")), ("data", Self.table("b"))])
        let diff = try book.compare()
        #expect(Self.words(diff) == ["matched Итог>ИТОГ", "matched Data>data"])
        #expect(diff.sheets.allSatisfy { $0.isRenamed && $0.counts.edits == 0 })
    }

    @Test func renamedSheetIsNotARemovedOne() throws {
        var rows = Self.table("a")
        rows[3][1] = 5
        var book = TestBook(
            old: [("Лист1", Self.table("a")), ("Лист2", Self.table("bb"))],
            new: [("Январь", rows), ("Лист2", Self.table("bb"))])
        #expect(Self.words(try book.compare()) == ["matched Лист1>Январь", "matched Лист2>Лист2"])
        #expect(try book.compare().sheets[0].counts[.value] == 1)
        // another number as well: only what is in it tells
        book.new.sheets[0].sheetID = 40
        #expect(Self.words(try book.compare()) == ["matched Лист1>Январь", "matched Лист2>Лист2"])
    }

    @Test func otherSheetWithTheSameNumberIsAnotherSheet() throws {
        let book = TestBook(
            old: [("Январь", Self.table("январь")), ("Итог", Self.table("и"))],
            new: [("Февраль", Self.table("фев")), ("Итог", Self.table("и"))])
        #expect(Self.words(try book.compare()) == ["removed Январь>-", "added ->Февраль", "matched Итог>Итог"])
    }

    @Test func movedAndAddedSheets() throws {
        func sheets(_ names: [String]) -> [(String, [[Any?]])] { names.map { ($0, Self.table($0)) } }
        var book = TestBook(old: sheets(["A", "BB", "CCC"]), new: sheets(["CCC", "A", "BB"]))
        #expect(Self.words(try book.compare()) == ["matched CCC>CCC moved", "matched A>A", "matched BB>BB"])
        book = TestBook(old: sheets(["A", "BB", "CCC"]), new: sheets(["DDDD", "A", "CCC"]))
        #expect(
            Self.words(try book.compare()) == ["added ->DDDD", "matched A>A", "removed BB>-", "matched CCC>CCC"])
    }

    @Test func statesAndSheetsWithoutCells() throws {
        var book = TestBook(
            old: [("A", Self.table("a")), ("Диаграмма", []), ("C", Self.table("c"))],
            new: [("A", Self.table("a")), ("Диаграмма", []), ("C", Self.table("d"))])
        book.old.sheets[1].isOpaque = true
        book.new.sheets[1].isOpaque = true
        book.new.sheets[0].state = .hidden
        book.new.sheets[2].isUnread = true
        book.new.sheets[2].isOpaque = true
        var diff = try book.compare()
        #expect(Self.words(diff) == ["matched A>A state", "matched Диаграмма>Диаграмма opaque", "matched C>C opaque"])
        #expect(diff.cautions == [.sheetUnread])
        #expect(diff.sheets[2].counts.edits == 0)
        // only its notes are broken
        book.new.sheets[2].isOpaque = false
        diff = try book.compare()
        #expect(diff.cautions == [.sheetUnread] && diff.sheets[2].counts.edits > 0 && !diff.sheets[2].isOpaque)
    }

    // MARK: formulas

    /// The sheet `Data` has a row inserted at 3 and a column at B; the formula stands in a sheet that did not change.
    private static func formula(
        _ old: String, _ new: String, name: String = "Data", newName: String = "Data"
    ) throws -> [String] {
        func rows(_ isNew: Bool) -> [[Any?]] {
            (1...9).filter { isNew || $0 != 3 }.map { row in
                isNew ? ["k\(row)", "new\(row)", row * 10, row * 1000] : ["k\(row)", row * 10, row * 1000]
            }
        }
        let book = TestBook(
            old: [("S", [["x", "=" + old + "|1"]]), (name, rows(false))],
            new: [("S", [["x", "=" + new + "|1"]]), (newName, rows(true))])
        return try book.words()
    }

    @Test(arguments: [
        ("Data!B5", "Data!C6"), ("data!$B$5", "DATA!$C$6"), ("'Data'!B2", "Data!C2"),
        ("SUM(Data!B2:B8)", "sum(Data!C2:C9)"),
        ("SUM(Data!B:B)", "SUM(Data!C:C)"), ("SUM(Data!A:C)", "SUM(Data!A:D)"), ("SUM(Data!5:5)", "SUM(Data!6:6)"),
        ("SUM(Data!2:4)", "SUM(Data!2:5)"), ("SUM(Data!A1:C8)", "SUM(Data!A1:D9)"), ("A1 & Data!B5", "A1&Data!C6"),
        ("SUM(Data!B2:B200)", "SUM(Data!C2:C201)"), ("SUM(Data!B2:B1048576)", "SUM(Data!C2:C1048576)"),
        ("Data!B5&\"B5\"", "Data!C6&\"B5\""), ("[1]Data!B5", "[1]Data!B5"),
        ("'[Prices.xlsx]Data'!B5", "'[prices.xlsx]Data'!B5"), ("SUM(S:Data!B5)", "SUM(S:Data!B5)"),
        ("IF(A1=1,Data!B5,\"да\")", "if(A1=1, Data!C6, \"да\")"), ("Ставка*Data!B5", "ставка*Data!C6"),
        ("SUM(Data!B5:B2)", "SUM(Data!C2:C6)"),
    ]) func referencesThatFollowTheirCells(_ old: String, _ new: String) throws {
        #expect(try Self.formula(old, new) == [])
    }

    @Test(arguments: [
        ("Data!B5", "Data!B5"), ("Data!B5", "Data!C7"), ("Data!B5", "Data!$C$6"), ("Data!B5", "S!C6"),
        ("SUM(Data!B2:B8)", "SUM(Data!C2:C8)"), ("SUM(Data!B2:B8)", "AVERAGE(Data!C2:C9)"),
        ("SUM(Data!B:B)", "SUM(Data!D:D)"),
        ("Data!B5&\"b5\"", "Data!C6&\"B5\""), ("Data!B5&\"a b\"", "Data!C6&\"ab\""), ("[1]Data!B5", "[1]Data!C6"),
        ("[1]Data!B5", "[2]Data!B5"), ("'[a.xlsx]Data'!B5", "'[a.xlsx]Data'!C6"),
        ("'[a.xlsx]Data'!B5", "'[b.xlsx]Data'!B5"),
        ("Data!B5", "Data!#REF!"), ("Data!B5+1", "Data!C6+2"), ("A1", "B1"),
    ]) func referencesToSomethingElse(_ old: String, _ new: String) throws {
        #expect(try Self.formula(old, new) == ["formula B1>B1"])
    }

    @Test func referencesFollowARenamedSheet() throws {
        #expect(try Self.formula("'Мой лист'!B5", "Итог!C6", name: "Мой лист", newName: "Итог") == [])
        #expect(try Self.formula("'It''s'!B5", "'O''K'!C6", name: "It's", newName: "O'K") == [])
        #expect(try Self.formula("Data!Ставка", "Итог!Ставка", newName: "Итог") == [])
        #expect(try Self.formula("Data!B5", "Data!C6", newName: "Итог") == ["formula B1>B1"])
    }

    @Test func runningTotalGoesOnThroughAnInsertedRow() throws {
        let old: [[Any?]] = (1...8).map { ["p\($0)", $0 * 5, $0 == 1 ? "=B1|5" : "=C\($0 - 1)+B\($0)|\($0)"] }
        var new: [[Any?]] = (1...9).map { ["p\($0)", $0 * 5, $0 == 1 ? "=B1|5" : "=C\($0 - 1)+B\($0)|\($0)"] }
        for index in 4..<9 {
            new[index][0] = index == 4 ? "ещё" : "p\(index)"
            new[index][1] = index == 4 ? 3 : index * 5
            new[index][2] = "=C\(index)+B\(index + 1)|\(index == 4 ? 3 : index)"
        }
        check(try TestBook(old, new).words(), ["row added 0>5"])
    }

    @Test func sortingLeavesTextsOfReferencesFromOtherSheets() throws {
        let rows: [[Any?]] = (1...10).map { ["p\($0)", $0 * 5] }
        let book = TestBook(
            old: [("S", [["x", "=Data!B2|10"]]), ("Data", rows)],
            new: [("S", [["x", "=Data!B2|45"]]), ("Data", rows.reversed())])
        check(try book.words(), ["recalculated B1>B1"])
    }

    // MARK: notes, merges, names, objects

    private static func note(_ row: Int32, _ column: Int32, _ text: String, _ pool: ComparePool) -> GridNote {
        GridNote(row: row, column: column, text: pool.number(text))
    }

    private static func withRow() -> TestBook {
        var new = table("a")
        new.insert(["новая", 1], at: 5)
        return TestBook(table("a"), new)
    }

    @Test func notesFollowTheirCells() throws {
        var book = Self.withRow()
        let pool = book.pool
        book.old.sheets[0].notes = [
            Self.note(2, 1, "а", pool), Self.note(8, 2, "б", pool), Self.note(9, 2, "в", pool),
            Self.note(40, 7, "г", pool),
        ]
        book.new.sheets[0].notes = [
            Self.note(2, 1, "а", pool), Self.note(3, 1, "д", pool), Self.note(9, 2, "б!", pool),
            Self.note(41, 7, "г", pool),
        ]
        check(
            try book.words(), ["row added 0>6", "note A3 ->д", "note B9 б>б!", "note B9 в>-"])
        #expect(try book.compare().sheets[0].counts.notes == 3)
    }

    @Test func mergesFollowTheirCells() throws {
        var book = Self.withRow()
        func area(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32) -> GridArea {
            GridArea(firstRow: a, firstColumn: b, lastRow: c, lastColumn: d)
        }
        book.old.sheets[0].merges = [area(1, 1, 1, 2), area(4, 1, 8, 1), area(10, 1, 10, 2), area(12, 1, 12, 2)]
        book.new.sheets[0].merges = [area(1, 1, 1, 2), area(4, 1, 9, 1), area(11, 1, 12, 2), area(15, 1, 15, 2)]
        check(
            try book.words(),
            [
                "row added 0>6", "merge A11:B12 A10:B10>A11:B12", "merge A12:B12 A12:B12>-", "merge A15:B15 ->A15:B15",
            ])
    }

    @Test func mergeWrittenTwiceIsOne() throws {
        var book = TestBook(Self.table("a"), Self.table("a"))
        let area = GridArea(firstRow: 2, firstColumn: 1, lastRow: 2, lastColumn: 2)
        book.old.sheets[0].merges = [area, area]
        book.new.sheets[0].merges = [area]
        check(try book.words(), [])
    }

    @Test func names() throws {
        var book = Self.withRow()
        book.old.names = [
            GridName(name: "Итог", sheet: nil, body: "Лист1!$B$2:$B$21"),
            GridName(name: "Курс", sheet: nil, body: "90"), GridName(name: "Старое", sheet: nil, body: "1"),
            GridName(name: "_xlnm.Print_Area", sheet: "Лист1", body: "Лист1!$A$1:$B$21"),
            GridName(name: "Ячейка", sheet: "Лист1", body: "Лист1!$B$8"),
        ]
        book.new.names = [
            GridName(name: "итог", sheet: nil, body: "Лист1!$B$2:$B$22"),
            GridName(name: "Курс", sheet: nil, body: "95"),
            GridName(name: "_xlnm.Print_Area", sheet: "Лист1", body: "Лист1!$A$1:$B$22"),
            GridName(name: "Ячейка", sheet: "Лист1", body: "Лист1!$B$8"),
            GridName(name: "Новое", sheet: nil, body: "2"),
        ]
        var diff = try book.compare()
        #expect(
            diff.names == [
                TextChange(place: "Курс", before: "90", after: "95"),
                TextChange(place: "Лист1!Ячейка", before: "Лист1!$B$8", after: "Лист1!$B$8"),
                TextChange(place: "Новое", before: nil, after: "2"),
                TextChange(place: "Старое", before: "1", after: nil),
            ])
        book.options.listLimit = 2
        diff = try book.compare()
        #expect(diff.names.count == 2 && diff.nameCount == 4 && diff.cautions == [.listsCut])
    }

    @Test func objectsAndDates() throws {
        var book = TestBook(Self.table("a"), Self.table("a"))
        book.old.objects = [
            .charts: GridObject(count: 2, digest: [1]), .pictures: GridObject(count: 1, digest: []),
            .macros: GridObject(count: 1, digest: [1]), .tables: GridObject(count: 1, digest: [5]),
        ]
        book.new.objects = [
            .charts: GridObject(count: 2, digest: [2]), .pictures: GridObject(count: 1, digest: [7]),
            .pivotTables: GridObject(count: 1, digest: [3]), .tables: GridObject(count: 1, digest: [5]),
        ]
        book.new.usesDate1904 = true
        let diff = try book.compare()
        #expect(
            diff.objects == [
                ObjectChange(object: .charts, kind: .changed, before: 2, after: 2),
                ObjectChange(object: .pivotTables, kind: .added, before: 0, after: 1),
                ObjectChange(object: .macros, kind: .removed, before: 1, after: 0),
            ])
        #expect(diff.cautions == [.dateSystems])
    }
}
