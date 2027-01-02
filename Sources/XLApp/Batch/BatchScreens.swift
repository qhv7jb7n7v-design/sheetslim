import Foundation
import XLCore
import XLReport

// The screens of the batch (design 8.1): ready words only. `BatchPresenter` makes them, `Views/Batch` draws them.

struct BatchScreen: Sendable, Equatable {
    enum Content: Sendable, Equatable {
        /// Without the frame, as the analysis of one workbook.
        case examining(BatchProgressScreen)
        case found(BatchFoundScreen)
        case permissions(BatchPermissionsScreen)
        case writing(BatchProgressScreen)
        case finished(BatchFinishedScreen)
    }

    /// nil only for `.examining`.
    let chrome: SimpleChromeModel?
    let content: Content
}

struct BatchProgressScreen: Sendable, Equatable {
    /// "Checking workbooks: 12 of 80"
    let title: String
    /// Of the workbooks in work now.
    let names: [String]
    /// 0...1; nil while the total is not known.
    let fraction: Double?
    /// "Cancel"; nil when the frame has the button.
    var cancel: String?
    var canCancel = true
}

/// A workbook with its checkbox: one stop of VoiceOver, the state is the value of the checkbox.
struct BatchBookRow: Sendable, Equatable, Identifiable {
    /// Of the `BatchBook`.
    let id: UUID
    let name: String
    /// "12.4 MB → 8.0 MB"; only "12.4 MB" while the size of the copy is not known.
    let sizes: String
    var note: String?
    let isOn: Bool
    let spoken: String
}

/// A line of a list without checkboxes: "Budget.xlsx", "12.4 MB", why it is skipped.
struct BatchListRow: Sendable, Equatable, Identifiable {
    let id: UUID
    let name: String
    var text: String?
    var figure: String?
    /// Instead of a figure with an arrow.
    var spokenFigure: String?
    /// It can be opened here by itself.
    var open: BatchOpenButton?
    /// Under a question: what goes from this workbook.
    var names: SimpleNamesList?
}

/// "Open in New Window"; the name of the workbook is only spoken, it stands over the button.
struct BatchOpenButton: Sendable, Equatable {
    let title: String
    let spoken: String
}

/// "Need your attention: 2", opened and closed by a click on the words.
struct BatchList: Sendable, Equatable, Identifiable {
    enum Kind: Sendable, Equatable { case failed, signed, declined, notStarted, compact, skipped, unticked, saved }

    let kind: Kind
    var id: Kind { kind }
    let title: String
    /// Over the rows.
    var text: String?
    let rows: [BatchListRow]
    /// Open from the start: it is what the screen is about.
    var isOpen = false
}

struct BatchFoundScreen: Sendable, Equatable {
    /// Does not depend on the ticks: a heading that changes takes the focus of VoiceOver.
    let title: String
    /// To the byte what the result will say, for the ticks of now; nil until all of it is counted and when there is
    /// nothing to write.
    var sizes: SimpleSizes?
    /// "Working out the exact size: 1 of 3", in the place of `sizes`.
    var measuring: String?
    var lines: [SimpleLine] = []
    /// What the person has to do something about, over the workbooks that are fine.
    var attention: BatchList?
    /// Over `books`.
    var hint: String?
    /// The heaviest first.
    var books: [BatchBookRow] = []
    var lists: [BatchList] = []
    /// Folders that were not looked into.
    var notes: [String] = []
}

struct BatchQuestionRow: Sendable, Equatable, Identifiable {
    let kind: SimpleQuestion.Kind
    var id: SimpleQuestion.Kind { kind }
    let title: String
    /// "In 23 workbooks: Budget.xlsx, Stock.xlsx and 21 more"
    let figure: String
    /// The consequence, whole, then a line for each warning with the number of its workbooks.
    let texts: [String]
    let isOn: Bool
    /// The signature.
    let isImportant: Bool
    let spoken: String
    /// "Show the workbooks"
    let booksTitle: String
    let books: [BatchListRow]
}

struct BatchPermissionsScreen: Sendable, Equatable {
    let title: String
    let hint: String
    let questions: [BatchQuestionRow]
}

struct BatchFinishedScreen: Sendable, Equatable {
    let title: String
    /// At least one copy is there.
    let hasCopies: Bool
    /// Not cancelled and not stopped by an error: a tick stands beside the title.
    let isComplete: Bool
    /// "Folder “Optimized 27.12.2026 10.45”"
    var folder: String?
    /// Of the written workbooks alone.
    var sizes: SimpleSizes?
    /// Why it stopped, first.
    var reasons: [SimpleLine] = []
    var cleanup: SimpleCleanup?
    var lines: [SimpleLine] = []
    var lists: [BatchList] = []
}
