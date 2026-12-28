import Foundation
import Synchronization
import Testing
import XLPackage

@testable import XLCore

/// The pairs Excel for Mac wrote in the experiment of 27.12.2026, and one damage of every kind in a healthy pair.
@Suite struct HealCheckTests {
    private static let sheet = HealPair.sheet
    private static let styles = "xl/styles.xml"
    private static let workbook = "xl/workbook.xml"

    // MARK: pairs of Excel

    @Test func theSameBookTwice() async throws {
        let pair = try await HealPair("small-0", "small-undo-names")
        let report = try await pair.report()
        #expect(report.outcome == .same, "\(report)")
        #expect(report.removed == .init())
    }

    @Test func aBookAndItself() async throws {
        let pair = try await HealPair("small-healed", "small-healed")
        #expect(try await pair.report().outcome == .same)
    }

    /// A core that says nothing is ended by the page: every piece it reads is a sign of life, once a second at most.
    @Test func itShowsThatItLives() async throws {
        let pair = try await HealPair.healthy()
        let (before, after) = try pair.files()
        defer { for url in [before, after] { try? FileManager.default.removeItem(at: url) } }
        func steps(every interval: Duration) async throws -> [HealProgress] {
            let said = Said()
            let ticker = HealTicker({ said.add($0) }, every: interval)
            let report = try await HealCheck.compare(
                before: preflight(before, limits: ReadLimits(), log: QuietLog()),
                after: preflight(after, limits: ReadLimits(), log: QuietLog()), ticked: pair.ticked,
                ownAddIns: HealPair.probes, ticker: ticker)
            #expect(report.outcome == .same)
            return said.steps
        }
        let all = try await steps(every: .zero)
        let sheets = all.last?.sheets ?? 0
        #expect(sheets > 1)
        #expect(all.map(\.doneSheets) == all.map(\.doneSheets).sorted())
        for sheet in 0...sheets { #expect(all.count { $0.doneSheets == sheet } > 1) }
        #expect(try await steps(every: .seconds(3_600)).isEmpty)
    }

    @Test func theProbeWasNotClean() async throws {
        var pair = try await HealPair("small-0", "small-healed")
        pair.ticked = pair.allTicked
        let report = try await pair.report()
        #expect(report.outcome == .different)
        // white cells, and a rule the probe itself made longer
        #expect(report.lines == ["emptyLook 201:500", "conditionalFormatting A2:A200", "conditionalFormatting A2:A31"])
        #expect(report.differences.allSatisfy { $0.sheet == "Данные" })
        #expect(report.unreadable.isEmpty)
        #expect(report.removed.names == 60 && report.removed.styles == 50 && report.removed.rows == 300)
        #expect(report.builtInStyles == 3)
        #expect(report.kept == .init() && report.unknown == .init())
    }

    @Test func nothingTickedNothingExcused() async throws {
        let pair = try await HealPair("small-0", "small-healed")
        let report = try await pair.report()
        #expect(report.differenceCount == 60 + 50 + 1 + 2)
        // a rare kind is not hidden behind the many
        let kinds = Set(report.differences.map(\.kind))
        #expect(kinds == [.nameRemoved, .styleRemoved, .emptyLook, .conditionalFormatting])
        #expect(report.differences.count == HealReport.listLimit)
    }

    @Test func healthy() async throws {
        let report = try await HealPair.healthy().report()
        #expect(report.outcome == .same, "\(report.lines) \(report.unreadable)")
        #expect(report.removed.names == 60 && report.removed.styles == 50 && report.removed.rows == 300)
    }

    // MARK: one damage each

    struct Damage: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let found: [String]
        let make: @Sendable (inout HealPair) -> Void

        init(_ name: String, _ found: String..., make: @escaping @Sendable (inout HealPair) -> Void) {
            testDescription = name
            self.found = found
            self.make = make
        }

        /// One replacement in the healed book.
        init(_ name: String, _ found: String..., in part: String, _ text: String, _ other: String) {
            testDescription = name
            self.found = found
            make = { $0.new(part, text, other) }
        }
    }

    static let damages: [Damage] = [
        // cells
        Damage("value", "value B5", in: sheet, #"<c r="B5" s="2"><v>38"#, #"<c r="B5" s="2"><v>39"#),
        Damage("text", "value A1", in: "xl/sharedStrings.xml", "<t>", "<t>x"),
        Damage("another text", "value A1", in: sheet, #"<c r="A1" s="1" t="s"><v>0"#, #"<c r="A1" s="1" t="s"><v>1"#),
        Damage("number as text", "value B5", in: sheet, #"<c r="B5" s="2">"#, #"<c r="B5" s="2" t="str">"#),
        Damage("cell lost", "value B5", in: sheet, #"<c r="B5" s="2"><v>38</v></c>"#, ""),
        Damage(
            "content lost", "value B5", "emptyCells 5:5", in: sheet, #"<c r="B5" s="2"><v>38</v></c>"#,
            #"<c r="B5" s="2"/>"#),
        Damage("cell moved", "value B5", "value M5") {
            $0.new(sheet, #"<c r="B5" s="2"><v>38</v></c>"#, "")
            $0.new(sheet, #"</row><row r="6""#, #"<c r="M5" s="2"><v>38</v></c></row><row r="6""#)
        },
        Damage(
            "formula", "formula I2", in: sheet, "<f>[1]Лист1!$A$1+A2</f>", "<f>[1]Лист1!$A$1+A3</f>"),
        Damage("formula turned into its value", "formula I2", in: sheet, "<f>[1]Лист1!$A$1+A2</f>", ""),
        Damage(
            "array formula", "formula I2", in: sheet, "<f>[1]Лист1!$A$1+A2</f>",
            #"<f t="array" ref="I2">[1]Лист1!$A$1+A2</f>"#),
        Damage("shared formula", "formula H2:H33", in: sheet, "SUM(A2:G2)*Ставка", "SUM(A2:F2)*Ставка"),
        Damage("result", "result H2", in: sheet, "<v>322</v>", "<v>323</v>"),
        Damage("format of a cell", "format B5", in: sheet, #"<c r="B5" s="2">"#, #"<c r="B5" s="1">"#),
        Damage(
            "number format", "format A2:I200", in: styles, #"numFmtId="4" fontId="0" fillId="0""#,
            #"numFmtId="2" fontId="0" fillId="0""#),
        Damage("colour", "format A1:J1", "styleChanged Мой заголовок", in: styles, "FFFFFF99", "FFFFFF98"),
        Damage("font", "format A1:J1", "styleChanged Мой заголовок", in: styles, "<b/>", ""),
        // empty cells and lines
        Damage("empty cells of rows nobody ticked", "emptyCells 500:500") {
            $0.ticked.rows = [.init(sheet: "Данные", first: 201, last: 499)]
        },
        Damage("border of empty cells", "emptyLook 201:500") {
            $0.old(styles, "</borders>", #"<border><bottom style="thin"/></border></borders>"#)
            $0.old(
                styles, #"borderId="0" xfId="0" applyNumberFormat="1"/></cellXfs>"#,
                #"borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1"/></cellXfs>"#)
        },
        Damage("font of empty cells holds the row up", "emptyLook 201:500") {
            $0.old(styles, "</fonts>", #"<font><sz val="20"/><name val="Calibri"/></font></fonts>"#)
            $0.old(
                styles, #"fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/></cellXfs>"#,
                #"fontId="3" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/></cellXfs>"#)
        },
        Damage("column width", "column C:D") {
            $0.both(sheet, "<sheetData>", #"<cols><col min="1" max="5" width="12" customWidth="1"/></cols><sheetData>"#)
            $0.new(
                sheet, #"<col min="1" max="5" width="12" customWidth="1"/>"#,
                #"<col min="1" max="2" width="12" customWidth="1"/><col min="3" max="4" width="20" customWidth="1"/><col min="5" max="5" width="12" customWidth="1"/>"#
            )
        },
        Damage("hidden column", "column C:C") {
            $0.new(sheet, "<sheetData>", #"<cols><col min="3" max="3" width="9" hidden="1"/></cols><sheetData>"#)
        },
        Damage(
            "height", "rowHeight 3:3", in: sheet, #"<row r="3" spans="1:10" ht="15""#,
            #"<row r="3" spans="1:10" ht="30" customHeight="1""#),
        Damage("hidden row", "rowOther 3:3", in: sheet, #"<row r="3" spans"#, #"<row r="3" hidden="1" spans"#),
        Damage(
            "format of a row", "rowFormat 3:3", in: sheet, #"<row r="3" spans"#,
            #"<row r="3" s="1" customFormat="1" spans"#),
        // the sheet
        Damage(
            "rule range", "conditionalFormatting A2:A30", "conditionalFormatting A2:A31", in: sheet, #"sqref="A2:A31""#,
            #"sqref="A2:A30""#),
        Damage("rule", "conditionalFormatting A2:A31", in: sheet, "<formula>50</formula>", "<formula>51</formula>"),
        Damage("rule format", "styleSheet dxfs", in: styles, "FFFFC7CE", "FFFFC7CF"),
        Damage(
            "margins", "sheetOther pageMargins", in: sheet, #"<pageMargins left="0.7""#, #"<pageMargins left="0.8""#),
        Damage(
            "protection", "sheetOther sheetProtection", in: sheet, "</sheetData>",
            #"</sheetData><sheetProtection sheet="1"/>"#),
        Damage(
            "merge", "sheetOther mergeCells", in: sheet, "</sheetData>",
            #"</sheetData><mergeCells count="1"><mergeCell ref="A40:B40"/></mergeCells>"#),
        // names
        Damage(
            "name lost", "nameRemoved Местное", in: workbook,
            #"<definedName name="Местное" localSheetId="0">Данные!$B$2</definedName>"#, ""),
        Damage("name changed", "nameChanged Местное", in: workbook, "Данные!$B$2", "Данные!$B$3"),
        Damage(
            "name of another sheet", "nameRemoved Местное", "nameAdded Местное", in: workbook,
            #"name="Местное" localSheetId="0""#, #"name="Местное" localSheetId="1""#),
        Damage(
            "print area lost", "nameRemoved _xlnm.Print_Area", in: workbook,
            #"<definedName name="_xlnm.Print_Area" localSheetId="0">Данные!$A$1:$J$200</definedName>"#, ""),
        // the workbook
        Damage("sheet hidden", "sheetList", in: workbook, #"sheetId="2""#, #"sheetId="2" state="hidden""#),
        Damage("sheet renamed", "sheetList", in: workbook, #"<sheet name="Настройки""#, #"<sheet name="Настройка""#),
        Damage("calculation", "workbookOther calcPr", in: workbook, "<calcPr ", #"<calcPr calcMode="manual" "#),
        Damage(
            "reference to another workbook", "externalLink heal-source.xlsx", "formula I2:I200", "partChanged",
            "relationship", in: workbook,
            #"<externalReferences><externalReference r:id="rId3"/></externalReferences>"#, ""),
        // styles
        Damage(
            "used style lost", "styleInUse Мой заголовок", "styleRemoved Мой заголовок", "format A1:J1", in: styles,
            #"<cellStyle name="Мой заголовок" xfId="1" xr:uid="{00000000-0005-0000-0000-000001000000}"/>"#, ""),
        Damage(
            "style renamed", "styleInUse Мой заголовок", "styleRemoved Мой заголовок", "styleAdded Мой подзаголовок",
            "format A1:J1", in: styles, "Мой заголовок", "Мой подзаголовок"),
        Damage("table styles", "styleSheet tableStyles", in: styles, "TableStyleMedium2", "TableStyleMedium3"),
        // the package
        Damage("theme", "partChanged", in: "xl/theme/theme1.xml", "<a:", "<a:x/><a:"),
        Damage("part lost", "partRemoved") { $0.after["xl/theme/theme1.xml"] = nil },
        Damage("part added", "partAdded") { $0.after["xl/media/image1.bin"] = "?" },
        Damage(
            "link target", "externalLink heal-source.xlsx", "externalLink other.xlsx", "formula I2:I200",
            in: "xl/externalLinks/_rels/externalLink1.xml.rels", "heal-source.xlsx",
            "other.xlsx"),
        Damage("links lost", "externalLink heal-source.xlsx", "externalLink", "formula I2:I200") {
            $0.after["xl/externalLinks/_rels/externalLink1.xml.rels"] = nil
        },
        Damage(
            "saved values of another workbook", "externalLink heal-source.xlsx",
            in: "xl/externalLinks/externalLink1.xml", "<v>", "<v>1"),
        Damage("content type", "contentType", in: "[Content_Types].xml", "theme+xml", "themes+xml"),
    ]

    @Test(arguments: damages) func isFound(_ damage: Damage) async throws {
        var pair = try await HealPair.healthy()
        damage.make(&pair)
        let report = try await pair.report()
        #expect(report.outcome == .different, "\(report.unreadable)")
        #expect(report.lines.sorted() == damage.found.sorted())
    }
}

private final class Said: Sendable {
    private let list = Mutex<[HealProgress]>([])
    var steps: [HealProgress] { list.withLock { $0 } }
    func add(_ step: HealProgress) { list.withLock { $0.append(step) } }
}
