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
    /// Every band has a list of all the rows, the empty ones too: a cell in the last row of the sheet makes it long.
    private static let bandRows = 8_000_000

    struct Found {
        var layout: SheetLayout
        var unsure: Int
        /// False: a key column was asked for, and one of the books has nothing in it.
        var usesKey: Bool
    }

    func find(keyColumn: Int?) throws(BookCompareError) -> Found {
        let matcher = ColumnMatcher(old: old, new: new, reader: reader)
        var columnMatch = try matcher.match()
        var key: (old: Int, new: Int)?
        if let keyColumn, keyColumn > 0, keyColumn < columnMatch.lines.pairOld.count,
            columnMatch.lines.pairOld[keyColumn] != 0
        {
            key = (keyColumn, Int(columnMatch.lines.pairOld[keyColumn]))
        }
        let partners = columnMatch.lines.pairOld
        let whole = try RowMatcher(
            old: old, new: new, columns: partners, tellsRows: columnMatch.tellsRows, reader: reader, pool: pool,
            key: key
        ).match()
        // for the empty columns every cell counts first: which of them came is known only when the rows are
        let first = try rows(whole.lines, nil, nil, 0, isNamed: key != nil)
        try matcher.pairFilled(
            &columnMatch,
            partner: (
                { $0 < first.pairOld.count ? Int(first.pairOld[$0]) : 0 },
                { $0 < first.pairNew.count ? Int(first.pairNew[$0]) : 0 }
            ))
        let columns = LineMap(columnMatch.lines, limit: GridIndex.columnLimit)
        let layout = SheetLayout(columns: columns, rows: try rows(whole.lines, columns, nil, 0, isNamed: key != nil))
        let asFound = Found(layout: layout, unsure: whole.unsure, usesKey: keyColumn == nil || key != nil)
        guard key == nil, let bands = bands(columnMatch.lines) else { return asFound }
        let wholeCost = try cost(columnMatch, [whole.lines], nil)
        guard wholeCost >= Self.bandCost,
            bands.count.times(max(old.lastRow, new.lastRow), isAtMost: Self.bandRows),
            bands.count <= 4 || bands.count.times(old.cells.count + new.cells.count, isAtMost: Self.bandWork)
        else { return asFound }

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
        guard try cost(columnMatch, found.map(\.lines), bands) * 2 < wholeCost else { return asFound }
        var apart = layout
        apart.bands = []
        for (band, match) in found.enumerated() {
            apart.bands.append(SheetLayout.Band(rows: try rows(match.lines, columns, bands, band)))
        }
        Self.tellBlanksOnce(&apart)
        apart.bandOfOld = bands.old
        apart.bandOfNew = bands.new
        return Found(layout: apart, unsure: found.reduce(0) { $0 + $1.unsure }, usesKey: asFound.usesKey)
    }

    /// An empty row that went through all the tables is one, though each of them only knows about where.
    private static func tellBlanksOnce(_ layout: inout SheetLayout) {
        func keep(_ blanks: WritableKeyPath<LineMap, Set<Int>>) {
            let most = layout.bands.indices.max {
                layout.bands[$0].rows[keyPath: blanks].count < layout.bands[$1].rows[keyPath: blanks].count
            }
            for band in layout.bands.indices where band != most { layout.bands[band].rows[keyPath: blanks] = [] }
        }
        keep(\.blankOld)
        keep(\.blankNew)
    }

    /// The rows with what was typed into empty ones and cleared in others.
    private func rows(
        _ source: LinePairs, _ columns: LineMap?, _ bands: Bands?, _ band: Int, isNamed: Bool = false
    ) throws(BookCompareError) -> LineMap {
        var lines = source
        func counts(
            _ grid: GridIndex, _ size: Int, _ bandOf: [Int32]?, _ partner: ((Int) -> Int)?
        ) throws(BookCompareError) -> [Int32] {
            var counts = [Int32](repeating: 0, count: size)
            let counted = (0...grid.lastColumn).map { column in
                column > 0 && partner?(column) != 0 && (bandOf.map { Int($0[column]) == band } ?? true)
            }
            for (index, cell) in grid.cells.enumerated() where counted[Int(cell.column)] && !grid.isBlank(cell) {
                try MatchCancel.check(every: index)
                counts[Int(cell.row)] += 1
            }
            return counts
        }
        let filledOld = try counts(old, lines.keysOld.count, bands?.old, columns?.new)
        let filledNew = try counts(new, lines.keysNew.count, bands?.new, columns?.old)
        // a row whose only cells stand in a column that was empty has no key, and is no empty row
        for row in filledOld.indices where filledOld[row] > 0 && lines.keysOld[row] == 0 { lines.keysOld[row] = 1 }
        for row in filledNew.indices where filledNew[row] > 0 && lines.keysNew[row] == 0 { lines.keysNew[row] = 1 }
        lines.pairGaps(filledOld, filledNew, isNamed: isNamed) { left, right in
            if filledOld[left] == 1, filledNew[right] == 1 { return 0 }
            let hasCommon = old.range(ofRow: left).contains { index in
                let cell = old.cells[index]
                let column = columns.map { $0.new(Int(cell.column)) } ?? Int(cell.column)
                guard !old.isBlank(cell), cell.formula < 0, let other = new.cell(row: right, column: column)
                else { return false }
                return other.formula < 0 && other.value == cell.value
            }
            return hasCommon ? 10 : nil
        }
        return LineMap(lines, limit: GridIndex.rowLimit)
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
