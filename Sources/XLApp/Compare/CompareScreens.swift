import XLCore
import XLReport

// What the screens of the comparison draw: ready words, no rules.

/// One of the two places.
struct CompareSlotScreen: Sendable, Equatable {
    let side: CompareSide
    /// "Before", and "the old version" under it.
    let title: String
    let note: String
    /// nil: nothing is here yet.
    let name: String?
    /// "Changed on …", "Folder “…”"; or that the disk is waited for.
    let details: [String]
    let isWaiting: Bool
    /// Why this workbook was not compared.
    let refusal: String?
    /// Where the name will be.
    let drop: String
    let button: String
    /// Of the whole place, for VoiceOver.
    let spoken: String
}

struct CompareChoiceScreen: Sendable, Equatable {
    let title: String
    let text: String
    let old: CompareSlotScreen
    let new: CompareSlotScreen
    let swap: String
    let canSwap: Bool
    let looks: String
    let looksNote: String
    let comparesFormats: Bool
}

/// The comparison and the write.
struct CompareWorkScreen: Sendable, Equatable {
    let title: String
    let names: [String]
    let fraction: Double
    let cancel: String
    let canCancel: Bool
}

struct CompareChoiceOfGroup: Sendable, Equatable, Identifiable {
    /// nil: all.
    let group: CompareLine.Group?
    let title: String
    var id: String { group?.rawValue ?? "" }
}

/// "Match the rows by a column…"
struct CompareKeyScreen: Sendable, Equatable {
    struct Column: Sendable, Equatable, Identifiable {
        let id: Int
        let title: String
    }

    struct Sheet: Sendable, Equatable, Identifiable {
        let id: String
        let title: String
        let columns: [Column]
    }

    let title: String
    let text: String
    let sheetLabel: String
    let columnLabel: String
    let none: String
    let button: String
    /// "Rows are matched by a column: …"; nil: by none.
    let used: String?
    let sheets: [Sheet]
    let chosen: [String: Int]
}

struct CompareResultScreen: Sendable, Equatable {
    let title: String
    let hasChanges: Bool
    /// "Before: …. After: …."
    let pair: String
    let summary: String?
    let cautions: [String]
    let key: CompareKeyScreen?
    /// Empty: there is one kind of changes, nothing to choose from.
    let groups: [CompareChoiceOfGroup]
    let hasSearch: Bool
    let recalculated: String
    /// "Sheets with no changes: …"
    let unchanged: String?
    /// Sheets that were not looked into.
    let notLookedInto: [String]
    let notCompared: String?
    /// Instead of the list: nothing was found.
    let nothing: String?
}

struct CompareSavedScreen: Sendable, Equatable {
    let title: String
    let fileName: String
    let lines: [SimpleLine]
}

enum CompareAction: Sendable, Equatable {
    case compare, back, cancel, save, saveReport, another, openInExcel, showInFinder
}

struct CompareButton: Sendable, Equatable {
    let title: String
    let action: CompareAction
    var isEnabled = true
}

/// The steps, the line over the buttons and the buttons, as in the simple view.
struct CompareFrame: Sendable, Equatable {
    let steps: SimpleChromeModel
    /// Why the main button is off, or what has just happened.
    let notice: String?
    let primary: CompareButton?
    let back: CompareButton?
    var extra: [CompareButton] = []
}

enum CompareScreen: Sendable, Equatable {
    case choice(CompareChoiceScreen)
    case work(CompareWorkScreen)
    case result(CompareResultScreen)
    case saved(CompareSavedScreen)
    case stopped(SimpleStopped)
}
