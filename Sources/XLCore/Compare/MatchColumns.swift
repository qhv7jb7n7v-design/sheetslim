/// Which column is which (design 10.1, section 5, step 1).
struct ColumnMatch {
    var lines: LinePairs
    /// By the new column: both books have cells in it, so that it tells rows apart. Not for a column that was filled
    /// or emptied at its place.
    var tellsRows: [Bool]
}

struct ColumnMatcher {
    private let old: GridIndex
    private let new: GridIndex
    private let reader: FormulaReader

    init(old: GridIndex, new: GridIndex, reader: FormulaReader) {
        self.old = old
        self.new = new
        self.reader = reader
    }

    /// The values of a column without their order.
    private struct Profile {
        var sum: UInt64 = 0
        /// The same with the rows; 0: an empty column.
        var ordered: UInt64 = 0
        var count = 0
        /// The topmost text, mostly the heading.
        var heading: Int32 = -1
        /// Different values and how often they occur, by value; only if asked for.
        var values: [(value: UInt64, count: Int)] = []
    }

    /// Steps of comparing profiles the matcher takes on before it looks only near the expected place.
    private static let workLimit = 400_000_000.0
    private static let leastLikeness = 0.25

    func match() throws(BookCompareError) -> ColumnMatch {
        var a = try profiles(old)
        var b = try profiles(new)
        var lines = LinePairs(
            keysOld: a.map { $0.count == 0 ? 0 : MatchHash.mix($0.sum) },
            keysNew: b.map { $0.count == 0 ? 0 : MatchHash.mix($0.sum) })
        lines.pairEnds()
        lines.pairUnique(lines.keysOld, lines.keysNew)
        lines.extend { _, _ in false }
        lines.pairEqual()
        try pairAlike(&lines, &a, &b)
        pairNeighbours(&lines, a, b)
        if !lines.pairOld.contains(where: { $0 != 0 }) { return Self.byPlace(lines) }
        if lines.isCrossed { lines.uncross(a.map(\.ordered), b.map(\.ordered)) }
        var tellsRows = lines.pairNew.map { $0 != 0 }
        lines.widen()
        tellsRows += repeatElement(false, count: lines.pairNew.count - tellsRows.count)
        return ColumnMatch(lines: lines, tellsRows: tellsRows)
    }

    /// Nothing in common, or nothing in one of the sheets: then the rows tell what came and went, not the columns.
    private static func byPlace(_ lines: LinePairs) -> ColumnMatch {
        var lines = lines
        lines.widen()
        for column in stride(from: 1, through: lines.lastOld, by: 1)
        where lines.keysOld[column] != 0 || lines.keysNew[column] != 0 { lines.pair(column, column) }
        return ColumnMatch(lines: lines, tellsRows: lines.pairNew.map { $0 != 0 })
    }

    @inline(__always)
    private func token(_ cell: GridCell) -> UInt64 {
        cell.formula >= 0 ? reader.roughShape(cell.formula) : MatchHash.value(cell.value)
    }

    private func profiles(_ grid: GridIndex) throws(BookCompareError) -> [Profile] {
        var profiles = [Profile](repeating: Profile(), count: grid.lastColumn + 1)
        for (index, cell) in grid.cells.enumerated() where !grid.isBlank(cell) {
            try MatchCancel.check(every: index)
            let column = Int(cell.column)
            let token = token(cell)
            profiles[column].sum &+= MatchHash.mix(token)
            profiles[column].ordered &+= MatchHash.placed(token, column: cell.row)
            profiles[column].count += 1
            if profiles[column].heading < 0, cell.formula < 0, case .text(let text) = cell.value {
                profiles[column].heading = text
            }
        }
        return profiles
    }

    private func readValues(_ grid: GridIndex, _ columns: [Int], _ profiles: inout [Profile]) throws(BookCompareError) {
        var slot = [Int](repeating: -1, count: grid.lastColumn + 1)
        for (index, column) in columns.enumerated() { slot[column] = index }
        var values = columns.map { column in
            var list: [UInt64] = []
            list.reserveCapacity(profiles[column].count)
            return list
        }
        for (index, cell) in grid.cells.enumerated() where slot[Int(cell.column)] >= 0 && !grid.isBlank(cell) {
            try MatchCancel.check(every: index)
            values[slot[Int(cell.column)]].append(token(cell))
        }
        for (index, column) in columns.enumerated() {
            try MatchCancel.check()
            values[index].sort()
            var runs: [(value: UInt64, count: Int)] = []
            for value in values[index] {
                if let last = runs.last, last.value == value {
                    runs[runs.count - 1].count += 1
                } else {
                    runs.append((value, 1))
                }
            }
            profiles[column].values = runs
            values[index] = []
        }
    }

    private func likeness(_ a: Profile, _ b: Profile) -> Double {
        var i = 0
        var j = 0
        var common = 0
        while i < a.values.count, j < b.values.count {
            let left = a.values[i].value
            let right = b.values[j].value
            if left == right {
                common += min(a.values[i].count, b.values[j].count)
                i += 1
                j += 1
            } else if left < right {
                i += 1
            } else {
                j += 1
            }
        }
        return Double(common) / Double(max(1, a.count, b.count))
    }

    private struct Candidate {
        var score: Double
        var distance: Int
        var old: Int
        var new: Int
    }

    private func pairAlike(
        _ lines: inout LinePairs, _ a: inout [Profile], _ b: inout [Profile]
    ) throws(BookCompareError) {
        let freeOld = lines.freeOld()
        let freeNew = lines.freeNew()
        guard !freeOld.isEmpty, !freeNew.isEmpty else { return }
        try readValues(old, freeOld, &a)
        try readValues(new, freeNew, &b)
        let places = ExpectedLines(pairOld: lines.pairOld, lastNew: lines.lastNew)
        let work =
            Double(freeNew.count) * Double(freeOld.reduce(0) { $0 + a[$1].values.count })
            + Double(freeOld.count) * Double(freeNew.reduce(0) { $0 + b[$1].values.count })
        let reach = work <= Self.workLimit ? Int.max : max(2, Int(24 * Self.workLimit / work))
        // a heading that stands over one column in each book names it even when all its values are others
        let onlyOld = Self.singleHeadings(a)
        let onlyNew = Self.singleHeadings(b)
        var candidates: [Candidate] = []
        for left in freeOld {
            try MatchCancel.check()
            let after = Int(places.after[left])
            let before = Int(places.before[left])
            for right in freeNew {
                let distance = min(abs(right - after), abs(right - before))
                let isNamed =
                    a[left].heading >= 0 && a[left].heading == b[right].heading && onlyOld.contains(a[left].heading)
                    && onlyNew.contains(a[left].heading)
                guard distance <= reach || isNamed else { continue }
                var score = likeness(a[left], b[right])
                if isNamed { score = max(score + 0.1, 0.5) }
                guard score >= Self.leastLikeness else { continue }
                if distance == 0 { score += 0.05 }
                candidates.append(Candidate(score: score, distance: distance, old: left, new: right))
            }
        }
        candidates.sort { ($1.score, $0.distance, $0.old, $0.new) < ($0.score, $1.distance, $1.old, $1.new) }
        for candidate in candidates
        where lines.pairOld[candidate.old] == 0 && lines.pairNew[candidate.new] == 0 {
            lines.pair(candidate.old, candidate.new)
        }
    }

    private static func singleHeadings(_ profiles: [Profile]) -> Set<Int32> {
        var counts: [Int32: Int] = [:]
        for profile in profiles where profile.heading >= 0 { counts[profile.heading, default: 0] += 1 }
        return Set(counts.filter { $0.value == 1 }.keys)
    }

    /// A column between two pairs that stayed neighbours is the same one with other values, unless it has another
    /// heading and nothing else in common.
    private func pairNeighbours(_ lines: inout LinePairs, _ a: [Profile], _ b: [Profile]) {
        let places = ExpectedLines(pairOld: lines.pairOld, lastNew: lines.lastNew)
        let lastPair = lines.pairOld.lastIndex { $0 != 0 } ?? 0
        for left in lines.freeOld() {
            let right = Int(places.after[left])
            guard right > 0, right <= lines.lastNew, lines.keysNew[right] != 0, lines.pairNew[right] == 0,
                left > lastPair || Int(places.before[left]) == right
            else { continue }
            let isReplaced =
                min(a[left].count, b[right].count) >= 5 && a[left].heading != b[right].heading
                && likeness(a[left], b[right]) < 0.05
            if !isReplaced { lines.pair(left, right) }
        }
    }

    /// Cells typed into an empty column, or cleared in it, while its neighbours stand where they stood: nobody
    /// inserted or removed a column. `partner` of a row: what stands in a row that came or went is told by the row, and
    /// says nothing about the column.
    func pairFilled(
        _ match: inout ColumnMatch, partner: (old: (Int) -> Int, new: (Int) -> Int)
    ) throws(BookCompareError) {
        let width = match.lines.lastOld
        let hasFree = (1...max(1, width)).contains { column in
            column <= width
                && (match.lines.keysOld[column] != 0 && match.lines.pairOld[column] == 0
                    || match.lines.keysNew[column] != 0 && match.lines.pairNew[column] == 0)
        }
        guard hasFree else {
            let empty = [Int32](repeating: 0, count: width + 1)
            return match.lines.pairGaps(empty, empty)
        }
        func counts(
            _ grid: GridIndex, _ newRow: (Int) -> Int
        ) throws(BookCompareError) -> (all: [Int32], own: [Int32], rows: [UInt64]) {
            var all = [Int32](repeating: 0, count: width + 1)
            var own = all
            var rows = [UInt64](repeating: 0, count: width + 1)
            for (index, cell) in grid.cells.enumerated() where !grid.isBlank(cell) {
                try MatchCancel.check(every: index)
                all[Int(cell.column)] += 1
                let row = newRow(Int(cell.row))
                guard row > 0 else { continue }
                own[Int(cell.column)] += 1
                rows[Int(cell.column)] &+= MatchHash.mix(UInt64(row))
            }
            return (all, zip(all, own).map { $0 == 0 ? 0 : $1 + 1 }, rows)
        }
        let a = try counts(old, partner.old)
        let b = try counts(new) { partner.new($0) == 0 ? 0 : $0 }
        match.lines.pairGaps(a.own, b.own) { left, right in
            a.all[left] > 2 || b.all[right] > 2 ? nil : a.rows[left] == b.rows[right] ? 0 : 10
        }
        // beyond the last pair the lines stay as far from it as they were; a column of more cells came or went
        let places = ExpectedLines(pairOld: match.lines.pairOld, lastNew: width)
        let lastPair = match.lines.pairOld.lastIndex { $0 != 0 } ?? 0
        for left in stride(from: lastPair + 1, through: width, by: 1) {
            let right = Int(places.after[left])
            guard right > 0, right <= width, match.lines.pairNew[right] == 0, (a.all[left] == 0) != (b.all[right] == 0),
                max(a.all[left], b.all[right]) <= 2
            else { continue }
            match.lines.pair(left, right)
        }
    }
}
