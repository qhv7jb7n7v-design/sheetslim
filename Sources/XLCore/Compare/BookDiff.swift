// What is different between two versions of a workbook (design 10.1, section 3). Plain data with the texts of the
// workbooks in it: shown and saved only where the person asked for it.

/// The value of a cell as the file holds it; a formula keeps the last result.
public enum CompareValue: Sendable, Hashable, Codable {
    case empty
    case number(Double)
    case text(String)
    case boolean(Bool)
    /// `#REF!`, `#N/A`
    case error(String)
}

// `{"kind": "number", "value": 12}`, as the other enums with values (ADR-0008).
extension CompareValue {
    private enum CodingKeys: String, CodingKey { case kind, value }
    private enum Kind: String, Codable { case empty, number, text, boolean, error }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .empty: try container.encode(Kind.empty, forKey: .kind)
        case .number(let value):
            try container.encode(Kind.number, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .text(let value):
            try container.encode(Kind.text, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .boolean(let value):
            try container.encode(Kind.boolean, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .error(let value):
            try container.encode(Kind.error, forKey: .kind)
            try container.encode(value, forKey: .value)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self =
            switch try container.decode(Kind.self, forKey: .kind) {
            case .empty: .empty
            case .number: .number(try container.decode(Double.self, forKey: .value))
            case .text: .text(try container.decode(String.self, forKey: .value))
            case .boolean: .boolean(try container.decode(Bool.self, forKey: .value))
            case .error: .error(try container.decode(String.self, forKey: .value))
            }
    }
}

/// How a number is shown: a date is stored as a number, and a person does not read those.
public enum CompareNumberKind: String, Sendable, Hashable, Codable {
    case general, percent, date, time, dateTime
}

public struct CompareCell: Sendable, Hashable, Codable {
    public var value: CompareValue
    /// Without the "=", as the file spells it, shared formulas written out for this cell.
    public var formula: String?
    public var numberKind: CompareNumberKind

    public init(value: CompareValue, formula: String? = nil, numberKind: CompareNumberKind = .general) {
        self.value = value
        self.formula = formula
        self.numberKind = numberKind
    }

    public static let empty = CompareCell(value: .empty)
}

/// From 1.
public struct CompareAddress: Sendable, Hashable, Codable {
    public var row: Int
    public var column: Int

    public init(row: Int, column: Int) {
        self.row = row
        self.column = column
    }

    /// `B12`
    public var text: String { Self.letters(column) + String(row) }

    public static func letters(_ column: Int) -> String {
        var number = column
        var letters: [UInt8] = []
        while number > 0 {
            letters.append(UInt8(65 + (number - 1) % 26))
            number = (number - 1) / 26
        }
        return String(decoding: letters.reversed(), as: UTF8.self)
    }
}

public struct CellDiff: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        /// Another value typed in; neither cell has a formula.
        case value
        /// Another formula; one whose references only moved with their cells is the same formula.
        case formula
        /// A value where a formula was.
        case formulaToValue
        case valueToFormula
        /// The cell was empty.
        case filled
        /// The cell is empty now.
        case cleared
        /// The same formula with another result: a consequence, not an edit.
        case recalculated
        /// The cell only looks different. Only if asked for.
        case format
    }

    public var kind: Kind
    public var old: CompareAddress
    public var new: CompareAddress
    public var before: CompareCell
    public var after: CompareCell
    /// Words of the sheet by which a person finds the place: the first text of the row, the heading of the column.
    public var rowLabel: String?
    public var columnLabel: String?

    public init(
        kind: Kind, old: CompareAddress, new: CompareAddress, before: CompareCell, after: CompareCell,
        rowLabel: String? = nil, columnLabel: String? = nil
    ) {
        self.kind = kind
        self.old = old
        self.new = new
        self.before = before
        self.after = after
        self.rowLabel = rowLabel
        self.columnLabel = columnLabel
    }
}

/// One row or one column that came, went or stands at another place among its neighbours.
public struct LineDiff: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable { case added, removed, moved }

    public var kind: Kind
    /// Nil: added.
    public var old: Int?
    /// Nil: removed.
    public var new: Int?
    /// The first cells that are not empty, `SheetDiff.previewLimit` at most, with their places.
    public var preview: [PlacedCell]

    public init(kind: Kind, old: Int?, new: Int?, preview: [PlacedCell] = []) {
        self.kind = kind
        self.old = old
        self.new = new
        self.preview = preview
    }
}

public struct PlacedCell: Sendable, Hashable, Codable {
    public var address: CompareAddress
    public var cell: CompareCell

    public init(address: CompareAddress, cell: CompareCell) {
        self.address = address
        self.cell = cell
    }
}

/// A note, a merge or a name: a text before and a text after; nil: there was none, there is none.
public struct TextChange: Sendable, Hashable, Codable {
    /// The address of a note (`B12`), the area of a merge (`B12:C14`), the name of a name.
    public var place: String
    public var before: String?
    public var after: String?

    public init(place: String, before: String?, after: String?) {
        self.place = place
        self.before = before
        self.after = after
    }
}

public enum CompareSheetState: String, Sendable, Hashable, Codable { case visible, hidden, veryHidden }

public struct SheetDiff: Sendable, Hashable, Codable {
    public static let previewLimit = 12

    public enum Kind: String, Sendable, Hashable, Codable { case added, removed, matched }

    public var kind: Kind
    public var oldName: String?
    public var newName: String?
    /// Places among the sheets, from 0.
    public var oldIndex: Int?
    public var newIndex: Int?
    /// It stands at another place among the sheets that both books have.
    public var isMoved = false
    public var oldState: CompareSheetState?
    public var newState: CompareSheetState?
    /// A chart sheet, a dialog sheet or a sheet that cannot be read: only its presence is compared.
    public var isOpaque = false

    /// In the order of the new sheet. Each list holds `BookCompareOptions.listLimit` at most; `counts` counts all.
    public var cells: [CellDiff] = []
    public var rows: [LineDiff] = []
    public var columns: [LineDiff] = []
    public var notes: [TextChange] = []
    public var merges: [TextChange] = []
    public var counts = Counts()

    public struct Counts: Sendable, Hashable, Codable {
        /// By `CellDiff.Kind.rawValue`.
        public var cells: [String: Int] = [:]
        /// By `LineDiff.Kind.rawValue`.
        public var rows: [String: Int] = [:]
        public var columns: [String: Int] = [:]
        public var notes = 0
        public var merges = 0

        public init() {}

        public subscript(_ kind: CellDiff.Kind) -> Int { cells[kind.rawValue] ?? 0 }
        public func rows(_ kind: LineDiff.Kind) -> Int { rows[kind.rawValue] ?? 0 }
        public func columns(_ kind: LineDiff.Kind) -> Int { columns[kind.rawValue] ?? 0 }

        /// Without `recalculated`, which nobody typed.
        public var edits: Int {
            cells.reduce(0) { $0 + ($1.key == CellDiff.Kind.recalculated.rawValue ? 0 : $1.value) }
                + rows.values.reduce(0, +) + columns.values.reduce(0, +) + notes + merges
        }
    }

    public init(kind: Kind, oldName: String? = nil, newName: String? = nil, oldIndex: Int? = nil, newIndex: Int? = nil)
    {
        self.kind = kind
        self.oldName = oldName
        self.newName = newName
        self.oldIndex = oldIndex
        self.newIndex = newIndex
    }

    public var isRenamed: Bool { kind == .matched && oldName != newName }
    public var isStateChanged: Bool { kind == .matched && oldState != newState }

    /// Whether there is anything to tell about the sheet; results that were only calculated again do not count.
    public var hasEdits: Bool {
        kind != .matched || isRenamed || isMoved || isStateChanged || counts.edits > 0
    }
}

/// What is compared only as "changed or not".
public enum CompareObject: String, Sendable, Hashable, Codable, CaseIterable {
    case charts, pictures, pivotTables, tables, macros, externalLinks, connections, conditionalFormats, dataValidation
    /// Hidden rows and columns: only how many there are.
    case hiddenLines
    /// Where the links of cells lead.
    case hyperlinks
    /// The text of shapes and text boxes.
    case shapes
    case filters
    /// Formulas entered as arrays: how many.
    case arrayFormulas
    /// Of sheets and of the structure of the book.
    case protection
    case headersFooters
    /// Automatic or manual recalculation.
    case calculation
    /// The year dates are counted from.
    case dateSystem
}

public struct ObjectChange: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable { case added, removed, changed }
    public var object: CompareObject
    public var kind: Kind
    /// How many there were and are; nil: not counted.
    public var before: Int?
    public var after: Int?

    public init(object: CompareObject, kind: Kind, before: Int? = nil, after: Int? = nil) {
        self.object = object
        self.kind = kind
        self.before = before
        self.after = after
    }
}

/// Why an answer may be incomplete.
public enum CompareCaution: String, Sendable, Hashable, Codable, CaseIterable {
    /// Some sheet has more differences than the lists hold.
    case listsCut
    /// A sheet of one of the books could not be read.
    case sheetUnread
    /// The books count dates from different years (1900 and 1904).
    case dateSystems
    /// Many rows are nearly the same: some edits may be shown as a removed and an added row.
    case similarRows
    /// A key column was asked for, but a book has nothing in it: the rows were matched without it.
    case keyUnused
}

public struct BookDiff: Sendable, Hashable, Codable {
    /// In the order of the new book; a removed sheet stands after its old neighbour.
    public var sheets: [SheetDiff]
    /// Defined names of the book and of its sheets.
    public var names: [TextChange]
    public var nameCount: Int
    public var objects: [ObjectChange]
    public var cautions: [CompareCaution]
    public var comparesFormats: Bool

    public init(
        sheets: [SheetDiff], names: [TextChange] = [], nameCount: Int = 0, objects: [ObjectChange] = [],
        cautions: [CompareCaution] = [], comparesFormats: Bool = false
    ) {
        self.sheets = sheets
        self.names = names
        self.nameCount = nameCount
        self.objects = objects
        self.cautions = cautions
        self.comparesFormats = comparesFormats
    }

    public var hasEdits: Bool { nameCount > 0 || !objects.isEmpty || sheets.contains(where: \.hasEdits) }
}

public struct BookCompareOptions: Sendable, Hashable {
    public var comparesFormats = false
    /// By the name of the sheet in the old book: the column (from 1) whose values tell which row is which.
    public var keyColumns: [String: Int] = [:]
    public var listLimit = 20_000

    public init() {}
}

public enum CompareSide: String, Sendable, Hashable, Codable { case old, new }

public enum BookCompareError: Error, Sendable, Equatable {
    case cancelled
    /// `.xlsb`, a protected or a broken file: see its `PreflightResult`.
    case unsupported(CompareSide)
    /// The workbook part, the texts or the styles cannot be read.
    case unreadable(CompareSide)
    /// More cells than the program takes on.
    case tooLarge(CompareSide)
}

public enum BookComparePhase: String, Sendable, CaseIterable { case readingOld, readingNew, comparing }

public protocol BookCompareProgress: Sendable {
    /// `fraction` from 0 to 1 within the phase. Called on any thread.
    func report(_ phase: BookComparePhase, fraction: Double)
}

public struct NoBookCompareProgress: BookCompareProgress {
    public init() {}
    public func report(_ phase: BookComparePhase, fraction: Double) {}
}
