/// Finds the lines of two sheets: the columns, the rows over them, and the rows of tables side by side that went
/// different ways (one of them sorted, or cells inserted into it alone).
struct LayoutFinder {
    private let old: GridIndex
    private let new: GridIndex
    private let reader: FormulaReader
    private let pool: ComparePool

    init(old: GridIndex, new: GridIndex, reader: FormulaReader, pool: ComparePool) {
        self.old = old
        self.new = new
        self.reader = reader
        self.pool = pool
    }

    /// Cells in the wrong place from which tables side by side are tried apart.
    private static let bandCost = 8
    /// Every band reads all the cells: not for a sheet of a thousand narrow tables.
    private static let bandWork = 20_000_000

    func find(keyColumn: Int?) throws(BookCompareError) -> (layout: SheetLayout, unsure: Int) {
        let columnMatch = try ColumnMatcher(old: old, new: new, reader: reader).match()
        let columns = LineMap(columnMatch.lines, limit: GridIndex.columnLimit)
        var key: (old: Int, new: Int)?
        if let keyColumn, keyColumn > 0, keyColumn < columns.pairOld.count, columns.pairOld[keyColumn] != 0 {
            key = (keyColumn, Int(columns.pairOld[keyColumn]))
        }
        let partners = columns.pairOld
        let whole = try RowMatcher(
            old: old, new: new, columns: partners, tellsRows: columnMatch.tellsRows, reader: reader, pool: pool,
            key: key
        ).match()
        let layout = SheetLayout(columns: columns, rows: LineMap(whole.lines, limit: GridIndex.rowLimit))
        guard key == nil, let bands = bands(columnMatch.lines) else { return (layout, whole.unsure) }
        let wholeCost = try cost(columnMatch, [whole.lines], nil)
        guard wholeCost >= Self.bandCost,
            bands.count <= 4 || bands.count.times(old.cells.count + new.cells.count, isAtMost: Self.bandWork)
        else { return (layout, whole.unsure) }

        var found: [RowMatch] = []
        for band in 0..<bands.count {
            var tells = columnMatch.tellsRows
            for column in tells.indices where column >= bands.new.count || bands.new[column] != Int32(band) {
                tells[column] = false
            }
            found.append(
                try RowMatcher(
                    old: old, new: new, columns: partners, tellsRows: tells, reader: reader, pool: pool
                ).match())
        }
        guard try cost(columnMatch, found.map(\.lines), bands) * 2 < wholeCost else { return (layout, whole.unsure) }
        var apart = layout
        apart.bands = found.map { SheetLayout.Band(rows: LineMap($0.lines, limit: GridIndex.rowLimit)) }
        apart.bandOfOld = bands.old
        apart.bandOfNew = bands.new
        return (apart, found.reduce(0) { $0 + $1.unsure })
    }

    private struct Bands {
        var count: Int
        var old: [Int32]
        var new: [Int32]
    }

    /// Runs of columns with an empty column between them in both books. Nil: there is one.
    private func bands(_ lines: LinePairs) -> Bands? {
        func runs(_ keys: [UInt64]) -> [Int] {
            var run = 0
            var wasEmpty = true
            return keys.indices.map { column in
                if column == 0 || keys[column] == 0 {
                    wasEmpty = true
                    return -1
                }
                if wasEmpty { run += 1 }
                wasEmpty = false
                return run - 1
            }
        }
        let oldRuns = runs(lines.keysOld)
        let newRuns = runs(lines.keysNew)
        let oldCount = (oldRuns.max() ?? -1) + 1
        let newCount = (newRuns.max() ?? -1) + 1
        guard oldCount > 1, newCount > 1 else { return nil }
        // runs that share a pair of columns are one band
        var parent = Array(0..<(oldCount + newCount))
        func root(_ node: Int) -> Int {
            var node = node
            while parent[node] != node {
                parent[node] = parent[parent[node]]
                node = parent[node]
            }
            return node
        }
        var hasPair = [Bool](repeating: false, count: oldCount + newCount)
        for column in lines.pairOld.indices where lines.pairOld[column] != 0 {
            let partner = Int(lines.pairOld[column])
            guard oldRuns[column] >= 0, newRuns[partner] >= 0 else { continue }
            let a = root(oldRuns[column])
            let b = root(oldCount + newRuns[partner])
            parent[max(a, b)] = min(a, b)
            hasPair[oldRuns[column]] = true
            hasPair[oldCount + newRuns[partner]] = true
        }
        var number: [Int: Int32] = [:]
        for run in 0..<oldCount where hasPair[run] && number[root(run)] == nil {
            number[root(run)] = Int32(number.count)
        }
        guard number.count > 1 else { return nil }
        // a column without a partner goes with the band before it
        func assign(_ runs: [Int], _ shift: Int) -> [Int32] {
            var last: Int32 = 0
            return runs.map { run in
                if run >= 0, let own = number[root(run + shift)] { last = own }
                return last
            }
        }
        var bands = Bands(count: number.count, old: assign(oldRuns, 0), new: assign(newRuns, oldCount))
        bands.old += repeatElement(0, count: max(0, old.lastColumn + 1 - bands.old.count))
        bands.new += repeatElement(0, count: max(0, new.lastColumn + 1 - bands.new.count))
        return bands
    }

    /// Cells with a value that have no equal partner under `maps`, one map for each band.
    private func cost(_ match: ColumnMatch, _ maps: [LinePairs], _ bands: Bands?) throws(BookCompareError) -> Int {
        var equal = 0
        var all = 0
        for (index, cell) in new.cells.enumerated() where cell.formula < 0 && !new.isBlank(cell) {
            try MatchCancel.check(every: index)
            let column = Int(cell.column)
            guard match.tellsRows[column] else { continue }
            all += 1
            let map = maps[bands.map { Int($0.new[column]) } ?? 0]
            let row = Int(map.pairNew[Int(cell.row)])
            guard row > 0, let other = old.cell(row: row, column: Int(match.lines.pairNew[column])) else { continue }
            if MatchHash.value(other.value) == MatchHash.value(cell.value) { equal += 1 }
        }
        return all - equal
    }
}
