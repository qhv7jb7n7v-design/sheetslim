/// What is different in two sheets whose lines are known (design 10.1, section 5, step 4).
struct SheetComparer {
    let old: GridIndex
    let new: GridIndex
    let layout: SheetLayout
    /// The old number of the sheet.
    let sheet: Int
    let formulas: FormulaComparer
    let pool: ComparePool
    let options: BookCompareOptions

    private let labelsOld: SheetLabels
    private let labelsNew: SheetLabels

    init(
        old: GridIndex, new: GridIndex, layout: SheetLayout, sheet: Int, formulas: FormulaComparer, pool: ComparePool,
        options: BookCompareOptions
    ) {
        self.old = old
        self.new = new
        self.layout = layout
        self.sheet = sheet
        self.formulas = formulas
        self.pool = pool
        self.options = options
        labelsOld = SheetLabels(old, pool: pool)
        labelsNew = SheetLabels(new, pool: pool)
    }

    /// False: some cell was neither compared nor stands in a line that is told, so the answer is not complete.
    func fill(_ diff: inout SheetDiff) throws(BookCompareError) -> Bool {
        let compared = try compareCells(&diff)
        let rows = compareRows(&diff)
        let columns = compareColumns(&diff)
        return try isComplete(compared, rows: rows, columns: columns)
    }

    /// Every cell with a value is accounted for: this must hold whatever the matching of lines came to.
    private func isComplete(
        _ compared: (old: Int, new: Int), rows: [Line], columns: [Line]
    ) throws(BookCompareError) -> Bool {
        let bandCount = layout.bands.count
        func count(
            _ grid: GridIndex, _ kind: LineDiff.Kind, _ line: (Line) -> Int, _ bandOf: [Int32],
            _ partner: (Int, Int) -> (row: Int, column: Int)
        ) throws(BookCompareError) -> Int? {
            var isRowTold = [Bool](repeating: false, count: (grid.lastRow + 1) * bandCount)
            var isColumnTold = [Bool](repeating: false, count: grid.lastColumn + 1)
            for told in rows where told.kind == kind {
                for band in told.bands where line(told) <= grid.lastRow {
                    isRowTold[line(told) * bandCount + band] = true
                }
            }
            for told in columns where told.kind == kind && line(told) <= grid.lastColumn {
                isColumnTold[line(told)] = true
            }
            var expected = 0
            for (index, cell) in grid.cells.enumerated() where !grid.isBlank(cell) {
                try MatchCancel.check(every: index)
                let row = Int(cell.row)
                let column = Int(cell.column)
                let place = partner(row, column)
                if place.row != 0, place.column != 0 {
                    expected += 1
                } else {
                    let band = bandCount == 1 ? 0 : Int(bandOf[column])
                    guard isRowTold[row * bandCount + band] || isColumnTold[column] else { return nil }
                }
            }
            return expected
        }
        let before = try count(old, .removed, \.old, layout.bandOfOld) { row, column in
            (layout.rows(old: column).new(row), layout.columns.new(column))
        }
        let after = try count(new, .added, \.new, layout.bandOfNew) { row, column in
            (layout.rows(new: column).old(row), layout.columns.old(column))
        }
        return before == compared.old && after == compared.new
    }

    // MARK: cells

    private struct Pair {
        var column: Int32
        var old: Int32 = -1
        var new: Int32 = -1
    }

    /// Gives the number of cells with a value it looked at.
    private func compareCells(_ diff: inout SheetDiff) throws(BookCompareError) -> (old: Int, new: Int) {
        var compared = (old: 0, new: 0)
        var counts = [Int](repeating: 0, count: CellDiff.Kind.allCases.count)
        var pairs: [Pair] = []
        for row in stride(from: 1, through: max(new.lastRow, lastRowWithPartner()), by: 1) {
            try MatchCancel.check(every: row)
            try formulas.checkWork()
            pairs.removeAll(keepingCapacity: true)
            for index in layout.bands.indices { collect(row, index, &pairs) }
            if layout.bands.count > 1 { pairs.sort { $0.column < $1.column } }
            for pair in pairs {
                let a = pair.old >= 0 ? old.cells[Int(pair.old)] : nil
                let b = pair.new >= 0 ? new.cells[Int(pair.new)] : nil
                if let a, !old.isBlank(a) { compared.old += 1 }
                if let b, !new.isBlank(b) { compared.new += 1 }
                let newColumn = Int(pair.column)
                let oldColumn = a.map { Int($0.column) } ?? layout.columns.old(newColumn)
                let oldRow = a.map { Int($0.row) } ?? layout.rows(new: newColumn).old(row)
                let places = FormulaComparer.Places(
                    oldRow: oldRow, oldColumn: oldColumn, newRow: row, newColumn: newColumn)
                guard let kind = kind(a, b, places) else { continue }
                counts[kind.index] += 1
                guard diff.cells.count < options.listLimit else { continue }
                let isCleared = kind == .cleared
                diff.cells.append(
                    CellDiff(
                        kind: kind, old: CompareAddress(row: oldRow, column: oldColumn),
                        new: CompareAddress(row: row, column: newColumn), before: shown(a, in: old),
                        after: shown(b, in: new),
                        rowLabel: isCleared
                            ? labelsOld.row(oldRow, except: oldColumn) : labelsNew.row(row, except: newColumn),
                        columnLabel: isCleared
                            ? labelsOld.column(oldColumn, at: oldRow) : labelsNew.column(newColumn, at: row)))
            }
        }
        if options.comparesFormats { try addLineLooks(&diff, &counts) }
        for kind in CellDiff.Kind.allCases where counts[kind.index] > 0 {
            diff.counts.cells[kind.rawValue] = counts[kind.index]
        }
        return compared
    }

    private func addLineLooks(_ diff: inout SheetDiff, _ counts: inout [Int]) throws(BookCompareError) {
        let places = try LineLookComparer(old: old, new: new, layout: layout).places()
        guard !places.isEmpty else { return }
        counts[CellDiff.Kind.format.index] += places.count
        for place in places.prefix(max(0, options.listLimit - diff.cells.count)) {
            diff.cells.append(
                CellDiff(
                    kind: .format, old: CompareAddress(row: place.oldRow, column: place.oldColumn),
                    new: CompareAddress(row: place.newRow, column: place.newColumn), before: .empty, after: .empty,
                    rowLabel: labelsNew.row(place.newRow, except: place.newColumn),
                    columnLabel: labelsNew.column(place.newColumn, at: place.newRow)))
        }
        diff.cells.sort { ($0.new.row, $0.new.column) < ($1.new.row, $1.new.column) }
    }

    /// The last cells may have been cleared: the old sheet then goes on below the new one.
    private func lastRowWithPartner() -> Int {
        return layout.bands.reduce(0) { max($0, $1.rows.new(old.lastRow)) }
    }

    /// The cells of a pair of rows side by side, by the new column. Columns without a partner are told as columns.
    private func collect(_ row: Int, _ band: Int, _ pairs: inout [Pair]) {
        let oldRow = layout.bands[band].rows.old(row)
        guard oldRow > 0 else { return }
        let first = pairs.count
        let isOnly = layout.bands.count == 1
        var last: Int32 = 0
        var isOrdered = true
        for index in old.range(ofRow: oldRow) {
            let column = Int(old.cells[index].column)
            if !isOnly, Int(layout.bandOfOld[column]) != band { continue }
            let target = Int32(layout.columns.new(column))
            guard target > 0 else { continue }
            if target <= last { isOrdered = false }
            last = target
            pairs.append(Pair(column: target, old: Int32(index)))
        }
        if !isOrdered { pairs[first...].sort { $0.column < $1.column } }
        var at = first
        let end = pairs.count
        for index in new.range(ofRow: row) {
            let column = new.cells[index].column
            if !isOnly, Int(layout.bandOfNew[Int(column)]) != band { continue }
            while at < end, pairs[at].column < column { at += 1 }
            if at < end, pairs[at].column == column {
                pairs[at].new = Int32(index)
            } else if layout.columns.old(Int(column)) > 0 {
                pairs.append(Pair(column: column, new: Int32(index)))
            }
        }
        if pairs.count > end { pairs[first...].sort { $0.column < $1.column } }
    }

    private func kind(_ a: GridCell?, _ b: GridCell?, _ places: FormulaComparer.Places) -> CellDiff.Kind? {
        let isBlankOld = a.map(old.isBlank) ?? true
        let isBlankNew = b.map(new.isBlank) ?? true
        if isBlankOld || isBlankNew {
            if isBlankOld, isBlankNew { return lookOfEmpty(a, b, places) }
            return isBlankOld ? .filled : .cleared
        }
        guard let a, let b else { return nil }
        switch (a.formula >= 0, b.formula >= 0) {
        case (true, false): return .formulaToValue
        case (false, true): return .valueToFormula
        case (false, false): return Self.isSame(a.value, b.value, isResult: false) ? look(a, b) : .value
        case (true, true):
            guard formulas.isSame(a.formula, b.formula, sheet: sheet, at: places) else { return .formula }
            return Self.isSame(a.value, b.value, isResult: true) ? look(a, b) : .recalculated
        }
    }

    private func look(_ a: GridCell, _ b: GridCell) -> CellDiff.Kind? {
        options.comparesFormats && a.look != b.look ? .format : nil
    }

    /// Where a book has no cell, its row or its column is seen.
    private func lookOfEmpty(_ a: GridCell?, _ b: GridCell?, _ places: FormulaComparer.Places) -> CellDiff.Kind? {
        guard options.comparesFormats else { return nil }
        let before =
            a?.look ?? old.lineLooks.look(row: Int32(places.oldRow), column: Int32(places.oldColumn))
        let after =
            b?.look ?? new.lineLooks.look(row: Int32(places.newRow), column: Int32(places.newColumn))
        return before != after ? .format : nil
    }

    private static func isSame(_ a: GridValue, _ b: GridValue, isResult: Bool) -> Bool {
        guard case .number(let x) = a, case .number(let y) = b else { return a == b }
        if x == y || (x.isNaN && y.isNaN) { return true }
        // a number typed in is what it is: 304500116000157 and …158 are two
        guard isResult else { return false }
        // the last digits of a sum that should be nought
        if x == 0 || y == 0 { return abs(x - y) <= 1e-13 }
        return abs(x - y) <= 1e-13 * max(abs(x), abs(y))
    }

    private func shown(_ cell: GridCell?, in grid: GridIndex) -> CompareCell {
        guard let cell else { return .empty }
        let value: CompareValue
        switch cell.value {
        case .empty: value = .empty
        case .number(let number): value = .number(number)
        case .text(let number): value = .text(pool.text(number))
        case .boolean(let flag): value = .boolean(flag)
        case .error(let number): value = .error(pool.text(number))
        }
        return CompareCell(
            value: value, formula: cell.formula >= 0 ? pool.text(cell.formula) : nil, numberKind: cell.numberKind)
    }

    // MARK: lines

    private struct Line {
        var kind: LineDiff.Kind
        var old: Int
        var new: Int
        /// Of a removed line: where it would stand.
        var place: Int
        var bands: [Int]
    }

    /// In the order of the new sheet, a removed line after the one it followed.
    private func lines(_ maps: [LineMap], isFilled: (Int, Int, Int) -> (old: Bool, new: Bool)) -> [Line] {
        var all: [Line] = []
        for (band, map) in maps.enumerated() {
            for line in stride(from: 1, to: map.pairOld.count, by: 1) {
                let partner = Int(map.pairOld[line])
                if partner != 0 {
                    if map.isMoved[line] {
                        all.append(Line(kind: .moved, old: line, new: partner, place: partner, bands: [band]))
                    }
                } else if map.blankOld.contains(line) || isFilled(band, line, 0).old {
                    let place = Int(map.expected.after[line]) - 1
                    all.append(Line(kind: .removed, old: line, new: 0, place: place, bands: [band]))
                }
            }
            for line in stride(from: 1, to: map.pairNew.count, by: 1)
            where map.pairNew[line] == 0 && (map.blankNew.contains(line) || isFilled(band, 0, line).new) {
                all.append(Line(kind: .added, old: 0, new: line, place: line, bands: [band]))
            }
        }
        all.sort { ($0.place, $0.new == 0 ? 1 : 0, $0.old) < ($1.place, $1.new == 0 ? 1 : 0, $1.old) }
        // an inserted row goes through tables that stand side by side
        var joined: [Line] = []
        for line in all {
            if let last = joined.last, last.kind == line.kind, last.old == line.old, last.new == line.new {
                joined[joined.count - 1].bands += line.bands
            } else {
                joined.append(line)
            }
        }
        return joined
    }

    private func compareRows(_ diff: inout SheetDiff) -> [Line] {
        let isOnly = layout.bands.count == 1
        func cells(_ grid: GridIndex, _ row: Int, _ bands: [Int], _ bandOf: [Int32], _ limit: Int) -> [PlacedCell] {
            var cells: [PlacedCell] = []
            for index in grid.range(ofRow: row) where cells.count < limit {
                let cell = grid.cells[index]
                guard !grid.isBlank(cell), isOnly || bands.contains(Int(bandOf[Int(cell.column)])) else { continue }
                let address = CompareAddress(row: row, column: Int(cell.column))
                cells.append(PlacedCell(address: address, cell: shown(cell, in: grid)))
            }
            return cells
        }
        // a row whose cells all stand in a column that came or went is told by the column
        func tells(_ grid: GridIndex, _ row: Int, _ band: Int, _ bandOf: [Int32], _ map: (Int) -> Int) -> Bool {
            grid.range(ofRow: row).contains { index in
                let cell = grid.cells[index]
                let column = Int(cell.column)
                return !grid.isBlank(cell) && map(column) != 0 && (isOnly || Int(bandOf[column]) == band)
            }
        }
        let found = lines(layout.bands.map(\.rows)) { band, oldRow, newRow in
            (
                oldRow > 0 && layout.bands[band].rows.new(oldRow) == 0
                    && tells(old, oldRow, band, layout.bandOfOld, layout.columns.new),
                newRow > 0 && layout.bands[band].rows.old(newRow) == 0
                    && tells(new, newRow, band, layout.bandOfNew, layout.columns.old)
            )
        }
        for line in found {
            diff.counts.rows[line.kind.rawValue, default: 0] += 1
            guard diff.rows.count < options.listLimit else { continue }
            let preview =
                line.kind == .removed
                ? cells(old, line.old, line.bands, layout.bandOfOld, SheetDiff.previewLimit)
                : cells(new, line.new, line.bands, layout.bandOfNew, SheetDiff.previewLimit)
            diff.rows.append(
                LineDiff(
                    kind: line.kind, old: line.old == 0 ? nil : line.old, new: line.new == 0 ? nil : line.new,
                    preview: preview))
        }
        return found
    }

    private func compareColumns(_ diff: inout SheetDiff) -> [Line] {
        let hasOld = Self.filledColumns(old)
        let hasNew = Self.filledColumns(new)
        let found = lines([layout.columns]) { _, oldColumn, newColumn in
            (
                oldColumn > 0 && oldColumn < hasOld.count && hasOld[oldColumn],
                newColumn > 0 && newColumn < hasNew.count && hasNew[newColumn]
            )
        }
        guard !found.isEmpty else { return [] }
        let listed = found.prefix(options.listLimit)
        let previewsOld = previews(old, Set(listed.filter { $0.kind == .removed }.map(\.old)))
        let previewsNew = previews(new, Set(listed.filter { $0.kind != .removed }.map(\.new)))
        for line in found { diff.counts.columns[line.kind.rawValue, default: 0] += 1 }
        for line in listed {
            diff.columns.append(
                LineDiff(
                    kind: line.kind, old: line.old == 0 ? nil : line.old, new: line.new == 0 ? nil : line.new,
                    preview: (line.kind == .removed ? previewsOld[line.old] : previewsNew[line.new]) ?? []))
        }
        return found
    }

    private static func filledColumns(_ grid: GridIndex) -> [Bool] {
        var filled = [Bool](repeating: false, count: grid.lastColumn + 1)
        for cell in grid.cells where !filled[Int(cell.column)] && !grid.isBlank(cell) {
            filled[Int(cell.column)] = true
        }
        return filled
    }

    private func previews(_ grid: GridIndex, _ columns: Set<Int>) -> [Int: [PlacedCell]] {
        guard !columns.isEmpty else { return [:] }
        var previews: [Int: [PlacedCell]] = [:]
        var open = columns
        for cell in grid.cells where open.contains(Int(cell.column)) && !grid.isBlank(cell) {
            let column = Int(cell.column)
            let address = CompareAddress(row: Int(cell.row), column: column)
            previews[column, default: []].append(PlacedCell(address: address, cell: shown(cell, in: grid)))
            if previews[column]?.count == SheetDiff.previewLimit { open.remove(column) }
            if open.isEmpty { break }
        }
        return previews
    }
}

extension CellDiff.Kind {
    fileprivate var index: Int {
        switch self {
        case .value: return 0
        case .formula: return 1
        case .formulaToValue: return 2
        case .valueToFormula: return 3
        case .filled: return 4
        case .cleared: return 5
        case .recalculated: return 6
        case .format: return 7
        }
    }
}
