import XLCore
import XLModules

/// What a workbook no longer has, in things and not in bytes. The numbers are those of the plan: before the work they
/// are what is going to go, after a write what went, for Execution stops when it cuts another number of them, and the
/// check before the commit counts again.
public struct Cleanup: Sendable, Equatable {
    /// In the order of the screen.
    public enum Kind: String, Sendable, CaseIterable {
        case cells, styles, names, links, rules, rows, columns, printer, thumbnail, calcChain
    }

    public struct Item: Sendable, Equatable {
        public let kind: Kind
        /// What went. Bytes for `.calcChain`: it is one thing, and its size is what it is removed for.
        public let removed: Int64
        /// How many there were in the workbook; nil when nobody counted them.
        public let before: Int64?

        public init(kind: Kind, removed: Int64, before: Int64?) {
            self.kind = kind
            self.removed = removed
            self.before = before
        }
    }

    public let items: [Item]
    /// What the denser packing saved; 0 or less: nothing to say.
    public let packed: Int64

    public init(items: [Item], packed: Int64) {
        self.items = items
        self.packed = packed
    }

    /// Of a written copy.
    public init(
        _ report: ExecutionReport, of offered: [OptimizationOpportunity], sheets: [RangeSheet], findings: [Finding]
    ) {
        self.init(
            of: offered, selected: Set(report.selected), savings: report.savings, sheets: sheets, findings: findings)
    }

    /// Of a plan: nothing has to be written.
    /// - Parameters:
    ///   - selected: which of `offered` are taken; what goes depends on what is taken together.
    ///   - savings: of a write or a dry run (`SavingsEstimate.savings`). Only what is counted in bytes needs them,
    ///     `.calcChain` and `packed`: without them neither is there.
    ///   - sheets: what the analysis counted.
    ///   - findings: those of the plan, which name what had to stay.
    public init(
        of offered: [OptimizationOpportunity], selected: Set<OpportunityID>, savings: [OpportunitySaving] = [],
        sheets: [RangeSheet], findings: [Finding]
    ) {
        let done = offered.filter { selected.contains($0.id) }
        var numbers: [Kind: Int64] = [:]
        var totals: [Kind: Int64] = [
            .cells: sheets.reduce(0) { $0 + ($1.tail?.emptyCells ?? 0) },
            .rows: sheets.reduce(0) { $0 + ($1.tail?.formattedRows ?? 0) },
            .columns: sheets.reduce(0) { $0 + Int64($1.tail?.formattedColumns ?? 0) },
            .rules: sheets.reduce(0) { $0 + Int64($1.rules?.total ?? 0) },
        ]
        func saved(_ id: String) -> Int64 { savings.first { $0.id.rawValue == id }?.bytes ?? 0 }

        let withUnused = OptimizationCounts.unusedIsSelected(offered, selected)
        for operation in done {
            for change in operation.changeSet.changes {
                if case .editSheet(let edit) = change.action, let cells = edit.cells {
                    numbers[.cells, default: 0] += cells.expected.cells
                }
            }
            for removed in OptimizationCounts.removed(by: operation, withUnused: withUnused) {
                let kind: Kind =
                    switch removed.what {
                    case .rows: .rows
                    case .columns: .columns
                    case .rules: .rules
                    // the unused and the repeated ones are parts of one list
                    case .styles, .mergedStyles: .styles
                    }
                numbers[kind, default: 0] += removed.number
                if let total = removed.total { totals[kind] = total }
            }
            switch operation.id.rawValue {
            case "META-001.printerSettings": numbers[.printer] = Self.deleted(operation)
            case "META-001.thumbnail": numbers[.thumbnail] = 1
            case "PKG-003": numbers[.calcChain] = saved("PKG-003")
            default: break
            }
        }
        if let book = Self.book(done) {
            numbers[.names] = Int64(book.removedNames.count)
            numbers[.links] = Int64(book.removedLinks.count)
            let basis = done.lazy.compactMap(\.changeSet.book?.basis).first
            totals[.names] = basis.map { Int64($0.names) }
            totals[.links] = basis.map { Int64($0.links.count) }
        }
        // these two go as a whole or not at all
        for kind in [Kind.thumbnail, .calcChain] { totals[kind] = numbers[kind] }
        let kept = Int64(findings.count { $0.code.rawValue == "META-001.printerSettingsPresent" })
        totals[.printer] = numbers[.printer].map { $0 + kept }
        items = Kind.allCases.compactMap { kind in
            guard let removed = numbers[kind], removed > 0 else { return nil }
            // a count smaller than what went is wrong: no "was N" is made of it
            return Item(kind: kind, removed: removed, before: totals[kind].flatMap { $0 >= removed ? $0 : nil })
        }
        packed = saved("PKG-001")
    }

    private static func deleted(_ operation: OptimizationOpportunity) -> Int64 {
        Int64(operation.changeSet.changes.count { $0.action == .delete && !$0.part.rawValue.hasSuffix(".rels") })
    }

    /// Which names and links go depends on what is selected together: a name that another one needs stays.
    private static func book(_ done: [OptimizationOpportunity]) -> BookOutcome? {
        let asked = done.filter { $0.changeSet.book != nil }
        guard !asked.isEmpty else { return nil }
        // the modules have offered them, so the real policy let the workbook be edited
        let policy = FormatPolicy(verdict: .spreadsheet, canAnalyze: true, writeScope: .full)
        let planner = try? Planner(policy: policy, opportunities: asked)
        return (try? planner?.plan(selection: Set(asked.map(\.id))))?.book
    }
}
