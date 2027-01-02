import Testing

@testable import XLReport

// What the notes of the marked book say (design 10.1, section 6.1).

private typealias Sample = CompareSamples

@Suite struct CompareNotesTests {
    private func marked(
        _ sheets: [SheetDiff], _ language: ReportLanguage = .ru, limit: Int = MarkedSheet.rowLimit
    ) -> MarkedSheet {
        MarkedSheet.make(
            BookDiff(sheets: sheets.map { Sample.counted($0) }), files: CompareFileNames(old: "a", new: "b"),
            language: language, limit: limit)
    }

    private func notes(_ language: ReportLanguage = .ru, _ change: (inout SheetDiff) -> Void) -> [String] {
        var sheet = Sample.matched("S")
        change(&sheet)
        return marked([sheet], language).notes.map { $0.link.address.text + "|" + $0.text }
    }

    private let cells = [
        Sample.cell(.value, 1, 1, Sample.number(1_310.4), Sample.number(987_654)),
        Sample.cell(.value, 12, 2, oldRow: 11, Sample.text("a"), Sample.text("a ")),
        Sample.cell(.formula, 2, 1, Sample.number(1, formula: "A1"), Sample.number(2, formula: "A1*2")),
        Sample.cell(.formulaToValue, 3, 1, Sample.number(5, formula: "B1"), Sample.number(5)),
        Sample.cell(.valueToFormula, 4, 1, Sample.number(5), Sample.number(6, formula: "B1")),
        Sample.cell(.filled, 5, 1, .empty, Sample.text("да\nнет")),
        Sample.cell(.cleared, 6, 1, Sample.text("уточнить"), .empty),
        Sample.cell(.format, 7, 1, Sample.number(1), Sample.number(1)),
        Sample.cell(.recalculated, 8, 1, Sample.number(1, formula: "A1"), Sample.number(2, formula: "A1")),
    ]

    @Test func everyKindOfCell() {
        #expect(
            notes { $0.cells = cells } == [
                "A1|Изменено значение\nБыло: 1310,4\nСтало: 987\u{A0}654",
                "B12|Изменились только пробелы или переносы строк\nБыло: «a»\nСтало: «a »\nРаньше в ячейке B11",
                "A2|Изменена формула\nБыло: =A1 (результат: 1)\nСтало: =A1*2 (результат: 2)",
                "A3|Формула заменена числом\nБыло: =B1 (результат: 5)\nСтало: 5",
                "A4|Значение заменено формулой\nБыло: 5\nСтало: =B1 (результат: 6)",
                "A5|Заполнена пустая ячейка\nСтало: да нет", "A6|Ячейка очищена\nБыло: уточнить",
                "A7|Изменено оформление",
            ])
        #expect(
            notes(.en) { $0.cells = cells } == [
                "A1|Value changed\nBefore: 1310.4\nNow: 987,654",
                "B12|Only spaces or line breaks changed\nBefore: “a”\nNow: “a ”\nWas in cell B11",
                "A2|Formula changed\nBefore: =A1 (result: 1)\nNow: =A1*2 (result: 2)",
                "A3|Formula replaced with a number\nBefore: =B1 (result: 5)\nNow: 5",
                "A4|Value replaced with a formula\nBefore: 5\nNow: =B1 (result: 6)",
                "A5|Empty cell filled in\nNow: да нет", "A6|Cell cleared\nBefore: уточнить", "A7|Formatting changed",
            ])
    }

    /// The first cell with something in it, and the link of the list leads there too.
    @Test func rowsAndColumns() {
        var sheet = Sample.matched("S")
        func placed(_ kind: LineDiff.Kind, _ old: Int?, _ new: Int, _ row: Int, _ column: Int) -> LineDiff {
            let cell = PlacedCell(address: CompareAddress(row: row, column: column), cell: Sample.text("x"))
            return LineDiff(kind: kind, old: old, new: new, preview: [cell])
        }
        sheet.rows = [
            placed(.added, nil, 3, 3, 2), Sample.line(.added, nil, 7), placed(.added, nil, 8, 8, 4),
            placed(.moved, 9, 12, 12, 1), Sample.line(.moved, 20, 30), Sample.line(.moved, 21, 31),
            Sample.line(.removed, 15, nil, Sample.text("gone")),
        ]
        sheet.columns = [
            placed(.added, nil, 5, 2, 5), Sample.line(.added, nil, 10), Sample.line(.added, nil, 11),
            placed(.moved, 14, 13, 4, 13), Sample.line(.moved, 27, 20), Sample.line(.moved, 28, 21),
            Sample.line(.removed, 30, nil),
        ]
        let marked = marked([sheet])
        #expect(
            marked.notes.map { $0.link.address.text + "|" + $0.text } == [
                "B3|Строка добавлена", "D8|Добавлены строки 7–8", "A12|Строка переставлена\nРаньше: строка 9",
                "A30|Переставлены строки 30–31\nРаньше: строки 20–21", "E2|Столбец добавлен",
                "J1|Добавлены столбцы J–K", "M4|Столбец переставлен\nРаньше: столбец N",
                "T1|Переставлены столбцы T–U\nРаньше: столбцы AA–AB",
            ])
        #expect(marked.rows.compactMap(\.link) == marked.notes.map(\.link))
        let english = self.marked([sheet], .en).notes.map(\.text)
        #expect(english[1] == "Rows 7–8 added" && english[2] == "Row moved\nWas row 9")
        #expect(english[3] == "Rows 30–31 moved\nWere rows 20–21" && english[5] == "Columns J–K added")
        #expect(english[6] == "Column moved\nWas column N")
        #expect(english[7] == "Columns T–U moved\nWere columns AA–AB")
    }

    @Test func oneNoteForACell() {
        let all = notes {
            $0.cells = [
                Sample.cell(.value, 5, 1, oldRow: 2, Sample.number(1), Sample.number(2)),
                Sample.cell(.format, 5, 1, oldRow: 2, Sample.number(1), Sample.number(2)),
            ]
            $0.rows = [Sample.line(.moved, 2, 5, Sample.number(2)), Sample.line(.added, nil, 9, Sample.text("a"))]
            $0.columns = [
                LineDiff(
                    kind: .added, old: nil, new: 1,
                    preview: [PlacedCell(address: CompareAddress(row: 9, column: 1), cell: Sample.text("a"))])
            ]
        }
        #expect(
            all == [
                "A5|Изменено значение\nБыло: 1\nСтало: 2\nРаньше в ячейке A2\nСтрока переставлена\nРаньше: строка 2"
                    + "\nИзменено оформление\nРаньше в ячейке A2",
                "A9|Строка добавлена\nСтолбец добавлен",
            ])
    }

    @Test func aLongTextIsCutAndHasNoLinesOfItsOwn() {
        let long = String(repeating: "слово\n", count: 2_000)
        let texts = notes {
            $0.cells = [
                Sample.cell(.value, 1, 1, Sample.text(long + "x"), Sample.text(long + "y")),
                Sample.cell(.filled, 2, 1, .empty, Sample.text(long)),
            ]
        }
        #expect(texts.allSatisfy { $0.count < 500 && $0.contains("…") })
        #expect(texts.map { $0.split(separator: "\n").count } == [3, 2])
        #expect(texts[0].contains("слово x\nСтало: слово ") && texts[0].contains("…") && texts[0].hasSuffix("y"))
    }

    /// The last ones are left out: looks after everything, rows after the cells, the sheets as they stand.
    @Test func theOrder() {
        func sheet(_ name: String) -> SheetDiff {
            var sheet = Sample.matched(name)
            sheet.cells = [
                Sample.cell(.format, 1, 1, .empty, .empty),
                Sample.cell(.value, 2, 1, Sample.number(1), Sample.number(2)),
            ]
            sheet.columns = [Sample.line(.added, nil, 3)]
            sheet.rows = [Sample.line(.added, nil, 4)]
            return sheet
        }
        let sheets = [sheet("B"), sheet("A")]
        func places(_ limit: Int) -> [String] {
            marked(sheets, limit: limit).notes.map { $0.link.sheet + $0.link.address.text }
        }
        let all = ["BA2", "BA4", "BC1", "AA2", "AA4", "AC1", "BA1", "AA1"]
        #expect(places(100) == all && places(5) == Array(all.prefix(5)))
    }

    /// What has no cell of its own, has no note: a sheet, a name, what is gone, what was not read.
    @Test func onlyAtChangedCells() {
        var opaque = Sample.matched("Chart")
        opaque.isOpaque = true
        opaque.cells = cells
        let others = [SheetDiff(kind: .added, newName: "N"), SheetDiff(kind: .removed, oldName: "O"), opaque]
        let none = marked(others)
        #expect(none.notes.isEmpty && !none.intro.contains { $0.contains("римечани") })
        let rich = MarkedSheet.make(Sample.rich, files: CompareFileNames(old: "a", new: "b"), language: .ru)
        #expect(Set(rich.notes.map(\.link)).count == rich.notes.count && rich.noteAuthor == "SheetSlim")
        #expect(Set(rich.notes.map(\.link.sheet)) == ["Смета 2027"])
        #expect(rich.intro.contains { $0.contains("«Рецензирование» → «Удалить»") })
        let plain = MarkedSheet.make(
            Sample.rich, files: CompareFileNames(old: "a", new: "b"), language: .ru, withNotes: false)
        #expect(plain.notes.isEmpty && !plain.intro.contains { $0.contains("Рецензирование") })
        #expect(plain.rows == rich.rows)
    }
}
