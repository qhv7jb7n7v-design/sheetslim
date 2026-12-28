import XLCore
import XLModules

#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

extension PanelReport {
    /// The answer to `panel`. A workbook that cannot be read is an answer too: `refused`, with the reason.
    ///
    /// - Parameters:
    ///   - result: of all analyzers (`ModuleCatalog.release01`); one that is missing counts as not checked.
    ///   - file: the one `result` was made from.
    /// - Throws: only when the task was cancelled: a half of a check is no report.
    public static func make(
        _ result: AnalysisResult, file: URL, language: ReportLanguage
    ) async throws(CancellationError) -> PanelReport {
        guard let source = result.preflight, source.policy.canAnalyze, source.context != nil else {
            return rejected(result.snapshot, Localizer(language: language))
        }
        let session = OptimizationSession(preflight: source, optimizers: ModuleCatalog.optimizers05, sourceURL: file)
        let proposal = await session.proposals()
        // an optimizer that was cancelled looks like one that failed
        if Task.isCancelled { throw CancellationError() }
        return try await make(result, source, proposal, language: language)
    }

    /// With the proposal of `ModuleCatalog.optimizers05`.
    static func make(
        _ result: AnalysisResult, _ source: PreflightResult, _ proposal: PlanProposal, language: ReportLanguage
    ) async throws(CancellationError) -> PanelReport {
        let lists: Result<PanelLists, HealListError>
        do {
            lists = .success(try await PanelLists(proposal, source))
        } catch {
            switch error {
            case .cancelled: throw CancellationError()
            case .noList(let reason): lists = .failure(reason)
            }
        }
        if Task.isCancelled { throw CancellationError() }
        return PanelReportMaker(result, source, proposal, lists, Localizer(language: language)).report()
    }

    private static func rejected(_ snapshot: WorkbookSnapshot, _ localizer: Localizer) -> PanelReport {
        let reason = snapshot.format.diagnostics.first { $0.key == "reason" }?.value
        let word: String =
            switch snapshot.policy.displayVerdict {
            // a failure of the disk is not a property of the file
            case _ where reason?.hasPrefix("io.") == true: "io"
            case .encrypted: "encrypted"
            case .legacyXls: "legacyXls"
            case .notSpreadsheet: "notSpreadsheet"
            case .corrupted: "corrupted"
            case .unsupported, .supported, .packageOnly, .analysisOnly: "unsupported"
            }
        return PanelReport(
            schema: schemaVersion,
            health: Health(
                kind: .refused, title: localizer.string("panel.refused.title"),
                text: localizer.string("panel.rejected.\(word)")),
            totals: [], links: [], moreLinks: nil, protectedSheets: [], onlyApp: [], problems: [],
            unchecked: [localizer.string("panel.wholeBook")], treatments: [], together: nil, opening: .otherReasons)
    }
}

private struct PanelReportMaker {
    private let result: AnalysisResult
    private let source: PreflightResult
    private let proposal: PlanProposal
    private let lists: PanelLists?
    private let refusal: HealListError?
    private let localizer: Localizer
    private let findings: [Finding]
    private let modules: [ModuleResult]
    private let simple: SimplePlan

    init(
        _ result: AnalysisResult, _ source: PreflightResult, _ proposal: PlanProposal,
        _ lists: Result<PanelLists, HealListError>, _ localizer: Localizer
    ) {
        self.result = result
        self.source = source
        self.proposal = proposal
        switch lists {
        case .success(let lists): (self.lists, refusal) = (lists, nil)
        case .failure(let error): (self.lists, refusal) = (nil, error)
        }
        self.localizer = localizer
        modules = result.snapshot.modules
        findings = result.snapshot.preflightFindings + modules.flatMap(\.findings) + proposal.findings
        simple = SimpleQuestions.plan(
            proposal: proposal, selection: [], separate: [:], sourceSize: result.file.size, opening: findings,
            isOpeningChecked: OpeningWarning.isChecked(modules))
    }

    private func report<Report: AnalyzerReport>(_ type: Report.Type) -> Report? {
        modules.lazy.compactMap { $0.report as? Report }.first
    }

    func report() -> PanelReport {
        let isLocked = lists?.all.protection.isStructureLocked == true
        let offered = lists.map(offered) ?? []
        let lines = Set(offered.map(\.line))
        let together = lists.flatMap { self.together($0, lines) }
        let opening = opening(lines)
        let found = PanelProblems(
            findings, modules: modules, failed: proposal.failedModules,
            places: PanelPlaces(source.context?.sheets, localizer), healing: healing(lines, opening),
            localizer: localizer)
        var unchecked = found.unchecked
        // a list that could not be made is not an empty list
        if refusal != nil, unchecked.isEmpty { unchecked = [localizer.string("panel.wholeBook")] }
        // a copy the app could make is not offered as a way around the protection
        let onlyApp = appOperations() + (isLocked ? [] : leftOut(lines))

        let health: Health =
            if let refusal {
                health(.refused, "panel.refused.title", "panel.refused.\(Self.word(refusal))")
            } else if isLocked {
                health(.refused, "panel.health.protected", "panel.health.protectedText")
            } else if !offered.isEmpty {
                health(.canHeal, "panel.health.title", "panel.health.text")
            } else if !found.problems.isEmpty || !found.links.isEmpty {
                health(.attention, "panel.health.look", "panel.health.lookText")
            } else if !unchecked.isEmpty || opening != .fine {
                health(.attention, "panel.health.unread", "panel.health.unreadText")
            } else if !onlyApp.isEmpty {
                health(.onlyApp, "panel.health.program", "panel.health.programText")
            } else {
                health(.healthy, "panel.health.good", "panel.health.goodText")
            }
        return PanelReport(
            schema: PanelReport.schemaVersion, health: health, totals: totals(isLocked: isLocked), links: found.links,
            moreLinks: found.moreLinks > 0 ? found.moreLinks : nil,
            protectedSheets: lists?.all.protection.sheets.compactMap(\.title).filter { !$0.isEmpty } ?? [],
            onlyApp: onlyApp, problems: found.problems, unchecked: unchecked, treatments: offered.map(\.treatment),
            together: together.map { [$0] }, opening: opening)
    }

    private func health(_ kind: Health.Kind, _ title: String, _ text: String) -> Health {
        Health(kind: kind, title: localizer.string(title), text: localizer.string(text))
    }

    private static func word(_ error: HealListError) -> String {
        switch error {
        case .unsupportedPlan: "unsupportedPlan"
        case .unreadable, .cancelled: "unreadable"  // a cancelled one is thrown, it does not come here
        case .countsDiffer: "countsDiffer"
        case .stylesInUse: "stylesInUse"
        }
    }

    // MARK: treatments

    private func offered(_ lists: PanelLists) -> [(line: PanelLists.Line, treatment: Treatment)] {
        PanelLists.Line.allCases.compactMap { line in
            guard let tasks = lists.tasks[line], !tasks.isEmpty, Self.fits(tasks) else { return nil }
            let (title, before): (String, Int64?) =
                switch line {
                case .names: ("panel.choose.names", names)
                case .plain: ("panel.choose.plain", names)
                case .rows: ("panel.choose.rows", tasks.rowCount + Int64(lists.all.leftOut.rows))
                case .styles: ("panel.choose.styles", styles)
                }
            let ids = Set(line.operations.map(OpportunityID.init(rawValue:)))
            return (
                line,
                Treatment(
                    id: line.id, title: localizer.string(title, [.integer(tasks.count)]), warnings: warnings(line),
                    isTickedByDefault: !ids.isDisjoint(with: proposal.defaultSelection),
                    before: max(before ?? 0, tasks.count), removed: tasks.count, isUndoable: line != .styles,
                    tasks: tasks)
            )
        }
    }

    /// Without either line there is no tick to need: `leftOut` counts such names.
    private func together(_ lists: PanelLists, _ lines: Set<PanelLists.Line>) -> Together? {
        let tasks = HealTasks(names: lists.together)
        guard !tasks.isEmpty, Self.fits(tasks), !lines.isDisjoint(with: [.names, .plain]) else { return nil }
        return Together(needs: [PanelLists.Line.names.id, PanelLists.Line.plain.id], tasks: tasks)
    }

    private static func fits(_ tasks: HealTasks) -> Bool {
        tasks.names.count <= PanelLimits.names && tasks.styles.count <= PanelLimits.styles
            && tasks.rows.count <= PanelLimits.rowTasks
    }

    private func warnings(_ line: PanelLists.Line) -> [String] {
        var words = proposal.confirmations.contains(.signedPackage) ? ["signedPackage"] : []
        let codes = Set(proposal.findings.map(\.code.rawValue))
        func has(_ module: String, _ warning: BookWarning) -> Bool { codes.contains("\(module).\(warning.rawValue)") }
        // Nobody knows what such macros need: this is said instead of what a macro may do, and for names and styles alike.
        let isUnread = has("NAME-001", .vbaUnreadable) || has("STYLE-003", .vbaUnreadable)
        let unread = isUnread ? [BookWarning.vbaUnreadable.rawValue] : []
        switch line {
        case .names, .plain:
            words += unread
            words += BookWarning.allCases.filter {
                $0 != .vbaUnreadable && !(isUnread && $0 == .vba) && has("NAME-001", $0)
            }.map(\.rawValue)
        case .styles: words += isUnread ? unread : has("STYLE-003", .vba) ? ["vbaStyles"] : []
        case .rows: break
        }
        return words.map { localizer.string("panel.warning.\($0)") }
    }

    // MARK: the rest

    private var names: Int64? { report(NameReport.self)?.total.map(Int64.init) }
    private var styles: Int64? { (report(StyleReport.self)?.namedStyles?.total).map(Int64.init) }

    /// Whether one treatment takes away all reasons why Excel may not open the workbook is what the simple view of the
    /// app proves for its questions; the lists of the pane may be shorter, then nothing is promised.
    private func opening(_ lines: Set<PanelLists.Line>) -> Opening {
        guard findings.contains(where: { ProblemCatalog.topic(of: $0) == .opening }) else { return .fine }
        guard let lists, lists.all.leftOut.names == 0 else { return .otherReasons }
        let isFixed = simple.questions.contains {
            $0.fixesOpening
                && ($0.kind == .names && lines.contains(.names) || $0.kind == .plainNames && lines.contains(.plain))
        }
        return isFixed ? .namesToBlame : .otherReasons
    }

    private func healing(_ lines: Set<PanelLists.Line>, _ opening: Opening) -> PanelProblems.Healing {
        var broken: Int64 = 0
        for finding in findings where finding.code.rawValue == "A-02.definedNamesWithRefError" {
            if case .integer(let count) = finding.message.arguments.first { broken = max(broken, count) }
        }
        let going = lists.map { $0.all.leftOut.names == 0 ? Int64($0.brokenNames) : 0 } ?? 0
        return PanelProblems.Healing(
            names: lines.contains(.names), allBrokenNames: lines.contains(.names) && going >= broken,
            styles: lines.contains(.styles),
            opening: opening == .namesToBlame)
    }

    /// Unused is everything the operations would take, wherever it is done.
    private func totals(isLocked: Bool) -> [Total] {
        guard let lists, !isLocked else { return [] }
        let (tasks, left) = (lists.all.tasks, lists.all.leftOut)
        func total(_ kind: Total.Kind, _ count: Int64?, _ unused: Int) -> Total? {
            count.map { Total(kind: kind, total: $0, needed: max(0, $0 - Int64(unused))) }
        }
        return [
            total(.names, names, tasks.names.count + left.names),
            total(.styles, styles, tasks.styles.count + left.styles),
        ].compactMap(\.self)
    }

    /// Only what is worth a question in the simple view of the app: nearly every file can be packed by a few bytes, and
    /// then no workbook would ever be healthy.
    private func appOperations() -> [String] {
        var titles: [String] = []
        let packed = proposal.opportunities.first { $0.id.rawValue == "PKG-001" }?.heuristic?.bytes ?? 0
        if SimpleQuestions.Threshold.standard.isWorthAsking(saved: packed, sourceSize: result.file.size) {
            titles.append("ui.optimize.op.pkg001.title")
        }
        let kinds = Set(simple.questions.map(\.kind))
        if kinds.contains(.rules) { titles.append("ui.optimize.op.range003.title") }
        if kinds.contains(.styleMerge) { titles.append("ui.optimize.op.style002.title") }
        if kinds.contains(.printer) { titles.append("ui.optimize.op.meta001PrinterSettings.title") }
        return titles.map { localizer.string($0) }
    }

    /// What is not needed and the pane does not take, protected sheets apart: they have a line of their own.
    private func leftOut(_ lines: Set<PanelLists.Line>) -> [String] {
        guard let lists else { return [] }
        let left = lists.unreachable
        func tooMany(_ line: PanelLists.Line) -> Int64 {
            lists.tasks[line].map { Self.fits($0) ? 0 : $0.count } ?? 0
        }
        let held = lines.isDisjoint(with: [.names, .plain]) ? Int64(lists.together.count) : 0
        let counts: [(String, Int64)] = [
            ("panel.app.names", Int64(left.names) + tooMany(.names) + tooMany(.plain) + held),
            ("panel.app.styles", Int64(left.styles) + tooMany(.styles)),
            ("panel.app.rows", Int64(left.rows) + tooMany(.rows)),
        ]
        return counts.filter { $0.1 > 0 }.map { localizer.string($0.0, [.integer($0.1)]) }
    }
}
