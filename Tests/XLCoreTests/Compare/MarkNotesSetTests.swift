import Foundation
import Testing

@testable import XLCore
@testable import XLPackage

/// Books to be opened in Excel by hand: with `NOTES_OUT` a folder gets a copy with notes for every state a sheet may be
/// in, the books they were made of, and a list of where the notes must be.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NOTES_OUT"] != nil))
struct MarkNotesSetTests {
    private struct Case {
        var name: String
        var what: String
        var source: [UInt8]
        var notes: [(sheet: Int, row: Int, column: Int, text: String)]
    }

    private static let text = "Было: 100\nСтало: 250"

    private static func fixture(
        _ path: String, _ what: String, _ cells: [(Int, Int, Int)], corpus: Bool = false
    ) throws -> Case {
        let root = corpus ? Fixtures.root.deletingLastPathComponent().appending(path: "Corpus/public") : Fixtures.root
        let url = root.appending(path: path)
        return Case(
            name: url.lastPathComponent, what: "\(what) (`\(path)`)", source: Array(try Data(contentsOf: url)),
            notes: cells.map { ($0.0, $0.1, $0.2, text) })
    }

    private static func cases() throws -> [Case] {
        let long = "Было: " + String(repeating: "очень длинная формула или текст, ", count: 12) + "\nСтало: коротко"
        let wide =
            "<cols><col min=\"1\" max=\"1\" width=\"40\" customWidth=\"1\"/>"
            + "<col min=\"3\" max=\"3\" width=\"1\" customWidth=\"1\"/><col min=\"6\" max=\"9\" hidden=\"1\"/></cols>"
        let merged =
            "<sheetProtection sheet=\"1\" objects=\"1\" scenarios=\"1\"/><mergeCells count=\"1\">"
            + "<mergeCell ref=\"B2:C4\"/></mergeCells><pageMargins left=\"0.7\" right=\"0.7\" top=\"0.75\" "
            + "bottom=\"0.75\" header=\"0.3\" footer=\"0.3\"/>"
        let plain = MarkTest.book([
            MarkTest.Sheet(name: "S", content: MarkTest.sheet(MarkTest.data)),
            MarkTest.Sheet(name: "T", content: MarkTest.sheet(MarkTest.data)),
        ])
        return [
            Case(
                name: "plain.xlsx", what: "На листах не было ничего; длинный текст, служебные знаки, формула как текст",
                source: zip(plain),
                notes: [
                    (0, 2, 2, text), (0, 5, 4, long), (0, 7, 1, "=1+1 <b>&amp; _x0041_ \u{1}|\tтаб"), (1, 1, 1, text),
                ]),
            try fixture(
                "F-07/pos_comments.xlsx", "Своё примечание у A1 и обсуждение у B2: там нового нет",
                [(0, 1, 1), (0, 2, 2), (0, 12, 2), (0, 13, 5)]),
            try fixture(
                "heal/macros-0.xlsm", "Макросы, картинки OLE и свои примечания у A1:A3: у A1 нового нет",
                [(0, 1, 1), (0, 6, 3)]),
            try fixture(
                "closedxml/TryToLoad/FileWithButton.xlsm", "Кнопка формы, примечаний нет", [(0, 12, 2)], corpus: true),
            try fixture("A-03/pos_background_headerfooter.xlsx", "Картинка в колонтитуле", [(0, 3, 2)]),
            try fixture(
                "RANGE-001/pos_protected_regions.xlsx",
                "Своё примечание у E4 без рисунка (Excel мог его не показывать): у E4 нового нет",
                [(0, 2, 2), (0, 4, 5)]),
            Case(
                name: "merged-protected.xlsx",
                what: "Лист защищён, B2:C4 объединены (текст про C3 стоит у B2), узкие и скрытые столбцы, край листа",
                source: zip(
                    MarkTest.book([
                        MarkTest.Sheet(name: "S", content: MarkTest.sheet(MarkTest.data, before: wide, after: merged))
                    ])),
                notes: [(0, 3, 3, text), (0, 6, 1, text), (0, 1, 16_384, text), (0, 1_048_576, 2, text)]),
            try fixture("F-01/pos_xlsx_strict.xlsx", "Strict OOXML", [(0, 2, 2)]),
            try fixture(
                "A-01/pos_openpyxl_rich.xlsx",
                "Книга openpyxl: рисунок с другими приставками; у A1 своё примечание, нового нет",
                [(0, 1, 1), (0, 5, 3)]),
            Case(
                name: "many.xlsx", what: "10 000 примечаний: A1:J1000 листа S", source: zip(plain),
                notes: (0..<10_000).map { (0, $0 / 10 + 1, $0 % 10 + 1, text) }),
        ]
    }

    @Test func theSet() async throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["NOTES_OUT"]))
        let sources = folder.appending(path: "sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        var lines = [
            "# Копии с примечаниями для проверки в Excel", "",
            "Исходники – в `sources/`. Лист «Изменения» в копиях первый. Примечание видно при наведении на ячейку.", "",
        ]
        for (number, item) in try Self.cases().enumerated() {
            let name = (number < 9 ? "0" : "") + "\(number + 1)_" + item.name
            let source = sources.appending(path: name)
            try Data(item.source).write(to: source)
            let new = await MarkTest.open(source)
            let names = try #require(new.context).sheets.entries.map { entry in
                if case .value(let found) = entry.name { found.value } else { "" }
            }
            var list = MarkTest.list
            list.notes = item.notes.map {
                MarkedSheet.Note(
                    link: MarkedSheet.Link(
                        sheet: names[$0.sheet], address: CompareAddress(row: $0.row, column: $0.column)), text: $0.text)
            }
            let diffs = Dictionary(grouping: item.notes, by: \.sheet).sorted { $0.key < $1.key }.map { sheet, notes in
                MarkTest.diff(names[sheet], index: sheet, cells: notes.map { ($0.row, $0.column) })
            }
            let report = try await MarkedBook.write(
                BookDiff(sheets: diffs), sheet: list, new: new, source: source,
                to: .sibling(folder.appending(path: name), overwrite: true))
            lines += ["## \(name)", "", item.what + ".", ""]
            lines += list.notes.prefix(12).map {
                "- лист «\($0.link.sheet)», \($0.link.address.text): "
                    + String($0.text.prefix(60)).replacing("\n", with: " / ")
            }
            lines += ["", "Записано \(report.notes), пропущено \(report.notesSkipped).", ""]
        }
        try lines.joined(separator: "\n").write(
            to: folder.appending(path: "list.md"), atomically: true, encoding: .utf8)
    }
}
