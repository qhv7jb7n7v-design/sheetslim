import Foundation
import XLCore
import XLReport

// The contract of the batch (design 8.1): many workbooks, one common choice, a copy of each in a new folder.
// Types only. `BatchIntake` finds the workbooks, `BatchWorker` looks at one and writes one, `BatchModel` keeps the
// queue, `BatchQuestions` brings the questions together, `BatchPresenter` makes the screens of ready words, the views
// draw them. A copy of the batch is byte for byte the copy the simple view makes with the same ticks.

// MARK: What was given

/// A file the person gave, by itself or in a folder. Nothing of it is read yet.
struct BatchFile: Sendable, Equatable, Identifiable {
    let id: UUID
    let url: URL
    /// As the system shows it; not cleaned for the screen.
    var name: String { url.lastPathComponent }
    let size: Int64?
    /// Named like a copy of ours, "… (optimized).xlsx": listed, but not ticked at first.
    let looksLikeCopy: Bool

    init(id: UUID = UUID(), url: URL, size: Int64?, looksLikeCopy: Bool = false) {
        self.id = id
        self.url = url
        self.size = size
        self.looksLikeCopy = looksLikeCopy
    }
}

/// What one drop or one panel gave.
struct BatchIntakeResult: Sendable, Equatable {
    /// In the order of the names, as Finder sorts them; a file that came twice is there once.
    let files: [BatchFile]
    /// Folders inside the folder: their workbooks are not taken, and the screen says so.
    let innerFolders: Int
    /// Folders that could not be read.
    let unreadableFolders: Int
}

// MARK: What was found

/// Why a workbook is left out. None of these stops the batch.
enum BatchSkip: Sendable, Equatable {
    /// Of the format: a password, .xls, damaged, analysis only…
    case refused(SimpleRefusal)
    /// Excel may not open it as it is: repaired by itself, one at a time. A copy with a known reason not to open is
    /// not saved (decision of 25.12.2026).
    case needsRepair
    /// Modules failed: there is no plan.
    case noPlan
    /// It could not be read: gone, no access, an error of the disk.
    case unreadable
}

enum BatchVerdict: Sendable, Equatable {
    case ready(SimplePlan)
    /// Nothing worth a copy.
    case compact
    case skipped(BatchSkip)

    var plan: SimplePlan? { if case .ready(let plan) = self { plan } else { nil } }
}

/// All that stays of a workbook between the analysis and the write: no package, no open file.
struct BatchBook: Sendable, Equatable, Identifiable {
    /// Of the `BatchFile`.
    let id: UUID
    let url: URL
    let size: Int64
    /// Of the whole file as it was analyzed; empty only for `.skipped`.
    let sha256: String
    var verdict: BatchVerdict
    /// What the automatic operations save, a guess of the modules.
    let automaticBytes: Int64
    let hasMacros: Bool
    let looksLikeCopy: Bool
    /// A module failed: something may have been missed, the rest is offered all the same.
    var isPartlyExamined = false

    var name: String { url.lastPathComponent }
}

// MARK: The questions

/// One question for the whole batch: the same kind in every workbook that has it, each with its own operations and
/// consents. The tick gives a workbook only what its own question names (НФТ-5).
struct BatchQuestion: Sendable, Equatable, Identifiable {
    struct Entry: Sendable, Equatable, Identifiable {
        /// Of the `BatchBook`.
        let id: UUID
        let name: String
        let question: SimpleQuestion
        let hasMacros: Bool
    }

    let kind: SimpleQuestion.Kind
    /// Never empty; the greatest saving first, then by name.
    let entries: [Entry]
    var id: SimpleQuestion.Kind { kind }
}

/// What one workbook is written with; made from its own plan and the ticks of the batch.
struct BatchOrder: Sendable, Hashable {
    let selection: Set<OpportunityID>
    let granted: Set<WriteConfirmation>
}

/// What the copy of one workbook with one order weighs, by the dry run: to the byte what the write gives.
enum BatchSize: Sendable, Equatable {
    case bytes(Int64)
    /// The write would save no copy.
    case noGain
    /// Not counted, for a reason the write would give too or may not have: it is tried all the same.
    case failed(BatchFailure)
}

// MARK: The writing

/// Why a copy was not written. The person is asked nothing more, and nothing is tried in another way by itself.
enum BatchFailure: Sendable, Equatable {
    /// The file is not the one that was analyzed.
    case sourceChanged
    /// The same file, but the operations or their consents came out others than those that were agreed to.
    case planChanged
    case unreadable
    /// Signed, and the tick at the signature is off.
    case signatureNotAllowed
    case execution(ExecutionError)

    /// The next workbook would fail in the same way: no space, the folder is gone or may not be written to.
    var stopsBatch: Bool {
        guard case .execution(let error) = self else { return false }
        return BatchStop.isFatal(error)
    }

    /// Its words send the person to the workbook by itself.
    var isForOneBook: Bool { self == .planChanged || self == .sourceChanged }

    /// Somebody else wrote to the original while the batch was at it.
    var sawSourceChange: Bool {
        switch self {
        // one that cannot be read any more: nobody knows
        case .sourceChanged, .unreadable, .execution(.sourceChanged): true
        case .execution(.validationFailed(let report)): report.failures.contains { $0.check == .sourceUnchanged }
        case .planChanged, .signatureNotAllowed, .execution: false
        }
    }
}

enum BatchOutcome: Sendable, Equatable {
    case written(BatchCopy)
    /// The dry run or the write showed no gain: no copy, and it is not an error.
    case nothingToGain
    /// All that could be removed was asked about, and no tick was given: no copy, by the person's own choice.
    case notAllowed
    case failed(BatchFailure)
    /// Cancelled, or the batch had stopped before its turn.
    case notStarted
}

struct BatchCopy: Sendable, Equatable {
    let url: URL
    let before: Int64
    let after: Int64
    let cleanup: Cleanup
}

/// The work on one workbook. Stubs in tests; `BatchBookWorker` in the program. Two calls may run at once, for two
/// workbooks. Neither keeps a file open or a package in memory when it returns.
/// The same worker examines and writes: it may keep a few counts of a workbook in between.
protocol BatchWorker: Sendable {
    /// Never throws: what goes wrong is a `.skipped`. nil: the task was cancelled.
    func examine(_ file: BatchFile, progress: @escaping @Sendable (Double) -> Void) async -> BatchBook?
    /// Opens the file as `write` does and counts the size of the copy; nothing is written. nil: the task was cancelled.
    func measure(_ book: BatchBook, _ order: BatchOrder) async -> BatchSize?
    /// Opens the file again, compares it with the analysis, makes the operations again and writes the copy at `target`,
    /// which must not exist: nothing is ever replaced. `.notStarted`: cancelled, and nothing is left on the disk.
    func write(
        _ book: BatchBook, _ order: BatchOrder, to target: URL, progress: @escaping @Sendable (Double) -> Void
    ) async -> BatchOutcome
}

// MARK: The state

/// What is being done and how far. `names` are of the workbooks in work now, one or two.
struct BatchProgress: Sendable, Equatable {
    var done: Int
    let total: Int
    var names: [String]
    /// 0...1, by the bytes of the files.
    var fraction: Double
    /// "Cancel" was pressed: the workbooks in work are being ended.
    var isCancelling = false
}

struct BatchResult: Sendable, Equatable {
    struct Entry: Sendable, Equatable, Identifiable {
        /// Of the `BatchBook`.
        let id: UUID
        let name: String
        let outcome: BatchOutcome
    }

    /// Gone when no copy was written.
    let folder: URL
    /// All that were ticked, in the order of the list; the signed ones too when their tick is off.
    let entries: [Entry]
    let wasCancelled: Bool
    /// What stopped the batch before its end; nil when nothing did.
    let stoppedBy: ExecutionError?
    /// No original was found changed since its analysis (each write compares the digest before the commit). False: the
    /// screen does not say that the originals are unchanged.
    let originalsVerified: Bool
}

/// Why there is no folder for the copies.
enum BatchFolderFailure: Error, Sendable, Equatable {
    /// May not be written to, or the volume is read-only.
    case notWritable
    /// The disk has less than the workbooks to be written weigh together.
    case noSpace(needed: Int64, free: Int64)
    case other
}

enum BatchState: Sendable, Equatable {
    /// The disk is asked what was given.
    case listing
    case examining(BatchProgress)
    /// The steps "Findings" and "Permissions" of `BatchModel.step`.
    case choosing
    case writing(BatchProgress)
    case finished(BatchResult)
}

/// What the buttons and rows of the batch do.
enum BatchAction: Sendable, Equatable {
    case next, back
    /// Opens the panel of the folder.
    case save
    case cancel
    case showInFinder, anotherBooks
    case includeBook(UUID, Bool)
    case tick(SimpleQuestion.Kind, Bool)
}

/// Everything a screen of the batch is made from. `BatchModel` gives it, `BatchPresenter` takes it.
struct BatchSnapshot: Sendable, Equatable {
    var state: BatchState
    /// `.found`, `.permissions` or `.copy`; `.permissions` only when something is asked.
    var step: SimpleStep
    var intake: BatchIntakeResult
    /// Analyzed so far, in the order of the list.
    var books: [BatchBook] = []
    /// Ticked in the list; only of `.ready` ones.
    var included: Set<UUID> = []
    /// Of the included workbooks, the signature first.
    var questions: [BatchQuestion] = []
    var ticked: Set<SimpleQuestion.Kind> = []
    /// Over the buttons of the step the batch came back to.
    var folderFailure: BatchFolderFailure?
    /// During the write: said over the buttons.
    var fileCameWhileWriting = false
    /// How many workbooks the "Save Copies…" of now would write: without the signed ones when their tick is off, and
    /// without those whose copy is known to be no smaller.
    var toWrite = 0
    /// The workbooks with something to write; the size of each is counted.
    var toMeasure = 0
    /// What is counted so far, for the ticks of now.
    var sizes: [UUID: BatchSize] = [:]
    /// Nothing is asked about them, and the count showed no gain: they are compact whatever is ticked.
    var gainless: Set<UUID> = []

    /// Something is asked about the included workbooks.
    var needsPermissions: Bool { !questions.isEmpty }
    /// Some of the exact sizes are still to come.
    var isMeasuring: Bool { sizes.count < toMeasure }
}
