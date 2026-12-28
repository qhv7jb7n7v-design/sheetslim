import Foundation
import Testing
import XLPackage

@testable import XLCore

/// Whatever the comparison forgives has to be proven in the pair itself. Each of these is a loss that stands right
/// beside something forgiven.
@Suite struct HealProofTests {
    typealias Damage = HealCheckTests.Damage

    private static let sheet = HealPair.sheet
    private static let styles = "xl/styles.xml"
    private static let workbook = "xl/workbook.xml"
    private static let types = "[Content_Types].xml"
    private static let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let ofI2 = "<f>[1]Лист1!$A$1+A2</f><v>19</v>"
    private static let tail = #"</row><row r="3""#
    private static let margins = "<pageMargins "

    private static func list(_ lines: (id: String, type: String, target: String)...) -> String {
        #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">"#
            + lines.map { #"<Relationship Id="\#($0.id)" Type="\#($0.type)" Target="\#($0.target)"/>"# }.joined()
            + "</Relationships>"
    }

    private static func cell(_ place: String, _ formula: String, _ value: String, _ type: String? = nil) -> String {
        #"<c r="\#(place)"\#(type.map { " t=\"\($0)\"" } ?? "")><f>\#(formula)</f>\#(value)</c>"#
    }

    /// `K2` with another value; `NOW()` in `L2` changed too.
    private static func value(
        _ name: String, _ formula: String, _ new: String, _ type: String? = nil, _ line: String = "result K2"
    ) -> Damage {
        Damage(name, line) { pair in
            pair.old(sheet, tail, cell("K2", formula, "<v>5</v>") + cell("L2", "NOW()", "<v>1</v>") + tail)
            pair.new(sheet, tail, cell("K2", formula, new, type) + cell("L2", "NOW()", "<v>2</v>") + tail)
        }
    }

    private static func chart(_ formula: String, _ points: [Int], count: Int = 2) -> String {
        #"<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart"><c:val><c:numRef><c:f>"#
            + formula + #"</c:f><c:numCache><c:formatCode>0</c:formatCode><c:ptCount val="\#(count)"/>"#
            + points.enumerated().filter { $0.element != 0 }.map {
                #"<c:pt idx="\#($0.offset)"><c:v>\#($0.element)</c:v></c:pt>"#
            }.joined() + "</c:numCache></c:numRef></c:val></c:chartSpace>"
    }

    /// `K2` is `NOW()` and changed, `K3` is `NOW()` too and did not.
    private static func chart(
        _ name: String, _ formula: String, _ old: [Int], _ new: [Int], count: Int = 2
    ) -> Damage {
        Damage(name, "partChanged") { chart(&$0, formula, old, new, count: count) }
    }

    private static func chart(
        _ pair: inout HealPair, _ formula: String, _ old: [Int], _ new: [Int], count: Int = 2
    ) {
        pair.old(sheet, tail, cell("K2", "NOW()", "<v>1</v>") + tail)
        pair.new(sheet, tail, cell("K2", "NOW()", "<v>2</v>") + tail)
        pair.add("xl/charts/chart1.xml", chart(formula, old, count: count))
        pair.after["xl/charts/chart1.xml"] = chart(formula, new, count: count)
    }

    private static let properties =
        #"<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties">"#
        + "<cp:revision>1</cp:revision></cp:coreProperties>"

    static let damages: [Damage] = [
        // another value of the same formula
        value("another workbook", "[1]Лист1!$A$1", "<v>999</v>"),
        value("another workbook gives an error", "[1]Лист1!$A$1", "<v>#REF!</v>", "e"),
        value("another workbook gives nothing", "[1]Лист1!$A$1", "<v></v>", "str"),
        Damage("an address written out", "result K2") { pair in
            pair.old(
                sheet, tail, cell("K2", "INDIRECT(&quot;A2&quot;)", "<v>5</v>") + cell("L2", "NOW()", "<v>1</v>") + tail
            )
            pair.new(
                sheet, tail,
                cell("K2", "INDIRECT(&quot;A2&quot;)", "<v>777</v>") + cell("L2", "NOW()", "<v>2</v>") + tail)
        },
        Damage("OFFSET from another sheet", "result K2") { pair in
            let formula = "SUM(OFFSET(Настройки!A1,0,0,1,3))"
            pair.old(sheet, tail, cell("K2", formula, "<v>5</v>") + cell("L2", "NOW()", "<v>1</v>") + tail)
            pair.new(sheet, tail, cell("K2", formula, "<v>777</v>") + cell("L2", "NOW()", "<v>2</v>") + tail)
        },
        Damage("OFFSET where nothing else changed", "result K2") { pair in
            pair.old(sheet, tail, cell("K2", "SUM(OFFSET(A2,0,0,1,3))", "<v>5</v>") + tail)
            pair.new(sheet, tail, cell("K2", "SUM(OFFSET(A2,0,0,1,3))", "<v>777</v>") + tail)
        },
        value("the time gives an error", "NOW()", "<v>#NAME?</v>", "e"),
        value("the time gives nothing", "NOW()", ""),
        value("an error beside a reason", "SUM(A2:A3)+0*L2", "<v>#NAME?</v>", "e"),
        value("a reason of another cell", "INDEX(A2:G2,1)", "<v>777</v>"),
        // charts
        chart("chart of cells that did not change", "Настройки!$A$1:$A$2", [1, 5], [1, 6]),
        chart("chart of another workbook", "[1]Данные!$K$2:$K$3", [1, 5], [2, 5]),
        chart("chart that leads nowhere", "#REF!", [1, 5], [2, 5]),
        chart("point lost", "Данные!$K$2:$K$3", [1, 5], [2, 0]),
        chart("point of a cell that did not change", "Данные!$K$2:$K$3", [1, 5], [2, 6]),
        chart("point of a union", "(Данные!$K$2,Данные!$A$2)", [1, 5], [2, 6]),
        chart("point of a block", "Данные!$K$2:$L$3", [1, 5, 6, 7], [2, 5, 6, 8], count: 4),
        chart("more points than cells", "Данные!$K$2:$K$3", [1, 5], [2, 5], count: 3),
        Damage("chart with a theme of its own", "partChanged") { pair in
            func text(_ color: String) -> String {
                #"<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">\#(color)</c:chartSpace>"#
            }
            pair.add("xl/charts/chart1.xml", text(#"<a:schemeClr val="tx1"/>"#))
            pair.after["xl/charts/chart1.xml"] = text(#"<a:srgbClr val="000000"/>"#)
            pair.add(
                "xl/theme/themeOverride1.xml",
                #"<a:themeOverride xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"/>"#)
            pair.add(
                "xl/charts/_rels/chart1.xml.rels",
                list(("rId1", relationships + "/themeOverride", "../theme/themeOverride1.xml")),
                type: "application/vnd.openxmlformats-package.relationships+xml")
        },
        Damage("numbers a chart has by itself", "partChanged") { pair in
            chart(&pair, "Данные!$K$2:$K$3", [1, 5], [2, 5])
            for path in [\HealPair.before, \.after] {
                pair[keyPath: path]["xl/charts/chart1.xml"] = pair[keyPath: path]["xl/charts/chart1.xml"]?.replacing(
                    "<c:f>Данные!$K$2:$K$3</c:f>", with: "")
            }
        },
        // parts Excel writes anew
        Damage("the root of a service part on another one", "partChanged") {
            $0.add("customXml/item1.xml", properties)
            $0.after["customXml/item1.xml"] = properties.replacing(">1<", with: "><")
        },
        Damage("such a part lost", "partRemoved") { $0.before["customXml/item1.xml"] = properties },
        Damage("such a root in a drawing lost", "partRemoved") {
            $0.before["xl/drawings/drawing9.xml"] =
                #"<we:x xmlns:we="http://schemas.microsoft.com/office/webextensions/foo"/>"#
        },
        Damage("title lost", "partChanged") {
            $0.old(
                "docProps/core.xml", "<cp:lastModifiedBy>",
                #"<dc:title xmlns:dc="http://purl.org/dc/elements/1.1/">a</dc:title><cp:lastModifiedBy>"#)
        },
        Damage("company lost", "partChanged") {
            $0.old("docProps/app.xml", "<LinksUpToDate>", "<Company>a</Company><LinksUpToDate>")
        },
        Damage("add-in of a drawing lost", "partRemoved", "relationship") { pair in
            let rels = "xl/drawings/_rels/drawing1.xml.rels"
            let type = "http://schemas.microsoft.com/office/2011/relationships/webextension"
            pair.add("xl/drawings/drawing1.xml", #"<a xmlns="urn:x"/>"#)
            pair.add(rels, list(), type: "application/vnd.openxmlformats-package.relationships+xml")
            pair.before[rels] = list(("rId1", type, "../webextensions/webextension7.xml"))
            pair.before["xl/webextensions/webextension7.xml"] =
                pair.before["xl/webextensions/webextension1.xml"]
        },
        // what the pane reads is also in the way of a drawing
        Damage("our add-in on a sheet lost", "partChanged", "partRemoved", "relationship") { pair in
            let rels = "xl/drawings/_rels/drawing1.xml.rels"
            let type = "http://schemas.microsoft.com/office/2011/relationships/webextension"
            pair.add("xl/drawings/drawing1.xml", #"<a xmlns="urn:x"/>"#)
            pair.add(rels, list(), type: "application/vnd.openxmlformats-package.relationships+xml")
            pair.before[rels] = list(("rId1", type, "../webextensions/webextension1.xml"))
            pair.after["xl/webextensions/webextension1.xml"] = nil
            pair.after["xl/webextensions/taskpanes.xml"] = nil
            pair.after["xl/webextensions/_rels/taskpanes.xml.rels"] = nil
            pair.after["_rels/.rels"] = pair.after["_rels/.rels"].map { text in
                text.components(separatedBy: "<Relationship ").filter { !$0.contains("webext") }.joined(
                    separator: "<Relationship ")
            }
        },
        // numbers Excel gives anew
        Damage("font of the letters above", "sheetOther phoneticPr") {
            $0.both(sheet, margins, #"<phoneticPr fontId="0"/>"# + margins)
            $0.new(sheet, #"phoneticPr fontId="0""#, #"phoneticPr fontId="1""#)
        },
        Damage("font of the letters above a text", "value A1") {
            $0.both("xl/sharedStrings.xml", "</t></si>", #"</t><phoneticPr fontId="0"/></si>"#)
            $0.new("xl/sharedStrings.xml", #"fontId="0""#, #"fontId="1""#)
        },
        Damage("code of a built-in number lost", "styleSheet numFmts") {
            $0.both(styles, #"numFmtId="4" fontId="0""#, #"numFmtId="44" fontId="0""#)
            $0.old(
                styles, "<fonts ",
                #"<numFmts count="1"><numFmt numFmtId="44" formatCode="0.0&quot; USD&quot;"/></numFmts><fonts "#)
        },
        Damage("code of a number that has one everywhere", "styleSheet numFmts") {
            $0.new(styles, #"numFmtId="41" formatCode=""#, #"numFmtId="4" formatCode=""#)
        },
        // how the sheet is shown
        Damage("rows above a frozen pane out of reach", "sheetOther sheetViews") {
            let views =
                #"<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>"#
            for path in [\HealPair.before, \.after] {
                $0[keyPath: path][sheet] = $0[keyPath: path][sheet].map { text in
                    text.replacing(/<sheetViews>.*<\/sheetViews>/, with: views)
                }
            }
            $0.new(sheet, #"workbookViewId="0""#, #"topLeftCell="A9" workbookViewId="0""#)
        },
        Damage(
            "height fixed", "rowHeight 3:3", in: sheet, #"<row r="3" spans="1:10" ht="15""#,
            #"<row r="3" spans="1:10" customHeight="1""#),
        Damage("name in a binding of an add-in", "nameInUse битое_1") {
            $0.both(
                "xl/webextensions/webextension1.xml", "<we:bindings/>",
                #"<we:bindings><we:binding id="b" type="matrix" appref="битое_1"/></we:bindings>"#)
        },
        Damage("style in the data of an add-in", "styleInUse Старый стиль 7") {
            $0.add("customXml/item1.xml", #"<a xmlns="urn:x">Старый стиль 7</a>"#)
        },
        Damage("a name `INDIRECT` puts together", "nameInUse битое_1") {
            $0.both(sheet, ofI2, "<f>битое_1+INDIRECT(&quot;A&quot;&amp;ROW())</f><v>19</v>")
        },
    ]

    @Test(arguments: damages) func isFound(_ damage: Damage) async throws {
        var pair = try await HealPair.healthy()
        damage.make(&pair)
        let report = try await pair.report()
        #expect(report.outcome == .different, "\(report.unreadable)")
        #expect(report.lines.sorted() == damage.found.sorted(), "\(report.unreadable)")
    }

    // MARK: and what is forgiven

    private func isAlike(_ outcome: HealOutcome = .same, _ make: (inout HealPair) -> Void) async throws {
        var pair = try await HealPair.healthy()
        make(&pair)
        let report = try await pair.report()
        #expect(report.outcome == outcome, "\(report.lines) \(report.unreadable)")
    }

    @Test func aChartFollowsTheCellThatChanged() async throws {
        for formula in [
            "Данные!$K$2:$K$3", "Данные!$K$2:$L$2", "Данные!$K$1:$K$9", "(Данные!$K$2,Данные!$K$3)", "Данные!Ряд",
        ] {
            try await isAlike(.recalculated) { pair in
                pair.both(
                    Self.workbook, #"<definedName name="Местное""#,
                    #"<definedName name="Ряд" localSheetId="0">Данные!$K$2:$K$3</definedName><definedName name="Местное""#
                )
                Self.chart(&pair, formula, [1, 5], [2, 5])
            }
        }
    }

    @Test func anArrayMayGrow() async throws {
        let formula = "_xlfn.SEQUENCE(1,DAY(NOW()))"
        func cells(_ area: String, _ others: String...) -> String {
            #"<c r="K2" cm="1"><f t="array" ref="K2:\#(area)">\#(formula)</f><v>1</v></c>"#
                + others.map { #"<c r="\#($0)"><v>2</v></c>"# }.joined() + Self.tail
        }
        var pair = try await HealPair.healthy()
        pair.old(Self.sheet, Self.tail, cells("L2", "L2"))
        pair.new(Self.sheet, Self.tail, cells("M2", "L2", "M2"))
        #expect(try await pair.report().outcome == .recalculated)
        // an array of the person has the size the person gave it
        var fixed = pair
        fixed.both(Self.sheet, #" cm="1""#, "")
        #expect(try await fixed.report().lines == ["formula K2"])
        // over a value, or without a reason
        var other = pair
        other.old(Self.sheet, #"<c r="L2"><v>2</v></c>"#, #"<c r="L2"><v>2</v></c><c r="M2"><v>7</v></c>"#)
        #expect(try await other.report().lines == ["formula M2"])
        other = pair
        other.both(Self.sheet, "NOW()", "A2")
        #expect(try await other.report().lines == ["formula K2", "formula M2"])
    }

    @Test func numbersOfFontsDoNotCount() async throws {
        try await isAlike { pair in
            let list = #"<fonts count="5" x14ac:knownFonts="1">"#
            pair.new(Self.styles, list, list + "<font/>")
            for number in (0...4).reversed() {
                pair.after[Self.styles] = pair.after[Self.styles]?.replacing(
                    "fontId=\"\(number)\"", with: "fontId=\"\(number + 1)\"")
            }
            pair.both(Self.sheet, Self.margins, #"<phoneticPr fontId="0"/>"# + Self.margins)
            pair.both("xl/sharedStrings.xml", "</t></si>", #"</t><phoneticPr fontId="0"/></si>"#)
            pair.new(Self.sheet, #"phoneticPr fontId="0""#, #"phoneticPr fontId="1""#)
            pair.new("xl/sharedStrings.xml", #"fontId="0""#, #"fontId="1""#)
        }
    }

    @Test func theScaleIsUpToThePerson() async throws {
        try await isAlike {
            $0.new(Self.sheet, #"workbookViewId="0""#, #"zoomScale="80" zoomScaleNormal="80" workbookViewId="0""#)
        }
    }

    /// `INDIRECT` with a text put together, and names that are still there in the words but for this one.
    @Test(arguments: [
        ("INDIRECT(\"A\"&ROW()-1)", HealOutcome.same), ("INDIRECT(\"'\"&A1&\"'!B2\")", .same),
        ("INDIRECT(A1&\"!B\"&MATCH(1,A:A,0))", .same), ("INDIRECT(\"лишнее_\"&ROW())", .unreadable),
        ("INDIRECT(A1)", .unreadable), ("INDIRECT(\"'\"&A1&\"'!\"&B1)", .unreadable),
        ("INDIRECT(\"A\"&B1)", .unreadable), ("INDIRECT(\"лиш\"&\"нее_\"&LEN(A1))", .unreadable),
        ("INDIRECT(\"A\"&ROW())+INDIRECT(A1)", .unreadable), ("INDIRECT(\"A1:B\"&ROW())", .same),
        ("INDIRECT(\"A1:\"&\"лишнее_\"&ROW())", .unreadable), ("INDIRECT(\"A1 лишнее_\"&ROW())", .unreadable),
        ("INDIRECT(\"лишнее_\"&ROW()&\":B1\")", .unreadable),
    ])
    func anAddressPutTogether(_ formula: String, _ outcome: HealOutcome) async throws {
        try await isAlike(outcome) { pair in
            let text = formula.replacing("&", with: "&amp;").replacing("\"", with: "&quot;")
            pair.both(Self.sheet, Self.ofI2, "<f>\(text)</f><v>19</v>")
        }
    }

    /// The word is the key of a field there.
    @Test func aWordLikeAStyleInTheDataOfAnAddIn() async throws {
        try await isAlike { $0.add("customXml/item1.xml", #"<a xmlns="urn:x" key="старый стиль 7"/>"#) }
    }

    // MARK: add-ins

    @Test func anotherAddInKeepsItsData() async throws {
        var pair = try await HealPair.healthy()
        let part = "xl/webextensions/webextension1.xml"
        let data = #"<we:properties><we:property name="a" value="b"/></we:properties>"#
        pair.old(part, "<we:properties/>", data)
        #expect(try await pair.report().outcome == .same)
        #expect(try await pair.report(ownAddIns: HealCheck.ownAddIns).lines == ["partChanged"])
        // ours came, and the other one got another number
        pair.new(part, "<we:properties/>", data)
        let theirs = pair.after[part] ?? ""
        let own = HealCheck.ownAddIns.first ?? ""
        pair.after["xl/webextensions/webextension2.xml"] = theirs
        pair.after[part] = theirs.replacing("9a5b7c24-e2b4-48c1-86ff-d65e9b9cdbb1", with: own.uppercased())
        let panes = "xl/webextensions/taskpanes.xml"
        let entry = String(pair.after[panes]?.firstMatch(of: /<wetp:taskpane .*<\/wetp:taskpane>/)?.output ?? "")
        pair.new(panes, entry, entry + entry.replacing("rId1", with: "rId2"))
        let rels = "xl/webextensions/_rels/taskpanes.xml.rels"
        pair.new(
            rels, "</Relationships>",
            #"<Relationship Id="rId2" Type="http://schemas.microsoft.com/office/2011/relationships/webextension" Target="webextension2.xml"/></Relationships>"#
        )
        var report = try await pair.report(ownAddIns: HealCheck.ownAddIns)
        #expect(report.outcome == .same, "\(report.lines) \(report.unreadable)")
        pair.new("xl/webextensions/webextension2.xml", #"value="b""#, #"value="c""#)
        report = try await pair.report(ownAddIns: HealCheck.ownAddIns)
        #expect(report.lines == ["partChanged"])
    }

    private static let manifests = ["manifest.xml", "manifest.dev.xml"].map {
        URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Addin/\($0)").standardized
    }

    @Test(.enabled(if: manifests.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }))
    func theNumbersOfOurAddIn() throws {
        let ids = try Self.manifests.map { url in
            let text = try String(contentsOf: url, encoding: .utf8)
            return String(try #require(text.firstMatch(of: /<Id>([^<]*)<\/Id>/)).1).lowercased()
        }
        #expect(Set(ids) == HealCheck.ownAddIns)
    }

    // MARK: links

    @Test func theKindOfALineCounts() async throws {
        let links = "xl/externalLinks/_rels/externalLink1.xml.rels"
        for (part, text, other) in [
            (links, "externalLinkPath", "xlPathMissing"), (links, #" TargetMode="External""#, ""),
            ("xl/_rels/workbook.xml.rels", "/externalLink\"", "/externalLinkX/externalLink\""),
        ] {
            var pair = try await HealPair.healthy()
            pair.new(part, text, other)
            #expect(try await pair.report().outcome == .different, "\(text)")
        }
    }

    @Test func aBracketByItsNumber() async throws {
        var pair = try await HealPair("link-0", "link-healed")
        pair.ticked = pair.allTicked
        pair.old(Self.sheet, "<f>[2]Лист1!$A$1+A2</f>", "<f>&#91;1]Лист1!$A$1+A2</f>")
        pair.new(Self.sheet, "<f>[1]Лист1!$A$1+A2</f>", "<f>&#91;1]Лист1!$A$1+A2</f>")
        #expect(try await pair.report().lines == ["formula I2", "externalLink trial-unused.xlsx"])
    }

    // MARK: exact and in one order

    @Test func everyNameInUseIsCounted() async throws {
        var pair = try await HealPair.healthy()
        let names = (1...150).map { "Лишнее.имя\($0)" }
        pair.old(
            Self.workbook, #"<definedName name="Порог">"#,
            names.map { #"<definedName name="\#($0)">Данные!$A$1</definedName>"# }.joined()
                + #"<definedName name="Порог">"#)
        pair.ticked.names += names.map { .init($0) }
        pair.both(Self.sheet, Self.ofI2, "<f>\(names.joined(separator: "+"))</f><v>19</v>")
        let report = try await pair.report()
        #expect(report.differenceCount == 150)
        #expect(report.differences.compactMap(\.name) == Array(names.prefix(HealReport.listLimit)))
    }
}
