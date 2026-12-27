import XLPackage

extension HealList {
    /// What `plan` takes from `source`, item by item. The plan has names (NAME-001), unused styles (STYLE-003) and empty
    /// cells below the data (RANGE-001) and nothing else; it says which of them go, this only finds out what they are
    /// called in Excel. A name that stays because another one mentions it is not in the plan and so not in the list.
    ///
    /// Whether the structure is locked is said for an empty plan too.
    ///
    /// Reads the workbook part, `styles.xml` and the sheets of the plan; for the styles all other parts as well, as the
    /// check of a copy does before it is saved: what Excel deletes here cannot be brought back.
    public static func read(_ plan: ExecutionPlan, from source: PreflightResult) async throws(HealListError) -> HealList
    {
        let work = try HealListWork(plan, mainPart: source.format.mainPart)
        guard let opened = source.package as? ZipPackage, let context = source.context,
            let workbook = source.format.mainPart
        else { throw .unreadable(source.format.mainPart ?? .contentTypes) }
        // what else has been read says nothing about these passes
        let package = ZipPackage(
            file: opened.file, index: opened.index, limits: context.limits,
            budget: DecompressionBudget(limit: context.limits.maxTotalUncompressedBytes))
        let limits = context.limits
        let sheets = HealListSheets(context.sheets)
        let book = try HealListNames.scan(workbook, of: package, limits: limits)

        var draft = HealDraft()
        for sheet in work.sheets {
            let position = sheets.position(of: sheet.part)
            draft.add(
                try HealListRows.read(sheet.edit, in: sheet.part, of: package, limits: limits), at: position,
                sheets.title(at: position))
        }
        if let cut = work.names {
            for name in try HealListNames.names(cut, in: book, workbook, sheets) {
                if let position = name.sheet, draft.isProtected[position] == nil {
                    draft.isProtected[position] = try sheets.part(at: position).map { part throws(HealListError) in
                        try SheetProtection.isOn(in: part, of: package, limits: limits)
                    }
                }
                draft.add(name)
            }
        }
        if let edit = work.styles, let outcome = plan.styles, let cut = edit.edit.names {
            if book.isStructureLocked {
                draft.stylesLeft = cut.indices.count
            } else {
                (draft.styles, draft.stylesLeft) = try await HealListStyles.read(
                    edit.edit, outcome, in: edit.part, of: package, workbook, context)
            }
        }
        if Task.isCancelled { throw .cancelled }
        return draft.list(sheets, isStructureLocked: book.isStructureLocked)
    }
}

/// What has been found, before protection is taken into account.
private struct HealDraft {
    var styles: [String] = []
    var stylesLeft = 0
    /// By position of the tab.
    var isProtected: [Int: Bool] = [:]
    private var names: [HealListNames.Found] = []
    /// `tasks` is empty if the sheet has no title to ask for.
    private var rows: [(position: Int?, tasks: [RowsTask], total: Int)] = []

    mutating func add(_ name: HealListNames.Found) { names.append(name) }

    mutating func add(_ found: HealListRows.Found, at position: Int?, _ title: String?) {
        if let position { isProtected[position] = found.isProtected }
        let tasks = title.map { title in
            found.rows.map { RowsTask(sheet: title, first: $0.lowerBound, last: $0.upperBound) }
        }
        let total = found.leftOut + found.rows.reduce(0) { $0 + $1.count }
        rows.append((position, tasks ?? [], total))
    }

    func list(_ sheets: HealListSheets, isStructureLocked: Bool) -> HealList {
        func isFree(_ position: Int?) -> Bool { position.map { isProtected[$0] != true } ?? true }
        let protected = isProtected.filter(\.value).keys.sorted().map { position in
            ProtectedSheet(
                title: sheets.title(at: position), names: names.count { $0.sheet == position },
                rows: rows.reduce(0) { $0 + ($1.position == position ? $1.total : 0) })
        }
        var tasks = HealTasks()
        if !isStructureLocked {
            tasks = HealTasks(
                names: names.filter { isFree($0.sheet) }.compactMap(\.task), styles: styles,
                rows: rows.filter { isFree($0.position) }.sorted { ($0.position ?? 0) < ($1.position ?? 0) }
                    .flatMap(\.tasks))
        }
        return HealList(
            tasks: tasks,
            leftOut: HealLeftOut(
                names: names.count - tasks.names.count, styles: styles.count + stylesLeft - tasks.styles.count,
                rows: rows.reduce(0) { $0 + $1.total } - tasks.rows.reduce(0) { $0 + $1.count }),
            protection: HealProtection(isStructureLocked: isStructureLocked, sheets: protected))
    }
}

/// The parts of a plan the pane can carry out; anything else in it refuses the whole plan.
struct HealListWork {
    private(set) var names: IndexedCut?
    private(set) var styles: (part: PartName, edit: StyleSheetEdit)?
    private(set) var sheets: [(part: PartName, edit: SheetEdit)] = []

    init(_ plan: ExecutionPlan, mainPart: PartName?) throws(HealListError) {
        for change in plan.changes {
            switch change.action {
            case .editFormulas(let edit):
                guard names == nil, let cut = edit.names, edit == FormulaPartEdit(names: cut),
                    change.part.asciiLowercased == mainPart?.asciiLowercased, plan.book?.removedNames == cut.indices
                else { throw .unsupportedPlan }
                names = cut
            case .editStyles(let edit):
                guard styles == nil, edit.names != nil, plan.styles?.mergedNames == 0 else { throw .unsupportedPlan }
                styles = (change.part, edit)
            case .editSheet(let edit):
                guard let basis = edit.basis, let cells = edit.cells, !cells.clearsSheetWithoutData,
                    basis.boundary.maxRow > 0, edit == SheetEdit(basis: basis, cells: cells)
                else { throw .unsupportedPlan }
                sheets.append((change.part, edit))
            case .delete, .recompressIfSmaller, .edit: throw .unsupportedPlan
            }
        }
    }
}

/// The worksheets as `worksheets.getItem` finds them, by the position of the tab.
struct HealListSheets {
    /// nil: no worksheet, or a title that is not known, not the only one, or written with an escape: whether Excel
    /// reads `_xHHHH_` in a title nobody has seen, and `HealCheck` takes titles as they are written.
    private var titles: [String?] = []
    private var parts: [PartName?] = []
    /// nil: two tabs lead to one part.
    private var positions: [String: Int?] = [:]

    init(_ directory: SheetDirectory) {
        guard directory.orderKnown else { return }
        let shown = directory.entries.map { entry -> String? in
            guard case .value(let name) = entry.name else { return nil }
            return ExcelText.shown(name.value)
        }
        var sole = SoleNames<Bool>()
        for title in shown { if let title { sole.add(title, in: true) } }
        for (position, entry) in directory.entries.enumerated() {
            var title: String?
            if entry.kind == .worksheet, entry.part != nil, case .value(let written) = entry.name,
                let text = shown[position], text == written.value, !text.isEmpty, sole.isSole(text, in: true)
            {
                title = text
            }
            titles.append(title)
            parts.append(entry.part)
            if let part = entry.part?.asciiLowercased {
                positions[part] = .some(positions[part] == nil ? position : nil)
            }
        }
    }

    func title(at position: Int?) -> String? { position.flatMap { titles.indices.contains($0) ? titles[$0] : nil } }
    func part(at position: Int) -> PartName? { parts.indices.contains(position) ? parts[position] : nil }
    func position(of part: PartName) -> Int? { positions[part.asciiLowercased] ?? nil }
}

extension HealListError {
    init(_ error: SheetCutError, _ part: PartName) {
        switch error {
        case .splice(.cancelled): self = .cancelled
        case .countsDiffer, .invalidEdit: self = .countsDiffer(part)
        default: self = Task.isCancelled ? .cancelled : .unreadable(part)
        }
    }
}
