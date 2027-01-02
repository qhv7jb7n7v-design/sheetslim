import XLCore

/// Neighbouring cells of one column or one row of the new sheet with one and the same edit (design 10.2, З-10). Only
/// for the eyes: the comparison and its JSON have every cell.
struct CompareStretch {
    enum Direction { case down, right }

    /// In the order of the sheet; one cell alone is a stretch too.
    let cells: [CellDiff]
    let direction: Direction

    var isOne: Bool { cells.count == 1 }

    /// Fewer stay lines of their own.
    static let least = 3

    /// - Parameter cells: as `SheetDiff` lists them, by row and then by column. In another order there are only more
    ///   stretches.
    static func all(_ cells: [CellDiff]) -> [CompareStretch] {
        guard cells.count >= least else { return cells.map { CompareStretch(cells: [$0], direction: .down) } }
        let edits = edits(of: cells)
        // how long the run is that each cell stands in, along the column and along the row
        let down = lengths(cells, edits, along: \.column, from: \.row)
        let right = lengths(cells, edits, along: \.row, from: \.column)
        // the longer run takes the cell; what it leaves in pieces may still be one in the other direction
        var groups = [Int?](repeating: nil, count: cells.count)
        var found: [(places: [Int], direction: Direction)] = []
        func take(_ direction: Direction, _ isFree: (Int) -> Bool) {
            let runs =
                direction == .down
                ? runs(cells, edits, along: \.column, from: \.row, isFree)
                : runs(cells, edits, along: \.row, from: \.column, isFree)
            for run in runs where run.count >= least {
                for place in run { groups[place] = found.count }
                found.append((run, direction))
            }
        }
        take(.down) { down[$0] >= right[$0] }
        take(.right) { groups[$0] == nil }
        take(.down) { groups[$0] == nil }

        var stretches: [CompareStretch] = []
        for (place, cell) in cells.enumerated() {
            guard let group = groups[place] else {
                stretches.append(CompareStretch(cells: [cell], direction: .down))
                continue
            }
            // where its first cell stands
            guard found[group].places.first == place else { continue }
            stretches.append(
                CompareStretch(cells: found[group].places.map { cells[$0] }, direction: found[group].direction))
        }
        return stretches
    }

    private static func lengths(
        _ cells: [CellDiff], _ edits: [Int], along line: KeyPath<CompareAddress, Int>,
        from place: KeyPath<CompareAddress, Int>
    ) -> [Int] {
        var lengths = [Int](repeating: 1, count: cells.count)
        for run in runs(cells, edits, along: line, from: place, { _ in true }) {
            for cell in run { lengths[cell] = run.count }
        }
        return lengths
    }

    /// Cells next to one another in a line, with the same edit. One pass: for each line only its last run may go on.
    private static func runs(
        _ cells: [CellDiff], _ edits: [Int], along line: KeyPath<CompareAddress, Int>,
        from place: KeyPath<CompareAddress, Int>, _ isFree: (Int) -> Bool
    ) -> [[Int]] {
        var runs: [[Int]] = []
        var open: [Int: Int] = [:]
        for (number, cell) in cells.enumerated() where isFree(number) {
            let key = cell.new[keyPath: line]
            if let run = open[key], let last = runs[run].last, edits[last] == edits[number],
                cells[last].new[keyPath: place] + 1 == cell.new[keyPath: place]
            {
                runs[run].append(number)
            } else {
                open[key] = runs.count
                runs.append([number])
            }
        }
        return runs
    }

    // MARK: what is the same edit

    private struct Edit: Hashable {
        let kind: CellDiff.Kind
        let before, after: Side
    }

    private enum Side: Hashable {
        /// Only that it looks different is known.
        case look
        /// Its result is its own in every cell.
        case formula([UInt8])
        case empty
        /// By the bits: two numbers that are shown alike may differ.
        case number(UInt64, CompareNumberKind)
        /// By the bytes: two spellings of one letter are equal strings.
        case text([UInt8])
        case boolean(Bool)
        case error([UInt8])
    }

    /// A number for each edit: equal numbers are equal edits.
    private static func edits(of cells: [CellDiff]) -> [Int] {
        var numbers: [Edit: Int] = [:]
        return cells.map { cell in
            let edit =
                cell.kind == .format
                ? Edit(kind: .format, before: .look, after: .look)
                : Edit(kind: cell.kind, before: side(cell.before, at: cell.old), after: side(cell.after, at: cell.new))
            if let number = numbers[edit] { return number }
            numbers[edit] = numbers.count
            return numbers.count - 1
        }
    }

    private static func side(_ cell: CompareCell, at address: CompareAddress) -> Side {
        if let formula = cell.formula { return .formula(CompareFormulaShape.bytes(formula, at: address)) }
        return switch cell.value {
        case .empty: .empty
        case .number(let number): .number(number.bitPattern, cell.numberKind)
        case .text(let text): .text(Array(text.utf8))
        case .boolean(let flag): .boolean(flag)
        case .error(let code): .error(Array(code.utf8))
        }
    }

    // MARK: where it is

    /// "A2:A3799"
    var place: String { Self.range(cells.map(\.new)) }

    /// "B2:B3799": where the cells were, if all of them have moved by the same distance; nil: they have not moved, or
    /// each in its own way.
    var oldPlace: String? {
        guard let first = cells.first, first.old != first.new else { return nil }
        let isOne = cells.allSatisfy {
            $0.new.row - $0.old.row == first.new.row - first.old.row
                && $0.new.column - $0.old.column == first.new.column - first.old.column
        }
        return isOne ? Self.range(cells.map(\.old)) : nil
    }

    private static func range(_ cells: [CompareAddress]) -> String {
        guard let first = cells.first, let last = cells.last else { return "" }
        return first == last ? first.text : first.text + ":" + last.text
    }
}
