/// Where the marks of one sheet stand: a few rectangles for each colour (design 10.1, section 6). A result that was only
/// calculated again has no mark, and what is gone has no place here.
struct MarkAreas {
    /// In the order in which one covers another: an edited cell is seen in a moved row.
    static let tones: [CompareTone] = [.edited, .added, .moved]
    /// References in one `sqref`. Excel keeps longer ones, but every sheet of it reads and redraws them whole.
    static let blockLimit = 500

    private(set) var areas: [CompareTone: [GridArea]] = [:]
    /// Cells with a mark, each once.
    private(set) var cells = MarkedCells()

    /// `used`: the cells of the sheet that are not empty; a row is marked as wide as they are.
    init(_ diff: SheetDiff, used: GridArea?) {
        let edited = Self.editedCells(diff)
        if !edited.isEmpty { areas[.edited] = Self.rectangles(edited) }
        guard let used else {
            cells.edited = edited.count
            return
        }
        // each kind of lines adds what is not marked yet, so the numbers always come to the whole
        var union = Union(edited: edited, used: used)
        cells.edited = union.count
        for (kind, tone) in [(LineDiff.Kind.added, CompareTone.added), (.moved, .moved)] {
            let ownRows = Self.lines(diff.rows, kind, limit: Self.lastRow)
            let ownColumns = Self.lines(diff.columns, kind, limit: Self.lastColumn)
            let found =
                Self.runs(ownRows).map {
                    GridArea(
                        firstRow: $0.lowerBound, firstColumn: used.firstColumn, lastRow: $0.upperBound,
                        lastColumn: used.lastColumn)
                }
                + Self.runs(ownColumns).map {
                    GridArea(
                        firstRow: used.firstRow, firstColumn: $0.lowerBound, lastRow: used.lastRow,
                        lastColumn: $0.upperBound)
                }
            if !found.isEmpty { areas[tone] = found }
            let (rows, columns) = (union.add(rows: ownRows), union.add(columns: ownColumns))
            if kind == .added {
                (cells.inAddedRows, cells.inAddedColumns) = (rows, columns)
            } else {
                (cells.inMovedRows, cells.inMovedColumns) = (rows, columns)
            }
        }
    }

    /// Single cells, whole rows and whole columns of a sheet, each cell counted once.
    private struct Union {
        let edited: [Cell]
        let used: GridArea
        private var rows: Set<Int32> = []
        private var columns: Set<Int32> = []
        private(set) var count: Int

        init(edited: [Cell], used: GridArea) {
            self.edited = edited
            self.used = used
            count = edited.count
        }

        /// How many cells it adds.
        mutating func add(rows new: [Int32] = [], columns newColumns: [Int32] = []) -> Int {
            if new.isEmpty, newColumns.isEmpty { return 0 }
            rows.formUnion(new)
            columns.formUnion(newColumns)
            let before = count
            count = whole()
            return count - before
        }

        private func whole() -> Int {
            // a whole sheet has more cells than a 32-bit `Int` counts
            let width = Int64(used.lastColumn - used.firstColumn) + 1
            let height = Int64(used.lastRow - used.firstRow) + 1
            func inRows(_ row: Int32) -> Bool { used.firstRow <= row && row <= used.lastRow }
            func inColumns(_ column: Int32) -> Bool { used.firstColumn <= column && column <= used.lastColumn }
            var total = Int64(rows.count) * width + Int64(columns.count) * height
            total -= Int64(rows.count(where: inRows)) * Int64(columns.count(where: inColumns))
            total += Int64(
                edited.count {
                    !(rows.contains($0.row) && inColumns($0.column))
                        && !(columns.contains($0.column) && inRows($0.row))
                })
            return Int(clamping: total)
        }
    }

    /// The texts of `sqref`, one per rule, the colour that covers the others first.
    var blocks: [(tone: CompareTone, sqref: String)] {
        Self.tones.flatMap { tone in
            let all = areas[tone] ?? []
            return stride(from: 0, to: all.count, by: Self.blockLimit).map { start in
                (tone, all[start..<min(start + Self.blockLimit, all.count)].map(Self.text).joined(separator: " "))
            }
        }
    }

    static func text(_ area: GridArea) -> String {
        let first = CompareAddress(row: Int(area.firstRow), column: Int(area.firstColumn)).text
        let last = CompareAddress(row: Int(area.lastRow), column: Int(area.lastColumn)).text
        return first == last ? first : first + ":" + last
    }

    private static let lastRow = 1_048_576
    private static let lastColumn = 16_384

    struct Cell: Hashable, Comparable {
        let row, column: Int32
        static func < (lhs: Cell, rhs: Cell) -> Bool { (lhs.row, lhs.column) < (rhs.row, rhs.column) }
    }

    /// By row, then by column.
    static func editedCells(_ diff: SheetDiff) -> [Cell] {
        let found = diff.cells.compactMap { cell -> Cell? in
            guard cell.kind != .recalculated, 1...lastRow ~= cell.new.row, 1...lastColumn ~= cell.new.column else {
                return nil
            }
            return Cell(row: Int32(cell.new.row), column: Int32(cell.new.column))
        }
        return Set(found).sorted()
    }

    static func lines(_ lines: [LineDiff], _ kind: LineDiff.Kind, limit: Int) -> [Int32] {
        Set(lines.compactMap { $0.kind == kind ? $0.new : nil }.filter { 1...limit ~= $0 }.map { Int32($0) }).sorted()
    }

    private static func runs(_ sorted: [Int32]) -> [ClosedRange<Int32>] {
        var found: [ClosedRange<Int32>] = []
        for number in sorted {
            if let last = found.last, last.upperBound + 1 == number {
                found[found.count - 1] = last.lowerBound...number
            } else {
                found.append(number...number)
            }
        }
        return found
    }

    /// Neighbours in a row first, then equal stretches of rows below one another.
    private static func rectangles(_ cells: [Cell]) -> [GridArea] {
        struct Stretch: Hashable { let first, last: Int32 }
        var found: [GridArea] = []
        /// By its columns: the rectangle that the next row may make longer.
        var open: [Stretch: Int] = [:]
        var index = 0
        while index < cells.count {
            let first = cells[index]
            var last = first.column
            index += 1
            while index < cells.count, cells[index].row == first.row, cells[index].column == last + 1 {
                last += 1
                index += 1
            }
            let stretch = Stretch(first: first.column, last: last)
            if let known = open[stretch], found[known].lastRow + 1 == first.row {
                found[known].lastRow = first.row
            } else {
                open[stretch] = found.count
                found.append(
                    GridArea(firstRow: first.row, firstColumn: first.column, lastRow: first.row, lastColumn: last))
            }
        }
        return found
    }
}
