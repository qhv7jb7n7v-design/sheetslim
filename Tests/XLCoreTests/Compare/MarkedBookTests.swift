import Foundation
import Testing

@testable import XLCore
@testable import XLPackage

// The marked copy (design 10.1, section 6): what it holds, what it refuses, and that a copy with anything else in it
// does not appear.

private typealias Book = MarkTest

/// Each cell once, by the colour that is seen; held against a count cell by cell.
@Suite struct MarkedCellsTests {
    @Test func thePartsComeToTheWhole() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            func some(_ limit: Int) -> [Int] { (1...limit).filter { _ in Int.random(in: 0...4, using: &random) == 0 } }
            func lines(_ kind: LineDiff.Kind, _ limit: Int) -> [LineDiff] {
                some(limit).map { LineDiff(kind: kind, old: kind == .added ? nil : 1, new: $0) }
            }
            let diff = Book.diff(
                cells: some(12).flatMap { row in some(9).map { (row, $0) } },
                rows: lines(.added, 12) + lines(.moved, 12), columns: lines(.added, 9) + lines(.moved, 9))
            let used = GridArea(firstRow: 3, firstColumn: 2, lastRow: 10, lastColumn: 7)
            let found = MarkAreas(diff, used: used).cells
            var wanted = MarkedCells()
            func has(_ lines: [LineDiff], _ kind: LineDiff.Kind, _ number: Int) -> Bool {
                lines.contains { $0.kind == kind && $0.new == number }
            }
            for row in 1...12 {
                for column in 1...9 {
                    let (inRows, inColumns) = (3...10 ~= row, 2...7 ~= column)
                    if diff.cells.contains(where: { $0.new == CompareAddress(row: row, column: column) }) {
                        wanted.edited += 1
                    } else if inColumns, has(diff.rows, .added, row) {
                        wanted.inAddedRows += 1
                    } else if inRows, has(diff.columns, .added, column) {
                        wanted.inAddedColumns += 1
                    } else if inColumns, has(diff.rows, .moved, row) {
                        wanted.inMovedRows += 1
                    } else if inRows, has(diff.columns, .moved, column) {
                        wanted.inMovedColumns += 1
                    }
                }
            }
            #expect(found == wanted && found.total == wanted.total)
        }
    }
}

@Suite struct MarkedBookTests {
    private let space: MarkWorkspace

    init() throws { space = try MarkWorkspace() }

    private func write(
        _ parts: [PackagePart], _ diffs: [SheetDiff], list: MarkedSheet = Book.list,
        hooks: Executor.Hooks = Executor.Hooks()
    ) async throws -> (report: MarkedBookReport, copy: PreflightResult) {
        let source = try space.save(zip(parts))
        let new = await Book.open(source)
        #expect(MarkedBook.blocker(of: new) == nil)
        let report = try await MarkedBook.write(
            BookDiff(sheets: diffs), sheet: list, new: new, source: source,
            to: .sibling(space.url("out.xlsx"), overwrite: true), progress: NoExecutionProgress(), hooks: hooks)
        #expect(space.names == ["new.xlsx", "out.xlsx"])
        #expect(try Data(contentsOf: source) == Data(zip(parts)))
        return (report, await Book.open(space.url("out.xlsx")))
    }

    @Test func aWholeBook() async throws {
        let styles =
            "<styleSheet xmlns=\"\(Book.main)\"><cellXfs count=\"1\"><xf/></cellXfs>"
            + "<dxfs count=\"2\"><dxf/><dxf/></dxfs></styleSheet>"
        let view = "<sheetViews><sheetView tabSelected=\"1\" workbookViewId=\"0\"/></sheetViews>"
        let hidden = "<sheetViews><sheetView tabSelected=\"true\" workbookViewId=\"0\"/></sheetViews>"
        let parts = Book.book(
            [
                Book.Sheet(name: "S", content: Book.sheet(Book.data, before: view, after: "<pageMargins/>")),
                Book.Sheet(name: "изменения", content: Book.sheet(Book.data, before: hidden)),
            ], styles: styles, before: "<bookViews><workbookView activeTab=\"1\" firstSheet=\"1\"/></bookViews>",
            after: "<definedNames><definedName name=\"n\" localSheetId=\"1\">S!$A$1</definedName>"
                + "<definedName name=\"m\">S!$A$1</definedName></definedNames>", hasChain: true)
        let rows = [LineDiff(kind: .added, old: nil, new: 4), LineDiff(kind: .removed, old: 9, new: nil)]
        let columns = [LineDiff(kind: .moved, old: 1, new: 3)]
        let (report, copy) = try await write(
            parts, [Book.diff(cells: [(2, 1), (2, 2), (3, 1), (3, 2), (8, 4)], rows: rows, columns: columns)])

        #expect(report.sheetName == "Изменения (2)")
        // 5 edited, a row of 4, a column of 10, one cell in both
        #expect(report.markedCells == 5 + 4 + 10 - 1)
        #expect(report.marks == MarkedCells(edited: 5, inAddedRows: 4, inMovedColumns: 9))
        #expect(report.size == Int64(try Data(contentsOf: space.url("out.xlsx")).count))
        let workbook = try Book.text("/xl/workbook.xml", copy)
        #expect(workbook.contains("activeTab=\"0\" firstSheet=\"0\""))
        #expect(
            workbook.contains(
                "<sheets><sheet xmlns:r=\"\(Book.office)\" name=\"Изменения (2)\" sheetId=\"5\" r:id=\"rId3\"/>"))
        #expect(workbook.contains("name=\"n\" localSheetId=\"2\""))
        let sheet = try Book.text("/xl/worksheets/sheet1.xml", copy)
        func block(_ sqref: String, _ format: Int, _ priority: Int) -> String {
            "<conditionalFormatting sqref=\"\(sqref)\"><cfRule type=\"expression\" dxfId=\"\(format)\" "
                + "priority=\"\(priority)\"><formula>TRUE</formula></cfRule></conditionalFormatting>"
        }
        #expect(
            sheet
                == String(decoding: parts[3].data, as: UTF8.self)
                .replacing("tabSelected=\"1\"", with: "tabSelected=\"0\"")
                .replacing(
                    "</sheetData>",
                    with: "</sheetData>" + block("A2:B3 D8", 2, 1) + block("A4:D4", 3, 2) + block("C1:C10", 4, 3)))
        #expect(try Book.text("/xl/worksheets/sheet2.xml", copy).contains("tabSelected=\"0\""))
        #expect(copy.context?.index.entry(for: PartName(rawValue: "/xl/calcChain.xml")) == nil)
        #expect(!(try Book.text("/xl/_rels/workbook.xml.rels", copy).contains("calcChain")))
        #expect(!(try Book.text("/[Content_Types].xml", copy).contains("calcChain")))
        #expect(try Book.text("/xl/styles.xml", copy).contains("<dxfs count=\"5\"><dxf/><dxf/><dxf><fill>"))

        let list = try Book.text("/xl/worksheets/sheet3.xml", copy)
        #expect(!list.contains("<f>"))
        #expect(list.contains("=SUM(A1:A3)</t>"))
        #expect(list.contains("> a\tb_x0001_ _x005F_x0041_ &lt;&amp;&gt;\n\"'</t>"))
        #expect(list.contains("location=\"'S'!B2\""))
        #expect(list.contains("<autoFilter ref=\"A5:E8\"/>"))
        #expect(list.contains("<pane ySplit=\"5\""))
    }

    @Test(arguments: [
        // room before them: nothing moves
        (3, 7, "", "priority=\"3\"", "priority=\"7\"", "priority=\"1\""),
        (1, 2, "", "priority=\"2\"", "priority=\"3\"", "priority=\"1\""),
        // the part of the pivot table says the same numbers
        (1, 2, " pivot=\"1\"", "priority=\"1\"", "priority=\"2\"", "priority=\"3\""),
    ])
    func rulesOfTheSheet(_ first: Int, _ second: Int, _ pivot: String, _ one: String, _ two: String, _ ours: String)
        async throws
    {
        let x14 = "http://schemas.microsoft.com/office/spreadsheetml/2009/9/main"
        let rules =
            "<conditionalFormatting sqref=\"A1\"\(pivot)><cfRule type=\"expression\" priority=\"\(first)\"><formula>1"
            + "</formula></cfRule></conditionalFormatting><pageMargins/><extLst><ext xmlns:x14=\"\(x14)\">"
            + "<x14:conditionalFormattings><x14:conditionalFormatting><x14:cfRule type=\"iconSet\" "
            + "priority=\"\(second)\"/></x14:conditionalFormatting></x14:conditionalFormattings></ext></extLst>"
        let (_, copy) = try await write(
            Book.book([Book.Sheet(name: "S", content: Book.sheet(Book.data, after: rules))]), [Book.diff()])
        let sheet = try Book.text("/xl/worksheets/sheet1.xml", copy)
        #expect(sheet.contains("<cfRule type=\"expression\" \(one)><formula>1</formula>"))
        #expect(sheet.contains("<x14:cfRule type=\"iconSet\" \(two)/>"))
        #expect(
            sheet.contains(
                "</conditionalFormatting><conditionalFormatting sqref=\"B2\"><cfRule type=\"expression\" dxfId=\"0\" \(ours)>"
            ))
        #expect(sheet.contains("</conditionalFormatting><pageMargins/>"))
    }

    @Test(arguments: [
        "", "<dxfs count=\"0\"/><tableStyles count=\"0\"/>", "<dxfs/><colors/>", "<dxfs count=\"0\"></dxfs>",
        "<fills count=\"1\"><fill/></fills><tableStyles count=\"0\"/>", "<cellXfs count=\"1\"> <xf/> </cellXfs>",
    ])
    func oddStyles(_ content: String) async throws {
        for prefix in ["", "x:"] {
            let own = prefix.isEmpty ? "xmlns" : "xmlns:x"
            let inner = content.replacing("</", with: "\u{1}").replacing("<", with: "<" + prefix)
                .replacing("\u{1}", with: "</" + prefix)
            let styles = "<\(prefix)styleSheet \(own)=\"\(Book.main)\">\(inner)</\(prefix)styleSheet>"
            let (_, copy) = try await write(
                Book.book([Book.Sheet(name: "S", content: Book.sheet(Book.data))], styles: styles), [Book.diff()])
            let text = try Book.text("/xl/styles.xml", copy)
            #expect(
                text.contains("<\(prefix)dxfs count=\"1\"><\(prefix)dxf>")
                    || text.contains("<\(prefix)dxfs><\(prefix)dxf>"))
            #expect(!text.contains("<\(prefix)tableStyles") || text.contains("</\(prefix)dxfs><\(prefix)tableStyles"))
        }
    }

    @Test func aBookWithoutStyles() async throws {
        let (_, copy) = try await write(
            Book.book([Book.Sheet(name: "S", content: Book.sheet(Book.data))]), [Book.diff()])
        #expect(copy.context?.index.entry(for: PartName(rawValue: "/xl/styles.xml")) != nil)
        #expect(copy.policy.writeBlockers.isEmpty)
    }

    @Test func aSheetWithAPrefix() async throws {
        let sheet =
            "<x:worksheet xmlns:x=\"\(Book.main)\"><x:sheetData><x:row><x:c/><x:c><x:v>1</x:v></x:c></x:row>"
            + "</x:sheetData></x:worksheet>"
        let (_, copy) = try await write(
            Book.book([Book.Sheet(name: "S", content: sheet)]),
            [Book.diff(rows: [LineDiff(kind: .added, old: nil, new: 1)])])
        let text = try Book.text("/xl/worksheets/sheet1.xml", copy)
        #expect(text.contains("</x:sheetData><x:conditionalFormatting sqref=\"B2\"><x:cfRule"))
        // the only cell with a value is the second one of the first row
        #expect(text.contains("<x:conditionalFormatting sqref=\"B1\">"))
    }

    /// Calculated again, removed, a chart sheet, no change at all: no mark, no format, and still the list.
    @Test func nothingToMark() async throws {
        let (report, copy) = try await write(
            Book.book([Book.Sheet(name: "S", content: Book.sheet(Book.data))]),
            [Book.diff(rows: [LineDiff(kind: .removed, old: 3, new: nil)], kind: .recalculated)],
            list: MarkedSheet(name: "", intro: [], legend: [:], headers: [], rows: []))
        #expect(report.markedCells == 0)
        #expect(report.sheetName == "Changes")
        #expect(!(try Book.text("/xl/worksheets/sheet1.xml", copy).contains("conditionalFormatting")))
        #expect(!(try Book.text("/xl/styles.xml", copy).contains("dxf")))
    }

    @Test func manyScatteredCells() async throws {
        let cells = (0..<20_000).map { ($0 / 100 * 2 + 1, $0 % 100 * 2 + 1) }
        let (report, copy) = try await write(
            Book.book([Book.Sheet(name: "S", content: Book.sheet(Book.data))]), [Book.diff(cells: cells)])
        #expect(report.markedCells == 20_000)
        let text = try Book.text("/xl/worksheets/sheet1.xml", copy)
        #expect(text.split(separator: "<conditionalFormatting").count - 1 == 40)
    }

    // MARK: refusals

    private func refusal(
        _ source: URL, _ target: URL, overwrite: Bool = false, hooks: Executor.Hooks = Executor.Hooks()
    ) async -> ExecutionError? {
        let new = await Book.open(source)
        do throws(ExecutionError) {
            _ = try await MarkedBook.write(
                BookDiff(sheets: [Book.diff()]), sheet: Book.list, new: new, source: source,
                to: .sibling(target, overwrite: overwrite), progress: NoExecutionProgress(), hooks: hooks)
            return nil
        } catch {
            return error
        }
    }

    private var plain: [PackagePart] { Book.book([Book.Sheet(name: "S", content: Book.sheet(Book.data))]) }

    @Test func targets() async throws {
        let source = try space.save(zip(plain))
        #expect(await refusal(source, source, overwrite: true) == .targetIsSource)
        let other = try space.save([1], as: "other.xlsx")
        #expect(await refusal(source, other) == .targetExists)
        #expect(try Data(contentsOf: other) == Data([1]))
        var hooks = Executor.Hooks()
        hooks.availableSpace = { _ in 0 }
        guard case .diskFull = await refusal(source, space.url("out.xlsx"), hooks: hooks) else {
            Issue.record("not diskFull")
            return
        }
        #expect(space.names == ["new.xlsx", "other.xlsx"])
    }

    @Test func sourceChangedBeforeTheCommit() async throws {
        let source = try space.save(zip(plain))
        var hooks = Executor.Hooks()
        hooks.beforeCommit = {
            try? FileManager.default.removeItem(at: source)
            try? Data([1]).write(to: source)
        }
        #expect(await refusal(source, space.url("out.xlsx"), hooks: hooks) == .sourceChanged)
        #expect(space.names == ["new.xlsx"])
    }

    @Test func cancelled() async throws {
        let source = try space.save(zip(plain))
        let target = space.url("out.xlsx")
        let new = await Book.open(source)
        let task = Task { () -> ExecutionError? in
            withUnsafeCurrentTask { $0?.cancel() }
            do throws(ExecutionError) {
                _ = try await MarkedBook.write(
                    BookDiff(sheets: [Book.diff()]), sheet: Book.list, new: new, source: source,
                    to: .sibling(target, overwrite: false))
                return nil
            } catch {
                return error
            }
        }
        #expect(await task.value == .cancelled)
        #expect(space.names == ["new.xlsx"])
    }

    @Test(arguments: [
        "A-01/pos_xlsb_parts.xlsb", "A-01/pos_trailing_bytes.xlsx", "A-01/pos_broken_relationship.xlsx",
        "RANGE-001/neg_styles_utf16.xlsx", "NAME-001/pos_utf16_sheet.xlsx", "A-01/neg_corrupted_cfb.xls",
    ])
    func booksThatCannotBeMarked(_ fixture: String) async throws {
        let source = Fixtures.url(fixture)
        let blocker = try #require(MarkedBook.blocker(of: await Book.open(source)))
        #expect(await refusal(source, space.url("out.xlsx")) == blocker)
        #expect(space.names.isEmpty)
    }

    @Test func aSignedBookIsNotRefused() async throws {
        let source = Fixtures.url("A-01/pos_signed.xlsx")
        let new = await Book.open(source)
        #expect(new.policy.writeConfirmations == [.signedPackage])
        #expect(MarkedBook.blocker(of: new) == nil)
        #expect(await refusal(source, space.url("out.xlsx")) != .confirmationMissing([.signedPackage]))
    }

    // MARK: the check

    /// A finished copy with one part changed takes the place of the temporary file: it must never appear.
    @Test(arguments: [
        ("/xl/worksheets/sheet1.xml", "<v>14</v>", "<v>15</v>", L1Check.editedParts),
        ("/xl/worksheets/sheet1.xml", "sqref=\"B2\"", "sqref=\"B3\"", .editedParts),
        ("/xl/worksheets/sheet2.xml", "<v>14</v>", "<v>15</v>", .untouchedBytes),
        ("/xl/workbook.xml", "localSheetId=\"1\"", "localSheetId=\"0\"", .editedParts),
        ("/xl/styles.xml", "FFFFDF80", "FF000000", .editedParts),
        ("/xl/worksheets/sheet3.xml", "=SUM(A1:A3)", "=SUM(A1:A4)", .editedParts),
        ("/xl/_rels/workbook.xml.rels", "sheet2.xml", "sheet1.xml", .editedParts),
        ("/[Content_Types].xml", "worksheet+xml", "dialogsheet+xml", .editedParts),
    ])
    func aSpoiledCopy(_ part: String, _ old: String, _ new: String, _ check: L1Check) async throws {
        let sheets = ["S", "T"].map { Book.Sheet(name: $0, content: Book.sheet(Book.data)) }
        let parts = Book.book(
            sheets, styles: "<styleSheet xmlns=\"\(Book.main)\"><cellXfs count=\"1\"><xf/></cellXfs></styleSheet>",
            after: "<definedNames><definedName name=\"n\" localSheetId=\"0\">1</definedName></definedNames>")
        let (_, copy) = try await write(parts, [Book.diff()])
        let text = try Book.text(part, copy)
        #expect(text.contains(old))
        let package = try #require(copy.package as? ZipPackage)
        let writer = ZipWriter(source: package.file, index: package.index)
        let entry = try #require(writer.entry(of: PartName(rawValue: part)))
        let content = Array(text.replacing(old, with: new).utf8)
        let sink = MemorySink()
        _ = try await writer.write(to: sink, actions: [entry: .replace(onlyIfSmaller: false)]) { _ in
            .compressed(
                content.withUnsafeBytes { Deflater.compress($0) }, crc32: PartChecksum.crc32(content),
                uncompressedSize: UInt64(content.count))
        }
        try FileManager.default.removeItem(at: space.url("out.xlsx"))
        let spoiled = Data(sink.bytes)
        var hooks = Executor.Hooks()
        hooks.written = { try? spoiled.write(to: $0) }
        guard
            case .validationFailed(let report) = await refusal(
                space.url("new.xlsx"), space.url("out.xlsx"), hooks: hooks)
        else {
            Issue.record("the copy was taken")
            return
        }
        #expect(report.failedChecks.contains(check))
        #expect(space.names == ["new.xlsx"])
    }
}

@Suite struct MarkTextTests {
    @Test func names() {
        #expect(MarkText.sheetName("Изменения", taken: []) == "Изменения")
        #expect(MarkText.sheetName("Changes", taken: ["CHANGES", "changes (2)"]) == "Changes (3)")
        #expect(MarkText.sheetName("'a/b'", taken: []) == "a b")
        #expect(MarkText.sheetName("history", taken: []) == "history (2)")
        #expect(MarkText.sheetName(" ' ", taken: ["Changes"]) == "Changes (2)")
        let long = MarkText.sheetName(String(repeating: "Щ", count: 40), taken: [String(repeating: "щ", count: 31)])
        #expect(long == String(repeating: "Щ", count: 27) + " (2)")
    }

    @Test func texts() {
        #expect(MarkText.escaped("a_x000D_b\r_x00") == "a_x005F_x000D_b_x000D__x00")
        #expect(MarkText.fitted("a\0b") == "ab")
        let long = MarkText.fitted(String(repeating: "😀", count: 20_000))
        #expect(long.utf16.count == 32_766)
        for text in ["_x0041_", "_x005F_x0041_", "__X1234_", "\u{1}\u{FFFE}\r\n\t"] {
            #expect(ExcelText.shown(MarkText.escaped(text)) == text)
        }
        let link = MarkedSheet.Link(sheet: "O'Brien", address: CompareAddress(row: 12, column: 28))
        #expect(MarkText.location(link) == "'O''Brien'!AB12")
    }

    @Test func rowsPastTheLastOneAreCounted() {
        let sheet = MarkedSheet(
            name: "", intro: [], legend: [:], headers: ["a"],
            rows: [MarkedSheet.Row](repeating: MarkedSheet.Row(cells: ["x"]), count: 1_048_580))
        let list = MarkChangesSheet(sheet, sheets: [])
        #expect(list.rows.count == 1_048_576)
        #expect(list.dropped == 5)
    }
}
