/// Words by which a person finds a cell: the first text of its row, the heading of its column. Where it is not clear
/// what the heading is, there is none: a wrong one is worse.
struct SheetLabels {
    private let grid: GridIndex
    private let pool: ComparePool
    /// By the row: the row with the headings of its table, 0: none.
    private let headings: [Int32]

    init(_ grid: GridIndex, pool: ComparePool) {
        self.grid = grid
        self.pool = pool
        headings = Self.headings(grid)
    }

    private enum Row { case empty, title, words, data }

    /// More rows than this above the first number are a table of texts, not a heading.
    private static let headingLimit = 3

    private static func headings(_ grid: GridIndex) -> [Int32] {
        var headings = [Int32](repeating: 0, count: grid.lastRow + 1)
        var above = 0  // rows without numbers since the last empty one; -1: the table has begun
        var current: Int32 = 0
        var kind = grid.lastRow > 0 ? Self.kind(grid, 1) : .empty
        for row in stride(from: 1, through: grid.lastRow, by: 1) {
            let next = row < grid.lastRow ? Self.kind(grid, row + 1) : .empty
            headings[row] = current
            switch kind {
            case .empty:
                above = 0
                current = 0
            case .title:
                if above >= 0 { above += 1 }
            case .words where above < 0:
                // the heading of another table right below, or a line of words: not clear which
                if next == .data, grid.range(ofRow: row).count > 2, hasOnlyOwnTexts(grid, row) { current = 0 }
            case .words:
                above += 1
                if next == .data, above <= headingLimit { current = Int32(row) }
            case .data:
                above = -1
            }
            kind = next
        }
        return headings
    }

    /// Words: two cells at least, all of them texts or years.
    private static func kind(_ grid: GridIndex, _ row: Int) -> Row {
        var cells = 0
        var texts = 0
        var years = 0
        for index in grid.range(ofRow: row) where !grid.isBlank(grid.cells[index]) {
            let cell = grid.cells[index]
            cells += 1
            if cell.formula >= 0 { continue }
            if case .text = cell.value { texts += 1 }
            if year(cell) != nil { years += 1 }
        }
        if cells == 0 { return .empty }
        if cells == 1, texts == 1 { return .title }
        return cells > 1 && texts > 0 && texts + years == cells && years != 1 ? .words : .data
    }

    private static func hasOnlyOwnTexts(_ grid: GridIndex, _ row: Int) -> Bool {
        var seen: Set<GridValue> = []
        for index in grid.range(ofRow: row) where !grid.isBlank(grid.cells[index]) {
            guard seen.insert(grid.cells[index].value).inserted else { return false }
        }
        return true
    }

    private static func year(_ cell: GridCell) -> Int? {
        guard case .number(let number) = cell.value, cell.numberKind == .general, number >= 1900, number <= 2100
        else { return nil }
        let year = Int(number)
        return Double(year) == number ? year : nil
    }

    /// The first text of the row that is not in `column` itself.
    func row(_ row: Int, except column: Int) -> String? {
        for index in grid.range(ofRow: row) {
            let cell = grid.cells[index]
            guard Int(cell.column) != column, case .text(let number) = cell.value else { continue }
            let text = pool.text(number)
            if text.contains(where: { !$0.isWhitespace }) { return text }
        }
        return nil
    }

    func column(_ column: Int, at row: Int) -> String? {
        guard row < headings.count, headings[row] > 0,
            let cell = grid.cell(row: Int(headings[row]), column: column), !grid.isBlank(cell)
        else { return nil }
        if case .text(let number) = cell.value { return pool.text(number) }
        return Self.year(cell).map(String.init)
    }
}
