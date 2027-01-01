// The two books in memory, as `BookGridReader` gives them to `BookMatcher` (design 10.1, section 4). Every text is a
// number of one pool that both books share: equal texts are equal numbers.

/// Texts of both books. Not thread safe: the books are read one after another.
final class ComparePool {
    private(set) var texts: [String] = []
    private var numbers: [String: Int32] = [:]

    func number(_ text: String) -> Int32 {
        if let known = numbers[text] { return known }
        let number = Int32(texts.count)
        texts.append(text)
        numbers[text] = number
        return number
    }

    func text(_ number: Int32) -> String { texts[Int(number)] }
}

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
    /// How the cell looks, one number per look over both books; -1: plain, or looks are not compared.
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

struct SheetGrid: Sendable {
    var name: String
    /// `sheetId` of the workbook: survives a new name.
    var sheetID: Int
    var state: CompareSheetState
    /// No grid: a chart sheet, a dialog sheet, or the part cannot be read (`isUnread`).
    var isOpaque = false
    var isUnread = false
    /// By row, then by column; no cell without a value and a formula unless looks are compared and it has one.
    var cells: [GridCell] = []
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
