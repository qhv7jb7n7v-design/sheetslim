import XLCore
import XLModules

/// What the pane may remove, as lists of tasks that hold under any set of ticks.
///
/// A name that a staying name mentions must stay too, so what NAME-001 takes depends on what else is selected. Step 2 of
/// the pane has two lines for names (design 9.2, section 3), and each gets the list of a plan of its own, as if the other
/// one were not ticked. Both ticked: the two lists together are a part of the plan for both, and what stays of it
/// (`together`) is what one line holds for the other. Nothing is ever in a list whose tick is not enough for it.
struct PanelLists: Sendable {
    /// One tick of step 2.
    enum Line: CaseIterable {
        case names, plain, rows, styles

        /// The first one names the line in the report: it is there whether the workbook has such names or not.
        var operations: [String] {
            switch self {
            case .names: ["NAME-001.broken", "NAME-001.external"]
            case .plain: ["NAME-001.ordinary", "NAME-001.hidden"]
            case .rows: ["RANGE-001"]
            case .styles: ["STYLE-003"]
            }
        }

        var id: String {
            switch self {
            case .names: "NAME-001.broken"
            case .plain: "NAME-001.ordinary"
            case .rows: "RANGE-001"
            case .styles: "STYLE-003"
            }
        }
    }

    enum Failure: Error, Equatable {
        case noList(HealListError)
        case cancelled
    }

    private(set) var tasks: [Line: HealTasks] = [:]
    /// Names that take the ticks of both lines.
    private(set) var together: [NameTask] = []
    /// Of everything selected together.
    let all: HealList
    /// Broken names that go when everything is ticked.
    private(set) var brokenNames = 0

    /// Operations the pane does itself. The rest is for the app: LINK-001, sheets without data, merged styles, bytes.
    static let known = Set(Line.allCases.flatMap(\.operations))

    init(_ proposal: PlanProposal, _ source: PreflightResult) async throws(Failure) {
        guard proposal.blockers.isEmpty, proposal.problem == nil, source.policy.writeBlockers.isEmpty else {
            throw .noList(.unsupportedPlan)
        }
        let offered = proposal.opportunities.filter { Self.known.contains($0.id.rawValue) && $0.risk != .high }
        let planner: Planner
        do {
            planner = try Planner(policy: source.policy, opportunities: offered)
        } catch {
            throw .noList(.unsupportedPlan)
        }
        // made even when nothing is offered: it says whether the structure is locked
        let whole = try await Self.read(Set(offered.map(\.id)), planner, source)
        all = whole.list
        if whole.list.protection.isStructureLocked { return }

        brokenNames = whole.plan.book?.groups.first { $0.group == .broken }?.removed ?? 0
        for line in Line.allCases {
            let ids = Set(offered.map(\.id).filter { line.operations.contains($0.rawValue) })
            guard !ids.isEmpty else { continue }
            switch line {
            case .rows: tasks[line] = HealTasks(rows: whole.list.tasks.rows)
            case .styles: tasks[line] = HealTasks(styles: whole.list.tasks.styles)
            case .names, .plain:
                tasks[line] = HealTasks(names: try await Self.read(ids, planner, source).list.tasks.names)
            }
        }
        let single = Set((tasks[.names]?.names ?? []) + (tasks[.plain]?.names ?? []))
        together = whole.list.tasks.names.filter { !single.contains($0) }
    }

    private static func read(
        _ selection: Set<OpportunityID>, _ planner: Planner, _ source: PreflightResult
    ) async throws(Failure) -> (plan: ExecutionPlan, list: HealList) {
        let plan: ExecutionPlan
        do {
            plan = try planner.plan(selection: selection)
        } catch {
            throw .noList(.unsupportedPlan)
        }
        do {
            return (plan, try await HealList.read(plan, from: source))
        } catch .cancelled {
            throw .cancelled
        } catch {
            throw .noList(error)
        }
    }

    /// What neither the pane nor a protected sheet accounts for: Excel cannot single it out.
    var unreachable: HealLeftOut {
        let sheets = all.protection.sheets
        return HealLeftOut(
            names: max(0, all.leftOut.names - sheets.reduce(0) { $0 + $1.names }), styles: all.leftOut.styles,
            rows: max(0, all.leftOut.rows - sheets.reduce(0) { $0 + $1.rows }))
    }
}
