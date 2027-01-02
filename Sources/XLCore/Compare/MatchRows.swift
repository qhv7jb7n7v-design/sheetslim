/// Which row is which (design 10.1, section 5, step 2), over the columns that both books have.
struct RowMatch {
    var lines: LinePairs
    /// Rows whose partner was chosen among several that fit equally well.
    var unsure = 0
}

struct RowMatcher {
    private let old: Side
    private let new: Side
    private let key: (old: Int, new: Int)?

    /// The rows of one book in terms of the columns of the new one.
    private struct Side {
        let grid: GridIndex
        let reader: FormulaReader
        /// By the column: its number in the new book, 0: it does not tell rows apart (or is not in this band).
        let columns: [Int32]

        @inline(__always)
        func column(_ cell: GridCell) -> Int32 { columns[Int(cell.column)] }

        private final class LongShapes {
            /// `far`: the shape from every row out of `near`.
            var known: [Int32: (near: ClosedRange<Int32>?, far: UInt64?)] = [:]
        }
        private let long = LongShapes()

        init(grid: GridIndex, reader: FormulaReader, columns: [Int32]) {
            self.grid = grid
            self.reader = reader
            self.columns = columns
        }

        func relative(_ cell: GridCell) -> UInt64 { MatchHash.placed(shape(cell), column: column(cell)) }

        private func shape(_ cell: GridCell) -> UInt64 {
            func made() -> UInt64 {
                reader.relativeShape(cell.formula, row: cell.row) { column in
                    Int(column) < columns.count ? columns[Int(column)] : column
                }
            }
            guard reader.read(cell.formula).references.count > FormulaReader.longFormula else { return made() }
            let known = long.known[cell.formula] ?? (reader.nearRows(cell.formula), nil)
            if let near = known.near, near.contains(cell.row) { return made() }
            if let far = known.far { return far }
            let far = made()
            long.known[cell.formula] = (known.near, far)
            return far
        }

        /// Adds up, so that the order of the columns does not count; 0: an empty row.
        func key(_ row: Int) -> UInt64 {
            var sum: UInt64 = 0
            var hasFormula = false
            for index in grid.range(ofRow: row) {
                let cell = grid.cells[index]
                let column = column(cell)
                if column == 0 { continue }
                if cell.formula >= 0 {
                    hasFormula = true
                } else if !grid.isBlank(cell) {
                    sum &+= MatchHash.mix(MatchHash.placed(MatchHash.value(cell.value), column: column))
                }
            }
            if sum != 0 { return MatchHash.mix(sum) }
            guard hasFormula else { return 0 }
            for index in grid.range(ofRow: row) where column(grid.cells[index]) != 0 && grid.cells[index].formula >= 0 {
                sum &+= MatchHash.mix(relative(grid.cells[index]))
            }
            return MatchHash.mix(sum ^ 5)
        }

        func hasConstant(_ row: Int) -> Bool {
            grid.range(ofRow: row).contains { index in
                let cell = grid.cells[index]
                return cell.formula < 0 && !grid.isBlank(cell) && column(cell) != 0
            }
        }

        /// With the formulas and their results: tells rows with equal values apart.
        func fullKey(_ row: Int, _ key: UInt64) -> UInt64 {
            var sum = key
            for index in grid.range(ofRow: row) {
                let cell = grid.cells[index]
                guard cell.formula >= 0, column(cell) != 0 else { continue }
                sum &+= MatchHash.mix(relative(cell))
                sum &+= MatchHash.mix(MatchHash.placed(MatchHash.value(cell.value), column: column(cell)) ^ 7)
            }
            return MatchHash.mix(sum)
        }

        /// The values of a row, each with its column; of a row with two of them or less also its formulas.
        func tokens(_ row: Int, _ tokens: inout [UInt64]) {
            tokens.removeAll(keepingCapacity: true)
            for index in grid.range(ofRow: row) {
                let cell = grid.cells[index]
                let column = column(cell)
                guard column != 0, cell.formula < 0, !grid.isBlank(cell) else { continue }
                tokens.append(MatchHash.placed(MatchHash.value(cell.value), column: column))
            }
            guard tokens.count <= 2 else { return }
            for index in grid.range(ofRow: row) {
                let cell = grid.cells[index]
                let column = column(cell)
                guard column != 0, cell.formula >= 0 else { continue }
                tokens.append(relative(cell))
                if cell.value != .empty {
                    tokens.append(MatchHash.placed(MatchHash.value(cell.value), column: column))
                }
            }
        }

        func texts(_ row: Int) -> [(column: Int32, text: Int32)] {
            grid.range(ofRow: row).compactMap { index in
                let cell = grid.cells[index]
                guard column(cell) != 0, cell.formula < 0, !grid.isBlank(cell), case .text(let text) = cell.value
                else { return nil }
                return (column(cell), text)
            }.sorted { $0.column < $1.column }
        }

        /// The cell of a row that has just one; nil: it has none or more.
        func onlyCell(_ row: Int) -> GridCell? {
            var only: GridCell?
            for index in grid.range(ofRow: row) where column(grid.cells[index]) != 0 && !grid.isBlank(grid.cells[index])
            {
                if only != nil { return nil }
                only = grid.cells[index]
            }
            return only
        }
    }

    private let pool: ComparePool

    /// `columns`: the partner of every old column in the new book; `tellsRows`: by the new column. `key`: the column
    /// whose values name the rows, in each book.
    init(
        old: GridIndex, new: GridIndex, columns: [Int32], tellsRows: [Bool], reader: FormulaReader, pool: ComparePool,
        key: (old: Int, new: Int)? = nil
    ) {
        func counts(_ column: Int32) -> Bool { Int(column) < tellsRows.count && tellsRows[Int(column)] }
        self.old = Side(
            grid: old, reader: reader,
            columns: (0...old.lastColumn).map { $0 < columns.count && counts(columns[$0]) ? columns[$0] : 0 })
        self.new = Side(
            grid: new, reader: reader, columns: (0...new.lastColumn).map { counts(Int32($0)) ? Int32($0) : 0 })
        self.pool = pool
        self.key = key
    }

    func match() throws(BookCompareError) -> RowMatch {
        var lines = LinePairs(keysOld: try keys(old), keysNew: try keys(new))
        var unsure = 0
        // rows that the key column keeps out of the usual way; they are put back at the end
        var heldOld: [(Int, UInt64)] = []
        var heldNew: [(Int, UInt64)] = []
        if let key {
            unsure += try pairByKey(&lines, key)
            for row in lines.freeOld() where isNamed(old, row, key.old) {
                heldOld.append((row, lines.keysOld[row]))
                lines.keysOld[row] = MatchHash.mix(UInt64(row) | 1 << 62)
            }
            for row in lines.freeNew() where isNamed(new, row, key.new) {
                heldNew.append((row, lines.keysNew[row]))
                lines.keysNew[row] = MatchHash.mix(UInt64(row) | 1 << 63)
            }
        }
        if key == nil {
            // rows of formulas alone are often all alike: only their results tell them apart
            lines.pairEnds { [keysOld = lines.keysOld, keysNew = lines.keysNew] a, b in
                old.hasConstant(a) || old.fullKey(a, keysOld[a]) == new.fullKey(b, keysNew[b])
            }
        }
        lines.pairUnique(lines.keysOld, lines.keysNew)
        if key == nil { try pairByPlace(&lines) }
        try pairUniqueInFull(&lines)
        try MatchCancel.check()
        let heldRows = (old: Set(heldOld.map(\.0)), new: Set(heldNew.map(\.0)))
        var tokensOld: [UInt64] = []
        var tokensNew: [UInt64] = []
        func isAlike(_ a: Int, _ b: Int) -> Bool {
            if heldRows.old.contains(a) || heldRows.new.contains(b) { return false }
            old.tokens(a, &tokensOld)
            new.tokens(b, &tokensNew)
            return Self.share(&tokensOld, &tokensNew) >= 0.5
        }
        lines.extend(isAlike: isAlike)
        lines.pairEqual()
        try MatchCancel.check()
        unsure += try pairAlike(&lines, held: heldRows, nearOnly: false)
        lines.extend(isAlike: isAlike)
        unsure += try pairAlike(&lines, held: heldRows, nearOnly: true)
        for (row, key) in heldOld { lines.keysOld[row] = key }
        for (row, key) in heldNew { lines.keysNew[row] = key }
        if lines.isCrossed {
            try MatchCancel.check()
            lines.uncross(
                lines.keysOld.indices.map { lines.pairOld[$0] == 0 ? 0 : old.fullKey($0, lines.keysOld[$0]) },
                lines.keysNew.indices.map { lines.pairNew[$0] == 0 ? 0 : new.fullKey($0, lines.keysNew[$0]) })
        }
        return RowMatch(lines: lines, unsure: unsure)
    }

    private func keys(_ side: Side) throws(BookCompareError) -> [UInt64] {
        var keys = [UInt64](repeating: 0, count: side.grid.lastRow + 1)
        for row in stride(from: 1, to: keys.count, by: 1) {
            try MatchCancel.check(every: row)
            try side.reader.checkWork()
            keys[row] = side.key(row)
        }
        return keys
    }

    /// Rows of formulas alone that stand where they stood: other results are a calculation, not an exchange of rows.
    /// Only between two pairs with as many of them in both books; if one was inserted or removed, the results tell.
    private func pairByPlace(_ lines: inout LinePairs) throws(BookCompareError) {
        func isFree(_ side: Side, _ keys: [UInt64], _ pairs: [Int32], _ row: Int) -> Bool {
            keys[row] != 0 && pairs[row] == 0 && !side.hasConstant(row)
        }
        let paired = lines.pairOld.indices.filter { lines.pairOld[$0] != 0 }
        let keeps = MatchOrder.rising(paired.map { lines.pairOld[$0] })
        var ends = zip(paired, keeps).filter(\.1).map { (old: $0.0, new: Int(lines.pairOld[$0.0])) }
        ends.append((lines.lastOld + 1, lines.lastNew + 1))
        var start = (old: 0, new: 0)
        for end in ends {
            defer { start = end }
            guard end.old - start.old > 1, end.new - start.new > 1 else { continue }
            try MatchCancel.check()
            try old.reader.checkWork()
            let a = (start.old + 1..<end.old).filter { isFree(old, lines.keysOld, lines.pairOld, $0) }
            let b = (start.new + 1..<end.new).filter { isFree(new, lines.keysNew, lines.pairNew, $0) }
            guard !a.isEmpty, a.count == b.count else { continue }
            let signs = zip(a, b).map(shift)
            // rows that changed places: some of their references went up and others down
            if signs.contains(1), signs.contains(-1) { continue }
            guard signs.count(where: { $0 != nil }) * 2 >= signs.count else { continue }
            for (index, sign) in signs.enumerated() where sign != nil { lines.pair(a[index], b[index]) }
        }
    }

    /// Nil: other formulas. 0: the same ones; 1, -1: the same, but what they refer to went down or up.
    private func shift(_ oldRow: Int, _ newRow: Int) -> Int? {
        func formulas(_ side: Side, _ row: Int) -> [GridCell] {
            side.grid.range(ofRow: row).map { side.grid.cells[$0] }.filter { $0.formula >= 0 && side.column($0) != 0 }
        }
        let after = formulas(new, newRow)
        let before = formulas(old, oldRow).sorted { old.column($0) < old.column($1) }
        guard before.count == after.count else { return nil }
        var sign = 0
        for (a, b) in zip(before, after) {
            guard old.column(a) == b.column else { return nil }
            if a.formula == b.formula { continue }
            let reader = old.reader
            let first = reader.read(a.formula)
            let second = reader.read(b.formula)
            guard first.skeleton == second.skeleton, first.references.count == second.references.count else {
                return nil
            }
            reader.addWork(first.references.count)
            for (i, j) in zip(first.references, second.references) {
                let from = reader.references[i]
                let to = reader.references[j]
                guard from.shape == to.shape, from.fixed == to.fixed, from.sheet == to.sheet,
                    from.lastSheet == to.lastSheet
                else { return nil }
                for (x, y) in [(from.row, to.row), (from.lastRow, to.lastRow)]
                where x != y && Int(y) - Int(x) != newRow - oldRow {
                    let step = y > x ? 1 : -1
                    if sign == -step { return nil }
                    sign = step
                }
                for (x, y) in [(from.column, to.column), (from.lastColumn, to.lastColumn)] where x != y {
                    let isMoved = Int(x) < old.columns.count && old.columns[Int(x)] == y
                    guard isMoved || y - x == b.column - a.column || from.sheet != FormulaReference.ownSheet else {
                        return nil
                    }
                }
            }
        }
        return sign
    }

    private func pairUniqueInFull(_ lines: inout LinePairs) throws(BookCompareError) {
        var oldKeys = [UInt64](repeating: 0, count: lines.keysOld.count)
        var newKeys = [UInt64](repeating: 0, count: lines.keysNew.count)
        let free = lines.freeOld()
        guard !free.isEmpty else { return }
        var table = TokenTable(capacity: free.count)
        for (index, row) in free.enumerated() {
            try MatchCancel.check(every: index)
            try old.reader.checkWork()
            oldKeys[row] = old.fullKey(row, lines.keysOld[row])
            _ = table.insert(lines.keysOld[row])
        }
        for (index, row) in lines.freeNew().enumerated() where table.find(lines.keysNew[row]) != nil {
            try MatchCancel.check(every: index)
            try new.reader.checkWork()
            newKeys[row] = new.fullKey(row, lines.keysNew[row])
        }
        lines.pairUnique(oldKeys, newKeys)
    }

    /// Both lists come back sorted.
    private static func share(_ a: inout [UInt64], _ b: inout [UInt64]) -> Double {
        a.sort()
        b.sort()
        var i = 0
        var j = 0
        var common = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                common += 1
                i += 1
                j += 1
            } else if a[i] < b[j] {
                i += 1
            } else {
                j += 1
            }
        }
        return Double(common) / Double(max(1, a.count, b.count))
    }

    // MARK: rows that are alike

    private struct Candidate {
        var score: Float
        var distance: Int32
        var old: Int32
        var new: Int32

        static func isBefore(_ a: Candidate, _ b: Candidate) -> Bool {
            if a.score != b.score { return a.score > b.score }
            if a.distance != b.distance { return a.distance < b.distance }
            return a.old != b.old ? a.old < b.old : a.new < b.new
        }
    }

    /// The values of the rows that are left, as numbers of one table, and how much each of them tells.
    private struct Values {
        var old = FlatLists()
        var new = FlatLists()
        /// By the value: how many of the new rows that are left hold it.
        var counts: [Int32]
        var weights: [Float]
        /// By the value: indices of the new rows that hold it, for rare values.
        var holders: FlatLists
    }

    /// A value in more rows than this does not name a candidate.
    private static let commonValue = 60
    private static let candidateLimit = 32
    private static let keptCandidates = 6
    private static let leastScore: Float = 0.3
    /// Texts are compared letter by letter this many times at most.
    private static let textLimit = 200_000

    private func values(_ rowsOld: [Int], _ rowsNew: [Int]) throws(BookCompareError) -> Values {
        var table = TokenTable(capacity: (rowsOld.count + rowsNew.count) * 4)
        var buffer: [UInt64] = []
        var numbers: [Int32] = []
        var lists = (old: FlatLists(), new: FlatLists())
        for (index, row) in rowsOld.enumerated() {
            try MatchCancel.check(every: index)
            try old.reader.checkWork()
            old.tokens(row, &buffer)
            numbers = buffer.map { Int32(table.insert($0)) }
            numbers.sort()
            lists.old.append(numbers)
        }
        var holders: [(list: Int32, item: Int32)] = []
        for (index, row) in rowsNew.enumerated() {
            try MatchCancel.check(every: index)
            try new.reader.checkWork()
            new.tokens(row, &buffer)
            numbers = buffer.map { Int32(table.insert($0)) }
            numbers.sort()
            lists.new.append(numbers)
        }
        var counts = [Int32](repeating: 0, count: table.count)
        for side in [old, new] {
            for (index, cell) in side.grid.cells.enumerated() where cell.formula < 0 {
                try MatchCancel.check(every: index)
                let column = side.column(cell)
                guard column != 0 else { continue }
                if let number = table.find(MatchHash.placed(MatchHash.value(cell.value), column: column)) {
                    counts[number] += 1
                }
            }
        }
        // formulas are only counted among the rows that are left
        var seen = [Int32](repeating: 0, count: table.count)
        for number in lists.old.items { seen[Int(number)] += 1 }
        var left = [Int32](repeating: 0, count: table.count)
        for number in lists.new.items {
            seen[Int(number)] += 1
            left[Int(number)] += 1
        }
        for number in counts.indices { counts[number] = max(counts[number], seen[number]) }
        for index in rowsNew.indices {
            for number in lists.new[index] where left[Int(number)] <= Self.commonValue {
                holders.append((number, Int32(index)))
            }
        }
        return Values(
            old: lists.old, new: lists.new, counts: left,
            weights: counts.map { 1 / Float(max(1, $0)).squareRoot() },
            holders: FlatLists.grouped(table.count, holders))
    }

    /// Gives the number of pairs that could as well have been others.
    private func pairAlike(
        _ lines: inout LinePairs, held: (old: Set<Int>, new: Set<Int>), nearOnly: Bool
    ) throws(BookCompareError) -> Int {
        let rowsOld = lines.freeOld().filter { !held.old.contains($0) }
        let rowsNew = lines.freeNew().filter { !held.new.contains($0) }
        guard !rowsOld.isEmpty, !rowsNew.isEmpty else { return 0 }
        let values = try values(rowsOld, rowsNew)
        let places = ExpectedLines(pairOld: lines.pairOld, lastNew: lines.lastNew)
        var indexOfNew = [Int32](repeating: -1, count: lines.keysNew.count)
        for (index, row) in rowsNew.enumerated() { indexOfNew[row] = Int32(index) }
        var seenBy = [Int32](repeating: -1, count: rowsNew.count)
        var kept: [Candidate] = []
        var unsure: [Int32: Int32] = [:]
        var textsLeft = Self.textLimit
        var found: [Candidate] = []
        var targets: [Int32] = []
        for (index, row) in rowsOld.enumerated() {
            try MatchCancel.check(every: index)
            targets.removeAll(keepingCapacity: true)
            let after = Int(places.after[row])
            let before = Int(places.before[row])
            for place in [after, before] where place > 0 && place <= lines.lastNew && indexOfNew[place] >= 0 {
                let target = indexOfNew[place]
                if seenBy[Int(target)] != Int32(index) { targets.append(target) }
                seenBy[Int(target)] = Int32(index)
            }
            if !nearOnly {
                let rare = values.old[index].filter { values.counts[Int($0)] <= Self.commonValue }
                    .sorted { (values.counts[Int($0)], $0) < (values.counts[Int($1)], $1) }
                search: for number in rare {
                    for target in values.holders[Int(number)] where seenBy[Int(target)] != Int32(index) {
                        seenBy[Int(target)] = Int32(index)
                        targets.append(target)
                        if targets.count >= Self.candidateLimit { break search }
                    }
                }
            }
            found.removeAll(keepingCapacity: true)
            for target in targets {
                let place = rowsNew[Int(target)]
                let isNear = place == after || place == before
                let isTight = place == after && place == before
                let score = score(
                    values, index, Int(target), rows: (row, place), isNear: isNear, isTight: isTight,
                    textsLeft: &textsLeft)
                guard score >= Self.leastScore else { continue }
                let distance = min(abs(place - after), abs(place - before))
                found.append(
                    Candidate(score: score, distance: Int32(distance), old: Int32(row), new: Int32(place)))
            }
            found.sort(by: Candidate.isBefore)
            if found.count > 1, found[0].score - found[1].score < 0.02, found[0].score < 0.95 {
                unsure[Int32(row)] = found[0].new
            }
            kept.append(contentsOf: found.prefix(Self.keptCandidates))
        }
        kept.sort(by: Candidate.isBefore)
        for candidate in kept
        where lines.pairOld[Int(candidate.old)] == 0 && lines.pairNew[Int(candidate.new)] == 0 {
            lines.pair(Int(candidate.old), Int(candidate.new))
        }
        return unsure.count
    }

    private func score(
        _ values: Values, _ a: Int, _ b: Int, rows: (old: Int, new: Int), isNear: Bool, isTight: Bool,
        textsLeft: inout Int
    ) -> Float {
        let left = values.old[a]
        let right = values.new[b]
        var i = left.startIndex
        var j = right.startIndex
        var common: Float = 0
        var all: Float = 0
        var count = 0
        while i < left.endIndex || j < right.endIndex {
            if j >= right.endIndex || (i < left.endIndex && left[i] < right[j]) {
                all += values.weights[Int(left[i])]
                i += 1
            } else if i >= left.endIndex || left[i] > right[j] {
                all += values.weights[Int(right[j])]
                j += 1
            } else {
                common += values.weights[Int(left[i])]
                all += values.weights[Int(left[i])]
                count += 1
                i += 1
                j += 1
            }
        }
        var score = all > 0 ? common / all : 0
        let share = Float(count) / Float(max(1, left.count, right.count))
        if score < 0.5, count > 0 || isNear, textsLeft > 0 {
            textsLeft -= 1
            let texts = editedTexts(rows.old, rows.new)
            let likeness = (Float(count) + texts) / Float(max(1, left.count, right.count))
            if texts > 0, count > 0 || isNear, likeness >= 0.5 { score = max(score, 0.3 + 0.2 * likeness) }
        }
        if share >= 0.5 { score = max(score, 0.3 + 0.2 * share) }
        // the one cell of a row that stands exactly between its neighbours
        if score < Self.leastScore, isTight, let only = old.onlyCell(rows.old), let other = new.onlyCell(rows.new),
            old.column(only) == new.column(other)
        {
            score = Self.leastScore
        }
        return score > 0 && isNear ? score + 0.05 : score
    }

    /// How alike the texts are that differ, summed up over the columns where both rows have one.
    private func editedTexts(_ rowOld: Int, _ rowNew: Int) -> Float {
        let a = old.texts(rowOld)
        let b = new.texts(rowNew)
        var i = 0
        var j = 0
        var sum = 0.0
        while i < a.count, j < b.count {
            if a[i].column == b[j].column {
                if a[i].text != b[j].text {
                    let share = TextLikeness.share(
                        TextLikeness.pairs(pool.text(a[i].text)), TextLikeness.pairs(pool.text(b[j].text)))
                    if share >= 0.5 { sum += share }
                }
                i += 1
                j += 1
            } else if a[i].column < b[j].column {
                i += 1
            } else {
                j += 1
            }
        }
        return Float(sum)
    }

    // MARK: the key column

    private func keyValue(_ side: Side, _ row: Int, _ column: Int) -> UInt64? {
        guard let cell = side.grid.cell(row: row, column: column), cell.value != .empty, !side.grid.isBlank(cell)
        else { return nil }
        return MatchHash.value(cell.value)
    }

    /// Whether the key decides on the row: a title, which has one cell, goes the usual way.
    private func isNamed(_ side: Side, _ row: Int, _ column: Int) -> Bool {
        keyValue(side, row, column) != nil && side.onlyCell(row) == nil
    }

    private func pairByKey(_ lines: inout LinePairs, _ key: (old: Int, new: Int)) throws(BookCompareError) -> Int {
        var table = TokenTable(capacity: 1024)
        var oldRows: [(list: Int32, item: Int32)] = []
        var newRows: [(list: Int32, item: Int32)] = []
        for row in stride(from: 1, through: lines.lastOld, by: 1) where lines.keysOld[row] != 0 {
            try MatchCancel.check(every: row)
            guard let value = keyValue(old, row, key.old) else { continue }
            oldRows.append((Int32(table.insert(value)), Int32(row)))
        }
        for row in stride(from: 1, through: lines.lastNew, by: 1) where lines.keysNew[row] != 0 {
            try MatchCancel.check(every: row)
            guard let value = keyValue(new, row, key.new), let number = table.find(value) else { continue }
            newRows.append((Int32(number), Int32(row)))
        }
        let oldLists = FlatLists.grouped(table.count, oldRows)
        let newLists = FlatLists.grouped(table.count, newRows)
        var unsure = 0
        for number in 0..<table.count {
            try MatchCancel.check(every: number)
            let a = oldLists[number].map(Int.init)
            let b = newLists[number].map(Int.init)
            if a.count == 1, b.count == 1 {
                lines.pair(a[0], b[0])
            } else if !a.isEmpty, !b.isEmpty {
                unsure += pairRepeated(&lines, a, b)
            }
        }
        return unsure
    }

    /// Rows with one key: the equal ones, then the most alike, the rest in their order.
    private func pairRepeated(_ lines: inout LinePairs, _ a: [Int], _ b: [Int]) -> Int {
        var byKey: [UInt64: [Int]] = [:]
        for row in b.reversed() { byKey[lines.keysNew[row], default: []].append(row) }
        for row in a {
            if let partner = byKey[lines.keysOld[row]]?.popLast() { lines.pair(row, partner) }
        }
        var restOld = a.filter { lines.pairOld[$0] == 0 }
        var restNew = b.filter { lines.pairNew[$0] == 0 }
        guard !restOld.isEmpty, !restNew.isEmpty else { return 0 }
        if restOld.count.times(restNew.count, isAtMost: 10_000) {
            var found: [Candidate] = []
            var left: [UInt64] = []
            var right: [UInt64] = []
            for (i, row) in restOld.enumerated() {
                old.tokens(row, &left)
                for (j, other) in restNew.enumerated() {
                    new.tokens(other, &right)
                    found.append(
                        Candidate(
                            score: Float(Self.share(&left, &right)), distance: Int32(abs(i - j)), old: Int32(row),
                            new: Int32(other)))
                }
            }
            found.sort(by: Candidate.isBefore)
            for candidate in found
            where lines.pairOld[Int(candidate.old)] == 0 && lines.pairNew[Int(candidate.new)] == 0 {
                lines.pair(Int(candidate.old), Int(candidate.new))
            }
            restOld = []
            restNew = []
        }
        for (row, partner) in zip(restOld, restNew) { lines.pair(row, partner) }
        return restOld.count
    }
}
