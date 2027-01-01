import Testing

@testable import XLCore

@Suite("BookGridReader: formulas")
struct GridFormulaTests {
    private func moved(_ formula: String, rows: Int32, columns: Int32) -> String {
        var out: [UInt8] = []
        GridFormula(formula).write(rows: rows, columns: columns, to: &out)
        return String(decoding: out, as: UTF8.self)
    }

    @Test(arguments: [
        ("A1+$A1+A$1+$A$1", "C2+$A2+C$1+$A$1"),
        ("SUM(A:A,$B:C,1:2,$3:4)", "SUM(C:C,$B:E,2:3,$3:5)"),
        ("Z9&\"A1\"&'A1'!A1&S1!B2:C3", "AB10&\"A1\"&'A1'!C2&S1!D3:E4"),
        ("LOG10(AZ1)+A1()+Table1[A1]+Rate+1.5E3", "LOG10(BB2)+A1()+Table1[A1]+Rate+1.5E3"),
        ("XFC1+A1", "#REF!+C2"),
        ("SUM(A1048576:B1)", "SUM(#REF!)"),
        ("S1!XFD1:XFD2", "S1!#REF!"),
        ("SUM(A1:B$1)", "SUM(C$1:D2)"),
        ("SUM($C1:B1)", "SUM($C2:D2)"),
        ("SUM($B1:A1)", "SUM($B2:C2)"),
        ("'[1]My sheet'!A1+[2]S!A1", "'[1]My sheet'!C2+[2]S!C2"),
        ("A1#", "C2#"),
    ])
    func movesOneRowDownAndTwoColumnsRight(formula: String, expected: String) {
        #expect(moved(formula, rows: 1, columns: 2) == expected)
    }

    @Test func movesBackToTheEdge() {
        #expect(moved("C5+B2", rows: -2, columns: -1) == "B3+#REF!")
        #expect(moved("A3:A$5", rows: 4, columns: 0) == "A$5:A7")
        #expect(moved("$A$1+1", rows: 4, columns: 9) == "$A$1+1")
        #expect(!GridFormula("$A$1+1").isMovable)
    }

    @Test func linksByName() {
        let links = GridLinks(names: ["Prices 2026.xlsx", nil, "It's [v2].xlsx"])
        #expect(links.named("[1]S!A1+1") == "'[Prices 2026.xlsx]S'!A1+1")
        #expect(
            links.named("SUM([1]S:T!A1,[1]'My s'!B2)") == "SUM('[Prices 2026.xlsx]S:T'!A1,'[Prices 2026.xlsx]My s'!B2)")
        #expect(links.named("'[1]My s'!A1") == "'[Prices 2026.xlsx]My s'!A1")
        #expect(links.named("[1]!Rate") == "'[Prices 2026.xlsx]'!Rate")
        #expect(links.named("[3]S!A1") == "'[It''s (v2).xlsx]S'!A1")
        for same in ["[2]S!A1", "[0]!Rate", "[9]S!A1", "\"[1]\"&A1", "Table1[1]", "A1"] {
            #expect(links.named(same) == same)
        }
        // the name is a path for the lexer: nobody takes the cell for one of this book
        let kinds = FormulaLexer.tokens(of: links.named("[1]S!A1")).map(\.kind)
        #expect(kinds.contains(.externalPath))
    }

    @Test func fileNames() {
        #expect(GridLinks.fileName("file:///C:\\Reports\\Prices%202026.xlsx") == "Prices 2026.xlsx")
        #expect(GridLinks.fileName("https://host/a/B.xlsx?web=1") == "B.xlsx")
        #expect(GridLinks.fileName("../%D0%90.xlsx") == "А.xlsx")
        #expect(GridLinks.fileName("100%.xlsx") == "100%.xlsx")
        #expect(GridLinks.fileName("") == nil)
    }

    @Test func sharedArrayAndTableFormulas() async throws {
        var book = GridBook()
        book.sheets = [
            """
            <sheetData><row r="1"><c r="A1"><f t="shared" si="3"/><v>0</v></c>\
            <c r="B1"><f t="shared" ref="B1:C3" si="0">A1*$D$1</f><v>1</v></c><c r="C1"><f t="shared" si="0"/></c></row>\
            <row r="3"><c r="B3"><f t="shared" si="0"/><v>2</v></c><c r="C3"><f t="shared" si="0">OWN(A1)</f><v>2</v></c>\
            </row><row r="4"><c r="A4"><f t="shared" ref="A1:A4" si="3">B4+1</f><v>1</v></c>\
            <c r="B4"><f t="array" ref="B4:C4">TRANSPOSE(A1:A2)</f><v>1</v></c><c r="C4"><v>2</v></c>\
            <c r="D4"><f t="dataTable" ref="D4:D5" dt2D="0" dtr="0" r1="A9"/><v>1</v></c>\
            <c r="E4"><f t="dataTable" ref="E4:E5" dt2D="1" dtr="1" r1="A9" r2="B9"/><v>1</v></c>\
            <c r="F4"><f t="dataTable" ref="F4:F5" dtr="1" r1="A9" del1="1"/><v>1</v></c>\
            <c r="G4"><f t="shared" si="8"/><v>5</v></c></row></sheetData>
            """
        ]
        let read = try await readGrid(book)
        #expect(
            read.lines(0) == [
                "A1=0.0{B1+1}", "B1=1.0{A1*$D$1}", "C1={B1*$D$1}", "B3=2.0{A3*$D$1}", "C3=2.0{OWN(A1)}", "A4=1.0{B4+1}",
                "B4=1.0{TRANSPOSE(A1:A2)}", "C4=2.0", "D4=1.0{TABLE(,A9)}", "E4=1.0{TABLE(A9,B9)}",
                "F4=1.0{TABLE(#REF!,)}", "G4=5.0",
            ])
    }

    @Test func aFormulaToAnotherBookDoesNotDependOnTheNumberOfItsLink() async throws {
        func book(_ files: [String], number: Int) -> GridBook {
            var book = GridBook()
            let cell = "<c r=\"A1\"><f t=\"shared\" ref=\"A1:A2\" si=\"0\">[\(number)]S!A1</f></c>"
            book.sheets = [
                "<sheetData><row r=\"1\">\(cell)</row><row r=\"2\"><c r=\"A2\"><f t=\"shared\" si=\"0\"/></c></row></sheetData>"
            ]
            for (index, file) in files.enumerated() {
                let name = "xl/externalLinks/externalLink\(index).xml"
                book.add("externalLink", name, "<externalLink/>")
                book.links.append(
                    .init(source: name, type: GridBook.office + "externalLinkPath", target: file, isExternal: true))
            }
            let references = files.indices.map { "<externalReference r:id=\"$ID\($0 + 1)\"/>" }.joined()
            book.workbook =
                "<externalReferences>\(references)</externalReferences>"
                + "<definedNames><definedName name=\"N\">[\(number)]S!$A$1</definedName></definedNames>"
            return book
        }
        let old = try await readGrid(book(["a.xlsx", "dir/b%20c.xlsx"], number: 2))
        let new = try await readGrid(book(["b%20c.xlsx"], number: 1))
        #expect(old.lines(0) == ["A1={'[b c.xlsx]S'!A1}", "A2={'[b c.xlsx]S'!A2}"])
        #expect(new.lines(0) == old.lines(0))
        #expect(old.grid.names == new.grid.names)
        #expect(old.grid.objects[.externalLinks]?.count == 2)
        #expect(new.grid.objects[.externalLinks]?.count == 1)
    }
}
