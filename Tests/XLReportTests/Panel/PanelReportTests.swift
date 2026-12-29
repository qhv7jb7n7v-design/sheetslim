import Foundation
import Synchronization
import Testing

@testable import XLCore
@testable import XLModules
@testable import XLReport

private let fixed: Set<String> = ["NAME-001.broken", "NAME-001.ordinary", "RANGE-001", "STYLE-003"]

private func fixtures(_ folders: String...) throws -> [String] {
    try folders.flatMap { folder in
        try Fixtures.files(folder).filter { ["xlsx", "xlsm"].contains($0.pathExtension) }
            .map { "\(folder)/\($0.lastPathComponent)" }
    }
}

/// Every object of the tasks, so that two of them can be compared.
private func objects(_ tasks: HealTasks) -> [String] {
    tasks.names.map { "name \($0.sheet ?? "")!\($0.name)" } + tasks.styles.map { "style \($0)" }
        + tasks.rows.flatMap { task in (task.first...task.last).map { "row \(task.sheet)!\($0)" } }
}

@Suite struct PanelTreatmentTests {
    /// The lists hold under any set of ticks, an object is in one group, and the groups are called the same in any
    /// workbook: the pane compares two reports by them (review of H4).
    @Test(arguments: try fixtures("NAME-001", "MIXED-001", "STYLE-003", "RANGE-001", "LINK-001"))
    func everySetOfTicks(_ fixture: String) async throws {
        let book = try await PanelBook(fixture)
        let report = try await book.report()
        guard report.health.kind != .refused else {
            #expect(report.treatments.isEmpty && report.together == nil)
            return
        }
        let ids = report.treatments.map(\.id)
        #expect(Set(ids).count == ids.count && fixed.isSuperset(of: ids))
        let groups = report.treatments.map(\.tasks) + (report.together ?? []).map(\.tasks)
        let everything = groups.flatMap(objects)
        #expect(Set(everything).count == everything.count, "an object is in two groups")
        for group in groups { #expect(!group.isEmpty) }

        let lines = PanelLists.Line.allCases
        for mask in 0..<(1 << lines.count) {
            let ticked = lines.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
            let names = Set(ticked.map(\.id))
            // what the page takes from the report
            let chosen =
                report.treatments.filter { names.contains($0.id) }.flatMap { objects($0.tasks) }
                + (report.together ?? []).filter { names.isSuperset(of: $0.needs) }.flatMap { objects($0.tasks) }
            // what a write with this selection takes
            let planned = objects(try await book.list(Set(ticked.flatMap(\.operations))).tasks)
            let isWhole = report.together != nil || !report.onlyApp.contains { $0.contains("имена") }
            if isWhole { #expect(Set(chosen) == Set(planned), "\(names.sorted())") }
            #expect(Set(chosen).isSubset(of: planned), "\(names.sorted())")
        }
        for treatment in report.treatments {
            #expect(treatment.removed == Int64(objects(treatment.tasks).count) && treatment.before >= treatment.removed)
            #expect(treatment.isUndoable == treatment.tasks.styles.isEmpty)
        }
    }

    /// A name that a name of the other line mentions tells which ticks it takes.
    @Test func whatTakesTwoTicks() async throws {
        let report = try await PanelBook("NAME-001/pos_groups_left_holds.xlsx").report()
        let together = try #require(report.together?.first)
        #expect(together.needs == ["NAME-001.broken", "NAME-001.ordinary"] && report.together?.count == 1)
        #expect(!together.tasks.names.isEmpty && together.tasks.styles.isEmpty && together.tasks.rows.isEmpty)
    }

    /// The line is called the same when it has no broken names, only those of other workbooks.
    @Test func idWithoutBrokenNames() async throws {
        var found = 0
        for fixture in try fixtures("LINK-001", "NAME-001") {
            let book = try await PanelBook(fixture)
            let offered = Set(book.proposal.opportunities.map(\.id.rawValue))
            guard offered.contains("NAME-001.external"), !offered.contains("NAME-001.broken") else { continue }
            let names = try await book.report().treatments.filter { $0.tasks.names.count > 0 }.map(\.id)
            #expect(!names.contains("NAME-001.external"), "\(fixture)")
            if names.contains("NAME-001.broken") { found += 1 }
        }
        #expect(found > 0)
    }

    @Test func totalsCountWhatIsNeeded() async throws {
        let book = try await PanelBook("STYLE-003/pos_basic.xlsx")
        let report = try await book.report()
        let styles = try #require(report.totals.first { $0.kind == .styles })
        let treatment = try #require(report.treatments.first { $0.id == "STYLE-003" })
        #expect(styles.total == treatment.before && styles.needed == styles.total - treatment.removed)
    }

    @Test func otherOperationsAreNotOffered() async throws {
        let url = try #require(try Fixtures.files("LINK-001").first { $0.lastPathComponent.hasPrefix("pos_") })
        let book = try await PanelBook(url)
        #expect(book.proposal.opportunities.contains { $0.id.rawValue == "LINK-001" })
        #expect(try await book.report().treatments.allSatisfy { fixed.contains($0.id) })
    }
}

@Suite struct PanelHealthTests {
    private func book(_ fixture: String, _ edit: (inout [String: String]) -> Void) async throws -> PanelBook {
        let url = try await edited(fixture, edit)
        defer { try? FileManager.default.removeItem(at: url) }
        return try await PanelBook(url)
    }

    @Test(arguments: ReportLanguage.allCases)
    func lockedStructure(_ language: ReportLanguage) async throws {
        let report = try await book("NAME-001/pos_groups_all.xlsx") { parts in
            parts["xl/workbook.xml"] = parts["xl/workbook.xml"]?
                .replacing("<sheets>", with: #"<workbookProtection lockStructure="1"/><sheets>"#)
        }.report(language)
        #expect(report.health.kind == .refused && report.treatments.isEmpty && report.together == nil)
        #expect(report.health.title == Localizer(language: language).string("panel.health.protected"))
        #expect(report.totals.isEmpty)
    }

    /// The rows and the names of the sheet stay, those of the workbook go.
    @Test func protectedSheet() async throws {
        let fixture = "heal/link-0.xlsx"
        func own(_ report: PanelReport) -> Int {
            report.treatments.flatMap { $0.tasks.names.map(\.sheet) + $0.tasks.rows.map(\.sheet) }
                .count { $0 == "Данные" }
        }
        let free = try await PanelBook(fixture).report()
        #expect(own(free) > 0 && free.protectedSheets.isEmpty)
        let report = try await book(fixture) { parts in
            parts["xl/worksheets/sheet1.xml"] = parts["xl/worksheets/sheet1.xml"]?
                .replacing("</sheetData>", with: #"</sheetData><sheetProtection sheet="1"/>"#)
        }.report()
        #expect(own(report) == 0 && report.protectedSheets == ["Данные"] && report.health.kind == .canHeal)
        #expect(report.onlyApp == free.onlyApp)  // the line of the protected sheet tells of them
        #expect(report.totals.first == free.totals.first)
    }

    @Test func signedWorkbook() async throws {
        #expect(try await PanelBook("PKG-001/pos_signed.xlsx").proposal.confirmations.contains(.signedPackage))
        // the signed fixture has nothing to heal, so the lists of another one stand in
        let other = try await PanelBook("STYLE-003/pos_basic.xlsx")
        let proposal = PlanProposal(
            opportunities: other.proposal.opportunities, findings: other.proposal.findings, examples: [:], blockers: [],
            confirmations: [.signedPackage], defaultSelection: [], heuristic: other.proposal.heuristic,
            failedModules: [], problem: nil)
        let report = try await PanelReport.make(other.result, other.source, proposal, language: .ru)
        #expect(!report.treatments.isEmpty)
        let words = Localizer(language: .ru).string("panel.warning.signedPackage")
        for treatment in report.treatments { #expect(treatment.warnings.first == words) }
    }

    @Test func warningsOfNames() async throws {
        for (fixture, warning) in [
            ("NAME-001/neg_vba_names.xlsm", "vba"), ("NAME-001/neg_indirect.xlsx", "indirect"),
            ("STYLE-003/pos_macro_unreadable.xlsm", "vbaUnreadable"),
            ("STYLE-003/pos_macro_says_name.xlsm", "vbaStyles"),
        ] {
            let book = try await PanelBook(fixture)
            let report = try await book.report()
            let words = Localizer(language: .ru).string("panel.warning.\(warning)")
            let said = report.treatments.filter { $0.warnings.contains(words) }
            #expect(!said.isEmpty, "\(fixture): \(report.treatments.map(\.id))")
            // of macros nobody could read one thing is said, whatever line asks
            if warning == "vbaUnreadable" { #expect(Set(report.treatments.flatMap(\.warnings)) == [words]) }
            // names put together in a formula: only broken ones are offered
            if warning == "indirect" { #expect(!report.treatments.contains { $0.id == "NAME-001.ordinary" }) }
        }
    }

    /// The reasons why Excel may not open the workbook are in names, and a treatment takes them all.
    @Test func namesToBlame() async throws {
        for (fixture, line) in [
            ("A-09/pos_name_lo_address.xlsx", "NAME-001.broken"), ("A-09/pos_name_empty.xlsx", "NAME-001.ordinary"),
        ] {
            let report = try await PanelBook(fixture).report()
            #expect(report.opening == .namesToBlame && report.problems.isEmpty, "\(fixture)")
            #expect(report.treatments.contains { $0.id == line }, "\(fixture)")
            // the names stay: nothing is promised, and the reason is told
            let locked = try await book(fixture) { parts in
                parts["xl/workbook.xml"] = parts["xl/workbook.xml"]?
                    .replacing("<sheets>", with: #"<workbookProtection lockStructure="1"/><sheets>"#)
            }.report()
            #expect(locked.opening == .otherReasons && !locked.problems.isEmpty, "\(fixture)")
        }
    }

    @Test func missingOrFailedAnalyzerIsNotHealth() async throws {
        let healthy = try #require(try await healthyBook())
        for analyzer in ModuleCatalog.release01 {
            let left = ModuleCatalog.release01.filter { $0.id != analyzer.id }
            let report = try await PanelBook(healthy.url, analyzers: left).report()
            #expect(report.health.kind == .attention && !report.unchecked.isEmpty, "\(analyzer.id)")
        }
        for optimizer in ModuleCatalog.optimizers05 {
            let failed = PlanProposal(
                opportunities: healthy.proposal.opportunities, findings: healthy.proposal.findings, examples: [:],
                blockers: [], confirmations: [], defaultSelection: [], heuristic: healthy.proposal.heuristic,
                failedModules: [optimizer.id], problem: nil)
            let report = try await PanelReport.make(healthy.result, healthy.source, failed, language: .ru)
            #expect(report.health.kind == .attention && report.unchecked.count == 1, "\(optimizer.id)")
        }
    }

    private func healthyBook() async throws -> PanelBook? {
        for fixture in try fixtures("STYLE-003", "NAME-001") {
            let book = try await PanelBook(fixture)
            if try await book.report().health.kind == .healthy { return book }
        }
        return nil
    }

    @Test func noListIsNoHealth() async throws {
        let healthy = try #require(try await healthyBook())
        for blocker in [WriteBlocker.localHeaderMismatch, .brokenRelationship] {
            let blocked = PlanProposal(
                opportunities: [], findings: [], examples: [:], blockers: [blocker], confirmations: [],
                defaultSelection: [], heuristic: healthy.proposal.heuristic, failedModules: [], problem: nil)
            let report = try await PanelReport.make(healthy.result, healthy.source, blocked, language: .ru)
            #expect(report.health.kind == .refused && !report.unchecked.isEmpty && report.treatments.isEmpty)
        }
    }

    /// The pane ends a core that says nothing: the reading for the list is heard as well as the one of the analyzers.
    @Test func whoListensHearsEveryReading() async throws {
        let url = Fixtures.url("NAME-001/pos_groups_all.xlsx")
        let heard = Mutex(0)
        let result = try await AnalysisRunner(
            analyzers: ModuleCatalog.release01, limits: ReadLimits(), log: QuietLog(),
            onRead: { heard.withLock { $0 += 1 } }
        ).run(url)
        let analyzed = heard.withLock { $0 }
        #expect(analyzed > 0)
        let source = try #require(result.preflight)
        let proposal = await OptimizationSession(
            preflight: source, optimizers: ModuleCatalog.optimizers05, sourceURL: url
        ).proposals()
        let proposed = heard.withLock { $0 }
        let lists = try await PanelLists(proposal, source)
        #expect(!lists.all.tasks.names.isEmpty)
        #expect(heard.withLock { $0 } > proposed)
    }

    @Test func cancelledIsNoReport() async throws {
        let book = try await PanelBook("NAME-001/pos_groups_all.xlsx")
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await PanelReport.make(book.result, file: book.url, language: .ru)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test(arguments: ReportLanguage.allCases)
    func rejectedFiles(_ language: ReportLanguage) async throws {
        var texts: Set<String> = []
        for url in try Fixtures.files("F-01") {
            let result = try await AnalysisRunner(
                analyzers: ModuleCatalog.release01, limits: ReadLimits(), log: QuietLog()
            ).run(url)
            guard result.preflight?.context == nil else { continue }
            let report = try await PanelReport.make(result, file: url, language: language)
            #expect(report.health.kind == .refused && !report.unchecked.isEmpty && report.opening != .fine)
            expectClean(report.words, language, url.lastPathComponent)
            texts.insert(report.health.text)
        }
        #expect(texts.count >= 4)
        let absent = Fixtures.url("F-01/nothing-here.xlsx")
        let result = try await AnalysisRunner(analyzers: [], limits: ReadLimits(), log: QuietLog()).run(absent)
        let report = try await PanelReport.make(result, file: absent, language: language)
        #expect(report.health.text == Localizer(language: language).string("panel.rejected.io"))
    }

    /// Words, places and the promises of the kinds, on everything the analyzers have fixtures for.
    @Test(arguments: ["A-01", "A-02", "A-03", "A-04", "A-08", "A-09", "GSHEET-001", "RANGE-003", "O-06", "heal"])
    func everyFixtureIsClean(_ folder: String) async throws {
        for fixture in try fixtures(folder) {
            let book = try await PanelBook(fixture)
            guard book.source.context != nil else { continue }
            for language in ReportLanguage.allCases {
                let report = try await book.report(language)
                expectClean(report.words, language, fixture)
                switch report.health.kind {
                case .healthy:
                    #expect(
                        report.treatments.isEmpty && report.problems.isEmpty && report.links.isEmpty
                            && report.unchecked.isEmpty && report.onlyApp.isEmpty && report.opening == .fine)
                case .canHeal: #expect(!report.treatments.isEmpty)
                case .attention:
                    #expect(!(report.problems.isEmpty && report.links.isEmpty && report.unchecked.isEmpty))
                case .onlyApp: #expect(!report.onlyApp.isEmpty && report.unchecked.isEmpty)
                case .refused: #expect(report.treatments.isEmpty && !report.health.text.isEmpty)
                }
                let titles = (book.source.context?.sheets.entries ?? []).compactMap { entry -> String? in
                    guard case .value(let name) = entry.name else { return nil }
                    return name.value
                }
                for place in report.problems.flatMap(\.places) + report.links.flatMap(\.places) {
                    #expect(place.sheet.map(titles.contains) == true, "\(fixture): \(place.text)")
                    #expect(place.address.map(PanelPlaces.isAddress) != false)
                    #expect(!place.text.contains("/xl/"))
                }
                for problem in report.problems {
                    #expect(problem.places.count <= PanelLimits.places && problem.morePlaces >= 0)
                    #expect(problem.title != Localizer(language: language).string("panel.noted.title"), "\(fixture)")
                }
            }
        }
    }

    @Test(arguments: [
        "NAME-001/pos_groups_left_holds.xlsx", "STYLE-003/pos_macro_unreadable.xlsm", "MIXED-001/pos_two_modules.xlsx",
        "RANGE-001/pos_tail_rows.xlsx", "heal/link-0.xlsx",
    ])
    func golden(_ fixture: String) async throws {
        let book = try await PanelBook(fixture)
        let name = (fixture as NSString).lastPathComponent
        for language in ReportLanguage.allCases {
            try expectGolden(try panelJSON(try await book.report(language)), "panel/\(name).\(language.rawValue).json")
        }
    }
}

@Suite struct PanelProblemTests {
    private func problems(_ findings: [Finding], _ healing: PanelProblems.Healing = .init()) -> PanelProblems {
        let sheet = SheetEntry(
            index: 0, name: .value(SensitiveText(value: "План", sensitivity: .userName)), sheetId: .absent,
            relationshipId: "rId1", part: part, kind: .worksheet, state: .value(.hidden))
        let localizer = Localizer(language: .ru)
        return PanelProblems(
            findings, modules: [], failed: [],
            places: PanelPlaces(SheetDirectory(source: .workbookXML, orderKnown: true, entries: [sheet]), localizer),
            healing: healing, localizer: localizer)
    }

    private let part = PartName(rawValue: "/xl/worksheets/sheet1.xml")

    private func broken(_ count: Int64, _ addresses: String) -> Finding {
        Finding(
            code: FindingCode(rawValue: "A-08.brokenReferences"), severity: .warning,
            message: LocalizedText(
                key: "finding.A-08.brokenReferences",
                arguments: [.part(part), .integer(count), .literal(addresses)]), subjects: [.sheet(.part(part))])
    }

    @Test func placesAndTheRest() throws {
        let problem = try #require(problems([broken(12, "B7, D14")]).problems.first)
        #expect(
            problem.places == [
                Place(text: "План, B7", sheet: "План", address: "B7", visibility: .hidden),
                Place(text: "План, D14", sheet: "План", address: "D14", visibility: .hidden),
            ])
        #expect(problem.morePlaces == 10 && problem.advice != nil)
        let many = try #require(problems((0..<150).map { _ in broken(1, "B7") }).problems.first)
        #expect(many.places.count == PanelLimits.places && many.morePlaces == 50)
    }

    @Test func namesWithoutALineHaveNoNextStep() throws {
        let finding = Finding(
            code: FindingCode(rawValue: "A-02.definedNamesWithRefError"), severity: .warning,
            message: LocalizedText(key: "finding.A-02.definedNamesWithRefError", arguments: [.integer(3)]))
        #expect(try #require(problems([finding]).problems.first).advice == nil)
        #expect(try #require(problems([finding], .init(names: true)).problems.first).advice != nil)
        #expect(problems([finding], .init(names: true, allBrokenNames: true)).problems.isEmpty)
    }

    @Test func stylesAreToldOnce() throws {
        let finding = Finding(
            code: FindingCode(rawValue: "A-04.unusedNamedStyles"), severity: .warning,
            message: LocalizedText(key: "finding.A-04.unusedNamedStyles", arguments: [.integer(5_000)]))
        #expect(problems([finding], .init(styles: true)).problems.isEmpty)
        let alone = try #require(problems([finding]).problems.first)
        #expect(alone.advice == nil && alone.why != nil)
    }

    /// A code nobody has thought of: not lost, and never shown as a key.
    @Test func unknownCodes() throws {
        func finding(_ code: String, _ severity: Severity) -> Finding {
            Finding(
                code: FindingCode(rawValue: code), severity: severity, message: LocalizedText(key: "finding.\(code)"))
        }
        let found = problems([finding("Z-01.strange", .warning), finding("Z-02.sheetUnreadable", .info)])
        #expect(found.problems.map(\.title) == [Localizer(language: .ru).string("panel.noted.title")])
        let words = Localizer(language: .ru).string("panel.unchecked.F-03.relationshipPartUnreadable")
        #expect(found.unchecked.contains(words))
    }

    @Test(arguments: [
        ("B7", true), ("XFD1048576", true), ("B7:C9", true), ("C:D", true), ("201:500", true), ("C", false),
        ("5", false),
        ("XFE1", false), ("A0", false), ("A1048577", false), ("B7:D", false), ("LOG10X", false), ("", false),
        (":", false),
        ("a1", false), ("#REF!", false),
    ])
    func addresses(_ text: String, _ isAddress: Bool) { #expect(PanelPlaces.isAddress(text) == isAddress) }

    @Test(arguments: [
        ("file:///C:\\Users\\me\\Курсы%202019.xlsx", "Курсы 2019.xlsx"), ("План%231.xlsx", "План#1.xlsx"),
        ("https://host/a/b/План.xlsx?web=1#x", "План.xlsx"), ("../Книга.xlsx", "Книга.xlsx"),
        ("100%.xlsx", "100%.xlsx"),
        ("a%2Fb.xlsx", "b.xlsx"), ("/", nil), ("", nil),
    ])
    func bookNames(_ address: String, _ name: String?) { #expect(PanelPlaces.bookName(address) == name) }
}

@Suite struct PanelWordsTests {
    /// Every finding has a place in the pane: words, the list of what was not read, or the list of silent ones.
    @Test func everyFindingIsPlaced() {
        let keys = GeneratedStrings.ru.keys.filter { $0.hasPrefix("finding.") }.map { String($0.dropFirst(8)) }
        #expect(keys.count > 150)
        for language in ReportLanguage.allCases {
            let localizer = Localizer(language: language)
            for key in keys {
                let module = String(key.prefix { $0 != "." })
                if PanelCodes.silentModules.contains(module) { continue }
                // some texts are forms of one code: `brokenRelationshipOfProperties`
                let code = key.indices.reversed().lazy.map { String(key[...$0]) }.first {
                    PanelCodes.silent.contains($0) || localizer.hasText(for: "panel.unchecked.\($0)")
                        || localizer.hasText(for: "panel.problem.\($0).title")
                }
                let forms = ["GSHEET-001.googleFunctions", "GSHEET-001.unknownInPlaces"]
                #expect(code != nil || forms.contains(key), "\(key)")
                guard let code else { continue }
                if case .problem = PanelCodes.role(of: code, localizer) {
                    #expect(localizer.hasText(for: "panel.problem.\(code).title"), "\(key)")
                }
                if PanelCodes.looksUnread(key), !PanelCodes.silent.contains(code) {
                    #expect(PanelCodes.role(of: key, localizer) != .problem, "\(key)")
                }
            }
        }
    }

    /// `Tools/strings.py` checks the words with the same two lists.
    @Test func silentListIsThatOfTheTool() throws {
        let tool = try String(
            contentsOf: Fixtures.root.deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "Tools/strings.py"), encoding: .utf8)
        func list(_ start: String, _ end: String) throws -> Set<String> {
            let from = try #require(tool.range(of: start))
            let to = try #require(tool.range(of: end, range: from.upperBound..<tool.endIndex))
            return Set(
                tool[from.upperBound..<to.lowerBound].matches(of: /[A-Z]+-\d+(\.\w+)?|moduleFailed/).map {
                    String($0.output.0)
                })
        }
        #expect(try list("PANEL_SILENT = frozenset(", ".split()") == PanelCodes.silent)
        #expect(try list("PANEL_SILENT_MODULES = frozenset(", ")") == PanelCodes.silentModules)
    }

    @Test(arguments: ReportLanguage.allCases)
    func everyCaseHasWords(_ language: ReportLanguage) {
        let localizer = Localizer(language: language)
        for warning in BookWarning.allCases {
            #expect(localizer.hasText(for: "panel.warning.\(warning.rawValue)"), "\(warning)")
        }
        for module in ModuleCatalog.release01.map(\.id) + ModuleCatalog.optimizers05.map(\.id) {
            #expect(localizer.hasText(for: "panel.unchecked.module.\(module.rawValue)"), "\(module)")
        }
        let words = GeneratedPanelStrings.ru.keys.filter { $0.hasPrefix("panel.") }
        #expect(Set(words) == Set(GeneratedPanelStrings.en.keys))
    }
}
