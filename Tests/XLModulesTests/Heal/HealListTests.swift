import Foundation
import Testing

@testable import XLCore
@testable import XLModules
@testable import XLPackage

// What the pane is told to remove is what the program takes out of a copy (design 9.1, sections 3 and 4). XLCoreTests
// has the rules one by one; here the plans come from the real modules.

private let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
private let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

private func worksheet(_ rows: String, after: String = "") -> String {
    "<worksheet xmlns=\"\(main)\"><sheetData>\(rows)</sheetData>\(after)</worksheet>"
}

private let data = "<row r=\"1\"><c r=\"A1\"><v>1</v></c></row>"

/// Sheets by title as the workbook writes it, defined names as markup, styles as `<cellStyle>` markup beyond `Normal`.
private func book(
    sheets: [(title: String, xml: String)] = [("S", worksheet(data))], names: String = "", styles: String = "",
    samples: Int = 1, used: String = "<xf xfId=\"0\"/>", protection: String = ""
) -> [UInt8] {
    let numbers = sheets.indices.map { $0 + 1 }
    let list = zip(numbers, sheets).map { "<sheet name=\"\($1.title)\" sheetId=\"\($0)\" r:id=\"r\($0)\"/>" }.joined()
    let workbook = """
        <workbook xmlns="\(main)" xmlns:r="\(office)">\(protection)<sheets>\(list)</sheets>\
        \(names.isEmpty ? "" : "<definedNames>\(names)</definedNames>")</workbook>
        """
    var parts = smallWorkbook(workbook: workbook)
        .filter { $0.name != "xl/_rels/workbook.xml.rels" && $0.name != "xl/worksheets/sheet1.xml" }
    let links = numbers.map {
        "<Relationship Id=\"r\($0)\" Type=\"\(office)/worksheet\" Target=\"worksheets/sheet\($0).xml\"/>"
    }
    parts.append(
        PackagePart(
            "xl/_rels/workbook.xml.rels",
            "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" + links.joined()
                + "<Relationship Id=\"st\" Type=\"\(office)/styles\" Target=\"styles.xml\"/></Relationships>"))
    for (number, sheet) in zip(numbers, sheets) {
        parts.append(PackagePart("xl/worksheets/sheet\(number).xml", sheet.xml))
    }
    parts.append(
        PackagePart(
            "xl/styles.xml",
            """
            <styleSheet xmlns="\(main)"><fonts><font><sz val="11"/><name val="Calibri"/></font></fonts>\
            <fills><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill>\
            <patternFill patternType="solid"><fgColor rgb="FFFFFF00"/></patternFill></fill></fills><borders><border/>\
            <border><left/><right/><top/><bottom style="thin"/></border></borders>\
            <cellStyleXfs>\(String(repeating: "<xf/>", count: samples))</cellStyleXfs><cellXfs>\(used)</cellXfs>\
            <cellStyles><cellStyle name="Normal" xfId="0" builtinId="0"/>\(styles)</cellStyles></styleSheet>
            """))
    return zip(parts)
}

private func list(_ bytes: [UInt8]) async throws -> HealList {
    try await withFile(bytes, extension: "xlsx") { try await HealPlanned($0).list() }
}

/// The plan with another edit in place of one of its own: what a mistake of a module would look like.
private func tampered(_ plan: ExecutionPlan, _ change: (PartAction) -> PartAction?) -> ExecutionPlan {
    ExecutionPlan(
        selected: plan.selected,
        changes: plan.changes.map { planned in
            PlannedChange(
                part: planned.part, action: change(planned.action) ?? planned.action,
                contributions: planned.contributions)
        }, scope: plan.scope, requiredConfirmations: plan.requiredConfirmations, book: plan.book, styles: plan.styles)
}

@Suite struct HealListTests {
    // MARK: against the copies

    /// Every fixture and every open workbook of the repository: the list is what the copy has lost, by another reader.
    @Test(
        .enabled(if: HealOracle.isAvailable, "python3 is not available"),
        arguments: [
            ["NAME-001", "MIXED-001"], ["STYLE-003", "STYLE-002", "O-06"], ["RANGE-001"], ["RANGE-002", "RANGE-003"],
            ["A-02", "PKG-001", "META-001", "LINK-001"], ["../Corpus/public"],
        ])
    func theListIsWhatACopyLoses(_ folders: [String]) async throws {
        try await inTemporaryFolder { folder in
            var jobs: [HealOracle.Job] = []
            for name in folders {
                for url in Self.workbooks(Fixtures.url(name)) {
                    try await HealCheckRules.expectNoDifference(url)
                    if let job = try await HealPlanned(url).job(in: folder) { jobs.append(job) }
                }
            }
            for (job, answer) in zip(jobs, try HealOracle.answers(jobs)) {
                #expect(answer.problems == [], "\(URL(filePath: job.source).lastPathComponent)")
            }
            if folders.contains("NAME-001") { #expect(jobs.count >= 15) }
            if folders.contains("STYLE-003") { #expect(jobs.count >= 15) }
            if folders == ["RANGE-001"] { #expect(jobs.count >= 30) }
        }
    }

    /// The judge itself: a list with one item less or one that stays is found out.
    @Test(.enabled(if: HealOracle.isAvailable, "python3 is not available"))
    func theJudgeSeesALie() async throws {
        let rows = data + "<row r=\"5\"><c r=\"A5\"/></row><row r=\"6\" s=\"1\" customFormat=\"1\"><c r=\"A6\"/></row>"
        let bytes = book(
            sheets: [("S", worksheet(rows))], names: "<definedName name=\"Alpha\">1</definedName>",
            styles: Self.twoStyles, samples: 3, used: "<xf xfId=\"0\"/><xf xfId=\"2\"/>")
        try await withFile(bytes, extension: "xlsx") { url in
            try await inTemporaryFolder { folder in
                let job = try #require(try await HealPlanned(url).job(in: folder))
                let told = job.tasks
                #expect((told.names.count, told.styles.count, told.rows.count) == (1, 1, 1))
                let lies = [
                    HealTasks(styles: told.styles, rows: told.rows), HealTasks(names: told.names, rows: told.rows),
                    HealTasks(names: told.names, styles: told.styles),
                    HealTasks(names: told.names, styles: ["In use"], rows: told.rows),
                    HealTasks(
                        names: told.names, styles: told.styles, rows: [RowsTask(sheet: "S", first: 6, last: 6)]),
                    HealTasks(
                        names: [NameTask(name: "Alpha", sheet: "S", isHidden: false)], styles: told.styles,
                        rows: told.rows),
                ]
                let jobs = ([told] + lies).map {
                    HealOracle.Job(source: job.source, copy: job.copy, tasks: $0, leftOut: job.leftOut)
                }
                #expect(try HealOracle.answers(jobs).map(\.problems.isEmpty) == [true] + lies.map { _ in false })
            }
        }
    }

    /// What the check after healing is given (`HealRemoval` of `Validation/L2`): the JSON of the list is that of the
    /// ticks, field by field, and every item is found in the workbook by the spelling the check looks for.
    @Test func everyItemReachesTheCheck() async throws {
        let formats = "<xf xfId=\"0\"/><xf xfId=\"2\"/><xf numFmtId=\"14\" xfId=\"0\" applyNumberFormat=\"1\"/>"
        let rows = [5, 6, 9].map { "<row r=\"\($0)\"><c r=\"C\($0)\" s=\"2\"/></row>" }.joined()
        let names = """
            <definedName name="_x0041_lpha">1</definedName><definedName name="Beta" localSheetId="0">2</definedName>\
            <definedName name="Beta" localSheetId="1" hidden="1">#REF!</definedName>
            """
        let bytes = book(
            sheets: [("Лист 1", worksheet(data + rows)), ("O'Neil &amp; \u{1F600}", worksheet(data + rows))],
            names: names, styles: Self.twoStyles, samples: 3, used: formats)
        try await withFile(bytes, extension: "xlsx") { url in
            let tasks = try await HealPlanned(url).list().tasks
            #expect((tasks.names.count, tasks.styles.count, tasks.rows.count) == (3, 1, 4))
            let ticked = try JSONDecoder().decode(HealCheckRules.Ticked.self, from: try JSONEncoder().encode(tasks))
            #expect(ticked.names.map(\.name) == tasks.names.map(\.name))
            #expect(ticked.names.map(\.sheet) == tasks.names.map(\.sheet))
            #expect(ticked.styles == tasks.styles)
            #expect(ticked.rows.map { RowsTask(sheet: $0.sheet, first: $0.first, last: $0.last) } == tasks.rows)
            try await HealCheckRules.expectNoDifference(url)
        }
    }

    static func workbooks(_ folder: URL) -> [URL] {
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        return (all?.compactMap { $0 as? URL } ?? [])
            .filter { ["xlsx", "xlsm", "xltx", "xltm"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.path < $1.path }
    }

    // MARK: names

    @Test func scopesAndEscapes() async throws {
        let names = """
            <definedName name="_x0041_lpha">1</definedName><definedName name="Beta" localSheetId="1" hidden="1">2\
            </definedName><definedName name="Beta" localSheetId="0">3</definedName>\
            <definedName name="Gone">#REF!</definedName><definedName name="Used">4</definedName>
            """
        let formula = "<row r=\"1\"><c r=\"A1\"><f>Used</f><v>4</v></c></row>"
        let found = try await list(
            book(sheets: [("First", worksheet(formula)), ("a_1 &amp; b", worksheet(data))], names: names))
        #expect(
            Set(found.tasks.names) == [
                NameTask(name: "Alpha", sheet: nil, isHidden: false),
                NameTask(name: "Beta", sheet: "a_1 & b", isHidden: true),
                NameTask(name: "Beta", sheet: "First", isHidden: false),
                NameTask(name: "Gone", sheet: nil, isHidden: false),
            ])
        #expect(found.leftOut == HealLeftOut())
    }

    /// Two titles that Excel would show alike: which sheet `getItem` finds is not known.
    @Test func sheetsThatAreNotAlone() async throws {
        let found = try await list(
            book(
                sheets: [
                    ("Data", worksheet(data)), ("D_x0061_ta", worksheet(data + "<row r=\"5\"><c r=\"A5\"/></row>")),
                ],
                names: "<definedName name=\"Beta\" localSheetId=\"1\">2</definedName>"))
        #expect(found.tasks.isEmpty)
        #expect(found.leftOut == HealLeftOut(names: 1, rows: 1))
    }

    /// What Excel calls such a sheet nobody has seen, and `HealCheck` compares titles as they are written.
    @Test func titlesWithAnEscape() async throws {
        let rows = worksheet(data + "<row r=\"5\"><c r=\"A5\"/></row>")
        let found = try await list(
            book(sheets: [("a_x0041_", rows)], names: "<definedName name=\"Beta\" localSheetId=\"0\">2</definedName>"))
        #expect(found.tasks.isEmpty)
        #expect(found.leftOut == HealLeftOut(names: 1, rows: 1))
    }

    /// `Alpha` twice for Excel, of which the module sees one as unused: the wrong one could go.
    @Test func namesThatAreNotAlone() async throws {
        let names = "<definedName name=\"Alpha\">1</definedName><definedName name=\"_x0041_lpha\">2</definedName>"
        let found = try await list(book(names: names))
        #expect(found.tasks.names.isEmpty)
    }

    @Test func namesOfOfficeAreNeverListed() async throws {
        let names = """
            <definedName name="_xlnm.Print_Area" localSheetId="0">S!$A$1</definedName>\
            <definedName name="_x005F_xlnm._FilterDatabase" localSheetId="0" hidden="1">S!$A$1</definedName>\
            <definedName name="_xlfn.IFERROR" hidden="1">#NAME?</definedName><definedName name="Plain">1</definedName>
            """
        let found = try await list(book(names: names))
        #expect(found.tasks.names.map(\.name) == ["Plain"])
    }

    // MARK: styles

    private static let twoStyles = """
        <cellStyle name="Money_x0020_1" xfId="1"/><cellStyle name="In use" xfId="2"/>
        """

    @Test func stylesAsExcelShowsThem() async throws {
        let found = try await list(
            book(styles: Self.twoStyles, samples: 3, used: "<xf xfId=\"0\"/><xf xfId=\"2\"/>"))
        #expect(found.tasks.styles == ["Money 1"])
        #expect(found.leftOut == HealLeftOut())
    }

    /// The plan says another style than the module meant: one the workbook uses, `Normal`, or too many. Its deletion in
    /// Excel could not be undone, so there is no list at all, and the counts alone do not hide it.
    @Test(arguments: [[2], [0], [1, 2], [], [9]] as [[UInt32]])
    func aStyleInUseIsNeverListed(_ indices: [UInt32]) async throws {
        let bytes = book(styles: Self.twoStyles, samples: 3, used: "<xf xfId=\"0\"/><xf xfId=\"2\"/>")
        try await withFile(bytes, extension: "xlsx") { url in
            let book = try await HealPlanned(url)
            let honest = try book.source.plan(book.selection)
            let plan = tampered(honest) { action in
                guard case .editStyles(let edit) = action, let names = edit.names else { return nil }
                return .editStyles(
                    StyleSheetEdit(names: IndexedCut(total: names.total, indices: indices), samples: edit.samples))
            }
            await #expect(throws: HealListError.self) { try await HealList.read(plan, from: book.source.gate) }
        }
    }

    // MARK: rows

    @Test func rowsBelowTheData() async throws {
        let rows = data + (5...8).map { "<row r=\"\($0)\"><c r=\"A\($0)\"/><c r=\"D\($0)\"/></row>" }.joined()
        let found = try await list(
            book(sheets: [
                ("S", worksheet(rows, after: "<mergeCells count=\"1\"><mergeCell ref=\"B7:C7\"/></mergeCells>"))
            ]))
        #expect(found.tasks.rows == [RowsTask(sheet: "S", first: 5, last: 6), RowsTask(sheet: "S", first: 8, last: 8)])
        #expect(found.leftOut == HealLeftOut(rows: 1))
    }

    /// Excel does not see these rows by `getUsedRange`, so the list is all the pane has (probe A1): a date and a number
    /// format are nothing to see in an empty cell, a fill and a border are.
    @Test func onlyWhatCannotBeSeen() async throws {
        let formats = """
            <xf xfId="0"/><xf numFmtId="14" xfId="0" applyNumberFormat="1"/>\
            <xf numFmtId="4" xfId="0" applyNumberFormat="1"/><xf fillId="2" xfId="0" applyFill="1"/>\
            <xf borderId="1" xfId="0" applyBorder="1"/>
            """
        let styles = [5: 1, 6: 2, 7: 3, 8: 1, 9: 4, 10: 2, 11: 1]
        let rows = styles.sorted { $0.key < $1.key }
            .map { "<row r=\"\($0)\"><c r=\"A\($0)\" s=\"\($1)\"/><c r=\"B\($0)\" s=\"1\"/></row>" }.joined()
        let found = try await list(book(sheets: [("S", worksheet(data + rows))], used: formats))
        #expect(
            found.tasks.rows == [
                RowsTask(sheet: "S", first: 5, last: 6), RowsTask(sheet: "S", first: 8, last: 8),
                RowsTask(sheet: "S", first: 10, last: 11),
            ])
        #expect(found.leftOut == HealLeftOut())
    }

    // MARK: protection, which Excel does not hold against a page

    private static let tail = data + "<row r=\"5\"><c r=\"A5\"/></row><row r=\"6\"><c r=\"A6\"/></row>"
    private static let threeNames = """
        <definedName name="Alpha">1</definedName><definedName name="Beta" localSheetId="0">2</definedName>\
        <definedName name="Beta" localSheetId="1">3</definedName><definedName name="Gamma" localSheetId="2">4\
        </definedName>
        """

    /// "Shut" has a name and rows, "Names" only a name; the sheet between them is free.
    @Test func protectedSheets() async throws {
        let shut = "<sheetProtection sheet=\"1\" objects=\"1\" scenarios=\"1\"/>"
        let bytes = book(
            sheets: [
                ("Shut", worksheet(Self.tail, after: shut)), ("Open", worksheet(Self.tail)),
                ("Names", worksheet(data, after: shut)), ("Idle", worksheet(data, after: shut)),
            ], names: Self.threeNames, styles: Self.twoStyles, samples: 3,
            used: "<xf xfId=\"0\"/><xf xfId=\"2\"/>")
        let found = try await list(bytes)
        #expect(
            found.tasks
                == HealTasks(
                    names: [
                        NameTask(name: "Alpha", sheet: nil, isHidden: false),
                        NameTask(name: "Beta", sheet: "Open", isHidden: false),
                    ], styles: ["Money 1"], rows: [RowsTask(sheet: "Open", first: 5, last: 6)]))
        #expect(found.leftOut == HealLeftOut(names: 2, rows: 2))
        // a sheet the plan does not touch is no reason for anything
        #expect(
            found.protection
                == HealProtection(sheets: [
                    ProtectedSheet(title: "Shut", names: 1, rows: 2), ProtectedSheet(title: "Names", names: 1, rows: 0),
                ]))
    }

    @Test func aLockedStructure() async throws {
        func answer(_ protection: String) async throws -> HealList {
            try await list(
                book(
                    sheets: ["A", "B", "C"].map { ($0, worksheet(Self.tail)) }, names: Self.threeNames,
                    styles: Self.twoStyles, samples: 3, used: "<xf xfId=\"0\"/><xf xfId=\"2\"/>",
                    protection: protection))
        }
        for value in ["1", "true"] {
            let found = try await answer("<workbookProtection lockStructure=\"\(value)\"/>")
            #expect(found.tasks.isEmpty)
            #expect(found.leftOut == HealLeftOut(names: 4, styles: 1, rows: 6))
            #expect(found.protection == HealProtection(isStructureLocked: true))
        }
        // the windows are not the structure
        let free = try await answer("<workbookProtection lockWindows=\"1\" lockStructure=\"0\"/>")
        #expect(free.leftOut == HealLeftOut() && free.tasks.names.count == 4)
        #expect(free.protection == HealProtection())
    }

    @Test func aLockedStructureWithNothingToDo() async throws {
        let found = try await list(book(protection: "<workbookProtection lockStructure=\"1\"/>"))
        #expect(
            found
                == HealList(
                    tasks: HealTasks(), leftOut: HealLeftOut(), protection: HealProtection(isStructureLocked: true)))
    }

    // MARK: plans of other operations

    @Test func otherOperationsAreRefused() async throws {
        try await withFile(
            book(sheets: [("Form", worksheet("<row r=\"5\"><c r=\"A5\"/></row>"))]), extension: "xlsx"
        ) { url in
            let book = try await HealPlanned(url)
            let others = book.source.opportunities.map(\.id).filter { !book.selection.contains($0) }
            #expect(others.contains { $0.rawValue == "RANGE-001.noData" })
            for id in others {
                await #expect(throws: HealListError.unsupportedPlan, "\(id.rawValue)") { try await book.list([id]) }
            }
            // one operation the pane does not have spoils the rest
            await #expect(throws: HealListError.unsupportedPlan) {
                try await book.list(book.selection.union(others))
            }
        }
    }

    @Test func nothingToDo() async throws {
        #expect(try await list(book()) == HealList(tasks: HealTasks(), leftOut: HealLeftOut()))
    }

    // MARK: JSON

    @Test func theWayToThePageAndBack() throws {
        let tasks = HealTasks(
            names: [
                NameTask(name: "A", sheet: nil, isHidden: true),
                NameTask(name: "Я\u{202E}\"", sheet: "1", isHidden: false),
            ],
            styles: ["\u{1F600}\n"], rows: [RowsTask(sheet: "S", first: 5, last: 1_048_576)])
        #expect(try JSONDecoder().decode(HealTasks.self, from: try JSONEncoder().encode(tasks)) == tasks)
    }
}

// The same check over a folder of workbooks that is not in the repository. Absent in CI: without the variable the test
// does nothing. Only numbers are printed: neither a file nor a name of a private workbook.
//
// XLOPT_HEAL_BOOKS: folders separated by ":".
// XLOPT_HEAL_QUICK: no copies are written, only the rules of the check after healing are asked.

@Suite(.serialized) struct HealCorpusTests {
    @Test func everyWorkbook() async throws {
        guard let folders = ProcessInfo.processInfo.environment["XLOPT_HEAL_BOOKS"] else { return }
        let isQuick = ProcessInfo.processInfo.environment["XLOPT_HEAL_QUICK"] != nil
        for folder in folders.split(separator: ":") {
            print("HEAL folder")
            var (books, written, failed, wrong, ruled) = (0, 0, 0, 0, 0)
            var (names, styles, rows, ranges) = (0, 0, 0, 0)
            var (namesLeft, stylesLeft, rowsLeft) = (0, 0, 0)
            var (locked, guarded) = (0, 0)
            var (kinds, slowest): ([String: Int], Duration) = ([:], .zero)
            for url in HealListTests.workbooks(URL(filePath: String(folder))) {
                books += 1
                do {
                    let book = try await HealPlanned(url)
                    guard !book.selection.isEmpty else { continue }
                    try await HealCheckRules.expectNoDifference(url, isPrivate: true)
                    let start = ContinuousClock.now
                    let list = try await book.list()
                    slowest = max(slowest, ContinuousClock.now - start)
                    if isQuick {
                        written += 1
                        continue
                    }
                    let answers: [HealOracle.Answer] = try await inTemporaryFolder { folder in
                        guard let job = try await book.job(in: folder) else { return [] }
                        return try HealOracle.answers([job])
                    }
                    guard let answer = answers.first else { continue }
                    written += 1
                    if !answer.problems.isEmpty {
                        wrong += 1
                        for problem in answer.problems { kinds[problem, default: 0] += 1 }
                    }
                    ruled += answer.ruled
                    names += list.tasks.names.count
                    styles += list.tasks.styles.count
                    rows += list.tasks.rows.reduce(0) { $0 + $1.count }
                    ranges += list.tasks.rows.count
                    locked += list.protection.isStructureLocked ? 1 : 0
                    guarded += list.protection.sheets.count
                    namesLeft += list.leftOut.names
                    stylesLeft += list.leftOut.styles
                    rowsLeft += list.leftOut.rows
                } catch {
                    failed += 1
                    kinds["\(error)".prefix { $0 != "(" }.description, default: 0] += 1
                }
            }
            print(
                """
                HEAL books \(books) checked \(written) failed \(failed) wrong \(wrong) \(kinds)
                HEAL names \(names) (left \(namesLeft)) styles \(styles) (left \(stylesLeft)) rows \(rows) in \
                \(ranges) ranges (left \(rowsLeft), locked books \(locked), protected sheets \(guarded), under rules \(ruled)) slowest \(slowest)
                """)
            #expect(failed == 0 && wrong == 0)
        }
    }
}
