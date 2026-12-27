import XLCore

/// The answer of the core to the pane in Excel (design 9.1, section 3): ready words, and places Excel can go to. Names of
/// sheets, names and workbooks are as they are in the workbook, without markup; names of parts, hashes and identifiers
/// of our own are not in it, `Treatment.id` excepted. It goes to the page and is kept nowhere.
///
/// A field that is nil is left out of the JSON. Fields may be added, but never change their meaning.
public struct PanelReport: Encodable, Sendable {
    public static let schemaVersion = 1

    public let schema: Int
    public let health: Health
    /// Of the kinds that were counted; empty when there is no exact list.
    public let totals: [Total]
    /// Workbooks the formulas in cells take data from. Shown, never removed.
    public let links: [Link]
    /// Links past `PanelLimits.links`; nil: none.
    public let moreLinks: Int?
    /// Left alone: their rows and their own names are in no `treatments`. The pane counts them, so all are here.
    public let protectedSheets: [String]
    /// Titles of what only the app does.
    public let onlyApp: [String]
    public let problems: [Problem]
    /// What was not read or not decided; not empty: never `healthy`.
    public let unchecked: [String]
    /// Each holds for itself: any of them may be ticked with any other (`PanelLists`). An object is in one of them, or
    /// in one of `together`, and nowhere else.
    public let treatments: [Treatment]
    /// What a single tick is not enough for; nil: there is nothing of the kind.
    public let together: [Together]?
    public let opening: Opening
}

/// Any list here ends at its limit, and a number tells of the rest.
public enum PanelLimits {
    public static let places = 100
    public static let links = 100
    /// The pane takes no longer lists in one answer (`core-client.js`); a longer one is for the app.
    static let names = 100_000
    static let styles = 65_000
    static let rowTasks = 100_000
}

public struct Health: Encodable, Sendable, Equatable {
    public enum Kind: String, Encodable, Sendable, CaseIterable {
        /// Nothing to remove, no warnings, and all of it was read.
        case healthy
        case canHeal
        /// Something only a person can correct or look at, or something that was not checked.
        case attention
        case onlyApp
        /// There is no list of what to remove, whatever was found.
        case refused
    }

    public let kind: Kind
    public let title: String
    public let text: String
}

public struct Total: Encodable, Sendable, Equatable {
    public enum Kind: String, Encodable, Sendable, CaseIterable { case names, styles }

    public let kind: Kind
    public let total: Int64
    /// `total` without everything that is unused, also what the pane leaves alone.
    public let needed: Int64
}

public struct Link: Encodable, Sendable, Equatable {
    /// The name of the file, without its folder.
    public let book: String
    public let formulas: Int64
    /// Empty when several workbooks are linked: which cell takes from which of them is not told apart.
    public let places: [Place]
    public let morePlaces: Int64
}

public struct Problem: Encodable, Sendable, Equatable {
    public let title: String
    public let why, advice: String?
    public let places: [Place]
    public let morePlaces: Int64
}

public struct Place: Encodable, Sendable, Equatable {
    public let text: String
    /// nil: nothing to show in Excel.
    public let sheet, address: String?
    /// nil: not known, or no sheet.
    public let visibility: SheetState?
}

public struct Treatment: Encodable, Sendable {
    /// Of a line of step 2, and always the same for it, whatever the line holds today: `NAME-001.broken` (broken names
    /// and those of other workbooks), `NAME-001.ordinary` (working ones, hidden included), `RANGE-001`, `STYLE-003`. The
    /// pane compares two reports of a workbook by it.
    public let id: String
    public let title: String
    public let warnings: [String]
    /// What the app selects by itself. The pane ticks nothing (design 9.2, section 3).
    public let isTickedByDefault: Bool
    /// Names and styles of the workbook; of rows, those with something to clear.
    public let before: Int64
    /// What `tasks` hold.
    public let removed: Int64
    public let isUndoable: Bool
    public let tasks: HealTasks
}

/// Names that names of another line mention: they go when all these lines are ticked, and stay otherwise.
public struct Together: Encodable, Sendable {
    /// `Treatment.id` of every tick it takes. One of them may have no treatment now: all it has is here.
    public let needs: [String]
    public let tasks: HealTasks
}

/// Whether Excel will open the workbook next time.
public enum Opening: String, Encodable, Sendable, CaseIterable {
    /// Nothing says it will not.
    case fine
    /// All reasons are in names, and one of the treatments takes them all: it was proved.
    case namesToBlame
    case otherReasons
}

extension HealTasks {
    var rowCount: Int64 { rows.reduce(0) { $0 + Int64($1.count) } }

    var count: Int64 { Int64(names.count) + Int64(styles.count) + rowCount }
}
