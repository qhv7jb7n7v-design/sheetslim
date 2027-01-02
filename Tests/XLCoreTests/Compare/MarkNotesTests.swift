import Foundation
import Testing

@testable import XLCore
@testable import XLPackage

#if canImport(FoundationXML)
    import FoundationXML
#endif

// Notes at the changed cells (design 10.1, section 6.1): where they go in every state a sheet may be in, and that a copy
// with a wrong one does not appear.

private typealias Book = MarkTest

/// What a copy says about the notes of a sheet, read by neither the writer nor the check.
private struct SeenNotes {
    struct Note: Equatable {
        let cell: String
        let author: String
        let text: String
    }

    var notes: [Note] = []
    /// `Row`, `Column` of each shape of a note, as a cell.
    var shapes: [String] = []
    var ids: [String] = []
    var anchors: [[Int]] = []
    var maps: [String] = []
    var vml = ""

    init(_ sheet: Int, _ copy: PreflightResult) throws {
        let part = PartName(rawValue: "/xl/worksheets/sheet\(sheet).xml")
        try self.init(part, copy)
    }

    init(_ part: PartName, _ copy: PreflightResult) throws {
        let graph = try #require(copy.context?.graph)
        func target(_ kind: String) -> PartName? {
            let links = graph.relationships(from: part).filter { $0.kind.rawValue == kind }
            guard let link = links.last, case .part(let found) = link.target else { return nil }
            return found
        }
        let sheet = try XMLDocument(xmlString: Book.text(part.rawValue, copy))
        if let comments = target("comments") {
            let tree = try XMLDocument(xmlString: Book.text(comments.rawValue, copy))
            let authors = try tree.nodes(forXPath: "//*[local-name()='author']").map { $0.stringValue ?? "" }
            notes = try tree.nodes(forXPath: "//*[local-name()='comment']").compactMap { $0 as? XMLElement }.map {
                let number = try #require(Int(try Self.attribute("authorId", $0)))
                let text = try $0.nodes(forXPath: ".//*[local-name()='t']").map { $0.stringValue ?? "" }.joined()
                return Note(
                    cell: try Self.attribute("ref", $0), author: authors[number], text: text)
            }
        }
        let legacy = try sheet.nodes(forXPath: "/*//*[local-name()='legacyDrawing']/@*[local-name()='id']")
        guard let id = legacy.first?.stringValue, let link = graph.relationship(from: part, id: id),
            case .part(let drawing) = link.target
        else { return }
        vml = try Book.text(drawing.rawValue, copy)
        let tree = try XMLDocument(xmlString: vml)
        maps = try tree.nodes(forXPath: "//*[local-name()='idmap']/@data").map { $0.stringValue ?? "" }
        for shape in try tree.nodes(forXPath: "/*/*[local-name()='shape']").compactMap({ $0 as? XMLElement }) {
            func value(_ name: String) throws -> String {
                try shape.nodes(forXPath: "./*[@ObjectType='Note']/*[local-name()='\(name)']").first?.stringValue ?? ""
            }
            guard let row = Int(try value("Row")), let column = Int(try value("Column")) else { continue }
            shapes.append(CompareAddress(row: row + 1, column: column + 1).text)
            ids.append(try Self.attribute("id", shape))
            anchors.append(
                try value("Anchor").split(separator: ",").compactMap {
                    Int($0.trimmingCharacters(in: .whitespacesAndNewlines))
                })
        }
    }

    var cells: [String] { notes.map(\.cell) }

    /// `attribute(forName:)` of Foundation on Linux does not find it under a default namespace.
    private static func attribute(_ name: String, _ element: XMLElement) throws -> String {
        try element.nodes(forXPath: "./@\(name)").first?.stringValue ?? ""
    }
}

private func note(_ row: Int, _ column: Int, _ text: String = "Было: 1\nСтало: 2", in sheet: String = "S")
    -> MarkedSheet.Note
{
    MarkedSheet.Note(
        link: MarkedSheet.Link(sheet: sheet, address: CompareAddress(row: row, column: column)), text: text)
}

private enum Parts {
    static let vmlType = "application/vnd.openxmlformats-officedocument.vmlDrawing"
    static let vml =
        "xmlns:v=\"urn:schemas-microsoft-com:vml\" xmlns:o=\"urn:schemas-microsoft-com:office:office\" "
        + "xmlns:x=\"urn:schemas-microsoft-com:office:excel\""
    static let button =
        "<v:shapetype id=\"_x0000_t201\" o:spt=\"201\"/><v:shape id=\"_x0000_s1025\" type=\"#_x0000_t201\">"
        + "<x:ClientData ObjectType=\"Button\"><x:Anchor>1, 0, 1, 0, 2, 0, 3, 0</x:Anchor></x:ClientData></v:shape>"
    static func shape(_ row: Int, _ column: Int, id: Int) -> String {
        "<v:shape id=\"_x0000_s\(id)\" type=\"#_x0000_t202\" style='visibility:hidden'><x:ClientData "
            + "ObjectType=\"Note\">\n <x:Row>\(row)</x:Row><x:Column>\(column)</x:Column></x:ClientData></v:shape>"
    }
    static func drawing(_ content: String, data: String = "1") -> String {
        "<xml \(vml)>\n <o:shapelayout v:ext=\"edit\">\n  <o:idmap v:ext=\"edit\" data=\"\(data)\"/>\n </o:shapelayout>"
            + "\(content)\n</xml>"
    }
    static let noteType = "<v:shapetype id=\"_x0000_t202\" o:spt=\"202.0\"/>"
    static func comments(_ cells: [String], prefix p: String = "", main: String = MarkTest.main) -> String {
        "<\(p)comments xmlns\(p.isEmpty ? "" : ":" + p.dropLast())=\"\(main)\"><\(p)authors><\(p)author>Иван</\(p)author>"
            + "<\(p)author/></\(p)authors><\(p)commentList>"
            + cells.map {
                "<\(p)comment ref=\"\($0)\" authorId=\"0\"><\(p)text><\(p)t>своё \($0)</\(p)t></\(p)text></\(p)comment>"
            }.joined() + "</\(p)commentList></\(p)comments>"
    }
    static func relationships(_ items: [(id: String, type: String, target: String)]) -> String {
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + items.map {
                "<Relationship Id=\"\($0.id)\" Type=\"\($0.type.hasPrefix("http") ? $0.type : MarkTest.office + "/" + $0.type)\" "
                    + "Target=\"\($0.target)\"/>"
            }.joined() + "</Relationships>"
    }
}

@Suite struct MarkNotesTests {
    private let space: MarkWorkspace

    init() throws { space = try MarkWorkspace() }

    private func list(_ notes: [MarkedSheet.Note]) -> MarkedSheet {
        var list = Book.list
        list.notes = notes
        list.noteAuthor = "Sheet & Slim"
        return list
    }

    /// The sheets of the book, with more parts and lines of `[Content_Types].xml`.
    private func book(_ sheets: [String], _ more: [(String, String)] = [], types: String = "") -> [PackagePart] {
        let names = ["S", "T", "U", "V"]
        var parts = Book.book(zip(names, sheets).map { Book.Sheet(name: $0, content: $1) })
        parts += more.map { PackagePart($0.0, $0.1) }
        let comments = more.map(\.0).filter { $0.hasPrefix("xl/c") }.map {
            "<Override PartName=\"/\($0)\" ContentType=\"\(MarkNoteHost.commentsType)\"/>"
        }
        parts[0].data = Array(
            String(decoding: parts[0].data, as: UTF8.self)
                .replacing(
                    "</Types>",
                    with:
                        "<Default Extension=\"vml\" ContentType=\"\(Parts.vmlType)\"/>\(comments.joined())\(types)</Types>"
                ).utf8)
        return parts
    }

    private func write(
        _ parts: [PackagePart], _ notes: [MarkedSheet.Note], diffs: [SheetDiff] = [Book.diff()],
        hooks: Executor.Hooks = Executor.Hooks()
    ) async throws -> (report: MarkedBookReport, copy: PreflightResult) {
        let source = try space.save(zip(parts))
        let new = await Book.open(source)
        #expect(MarkedBook.blocker(of: new) == nil)
        let report = try await MarkedBook.write(
            BookDiff(sheets: diffs), sheet: list(notes), new: new, source: source,
            to: .sibling(space.url("out.xlsx"), overwrite: true), progress: NoExecutionProgress(), hooks: hooks)
        #expect(report.notes + report.notesSkipped == notes.count)
        #expect(try Data(contentsOf: source) == Data(zip(parts)))
        let copy = await Book.open(space.url("out.xlsx"))
        #expect(copy.policy.writeBlockers.isEmpty)
        return (report, copy)
    }

    private static let after = "<pageMargins/><drawing r:id=\"no\"/>"

    // MARK: the states of a sheet

    @Test func aSheetWithNothing() async throws {
        let sheet = Book.sheet(
            Book.data, before: "<sheetFormatPr defaultRowHeight=\"15\"/>",
            after: "<sheetProtection sheet=\"1\" objects=\"1\"/><pageMargins/><tableParts count=\"0\"/>")
        var parts = Book.book([Book.Sheet(name: "S", content: sheet)])
        // a name that something speaks of is not free
        parts.append(PackagePart("xl/comments1.xml", "<a/>"))
        let (report, copy) = try await write(parts, [note(3, 2), note(2, 2, "x")])
        #expect(report.notes == 2)
        let seen = try SeenNotes(1, copy)
        #expect(
            seen.notes == [
                SeenNotes.Note(cell: "B2", author: "Sheet & Slim", text: "x"),
                SeenNotes.Note(cell: "B3", author: "Sheet & Slim", text: "Было: 1\nСтало: 2"),
            ])
        #expect(seen.shapes == ["B2", "B3"])
        #expect(seen.ids == ["_x0000_s1025", "_x0000_s1026"])
        #expect(seen.maps == ["1"])
        #expect(seen.anchors[0] == [2, 15, 0, 10, 4, 47, 2, 10])
        let types = try Book.text("/[Content_Types].xml", copy)
        #expect(types.contains("<Default Extension=\"vml\" ContentType=\"\(Parts.vmlType)\"/>"))
        #expect(types.contains("PartName=\"/xl/comments2.xml\""))
        let links = try Book.text("/xl/worksheets/_rels/sheet1.xml.rels", copy)
        #expect(links.contains("Id=\"rId1\" Type=\"\(Book.office)/comments\" Target=\"../comments2.xml\""))
        #expect(links.contains("Id=\"rId2\" Type=\"\(Book.office)/vmlDrawing\" Target=\"../drawings/vmlDrawing1.vml\""))
        #expect(
            try Book.text("/xl/worksheets/sheet1.xml", copy).contains(
                "<pageMargins/><legacyDrawing xmlns:r=\"\(Book.office)\" r:id=\"rId2\"/><tableParts"))
        // the source had no such part, and the list stands first all the same
        #expect(copy.context?.sheets.entries.first?.part?.rawValue == "/xl/worksheets/sheet2.xml")
    }

    /// The rules of the marks and the drawing go in at one place.
    @Test func aSheetThatEndsWithItsCells() async throws {
        let (_, copy) = try await write(
            Book.book([Book.Sheet(name: "S", content: Book.sheet(Book.data))]), [note(2, 2)])
        let text = try Book.text("/xl/worksheets/sheet1.xml", copy)
        #expect(text.contains("</sheetData><conditionalFormatting"))
        #expect(text.contains("</conditionalFormatting><legacyDrawing"))
        #expect(text.hasSuffix("/></worksheet>"))
    }

    @Test(arguments: ["", "x:"])
    func notesAndDrawing(_ prefix: String) async throws {
        let comments = Parts.comments(["A1", "B2"], prefix: prefix)
        let vml = Parts.drawing(Parts.noteType + Parts.shape(0, 0, id: 1_025) + Parts.shape(1, 1, id: 1_026))
        let (report, copy) = try await write(
            book(
                [Book.sheet(Book.data, after: "<legacyDrawing r:id=\"d\"/>")],
                [
                    (
                        "xl/worksheets/_rels/sheet1.xml.rels",
                        Parts.relationships([
                            ("c", "comments", "/xl/comments1.xml"), ("d", "vmlDrawing", "../drawings/v.vml"),
                        ])
                    ), ("xl/comments1.xml", comments), ("xl/drawings/v.vml", vml),
                ]), [note(2, 2), note(1, 3), note(1, 2)])
        #expect(report.notes == 2)
        #expect(report.notesSkipped == 1)
        let seen = try SeenNotes(1, copy)
        #expect(seen.cells == ["A1", "B2", "B1", "C1"])
        #expect(seen.notes.map(\.author) == ["Иван", "Иван", "Sheet & Slim", "Sheet & Slim"])
        #expect(seen.notes[1].text == "своё B2")
        #expect(seen.shapes == ["A1", "B2", "B1", "C1"])
        #expect(seen.ids == ["_x0000_s1025", "_x0000_s1026", "_x0000_s2049", "_x0000_s2050"])
        #expect(seen.maps == ["1,2"])
        // what was there is there byte for byte
        let now = try Book.text("/xl/comments1.xml", copy)
        let list = "</\(prefix)commentList>"
        #expect(
            now.contains(
                try #require(comments.split(separator: "<\(prefix)commentList>").last).dropLast(40 + prefix.count)))
        #expect(now.hasSuffix("</\(prefix)comment>\(list)</\(prefix)comments>"))
        #expect(seen.vml.replacing("data=\"1,2\"", with: "data=\"1\"").hasPrefix(vml.dropLast(7)))
        #expect(seen.vml.components(separatedBy: "_x0000_t202\" o:spt").count == 2)
        // nothing else was needed
        #expect(!(try Book.text("/xl/worksheets/_rels/sheet1.xml.rels", copy).contains("rId")))
    }

    @Test func aListOfNoRelationships() async throws {
        let empty = Parts.relationships([]).replacing("></Relationships>", with: " />")
        let (report, copy) = try await write(
            book([Book.sheet(Book.data)], [("xl/worksheets/_rels/sheet1.xml.rels", empty)]), [note(2, 2)])
        #expect(report.notes == 1)
        #expect(try SeenNotes(1, copy).shapes == ["B2"])
    }

    @Test func emptyLists() async throws {
        let comments = "<comments xmlns=\"\(Book.main)\"><authors/><commentList a=\"\"/></comments>"
        let (report, copy) = try await write(
            book(
                [Book.sheet(Book.data, after: "<legacyDrawing r:id=\"d\"/>")],
                [
                    (
                        "xl/worksheets/_rels/sheet1.xml.rels",
                        Parts.relationships([("c", "comments", "../c.xml"), ("d", "vmlDrawing", "../drawings/v.vml")])
                    ),
                    ("xl/c.xml", comments), ("xl/drawings/v.vml", Parts.drawing(Parts.button)),
                ]), [note(2, 2)])
        #expect(report.notes == 1)
        #expect(
            try Book.text("/xl/c.xml", copy).contains(
                "</author></authors><commentList a=\"\"><comment ref=\"B2\" authorId=\"0\""))
    }

    /// Buttons of a form, and no note yet.
    @Test func aDrawingWithoutNotes() async throws {
        let (report, copy) = try await write(
            book(
                [Book.sheet(Book.data, after: "<legacyDrawing r:id=\"rId7\"/>")],
                [
                    (
                        "xl/worksheets/_rels/sheet1.xml.rels",
                        Parts.relationships([("rId7", "vmlDrawing", "../drawings/v.vml")])
                    ), ("xl/drawings/v.vml", Parts.drawing(Parts.button)),
                ]), [note(2, 2)])
        #expect(report.notes == 1)
        let seen = try SeenNotes(1, copy)
        #expect(seen.cells == ["B2"])
        #expect(seen.shapes == ["B2"])
        #expect(seen.ids == ["_x0000_s2049"])
        #expect(seen.vml.contains(Parts.button + "<v:shapetype id=\"_x0000_t202\""))
        #expect(
            try Book.text("/xl/worksheets/_rels/sheet1.xml.rels", copy)
                .contains("<Relationship Id=\"rId8\" Type=\"\(Book.office)/comments\" Target=\"../comments1.xml\"/>"))
    }

    /// The pictures of headers are a drawing of their own, and the notes get another one.
    @Test func aDrawingOfTheHeaders() async throws {
        let pictures = Parts.drawing("<v:shape id=\"CH\" o:spid=\"_x0000_s3073\" type=\"#a\"/>", data: "3")
        let (report, copy) = try await write(
            book(
                [Book.sheet(Book.data, after: "<headerFooter/><legacyDrawingHF r:id=\"rId1\"/><extLst/>")],
                [
                    (
                        "xl/worksheets/_rels/sheet1.xml.rels",
                        Parts.relationships([("rId1", "vmlDrawing", "../drawings/vmlDrawing1.vml")])
                    ), ("xl/drawings/vmlDrawing1.vml", pictures),
                ]), [note(2, 2)])
        #expect(report.notes == 1)
        #expect(try Book.text("/xl/drawings/vmlDrawing1.vml", copy) == pictures)
        #expect(
            try Book.text("/xl/worksheets/sheet1.xml", copy)
                .contains("<headerFooter/><legacyDrawing xmlns:r=\"\(Book.office)\" r:id=\"rId3\"/><legacyDrawingHF"))
        #expect(try SeenNotes(1, copy).shapes == ["B2"])
    }

    /// Excel keeps a note with a shape for each talk.
    @Test(arguments: [true, false])
    func aTalk(_ isShown: Bool) async throws {
        let talks =
            "<t:ThreadedComments xmlns:t=\"http://schemas.microsoft.com/office/spreadsheetml/2018/threadedcomments\">"
            + "<t:threadedComment ref=\"B2\" id=\"{1}\"><t:text>x</t:text></t:threadedComment></t:ThreadedComments>"
        let cells = isShown ? ["B2"] : ["A1"]
        let (report, copy) = try await write(
            book(
                [Book.sheet(Book.data, after: "<legacyDrawing r:id=\"d\"/>")],
                [
                    (
                        "xl/worksheets/_rels/sheet1.xml.rels",
                        Parts.relationships([
                            (
                                "t", "http://schemas.microsoft.com/office/2017/10/relationships/threadedComment",
                                "../t.xml"
                            ), ("c", "comments", "../comments1.xml"), ("d", "vmlDrawing", "../drawings/v.vml"),
                        ])
                    ), ("xl/t.xml", talks), ("xl/comments1.xml", Parts.comments(cells)),
                    (
                        "xl/drawings/v.vml",
                        Parts.drawing(Parts.noteType + Parts.shape(isShown ? 1 : 0, isShown ? 1 : 0, id: 1_025))
                    ),
                ]), [note(2, 2), note(3, 2)])
        #expect(report.notes == (isShown ? 1 : 0))
        #expect(try SeenNotes(1, copy).cells == cells + (isShown ? ["B3"] : []))
        #expect(try Book.text("/xl/t.xml", copy) == talks)
    }

    @Test func mergedCells() async throws {
        let sheet = Book.sheet(
            Book.data,
            after: "<mergeCells count=\"2\"><mergeCell ref=\"B2:C4\"/><mergeCell ref=\"A6:A9\"/></mergeCells>")
        let (report, copy) = try await write(
            Book.book([Book.Sheet(name: "S", content: sheet)]),
            [note(3, 3, "covered"), note(2, 2, "the same place"), note(6, 1, "first"), note(5, 1, "free")])
        #expect(report.notesSkipped == 1)
        let seen = try SeenNotes(1, copy)
        #expect(seen.cells == ["B2", "A5", "A6"])
        #expect(seen.notes[0].text == "covered")
        // beside the area and not over it
        #expect(seen.anchors[0].first == 3)
    }

    /// Excel opens no Strict book with a new note, or shows none: the marks stay, and there are no notes.
    @Test func strict() async throws {
        let strict = "http://purl.oclc.org/ooxml/"
        let sheet =
            "<x:worksheet xmlns:x=\"\(strict)spreadsheetml/main\"><x:sheetData><x:row r=\"1\"><x:c r=\"A1\"><x:v>1</x:v>"
            + "</x:c></x:row></x:sheetData><x:pageMargins/></x:worksheet>"
        let parts = Book.book([Book.Sheet(name: "S", content: sheet)]).map { part in
            var part = part
            if part.name != "[Content_Types].xml" {
                part.data = Array(
                    String(decoding: part.data, as: UTF8.self)
                        .replacing(
                            "http://schemas.openxmlformats.org/spreadsheetml/2006/", with: strict + "spreadsheetml/"
                        )
                        .replacing(
                            "http://schemas.openxmlformats.org/officeDocument/2006/", with: strict + "officeDocument/"
                        ).utf8)
            }
            return part
        }
        let (report, copy) = try await write(parts, [note(1, 1)], diffs: [Book.diff(cells: [(1, 1)])])
        #expect(report.notes == 0)
        #expect(report.notesSkipped == 1)
        let text = try Book.text("/xl/worksheets/sheet1.xml", copy)
        #expect(text.contains("conditionalFormatting sqref=\"A1\""))
        #expect(!text.contains("legacyDrawing"))
        #expect(
            copy.context?.index.parts.contains { $0.rawValue.contains("comments") || $0.opcExtension == "vml" } == false
        )
    }

    @Test func severalSheetsHaveNumbersOfTheirOwn() async throws {
        // a drawing that is no XML uses numbers all the same
        let broken = Parts.drawing("<v:shape id=\"_x0000_s2050\"><br></v:shape>", data: "4,5")
        let sheets = (0..<4).map { Book.sheet(Book.data, after: $0 == 3 ? "<legacyDrawing r:id=\"d\"/>" : "") }
        let (report, copy) = try await write(
            book(
                sheets,
                [
                    ("xl/worksheets/_rels/sheet4.xml.rels", Parts.relationships([("d", "vmlDrawing", "../v.vml")])),
                    ("xl/v.vml", broken),
                ]), ["S", "T", "U", "V"].map { note(1, 1, in: $0) })
        // the last sheet cannot take one, and the book is written
        #expect(report.notes == 3)
        #expect(try (1...3).flatMap { try SeenNotes($0, copy).maps } == ["1", "3", "6"])
        #expect(try SeenNotes(3, copy).ids == ["_x0000_s6145"])
        #expect(try Book.text("/xl/v.vml", copy) == broken)
        #expect(try Book.text("/xl/worksheets/sheet1.xml", copy).contains("conditionalFormatting"))
    }

    // MARK: sheets that stay without

    @Test(arguments: [
        "shared", "sharedDrawing", "brokenComments", "twoLists", "badReference", "html", "utf16", "noRoot", "headers",
        "missingId", "order", "badMerge", "typeOfDrawing", "twoComments", "noDrawing", "noShape", "shapeInAGroup",
        "area",
        "twice", "alternative",
    ])
    func aSheetThatCannotTakeOne(_ state: String) async throws {
        var comments = Parts.comments(["A1"])
        var vml = Parts.drawing(Parts.noteType + Parts.shape(0, 0, id: 1_025))
        var after = "<legacyDrawing r:id=\"d\"/>"
        var links = [("c", "comments", "../comments1.xml"), ("d", "vmlDrawing", "../drawings/v.vml")]
        var second: [(String, String, String)] = []
        var more: [(String, String)] = []
        var types = ""
        switch state {
        case "shared": second = [links[0]]
        case "sharedDrawing": second = [links[1]]
        case "brokenComments": comments = "<comments xmlns=\"\(Book.main)\"><authors/>"
        case "twoLists": comments = comments.replacing("</comments>", with: "<commentList/></comments>")
        case "badReference": comments = comments.replacing("\"A1\"", with: "\"?\"")
        case "html": vml = vml.replacing("</v:shape>", with: "<br></v:shape>")
        case "utf16": vml = "<?xml version=\"1.0\" encoding=\"UTF-16\"?>" + vml
        case "noRoot": vml = vml.replacing("<xml ", with: "<html ").replacing("</xml>", with: "</html>")
        case "headers": after += "<legacyDrawingHF r:id=\"d\"/>"
        case "missingId": after = "<legacyDrawing/>"
        case "order": after = "<tableParts count=\"0\"/><legacyDrawing r:id=\"d\"/><drawing/>"
        case "typeOfDrawing": types = "<Override PartName=\"/xl/drawings/v.vml\" ContentType=\"application/xml\"/>"
        // Excel refuses a book where a new note has a shape and one of its own has none
        case "noDrawing": (after, links) = ("", [links[0]])
        case "noShape": comments = Parts.comments(["A1", "B5"])
        case "shapeInAGroup":
            vml = Parts.drawing(Parts.noteType + "<v:group>" + Parts.shape(0, 0, id: 1_025) + "</v:group>")
        case "area": comments = Parts.comments(["A1:A1"])
        case "twice": comments = Parts.comments(["A1", "A1"])
        case "alternative":
            after =
                "<mc:AlternateContent xmlns:mc=\"http://schemas.openxmlformats.org/markup-compatibility/2006\"><mc:Choice "
                + "xmlns:v=\"urn:schemas-microsoft-com:vml\" Requires=\"v\">\(after)</mc:Choice></mc:AlternateContent>"
        case "badMerge": after = "<mergeCells><mergeCell ref=\"A1:\"/></mergeCells>" + after
        default:
            links.append(("e", "comments", "../comments2.xml"))
            more = [("xl/comments2.xml", Parts.comments([]))]
        }
        var parts = book(
            [
                Book.sheet(Book.data, after: after),
                Book.sheet(Book.data, after: state == "sharedDrawing" ? "<legacyDrawing r:id=\"d\"/>" : ""),
            ],
            [
                ("xl/worksheets/_rels/sheet1.xml.rels", Parts.relationships(links)), ("xl/comments1.xml", comments),
                ("xl/drawings/v.vml", vml), ("xl/worksheets/_rels/sheet2.xml.rels", Parts.relationships(second)),
            ] + more, types: types)
        if state == "utf16" {
            let index = try #require(parts.firstIndex { $0.name == "xl/drawings/v.vml" })
            parts[index].data = [0xFF, 0xFE] + vml.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        }
        let (report, copy) = try await write(parts, [note(2, 2), note(2, 2, in: "T")])
        #expect(report.notes == (second.isEmpty ? 1 : 0))
        for name in ["/xl/comments1.xml", "/xl/drawings/v.vml", "/xl/worksheets/_rels/sheet1.xml.rels"] {
            let part = PartName(rawValue: name)
            let (old, new) = (await Book.open(space.url("new.xlsx")), copy)
            #expect(old.context?.index.entry(for: part)?.crc32 == new.context?.index.entry(for: part)?.crc32)
        }
        #expect(try Book.text("/xl/worksheets/sheet1.xml", copy).contains("conditionalFormatting sqref=\"B2\""))
    }

    /// No such sheet, no such cell, no text, a cell twice, a sheet that is no sheet of cells.
    @Test func notesWithoutAPlace() async throws {
        let (report, _) = try await write(
            Book.book([Book.Sheet(name: "S", content: Book.sheet(Book.data))]),
            [
                note(1, 1, in: "s2"), note(0, 1), note(1, 16_385), note(1_048_577, 1), note(4, 4, "\0"), note(5, 5),
                note(5, 5),
            ])
        #expect(report.notes == 1)
        #expect(report.notesSkipped == 6)
    }

    /// An id that the sheet names and its list does not have must not come to life.
    @Test func anIdThatLeadsNowhere() async throws {
        let (_, copy) = try await write(
            Book.book([
                Book.Sheet(name: "S", content: Book.sheet(Book.data, after: "<pageSetup r:id=\"rID1\"/>"))
            ]), [note(1, 1)])
        let links = try Book.text("/xl/worksheets/_rels/sheet1.xml.rels", copy)
        #expect(!links.contains("\"rId1\""))
        #expect(links.contains("\"rId2\""))
    }

    // MARK: the texts and the boxes

    @Test func texts() async throws {
        let long = String(repeating: "😀", count: 20_000)
        let wanted = [
            "=1+1 <b>&amp;]]>\"'", "a\u{1}_x0041_\u{FFFE}", "a\r\nb\rc\n", "  \t x ", long, "]]>",
        ]
        let (_, copy) = try await write(
            Book.book([Book.Sheet(name: "S", content: Book.sheet(Book.data))]),
            wanted.enumerated().map { note($0.offset + 1, 1, $0.element) })
        let found = try SeenNotes(1, copy).notes.map(\.text)
        #expect(found[0] == wanted[0])
        #expect(found[1] == "a_x0001__x005F_x0041__xFFFE_")
        #expect(found[2] == "a\nb\nc\n")
        #expect(found[3] == wanted[3])
        #expect(found[4].utf16.count == 32_766)
        #expect(found[5] == wanted[5])
    }

    /// Hidden and narrow columns, high rows, the last cell of a sheet: the box has its size and stays on the sheet.
    @Test func boxes() async throws {
        let cols = "<cols><col min=\"3\" max=\"3\" width=\"1\"/><col min=\"4\" max=\"16383\" hidden=\"1\"/></cols>"
        let row = "<row r=\"1\" ht=\"300\"><c r=\"A1\"><v>1</v></c></row><row r=\"2\" hidden=\"1\"/>"
        let (_, copy) = try await write(
            book([Book.sheet(Book.data), Book.sheet(row, before: cols)]),
            [
                note(1_048_576, 16_384), note(1, 16_384), note(1_048_576, 1), note(1, 1, in: "T"), note(3, 2, in: "T"),
            ])
        let first = try SeenNotes(1, copy)
        #expect(first.shapes == ["XFD1", "A1048576", "XFD1048576"])
        for anchor in first.anchors + (try SeenNotes(2, copy)).anchors {
            try #require(anchor.count == 8)
            #expect(anchor[4] < 16_384 && anchor[6] < 1_048_576)
            #expect((anchor[0], anchor[1]) < (anchor[4], anchor[5]))
            #expect((anchor[2], anchor[3]) < (anchor[6], anchor[7]))
        }
        #expect(first.anchors[2][6] == 1_048_575)
        // column B is the last but one that is seen: the box of A1 begins there and would not fit to its right
        let second = try SeenNotes(2, copy)
        #expect(second.anchors[0][2...3] == [0, 0])
        #expect(second.anchors[0][6] == 0)
    }

    @Test func sizes() {
        #expect(MarkVML.size(of: "x") == (160, 40))
        let long = MarkVML.size(of: String(repeating: "слово ", count: 100))
        #expect(long.width == 340)
        #expect(long.height > 120)
        #expect(MarkVML.size(of: String(repeating: "слово ", count: 9_000)) == (480, 600))
        #expect(MarkVML.size(of: String(repeating: "\n", count: 12)).height == 13 * 15 + 12)
    }

    @Test func manyNotesInLinearTime() async throws {
        let count = MarkedBook.noteLimit + 50
        let places = (0..<count).map { (row: $0 / 10 + 1, column: $0 % 10 + 1) }
        let merges = (0..<3_000).map { "<mergeCell ref=\"L\($0 + 1):M\($0 + 1)\"/>" }.joined()
        let parts = Book.book([
            Book.Sheet(name: "S", content: Book.sheet(Book.data, after: "<mergeCells>\(merges)</mergeCells>"))
        ])
        let clock = ContinuousClock()
        let started = clock.now
        let (report, copy) = try await write(
            parts, places.map { note($0.row, $0.column) }, diffs: [Book.diff(cells: places.map { ($0.row, $0.column) })]
        )
        // a debug build needs about 5 s; what grows with the square would need minutes
        #expect(clock.now - started < .seconds(120))
        #expect(report.notes == MarkedBook.noteLimit)
        #expect(report.notesSkipped == 50)
        let seen = try SeenNotes(1, copy)
        #expect(Set(seen.ids).count == MarkedBook.noteLimit)
        #expect(seen.maps == ["1,2,3,4,5,6,7,8,9,10"])
        #expect(seen.shapes == seen.cells)
    }

    // MARK: books of others

    @Test(arguments: [
        ("F-07/pos_comments.xlsx", false), ("heal/macros-0.xlsm", true), ("A-01/pos_lo_rich.xlsx", true),
        ("A-01/pos_openpyxl_rich.xlsx", true), ("A-03/pos_background_headerfooter.xlsx", true),
        ("F-07/pos_vml_controls.xlsx", true),
        ("F-07/neg_vml_unparseable.xlsx", false),
    ])
    func fixtures(_ name: String, _ isTaken: Bool) async throws {
        let source = Fixtures.url(name)
        let new = await Book.open(source)
        let entries = try #require(new.context?.sheets.entries)
        let sheets = entries.enumerated().compactMap { index, entry -> (Int, String)? in
            guard entry.kind == .worksheet, case .value(let name) = entry.name else { return nil }
            return (index, name.value)
        }
        let notes = sheets.flatMap { [note(1, 1, in: $0.1), note(20, 3, in: $0.1)] }
        let report = try await MarkedBook.write(
            BookDiff(sheets: sheets.map { Book.diff($0.1, index: $0.0, cells: [(1, 1), (20, 3)]) }), sheet: list(notes),
            new: new, source: source, to: .sibling(space.url("out.xlsx"), overwrite: false))
        #expect(report.notes + report.notesSkipped == notes.count)
        let copy = await Book.open(space.url("out.xlsx"))
        let first = try #require(copy.context?.sheets.entries.dropFirst().first?.part)
        if isTaken {
            #expect(report.notes >= sheets.count)
            #expect(try SeenNotes(first, copy).shapes.last == "C20")
        } else {
            #expect(report.notes == 0)
        }
    }

    // MARK: the check

    /// One part of a finished copy changed: it must never appear.
    @Test(arguments: [
        ("/xl/comments1.xml", "своё A1", "чужое A1"), ("/xl/comments1.xml", "Стало: 2", "Стало: 3"),
        ("/xl/comments1.xml", "ref=\"B3\"", "ref=\"B4\""), ("/xl/comments1.xml", "Sheet &amp; Slim", "Иван"),
        ("/xl/drawings/v.vml", "<x:Row>2</x:Row>", "<x:Row>3</x:Row>"),
        ("/xl/drawings/v.vml", "_x0000_s2049", "_x0000_s1025"), ("/xl/drawings/v.vml", "data=\"1,2\"", "data=\"1\""),
        ("/xl/comments2.xml", "Стало: 2", "Стало: 3"), ("/xl/drawings/vmlDrawing1.vml", "visibility:hidden", "x:y"),
        ("/xl/worksheets/_rels/sheet2.xml.rels", "comments2.xml", "comments1.xml"),
        ("/xl/worksheets/sheet2.xml", "<legacyDrawing", "<drawing"),
    ])
    func aSpoiledCopy(_ part: String, _ old: String, _ new: String) async throws {
        let parts = twoSheets
        let notes = [note(3, 2), note(3, 2, in: "T")]
        let (_, copy) = try await write(parts, notes)
        try await refuse(try await spoiled(copy, part, old, new), parts, notes)
    }

    private var twoSheets: [PackagePart] {
        book(
            [Book.sheet(Book.data, after: "<legacyDrawing r:id=\"d\"/>"), Book.sheet(Book.data)],
            [
                (
                    "xl/worksheets/_rels/sheet1.xml.rels",
                    Parts.relationships([
                        ("c", "comments", "../comments1.xml"), ("d", "vmlDrawing", "../drawings/v.vml"),
                    ])
                ), ("xl/comments1.xml", Parts.comments(["A1"])),
                ("xl/drawings/v.vml", Parts.drawing(Parts.noteType + Parts.shape(0, 0, id: 1_025))),
            ])
    }

    private func refuse(_ bytes: [UInt8], _ parts: [PackagePart], _ notes: [MarkedSheet.Note]) async throws {
        try FileManager.default.removeItem(at: space.url("out.xlsx"))
        var hooks = Executor.Hooks()
        hooks.written = { try? Data(bytes).write(to: $0) }
        await #expect {
            _ = try await write(parts, notes, hooks: hooks)
        } throws: { error in
            guard case .validationFailed = error as? ExecutionError else { return false }
            return true
        }
        #expect(space.names == ["new.xlsx"])
    }

    private func spoiled(_ copy: PreflightResult, _ part: String, _ old: String, _ new: String) async throws -> [UInt8]
    {
        let text = try Book.text(part, copy)
        try #require(text.contains(old))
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
        return sink.bytes
    }

    /// The part of the check that reads for itself finds the same without a comparison of bytes: a plan that is wrong
    /// gives wrong bytes, and they agree with it.
    @Test(arguments: [
        ("/xl/comments1.xml", "своё A1", "чужое A1"),
        ("/xl/comments1.xml", "<comment ref=\"A1\"", "<comment ref=\"A2\""),
        ("/xl/comments1.xml", "Стало: 2", "Стало: 3"), ("/xl/comments1.xml", "ref=\"B3\"", "ref=\"B4\""),
        ("/xl/comments1.xml", "ref=\"B3\"", "ref=\"A1\""), ("/xl/comments1.xml", "authorId=\"2\"", "authorId=\"0\""),
        ("/xl/comments1.xml", "Sheet &amp; Slim", "Иван"), ("/xl/comments1.xml", "<author>Иван", "<author>Пётр"),
        ("/xl/drawings/v.vml", "<x:Row>2</x:Row>", "<x:Row>3</x:Row>"),
        ("/xl/drawings/v.vml", "<x:Row>0</x:Row>", "<x:Row>1</x:Row>"),
        ("/xl/drawings/v.vml", "_x0000_s2049", "_x0000_s1025"), ("/xl/drawings/v.vml", "_x0000_s2049", "_x0000_s3073"),
        ("/xl/drawings/v.vml", "data=\"1,2\"", "data=\"2\""),
        ("/xl/drawings/v.vml", "visibility:hidden\" fill", "visibility:visible\" fill"),
        ("/xl/drawings/v.vml", "<x:Anchor>2, ", "<x:Anchor>99999, "),
        ("/xl/drawings/vmlDrawing1.vml", "<v:shapetype id=\"_x0000_t202\"", "<v:shapetype id=\"_x0000_t203\""),
        ("/xl/worksheets/_rels/sheet2.xml.rels", "comments2.xml", "comments1.xml"),
        ("/xl/worksheets/_rels/sheet2.xml.rels", "vmlDrawing1.vml", "v.vml"),
    ])
    func theCheckReadsForItself(_ part: String, _ old: String, _ new: String) async throws {
        let parts = twoSheets
        let notes = [note(3, 2), note(3, 2, in: "T")]
        let (_, copy) = try await write(parts, notes)
        #expect(try await failures(copy, notes).isEmpty)
        let url = try space.save(try await spoiled(copy, part, old, new), as: "spoiled.xlsx")
        #expect(!(try await failures(await Book.open(url), notes).isEmpty))
    }

    private func long(_ row: Int, upTo last: Int, in sheet: String = "S") -> MarkedSheet.Note {
        var long = note(row, 1, "Все\nСтрока тоже", in: sheet)
        long.stretch = MarkedSheet.Stretch(last: CompareAddress(row: last, column: 1), text: "Все")
        return long
    }

    /// A note of several cells goes to the first one without a note of its own, and leaves the places of others.
    @Test func aNoteOfSeveralCells() async throws {
        let (report, copy) = try await write(twoSheets, [long(1, upTo: 5), note(2, 1, "другое")])
        #expect(report.notes == 2 && report.notesSkipped == 0)
        let seen = try SeenNotes(1, copy)
        #expect(seen.notes.map(\.cell) == ["A1", "A2", "A3"])
        #expect(seen.notes.dropFirst().map(\.text) == ["другое", "Все"])
        // the first cell is free: the whole text stands there
        let (_, free) = try await write(twoSheets, [long(2, upTo: 5)])
        #expect(try SeenNotes(1, free).notes.last?.text == "Все\nСтрока тоже")
        // no free cell at all
        #expect(try await write(twoSheets, [long(1, upTo: 2), note(2, 1, "другое")]).report.notesSkipped == 1)
    }

    /// The check knows where such a note may stand, and that the first cell was not free.
    @Test func aNoteOfSeveralCellsInTheWrongPlace() async throws {
        let (_, copy) = try await write(twoSheets, [long(1, upTo: 5), note(3, 2, in: "T")])
        #expect(try await failures(copy, [long(1, upTo: 5), note(3, 2, in: "T")]).isEmpty)
        var other = long(1, upTo: 5)
        other.stretch?.text = "Иное"
        #expect(!(try await failures(copy, [other, note(3, 2, in: "T")]).isEmpty))
        // A2, asked for by nobody, and A3, though A2 is free
        for range in ["ref=\"A6\"", "ref=\"B2\""] {
            let url = try space.save(
                try await spoiled(copy, "/xl/comments1.xml", "ref=\"A2\"", range), as: "spoiled.xlsx")
            #expect(!(try await failures(await Book.open(url), [long(1, upTo: 5), note(3, 2, in: "T")]).isEmpty))
        }
    }

    @Test func aNoteNobodyAskedFor() async throws {
        let (_, copy) = try await write(twoSheets, [note(3, 2), note(3, 2, in: "T")])
        #expect(!(try await failures(copy, [note(3, 2, "another"), note(3, 2, in: "T")]).isEmpty))
    }

    /// A note of the book that has no shape, in the source and in the copy alike: nothing was changed, and no new note
    /// may stand beside it.
    @Test func aNoteOfTheBookWithoutAShape() async throws {
        let notes = [note(3, 2), note(3, 2, in: "T")]
        let (_, copy) = try await write(twoSheets, notes)
        let source = await Book.open(space.url("new.xlsx"))
        let old = "<comment ref=\"A1\""
        let new = "<comment ref=\"A2\""
        let before = try space.save(try await spoiled(source, "/xl/comments1.xml", old, new), as: "before.xlsx")
        let after = try space.save(try await spoiled(copy, "/xl/comments1.xml", old, new), as: "after.xlsx")
        let found = try await failures(await Book.open(after), notes, before: await Book.open(before))
        #expect(found.map(\.1.rawValue) == ["/xl/drawings/v.vml"])
    }

    /// `MarkNoteProof` alone, with the plan of `notes`.
    private func failures(
        _ copy: PreflightResult, _ notes: [MarkedSheet.Note], before: PreflightResult? = nil
    ) async throws -> [(L1Reason, PartName)] {
        let source = await Book.open(space.url("new.xlsx"))
        let package = try #require(source.package as? ZipPackage)
        let context = try #require(source.context)
        let plan = try MarkPlan(
            BookDiff(sheets: [Book.diff()]), sheet: list(notes), context: context, package: package,
            limits: context.limits)
        let after = try #require(copy.package as? ZipPackage)
        var sheets: [PartName: MarkSheetFacts] = [:]
        for part in plan.notes.keys {
            let facts = MarkSheetFacts(formats: 0..<1, isWhole: true)
            _ = try XMLReader(vocabulary: MarkSheetFacts.vocabulary, limits: context.limits)
                .parse(try after.stream(part), handler: facts)
            sheets[part] = facts
        }
        #expect(plan.noteCount == notes.count)
        return try MarkNoteProof(
            plan: plan, sheets: sheets, before: before?.package as? ZipPackage ?? package, after: after,
            graph: try #require(copy.context?.graph),
            names: copy.context?.sheets, limits: context.limits
        ).failures()
    }
}
