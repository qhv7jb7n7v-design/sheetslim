import Foundation
import Testing
import XLPackage

@testable import XLCore

/// Everything around the comparison itself: values Excel calculated anew, things still in use, a list that does not
/// fit, and what cannot be read.
@Suite struct HealReasonTests {
    private let sheet = HealPair.sheet
    private let styles = "xl/styles.xml"
    private let workbook = "xl/workbook.xml"
    private let types = "[Content_Types].xml"
    private let ofI2 = "<f>[1]Лист1!$A$1+A2</f><v>19</v>"

    /// Puts formulas behind column J of row 2 (K2, L2 and on), each with another value in the healed book.
    private func pair(_ formulas: String..., first: String? = nil) async throws -> HealPair {
        var pair = try await HealPair.healthy()
        if let first { pair.both(sheet, ofI2, "<f>\(first)</f><v>19</v>") }
        for (part, value) in [(\HealPair.before, "1"), (\.after, "2")] {
            let cells = zip("KLMNOPQ", formulas).map { #"<c r="\#($0)2"><f>\#($1)</f><v>\#(value)</v></c>"# }.joined()
            pair[keyPath: part][sheet] = pair[keyPath: part][sheet]?.replacing(
                #"</row><row r="3""#, with: cells + #"</row><row r="3""#)
        }
        return pair
    }

    // MARK: calculated anew

    @Test(arguments: [
        "TODAY()", "now()+1", "RANDBETWEEN(1,2)", "_xlfn.RANDARRAY(1)", "CUBEVALUE(\"x\")",
    ])
    func aMovingFormulaIsExplained(_ formula: String) async throws {
        let report = try await pair(formula.replacing("\"", with: "&quot;")).report()
        #expect(report.outcome == .recalculated, "\(report.lines) \(report.unreadable)")
        #expect(report.recalculated == [.init(sheet: "Данные", place: "K2")])
        #expect(report.recalculatedCount == 1)
    }

    @Test(arguments: [
        "A2*2", "SUM(A2:G2)", "Порог+1", "\"NOW()\"", "NOWHERE()", "Настройки!K2", "K3", "$L$3:$M$9", "'Настройки'!K:K",
        "3:4", "[1]Лист1!$A$1", "[1]Данные!K2", "[1]Лист1!$A$1:K2", "K1#",
    ])
    func anotherValueNeedsAReason(_ formula: String) async throws {
        let report = try await pair("NOW()", formula.replacing("\"", with: "&quot;")).report()
        #expect(report.outcome == .different)
        #expect(report.lines == ["result L2"])
        #expect(report.recalculated == [.init(sheet: "Данные", place: "K2")])
    }

    @Test(arguments: [
        "K2", "$K$2+1", "SUM(J1:L1,A1:K9)", "K:K", "2:2", "Данные!K2", "'данные'!$K$2", "SUM(Данные:Настройки!K2)",
        "K2#", "INDIRECT(\"K\"&2)", "INDIRECT(\"$K$2\")", "INDIRECT(\"Данные!K1:K9\",TRUE)", "INDIRECT(\"R2C11\",0)",
        "SUM(OFFSET(A1,1,1))",
        "IF(TRUE,_xlfn.SINGLE(K2),1)",
    ])
    func aReferenceCarriesTheReason(_ formula: String) async throws {
        let report = try await pair("NOW()", formula.replacing("&", with: "&amp;")).report()
        #expect(report.outcome == .recalculated, "\(report.lines)")
        #expect(report.recalculatedCount == 2)
    }

    @Test func aReasonGoesDownAChain() async throws {
        // against the order of the sheet, and both ways
        let report = try await pair("L2", "M2", "N2", "O2", "RAND()", "O2").report()
        #expect(report.outcome == .recalculated, "\(report.lines)")
        #expect(report.recalculatedCount == 6)
    }

    @Test func aCircleIsNoReason() async throws {
        let report = try await pair("L2", "K2").report()
        #expect(report.lines == ["result K2:L2"])
    }

    @Test func aNameCarriesTheReason() async throws {
        var pair = try await pair("NOW()", "Сейчас", "Через+1", "Местное", "Порог")
        pair.both(
            workbook, #"<definedName name="Порог">"#,
            #"<definedName name="Сейчас">Данные!$K$2</definedName><definedName name="Через">Сейчас*2</definedName>"#
                + #"<definedName name="Порог">"#)
        let report = try await pair.report()
        #expect(report.lines == ["result N2:O2"])
        #expect(report.recalculatedCount == 3)
    }

    /// Written as `A1` says it.
    @Test func aRelativeNameLeadsFromTheCell() async throws {
        var pair = try await pair("NOW()", "Слева", "Слева", "1+1")
        pair.both(
            workbook, #"<definedName name="Порог">"#,
            #"<definedName name="Слева">Данные!XFD1</definedName><definedName name="Порог">"#)
        #expect(try await pair.report().outcome == .different)
        #expect(try await pair.report().lines == ["result N2"])
        pair.new(sheet, "<f>1+1</f><v>2</v>", "<f>1+1</f><v>1</v>")
        pair.both(workbook, "Данные!XFD1", "Данные!XFD2")
        #expect(try await pair.report().lines == ["result L2:M2"])
    }

    @Test func aSharedFormulaCarriesTheReason() async throws {
        var pair = try await HealPair.healthy()
        // H3 = SUM(A3:G3)*Ставка, J3 = IF(H3>Порог…)
        pair.both(sheet, #"<c r="B3" s="2"><v>24</v></c>"#, #"<c r="B3" s="2"><f>TODAY()</f><v>24</v></c>"#)
        pair.new(sheet, "<f>TODAY()</f><v>24</v>", "<f>TODAY()</f><v>25</v>")
        pair.new(
            sheet, #"<c r="H3" s="2"><f t="shared" si="0"/><v>420</v>"#,
            #"<c r="H3" s="2"><f t="shared" si="0"/><v>422</v>"#)
        var report = try await pair.report()
        #expect(report.outcome == .recalculated, "\(report.lines)")
        #expect(report.recalculated.map(\.place) == ["B3", "H3"])
        // the row below has no reason
        pair.new(
            sheet, #"<c r="H4" s="2"><f t="shared" si="0"/><v>518</v>"#,
            #"<c r="H4" s="2"><f t="shared" si="0"/><v>519</v>"#)
        report = try await pair.report()
        #expect(report.lines == ["result H4"])
    }

    @Test func valuesOfAnArrayBelongToItsFormula() async throws {
        var pair = try await HealPair.healthy()
        let tail = #"</row><row r="3""#
        let cells = #"<c r="K2"><f t="array" ref="K2:L2">RANDARRAY(1,2)</f><v>1</v></c><c r="L2"><v>1</v></c>"#
        pair.old(sheet, tail, cells + tail)
        pair.new(sheet, tail, cells.replacing("<v>1</v>", with: "<v>2</v>") + tail)
        let report = try await pair.report()
        #expect(report.outcome == .recalculated, "\(report.lines)")
        #expect(report.recalculated.map(\.place) == ["K2:L2"])
    }

    @Test func aTableCarriesTheReason() async throws {
        var pair = try await pair("NOW()", "SUM(Т[Сумма])", "SUM(Другая[Сумма])")
        let main = "http://schemas.openxmlformats.org/"
        let link = "\(main)officeDocument/2006/relationships/table"
        for (number, name, area) in [(1, "Т", "K1:K5"), (2, "Другая", "A1:A5")] {
            pair.add(
                "xl/tables/table\(number).xml",
                #"<table xmlns="\#(main)spreadsheetml/2006/main" id="\#(number)" name="\#(name)" displayName="\#(name)" ref="\#(area)"/>"#
            )
        }
        pair.add(
            "xl/worksheets/_rels/sheet1.xml.rels",
            #"<Relationships xmlns="\#(main)package/2006/relationships"><Relationship Id="r1" Type="\#(link)" Target="../tables/table1.xml"/><Relationship Id="r2" Type="\#(link)" Target="../tables/table2.xml"/></Relationships>"#,
            type: "application/vnd.openxmlformats-package.relationships+xml")
        let report = try await pair.report()
        #expect(report.lines == ["result M2"])
        #expect(report.recalculatedCount == 2)
    }

    @Test func aChartFollowsItsCells() async throws {
        func chart(_ value: Int, _ title: String = "a") -> String {
            #"<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart"><c:title>\#(title)</c:title>"#
                + #"<c:f>Данные!$K$2</c:f><c:numCache><c:ptCount val="1"/><c:pt idx="0"><c:v>\#(value)</c:v></c:pt>"#
                + "</c:numCache></c:chartSpace>"
        }
        let part = "xl/charts/chart1.xml"
        var pair = try await pair("NOW()")
        pair.add(part, chart(1))
        pair.after[part] = chart(2)
        var report = try await pair.report()
        #expect(report.outcome == .recalculated, "\(report.lines)")
        #expect(report.recalculatedCharts == 1)
        pair.after[part] = chart(2, "b")
        report = try await pair.report()
        #expect(report.lines == ["partChanged"])
        // without a cell that has changed
        pair = try await HealPair.healthy()
        pair.add(part, chart(1))
        pair.after[part] = chart(2)
        report = try await pair.report()
        #expect(report.lines == ["partChanged"])
    }

    // MARK: nothing to say

    @Test func whereThePersonIsLookingDoesNotCount() async throws {
        var pair = try await HealPair.healthy()
        pair.new(
            sheet, #"<sheetView tabSelected="1" workbookViewId="0">"#,
            #"<sheetView topLeftCell="A9" workbookViewId="0">"#)
        pair.new(
            workbook, #"<workbookView xWindow="0" yWindow="760""#,
            #"<workbookView activeTab="1" xWindow="9" yWindow="9""#)
        pair.after["xl/calcChain.xml"] = nil
        pair.after["xl/_rels/workbook.xml.rels"] = pair.after["xl/_rels/workbook.xml.rels"].map { text in
            text.components(separatedBy: "<Relationship ").filter { !$0.contains("calcChain") }.joined(
                separator: "<Relationship ")
        }
        let report = try await pair.report()
        #expect(report.outcome == .same, "\(report.lines) \(report.unreadable)")
    }

    @Test func numbersOfFormatsAndTextsDoNotCount() async throws {
        var pair = try await HealPair.healthy()
        for (from, to) in [(#"s="1""#, #"s="x""#), (#"s="2""#, #"s="1""#), (#"s="x""#, #"s="2""#)] {
            pair.after[sheet] = pair.after[sheet]?.replacing(from, with: to)
        }
        let first = #"<xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="1"/>"#
        let second = #"<xf numFmtId="4" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>"#
        pair.new(styles, first + second, second + first)
        pair.new(
            "xl/sharedStrings.xml", "<si><t>Поле A</t></si><si><t>Поле B</t></si>",
            "<si><t>Поле B</t></si><si><t>Поле A</t></si>")
        pair.new(sheet, #"<c r="A1" s="2" t="s"><v>0<"#, #"<c r="A1" s="2" t="s"><v>1<"#)
        pair.new(sheet, #"<c r="B1" s="2" t="s"><v>1<"#, #"<c r="B1" s="2" t="s"><v>0<"#)
        let report = try await pair.report()
        #expect(report.outcome == .same, "\(report.lines) \(report.unreadable)")
    }

    /// Excel writes the plain format into cells it cleared where the column has another one.
    @Test func clearedInAColumnWithAFormat() async throws {
        var pair = try await HealPair.healthy()
        let cols = #"<cols><col min="2" max="2" width="9" style="2"/></cols><sheetData>"#
        pair.both(sheet, "<sheetData>", cols)
        pair.new(
            sheet, #"<row r="300" ht="15" x14ac:dyDescent="0.2"/>"#,
            #"<row r="300" ht="15" x14ac:dyDescent="0.2"><c r="B300"/></row>"#)
        var report = try await pair.report()
        #expect(report.outcome == .same, "\(report.lines)")
        #expect(report.removed.rows == 300)
        pair.ticked.rows = [
            .init(sheet: "Данные", first: -5, last: 299), .init(sheet: "Данные", first: 301, last: .max),
        ]
        report = try await pair.report()
        #expect(report.lines == ["emptyCells 300:300"])
    }

    // MARK: still in use

    @Test(arguments: [
        ("битое_1+1", "битое_1"), ("БИТОЕ_1", "битое_1"), ("INDIRECT(\"лишнее_2\")", "лишнее_2"),
    ])
    func aFormulaSaysTheName(_ formula: String, _ name: String) async throws {
        var pair = try await HealPair.healthy()
        pair.both(sheet, ofI2, "<f>\(formula.replacing("\"", with: "&quot;"))</f><v>19</v>")
        let report = try await pair.report()
        #expect(report.outcome == .different)
        #expect(report.lines == ["nameInUse \(name)"])
        #expect(report.differences.first?.sheet == "Данные")
    }

    @Test func anotherNameSaysTheName() async throws {
        var pair = try await HealPair.healthy()
        pair.both(
            workbook, #"<definedName name="Порог">Настройки!$B$1"#, #"<definedName name="Порог">Настройки!$B$1+битое_1"#
        )
        #expect(try await pair.report().lines == ["nameInUse битое_1"])
    }

    @Test func aRuleSaysTheName() async throws {
        var pair = try await HealPair.healthy()
        pair.both(sheet, "<formula>50</formula>", "<formula>лишнее_1</formula>")
        #expect(try await pair.report().lines == ["nameInUse лишнее_1"])
    }

    @Test func aComputedAddressMayBeAnyName() async throws {
        var pair = try await HealPair.healthy()
        pair.both(sheet, ofI2, "<f>INDIRECT(&quot;лиш&quot;&amp;A2)</f><v>19</v>")
        let report = try await pair.report()
        #expect(report.outcome == .unreadable, "\(report.lines)")
    }

    @Test func aColumnHasTheStyle() async throws {
        var pair = try await HealPair.healthy()
        let cols = #"<cols><col min="12" max="12" width="9" style="4"/></cols><sheetData>"#
        pair.both(sheet, "<sheetData>", cols)
        pair.old(styles, "</cellXfs>", #"<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="7"/></cellXfs>"#)
        pair.new(
            styles, "</cellXfs>", #"<xf/><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs>"#)
        let report = try await pair.report()
        #expect(report.lines == ["column L:L", "styleInUse Старый стиль 5"])
    }

    // MARK: the list

    @Test func whatIsStillThereIsNoDifference() async throws {
        var pair = try await HealPair("small-0", "small-undo-names")
        pair.ticked = pair.allTicked
        let report = try await pair.report()
        #expect(report.outcome == .same)
        #expect(report.removed == .init())
        #expect(report.kept.names == 60 && report.kept.styles == 50 && report.kept.rows == 300)
        #expect(report.keptItems.rows == [.init(sheet: "Данные", first: 201, last: 500)])
        #expect(report.keptItems.names.count == 60)
    }

    @Test func aListOfAnotherBook() async throws {
        var pair = try await HealPair.healthy()
        pair.ticked.names.append(.init("нет такого"))
        pair.ticked.names.append(.init("битое_1", sheet: "Данные"))
        pair.ticked.styles.append("нет")
        pair.ticked.rows.append(.init(sheet: "Данные", first: 600, last: 601))
        pair.ticked.rows.append(.init(sheet: "Лист", first: 1, last: 1))
        let report = try await pair.report()
        #expect(report.outcome == .same)
        #expect(report.unknown.names == 2 && report.unknown.styles == 1 && report.unknown.rows == 3)
        #expect(
            report.unknownItems.rows.sorted { $0.first < $1.first } == [
                .init(sheet: "Лист", first: 1, last: 1), .init(sheet: "Данные", first: 600, last: 601),
            ])
    }

    /// The pane compares both lists with its own: a short one would say that the rest is gone.
    @Test func theListsOfWhatIsLeftAreWhole() async throws {
        var pair = try await HealPair.healthy()
        let numbers = 1...150
        let format = #"<xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>"#
        let names = numbers.map { #"<definedName name="Лишнее.имя\#($0)">Данные!$A$1</definedName>"# }.joined()
        let list = numbers.map { #"<cellStyle name="Лишний \#($0)" xfId="0"/>"# }.joined()
        let rows = numbers.map { #"<row r="\#(1_000 + 2 * $0)"><c r="A\#(1_000 + 2 * $0)" s="1"/></row>"# }.joined()
        pair.both(workbook, "</definedNames>", names + "</definedNames>")
        pair.both(styles, "</cellStyleXfs>", format + "</cellStyleXfs>")
        pair.both(styles, "</cellStyles>", list + "</cellStyles>")
        pair.both(sheet, "</sheetData>", rows + "</sheetData>")
        pair.ticked.names = numbers.map { .init("Лишнее.имя\($0)") } + numbers.map { .init("нет\($0)") }
        pair.ticked.styles = numbers.map { "Лишний \($0)" } + numbers.map { "нет \($0)" }
        pair.ticked.rows = [.init(sheet: "Данные", first: 1_001, last: 1_300)]
        let report = try await pair.report()
        for (counts, items, first) in [
            (report.kept, report.keptItems, 1_002), (report.unknown, report.unknownItems, 1_001),
        ] {
            #expect(counts.names == 150 && counts.styles == 150 && counts.rows == 150)
            #expect(items.names.count == 150 && items.styles.count == 150)
            #expect(
                items.rows == (0..<150).map { .init(sheet: "Данные", first: first + 2 * $0, last: first + 2 * $0) })
        }
        #expect(report.differences.count == HealReport.listLimit)
    }

    @Test func theScopeOfANameCounts() async throws {
        var pair = try await HealPair.healthy()
        pair.ticked.names = pair.ticked.names.map { .init($0.name) }
        let report = try await pair.report()
        #expect(report.differences.allSatisfy { $0.kind == .nameRemoved && $0.sheet != nil })
        #expect(report.differenceCount == report.unknown.names && report.differenceCount > 0)
    }

    @Test func aTickDoesNotExcuseBuiltIns() async throws {
        var pair = try await HealPair.healthy()
        pair.new(
            workbook, #"<definedName name="_xlnm.Print_Area" localSheetId="0">Данные!$A$1:$J$200</definedName>"#, "")
        pair.ticked.names.append(.init("_xlnm.Print_Area", sheet: "Данные"))
        #expect(try await pair.report().lines == ["nameRemoved _xlnm.Print_Area"])
    }

    // MARK: what cannot be read

    @Test(arguments: [HealPair.sheet, "xl/styles.xml", "xl/sharedStrings.xml", "xl/worksheets/sheet2.xml"])
    func damagedMarkupIsNeverTheSame(_ part: String) async throws {
        for path in [\HealPair.before, \.after] {
            var pair = try await HealPair.healthy()
            pair[keyPath: path][part]?.removeLast(20)
            let report = try await pair.report()
            #expect(report.outcome == .unreadable, "\(report.lines)")
            #expect(!report.unreadable.isEmpty)
        }
    }

    @Test(arguments: [
        (#"<c r="A1" s="1" t="s"><v>0<"#, #"<c r="A1" s="1" t="s"><v>99<"#),
        (#"<c r="B5" s="2">"#, #"<c r="B5" s="77">"#),
        (#"<c r="B5" s="2">"#, #"<c r="A4" s="2">"#), (#"<f t="shared" si="0"/>"#, #"<f t="shared" si="8"/>"#),
        (#"<row r="7""#, #"<row r="5""#), ("</sheetData>", "</sheetData><sheetData/>"),
    ])
    func aSheetReadTwoWaysIsNeverTheSame(_ text: String, _ other: String) async throws {
        var pair = try await HealPair.healthy()
        pair.both(sheet, text, other)
        let report = try await pair.report()
        #expect(report.outcome == .unreadable, "\(report.lines)")
        #expect(report.unreadable.map(\.part.rawValue).allSatisfy { $0.hasSuffix("sheet1.xml") })
    }

    @Test func aSheetNobodyNamesIsRead() async throws {
        var pair = try await HealPair.healthy()
        pair.add("xl/other.xml", pair.after["xl/worksheets/sheet2.xml"] ?? "")
        #expect(try await pair.report().outcome == .same)
        pair.new("xl/other.xml", "<v>2</v>", "<v>3</v>")
        #expect(try await pair.report().lines == ["value A1"])
    }

    @Test func notABook() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "heal-\(UUID().uuidString).xlsx")
        try Data("not a book".utf8).write(to: url)
        let good = Fixtures.url("heal/small-0.xlsx")
        for (before, after) in [(url, good), (good, url)] {
            #expect(try await HealPair.compare(before, after, .init()).outcome == .unreadable)
        }
    }

    @Test func aCancelledTaskHasNoAnswer() async throws {
        let pair = try await HealPair.healthy()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await pair.report()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
