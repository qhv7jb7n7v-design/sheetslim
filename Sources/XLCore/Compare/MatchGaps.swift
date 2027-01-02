/// What is left between two neighbouring pairs (design 10.1, section 5): as many lines came as the pair behind the gap
/// went down, and not more. Empty lines keep their partners; cells typed into an empty line, or cleared in it, are
/// no line that came or went.
extension LinePairs {
    /// Steps of laying one gap against its partner; a larger one is laid only when both parts are equally long.
    private static let gapWork = 40_000
    private static let lineCost: Int32 = 100_000
    /// An empty line that came or went is seen by nobody: only when nothing else fits.
    private static let emptyCost: Int32 = 150_000

    private static let movesLimit = 2

    /// `filledOld`, `filledNew`: cells with a value by the line.
    /// Behind the last pair nothing tells how far the lines went, so the lines there stay as they are.
    /// `shortCost`: of two lines with so few cells that standing at one place may make them one that was edited: the
    /// less, the more likely; nil: they are two.
    /// `isNamed`: a key names the lines, so that one without a partner is never the same as another.
    mutating func pairGaps(
        _ filledOld: [Int32], _ filledNew: [Int32], isNamed: Bool = false,
        shortCost: (Int, Int) -> Int32? = { _, _ in nil }
    ) {
        let paired = pairOld.indices.filter { pairOld[$0] != 0 }
        let keeps = MatchOrder.rising(paired.map { pairOld[$0] })
        var found: [(old: Int, new: Int)] = []
        blankOld = []
        blankNew = []
        // after sorting, empty lines stand anywhere: their number between two pairs says nothing
        if keeps.count(where: { !$0 }) > Self.movesLimit { return }
        var old = 0
        var new = 0
        for (index, line) in paired.enumerated() where keeps[index] {
            let partner = Int(pairOld[line])
            defer {
                old = line
                new = partner
            }
            if line - old == 1, partner - new == 1 { continue }
            // lines that moved away or came from elsewhere have their partners
            let a = (old + 1..<max(old + 1, line)).filter { pairOld[$0] == 0 }
            let b = (new + 1..<max(new + 1, partner)).filter { pairNew[$0] == 0 }
            let pairs = isNamed ? [] : Self.lay(a.map { ($0, filledOld[$0]) }, b.map { ($0, filledNew[$0]) }, shortCost)
            found += pairs
            // where lines moved, the empty ones they left or took say nothing
            guard a.count == line - old - 1, b.count == partner - new - 1, a.count != b.count else { continue }
            let taken = (old: Set(pairs.map(\.old)), new: Set(pairs.map(\.new)))
            let aloneOld = a.filter { filledOld[$0] > 0 && !taken.old.contains($0) }.count
            let aloneNew = b.filter { filledNew[$0] > 0 && !taken.new.contains($0) }.count
            // what is left of the difference when the lines with values are taken off
            let count = (b.count - aloneNew) - (a.count - aloneOld)
            if a.count > b.count, count < 0 {
                blankOld += a.filter { filledOld[$0] == 0 && !taken.old.contains($0) }.suffix(-count)
            } else if a.count < b.count, count > 0 {
                blankNew += b.filter { filledNew[$0] == 0 && !taken.new.contains($0) }.suffix(count)
            }
        }
        for (old, new) in found { pair(old, new) }
    }

    private typealias Line = (line: Int, filled: Int32)

    private static func lay(_ a: [Line], _ b: [Line], _ shortCost: (Int, Int) -> Int32?) -> [(old: Int, new: Int)] {
        if a.isEmpty || b.isEmpty || !a.contains(where: { $0.filled > 0 }) && !b.contains(where: { $0.filled > 0 }) {
            return []
        }
        /// Nil: two lines with values and nothing in common, so one went and another one came.
        func cost(_ old: Line, _ new: Line) -> Int32? {
            if old.filled == 0, new.filled == 0 { return 0 }
            if old.filled == 0 || new.filled == 0 { return lineCost + min(old.filled + new.filled, 9_999) }
            return max(old.filled, new.filled) <= 4 ? shortCost(old.line, new.line).map { lineCost + $0 } : nil
        }
        func isLaid(_ old: Line, _ new: Line) -> Bool {
            (old.filled == 0) != (new.filled == 0) || cost(old, new) != nil && old.filled > 0
        }
        guard a.count.times(b.count, isAtMost: gapWork) else {
            return a.count == b.count ? zip(a, b).filter(isLaid).map { ($0.line, $1.line) } : []
        }
        func alone(_ line: Line) -> Int32 { line.filled > 0 ? lineCost : emptyCost }
        let width = b.count + 1
        // 0: both, 1: the old line went, 2: the new line came
        var steps = [UInt8](repeating: 0, count: (a.count + 1) * width)
        var above = [Int32](repeating: 0, count: width)
        for j in 1..<width {
            above[j] = above[j - 1] + alone(b[j - 1])
            steps[j] = 2
        }
        for i in 1...a.count {
            var row = [Int32](repeating: 0, count: width)
            row[0] = above[0] + alone(a[i - 1])
            steps[i * width] = 1
            for j in 1..<width {
                var best = row[j - 1] + alone(b[j - 1])
                var step: UInt8 = 2
                if above[j] + alone(a[i - 1]) < best {
                    best = above[j] + alone(a[i - 1])
                    step = 1
                }
                if let both = cost(a[i - 1], b[j - 1]), above[j - 1] + both <= best {
                    best = above[j - 1] + both
                    step = 0
                }
                row[j] = best
                steps[i * width + j] = step
            }
            above = row
        }
        var found: [(old: Int, new: Int)] = []
        var i = a.count
        var j = b.count
        while i > 0 || j > 0 {
            switch steps[i * width + j] {
            case 0:
                i -= 1
                j -= 1
                if isLaid(a[i], b[j]) { found.append((a[i].line, b[j].line)) }
            case 1: i -= 1
            default: j -= 1
            }
        }
        return found
    }
}
