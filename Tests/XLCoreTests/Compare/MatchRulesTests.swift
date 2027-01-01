import Testing

@testable import XLCore

/// A book of a test, written row by row. `"=B2*2"`: a formula; `"=B2*2|10"`: with its result; numbers and texts as
/// they are; nil and "": nothing.
struct TestBook {
    static func sheet(_ rows: [[Any?]], from row: Int = 1, column: Int = 1) -> TestSheet {
        var sheet = TestSheet()
        for (index, cells) in rows.enumerated() {
            for (place, cell) in cells.enumerated() { set(&sheet, row + index, column + place, cell) }
        }
        return sheet
    }

    static func set(_ sheet: inout TestSheet, _ row: Int, _ column: Int, _ cell: Any?) {
        switch cell {
        case let number as Int: sheet[row, column] = .number(Double(number))
        case let number as Double: sheet[row, column] = .number(number)
        case let flag as Bool: sheet[row, column] = .boolean(flag)
        case let text as String where text.hasPrefix("="):
            let parts = text.dropFirst().split(separator: "|", maxSplits: 1)
            let value = parts.count > 1 ? Double(parts[1]).map(TestSheet.Value.number) ?? .text(String(parts[1])) : nil
            sheet.set(row, column, value, formula: String(parts[0]))
        case let text as String where !text.isEmpty: sheet[row, column] = .text(text)
        default: break
        }
    }

    var pool = ComparePool()
    var old = BookGrid()
    var new = BookGrid()
    var options = BookCompareOptions()

    init() {}

    /// One sheet in each book.
    init(_ old: [[Any?]], _ new: [[Any?]]) {
        self.old.sheets = [Self.sheet(old).grid(pool: pool)]
        self.new.sheets = [Self.sheet(new).grid(pool: pool)]
    }

    /// Sheets by name, numbered in their order.
    init(old: [(String, [[Any?]])], new: [(String, [[Any?]])]) {
        for (index, sheet) in old.enumerated() {
            self.old.sheets.append(Self.sheet(sheet.1).grid(sheet.0, id: index + 1, pool: pool))
        }
        for (index, sheet) in new.enumerated() {
            self.new.sheets.append(Self.sheet(sheet.1).grid(sheet.0, id: index + 1, pool: pool))
        }
    }

    func compare() throws -> BookDiff {
        try BookMatcher.match(old: old, new: new, pool: pool, options: options) { _ in }
    }

    /// Everything about the sheet in short words.
    func words(_ sheet: Int = 0) throws -> [String] {
        let diff = try compare()
        guard diff.sheets.indices.contains(sheet) else { return ["no sheet"] }
        return Self.words(diff.sheets[sheet])
    }

    static func words(_ diff: SheetDiff) -> [String] {
        diff.cells.map { "\($0.kind) \($0.old.text)>\($0.new.text)" }
            + diff.rows.map { "row \($0.kind) \($0.old ?? 0)>\($0.new ?? 0)" }
            + diff.columns.map { "column \($0.kind) \($0.old ?? 0)>\($0.new ?? 0)" }
            + diff.notes.map { "note \($0.place) \($0.before ?? "-")>\($0.after ?? "-")" }
            + diff.merges.map { "merge \($0.place) \($0.before ?? "-")>\($0.after ?? "-")" }
    }
}

/// An expectation that shows what was found.
func check(_ found: [String], _ expected: [String], at location: SourceLocation = #_sourceLocation) {
    #expect(found == expected, "found: \(found)", sourceLocation: location)
}

private var goods: [[Any?]] {
    [
        ["Код", "Имя", "Кол-во", "Цена", "Сумма"],
        ["А-1", "кабель", 5, 100, "=C2*D2|500"],
        ["А-2", "труба", 7, 20, "=C3*D3|140"],
        ["А-3", "щит", 2, 900, "=C4*D4|1800"],
        ["А-4", "короб", 11, 15, "=C5*D5|165"],
        ["А-5", "муфта", 3, 70, "=C6*D6|210"],
        [nil, "Итого", nil, nil, "=SUM(E2:E6)|2815"],
    ]
}

@Suite("Match: lines and cells") struct MatchRulesTests {
    @Test func bookWithItselfHasNoDifference() throws {
        let book = TestBook(goods, goods)
        let diff = try book.compare()
        #expect(!diff.hasEdits)
        #expect(diff.sheets.count == 1 && diff.sheets[0].counts == SheetDiff.Counts())
        #expect(diff.cautions.isEmpty)
    }

    @Test func insertedRowMovesNothingElse() throws {
        var rows = goods
        rows.insert(["А-9", "насос", 1, 50, "=C4*D4|50"], at: 3)
        rows[4][4] = "=C5*D5|1800"
        rows[5][4] = "=C6*D6|165"
        rows[6][4] = "=C7*D7|210"
        rows[7][4] = "=SUM(E2:E7)|2865"
        check(try TestBook(goods, rows).words(), ["recalculated E7>E8", "row added 0>4"])
        check(try TestBook(rows, goods).words(), ["recalculated E8>E7", "row removed 4>0"])
    }

    @Test(arguments: ["=SUM(E2:E7)|2865", "=SUM(E2:E6)|2865"])
    func rowAtTheEdgeOfASumIsTheSameFormula(_ sum: String) throws {
        var rows = goods
        rows.insert(["А-9", "насос", 1, 50, "=C7*D7|50"], at: 6)
        rows[7][4] = sum
        check(try TestBook(goods, rows).words(), ["recalculated E7>E8", "row added 0>7"])
    }

    @Test func shorterSumIsAnotherFormula() throws {
        var rows = goods
        rows[6][4] = "=SUM(E2:E5)|2605"
        check(try TestBook(goods, rows).words(), ["formula E7>E7"])
        rows[6][4] = "=SUM(E2:E20)|2815"
        check(try TestBook(goods, rows).words(), ["formula E7>E7"])
    }

    @Test func formulaThatDidNotFollowItsRowIsAnotherOne() throws {
        var rows = goods
        rows.insert(["А-9", "насос", 1, 50, 50], at: 1)
        check(
            try TestBook(goods, rows).words(),
            [
                "formula E2>E3", "formula E3>E4", "formula E4>E5", "formula E5>E6", "formula E6>E7", "formula E7>E8",
                "row added 0>2",
            ])
    }

    @Test func insertedColumnWithEdits() throws {
        var rows = goods.map { row in Array(row[..<2]) + [row[1] == nil ? nil : "шт"] + Array(row[2...]) }
        rows[0][2] = "Ед."
        for index in 1...5 { rows[index][5] = "=D\(index + 1)*E\(index + 1)|\(500)" }
        rows[1][5] = "=D2*E2|500"
        rows[2][5] = "=D3*E3|140"
        rows[3][5] = "=D4*E4|1800"
        rows[4][5] = "=D5*E5|165"
        rows[5][5] = "=D6*E6|210"
        rows[6][5] = "=SUM(F2:F6)|2815"
        check(try TestBook(goods, rows).words(), ["column added 0>3"])
        rows[3][1] = "щит новый"
        rows[4][4] = 16
        check(try TestBook(goods, rows).words(), ["value B4>B4", "value D5>E5", "column added 0>3"])
        check(try TestBook(rows, goods).words(), ["value B4>B4", "value E5>D5", "column removed 3>0"])
    }

    @Test func sortedRowsAreMovedAndAnEditOfOneIsToldToo() throws {
        let order = [0, 3, 1, 2, 5, 4, 6]
        var rows = order.map { goods[$0] }
        let results = [500, 140, 1800, 165, 210]
        for index in 1...5 { rows[index][4] = "=C\(index + 1)*D\(index + 1)|\(results[order[index] - 1])" }
        rows[1][2] = 4
        rows[1][4] = "=C2*D2|3600"
        rows[6][4] = "=SUM(E2:E6)|4615"
        check(
            try TestBook(goods, rows).words(),
            [
                "value C4>C2", "recalculated E4>E2", "recalculated E7>E7", "row moved 4>2", "row moved 5>6",
            ])
    }

    @Test func movedColumn() throws {
        let rows = goods.map { [$0[0], $0[2], $0[3], $0[4], $0[1]] }
        var new = rows
        for index in 1...5 { new[index][3] = (goods[index][4] as? String)?.replacingABC() }
        new[6][3] = "=SUM(D2:D6)|2815"
        check(try TestBook(goods, new).words(), ["column moved 2>5"])
    }

    @Test func kindsOfCellChanges() throws {
        var rows = goods
        rows[1][4] = 500
        rows[2][2] = nil
        rows[2][4] = "=C3*D3|0"
        rows[3][2] = "=1+1|2"
        rows[6][2] = "28 шт"
        rows[4][4] = "=C5*D5*2|330"
        rows[5][3] = "70"
        check(
            try TestBook(goods, rows).words(),
            [
                "formulaToValue E2>E2", "cleared C3>C3", "recalculated E3>E3", "valueToFormula C4>C4",
                "formula E5>E5", "value D6>D6", "filled C7>C7",
            ])
    }

    @Test func resultsThatDifferInTheLastDigitOnlyAreEqual() throws {
        let old: [[Any?]] = [["a", 0.1 + 0.2, 1e15], ["b", "=A1|0", 1.0], ["c", 1e-20, 2]]
        let new: [[Any?]] = [["a", 0.3, 1e15 + 1000], ["b", "=A1|2e-15", 1 + 1e-12], ["c", 2e-20, 2]]
        check(try TestBook(old, new).words(), ["value B1>B1", "value C1>C1", "value C2>C2", "value B3>B3"])
    }

    @Test func textWithoutLettersIsAValue() throws {
        var book = TestBook([["a", nil], ["b", "=A1|x"], ["c", 1]], [["a", nil], ["b", "=A1|x"], ["c", 1]])
        let none = GridValue.text(book.pool.number(""))
        book.new.sheets[0].cells.insert(GridCell(row: 1, column: 2, value: none), at: 1)
        book.new.sheets[0].cells[3].value = none
        check(try book.words(), ["filled B1>B1", "recalculated B2>B2"])
        book.old.sheets[0].cells[2].value = .empty
        check(try book.words(), ["filled B1>B1", "recalculated B2>B2"])
    }

    @Test func dateAndNumberOfOneValueAreEqual() throws {
        var book = TestBook([["a", 45_000]], [["a", 45_000]])
        book.new.sheets[0].cells[1].numberKind = .date
        #expect(try !book.compare().hasEdits)
    }

    @Test func looksAreComparedOnlyWhenAsked() throws {
        var book = TestBook(goods, goods)
        book.new.sheets[0].cells[3].look = 7
        book.new.sheets[0].cells.append(GridCell(row: 9, column: 2, value: .empty, look: 7))
        check(try book.words(), [])
        book.options.comparesFormats = true
        check(try book.words(), ["format D1>D1", "format B9>B9"])
        book.new.sheets[0].cells[3].value = .text(book.pool.number("Цена, руб."))
        check(try book.words(), ["value D1>D1", "format B9>B9"])
    }

    @Test func labels() throws {
        let titled: [[Any?]] = [["Ведомость"]] + goods
        var new = titled
        new[3][2] = 8
        new[4][1] = nil
        new[1][3] = "Цена, руб."
        let cells = try TestBook(titled, new).compare().sheets[0].cells
        #expect(cells.map(\.new.text) == ["D2", "C4", "B5"])
        #expect(cells.map(\.rowLabel) == ["Код", "А-2", "А-3"])
        #expect(cells.map(\.columnLabel) == [nil, "Кол-во", "Имя"])
    }

    @Test func noHeadingWhereItIsNotClear() throws {
        let rows: [[Any?]] = [["Иванов", "Москва"], ["Петров", "Тула"], ["Сидоров", "Омск"], ["Орлов", "Псков"]]
        var new = rows
        new[2][1] = "Томск"
        #expect(try TestBook(rows, new).compare().sheets[0].cells.map(\.columnLabel) == [nil])
        let years: [[Any?]] = [["Показатель", 2024, 2025], ["Выручка", 10.5, 11.5], ["Расход", 3.5, 4.5]]
        var other = years
        other[2][2] = 5.5
        #expect(try TestBook(years, other).compare().sheets[0].cells.map(\.columnLabel) == ["2025"])
    }

    @Test func oneRowAndOneCell() throws {
        check(try TestBook([["a", 1, 2]], [["a", 1, 3]]).words(), ["value C1>C1"])
        check(try TestBook([["a"]], [["b"]]).words(), ["value A1>A1"])
        check(try TestBook([[5]], [[6]]).words(), ["value A1>A1"])
        check(try TestBook([], [["b"]]).words(), ["row added 0>1"])
        check(try TestBook([], []).words(), [])
    }

    @Test func textOfOneColumnIsEditedInPlace() throws {
        let rows: [[Any?]] = [["Срок поставки 10 дней"], ["Оплата по счёту"], ["Гарантия два года"]]
        var new = rows
        new[0][0] = "Срок поставки 12 дней"
        new[2][0] = "Гарантия три года"
        check(try TestBook(rows, new).words(), ["value A1>A1", "value A3>A3"])
        new.insert(["Доставка за счёт продавца"], at: 1)
        check(try TestBook(rows, new).words(), ["value A1>A1", "value A3>A4", "row added 0>2"])
    }

    @Test func sheetOfFormulasOnly() throws {
        func rows(_ count: Int) -> [[Any?]] { (1...count).map { ["=Data!A\($0)|\($0 * 11)", "=A\($0)*2|\($0 * 22)"] } }
        func data(_ count: Int) -> [[Any?]] { (1...count).map { ["n\($0)", $0 * 11] } }
        var new = rows(30)
        new.remove(at: 9)
        for index in new.indices { new[index][1] = "=A\(index + 1)*2|\((index < 9 ? index + 1 : index + 2) * 22)" }
        check(
            try TestBook(old: [("S", rows(30)), ("Data", data(30))], new: [("S", new), ("Data", data(30))]).words(),
            ["row removed 10>0"])
        var edited = rows(30)
        edited[4][1] = "=A5*3|165"
        check(
            try TestBook(old: [("S", rows(30)), ("Data", data(30))], new: [("S", edited), ("Data", data(30))]).words(),
            ["formula B5>B5"])
    }

    @Test func emptyRowsBetweenTables() throws {
        let second: [[Any?]] = [["Город", "Людей"], ["Тула", 480], ["Омск", 1100], ["Псков", 190]]
        let old = goods + [[], [], []] + second + [["=SUM(B12:B14)|1770"]]
        var new = goods + [[], [], [], []] + second + [["=SUM(B13:B15)|1770"]]
        check(try TestBook(old, new).words(), ["row added 0>11"])
        new[13][1] = 1200
        new[15][0] = "=SUM(B13:B15)|1870"
        check(try TestBook(old, new).words(), ["value B13>B14", "recalculated A15>A16", "row added 0>11"])
    }

    @Test func tablesSideBySideSortedApart() throws {
        func rows(_ left: [Int], _ right: [Int]) -> [[Any?]] {
            (0..<20).map { ["л-\(left[$0])", left[$0] * 7 + 1000, nil, "п-\(right[$0])", right[$0] * 13 + 5000] }
        }
        let straight = Array(0..<20)
        let old = rows(straight, straight)
        var new = rows(straight.reversed(), straight)
        new[4][4] = 1
        let words = try TestBook(old, new).words()
        #expect(words.filter { !$0.hasPrefix("row moved") } == ["value E5>E5"])
        #expect(words.count == 20)
        // cells inserted into the left table only
        var left = straight
        left.insert(77, at: 5)
        left.removeLast()
        check(try TestBook(old, rows(left, straight)).words(), ["row added 0>6", "row removed 20>0"])
        // a whole row through both is one row
        var whole = old
        whole.insert(["л-88", 88, nil, "п-88", 89], at: 7)
        check(try TestBook(old, whole).words(), ["row added 0>8"])
    }

    @Test func columnFilledAtItsPlaceIsNotAnAddedOne() throws {
        let old = goods.map { [$0[0], $0[1], nil, $0[2]] }
        var new = old
        new[2][2] = "проверить"
        check(try TestBook(old, new).words(), ["filled C3>C3"])
        check(try TestBook(new, old).words(), ["cleared C3>C3"])
        var right = old
        right[1].append("срочно")
        check(try TestBook(old, right).words(), ["filled E2>E2"])
        for index in right.indices where index != 1 { right[index].append("к\(index)") }
        check(try TestBook(old, right).words(), ["column added 0>5"])
    }

    @Test func equalAndEmptyColumnsKeepTheirOrder() throws {
        let old: [[Any?]] = (1...15).map { (row: Int) -> [Any?] in ["н-\(row)", 0, 0, 0, row] }
        let new: [[Any?]] = (1...15).map { (row: Int) -> [Any?] in
            ["н-\(row)", "x-\(row)", 0, 0, 0, row]
        }
        check(try TestBook(old, new).words(), ["column added 0>2"])
    }

    @Test func pricesOfAWholeColumnAreEdits() throws {
        let old: [[Any?]] = [["Имя", "Цена", "Остаток"]] + (1...30).map { ["т\($0)", $0 * 3, $0 + 500] }
        let new: [[Any?]] =
            [["Ряд", "Имя", "Цена", "Остаток"]] + (1...30).map { [$0 * 7000, "т\($0)", $0 * 3 + 1, $0 + 500] }
        let counts = try TestBook(old, new).compare().sheets[0].counts
        #expect(counts[.value] == 30 && counts.columns(.added) == 1 && counts.edits == 31)
    }

    @Test func insertionAmongEqualRows() throws {
        let row: [Any?] = ["пусто", 0, 0]
        let old = [["Шапка", "a", "b"]] + [[Any?]](repeating: row, count: 200)
        var new = old
        new.insert(["новая", 5, 6], at: 100)
        new[40] = ["пусто", 0, 1]
        new.insert(["ещё", 7, 8], at: 180)
        new[150] = ["пусто", 2, 0]
        check(
            try TestBook(old, new).words(),
            [
                "value C41>C41", "value B150>B151", "row added 0>101", "row added 0>181",
            ])
    }

    @Test func editOfOneOfManyEqualRowsMovesNone() throws {
        let row: [Any?] = ["", "-", "-", "-", 0]
        let old = [["Шапка", "a", "b", "c", "d"]] + [[Any?]](repeating: row, count: 12) + [["Итого", 1, 2, 3, 4]]
        for place in 1...12 {
            var new = old
            new[place][4] = 17.5
            check(try TestBook(old, new).words(), ["value E\(place + 1)>E\(place + 1)"])
        }
    }

    @Test func keyColumnDecides() throws {
        let old: [[Any?]] = [
            ["Код", "Имя", "Шт"], ["1", "болт", 5], ["2", "гайка", 6], ["3", "винт", 7], ["", "шайба", 8],
        ]
        let new: [[Any?]] = [
            ["Код", "Имя", "Шт"], ["1", "гайка", 6], ["2", "болт", 5], ["4", "винт", 7], ["", "шайба", 9],
        ]
        var book = TestBook(old, new)
        book.options.keyColumns = ["лист1": 1]
        check(
            try book.words(),
            [
                "value B2>B2", "value C2>C2", "value B3>B3", "value C3>C3", "value C5>C5", "row removed 4>0",
                "row added 0>4",
            ])
        // a repeated key: by what else is equal
        let twice: [[Any?]] = [["Код", "Имя", "Шт"], ["1", "болт", 5], ["1", "гайка", 6], ["2", "винт", 7]]
        let other: [[Any?]] = [["Код", "Имя", "Шт"], ["1", "гайка", 60], ["1", "болт", 5], ["2", "винт", 7]]
        book = TestBook(twice, other)
        book.options.keyColumns = ["Лист1": 1]
        #expect(try book.words().filter { $0.hasPrefix("value") } == ["value C3>C2"])
    }

    @Test func listsAreCutButEverythingIsCounted() throws {
        let old: [[Any?]] = (1...50).map { ["н\($0)", $0, $0 + 100] }
        let new: [[Any?]] = (1...50).map { ["н\($0)", $0, $0 + 200] }
        var book = TestBook(old, new)
        book.options.listLimit = 7
        let diff = try book.compare()
        #expect(diff.sheets[0].cells.count == 7 && diff.sheets[0].counts[.value] == 50)
        #expect(diff.cautions == [.listsCut])
    }

    @Test func cancelledWorkStops() async throws {
        let task = Task { () -> BookCompareError? in
            withUnsafeCurrentTask { $0?.cancel() }
            do throws(BookCompareError) {
                let pool = ComparePool()
                _ = try BookMatcher.match(old: BookGrid(), new: BookGrid(), pool: pool, options: .init()) { _ in }
                return nil
            } catch { return error }
        }
        #expect(await task.value == .cancelled)
    }
}

extension String {
    /// `C2*D2` after column B went behind E.
    fileprivate func replacingABC() -> String {
        String(map { $0 == "C" ? "B" : $0 == "D" ? "C" : $0 == "E" ? "D" : $0 })
    }
}
