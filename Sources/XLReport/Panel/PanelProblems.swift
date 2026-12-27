import XLCore
import XLModules

/// What only the person can correct or look at, and what was not read.
struct PanelProblems {
    /// What the pane removes: findings about it would tell the same twice.
    struct Healing {
        var names = false
        /// Every name with `#REF!` goes with the first line.
        var allBrokenNames = false
        var styles = false
        /// The reasons why Excel may not open the workbook go with the names.
        var opening = false
    }

    private(set) var problems: [Problem] = []
    private(set) var links: [Link] = []
    private(set) var moreLinks = 0
    private(set) var unchecked: [String] = []

    private let localizer: Localizer
    private let places: PanelPlaces
    private let healing: Healing

    init(
        _ findings: [Finding], modules: [ModuleResult], failed: [ModuleID], places: PanelPlaces, healing: Healing,
        localizer: Localizer
    ) {
        self.localizer = localizer
        self.places = places
        self.healing = healing
        addUnchecked(findings, modules, failed)
        let linksTellAll = addLinks(modules)
        addProblems(findings.filter { isShown($0, linksTellAll: linksTellAll) })
    }

    // MARK: not checked

    private mutating func addUnchecked(_ findings: [Finding], _ modules: [ModuleResult], _ failed: [ModuleID]) {
        var words: [String] = []
        for finding in findings {
            if case .unread(let what) = PanelCodes.role(of: finding.code.rawValue, localizer) { words.append(what) }
        }
        // an analyzer nobody ran looked at nothing
        let done = Set(modules.filter { $0.status == .completed && $0.report != nil }.map(\.module))
        var silent = Set(ModuleCatalog.release01.map(\.id)).union(modules.map(\.module)).subtracting(done)
        silent.formUnion(failed)
        for module in modules where (module.report as? OpeningReport)?.isPartial == true {
            silent.insert(module.module)
        }
        words += silent.sorted().map { PanelCodes.moduleWords($0.rawValue, localizer) }
        var seen: Set<String> = []
        unchecked = words.filter { seen.insert($0).inserted }
    }

    // MARK: links

    /// - Returns: whether the list tells all of `A-08.externalFormulas`.
    private mutating func addLinks(_ modules: [ModuleResult]) -> Bool {
        guard let formulas = modules.lazy.compactMap({ $0.report as? FormulaReport }).first,
            let report = modules.lazy.compactMap({ $0.report as? LinkReport }).first
        else { return false }
        let entries = Dictionary(
            report.links.compactMap { link in link.number.map { ($0, link) } }, uniquingKeysWith: { first, _ in first })
        let used = formulas.links.filter { $0.cells > 0 }
        // which cell takes from which workbook the report does not say, so with several there is nothing to point at
        let isAlone = used.count == 1 && formulas.total(.linkByPath).cells == 0
        var cells: [Place] = []
        if isAlone {
            for sheet in formulas.sheets {
                for kind in sheet.kinds where kind.kind == .link || kind.kind == .linkName {
                    cells += kind.first.compactMap { places.place(.part(sheet.part), $0) }
                }
            }
        }
        let shown = Array(cells.prefix(PanelLimits.places))
        links = used.prefix(PanelLimits.links).map { link in
            var name: String?
            if let number = Int(exactly: link.number), case .value(let address) = entries[number]?.address {
                name = PanelPlaces.bookName(address.value)
            }
            return Link(
                book: name ?? localizer.string("panel.link.unknown"), formulas: Int64(link.cells), places: shown,
                morePlaces: max(0, Int64(link.cells) - Int64(shown.count)))
        }
        moreLinks = used.count - links.count
        return isAlone
    }

    // MARK: problems

    private func isShown(_ finding: Finding, linksTellAll: Bool) -> Bool {
        let code = finding.code.rawValue
        guard PanelCodes.role(of: code, localizer) == .problem, let topic = ProblemCatalog.topic(of: finding) else {
            return false
        }
        if topic == .opening { return !(healing.opening && ProblemCatalog.isInNames(finding)) }
        switch code {
        case "A-02.definedNamesWithRefError": return !healing.allBrokenNames
        case _ where Self.aboutStyles.contains(code): return finding.severity > .info && !healing.styles
        // a warning of the line with the names, when there is one
        case "A-06.indirect": return !healing.names
        case "A-08.externalFormulas": return !linksTellAll
        // links no cell uses: a chart, a rule or a name does
        case "A-02.externalLinksPresent": return links.isEmpty
        default: return finding.severity > .info || PanelCodes.notes.contains(code)
        }
    }

    /// What the line with the styles answers for.
    private static let aboutStyles: Set<String> = [
        "A-02.manyCustomCellStyles", "A-04.heavyStyles", "A-04.unusedNamedStyles",
    ]

    private mutating func addProblems(_ findings: [Finding]) {
        struct Group: Hashable {
            let code: String
            let isMinor: Bool
        }
        let order = Dictionary(
            ProblemTopic.allCases.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        func rank(_ findings: [Finding]) -> Int {
            findings.compactMap { ProblemCatalog.topic(of: $0).flatMap { order[$0] } }.min() ?? order.count
        }
        let groups = Dictionary(grouping: findings) {
            Group(code: $0.code.rawValue, isMinor: ProblemCatalog.isMinor($0))
        }
        problems =
            groups.map { (rank: rank($1), group: $0, findings: $1.inReportOrder) }
            .sorted {
                ($0.rank, $0.group.code, $0.group.isMinor ? 1 : 0) < ($1.rank, $1.group.code, $1.group.isMinor ? 1 : 0)
            }
            .map { problem($0.group.code, isMinor: $0.group.isMinor, $0.findings) }
    }

    private func problem(_ code: String, isMinor: Bool, _ findings: [Finding]) -> Problem {
        let form = isMinor ? "Minor" : ""
        guard let title = words(code, "title" + form) else {
            // a code without words: a test keeps such ones out
            return Problem(
                title: localizer.string("panel.noted.title"), why: localizer.string("panel.noted.why"), advice: nil,
                places: [], morePlaces: 0)
        }
        let isInNames = findings.allSatisfy(ProblemCatalog.isInNames)
        var advice = words(code, "advice" + form)
        if isInNames { advice = words(code, "adviceNames") ?? advice }
        // this advice sends to the next step, and there is no such line
        if !healing.names, isInNames || code == "A-02.definedNamesWithRefError" { advice = nil }
        if !healing.styles, Self.aboutStyles.contains(code) { advice = nil }

        var found: [Place] = []
        var more: Int64 = 0
        for finding in findings {
            let (some, rest) = places.places(of: finding)
            found += some
            more += rest
        }
        let shown = Array(found.prefix(PanelLimits.places))
        return Problem(
            title: title, why: words(code, "why" + form), advice: advice, places: shown,
            morePlaces: more + Int64(found.count - shown.count))
    }

    /// The words of the pane, else those of the app.
    private func words(_ code: String, _ form: String) -> String? {
        ["panel.problem.\(code).\(form)", "problem.\(code).\(form)"].first(where: localizer.hasText)
            .map { localizer.string($0) }
    }
}
