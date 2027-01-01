import Foundation
import Testing
import XLPackage

@testable import XLCore

private struct SilentLog: CoreLog {
    func debug(_ message: @autoclosure () -> String) {}
    func warning(_ message: @autoclosure () -> String) {}
}

/// A workbook of a test: the parts beside the workbook itself, each with who leads to it.
struct GridBook {
    static let main = "http://schemas.openxmlformats.org/"
    static let office = main + "officeDocument/2006/relationships/"
    static let microsoft = "http://schemas.microsoft.com/office/"

    struct Link {
        var source = "xl/workbook.xml"
        let type: String
        let target: String
        var isExternal = false
    }

    /// The bodies of the sheets, inside `worksheet`; names `S1`, `S2`…
    var sheets: [String] = []
    /// What stands in `workbook.xml` after the sheets.
    var workbook = ""
    var properties = ""
    var parts: [(name: String, text: String)] = []
    var links: [Link] = []
    /// Another name for every part and another id for every relationship.
    var isRenumbered = false

    static func sheetName(_ index: Int, _ isRenumbered: Bool) -> String {
        "xl/worksheets/sheet\(isRenumbered ? index + 70 : index).xml"
    }

    func bytes() -> [UInt8] {
        let prefix = isRenumbered ? "id9" : "r"
        var links = sheets.indices.map {
            Link(type: Self.office + "worksheet", target: Self.sheetName($0 + 1, isRenumbered))
        }
        links += self.links
        var ids: [String: [(id: String, link: Link)]] = [:]
        for link in links { ids[link.source, default: []].append(("\(prefix)\(ids[link.source]?.count ?? 0)", link)) }
        let list = sheets.indices.map {
            "<sheet name=\"S\($0 + 1)\" sheetId=\"\($0 + 1)\" r:id=\"\(prefix)\($0)\"/>"
        }.joined()
        let space = "xmlns=\"\(Self.main)spreadsheetml/2006/main\" xmlns:r=\"\(Self.office.dropLast())\""
        var files = Array(
            smallWorkbook(
                workbook: "<workbook \(space)>\(properties)<sheets>\(list)</sheets>"
                    + workbook.replacing("$ID", with: prefix) + "</workbook>"
            ).prefix(3))
        for (index, sheet) in sheets.enumerated() {
            let extra =
                " xmlns:x14=\"\(Self.microsoft)spreadsheetml/2009/9/main\" "
                + "xmlns:xm=\"\(Self.microsoft)excel/2006/main\""
            files.append(
                PackagePart(
                    Self.sheetName(index + 1, isRenumbered), "<worksheet \(space)\(extra)>\(sheet)</worksheet>"))
        }
        files += parts.map { PackagePart($0.name, $0.text.replacing("$ID", with: prefix)) }
        for (source, links) in ids {
            let slash = source.lastIndex(of: "/") ?? source.startIndex
            let name = source[..<slash] + "/_rels" + source[slash...] + ".rels"
            let text = links.map { id, link in
                "<Relationship Id=\"\(id)\" Type=\"\(link.type)\" "
                    + "Target=\"\(link.isExternal ? "" : "/")\(link.target)\""
                    + (link.isExternal ? " TargetMode=\"External\"/>" : "/>")
            }
            files.append(
                PackagePart(
                    String(name),
                    "<Relationships xmlns=\"\(Self.main)package/2006/relationships\">\(text.joined())</Relationships>"))
        }
        return zip(files)
    }

    mutating func add(_ kind: String, _ name: String, _ text: String, from source: String = "xl/workbook.xml") {
        parts.append((name, text))
        links.append(Link(source: source, type: Self.office + kind, target: name))
    }

    mutating func addStyles(_ text: String) {
        add("styles", "xl/styles.xml", "<styleSheet xmlns=\"\(Self.main)spreadsheetml/2006/main\">\(text)</styleSheet>")
    }

    mutating func addStrings(_ items: [String]) {
        let text = items.map { "<si>\($0)</si>" }.joined()
        add("sharedStrings", "xl/strings.xml", "<sst xmlns=\"\(Self.main)spreadsheetml/2006/main\">\(text)</sst>")
    }
}

/// A grid with its texts written out.
struct GridRead {
    let grid: BookGrid
    let pool: ComparePool

    func value(_ sheet: Int, _ row: Int32, _ column: Int32) -> CompareValue? {
        cell(sheet, row, column).map { value($0) }
    }

    func cell(_ sheet: Int, _ row: Int32, _ column: Int32) -> GridCell? {
        grid.sheets[sheet].cells.first { $0.row == row && $0.column == column }
    }

    func formula(_ sheet: Int, _ row: Int32, _ column: Int32) -> String? {
        cell(sheet, row, column).flatMap { $0.formula < 0 ? nil : pool.text($0.formula) }
    }

    func value(_ cell: GridCell) -> CompareValue {
        switch cell.value {
        case .empty: .empty
        case .number(let number): .number(number)
        case .text(let text): .text(pool.text(text))
        case .boolean(let flag): .boolean(flag)
        case .error(let text): .error(pool.text(text))
        }
    }

    /// `A1=value` or `A1=value{formula}`
    func lines(_ sheet: Int) -> [String] {
        grid.sheets[sheet].cells.map { cell in
            let place = CompareAddress(row: Int(cell.row), column: Int(cell.column)).text
            let text =
                switch value(cell) {
                case .empty: ""
                case .number(let number): "\(number)"
                case .text(let text): text
                case .boolean(let flag): "\(flag)"
                case .error(let text): text
                }
            return "\(place)=\(text)" + (cell.formula < 0 ? "" : "{\(pool.text(cell.formula))}")
        }
    }

    var notes: [String] {
        grid.sheets.flatMap { sheet in
            sheet.notes.map {
                CompareAddress(row: Int($0.row), column: Int($0.column)).text + "=" + pool.text($0.text)
            }
        }
    }
}

func readGrid(
    _ url: URL, pool: ComparePool = ComparePool(), looks: Bool = false, maxCells: Int = BookGridReader.maxCells,
    maxTextBytes: Int = GridTexts.maxBytes, progress: (Double) -> Void = { _ in }
) async throws -> GridRead {
    let book = await preflight(url, limits: ReadLimits(), log: SilentLog())
    let grid = try BookGridReader.grid(
        book, side: .old, texts: GridTexts(pool, maxBytes: maxTextBytes), readsLooks: looks, maxCells: maxCells,
        progress: progress)
    return GridRead(grid: grid, pool: pool)
}

func readGrid(_ book: GridBook, pool: ComparePool = ComparePool(), looks: Bool = false) async throws -> GridRead {
    try await withFile(book.bytes(), extension: "xlsx") { try await readGrid($0, pool: pool, looks: looks) }
}

private func data(_ rows: String) -> String { "<sheetData>\(rows)</sheetData>" }

@Suite("BookGridReader: cells")
struct GridReaderTests {
    @Test func valuesOfEveryType() async throws {
        var book = GridBook()
        book.addStrings([
            "<t>plain</t>", "<r><t>two </t></r><r><rPr><b/></rPr><t>runs</t></r><rPh sb=\"0\" eb=\"1\"><t>no</t></rPh>",
            "<t>a_x000D_b _x005F_x0041_ &amp; c</t>", "<t/>",
        ])
        book.sheets = [
            data(
                """
                <row r="2"><c r="A2" t="s"><v>0</v></c><c r="B2" t="s"><v>1</v></c><c r="C2" t="s"><v>2</v></c>\
                <c r="D2" t="s"><v>3</v></c><c r="E2"><v>-12.5</v></c><c r="F2" t="n"><v>1E-7</v></c>\
                <c r="G2" t="b"><v>1</v></c><c r="H2" t="b"><v>0</v></c><c r="I2" t="e"><v>#N/A</v></c>\
                <c r="J2" t="str"><f>"x"</f><v>x_x000A_y</v></c><c r="K2" t="inlineStr"><is><r><t>in</t></r>\
                <r><t>line</t></r><rPh sb="0" eb="1"><t>no</t></rPh></is></c><c r="L2" t="d"><v>2024-02-29</v></c>\
                <c r="M2"/><c r="N2"><v/></c><c r="O2" s="5"/><c r="P2"><v>0.10000000000000001</v></c>\
                <c r="Q2" t="str"><f>""</f><v></v></c></row>
                """)
        ]
        let read = try await readGrid(book)
        #expect(
            read.lines(0) == [
                "A2=plain", "B2=two runs", "C2=a\rb _x0041_ & c", "D2=", "E2=-12.5", "F2=1e-07", "G2=true", "H2=false",
                "I2=#N/A", "J2=x\ny{\"x\"}", "K2=inline", "L2=45351.0", "P2=0.1", "Q2={\"\"}",
            ])
        #expect(read.cell(0, 2, 12)?.numberKind == .date)
        #expect(read.value(0, 2, 4) == .text(""))
        #expect(read.grid.sheets[0].cells.allSatisfy { $0.look == -1 })
    }

    @Test func placesWithoutAddressesAndOutOfOrder() async throws {
        var book = GridBook()
        book.sheets = [
            data(
                "<row><c><v>1</v></c><c><v>2</v></c></row><row r=\"5\"><c r=\"C5\"><v>3</v></c><c><v>4</v></c></row>"
                    + "<row><c><v>5</v></c></row>"),
            data(
                "<row r=\"3\"><c r=\"B3\"><v>1</v></c><c r=\"A3\"><v>2</v></c></row>"
                    + "<row r=\"1\"><c r=\"A1\"><v>3</v></c><c r=\"A1\"><v>4</v></c></row>"),
        ]
        let read = try await readGrid(book)
        #expect(read.lines(0) == ["A1=1.0", "B1=2.0", "C5=3.0", "D5=4.0", "A6=5.0"])
        #expect(read.lines(1) == ["A1=4.0", "A3=2.0", "B3=1.0"])
    }

    @Test func aBrokenSheetLeavesTheOthers() async throws {
        var book = GridBook()
        book.sheets = [
            data("<row r=\"1\"><c r=\"A1\"><v>1</v></c></row>"), data("<row r=\"1\"><c r=\"ABCD1\"><v>1</v></c></row>"),
            data("<row r=\"1\"><c r=\"A1\" t=\"s\"><v>7</v></c></row>"), data("<row r=\"1\"></oops>"),
        ]
        let read = try await readGrid(book)
        #expect(read.grid.sheets.map(\.isUnread) == [false, true, true, true])
        #expect(read.grid.sheets.map(\.isOpaque) == [false, true, true, true])
        #expect(read.grid.sheets.map(\.name) == ["S1", "S2", "S3", "S4"])
        #expect(read.grid.sheets.map(\.sheetID) == [1, 2, 3, 4])
        #expect(read.lines(0) == ["A1=1.0"])
    }

    @Test func numberKindsAndBothDateSystems() async throws {
        var book = GridBook()
        book.properties = "<workbookPr date1904=\"1\"/>"
        book.addStyles(
            "<numFmts><numFmt numFmtId=\"164\" formatCode=\"[Red]&quot;day&quot;\\d0.00\"/>"
                + "<numFmt numFmtId=\"165\" formatCode=\"[$-419]d mmm yyyy;@\"/></numFmts><cellXfs><xf/>"
                + [14, 10, 164, 165, 22].map { "<xf numFmtId=\"\($0)\"/>" }.joined() + "</cellXfs>")
        book.sheets = [
            data(
                "<row r=\"1\">" + (0...5).map { "<c s=\"\($0)\"><v>1</v></c>" }.joined()
                    + "<c t=\"d\"><v>1904-01-02T12:00:00</v></c><c s=\"1\" t=\"str\"><v>x</v></c></row>")
        ]
        let read = try await readGrid(book)
        #expect(read.grid.usesDate1904)
        #expect(
            read.grid.sheets[0].cells.map(\.numberKind) == [
                .general, .date, .percent, .general, .date, .dateTime, .dateTime, .general,
            ])
        // dates are told in the numbers of 1900, amounts and times stay
        #expect(
            read.grid.sheets[0].cells.prefix(7).map(\.value) == [1, 1463, 1, 1, 1463, 1463, 1463.5].map { .number($0) })
    }

    @Test func theSameDayInBothDateSystems() async throws {
        func book(_ properties: String, _ values: [String]) -> GridBook {
            var book = GridBook()
            book.properties = properties
            book.addStyles("<cellXfs><xf/><xf numFmtId=\"14\"/><xf numFmtId=\"22\"/><xf numFmtId=\"20\"/></cellXfs>")
            let cells = Swift.zip([1, 2, 3, 0], values).map { "<c s=\"\($0)\"><v>\($1)</v></c>" }
            book.sheets = [data("<row>\(cells.joined())<c s=\"1\" t=\"d\"><v>2024-02-29</v></c></row>")]
            return book
        }
        let old = try await readGrid(book("", ["45351", "45351.25", "0.5", "7"]))
        let new = try await readGrid(book("<workbookPr date1904=\"true\"/>", ["43889", "43889.25", "0.5", "7"]))
        #expect(old.grid.sheets[0].cells == new.grid.sheets[0].cells)
        #expect(!old.grid.usesDate1904 && new.grid.usesDate1904)
    }

    @Test func limits() async throws {
        var book = GridBook()
        book.sheets = [data("<row>" + (1...5).map { "<c t=\"str\"><v>text \($0)</v></c>" }.joined() + "</row>")]
        try await withFile(book.bytes(), extension: "xlsx") { url in
            let whole = try await readGrid(url, maxCells: 5)
            #expect(whole.grid.sheets[0].cells.count == 5)
            await #expect(throws: BookCompareError.tooLarge(.old)) { _ = try await readGrid(url, maxCells: 4) }
            await #expect(throws: BookCompareError.tooLarge(.old)) { _ = try await readGrid(url, maxTextBytes: 20) }
        }
    }

    @Test func booksThatAreNotRead() async throws {
        await #expect(throws: BookCompareError.unsupported(.old)) {
            _ = try await readGrid(Fixtures.url("F-01/no_such_file.xlsx"))
        }
        // the styles, the texts or the workbook are broken: nothing can be said about any sheet
        for kind in ["styles", "sharedStrings"] {
            var book = GridBook()
            book.sheets = [data("")]
            book.add(kind, "xl/part.xml", "<other/>")
            await #expect(throws: BookCompareError.unreadable(.old)) { _ = try await readGrid(book) }
        }
        await #expect(throws: BookCompareError.unreadable(.old)) {
            try await withFile(zip(smallWorkbook(workbook: "<a>")), extension: "xlsx") { _ = try await readGrid($0) }
        }
    }

    @Test func aCancelledTaskStops() async throws {
        var book = GridBook()
        book.sheets = [data("<row><c><v>1</v></c></row>")]
        let bytes = book.bytes()
        let task = Task { () -> BookCompareError? in
            try await withFile(bytes, extension: "xlsx") { url in
                withUnsafeCurrentTask { $0?.cancel() }
                do {
                    _ = try await readGrid(url)
                    return nil
                } catch {
                    return error as? BookCompareError
                }
            }
        }
        #expect(try await task.value == .cancelled)
    }

    @Test func progressGrowsToOne() async throws {
        var book = GridBook()
        book.sheets = (0..<3).map { _ in data("<row>" + String(repeating: "<c><v>1</v></c>", count: 9_000) + "</row>") }
        var said: [Double] = []
        try await withFile(book.bytes(), extension: "xlsx") { _ = try await readGrid($0) { said.append($0) } }
        #expect(said == said.sorted())
        #expect(said.last == 1)
        #expect(said.count > 3)
    }

    @Test func namesSheetsAndMerges() async throws {
        var book = GridBook()
        book.sheets = [
            data("")
                + "<mergeCells><mergeCell ref=\"B5:C6\"/><mergeCell ref=\"A1:B1\"/><mergeCell ref=\"D1\"/></mergeCells>",
            data(""),
        ]
        book.workbook =
            "<definedNames><definedName name=\"Rate\">S1!$A$1</definedName>"
            + "<definedName name=\"Rate\" localSheetId=\"1\">S2!$A$1</definedName>"
            + "<definedName name=\"_xlnm._FilterDatabase\" localSheetId=\"0\" hidden=\"1\">S1!$A$1:$B$2</definedName>"
            + "<definedName name=\"_xlfn.XLOOKUP\" hidden=\"1\">#NAME?</definedName>"
            + "<definedName name=\"_xlnm.Print_Area\" localSheetId=\"0\">S1!$A$1:$B$2</definedName></definedNames>"
        let read = try await readGrid(book)
        #expect(
            read.grid.names == [
                GridName(name: "Rate", sheet: nil, body: "S1!$A$1"),
                GridName(name: "Rate", sheet: "S2", body: "S2!$A$1"),
                GridName(name: "_xlnm.Print_Area", sheet: "S1", body: "S1!$A$1:$B$2"),
            ])
        #expect(
            read.grid.sheets[0].merges == [
                GridArea(firstRow: 1, firstColumn: 1, lastRow: 1, lastColumn: 2),
                GridArea(firstRow: 5, firstColumn: 2, lastRow: 6, lastColumn: 3),
            ])
    }

    @Test func notesAndTalks() async throws {
        let read = try await readGrid(Fixtures.url("A-02/pos_comments_threaded.xlsx"))
        #expect(read.notes == ["A1=note", "B2=q\na"])
    }

    // MARK: real books; what they hold was read from their XML by another program (01.01.2027)

    private static let corpus = Fixtures.root.deletingLastPathComponent().appending(path: "Corpus/public")

    @Test func aStrictBook() async throws {
        let read = try await readGrid(Self.corpus.appending(path: "poi/SampleSS.strict.xlsx"))
        #expect(read.grid.sheets.map(\.name) == ["First Sheet", "Sheet Number 2", "Sheet3"])
        #expect(
            read.lines(0) == ["A1=Test spreadsheet", "A2=2nd row", "B2=2nd row 2nd column", "A4=This one is red"])
        #expect(
            read.lines(1) == [
                "A1=Start of 2nd sheet", "A2=Sheet 2 row 2", "A4=I'm in bold blue, on a yellow background", "A6=cb=1",
                "B6=cb=10", "C6=cb=2", "D6=cb=sum", "A7=1.0", "B7=10.0", "C7=2.0", "D7=13.0{SUM(A7:C7)}",
            ])
    }

    @Test func aBookOfErrors() async throws {
        let read = try await readGrid(Self.corpus.appending(path: "calamine/errors.xlsx"))
        #expect(
            read.lines(0) == [
                "A1=#DIV/0!{5/0}", "A2=#NAME?{A0}", "A3=#VALUE!{AVERAGE(\"a\",\"b\")}", "A4=#NULL!{A1:B1 D1:D9}",
                "A5=#REF!{'[Feuil8]Feuil8'!A1}", "A6=#NUM!{SQRT(-4)}", "A7=#N/A{VLOOKUP(B1,B1,B1,3)}",
            ])
        #expect(read.grid.objects[.externalLinks]?.count == 1)
    }

    @Test func aBookFromGoogleSheets() async throws {
        let read = try await readGrid(Self.corpus.appending(path: "closedxml/Other/GoogleSheets/file1.xlsx"))
        #expect(read.lines(0) == ["A1=test1", "B1=aaa", "A2=test2"])
    }

    /// Every book of the repository: no trap, cells in order, the same grid twice.
    @Test func allBooksOfTheRepository() async throws {
        var (read, refused) = (0, 0)
        for root in [Fixtures.root, Self.corpus] {
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL]
            for file in (files ?? [])
            where ["xlsx", "xlsm", "xltx", "xltm", "xlsb", "xls"].contains(file.pathExtension) {
                do {
                    let pool = ComparePool()
                    let first = try await readGrid(file, pool: pool, looks: true).grid
                    let second = try await readGrid(file, pool: pool, looks: true).grid
                    for (one, two) in Swift.zip(first.sheets, second.sheets) {
                        #expect(one.cells == two.cells && one.notes == two.notes, "\(file.lastPathComponent)")
                        let isOrdered = Swift.zip(one.cells, one.cells.dropFirst()).allSatisfy {
                            ($0.row, $0.column) < ($1.row, $1.column)
                        }
                        #expect(isOrdered, "\(file.lastPathComponent)")
                    }
                    #expect(first.names == second.names && first.objects == second.objects, "\(file.lastPathComponent)")
                    read += 1
                } catch {
                    refused += 1
                }
            }
        }
        #expect(read > 700)
        #expect(refused < 130)
    }

    @Test func aLongSharedFormulaHasAnEnd() {
        let texts = GridTexts(ComparePool(), maxWritten: 10)
        _ = texts.writtenNumber([1, 2, 3, 4, 5])
        _ = texts.writtenNumber([1, 2, 3, 4, 5])
        #expect(!texts.isFull)
        _ = texts.writtenNumber([1])
        #expect(texts.isFull)
    }
}
