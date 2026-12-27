// What the pane removes from a workbook that is open in Excel (design 9.1, sections 3 and 4). The pane has no rules of
// its own: every item here is taken from the plan that would write the copy.

/// The list the page carries out and `HealCheck` later compares with what is gone. Nothing in Excel is searched for by a
/// pattern: each item is one object, named as Office.js names it.
///
/// It holds names of the workbook as they are. It goes to the page and back, never into a report or a log.
public struct HealTasks: Codable, Sendable, Hashable {
    /// In the order of the workbook.
    public let names: [NameTask]
    /// As Excel shows them, in the order of the file. The deletion of a style cannot be undone.
    public let styles: [String]
    /// By sheet in the order of the tabs, then by row.
    public let rows: [RowsTask]

    public init(names: [NameTask] = [], styles: [String] = [], rows: [RowsTask] = []) {
        self.names = names
        self.styles = styles
        self.rows = rows
    }

    public var isEmpty: Bool { names.isEmpty && styles.isEmpty && rows.isEmpty }
}

/// One defined name.
public struct NameTask: Codable, Sendable, Hashable {
    public let name: String
    /// The title of the worksheet the name belongs to; nil: a name of the workbook.
    public let sheet: String?
    public let isHidden: Bool

    public init(name: String, sheet: String?, isHidden: Bool) {
        self.name = name
        self.sheet = sheet
        self.isHidden = isHidden
    }
}

/// Whole rows, `first` to `last`, numbered as in Excel. Every one of them has empty cells to clear.
public struct RowsTask: Codable, Sendable, Hashable {
    public let sheet: String
    public let first: Int
    public let last: Int

    public init(sheet: String, first: Int, last: Int) {
        self.sheet = sheet
        self.first = first
        self.last = last
    }

    public var count: Int { last - first + 1 }
}

/// What the plan takes and the pane must leave: it is protected, it cannot be told from another object by its name in
/// Excel, or clearing it there would do more than the plan does. `tasks` and this make up the plan.
public struct HealLeftOut: Codable, Sendable, Hashable {
    public let names: Int
    public let styles: Int
    /// Rows below the data that lose every cell in a copy.
    public let rows: Int

    public init(names: Int = 0, styles: Int = 0, rows: Int = 0) {
        self.names = names
        self.styles = styles
        self.rows = rows
    }
}

/// The protection the list respects. Excel does not: a page of an add-in deletes names and styles of a workbook with a
/// locked structure and of protected sheets, without a refusal (probe A1).
public struct HealProtection: Codable, Sendable, Hashable {
    /// `tasks` is empty then, whatever the plan has.
    public let isStructureLocked: Bool
    /// The protected sheets the plan would change, in the order of the tabs. Their rows and their own names are not in
    /// `tasks`; styles belong to the workbook and stay there.
    public let sheets: [ProtectedSheet]

    public init(isStructureLocked: Bool = false, sheets: [ProtectedSheet] = []) {
        self.isStructureLocked = isStructureLocked
        self.sheets = sheets
    }
}

public struct ProtectedSheet: Codable, Sendable, Hashable {
    /// nil: Excel could not be asked for the sheet by this title anyway.
    public let title: String?
    /// Both are a part of `HealLeftOut`.
    public let names: Int
    public let rows: Int

    public init(title: String?, names: Int, rows: Int) {
        self.title = title
        self.names = names
        self.rows = rows
    }
}

public struct HealList: Sendable, Hashable {
    public let tasks: HealTasks
    public let leftOut: HealLeftOut
    /// Why some of `leftOut`, or all of it, was left.
    public let protection: HealProtection

    public init(tasks: HealTasks, leftOut: HealLeftOut, protection: HealProtection = HealProtection()) {
        self.tasks = tasks
        self.leftOut = leftOut
        self.protection = protection
    }
}

/// There is no list then, not a shorter one.
public enum HealListError: Error, Sendable, Hashable {
    /// The plan has an operation the pane does not do: the merge of styles, sheets without data, parts to delete.
    case unsupportedPlan
    case unreadable(PartName)
    /// The workbook is not what the plan was made for.
    case countsDiffer(PartName)
    /// The check a copy passes says that the workbook uses one of the styles, or cannot tell.
    case stylesInUse
    case cancelled
}
