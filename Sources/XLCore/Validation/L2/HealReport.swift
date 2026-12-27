import XLPackage

// `HealCheck`: two exports of one open workbook, before and after the pane has healed it (design 9.1, section 5). What
// went is found by comparing the two; only then is it held against what the person ticked. Names, titles of sheets and
// addresses are in clear: the pane shows them and nothing is kept.

/// What the person ticked, in words of its own: nothing here comes from the code that made the list.
public struct HealRemoval: Codable, Sendable, Hashable {
    public struct Name: Codable, Sendable, Hashable {
        public let name: String
        /// The title of the sheet the name belongs to; nil: the whole workbook.
        public let sheet: String?

        public init(_ name: String, sheet: String? = nil) {
            self.name = name
            self.sheet = sheet
        }
    }

    /// Whole rows whose empty cells lose their format.
    public struct Rows: Codable, Sendable, Hashable {
        public let sheet: String
        public let first, last: Int

        public init(sheet: String, first: Int, last: Int) {
            self.sheet = sheet
            self.first = first
            self.last = last
        }
    }

    public var names: [Name]
    public var styles: [String]
    public var rows: [Rows]

    public init(names: [Name] = [], styles: [String] = [], rows: [Rows] = []) {
        self.names = names
        self.styles = styles
        self.rows = rows
    }

    public var isEmpty: Bool { names.isEmpty && styles.isEmpty && rows.isEmpty }
}

public enum HealOutcome: String, Codable, Sendable, CaseIterable {
    /// What went is what was ticked, or a part of it (`HealReport.kept`), and nothing else is different.
    case same
    /// The same, and formulas gave other values, each for a reason that was found.
    case recalculated
    case different
    /// No difference was found, but something could not be read or decided. Never to be shown as done.
    case unreadable
}

public struct HealDifference: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        // cells
        /// A constant, or a cell with content that came or went.
        case value
        case formula
        /// The same formula, another value, and nothing that explains it.
        case result
        /// The format of a cell with content: its fill, font, number format, style and the rest.
        case format
        /// Rows with some other difference in their cells: only the first ones are looked into cell by cell.
        case cells
        // empty cells
        /// Empty cells lost a fill, a border or something else that is seen, or a font that may hold the row up. A
        /// tick does not excuse it.
        case emptyLook
        /// Empty cells lost their format in rows nobody ticked.
        case emptyCells
        // lines
        case rowHeight, rowFormat, rowOther, column
        // the rest of a sheet; `name` is the element
        case conditionalFormatting, sheetOther
        // names
        case nameRemoved, nameAdded, nameChanged
        /// It went, and something in the workbook still says it, or Excel takes it without a mention.
        case nameInUse
        // styles
        case styleRemoved, styleAdded, styleChanged
        case styleInUse
        /// Another list of `xl/styles.xml`; `name` is the element.
        case styleSheet
        // the workbook and the package
        case sheetList
        /// The link to another workbook: it went though something uses it, another one came, or other values are saved
        /// of it. `name` is the target.
        case externalLink
        /// `name` is the element.
        case workbookOther
        case partRemoved, partAdded, partChanged, contentType, relationship
    }

    public let kind: Kind
    public let part: PartName
    /// The title of the sheet.
    public let sheet: String?
    /// `B5`, `C:D`, `201:500`
    public let place: String?
    /// Of the name, the style or the element.
    public let name: String?

    init(_ kind: Kind, _ part: PartName, sheet: String? = nil, place: String? = nil, name: String? = nil) {
        self.kind = kind
        self.part = part
        self.sheet = sheet
        self.place = place
        self.name = name
    }
}

/// Cells with the same formula and another value.
public struct HealRecalculated: Codable, Sendable, Hashable {
    public let sheet: String?
    /// `H2:H33`
    public let place: String
}

public struct HealReport: Codable, Sendable, Hashable {
    /// `differences`, `recalculated` and `unreadable` hold this many at most; the counts are exact. `keptItems` and
    /// `unknownItems` are always whole: whoever asked compares them with what was done.
    public static let listLimit = 100

    public struct Counts: Codable, Sendable, Hashable {
        public internal(set) var names = 0
        public internal(set) var styles = 0
        public internal(set) var rows = 0
    }

    public let outcome: HealOutcome
    /// Ticked and gone.
    public let removed: Counts
    /// Ticked and still there: healing stopped halfway, or Excel refused. Not a difference.
    public let kept: Counts
    /// All of them, unless something is `unreadable`.
    public let keptItems: HealRemoval
    /// Ticked, and the workbook had no such thing before: the list is wrong. Not a difference by itself.
    public let unknown: Counts
    /// All of them, unless something is `unreadable`.
    public let unknownItems: HealRemoval
    public let differences: [HealDifference]
    public let differenceCount: Int
    public let recalculated: [HealRecalculated]
    /// Of cells.
    public let recalculatedCount: Int
    /// Charts whose saved numbers changed with the cells.
    public let recalculatedCharts: Int
    /// Built-in styles Excel itself put on the list or took off it; nothing is on them.
    public let builtInStyles: Int
    /// Links to other workbooks Excel dropped with the last names that led there. The numbers in the formulas moved.
    public let emptyLinks: Int
    public let unreadable: [BookUnreadablePart]
    public let unreadableCount: Int
}
