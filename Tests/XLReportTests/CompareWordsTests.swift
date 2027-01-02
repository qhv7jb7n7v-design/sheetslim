import Foundation
import Testing

@testable import XLReport

// Words of a comparison (design 10.1, section 7): one source for the screen, the report and the sheet of changes.

private typealias Sample = CompareSamples

private func values(_ language: ReportLanguage = .ru) -> CompareValues { CompareValues(Localizer(language: language)) }

private func shown(_ number: Double, _ kind: CompareNumberKind = .general, _ language: ReportLanguage = .ru) -> String {
    values(language).value(Sample.number(number, kind))
}

/// The words for one changed cell of a sheet "S".
private func line(_ cell: CellDiff, _ language: ReportLanguage = .ru) throws -> CompareLine {
    var sheet = Sample.matched("S")
    sheet.cells = [cell]
    let words = CompareWords.make(BookDiff(sheets: [Sample.counted(sheet)]), language: language)
    return try #require(words.sections.first?.lines.first)
}

private func words(_ change: (inout SheetDiff) -> Void, _ language: ReportLanguage = .ru) -> CompareWords {
    var sheet = Sample.matched("S")
    change(&sheet)
    return CompareWords.make(BookDiff(sheets: [Sample.counted(sheet)]), language: language)
}

@Suite struct CompareValueTests {
    @Test(arguments: [
        (0, "0"), (-0.0, "0"), (1, "1"), (-12.5, "-12,5"), (2026, "2026"), (12_345, "12\u{A0}345"),
        (-1_234_567.891, "-1\u{A0}234\u{A0}567,891"), (100_000, "100\u{A0}000"),
        (1e15, "1\u{A0}000\u{A0}000\u{A0}000\u{A0}000\u{A0}000"),
        // what Excel rounds away
        (0.1 + 0.2, "0,3"), (25.300000000000001, "25,3"), (0.00001, "0,00001"), (1.5e-7, "0,00000015"),
        (1.5e25, "1,5E+25"), (2e-12, "2E-12"), (-1e300, "-1E+300"), (0.99999999999999989, "1"),
        (9_999.9999999999995, "10\u{A0}000"), (.infinity, "inf"),
    ])
    func numbersAreThoseOfExcel(number: Double, text: String) {
        #expect(shown(number) == text)
    }

    @Test func englishNumbers() {
        #expect(shown(1_234_567.5, .general, .en) == "1,234,567.5")
        #expect(shown(0.125, .percent, .en) == "12.5%")
        #expect(shown(46_382.5, .dateTime, .en) == "2026-12-26 12:00")
    }

    @Test(arguments: [
        (0.2, CompareNumberKind.percent, "20%"), (0.07, .percent, "7%"), (1, .percent, "100%"),
        (0.000_5, .percent, "0,05%"), (-0.1, .percent, "-10%"),
        (1, .date, "01.01.1900"), (59, .date, "28.02.1900"), (60, .date, "29.02.1900"), (61, .date, "01.03.1900"),
        (0, .date, "00.01.1900"), (36_526, .date, "01.01.2000"), (45_351, .date, "29.02.2024"),
        (2_958_465, .date, "31.12.9999"), (2_958_466, .date, "2\u{A0}958\u{A0}466"), (-1, .date, "-1"),
        (46_382.75, .date, "26.12.2026"), (46_382.75, .dateTime, "26.12.2026 18:00"),
        (0.5, .time, "12:00"), (0.000_011_574_074_07, .time, "00:00:01"), (1.5, .time, "36:00"),
        (46_382.25, .time, "26.12.2026 06:00"),
        // midnight, by a hair
        (46_382.999_999_999, .dateTime, "27.12.2026 00:00"),
    ])
    func datesAndPercents(number: Double, kind: CompareNumberKind, text: String) {
        #expect(shown(number, kind) == text)
    }

    @Test func differentValuesNeverLookTheSame() {
        func pair(_ old: CompareCell, _ new: CompareCell) -> [String] {
            let pair = values().pair(old, new)
            return [pair.before, pair.after]
        }
        #expect(pair(Sample.number(0.3), Sample.number(0.1 + 0.2)) == ["0,3", "0,30000000000000004"])
        #expect(
            pair(Sample.number(46_382, .date), Sample.number(46_382.5, .date)) == ["26.12.2026", "26.12.2026 12:00:00"])
        #expect(pair(Sample.number(0.5, .time), Sample.number(0.500_001, .time)) == ["0,5", "0,500001"])
        #expect(pair(Sample.text("1 250,5"), Sample.number(1_250.5)) == ["«1 250,5» (текст)", "1250,5"])
        #expect(pair(Sample.text("ИСТИНА"), CompareCell(value: .boolean(true))) == ["«ИСТИНА» (текст)", "ИСТИНА"])
        #expect(pair(Sample.text(""), Sample.text("да")) == ["пусто", "да"])
        // the same number with another format
        #expect(pair(Sample.number(46_382), Sample.number(46_382, .date)) == ["46\u{A0}382", "26.12.2026"])
    }

    @Test func errorsAndLogicalValuesAreInTheLanguageOfTheReport() {
        #expect(values().value(CompareCell(value: .error("#N/A"))) == "#Н/Д")
        #expect(values().value(CompareCell(value: .error("#SPILL!"))) == "#SPILL!")
        #expect(values(.en).value(CompareCell(value: .error("#N/A"))) == "#N/A")
        #expect(values().value(CompareCell(value: .boolean(false))) == "ЛОЖЬ")
        #expect(values(.en).value(CompareCell(value: .boolean(true))) == "TRUE")
    }

    @Test func aLongTextShowsTheDifference() {
        let start = String(repeating: "а", count: 1_000)
        let pair = values().texts(start + "было" + start, start + "стало" + start)
        let head = String(repeating: "а", count: 40)
        #expect(pair.before.hasPrefix(head + "…" + head + "было") && pair.before.hasSuffix("а…"))
        #expect(pair.after.contains("стало") && pair.after.count == CompareValues.textLimit + 2)
        // a tail that was added
        let longer = values().texts(start, start + "хвост")
        #expect(longer.after.hasSuffix("хвост") && !longer.before.contains("х"))
        #expect(longer.before == head + "…" + head)
        // near the beginning nothing is left out there
        #expect(values().texts("б" + start, "в" + start).after.hasPrefix("ваа"))
    }

    /// Н-11: both sides of every cut are whole characters, and no text is longer than before.
    @Test func aCutDoesNotBreakACharacter() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let accent = "е\u{301}"
        let start = String(repeating: family + accent, count: 150)
        let (before, after) = CompareValues.cut(start + "1" + start, start + "2" + start)
        #expect(before != after && before.count == CompareValues.textLimit + 2 && after.count == before.count)
        let whole: Set<Character> = [Character(family), Character(accent), "1", "2", "…"]
        #expect(Set(before + after) == whole)
        // the first of several differences is enough
        let several = CompareValues.cut(start + "1" + start + "1", start + "2" + start + "2")
        #expect(several == (before, after))
    }

    /// Н-11: on the screen what differs is marked, between the equal beginning and the equal end.
    @Test func theDifferingPartOfLongTexts() throws {
        let long = String(repeating: "Кабель 3×2,5 ", count: 4)
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let pair = "\u{1F468}\u{200D}\u{1F469}"
        let cases = [
            ("=" + long + "G2", "=" + long + "G2+1", "", "+1"), (long + "G2+1", long + "G2", "+1", ""),
            (long + "a" + long + "b.", long + "x" + long + "y.", "a" + long + "b", "x" + long + "y"),
            (long + "красный" + long, long + "красивый" + long, "н", "ив"),
            (long + family + long, long + pair + long, family, pair), (long + "е", long + "е\u{301}", "е", "е\u{301}"),
            // the added one is equal to its neighbour
            (long + "11", long + "111", "", "1"), ("короткий", long, "короткий", long),
        ]
        for (before, after, old, new) in cases {
            let found = try #require(CompareDifference(before, after))
            #expect(before[found.before] == old && after[found.after] == new)
        }
        #expect(CompareDifference("было", "стало") == nil && CompareDifference(long, long) == nil)
        let forty = String(repeating: "а", count: 39)
        #expect(CompareDifference(forty + "б", forty + "в") == nil)
        #expect(CompareDifference(forty + "бб", forty + "в") != nil)
    }

    @Test func theDifferencesAreOnlyForTheScreen() {
        let long = (1...20).map { "A\($0)" }.joined(separator: "+")
        var sheet = Sample.matched("S")
        sheet.cells = [
            Sample.cell(.value, 1, 1, Sample.text(long), Sample.text(long + "!")),
            Sample.cell(.value, 2, 1, Sample.text("a"), Sample.text("b")),
            Sample.cell(.filled, 3, 1, .empty, Sample.text(long)),
        ]
        let words = CompareWords.make(BookDiff(sheets: [sheet]), language: .ru)
        #expect(words.sections[0].lines.allSatisfy { $0.difference == nil })
        var marked = words.withDifferences()
        #expect(marked.sections[0].lines.map { $0.difference != nil } == [true, false, false])
        for line in marked.sections[0].lines.indices { marked.sections[0].lines[line].difference = nil }
        #expect(marked == words)
    }

    @Test func aLongFormulaShowsTheDifference() {
        let long = (1...100).map { "A\($0)" }.joined(separator: "+")
        let (before, after) = values().formulas(long + "+B1", long + "+B2")
        #expect(before.hasSuffix("+B1") && after.hasSuffix("+B2") && before.count < 210)
        #expect(
            values().formulas("_xlfn.XLOOKUP(A1,B:B,C:C)", "_xlfn._xlws.FILTER(A:A,B:B)") == (
                "=XLOOKUP(A1,B:B,C:C)", "=FILTER(A:A,B:B)"
            ))
        #expect(values().formulas("_xlfn.F(1)", "F(1)") == ("=_xlfn.F(1)", "=F(1)"))
    }

    @Test func aTextCannotDriveTheTerminal() {
        #expect(values().value(Sample.text("a\u{1B}[31m\nb\u{202E}c")) == "a\u{FFFD}[31m b\u{FFFD}c")
    }
}

@Suite struct CompareWordsTests {
    @Test func spacesAreSaidAndShown() throws {
        let trailing = try line(Sample.cell(.value, 1, 1, Sample.text("Иванов"), Sample.text("Иванов ")))
        #expect(trailing.what == "Изменились только пробелы или переносы строк")
        #expect(trailing.before == "«Иванов»" && trailing.after == "«Иванов »")
        let broken = try line(Sample.cell(.value, 1, 1, Sample.text("a b"), Sample.text("a\r\nb")), .en)
        #expect(broken.what == "Only spaces or line breaks changed")
        #expect(broken.before == "“a b”" && broken.after == "“a↵b”")
        let fixed = try line(Sample.cell(.value, 1, 1, Sample.text("a b"), Sample.text("a\u{A0}b")))
        #expect(fixed.after == "«a°b»")
    }

    @Test func aFormulaTellsItsResultOnlyIfItChanged() throws {
        let (one, two) = (Sample.number(1, formula: "A1"), Sample.number(1, formula: "A2"))
        let same = try line(Sample.cell(.formula, 1, 1, one, two))
        #expect(same.before == "=A1" && same.after == "=A2")
        let other = try line(Sample.cell(.formula, 1, 1, one, Sample.number(2, formula: "A2")))
        #expect(other.before == "=A1 (результат: 1)" && other.after == "=A2 (результат: 2)")
        let none = try line(Sample.cell(.filled, 1, 1, .empty, CompareCell(value: .empty, formula: "A2")))
        #expect(none.before == nil && none.after == "=A2")
    }

    @Test func aFormulaIsReplacedWithANumberATextOrAValue() throws {
        let formula = Sample.number(1, formula: "A1")
        func what(_ after: CompareCell) throws -> String {
            try line(Sample.cell(.formulaToValue, 1, 1, formula, after)).what
        }
        #expect(try what(Sample.number(1)) == "Формула заменена числом")
        #expect(try what(Sample.text("x")) == "Формула заменена текстом")
        #expect(try what(Sample.number(46_382, .date)) == "Формула заменена значением")
        #expect(try what(CompareCell(value: .boolean(true))) == "Формула заменена значением")
    }

    @Test func thePlaceAndTheContext() throws {
        let moved = try line(
            Sample.cell(.value, 12, 2, oldRow: 11, Sample.text("x"), Sample.text("y"), row: "Кабель\nВВГ", column: " "))
        #expect(moved.place == "B12 (раньше B11)" && moved.context == "Кабель ВВГ")
        #expect(moved.link == MarkedSheet.Link(sheet: "S", address: CompareAddress(row: 12, column: 2)))
        // the first text of the row is the cell itself
        let own = try line(Sample.cell(.value, 1, 1, Sample.text("x"), Sample.text("y"), row: "y", column: "Имя"))
        #expect(own.context == "Имя")
    }

    @Test func linesThatStoodTogetherAreOneLine() {
        let words = words {
            $0.rows =
                (14...16).map { (row: Int) in Sample.line(.added, nil, row, Sample.text("п\(row)")) }
                + [Sample.line(.added, nil, 20), Sample.line(.moved, 3, 30), Sample.line(.moved, 4, 31)]
                + [Sample.line(.moved, 9, 32)]
                + (40...79).map { (row: Int) in Sample.line(.removed, row, nil, Sample.text("строка \(row)")) }
            $0.columns = [Sample.line(.removed, 27, nil), Sample.line(.removed, 28, nil)]
        }
        let lines = words.sections[0].lines
        #expect(
            lines.map(\.place) == [
                "Строки 14–16", "Строка 20", "Строки 30–31 (раньше 3–4)", "Строка 32 (раньше 9)",
                "Строки 40–79 старой версии", "Столбцы AA–AB старой версии",
            ])
        #expect(lines.map(\.what).prefix(3) == ["Строки добавлены", "Строка добавлена", "Строки переставлены"])
        #expect(lines[0].after == "п14; п15; п16" && lines[1].after == "пусто")
        #expect(lines[4].before?.hasPrefix("строка 40; строка 41; ") == true)
        #expect(lines[4].before?.hasSuffix("; и ещё 22 строки") == true, "\(lines[4].before ?? "")")
        #expect(lines[4].link == nil && lines[2].link?.address == CompareAddress(row: 30, column: 1))
        #expect(words.summary == "47 строк, 2 столбца")
        #expect(lines[0].link?.address == CompareAddress(row: 14, column: 1))
    }

    @Test(arguments: [
        (1, "Найдено 1 изменение", "1 ячейка"), (2, "Найдено 2 изменения", "2 ячейки"),
        (5, "Найдено 5 изменений", "5 ячеек"), (21, "Найдено 21 изменение", "21 ячейка"),
        (1_112, "Найдено 1\u{A0}112 изменений", "1\u{A0}112 ячеек"),
    ])
    func pluralsAndCuts(number: Int, title: String, summary: String) {
        let words = words { $0.counts.cells["value"] = number }
        #expect(words.title == title && words.summary == summary)
        #expect(words.sections[0].summary == "Изменения: " + summary)
        #expect(words.sections[0].cut != nil && words.sections[0].hasEdits)
    }

    @Test func recalculatedIsNotAnEdit() {
        let words = words { $0.counts.cells["recalculated"] = 3 }
        #expect(words.title == "Правок в значениях и формулах нет" && words.summary == nil)
        #expect(words.recalculated?.hasPrefix("3 ячейки пересчитались сами") == true)
        #expect(words.sections[0].summary == "Правок нет, 3 ячейки пересчитались сами" && !words.sections[0].hasEdits)
        #expect(words.sections[0].cut == "Ещё 3 пересчитанные ячейки в список не вошли")
        #expect(CompareWords.make(CompareSamples.rich, language: .ru).recalculated?.hasPrefix("Ещё 340 ячеек") == true)
    }

    @Test func nothingIsNotPromisedForWhatWasNotRead() {
        let same = BookDiff(sheets: [Sample.matched("S")])
        #expect(CompareWords.make(same, language: .ru).title == "В значениях и формулах отличий нет")
        #expect(CompareWords.make(same, language: .ru).sections[0].summary == "Без изменений")
        var unread = same
        unread.cautions = [.sheetUnread]
        unread.sheets[0].isOpaque = true
        let words = CompareWords.make(unread, language: .ru)
        #expect(words.title == "В значениях и формулах, которые удалось прочитать, отличий нет")
        #expect(words.cautions.count == 1)
        #expect(words.sections[0].summary == "Содержимое этого листа не сравнивали")
    }

    /// A change of what is only counted is an edit too, and a setting has no number to show.
    @Test func changedObjectsAreEdits() {
        let diff = BookDiff(
            sheets: [Sample.matched("S")],
            objects: [
                ObjectChange(object: .dateSystem, kind: .added, before: 0, after: 1),
                ObjectChange(object: .hiddenLines, kind: .changed, before: 3, after: 5),
            ])
        let words = CompareWords.make(diff, language: .ru)
        #expect(words.title == "Найдено 2 изменения")
        #expect(words.summary == "система дат (1900 или 1904), скрытые строки и столбцы")
        // the book itself comes last
        #expect(words.sections.map(\.id) == [1, 0])
        let lines = words.sections[1].lines
        #expect(lines.map(\.what) == ["Даты считаются от другого года", "Скрытые строки или столбцы теперь другие"])
        #expect(lines.map(\.before) == [nil, "3"] && lines.map(\.after) == [nil, "5"])
    }

    /// What can be read comes before what can only be said to have changed (design 10.2, З-9).
    @Test func theOrderOfTheSheets() {
        func sheet(_ name: String, _ change: (inout SheetDiff) -> Void) -> SheetDiff {
            var sheet = Sample.matched(name)
            change(&sheet)
            return Sample.counted(sheet)
        }
        let edit = Sample.cell(.value, 1, 1, Sample.number(1), Sample.number(2))
        let diff = BookDiff(
            sheets: [
                sheet("same") { _ in }, sheet("note") { $0.notes = [TextChange(place: "A1", before: nil, after: "x")] },
                sheet("rows") { $0.rows = [Sample.line(.removed, 1, nil)] }, SheetDiff(kind: .added, newName: "new"),
                sheet("looks") { $0.cells = [Sample.cell(.format, 1, 1, .empty, .empty)] },
                sheet("cells") { $0.cells = [edit] },
            ], objects: [ObjectChange(object: .charts, kind: .changed, before: 2, after: 2)])
        let titles = ["rows", "looks", "cells", "same", "note", "new (новый лист)", "Вся книга"]
        let words = CompareWords.make(diff, language: .ru)
        #expect(words.sections.map(\.title) == titles)
        let marked = MarkedSheet.make(diff, files: CompareFileNames(old: "a", new: "b"), language: .ru)
        #expect(marked.rows.filter(\.isHeading).map { $0.cells[0] } == titles.filter { $0 != "same" })
        #expect(
            words.sections.last?.lines.first?.what
                == "Диаграммы изменились. Что именно, не показываем – сравните на глаз")
        #expect(words.sections.last?.lines.first?.context == nil)
    }

    /// With one sheet in the book it is known where a chart is, and macros are on no sheet.
    @Test func theOnlySheetIsNamed() {
        let diff = BookDiff(
            sheets: [Sample.matched("Продажи")],
            objects: [ObjectChange(object: .charts, kind: .changed), ObjectChange(object: .macros, kind: .changed)])
        let lines = CompareWords.make(diff, language: .ru).sections.last?.lines ?? []
        #expect(lines.map(\.context) == ["Лист «Продажи»", nil] && lines[1].what == "Макросы изменились")
    }

    @Test func whatIsNotComparedIsAlwaysSaid() {
        var diff = BookDiff(sheets: [Sample.matched("S")])
        #expect(CompareWords.make(diff, language: .ru).notCompared.hasPrefix("Не сравнивали: оформление ячеек, ширину"))
        diff.comparesFormats = true
        let words = CompareWords.make(diff, language: .en)
        #expect(words.notCompared.hasPrefix("Not compared: formatting of parts of a text within a cell, column"))
    }

    @Test func aFormulaInAnAddedRowIsSeen() {
        let link = CompareCell(value: .number(42), formula: "HYPERLINK(\"http://e.x\",\"x\")")
        let words = words { $0.rows = [Sample.line(.added, nil, 2, Sample.number(0), link)] }
        #expect(words.sections[0].lines[0].after == "0 · =HYPERLINK(\"http://e.x\",\"x\") (результат: 42)")
        #expect(words.showsFormulas)
    }

    /// Every word there is, in both languages: a key that is missing would come out as the key.
    @Test(arguments: ReportLanguage.allCases)
    func noKeyIsLeftWithoutWords(language: ReportLanguage) {
        var diff = CompareSamples.rich
        diff.cautions = CompareCaution.allCases
        diff.objects = CompareObject.allCases.flatMap { object in
            [ObjectChange.Kind.added, .removed, .changed].map {
                ObjectChange(object: object, kind: $0, before: 1, after: 2)
            }
        }
        var sheet = Sample.matched("S")
        sheet.cells = CellDiff.Kind.allCases.map { Sample.cell($0, 1, 1, Sample.number(1), Sample.number(2)) }
        for kind in LineDiff.Kind.allCases {
            let (old, new) = (kind == .added ? nil : 1, kind == .removed ? nil : 1)
            let lines = [
                Sample.line(kind, old, new), Sample.line(kind, old.map { $0 + 5 }, new.map { $0 + 5 }),
                Sample.line(kind, old.map { $0 + 6 }, new.map { $0 + 6 }),
            ]
            sheet.rows += lines
            sheet.columns += lines
        }
        for (before, after) in [(nil, "b"), ("a", nil), ("a", "b")] as [(String?, String?)] {
            let change = TextChange(place: "A1", before: before, after: after)
            sheet.notes.append(change)
            sheet.merges.append(change)
            diff.names.append(change)
        }
        for state in [CompareSheetState.hidden, .veryHidden] {
            var hidden = Sample.matched("H")
            hidden.newState = state
            diff.sheets.append(hidden)
        }
        diff.sheets.append(Sample.counted(sheet, more: [.value: 9]))
        let marked = MarkedSheet.make(diff, files: CompareFileNames(old: "a", new: "b"), language: language)
        let words = CompareWords.make(diff, language: language)
        let texts =
            [marked.name] + marked.intro + marked.headers + marked.legend.values + marked.rows.flatMap(\.cells)
            + marked.notes.map(\.text)
            + [words.title, words.summary ?? "", words.recalculated ?? "", words.notCompared] + words.cautions
            + words.sections.flatMap {
                [$0.title, $0.summary, $0.cut ?? ""] + $0.lines.flatMap { [$0.place, $0.what] }
            }
        for text in texts {
            #expect(!text.contains("compare.") && !text.contains("$@") && !text.contains("$lld"), "\(text)")
        }
        for section in words.sections { #expect(section.lines.map(\.id) == Array(0..<section.lines.count)) }
    }
}

@Suite struct CompareMarkedSheetTests {
    private let files = CompareFileNames(old: "смета 1.xlsx", new: "смета 2.xlsx")

    @Test func everyRemovedRowIsThere() {
        let sheet = MarkedSheet.make(CompareSamples.rich, files: files, language: .ru)
        #expect(sheet.name == "Изменения" && sheet.headers.count == 6)
        #expect(sheet.headers == ["Лист", "Место", "Что изменилось", "Было", "Стало", "Где это"])
        #expect(sheet.rows.allSatisfy { $0.cells.count == 6 })
        #expect(Set(sheet.legend.keys) == Set(CompareTone.allCases))
        let removed = sheet.rows.filter { $0.tone == .removed }
        #expect(removed.map { $0.cells[1] } == ["Строка 30 старой версии", "Строка 31 старой версии", "Лист"])
        #expect(removed.map { $0.cells[3] } == ["Автомат С16 · шт · 12", "УЗО · шт · 2", "Черновик"])
        #expect(removed.allSatisfy { $0.link == nil })
        #expect(sheet.intro.contains { $0.contains("только в этом списке") })
        #expect(sheet.rows.filter(\.isHeading).map { $0.cells[0] }.contains("Смета 2027 (раньше «Смета»)"))
        // nothing to say about it
        #expect(!sheet.rows.contains { $0.cells[0].contains("Реквизиты") })
        let links = Set(sheet.rows.compactMap(\.link?.sheet))
        #expect(links == ["Смета 2027", "Справочник", "Акты", "Итоги"])
    }

    /// The lines above the table stay on the screen: nine rows with the empty one and the colours.
    @Test(arguments: ReportLanguage.allCases)
    func theHeadIsShort(language: ReportLanguage) {
        var diff = CompareSamples.rich
        for cautions in [[], CompareCaution.allCases] {
            diff.cautions = cautions
            let sheet = MarkedSheet.make(diff, files: files, language: language)
            let words = CompareWords.make(diff, language: language)
            #expect(sheet.intro.count <= 7)
            let title = language == .ru ? "Сравнение двух версий книги" : "Comparison of two versions of a workbook"
            #expect(sheet.intro[0] == title)
            #expect(sheet.intro[1].contains("смета 1.xlsx") && sheet.intro[1].contains("смета 2.xlsx"))
            #expect(sheet.intro[2].hasPrefix(words.title) && sheet.intro.last == words.notCompared)
            for text in words.cautions + [words.recalculated ?? ""] {
                #expect(sheet.intro.contains { $0.contains(text) }, "\(text)")
            }
        }
    }

    @Test func nothingRemovedNothingSaidAboutIt() {
        var sheet = Sample.matched("S")
        sheet.cells = [Sample.cell(.value, 1, 1, Sample.number(1), Sample.number(2))]
        let marked = MarkedSheet.make(BookDiff(sheets: [Sample.counted(sheet)]), files: files, language: .ru)
        #expect(!marked.intro.contains { $0.contains("только в этом списке") || $0.contains("по-английски") })
    }

    /// Edits of the last sheet come before the consequences on the first.
    @Test func theLimitLeavesOutResultsFirst() {
        func sheet(_ name: String) -> SheetDiff {
            var sheet = Sample.matched(name)
            sheet.cells = (1...3).flatMap { (row: Int) in
                [
                    // not one edit for all
                    Sample.cell(.value, row, 1, Sample.number(Double(row)), Sample.number(9)),
                    Sample.cell(.recalculated, row, 2, Sample.number(1), Sample.number(2)),
                ]
            }
            return Sample.counted(sheet)
        }
        let diff = BookDiff(sheets: [sheet("A"), sheet("B")])
        func rows(_ limit: Int) -> [MarkedSheet.Row] {
            MarkedSheet.make(diff, files: files, language: .ru, limit: limit).rows
        }
        func tones(_ rows: [MarkedSheet.Row], _ tone: CompareTone) -> Int { rows.count { $0.tone == tone } }
        #expect(tones(rows(7), .edited) == 6 && tones(rows(7), .recalculated) == 1)
        #expect(tones(rows(4), .edited) == 4 && tones(rows(4), .recalculated) == 0)
        #expect(
            rows(4).last?.cells[2]
                == "Ещё 2 отличия в список не вошли. Ещё 3 пересчитанные ячейки в список не вошли")
        #expect(rows(12).allSatisfy { $0.isHeading || $0.tone != nil })
    }
}

@Suite struct CompareReportTests {
    private func report(_ diff: BookDiff) -> CompareReport {
        func book(_ name: String) -> ComparisonBook {
            ComparisonBook(
                name: SensitiveText(value: name, sensitivity: .userName), size: 12_345,
                format: FormatInfo(verdict: .spreadsheet, kind: .xlsx))
        }
        return CompareReport(xloptVersion: "0", old: book("a_1.xlsx"), new: book("b.xlsx"), diff: diff)
    }

    @Test(arguments: ReportLanguage.allCases)
    func golden(language: ReportLanguage) throws {
        let text = CompareRenderer(language: language).render(report(CompareSamples.rich))
        try expectGolden(text, "compare/rich.\(language.rawValue).md")
    }

    @Test func textsOfTheBookAreNotMarkdown() {
        var sheet = Sample.matched("S|<b>")
        sheet.cells = [
            Sample.cell(.value, 1, 1, Sample.text("a|b\n# c"), Sample.text("[x](http://e.x) <i>"), row: "*r*")
        ]
        let text = CompareRenderer(language: .ru).render(report(BookDiff(sheets: [Sample.counted(sheet)])))
        #expect(text.contains(##"| A1 | Изменено значение | a\|b \# c | \[x\](http\://e.x) \<i\> | \*r\* |"##))
        #expect(text.contains(#"## S\|\<b\>"#) && text.contains(#"a\_1.xlsx"#))
        #expect(
            text.contains("> В этом отчёте есть данные из книг") && text.contains("Не сравнивали: оформление ячеек, "))
    }

    @Test func onlyAFewResultsAreShown() {
        var sheet = Sample.matched("S")
        sheet.cells = (1...30).map { Sample.cell(.recalculated, $0, 1, Sample.number(1), Sample.number(2)) }
        let text = CompareRenderer(language: .ru).render(report(BookDiff(sheets: [Sample.counted(sheet)])))
        #expect(text.contains("### Пересчитались сами") && text.contains("| A20 |") && !text.contains("| A21 |"))
        #expect(text.contains("Ещё 10 пересчитанных ячеек в список не вошли"))
    }

    @Test func jsonHoldsTheValuesAndSaysSo() throws {
        let data = try ReportExport.document(report(CompareSamples.rich), redaction: testRedaction(.userJSON))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["containsWorkbookData"] as? Bool == true && object["compareReportVersion"] as? Int == 1)
        #expect(((object["old"] as? [String: Any])?["name"] as? [String: Any])?["value"] as? String == "a_1.xlsx")
        #expect(String(decoding: data, as: UTF8.self).contains("Кабель ВВГ 3×2,5"))
        #expect(data == (try ReportExport.document(report(CompareSamples.rich), redaction: testRedaction(.userJSON))))
        let diff = try JSONDecoder().decode(
            BookDiff.self, from: JSONSerialization.data(withJSONObject: try #require(object["diff"])))
        #expect(diff == CompareSamples.rich)
    }

    /// Half a million lines must not hang the window.
    @Test func aBigAnswerIsMadeInOnePass() {
        var sheet = Sample.matched("S")
        sheet.cells = (1...20_000).map { Sample.cell(.value, $0, 1, Sample.number(1), Sample.number(Double($0) + 0.5)) }
        sheet.rows = (1...20_000).map { Sample.line(.removed, $0, nil, Sample.text("a")) }
        let diff = BookDiff(sheets: Array(repeating: Sample.counted(sheet), count: 3))
        #expect(CompareWords.make(diff, language: .ru).sections.allSatisfy { $0.lines.count == 20_001 })
        let marked = MarkedSheet.make(diff, files: CompareFileNames(old: "a", new: "b"), language: .ru)
        #expect(marked.rows.count { !$0.isHeading && $0.tone != nil } == MarkedSheet.rowLimit)
    }
}
