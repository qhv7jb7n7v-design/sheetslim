/// Pairs lines (rows or columns) by their keys: equal lines have equal keys, 0 is an empty line. Lines are numbered
/// from 1, as in a sheet; `pairOld[line]` is the partner among the new ones, 0: none.
struct LinePairs {
    var keysOld: [UInt64]
    var keysNew: [UInt64]
    var pairOld: [Int32]
    var pairNew: [Int32]
    /// Empty lines that came or went: the lines behind them moved on, and nothing else tells why.
    var blankOld: [Int] = []
    var blankNew: [Int] = []

    /// Index 0 of the keys is not a line.
    init(keysOld: [UInt64], keysNew: [UInt64]) {
        self.keysOld = keysOld
        self.keysNew = keysNew
        pairOld = [Int32](repeating: 0, count: keysOld.count)
        pairNew = [Int32](repeating: 0, count: keysNew.count)
    }

    var lastOld: Int { keysOld.count - 1 }
    var lastNew: Int { keysNew.count - 1 }

    @inline(__always)
    mutating func pair(_ old: Int, _ new: Int) {
        pairOld[old] = Int32(new)
        pairNew[new] = Int32(old)
    }

    /// Makes both lists one length, with empty lines.
    mutating func widen() {
        let last = max(lastOld, lastNew)
        keysOld += repeatElement(0, count: last - lastOld)
        keysNew += repeatElement(0, count: last - lastNew)
        pairOld += repeatElement(0, count: keysOld.count - pairOld.count)
        pairNew += repeatElement(0, count: keysNew.count - pairNew.count)
    }

    func freeOld() -> [Int] { (0...lastOld).filter { keysOld[$0] != 0 && pairOld[$0] == 0 } }
    func freeNew() -> [Int] { (0...lastNew).filter { keysNew[$0] != 0 && pairNew[$0] == 0 } }

    /// The equal beginning and the equal end of the two sheets: an equal line elsewhere is not looked for there.
    /// `isEqual` looks closer where a key says little.
    mutating func pairEnds(isEqual: (Int, Int) -> Bool = { _, _ in true }) {
        for step in [1, -1] {
            var old = step == 1 ? 1 : lastOld
            var new = step == 1 ? 1 : lastNew
            while old > 0, old <= lastOld, new > 0, new <= lastNew, keysOld[old] == keysNew[new], pairOld[old] == 0,
                pairNew[new] == 0, keysOld[old] == 0 || isEqual(old, new)
            {
                if keysOld[old] != 0 { pair(old, new) }
                old += step
                new += step
            }
        }
    }

    /// Lines of one book that are the same in everything may change their partners: in order, nothing seems moved.
    /// The keys are of the whole line; 0: not to be touched.
    mutating func uncross(_ oldKeys: [UInt64], _ newKeys: [UInt64]) {
        Self.uncross(oldKeys, &pairOld)
        pairNew = Self.inverse(pairOld, count: pairNew.count)
        Self.uncross(newKeys, &pairNew)
        pairOld = Self.inverse(pairNew, count: pairOld.count)
    }

    private static func uncross(_ keys: [UInt64], _ pairs: inout [Int32]) {
        let lines = pairs.indices.filter { pairs[$0] != 0 && keys[$0] != 0 }
        var table = TokenTable(capacity: lines.count)
        let groups = FlatLists.grouped(
            lines.count, lines.map { (list: Int32(table.insert(keys[$0])), item: Int32($0)) })
        for number in 0..<table.count where groups[number].count > 1 {
            let partners = groups[number].map { pairs[Int($0)] }.sorted()
            for (line, partner) in zip(groups[number], partners) { pairs[Int(line)] = partner }
        }
    }

    private static func inverse(_ pairs: [Int32], count: Int) -> [Int32] {
        var inverse = [Int32](repeating: 0, count: count)
        for line in pairs.indices where pairs[line] != 0 { inverse[Int(pairs[line])] = Int32(line) }
        return inverse
    }

    /// Whether some pairs stand in another order than their partners.
    var isCrossed: Bool {
        var last: Int32 = 0
        for partner in pairOld where partner != 0 {
            if partner < last { return true }
            last = partner
        }
        return false
    }

    /// Lines without a partner whose key stands once in each book.
    mutating func pairUnique(_ oldKeys: [UInt64], _ newKeys: [UInt64]) {
        var table = TokenTable(capacity: 1024)
        // the line, or -1 when there are more of them
        var oldAt: [Int32] = []
        var newAt: [Int32] = []
        for line in stride(from: 1, through: lastOld, by: 1) where oldKeys[line] != 0 && pairOld[line] == 0 {
            let number = table.insert(oldKeys[line])
            if number == oldAt.count { oldAt.append(Int32(line)) } else { oldAt[number] = -1 }
        }
        newAt = [Int32](repeating: 0, count: oldAt.count)
        for line in stride(from: 1, through: lastNew, by: 1) where newKeys[line] != 0 && pairNew[line] == 0 {
            guard let number = table.find(newKeys[line]) else { continue }
            newAt[number] = newAt[number] == 0 ? Int32(line) : -1
        }
        for number in oldAt.indices where oldAt[number] > 0 && newAt[number] > 0 {
            pair(Int(oldAt[number]), Int(newAt[number]))
        }
    }

    /// From every pair, and from both ends of the sheet, on to the neighbours while they are equal. An edited line is
    /// stepped over if `isAlike` and the line behind it is equal again.
    mutating func extend(isAlike: (Int, Int) -> Bool) {
        let anchors = pairOld.indices.filter { pairOld[$0] != 0 }
        for old in anchors {
            walk(from: old, Int(pairOld[old]), step: 1, isAlike)
            walk(from: old, Int(pairOld[old]), step: -1, isAlike)
        }
        walk(from: 0, 0, step: 1, isAlike)
        walk(from: lastOld + 1, lastNew + 1, step: -1, isAlike)
    }

    private mutating func walk(from old: Int, _ new: Int, step: Int, _ isAlike: (Int, Int) -> Bool) {
        var old = old + step
        var new = new + step
        while old > 0, old <= lastOld, new > 0, new <= lastNew, pairOld[old] == 0, pairNew[new] == 0 {
            if keysOld[old] == keysNew[new] {
                if keysOld[old] != 0 { pair(old, new) }
            } else {
                let next = old + step
                let nextNew = new + step
                if keysOld[old] != 0, keysNew[new] != 0, next > 0, next <= lastOld, nextNew > 0, nextNew <= lastNew,
                    keysOld[next] != 0, keysOld[next] == keysNew[nextNew], isAlike(old, new)
                {
                    pair(old, new)
                } else if let skip = skip(old, new, step) {
                    old += skip.old * step
                    new += skip.new * step
                    continue
                } else {
                    return
                }
            }
            old += step
            new += step
        }
    }

    /// Lines that came or went right here, if the lines behind them are equal again: among many equal lines there is
    /// no other way past them.
    private func skip(_ old: Int, _ new: Int, _ step: Int) -> (old: Int, new: Int)? {
        for count in 1...4 {
            if runs(old, new + count * step, step) { return (0, count) }
            if runs(old + count * step, new, step) { return (count, 0) }
        }
        return nil
    }

    private func runs(_ old: Int, _ new: Int, _ step: Int) -> Bool {
        for index in 0..<3 {
            let old = old + index * step
            let new = new + index * step
            guard old > 0, old <= lastOld, new > 0, new <= lastNew, keysOld[old] != 0, keysOld[old] == keysNew[new],
                pairOld[old] == 0, pairNew[new] == 0
            else { return false }
        }
        return true
    }

    /// Equal lines that are left, in their order; where one book has more of them, those nearest to the place the
    /// neighbours tell.
    mutating func pairEqual() {
        let old = freeOld()
        guard !old.isEmpty else { return }
        var table = TokenTable(capacity: old.count)
        let oldPairs = old.map { (list: Int32(table.insert(keysOld[$0])), item: Int32($0)) }
        let newPairs = freeNew().compactMap { line -> (list: Int32, item: Int32)? in
            table.find(keysNew[line]).map { (list: Int32($0), item: Int32(line)) }
        }
        guard !newPairs.isEmpty else { return }
        let oldLists = FlatLists.grouped(table.count, oldPairs)
        let newLists = FlatLists.grouped(table.count, newPairs)
        let places = ExpectedLines(pairOld: pairOld, lastNew: lastNew)
        for number in 0..<table.count {
            let a = Array(oldLists[number])
            let b = Array(newLists[number])
            if a.count == b.count || !a.count.times(b.count, isAtMost: 16_384) {
                for (old, new) in zip(a, b) { pair(Int(old), Int(new)) }
            } else if !a.isEmpty, !b.isEmpty {
                for (i, j) in Self.nearest(a.map { places.after[Int($0)] }, b) { pair(Int(a[i]), Int(b[j])) }
            }
        }
    }

    /// Pairs all of the shorter list, without crossing, with the least sum of distances.
    private static func nearest(_ a: [Int32], _ b: [Int32]) -> [(Int, Int)] {
        let isSwapped = a.count > b.count
        let short = isSwapped ? b : a
        let long = isSwapped ? a : b
        let width = long.count + 1
        let unset = Int.max / 2
        var cost = [Int](repeating: unset, count: (short.count + 1) * width)
        for j in 0..<width { cost[j] = 0 }
        for i in 1...short.count {
            for j in stride(from: i, to: width, by: 1) {
                let taken = cost[(i - 1) * width + j - 1] + abs(Int(short[i - 1]) - Int(long[j - 1]))
                cost[i * width + j] = min(cost[i * width + j - 1], taken)
            }
        }
        var result: [(Int, Int)] = []
        var i = short.count
        var j = long.count
        while i > 0 {
            if j > i, cost[i * width + j] == cost[i * width + j - 1] {
                j -= 1
            } else {
                result.append(isSwapped ? (j - 1, i - 1) : (i - 1, j - 1))
                i -= 1
                j -= 1
            }
        }
        return result
    }
}

/// Where a line without a partner would stand in the new book: right after the pair before it, or right before the
/// pair behind it.
struct ExpectedLines {
    private(set) var after: [Int32]
    private(set) var before: [Int32]

    /// `skips`: pairs that tell nothing about their neighbours (moved lines).
    init(pairOld: [Int32], lastNew: Int, skips: [Bool]? = nil) {
        after = [Int32](repeating: 0, count: pairOld.count)
        before = after
        var shift: Int32 = 0
        for line in pairOld.indices {
            if pairOld[line] != 0, skips?[line] != true { shift = pairOld[line] - Int32(line) }
            after[line] = Int32(line) + shift
        }
        shift = Int32(lastNew - (pairOld.count - 1))
        for line in pairOld.indices.reversed() {
            if pairOld[line] != 0, skips?[line] != true { shift = pairOld[line] - Int32(line) }
            before[line] = Int32(line) + shift
        }
    }
}

/// Which line of the old sheet is which line of the new one, empty lines between the pairs included: what a
/// reference is read by.
final class LineMap {
    /// Every line is where it was, and no line came or went.
    let isSteady: Bool
    let hasMoves: Bool
    /// By the old line: it is out of the longest chain that kept its order.
    let isMoved: [Bool]
    /// Pairs of lines that are not empty.
    let pairOld: [Int32]
    let pairNew: [Int32]
    private(set) var expected: ExpectedLines
    /// Empty lines that came or went between lines with values.
    var blankOld: Set<Int>
    var blankNew: Set<Int>

    private var forward: [Int32]
    private var inverse: [Int32]
    private let lastOld: Int
    private let lastNew: Int
    /// The last lines with something in them; 0: there is none.
    private let endOld: Int
    private let endNew: Int
    private let limit: Int
    /// How far the empty lines below the last pair went.
    private let tail: Int
    /// How much longer the new sheet is.
    private let growth: Int
    private var forwardTree: SpanTree?
    private var inverseTree: SpanTree?

    init(_ source: LinePairs, limit: Int) {
        var lines = source
        lines.widen()
        growth = source.lastNew - source.lastOld
        pairOld = lines.pairOld
        pairNew = lines.pairNew
        lastOld = lines.lastOld
        lastNew = lines.lastNew
        endOld = lines.keysOld.lastIndex { $0 != 0 } ?? 0
        endNew = lines.keysNew.lastIndex { $0 != 0 } ?? 0
        self.limit = limit
        blankOld = Set(source.blankOld)
        blankNew = Set(source.blankNew)
        let paired = lines.pairOld.indices.filter { lines.pairOld[$0] != 0 }
        let keeps = MatchOrder.rising(paired.map { lines.pairOld[$0] })
        var isMoved = [Bool](repeating: false, count: lines.pairOld.count)
        for (index, line) in paired.enumerated() where !keeps[index] { isMoved[line] = true }
        self.isMoved = isMoved
        hasMoves = keeps.contains(false)
        let expected = ExpectedLines(pairOld: lines.pairOld, lastNew: lines.lastNew, skips: isMoved)
        self.expected = expected
        tail = Int(expected.after[lines.lastOld]) - lines.lastOld

        var steady = lines.lastOld == lines.lastNew
        if steady {
            for line in stride(from: 1, through: lines.lastOld, by: 1)
            where lines.pairOld[line] != Int32(line) && (lines.keysOld[line] != 0 || lines.keysNew[line] != 0) {
                steady = false
                break
            }
        }
        isSteady = steady
        forward = steady ? [] : lines.pairOld
        inverse = steady ? [] : lines.pairNew
        guard !steady else { return }
        for line in stride(from: 1, through: lastOld, by: 1)
        where lines.keysOld[line] == 0 && forward[line] == 0 && !blankOld.contains(line) {
            for place in [Int(expected.after[line]), Int(expected.before[line])]
            where place > 0 && place <= lastNew && lines.keysNew[place] == 0 && inverse[place] == 0
                && !blankNew.contains(place)
            {
                forward[line] = Int32(place)
                inverse[place] = Int32(line)
                break
            }
        }
    }

    /// The line in the new sheet; 0: it is gone.
    func new(_ line: Int) -> Int {
        if isSteady { return line }
        if line <= lastOld { return line > 0 ? Int(forward[line]) : 0 }
        return line + tail > lastNew ? min(line + tail, limit) : 0
    }

    /// The line in the old sheet; 0: it was not there.
    func old(_ line: Int) -> Int {
        if isSteady { return line }
        if line <= lastNew { return line > 0 ? Int(inverse[line]) : 0 }
        return line - tail > lastOld ? min(line - tail, limit) : 0
    }

    /// The line went, or nothing is left in it and behind it: whether the last line was removed or only cleared
    /// cannot be told.
    func isGone(old line: Int) -> Bool {
        let place = new(line)
        return place == 0 || (line <= endOld && endNew > 0 && place > endNew)
    }

    /// The same from the other side: the line came, or is the first one behind what was filled.
    func isNew(_ line: Int) -> Bool {
        let place = old(line)
        return place == 0 || (line <= endNew && endOld > 0 && place > endOld)
    }

    /// Whether a reference to `old` became a reference to `new` by itself.
    func isSame(_ old: Int, _ new: Int) -> Bool {
        if isSteady { return old == new }
        let place = self.new(old)
        if place == new { return true }
        if old > lastOld, new > lastNew { return new == old || new == old + growth }
        // a line that lost its partner: what was typed over the whole of it is still at its place
        guard place == 0, self.old(new) == 0 else { return false }
        if old > lastOld { return new == old || new == old + tail || new == old + growth }
        return new == old || new == Int(expected.after[old]) || new == Int(expected.before[old])
    }

    /// Whether two ranges hold the same lines; those that came or went do not count.
    func isSame(_ old: ClosedRange<Int>, _ new: ClosedRange<Int>) -> Bool {
        if isSteady { return old == new }
        if old.lowerBound > lastOld || new.lowerBound > lastNew {
            return isSame(old.lowerBound, new.lowerBound) && isSame(old.upperBound, new.upperBound)
        }
        let went = span(&forwardTree, forward, old.lowerBound, min(old.upperBound, lastOld))
        if let went, went.low < new.lowerBound || went.high > new.upperBound { return false }
        let came = span(&inverseTree, inverse, new.lowerBound, min(new.upperBound, lastNew))
        if let came, came.low < old.lowerBound || came.high > old.upperBound { return false }
        if went == nil, came == nil {
            return isSame(old.lowerBound, new.lowerBound) && isSame(old.upperBound, new.upperBound)
        }
        // the empty part below the data
        let end = old.upperBound
        let newEnd = new.upperBound
        if end >= limit || newEnd >= limit { return end >= limit && newEnd >= limit }
        switch (end > lastOld, newEnd > lastNew) {
        case (false, false): return true
        case (true, true): return newEnd == end + tail || newEnd == end || newEnd == end + growth
        case (true, false): return newEnd >= end + tail
        case (false, true): return newEnd - tail <= end
        }
    }

    private func span(_ tree: inout SpanTree?, _ values: [Int32], _ from: Int, _ to: Int) -> (low: Int, high: Int)? {
        guard from <= to else { return nil }
        if to - from < 16 {
            var low = Int32.max
            var high: Int32 = 0
            for line in from...to where values[line] != 0 {
                low = min(low, values[line])
                high = max(high, values[line])
            }
            return high == 0 ? nil : (Int(low), Int(high))
        }
        let built = tree ?? SpanTree(values)
        tree = built
        return built.span(from, to)
    }
}

/// The least and the greatest partner of any run of lines in a few steps: a sheet may hold a million sums over a
/// million rows.
private struct SpanTree {
    private let size: Int
    private var low: [Int32]
    private var high: [Int32]

    init(_ values: [Int32]) {
        size = values.count
        low = [Int32](repeating: .max, count: size) + values.map { $0 == 0 ? .max : $0 }
        high = [Int32](repeating: 0, count: size) + values
        for node in stride(from: size - 1, to: 0, by: -1) {
            low[node] = min(low[2 * node], low[2 * node + 1])
            high[node] = max(high[2 * node], high[2 * node + 1])
        }
    }

    func span(_ from: Int, _ to: Int) -> (low: Int, high: Int)? {
        var left = from + size
        var right = to + size + 1
        var least = Int32.max
        var greatest: Int32 = 0
        while left < right {
            if left & 1 == 1 {
                least = min(least, low[left])
                greatest = max(greatest, high[left])
                left += 1
            }
            if right & 1 == 1 {
                right -= 1
                least = min(least, low[right])
                greatest = max(greatest, high[right])
            }
            left /= 2
            right /= 2
        }
        return greatest == 0 ? nil : (Int(least), Int(greatest))
    }
}
