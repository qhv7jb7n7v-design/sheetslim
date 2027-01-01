/// Which sheet is which: by name, then by the number Excel keeps for a sheet and what is in it, then by what is in it.
struct SheetMatcher {
    /// By the old sheet: its partner.
    private(set) var newOfOld: [Int?]
    private(set) var oldOfNew: [Int?]

    /// Share of the values, rare ones counting more, from which two sheets with one number, and with two, are one.
    private static let sameNumber = 0.25
    private static let otherNumber = 0.6

    init(old: BookGrid, new: BookGrid) throws(BookCompareError) {
        newOfOld = [Int?](repeating: nil, count: old.sheets.count)
        oldOfNew = [Int?](repeating: nil, count: new.sheets.count)
        var byName: [String: Int] = [:]
        for (index, sheet) in new.sheets.enumerated() where byName[sheet.name.lowercased()] == nil {
            byName[sheet.name.lowercased()] = index
        }
        for (index, sheet) in old.sheets.enumerated() {
            guard let partner = byName[sheet.name.lowercased()], oldOfNew[partner] == nil else { continue }
            pair(index, partner)
        }
        try pairByContent(old, new)
    }

    private mutating func pair(_ old: Int, _ new: Int) {
        newOfOld[old] = new
        oldOfNew[new] = old
    }

    private struct Candidate {
        var score: Double
        var old: Int
        var new: Int
    }

    private mutating func pairByContent(_ old: BookGrid, _ new: BookGrid) throws(BookCompareError) {
        let freeOld = newOfOld.indices.filter { newOfOld[$0] == nil }
        let freeNew = oldOfNew.indices.filter { oldOfNew[$0] == nil }
        guard !freeOld.isEmpty, !freeNew.isEmpty else { return }
        // sheets made from one template share their headings: a value of many sheets tells little about one
        var table = TokenTable(capacity: 4096)
        var holders: [Int32] = []
        func count(_ book: BookGrid) throws(BookCompareError) -> [[Int32]] {
            var lists: [[Int32]] = []
            for sheet in book.sheets {
                var seen: [Int32] = []
                for (index, cell) in sheet.cells.enumerated() where cell.formula < 0 && cell.value != .empty {
                    try MatchCancel.check(every: index)
                    seen.append(Int32(table.insert(MatchHash.value(cell.value))))
                }
                seen.sort()
                var own: [Int32] = []
                for number in seen where own.last != number { own.append(number) }
                holders += repeatElement(0, count: table.count - holders.count)
                for number in own { holders[Int(number)] += 1 }
                lists.append(own)
            }
            return lists
        }
        let ownOld = try count(old)
        let ownNew = try count(new)
        func likeness(_ a: [Int32], _ b: [Int32]) -> Double {
            var i = 0
            var j = 0
            var common = 0.0
            var all = 0.0
            while i < a.count || j < b.count {
                let left = i < a.count ? a[i] : .max
                let right = j < b.count ? b[j] : .max
                let weight = 1 / Double(max(2, holders[Int(min(left, right))]) - 1)
                all += weight
                if left == right { common += weight }
                if left <= right { i += 1 }
                if right <= left { j += 1 }
            }
            return all == 0 ? 0 : common / all
        }
        var candidates: [Candidate] = []
        for left in freeOld {
            for right in freeNew {
                try MatchCancel.check()
                let a = old.sheets[left]
                let b = new.sheets[right]
                let isOneNumber = a.sheetID == b.sheetID
                guard a.isOpaque == b.isOpaque else { continue }
                // nothing to look at, or nothing in them: only the number tells
                if a.isOpaque || a.isUnread || b.isUnread || (ownOld[left].isEmpty && ownNew[right].isEmpty) {
                    if isOneNumber { candidates.append(Candidate(score: 1, old: left, new: right)) }
                    continue
                }
                let score = likeness(ownOld[left], ownNew[right])
                if score >= (isOneNumber ? Self.sameNumber : Self.otherNumber) {
                    candidates.append(Candidate(score: score + (isOneNumber ? 1 : 0), old: left, new: right))
                }
            }
        }
        candidates.sort { ($1.score, $0.old, $0.new) < ($0.score, $1.old, $1.new) }
        for candidate in candidates where newOfOld[candidate.old] == nil && oldOfNew[candidate.new] == nil {
            pair(candidate.old, candidate.new)
        }
    }

    /// The sheets in the order of the new book; a removed one after its old neighbour.
    func diffs(old: BookGrid, new: BookGrid) -> [(diff: SheetDiff, old: Int?, new: Int?)] {
        // whether a sheet moved is told among the sheets that both books have: an added one moves nobody
        let keeps = MatchOrder.rising(oldOfNew.compactMap { $0.map(Int32.init) })
        var removed: [Int: [Int]] = [:]  // by the old neighbour, -1: none
        var neighbour = -1
        for index in newOfOld.indices {
            if newOfOld[index] == nil { removed[neighbour, default: []].append(index) } else { neighbour = index }
        }
        var result: [(diff: SheetDiff, old: Int?, new: Int?)] = []
        func addRemoved(after neighbour: Int) {
            for index in removed[neighbour] ?? [] {
                let sheet = old.sheets[index]
                var diff = SheetDiff(kind: .removed, oldName: sheet.name, oldIndex: index)
                diff.oldState = sheet.state
                diff.isOpaque = sheet.isOpaque || sheet.isUnread
                result.append((diff, index, nil))
            }
        }
        addRemoved(after: -1)
        var place = 0
        for (index, sheet) in new.sheets.enumerated() {
            guard let partner = oldOfNew[index] else {
                var diff = SheetDiff(kind: .added, newName: sheet.name, newIndex: index)
                diff.newState = sheet.state
                diff.isOpaque = sheet.isOpaque || sheet.isUnread
                result.append((diff, nil, index))
                continue
            }
            let before = old.sheets[partner]
            var diff = SheetDiff(
                kind: .matched, oldName: before.name, newName: sheet.name, oldIndex: partner, newIndex: index)
            diff.isMoved = !keeps[place]
            place += 1
            diff.oldState = before.state
            diff.newState = sheet.state
            diff.isOpaque = before.isOpaque || before.isUnread || sheet.isOpaque || sheet.isUnread
            result.append((diff, partner, index))
            addRemoved(after: partner)
        }
        return result
    }
}
