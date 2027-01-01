/// What is left between two neighbouring pairs (design 10.1, section 5): as many lines came as the pair behind the gap
/// went down, and not more. Empty lines keep their partners; cells typed into an empty line, or cleared in it, are
/// no line that came or went.
extension LinePairs {
    /// Steps of laying one gap against its partner; a larger one is laid only when both parts are equally long.
    private static let gapWork = 40_000
    private static let lineCost: Int32 = 100_000
    /// An empty line that came or went is seen by nobody: only when nothing else fits.
    private static let emptyCost: Int32 = 150_000

    /// `filledOld`, `filledNew`: cells with a value by the line.
    /// Behind the last pair nothing tells how far the lines went, so the lines there stay as they are.
    mutating func pairGaps(_ filledOld: [Int32], _ filledNew: [Int32]) {
        let paired = pairOld.indices.filter { pairOld[$0] != 0 }
        let keeps = MatchOrder.rising(paired.map { pairOld[$0] })
        var found: [(old: Int, new: Int)] = []
        var old = 0
        var new = 0
        for (index, line) in paired.enumerated() where keeps[index] {
            let partner = Int(pairOld[line])
            // lines that moved away or came from elsewhere have their partners
            let a = (old + 1..<max(old + 1, line)).filter { pairOld[$0] == 0 }
            let b = (new + 1..<max(new + 1, partner)).filter { pairNew[$0] == 0 }
            if a.contains(where: { filledOld[$0] > 0 }) || b.contains(where: { filledNew[$0] > 0 }) {
                found += Self.lay(a.map { ($0, filledOld[$0]) }, b.map { ($0, filledNew[$0]) })
            }
            old = line
            new = partner
        }
        for (old, new) in found { pair(old, new) }
    }

    private typealias Line = (line: Int, filled: Int32)

    private static func lay(_ a: [Line], _ b: [Line]) -> [(old: Int, new: Int)] {
        if a.isEmpty || b.isEmpty { return [] }
        func isFill(_ old: Line, _ new: Line) -> Bool { (old.filled == 0) != (new.filled == 0) }
        guard a.count.times(b.count, isAtMost: gapWork) else {
            return a.count == b.count ? zip(a, b).filter(isFill).map { ($0.line, $1.line) } : []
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
                var cost = row[j - 1] + alone(b[j - 1])
                var step: UInt8 = 2
                if above[j] + alone(a[i - 1]) < cost {
                    cost = above[j] + alone(a[i - 1])
                    step = 1
                }
                let filled = (a[i - 1].filled, b[j - 1].filled)
                // two lines with values and nothing in common: one went, another one came
                if filled.0 == 0 || filled.1 == 0 {
                    let both = filled == (0, 0) ? 0 : lineCost + min(filled.0 + filled.1, 9_999)
                    if above[j - 1] + both <= cost {
                        cost = above[j - 1] + both
                        step = 0
                    }
                }
                row[j] = cost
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
                if isFill(a[i], b[j]) { found.append((a[i].line, b[j].line)) }
            case 1: i -= 1
            default: j -= 1
            }
        }
        return found
    }
}
