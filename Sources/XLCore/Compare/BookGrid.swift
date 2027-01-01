// The two books in memory, as `BookGridReader` gives them to `BookMatcher` (design 10.1, section 4). Every text is a
// number of one pool that both books share: equal texts are equal numbers.

enum GridValue: Hashable, Sendable {
    case empty
    case number(Double)
    case text(Int32)
    case boolean(Bool)
    case error(Int32)
}

struct GridCell: Sendable, Equatable {
    var row: Int32
    var column: Int32
    var value: GridValue
    /// Of the formula text in the pool, written out for this cell; -1: none.
    var formula: Int32 = -1
    /// How the cell looks, one number per look over both books; -1: looks are not compared.
    var look: Int32 = -1
    var numberKind: CompareNumberKind = .general
}

struct GridNote: Sendable, Equatable {
    var row: Int32
    var column: Int32
    var text: Int32
}

/// Inclusive, from 1.
struct GridArea: Sendable, Hashable {
    var firstRow: Int32
    var firstColumn: Int32
    var lastRow: Int32
    var lastColumn: Int32
}

/// What is seen where a sheet has no cell: the fill and the borders of the row or, without them, of the column.
struct GridLineLooks: Sendable, Equatable {
    struct Lines: Sendable, Equatable {
        var first: Int32
        var last: Int32
        /// Number of the look; -1: nothing is seen.
        var look: Int32
    }

    /// In order, without overlaps. A row with a style of its own hides the style of the column, even if it is plain.
    var rows: [Lines] = []
    var columns: [Lines] = []

    func look(row: Int32, column: Int32) -> Int32 {
        Self.find(row, rows) ?? Self.find(column, columns) ?? -1
    }

    static func find(_ line: Int32, _ lines: [Lines]) -> Int32? {
        var range = lines.startIndex..<lines.endIndex
        while !range.isEmpty {
            let middle = (range.lowerBound + range.upperBound) / 2
            if lines[middle].last < line {
                range = (middle + 1)..<range.upperBound
            } else if lines[middle].first > line {
                range = range.lowerBound..<middle
            } else {
                return lines[middle].look
            }
        }
        return nil
    }

    mutating func addRow(_ row: Int32, look: Int32) {
        if let last = rows.last, last.last == row - 1, last.look == look {
            rows[rows.count - 1].last = row
        } else {
            rows.append(Lines(first: row, last: row, look: look))
        }
    }

    /// A file may have its lines in any order.
    mutating func sort() {
        rows.sort { $0.first < $1.first }
        columns.sort { $0.first < $1.first }
    }
}

struct SheetGrid: Sendable {
    var name: String
    /// `sheetId` of the workbook: survives a new name.
    var sheetID: Int
    var state: CompareSheetState
    /// No grid: a chart sheet, a dialog sheet, or the part cannot be read (`isUnread`).
    var isOpaque = false
    var isUnread = false
    /// By row, then by column. A cell without a value and a formula is here only when looks are compared and it shows
    /// something else than its row or column does; its look is then only what can be seen of an empty cell.
    var cells: [GridCell] = []
    var lineLooks = GridLineLooks()
    var merges: [GridArea] = []
    var notes: [GridNote] = []
}

struct GridName: Sendable, Equatable {
    var name: String
    /// The name of the sheet it belongs to; nil: of the book.
    var sheet: String?
    var body: String
}

struct BookGrid: Sendable {
    var sheets: [SheetGrid] = []
    /// Without those Excel makes itself (`_xlnm._FilterDatabase`).
    var names: [GridName] = []
    /// What each kind of object amounts to: how many, and a digest over their parts.
    var objects: [CompareObject: GridObject] = [:]
    var usesDate1904 = false
}

struct GridObject: Sendable, Equatable {
    var count: Int
    var digest: [UInt8]
}

extension BookGrid {
    /// After its pool was taken into another one.
    mutating func renumber(_ numbers: [Int32]) {
        func moved(_ number: Int32) -> Int32 { number < 0 ? number : numbers[Int(number)] }
        for sheet in sheets.indices {
            for cell in sheets[sheet].cells.indices {
                switch sheets[sheet].cells[cell].value {
                case .text(let number): sheets[sheet].cells[cell].value = .text(moved(number))
                case .error(let number): sheets[sheet].cells[cell].value = .error(moved(number))
                case .empty, .number, .boolean: break
                }
                sheets[sheet].cells[cell].formula = moved(sheets[sheet].cells[cell].formula)
                sheets[sheet].cells[cell].look = moved(sheets[sheet].cells[cell].look)
            }
            for note in sheets[sheet].notes.indices {
                sheets[sheet].notes[note].text = moved(sheets[sheet].notes[note].text)
            }
            for line in sheets[sheet].lineLooks.rows.indices {
                sheets[sheet].lineLooks.rows[line].look = moved(sheets[sheet].lineLooks.rows[line].look)
            }
            for line in sheets[sheet].lineLooks.columns.indices {
                sheets[sheet].lineLooks.columns[line].look = moved(sheets[sheet].lineLooks.columns[line].look)
            }
        }
    }
}
