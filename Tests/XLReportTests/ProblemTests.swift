import Foundation
import Testing
import XLReport

@testable import XLModules

private func finding(
    _ code: String, _ severity: Severity, _ message: String = "finding.A-02.noVisibleSheet",
    _ subjects: [ObjectRef] = []
) -> Finding {
    Finding(
        code: FindingCode(rawValue: code), severity: severity, message: LocalizedText(key: message),
        subjects: subjects)
}

private let sheet1 = PartName(rawValue: "/xl/worksheets/sheet1.xml")
private let sheet2 = PartName(rawValue: "/xl/worksheets/sheet2.xml")

/// A report of a real workbook whose findings are replaced by `findings`.
private func report(_ findings: [Finding]) async throws -> AnalysisReport {
    let runner = AnalysisRunner(analyzers: [], limits: ReadLimits(), log: QuietLog())
    let result = try await runner.run(Fixtures.url("A-02/pos_sheet_states.xlsx"))
    let snapshot = WorkbookSnapshot(
        format: result.snapshot.format, policy: result.snapshot.policy, preflightFindings: findings, modules: [])
    return AnalysisReport(
        snapshot: snapshot, file: result.file, profile: .userJSON, corpusKeyID: nil, xloptVersion: "0")
}

/// The lines of "Problems" of the Markdown report.
private func problems(_ findings: [Finding], _ language: ReportLanguage) async throws -> [String] {
    let markdown = MarkdownRenderer(language: language).render(
        try await report(findings), redaction: testRedaction(.userJSON))
    let lines = markdown.components(separatedBy: "\n")
    let title = language == .ru ? "## Проблемы" : "## Problems"
    #expect(lines.filter { $0 == title }.count == 1)
    let start = try #require(lines.firstIndex(of: title))
    let rest = lines[(start + 1)...]
    return Array(rest.prefix { !$0.hasPrefix("## ") })
}

@Suite struct ProblemTests {
    @Test(arguments: ReportLanguage.allCases)
    func everyCodeOfTheCatalogIsWorded(language: ReportLanguage) {
        let localizer = Localizer(language: language)
        #expect(Set(ProblemCatalog.kinds.map(\.code)).count == ProblemCatalog.kinds.count)
        for kind in ProblemCatalog.kinds {
            for key in ["why", "advice"] {
                let name = "problem.\(kind.code.rawValue).\(key)"
                #expect(localizer.string(name) != name, "\(language) \(name)")
            }
            #expect(localizer.hasText(for: "panel.problem.\(kind.code.rawValue).title"), "\(language) \(kind.code)")
            if let operation = kind.operation {
                let name = "md.optimize.opname.\(operation.rawValue)"
                #expect(localizer.string(name) != name, "\(language) \(name)")
            }
        }
        for topic in ProblemTopic.allCases {
            let name = "md.problems.topic.\(topic.rawValue)"
            #expect(localizer.string(name) != name, "\(language) \(name)")
        }
    }

    /// A lost link of the properties of the file, or a sheet without a link, does not keep a workbook from opening.
    @Test(arguments: ReportLanguage.allCases)
    func theHarmlessFormOfACauseHasItsOwnTopicAndWords(language: ReportLanguage) throws {
        let localizer = Localizer(language: language)
        for (code, form, topic) in [
            ("A-01.brokenRelationship", "OfProperties", ProblemTopic.file),
            ("A-02.sheetPartMissing", "WithoutLink", .sheets),
        ] {
            func problem(_ form: String) throws -> (ProblemTopic, ProblemDigest.Problem) {
                let arguments: [TextArgument] = [.literal("X")]
                let digest = ProblemDigest(
                    [
                        Finding(
                            code: FindingCode(rawValue: code), severity: .warning,
                            message: LocalizedText(key: "finding.\(code)\(form)", arguments: arguments), subjects: [])
                    ], localizer: localizer, redaction: testRedaction(.userJSON), describe: { _ in "" })
                let first = try #require(digest.topics.first)
                return (first.topic, try #require(first.problems.first))
            }
            let (cause, harmless) = (try problem(""), try problem(form))
            #expect(cause.0 == .opening && harmless.0 == topic)
            #expect(cause.1.why != harmless.1.why && cause.1.head != harmless.1.head)
            for text in [harmless.1.why, harmless.1.advice, harmless.1.head] {
                #expect(text?.contains("problem.") == false && text?.contains("finding.") == false)
            }
        }
    }

    @Test func aWarningNobodyKnowsIsAProblemOfTheFileAndANoteIsNot() {
        #expect(ProblemCatalog.topic(of: finding("X-09.new", .warning)) == .file)
        #expect(ProblemCatalog.topic(of: finding("X-09.new", .error)) == .file)
        #expect(ProblemCatalog.topic(of: finding("X-09.new", .info)) == nil)
        #expect(ProblemCatalog.topic(of: finding("A-02.hiddenSheets", .info)) == .sheets)
        #expect(ProblemCatalog.topic(of: finding("A-04.styleOverview", .info)) == nil)
    }

    /// The same problem of two sheets is one line with a count and both places.
    @Test(arguments: ReportLanguage.allCases)
    func theSameProblemIsOneLineWithItsPlaces(language: ReportLanguage) async throws {
        let ru = language == .ru
        let lines = try await problems(
            [
                finding("A-02.hiddenSheets", .info, "finding.A-02.noVisibleSheet", [.sheet(.part(sheet1))]),
                finding(
                    "A-02.hiddenSheets", .info, "finding.A-02.noVisibleSheet",
                    [.cellRange(sheet: .part(sheet2), ref: "B2:C9")]),
                finding("A-06.unusedNames", .info, "finding.A-02.noVisibleSheet"),
                finding("A-04.styleOverview", .info),
            ], language)
        #expect(
            lines.filter { $0.hasPrefix("### ") } == (ru ? ["### Имена", "### Листы"] : ["### Names", "### Sheets"]))
        let heads = lines.filter { $0.hasPrefix("- ") }
        #expect(heads.count == 2)
        #expect(heads.last?.hasSuffix(ru ? "Скрытые листы: 2" : "Hidden sheets: 2") == true, "\(heads)")
        let places = try #require(lines.first { $0.contains("sheet1") })
        #expect(places.contains("B2:C9") && places.contains("sheet2"), "\(places)")
        #expect(lines.contains(ru ? "  - **Почему важно**" : "  - **Why it matters**"))
        let fix =
            ru ? "  - Можно исправить: Удаление неиспользуемых имён" : "  - Can be fixed by: Removal of unused names"
        #expect(lines.filter { $0 == fix }.count == 1, "\(lines)")
    }

    /// The most severe first; an unknown warning has no words of its own but is not lost.
    @Test func theSevereComeFirstAndTheUnknownIsKept() async throws {
        let lines = try await problems(
            [
                finding("A-01.orphanPart", .info), finding("X-09.broken", .error),
                finding("F-09.odd", .warning, "finding.A-02.noVisibleSheet"),
            ], .en)
        #expect(lines.filter { $0.hasPrefix("### ") } == ["### File"])
        #expect(lines.filter { $0.hasPrefix("- ") }.count == 3)
        #expect(lines.count { $0.hasPrefix("  - **") } == 2)  // the two labels of the orphan part only
        let orphan = try #require(lines.firstIndex { $0 == "  - **Why it matters**" })
        let last = try #require(lines.lastIndex { $0.hasPrefix("- ") })
        #expect(lines[last].contains("A-01.orphanPart"))
        // between them, what the finding says
        #expect(orphan == last + 2 && lines[last + 1].hasPrefix("  - "))
    }

    @Test(arguments: ReportLanguage.allCases)
    func aWarningSaysWhatItCanLeadTo(language: ReportLanguage) async throws {
        let lines = try await problems([finding("A-01.orphanPart", .warning)], language)
        #expect(lines.contains(language == .ru ? "  - **Чем грозит**" : "  - **What it can lead to**"))
        #expect(!lines.contains { $0.contains(language == .ru ? "Почему важно" : "Why it matters") })
    }

    /// `#DIV/0!` is a note and `#NAME?` a warning, both of one code: the note must not stand under "Warning".
    @Test func aNoteDoesNotGoUnderTheWarningOfItsCode() {
        let localizer = Localizer(language: .en)
        func saved(_ error: String, _ severity: Severity) -> Finding {
            Finding(
                code: FindingCode(rawValue: "A-08.savedErrors"), severity: severity,
                message: LocalizedText(
                    key: "finding.A-08.savedErrors",
                    arguments: [.literal("S"), .integer(1), .literal(error), .literal("A1")]),
                subjects: [.sheet(.part(sheet1))])
        }
        let problems = ProblemDigest(
            [saved("#DIV/0!", .info), saved("#NAME?", .warning)], localizer: localizer,
            redaction: testRedaction(.userJSON), describe: { _ in "S" }
        ).topics.flatMap(\.problems)
        #expect(problems.map(\.severity) == [.warning, .info])
        let said = problems.map { $0.wordings.joined() }
        #expect(said.first?.contains("#NAME?") == true && said.first?.contains("DIV") == false)
        #expect(said.last?.contains("#DIV/0!") == true)
        #expect(problems.last?.whyLabel == localizer.string("md.problems.whyNote"))
    }

    private func digest(_ findings: [Finding], _ language: ReportLanguage) -> [ProblemDigest.Problem] {
        ProblemDigest(
            findings, localizer: Localizer(language: language), redaction: testRedaction(.userJSON),
            describe: { _ in "" }
        ).topics.flatMap(\.problems)
    }

    private func onSheet(
        _ code: String, _ name: String, _ part: PartName, _ more: [TextArgument], _ severity: Severity = .info
    ) -> Finding {
        Finding(
            code: FindingCode(rawValue: code), severity: severity,
            message: LocalizedText(
                key: "finding.\(code)",
                arguments: [.sensitive(SensitiveText(value: name, sensitivity: .userName))] + more),
            subjects: [.sheet(.part(part))])
    }

    /// Whatever the findings say one by one, the heading names the problem, how many there are and where.
    @Test(arguments: ReportLanguage.allCases)
    func aHeadingNamesTheProblemAndItsPlaces(language: ReportLanguage) throws {
        let ru = language == .ru
        func head(_ findings: [Finding]) throws -> String { try #require(digest(findings, language).first).head }
        func tail(_ name: String, _ part: PartName, _ cells: Int64) -> Finding {
            onSheet("RANGE-001.tail", name, part, [.integer(cells), .byteCount(9), .literal("E1")])
        }
        #expect(
            try head([tail("A", sheet1, 1_329), tail("B", sheet2, 1)])
                == (ru
                    ? "Пустые ячейки за данными: 1\u{A0}330 – на 2 листах"
                    : "Empty cells past the data: 1,330 – on 2 sheets"))
        #expect(
            try head([tail("A", sheet1, 8)])
                == (ru ? "Пустые ячейки за данными: 8 – на листе «A»" : "Empty cells past the data: 8 – sheet “A”"))
        let lost = onSheet("A-08.brokenReferences", "Others", sheet1, [.integer(325), .literal("A2, B3")], .warning)
        #expect(
            try head([lost])
                == (ru
                    ? "Формулы с потерянной ссылкой (#ССЫЛКА!): 325 – на листе «Others»"
                    : "Formulas with a lost reference (#REF!): 325 – sheet “Others”"))
        #expect(try #require(digest([lost], language).first).wordings.first?.contains("A2, B3") == true)
        // what goes, not how many there are
        let rules = onSheet("RANGE-003.duplicateRules", "A", sheet1, [.integer(650), .integer(129)])
        #expect(try head([rules]).contains("129") && !head([rules]).contains("650"))
        // ranges of columns and rows do not add up
        let formats = onSheet("RANGE-002.rowColumnStyles", "A", sheet1, [.integer(3), .integer(10)])
        #expect(try !head([formats]).contains(":"))
        // the sheet is the problem itself
        let empty = [("A", sheet1), ("B", sheet2)].map { onSheet("A-02.largeDimension", $0.0, $0.1, [], .warning) }
        #expect(try head(empty).hasSuffix(": 2"))
        #expect(try head([empty[0]]).hasSuffix(ru ? "на листе «A»" : "sheet “A”"))
        // a code nobody knows: the words of the first and how many more
        let unknown = ["finding.A-02.noVisibleSheet", "finding.A-02.duplicateSheetName"].map {
            finding("X-09.new", .warning, $0)
        }
        #expect(try head(unknown).hasSuffix(ru ? "(и ещё 1)" : "(and 1 more)"))
    }

    /// Two wordings, one of them for the workbook: still no bare "Cases: 2".
    @Test(arguments: ReportLanguage.allCases)
    func everyCodeHasAHeadingWithANumber(language: ReportLanguage) throws {
        for kind in ProblemCatalog.kinds {
            let findings = ["finding.A-02.noVisibleSheet", "finding.A-02.duplicateSheetName"].map {
                finding(kind.code.rawValue, .warning, $0)
            }
            let problem = try #require(digest(findings, language).first)
            let title = Localizer(language: language).string("panel.problem.\(kind.code.rawValue).title")
            #expect(problem.head == title + ": 2" && problem.wordings.count == 2, "\(problem.head)")
            #expect(problem.operation == kind.operation)
        }
    }

    @Test(arguments: ReportLanguage.allCases)
    func aReportWithNothingWrongSaysSo(language: ReportLanguage) async throws {
        let lines = try await problems([finding("A-04.styleOverview", .info)], language)
        #expect(lines.filter { !$0.isEmpty } == [language == .ru ? "Проблем не найдено." : "No problems found."])
    }

    /// What "Problems" lists is not listed again, and a note is listed once, below.
    @Test(arguments: ReportLanguage.allCases)
    func nothingIsSaidTwice(language: ReportLanguage) async throws {
        let findings = [
            finding("A-02.hiddenSheets", .info), finding("X-09.broken", .error), finding("A-04.styleOverview", .info),
        ]
        let markdown = MarkdownRenderer(language: language).render(
            try await report(findings), redaction: testRedaction(.userJSON))
        for found in findings {
            #expect(markdown.components(separatedBy: "`\(found.code.rawValue)`").count == 2, "\(markdown)")
        }
        #expect(markdown.contains(language == .ru ? "- Ошибка: `X-09.broken`" : "- Error: `X-09.broken`"))
        let notes = language == .ru ? "## Заметки по файлу" : "## File notes"
        #expect(markdown.contains(notes))
        let without = MarkdownRenderer(language: language).render(
            try await report([findings[0]]), redaction: testRedaction(.userJSON))
        #expect(!without.contains(notes), "\(without)")
    }

    /// JSON gets `topic` for a problem; a note has no such key, and without the catalog nothing changes.
    /// What the screen shows before a copy is saved: only what may keep the workbook from opening.
    @Test func theWarningBeforeSaving() throws {
        let localizer = Localizer(language: .ru)
        let redaction = testRedaction(.userJSON)
        let other = finding("A-02.sheetRelationshipUnexpected", .warning)
        #expect(OpeningWarning([other], localizer: localizer, redaction: redaction) == nil)
        let lost = Finding(
            code: FindingCode(rawValue: "A-08.lostLinks"), severity: .warning,
            message: LocalizedText(
                key: "finding.A-08.lostLinks",
                arguments: [
                    .sensitive(SensitiveText(value: "Лист", sensitivity: .userName)), .integer(2), .literal("A2, A3"),
                ]), subjects: [.sheet(.part(sheet1))])
        let warning = try #require(OpeningWarning([other, lost], localizer: localizer, redaction: redaction))
        #expect(warning.title == "Книга может не открыться в Excel")
        #expect(
            warning.reasons == [
                "Лист Лист: формул со связью, которой нет в книге, – 2. "
                    + "Первые адреса: A2, A3."
            ])
        #expect(warning.note == localizer.string("problem.opening.note"))

        // names alone may go with an operation; a formula of a cell stays
        let name = Finding(
            code: FindingCode(rawValue: "A-08.lostLinks"), severity: .warning,
            message: LocalizedText(key: "finding.A-08.lostLinksInNames", arguments: [.integer(1)]), subjects: [])
        func note(_ findings: [Finding]) -> String? {
            OpeningWarning(findings, localizer: localizer, redaction: redaction)?.note
        }
        #expect(note([other, name]) == localizer.string("problem.opening.noteNames"))
        #expect(note([name, lost]) == warning.note)
        func advice(_ findings: [Finding]) -> String? {
            ProblemDigest(findings, localizer: localizer, redaction: redaction, describe: { _ in "" })
                .topics.first?.problems.first?.advice
        }
        #expect(advice([name]) == localizer.string("problem.A-08.lostLinks.adviceNames"))
        #expect(advice([name, lost]) == localizer.string("problem.A-08.lostLinks.advice"))
        #expect(ProblemTopic.allCases.first == .opening)
    }

    @Test func jsonNamesTheTopicOfAProblem() async throws {
        let findings = [finding("A-02.hiddenSheets", .info), finding("A-04.styleOverview", .info)]
        let report = try await report(findings)
        func rows(_ topics: FindingTopics?) throws -> [[String: Any]] {
            let data = try ReportExport.encode(report, redaction: testRedaction(.userJSON), topics: topics)
            let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require(root["findings"] as? [[String: Any]])
        }
        let with = try rows(ProblemCatalog.topics)
        #expect(with.map { $0["topic"] as? String } == ["sheets", nil])
        #expect(with.map { $0.keys.contains("topic") } == [true, false])
        #expect(try rows(nil).allSatisfy { Set($0.keys) == ["code", "severity", "message", "subjects"] })
    }

    @Test func aRangeOfCellsGoesThroughJSONAndSortsByItsSheet() throws {
        let ranges: [ObjectRef] = [
            .cellRange(sheet: .part(sheet2), ref: "A1"), .cellRange(sheet: .part(sheet1), ref: "B2"),
            .cellRange(sheet: .part(sheet1), ref: "A1:C3"), .cellRange(sheet: .tabIndex(0), ref: "A1"),
            .part(sheet2),
        ]
        #expect(
            ranges.sorted() == [ranges[4], ranges[2], ranges[1], ranges[0], ranges[3]])
        let data = try JSONEncoder().encode(ranges)
        #expect(try JSONDecoder().decode([ObjectRef].self, from: data) == ranges)
        let localizer = Localizer(language: .ru)
        #expect(localizer.cellRange(.tabIndex(1), "A1").contains("A1"))
    }
}
