import Foundation
import Testing

@testable import XLCore

/// What of a sheet and a book is no cell: a change is told, another way to write the same is not.
@Suite("BookGridReader: what a sheet says beside its cells")
struct GridFactTests {
    private func book(
        _ sheet: String, workbook: String = "", properties: String = "", link: String? = nil, shapes: String? = nil
    ) -> GridBook {
        var book = GridBook(sheets: [sheet], workbook: workbook, properties: properties)
        if let link {
            book.links.append(
                .init(
                    source: "xl/worksheets/sheet1.xml", type: GridBook.office + "hyperlink", target: link,
                    isExternal: true))
        }
        if let shapes {
            book.add(
                "drawing", "xl/drawings/drawing1.xml",
                "<xdr:wsDr xmlns:xdr=\"\(GridBook.main)drawingml/2006/spreadsheetDrawing\" "
                    + "xmlns:a=\"\(GridBook.main)drawingml/2006/main\" "
                    + "xmlns:mc=\"\(GridBook.main)markup-compatibility/2006\" "
                    + "xmlns:a14=\"http://schemas.microsoft.com/office/drawing/2010/main\">\(shapes)</xdr:wsDr>",
                from: "xl/worksheets/sheet1.xml")
        }
        return book
    }

    /// The kinds that differ, with how many there are in each book.
    private func changes(_ old: GridBook, _ new: GridBook) async throws -> [String] {
        let one = try await readGrid(old).grid
        let two = try await readGrid(new).grid
        return MatchExtras.objects(one, two).map { "\($0.object) \($0.before ?? -1)>\($0.after ?? -1)" }
    }

    @Test func hiddenLines() async throws {
        func sheet(_ columns: String, _ rows: String) -> GridBook {
            book("\(columns)<sheetData>\(rows)</sheetData>")
        }
        let old = sheet("", "<row r=\"1\"/><row r=\"2\"/>")
        check(try await changes(old, sheet("", "<row r=\"1\"/><row r=\"2\" hidden=\"1\"/>")), ["hiddenLines 0>1"])
        let columns =
            "<cols><col min=\"2\" max=\"4\" width=\"0\" hidden=\"1\"/><col min=\"9\" max=\"9\" width=\"5\"/></cols>"
        check(try await changes(old, sheet(columns, "")), ["hiddenLines 0>3"])
        let tail = "<cols><col min=\"5\" max=\"16384\" width=\"9\" hidden=\"true\"/></cols>"
        check(try await changes(old, sheet(tail, "")), ["hiddenLines 0>1"])
        // one row further down
        let hidden = sheet(columns, "<row r=\"7\" hidden=\"1\"/>")
        check(try await changes(hidden, sheet(columns, "<row r=\"8\" hidden=\"true\"/>")), [])
    }

    @Test func hyperlinks() async throws {
        func sheet(_ place: String, link: String? = nil, cell: String = "A1") -> GridBook {
            book("<sheetData/><hyperlinks><hyperlink ref=\"\(cell)\" \(place)/></hyperlinks>", link: link)
        }
        let one = "https://example.com/a"
        let old = sheet("r:id=\"r0\"", link: one)
        check(try await changes(book("<sheetData/>"), old), ["hyperlinks 0>1"])
        check(try await changes(old, sheet("r:id=\"r0\" display=\"x\"", link: one, cell: "A5")), [])
        check(try await changes(old, sheet("r:id=\"r0\"", link: "https://example.com/b")), ["hyperlinks 1>1"])
        // as Excel for Mac saves it
        check(
            try await changes(
                sheet("r:id=\"r0\"", link: "\u{439}.xlsx"), sheet("r:id=\"r0\"", link: "\u{438}\u{306}.xlsx")), [])
        let inside = sheet("location=\"'S2'!B4\"")
        check(try await changes(inside, sheet("location=\"S2!B9\"")), [])
        check(try await changes(inside, sheet("location=\"S2!C4\"")), ["hyperlinks 1>1"])
        check(try await changes(inside, sheet("location=\"Total\"")), ["hyperlinks 1>1"])
    }

    @Test func shapes() async throws {
        func run(_ text: String) -> String { "<a:r><a:t>\(text)</a:t></a:r>" }
        func shape(_ text: String, mark: String = "", attributes: String = "") -> String {
            "<xdr:sp \(attributes)><xdr:nvSpPr>\(mark)</xdr:nvSpPr><xdr:txBody><a:p>\(text)</a:p></xdr:txBody></xdr:sp>"
        }
        func sheet(_ shapes: String) -> GridBook { book("<sheetData/><drawing r:id=\"r0\"/>", shapes: shapes) }
        let old = sheet(shape(run("Note one")))
        let twice =
            "<mc:AlternateContent><mc:Choice>\(shape(run("Note ") + run("one")))</mc:Choice>"
            + "<mc:Fallback>\(shape(run("old")))</mc:Fallback></mc:AlternateContent>"
        check(try await changes(old, sheet(twice)), [])
        check(try await changes(old, sheet(shape(run("Note two")))), ["shapes 1>1"])
        check(try await changes(old, sheet("")), ["shapes 1>0"])
        // the twin of a control that older files have in the VML part only
        check(try await changes(sheet(""), sheet(shape("", mark: "<a14:compatExt spid=\"x\"/>"))), [])
        // the text of a linked box is the value of its cell
        let linked = "textlink=\"S1!$A$1\""
        check(
            try await changes(
                sheet(shape(run("1"), attributes: linked)), sheet(shape(run("2"), attributes: linked))), [])
    }

    @Test func filters() async throws {
        func sheet(_ area: String, _ body: String) -> GridBook {
            book("<sheetData/><autoFilter ref=\"\(area)\">\(body)</autoFilter>")
        }
        func values(_ values: String...) -> String {
            let list = values.map { "<filter val=\"\($0)\"/>" }.joined()
            return "<filterColumn colId=\"1\"><filters>\(list)</filters></filterColumn>"
        }
        let old = sheet("A1:C9", values("a", "b"))
        check(try await changes(book("<sheetData/>"), old), ["filters 0>1"])
        let sorted = "<sortState ref=\"A2:C20\"><sortCondition ref=\"A2\"/></sortState>"
        check(try await changes(old, sheet("A1:C20", values("b", "a") + sorted)), [])
        check(try await changes(old, sheet("A1:C9", values("a"))), ["filters 1>1"])
        func today(_ value: Int) -> String {
            "<filterColumn colId=\"0\"><dynamicFilter type=\"today\" val=\"\(value)\" maxVal=\"\(value + 1)\"/>"
                + "</filterColumn>"
        }
        check(try await changes(sheet("A1:C9", today(5)), sheet("A1:C9", today(6))), [])
        // views of other users have filters of their own
        let view = "<customSheetViews><customSheetView><autoFilter ref=\"A1:C9\"/></customSheetView></customSheetViews>"
        check(try await changes(book("<sheetData/>"), book("<sheetData/>\(view)")), [])
    }

    @Test func arrayFormulas() async throws {
        func sheet(_ attributes: String, cell: String = "") -> GridBook {
            let formula = "<f \(attributes)>SUM(B1:B2*2)</f><v>1</v>"
            return book("<sheetData><row r=\"1\"><c r=\"A1\"\(cell)>\(formula)</c></row></sheetData>")
        }
        let array = sheet("t=\"array\" ref=\"A1\"")
        check(try await changes(sheet(""), array), ["arrayFormulas 0>1"])
        check(try await changes(array, sheet("t=\"array\" ref=\"A1\"", cell: " cm=\"1\"")), [])
    }

    @Test func protection() async throws {
        func sheet(_ attributes: String) -> GridBook { book("<sheetData/><sheetProtection \(attributes)/>") }
        let old = sheet("sheet=\"1\" password=\"CC1A\"")
        check(try await changes(sheet("objects=\"1\""), old), ["protection 0>1"])
        let other = "sheet=\"true\" algorithmName=\"SHA-512\" hashValue=\"x\" saltValue=\"y\" formatCells=\"1\""
        check(try await changes(old, sheet(other)), [])
        check(try await changes(old, sheet("sheet=\"1\"")), ["protection 1>1"])
        check(try await changes(old, sheet("sheet=\"1\" password=\"CC1A\" sort=\"0\"")), ["protection 1>1"])
        let locked = book(
            "<sheetData/>", properties: "<workbookProtection lockStructure=\"1\" workbookPassword=\"1\"/>")
        check(try await changes(book("<sheetData/>"), locked), ["protection 0>1"])
    }

    @Test func headersAndFooters() async throws {
        func sheet(_ body: String, _ attributes: String = "") -> GridBook {
            book("<sheetData/><headerFooter \(attributes)>\(body)</headerFooter>")
        }
        let header = "<oddHeader>&amp;CPage</oddHeader>"
        let old = sheet(header)
        check(try await changes(sheet(""), old), ["headersFooters 0>1"])
        // texts for even pages that are not in use
        let unused = sheet("\(header)<oddFooter/><evenHeader>x</evenHeader>", "alignWithMargins=\"0\"")
        check(try await changes(old, unused), [])
        check(try await changes(old, sheet("<oddHeader>&amp;CSheet</oddHeader>")), ["headersFooters 1>1"])
    }

    @Test func calculationAndDates() async throws {
        func settings(_ text: String, _ properties: String = "") -> GridBook {
            book("<sheetData/>", workbook: text, properties: properties)
        }
        let old = settings("")
        let usual = "<calcPr calcId=\"191029\" fullCalcOnLoad=\"1\" iterateCount=\"9\"/>"
        check(try await changes(old, settings(usual)), [])
        check(try await changes(old, settings("<calcPr calcMode=\"manual\"/>")), ["calculation 1>1"])
        check(
            try await changes(
                settings("<calcPr iterate=\"1\"/>"), settings("<calcPr iterate=\"1\" iterateDelta=\"1E-3\"/>")), [])
        check(try await changes(old, settings("", "<workbookPr date1904=\"1\"/>")), ["dateSystem 1>1"])
    }
}
