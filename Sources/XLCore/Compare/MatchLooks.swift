/// Rows and columns painted as a whole where they have no cells: no cell tells that, so one empty cell stands for the
/// line.
struct LineLookComparer {
    struct Place {
        var oldRow: Int
        var oldColumn: Int
        var newRow: Int
        var newColumn: Int
    }

    private struct Change {
        var old: Int
        var new: Int
    }

    let old: GridIndex
    let new: GridIndex
    let layout: SheetLayout

    /// Of neighbouring lines that changed alike so many are told one by one; of a longer run only the first one.
    private static let runLimit = 16

    func places() throws(BookCompareError) -> [Place] {
        var places: [Place] = []
        let columns = try changes(
            old.lineLooks.columns, new.lineLooks.columns, layout.columns, last: (old.lastColumn, new.lastColumn),
            limit: GridIndex.columnLimit)
        if !columns.isEmpty {
            let filledOld = Self.cells(old, by: \.column, other: \.row, Set(columns.map(\.old)))
            let filledNew = Self.cells(new, by: \.column, other: \.row, Set(columns.map(\.new)))
            for change in columns {
                let rows = layout.rows(new: change.new)
                // the first row where both books show the column itself
                let row = (1...max(old.lastRow, new.lastRow) + 1).first { row in
                    let before = rows.old(row)
                    return before > 0 && filledOld[change.old]?.contains(before) != true
                        && filledNew[change.new]?.contains(row) != true
                        && GridLineLooks.find(Int32(before), old.lineLooks.rows) == nil
                        && GridLineLooks.find(Int32(row), new.lineLooks.rows) == nil
                }
                guard let row else { continue }
                places.append(
                    Place(oldRow: rows.old(row), oldColumn: change.old, newRow: row, newColumn: change.new))
            }
        }
        // a plain row hides the look of a column, a row without a look does not
        let hides = (old.lineLooks.columns + new.lineLooks.columns).contains { $0.look >= 0 }
        let rows = try changes(
            old.lineLooks.rows, new.lineLooks.rows, layout.rows(new: 1), last: (old.lastRow, new.lastRow),
            limit: GridIndex.rowLimit, none: hides ? -3 : -1)
        for change in rows {
            let filledOld = Set(old.range(ofRow: change.old).map { Int(old.cells[$0].column) })
            let filledNew = Set(new.range(ofRow: change.new).map { Int(new.cells[$0].column) })
            let column = (1...max(old.lastColumn, new.lastColumn) + 1).first { column in
                let before = layout.columns.old(column)
                return before > 0 && !filledOld.contains(before) && !filledNew.contains(column)
                    && old.lineLooks.look(row: Int32(change.old), column: Int32(before))
                        != new.lineLooks.look(row: Int32(change.new), column: Int32(column))
            }
            guard let column else { continue }
            places.append(
                Place(
                    oldRow: change.old, oldColumn: layout.columns.old(column), newRow: change.new, newColumn: column))
        }
        return places
    }

    /// By the line: the other number of its cells.
    private static func cells(
        _ grid: GridIndex, by line: KeyPath<GridCell, Int32>, other: KeyPath<GridCell, Int32>, _ lines: Set<Int>
    ) -> [Int: Set<Int>] {
        var found: [Int: Set<Int>] = [:]
        for cell in grid.cells where lines.contains(Int(cell[keyPath: line])) {
            found[Int(cell[keyPath: line]), default: []].insert(Int(cell[keyPath: other]))
        }
        return found
    }

    /// Lines with a partner that look otherwise than it does.
    private func changes(
        _ before: [GridLineLooks.Lines], _ after: [GridLineLooks.Lines], _ map: LineMap, last: (old: Int, new: Int),
        limit: Int, none: Int32 = -1
    ) throws(BookCompareError) -> [Change] {
        if before == after, map.isSteady || before.allSatisfy({ $0.look == none }) { return [] }
        // up to the end of the data line by line; behind it only where a run begins
        let end = min(limit, max(last.old, last.new) + Self.runLimit)
        var lines = Set((before + after).flatMap { [Int($0.first), Int($0.last) + 1] }.filter { $0 > end } + [end + 1])
        for run in before where Int(run.last) > end {
            lines.formUnion([map.new(Int(run.first)), map.new(Int(run.last)) + 1].filter { $0 > end })
        }
        var found: [Change] = []
        var run: (looks: (Int32, Int32), last: Int, count: Int)?
        for (index, line) in (Array(1...end) + lines.filter { $0 <= limit }.sorted()).enumerated() {
            try MatchCancel.check(every: index)
            let partner = map.old(line)
            guard partner > 0 else { continue }
            let looks = (
                GridLineLooks.find(Int32(partner), before) ?? none, GridLineLooks.find(Int32(line), after) ?? none
            )
            guard looks.0 != looks.1 else {
                run = nil
                continue
            }
            var count = 1
            if let known = run, known.looks == looks, known.last == line - 1 || line > end {
                if line > end {
                    // it goes on behind the data, where only the beginnings of runs are looked at: it is told once
                    if known.count <= Self.runLimit { found.removeLast(known.count - 1) }
                    run = (looks, line, 1)
                    continue
                }
                count = known.count + 1
            }
            run = (looks, line, count)
            if count <= Self.runLimit {
                found.append(Change(old: partner, new: line))
            } else if count == Self.runLimit + 1 {
                found.removeLast(Self.runLimit - 1)
            }
        }
        return found
    }
}
