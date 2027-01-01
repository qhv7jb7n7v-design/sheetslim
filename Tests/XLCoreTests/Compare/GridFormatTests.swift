import Testing

@testable import XLCore

@Suite("BookGridReader: formats")
struct GridFormatTests {
    @Test(arguments: [
        ("General", CompareNumberKind.general), ("GENERAL\" d\"", .general), ("0.00", .general), ("0.0%", .percent),
        ("\"%\"0", .general), ("0\\%", .general), ("yyyy-mm-dd", .date), ("mmm", .date), ("h:mm", .time),
        ("mm:ss.0", .time), ("[h]:mm", .time), ("[mm]", .time), ("d/m/yy h:mm", .dateTime), ("[$-F800]dddd", .date),
        ("h:mm AM/PM", .time), ("[Red]0;[Blue]-0", .general), ("0;yyyy", .general), ("[>100]0", .general),
        ("0.00E+00", .general), ("#,##0\\ \"руб.\"", .general), ("_-* #,##0_d", .general), ("e.m.d", .date),
        ("[$₽-419]#,##0", .general), ("@", .general), ("", .general), ("[", .general), ("\"", .general),
        ("\\", .general),
        ("[Magenta]0", .general), ("[s]", .time), ("0*дy", .date),
    ])
    func kinds(code: String, kind: CompareNumberKind) {
        #expect(GridNumberFormat.kind(of: code) == kind)
    }

    @Test(arguments: [
        ("1900-01-01", 1.0), ("1900-02-28", 59), ("1900-03-01", 61), ("2000-01-01", 36_526), ("2024-02-29", 45_351),
        ("2024-02-29T06:00:00.000Z", 45_351.25), ("12:00", 0.5), ("18:00:00", 0.75),
    ])
    func dates(text: String, number: Double) {
        #expect(GridDate.number(text, uses1904: false)?.value == number)
    }

    @Test(arguments: ["", "2024", "1899-12-30", "2024-13-01", "2024-01-01x", "2024-01-01T", "x", "2024-01-01T10"])
    func noDates(text: String) {
        #expect(GridDate.number(text, uses1904: false) == nil)
    }

    private func styled(_ styles: String, _ cells: String, theme: String? = nil) -> GridBook {
        var book = GridBook()
        book.addStyles(styles)
        if let theme {
            book.add(
                "theme", "xl/theme.xml",
                "<a:theme xmlns:a=\"\(GridBook.main)drawingml/2006/main\"><a:themeElements><a:clrScheme>"
                    + "<a:dk1><a:sysClr val=\"windowText\" lastClr=\"000000\"/></a:dk1>"
                    + "<a:accent1><a:srgbClr val=\"\(theme)\"/></a:accent1></a:clrScheme></a:themeElements></a:theme>")
        }
        book.sheets = ["<sheetData><row r=\"1\">\(cells)</row></sheetData>"]
        return book
    }

    private func looks(_ old: GridBook, _ new: GridBook) async throws -> (old: [Int32], new: [Int32]) {
        let pool = ComparePool()
        let one = try await readGrid(old, pool: pool, looks: true)
        let two = try await readGrid(new, pool: pool, looks: true)
        return (one.grid.sheets[0].cells.map(\.look), two.grid.sheets[0].cells.map(\.look))
    }

    private static let plain = "<font><sz val=\"11\"/><name val=\"Calibri\"/></font>"
    private static let red = "<fill><patternFill patternType=\"solid\"><fgColor rgb=\"FFFF0000\"/></patternFill></fill>"

    @Test func aLookDoesNotDependOnTheNumbersOfStyles() async throws {
        let old = styled(
            "<fonts>\(Self.plain)<font><b/><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
                + "<fills><fill><patternFill patternType=\"none\"/></fill>\(Self.red)</fills>"
                + "<borders><border><left/></border></borders>"
                + "<cellXfs><xf/><xf fontId=\"1\" numFmtId=\"2\"/><xf fillId=\"1\"/></cellXfs>",
            "<c r=\"A1\"><v>1</v></c><c r=\"B1\" s=\"1\"><v>1</v></c><c r=\"C1\" s=\"2\"/><c r=\"D1\" s=\"0\"/>")
        let new = styled(
            "<numFmts><numFmt numFmtId=\"170\" formatCode=\"0.00\"/></numFmts>"
                + "<fonts>\(Self.plain)\(Self.plain)<font><b val=\"1\"/><sz val=\"11.0\"/><name val=\"Calibri\"/></font></fonts>"
                + "<fills><fill/><fill/>\(Self.red.replacing("FFFF", with: "00FF"))</fills>"
                + "<cellXfs><xf fontId=\"1\"><alignment vertical=\"bottom\"/><protection locked=\"1\"/></xf>"
                + "<xf fillId=\"2\"/><xf fontId=\"2\" numFmtId=\"170\"/></cellXfs>",
            "<c r=\"A1\"><v>1</v></c><c r=\"B1\" s=\"2\"><v>1</v></c><c r=\"C1\" s=\"1\"/>")
        let looks = try await looks(old, new)
        #expect(looks.old == looks.new)
        #expect(Set(looks.old).count == 3)
        #expect(!looks.old.contains(-1))
    }

    @Test(arguments: [
        "<xf fontId=\"1\"/>", "<xf fillId=\"1\"/>", "<xf borderId=\"1\"/>", "<xf numFmtId=\"2\"/>",
        "<xf><alignment wrapText=\"1\"/></xf>", "<xf><protection locked=\"0\"/></xf>",
    ])
    func everyPartOfAStyleCounts(format: String) async throws {
        let lists =
            "<fonts>\(Self.plain)<font><i/><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
            + "<fills><fill/>\(Self.red)</fills><borders><border/><border><top style=\"thin\"/></border></borders>"
        let cell = "<c r=\"A1\" s=\"1\"><v>1</v></c>"
        let looks = try await looks(
            styled(lists + "<cellXfs><xf/><xf/></cellXfs>", cell),
            styled(lists + "<cellXfs><xf/>\(format)</cellXfs>", cell))
        #expect(looks.old != looks.new)
    }

    @Test func aColourOfTheThemeIsTheColourItShows() async throws {
        func book(_ color: String, theme: String) -> GridBook {
            styled(
                "<fills><fill><patternFill patternType=\"solid\"><fgColor \(color)/></patternFill></fill></fills>"
                    + "<cellXfs><xf/></cellXfs>", "<c r=\"A1\"><v>1</v></c>", theme: theme)
        }
        let same = try await looks(book("theme=\"4\"", theme: "4472C4"), book("rgb=\"FF4472C4\"", theme: "FFFFFF"))
        #expect(same.old == same.new)
        let other = try await looks(book("theme=\"4\"", theme: "4472C4"), book("theme=\"4\"", theme: "FF0000"))
        #expect(other.old != other.new)
        let tint = try await looks(
            book("theme=\"4\" tint=\"0.39997558519241921\"", theme: "4472C4"),
            book("theme=\"4\" tint=\"0.4\"", theme: "4472C4"))
        #expect(tint.old == tint.new)
    }
}
