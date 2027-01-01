/// The cells of a sheet with a flat index by row. Cells out of the limits of a sheet are left out: no address of them
/// can be shown.
struct GridIndex {
    static let rowLimit = 1_048_576
    static let columnLimit = 16_384

    let cells: [GridCell]
    /// Cells of row `r`: `starts[r]..<starts[r + 1]`.
    private let starts: [Int32]
    let lastRow: Int
    let lastColumn: Int
    /// The number of the text "": a cell that holds it is empty to a person.
    let noText: Int32

    init(_ source: [GridCell], noText: Int32) {
        var isOrdered = true
        var lastKey = -1
        for cell in source {
            let key = Int(cell.row) << 16 | Int(cell.column)
            if key <= lastKey || cell.row < 1 || cell.row > Self.rowLimit || cell.column < 1
                || cell.column > Self.columnLimit
            {
                isOrdered = false
                break
            }
            lastKey = key
        }
        cells = isOrdered ? source : Self.ordered(source)
        lastRow = Int(cells.last?.row ?? 0)
        var starts = [Int32](repeating: 0, count: lastRow + 2)
        var column: Int32 = 0
        for cell in cells {
            starts[Int(cell.row) + 1] += 1
            column = max(column, cell.column)
        }
        for row in stride(from: 1, to: starts.count, by: 1) { starts[row] += starts[row - 1] }
        self.starts = starts
        lastColumn = Int(column)
        self.noText = noText
    }

    private static func ordered(_ source: [GridCell]) -> [GridCell] {
        let inside = source.enumerated().filter {
            (1...Int32(rowLimit)).contains($0.element.row) && (1...Int32(columnLimit)).contains($0.element.column)
        }.sorted {
            ($0.element.row, $0.element.column, $0.offset) < ($1.element.row, $1.element.column, $1.offset)
        }
        var cells: [GridCell] = []
        for (_, cell) in inside where cells.last?.row != cell.row || cells.last?.column != cell.column {
            cells.append(cell)
        }
        return cells
    }

    @inline(__always)
    func range(ofRow row: Int) -> Range<Int> {
        row >= 1 && row <= lastRow ? Int(starts[row])..<Int(starts[row + 1]) : 0..<0
    }

    /// Without a value and without a formula: it is here for its look only.
    @inline(__always)
    func isBlank(_ cell: GridCell) -> Bool {
        guard cell.formula < 0 else { return false }
        switch cell.value {
        case .empty: return true
        case .text(let text): return text == noText
        default: return false
        }
    }

    func cell(row: Int, column: Int) -> GridCell? {
        var range = range(ofRow: row)
        while !range.isEmpty {
            let middle = (range.lowerBound + range.upperBound) / 2
            let at = Int(cells[middle].column)
            if at == column { return cells[middle] }
            range = at < column ? (middle + 1)..<range.upperBound : range.lowerBound..<middle
        }
        return nil
    }
}
