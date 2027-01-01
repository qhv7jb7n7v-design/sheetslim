import Foundation
import Testing

@testable import XLCore

@Suite("BookGridReader: objects")
struct GridObjectTests {
    private static let drawings =
        "xmlns:a=\"\(GridBook.main)drawingml/2006/main\" "
        + "xmlns:xdr=\"\(GridBook.main)drawingml/2006/spreadsheetDrawing\" xmlns:r=\"\(GridBook.office.dropLast())\""

    private struct Change {
        var range = "S1!$A$1:$A$5"
        var cached = "1"
        var picture = "bytes of a picture"
        var column = "Price"
        var tableArea = "A1:B5"
        var rule = "$A1>5"
        var ruleArea = "A1:B5"
        var list = "1,2"
        var command = "SELECT 1"
        var fill = "FF0000"
    }

    /// One of everything, from two sheets; `isSaved`: as another save would have it.
    private func book(_ change: Change = Change(), isSaved: Bool = false) -> GridBook {
        var book = GridBook(isRenumbered: isSaved)
        let number = isSaved ? 8 : 1
        let sheet = GridBook.sheetName(1, isSaved)
        let rule =
            "<cfRule type=\"expression\" dxfId=\"\(isSaved ? 1 : 0)\" priority=\"\(number)\">"
            + "<formula>\(change.rule)</formula></cfRule>"
        // Excel splits the area of a rule and joins it again
        let areas = isSaved && change.rule == "$A1>5" ? ["A1:B2", "A3:B5"] : [change.ruleArea]
        let blocks = areas.map { area in
            let row = area == "A3:B5" ? rule.replacing("$A1", with: "$A3") : rule
            return "<conditionalFormatting sqref=\"\(area)\">\(row)</conditionalFormatting>"
        }
        book.sheets = [
            "<sheetData/>\(blocks.joined())<dataValidations><dataValidation type=\"list\" sqref=\"C1\""
                + (isSaved ? " allowBlank=\"0\" operator=\"between\"" : "")
                + "><formula1>\"\(change.list)\"</formula1></dataValidation></dataValidations>"
        ]
        let format = "<dxf><fill><patternFill><bgColor rgb=\"FF\(change.fill)\"/></patternFill></fill></dxf>"
        book.addStyles("<dxfs>\(isSaved ? "<dxf><font><b/></font></dxf>" : "")\(format)</dxfs>")

        let chart = "xl/charts/chart\(number).xml"
        let drawing = "xl/drawings/drawing\(number).xml"
        let image = "xl/media/image\(number).png"
        book.add(
            "drawing", drawing,
            "<xdr:wsDr \(Self.drawings)><xdr:pic><xdr:blipFill><a:blip r:embed=\"$ID1\"/></xdr:blipFill></xdr:pic>"
                + "</xdr:wsDr>", from: sheet)
        book.add(
            "chart", chart,
            "<c:chartSpace xmlns:c=\"\(GridBook.main)drawingml/2006/chart\" \(Self.drawings)><c:chart>"
                + (isSaved ? "<c:autoTitleDeleted val=\"0\"/>" : "")
                + "<c:lineChart><c:ser><c:val><c:numRef><c:f>\(change.range)</c:f><c:numCache><c:pt idx=\"0\"><c:v>"
                + "\(change.cached)</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser></c:lineChart></c:chart></c:chartSpace>",
            from: drawing)
        book.add("image", image, change.picture, from: drawing)
        let main = "xmlns=\"\(GridBook.main)spreadsheetml/2006/main\""
        book.add(
            "table", "xl/tables/table\(number).xml",
            "<table \(main) id=\"\(number)\" name=\"T\" displayName=\"T\" ref=\"\(change.tableArea)\"><tableColumns>"
                + "<tableColumn id=\"\(number)\" name=\"\(change.column)\"/></tableColumns></table>", from: sheet)
        book.add(
            "connections", "xl/connections.xml",
            "<connections \(main)><connection id=\"\(number)\" name=\"Q\" refreshedVersion=\"\(number)\">"
                + "<dbPr connection=\"x\" command=\"\(change.command)\"/></connection></connections>")
        return book
    }

    private func objects(_ book: GridBook) async throws -> [CompareObject: GridObject] {
        try await readGrid(book).grid.objects
    }

    /// Without the two that every book has.
    private func found(_ book: GridBook) async throws -> [CompareObject: GridObject] {
        try await objects(book).filter { ![.calculation, .dateSystem].contains($0.key) }
    }

    @Test func aSaveIsNotAChange() async throws {
        let old = try await objects(book())
        var change = Change()
        change.cached = "2"
        let new = try await objects(book(change, isSaved: true))
        #expect(old == new)
        #expect(
            old.mapValues(\.count) == [
                .charts: 1, .pictures: 1, .tables: 1, .connections: 1, .conditionalFormats: 1, .dataValidation: 1,
                .calculation: 1, .dateSystem: 1,
            ])
        #expect(old.values.allSatisfy { $0.digest.count == 32 })
    }

    @Test func everyChangeIsToldOfItsOwnKind() async throws {
        let old = try await objects(book())
        let changes: [(CompareObject, (inout Change) -> Void)] = [
            (.charts, { $0.range = "S1!$A$1:$A$6" }), (.pictures, { $0.picture = "another picture" }),
            (.tables, { $0.column = "Cost" }), (.connections, { $0.command = "SELECT 2" }),
            (.conditionalFormats, { $0.rule = "$A1>6" }), (.conditionalFormats, { $0.ruleArea = "A1:C5" }),
            (.conditionalFormats, { $0.fill = "00FF00" }), (.dataValidation, { $0.list = "1,2,3" }),
        ]
        for (object, edit) in changes {
            var change = Change()
            edit(&change)
            let new = try await objects(book(change))
            #expect(CompareObject.allCases.filter { old[$0] != new[$0] } == [object])
        }
    }

    @Test func aTableIsAlsoItsNumberOfRowsAndARuleIsNot() async throws {
        let old = try await objects(book())
        var change = Change()
        change.ruleArea = "A1:B9"
        change.tableArea = "A3:B7"
        #expect(try await objects(book(change)) == old)
        change.tableArea = "A1:B9"
        let new = try await objects(book(change))
        #expect(CompareObject.allCases.filter { old[$0] != new[$0] } == [.tables])
    }

    @Test func macrosByTheirText() async throws {
        let corpus = Fixtures.root.deletingLastPathComponent().appending(path: "Corpus/public")
        let macros = try await readGrid(corpus.appending(path: "calamine/vba.xlsm")).grid.objects[.macros]
        #expect(macros?.count == 1)
        #expect(macros?.digest.count == 32)
        // a project that cannot be read: it is there, and that is all
        var book = GridBook()
        book.sheets = ["<sheetData/>"]
        book.parts.append(("xl/vbaProject.bin", "no project"))
        book.links.append(
            .init(type: GridBook.microsoft + "2006/relationships/vbaProject", target: "xl/vbaProject.bin"))
        #expect(try await found(book) == [.macros: GridObject(count: 1, digest: [])])
    }

    @Test func pivotTablesAndPicturesInCells() async throws {
        let corpus = Fixtures.root.deletingLastPathComponent().appending(path: "Corpus/public")
        let objects = try await readGrid(corpus.appending(path: "calamine/pivots.xlsx")).grid.objects
        #expect(objects[.pivotTables]?.count == 5)
        #expect(objects[.connections]?.count == 1)
        #expect(
            try await readGrid(corpus.appending(path: "calamine/picture_richdata.xlsx")).grid.objects[.pictures]?.count
                == 1)
    }
}
