import Foundation
import Synchronization
import Testing
import XLPackage

@testable import XLCore

private struct SilentLog: CoreLog {
    func debug(_ message: @autoclosure () -> String) {}
    func warning(_ message: @autoclosure () -> String) {}
}

private final class Phases: BookCompareProgress {
    let told = Mutex<[String]>([])

    func report(_ phase: BookComparePhase, fraction: Double) {
        told.withLock { if $0.last != phase.rawValue { $0.append(phase.rawValue) } }
    }
}

/// What Excel and `xlopt optimize` change in a file without changing the book, and the real changes next to it.
@Suite("Comparison: no noise")
struct CompareNoiseTests {
    private func compare(
        _ old: GridBook, _ new: GridBook, progress: some BookCompareProgress = NoBookCompareProgress()
    ) async throws -> BookDiff {
        var options = BookCompareOptions()
        options.comparesFormats = true
        return try await withFile(old.bytes(), extension: "xlsx") { old in
            try await withFile(new.bytes(), extension: "xlsx") { [options] new in
                try await BookCompare.run(
                    old: await preflight(old, limits: ReadLimits(), log: SilentLog()),
                    new: await preflight(new, limits: ReadLimits(), log: SilentLog()),
                    options: options, progress: progress)
            }
        }
    }

    private func words(_ old: GridBook, _ new: GridBook) async throws -> [String] {
        let diff = try await compare(old, new)
        return diff.sheets.flatMap(TestBook.words) + diff.names.map { "name \($0.place)" }
            + diff.objects.map { "\($0.object) \($0.kind)" }
    }

    private static let red = "<fill><patternFill patternType=\"solid\"><fgColor rgb=\"FFFF0000\"/></patternFill></fill>"
    /// 1: bold and centred, a number format; 2: red; 3: a frame.
    private static let styles =
        "<fonts><font><sz val=\"11\"/><name val=\"Calibri\"/></font><font><b/><sz val=\"20\"/></font></fonts>"
        + "<fills><fill><patternFill patternType=\"none\"/></fill>\(red)</fills>"
        + "<borders><border/><border><left style=\"thin\"/></border></borders>"
        + "<cellXfs><xf/><xf fontId=\"1\" numFmtId=\"14\"><alignment horizontal=\"center\"/></xf><xf fillId=\"1\"/>"
        + "<xf borderId=\"1\"/></cellXfs>"

    private func book(_ sheet: String, styles: String = styles) -> GridBook {
        var book = GridBook(sheets: [sheet])
        book.addStyles(styles)
        return book
    }

    private static let value = "<c r=\"A1\"><v>1</v></c>"

    @Test func anEmptyCellCountsOnlyByWhatIsSeen() async throws {
        let empty = book("<sheetData><row r=\"1\">\(Self.value)</row></sheetData>")
        func with(_ style: Int) -> GridBook {
            book("<sheetData><row r=\"1\">\(Self.value)<c r=\"C1\" s=\"\(style)\"/></row></sheetData>")
        }
        check(try await words(with(1), empty), [])
        check(try await words(with(2), empty), ["format C1>C1"])
        check(try await words(empty, with(3)), ["format C1>C1"])
        check(try await words(with(1), with(2)), ["format C1>C1"])
    }

    @Test func withoutACellTheRowIsSeenAndThenTheColumn() async throws {
        let columns = "<cols><col min=\"2\" max=\"4\" style=\"2\"/></cols>"
        func sheet(_ columns: String, _ row: String, _ cells: String) -> GridBook {
            book("\(columns)<sheetData><row r=\"1\"\(row)>\(Self.value)\(cells)</row></sheetData>")
        }
        let red = "<c r=\"C1\" s=\"2\"/>"
        let bare = sheet(columns, "", "")
        check(try await words(sheet(columns, "", red), bare), [])
        check(try await words(sheet("", " s=\"2\" customFormat=\"1\"", ""), sheet("", "", "")), ["format B1>B1"])
        // the cell looks the same, the rest of its row does not
        check(try await words(sheet("", "", red), sheet("", " s=\"2\" customFormat=\"1\"", "")), ["format B1>B1"])
        // a style without `customFormat` is not that of the row
        check(try await words(sheet("", "", red), sheet("", " s=\"2\"", "")), ["format C1>C1"])
        // a plain row hides the red column, a plain cell does the same
        let plainRow = sheet(columns, " s=\"0\" customFormat=\"1\"", "")
        check(try await words(sheet(columns, "", red), plainRow), ["format B1>B1"])
        check(try await words(sheet(columns, "", "<c r=\"C1\" s=\"1\"/>"), bare), ["format C1>C1"])
    }

    @Test func aFontWithoutNameAndSizeIsTheFirstOne() async throws {
        func styled(_ font: String) -> GridBook {
            book(
                "<sheetData><row r=\"1\"><c r=\"A1\" s=\"1\"><v>1</v></c></row></sheetData>",
                styles: "<fonts><font><sz val=\"12\"/><color rgb=\"FF000000\"/><name val=\"Arial\"/></font>\(font)"
                    + "</fonts><cellXfs><xf/><xf fontId=\"1\"/></cellXfs>")
        }
        let bare = styled("<font/>")
        check(
            try await words(bare, styled("<font><sz val=\"12\"/><name val=\"Arial\"/><family val=\"2\"/></font>")), [])
        check(
            try await words(
                bare, styled("<font><sz val=\"12\"/><color rgb=\"FF000000\"/><name val=\"Arial\"/></font>")), [])
        check(try await words(bare, styled("<font><sz val=\"10\"/></font>")), ["format A1>A1"])
        check(try await words(bare, styled("<font><color rgb=\"FFFF0000\"/></font>")), ["format A1>A1"])
    }

    @Test func aNumberInAFormulaIsTheSameHoweverItIsWritten() async throws {
        func sheet(_ formula: String) -> GridBook {
            book("<sheetData><row r=\"1\"><c r=\"A1\"><f>\(formula)</f><v>1</v></c></row></sheetData>")
        }
        for (one, other) in [
            ("IF(B1,1.1149502013E10)", "IF(B1,11149502013)"), ("B1*0.30000000000000004", "B1*0.3"),
            ("B1*0.50", "B1*.5"), ("B1*1E-7", "B1*0.0000001"), ("B1*1E+20", "B1*100000000000000000000"),
            ("B1+0.0", "B1+0"), ("B1*0.99999999999999999", "B1*1"),
        ] {
            check(try await words(sheet(one), sheet(other)), [])
        }
        for (one, other) in [("B1*10", "B1*1"), ("B1*0.1", "B1*0.01"), ("B1*12", "B1*1.2"), ("B1*1E5", "B1*1E6")] {
            check(try await words(sheet(one), sheet(other)), ["formula A1>A1"])
        }
    }

    @Test func aNameWrittenTwiceIsOneName() async throws {
        func named(_ bodies: [String]) -> GridBook {
            var book = GridBook(sheets: ["<sheetData/>"])
            let names = bodies.map { "<definedName name=\"Rate\">\($0)</definedName>" }.joined()
            book.workbook = "<definedNames>\(names)</definedNames>"
            return book
        }
        check(try await words(named(["S1!$A$1", "S1!$A$1"]), named(["S1!$A$1", "S1!$A$1"])), [])
        check(try await words(named(["S1!$A$1", "S1!$A$1"]), named(["S1!$A$1"])), [])
        check(try await words(named(["S1!$A$1", "S1!$A$1"]), named(["S1!$A$1", "S1!$A$2"])), ["name Rate"])
    }

    @Test func aPreviewOfAnObjectIsNotAPicture() async throws {
        func sheet(_ tail: String, hasImage: Bool) -> GridBook {
            var book = GridBook(sheets: ["<sheetData/>\(tail)"])
            if hasImage { book.add("image", "xl/media/image1.png", "bytes", from: "xl/worksheets/sheet1.xml") }
            return book
        }
        let plain = sheet("", hasImage: false)
        check(try await words(plain, sheet("", hasImage: true)), [])
        check(try await words(plain, sheet("<picture r:id=\"r0\"/>", hasImage: true)), ["pictures added"])
    }

    @Test func whatExcelWritesOutInAChartIsNoChange() async throws {
        func chart(_ body: String) -> GridBook {
            var book = GridBook(sheets: ["<sheetData/><drawing r:id=\"r0\"/>"])
            book.add("drawing", "xl/drawing1.xml", "<d/>", from: "xl/worksheets/sheet1.xml")
            book.add(
                "chart", "xl/chart1.xml",
                "<c:chartSpace xmlns:c=\"\(GridBook.main)drawingml/2006/chart\" "
                    + "xmlns:a=\"\(GridBook.main)drawingml/2006/main\"><c:barChart><c:barDir val=\"col\"/>\(body)"
                    + "</c:barChart></c:chartSpace>", from: "xl/drawing1.xml")
            return book
        }
        let bare = chart("<a:t></a:t>")
        check(try await words(bare, chart("<c:grouping val=\"clustered\"/>")), [])
        check(try await words(bare, chart("<c:grouping val=\"stacked\"/>")), ["charts changed"])
        check(try await words(bare, chart("<a:t>Sales</a:t>")), ["charts changed"])
    }

    /// Both books are read at once into two pools.
    @Test func equalTextsOfTwoBooksAreFoundAndThePhasesKeepTheirOrder() async throws {
        func sheet(_ words: [String]) -> GridBook {
            let rows = words.enumerated().map { index, word in
                "<row r=\"\(index + 1)\"><c r=\"A\(index + 1)\" t=\"str\"><v>\(word)</v></c></row>"
            }
            return GridBook(sheets: ["<sheetData>\(rows.joined())</sheetData>"])
        }
        let phases = Phases()
        let diff = try await compare(
            sheet(["a", "b", "c", "d"]), sheet(["new", "b", "c", "d"]), progress: phases)
        check(TestBook.words(diff.sheets[0]), ["value A1>A1"])
        #expect(diff.sheets[0].cells.first?.before.value == .text("a"))
        #expect(diff.sheets[0].cells.first?.after.value == .text("new"))
        #expect(phases.told.withLock { $0 } == ["readingOld", "readingNew", "comparing"])
    }
}

@Suite("ComparePool")
struct ComparePoolTests {
    @Test func textsKeepTheirNumbersWhileThePoolGrows() {
        let pool = ComparePool()
        let long = String(repeating: "ж", count: 700_000)
        let texts = ["", long, "é", "e\u{301}"] + (0..<5_000).map { "text \($0)" }
        let numbers = texts.map(pool.number)
        #expect(numbers == (0..<Int32(texts.count)).map { $0 })
        #expect(texts.map(pool.number) == numbers)
        #expect(numbers.map(pool.text) == texts)
        #expect(pool.number("text 7") == pool.number(Array("text 7".utf8)))
    }

    @Test func aPoolTakesInAnother() {
        let first = ComparePool()
        for text in ["a", "b", "c"] { _ = first.number(text) }
        for other in [ComparePool(like: first.contents), ComparePool()] {
            for text in ["x", "c", "", "a"] { _ = other.number(text) }
            #expect(first.take(other).map(first.text) == ["x", "c", "", "a"])
        }
        #expect(first.count == 5)
    }
}
