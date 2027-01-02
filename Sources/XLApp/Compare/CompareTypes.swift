import Foundation
import XLCore
import XLReport

// The comparison of two versions of a workbook in the app (design 10.1, section 8): what the model, the presenter and
// the screens share.

/// Why a file cannot be compared; the words say what to do about it.
enum CompareRefusal: Sendable, Equatable, CaseIterable {
    case xlsb, xls, password, damaged, addIn, extensionMismatch, notBook, noAccess, unreadable, tooLarge
}

enum CompareFailure: Error, Sendable, Equatable {
    case cancelled
    /// Of one of the files or of both: a person repairs both at once.
    case refused([CompareSide: CompareRefusal])
}

/// A workbook in one of the two places. The access to the file ends with the last copy of this value, so a comparison
/// that is running keeps it.
struct CompareFile: Sendable, Equatable {
    /// What the disk says about a file.
    struct Facts: Sendable {
        let isDirectory: Bool
        let modified: Date?
        let size: Int64?
        let mark: SourceMark

        init(isDirectory: Bool = false, modified: Date?, size: Int64?, mark: SourceMark) {
            self.isDirectory = isDirectory
            self.modified = modified
            self.size = size
            self.mark = mark
        }

        init(_ file: URL) {
            let values = try? file.resolvingSymlinksInPath().resourceValues(
                forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
            self.init(
                isDirectory: values?.isDirectory == true, modified: values?.contentModificationDate,
                size: values?.fileSize.map(Int64.init), mark: SourceMark(file))
        }
    }

    /// Ends the access when nobody holds it any more.
    final class Hold: Sendable {
        private let release: @Sendable () -> Void
        init(_ release: @escaping @Sendable () -> Void) { self.release = release }
        deinit { release() }
    }

    let url: URL
    let facts: Facts
    let hold: Hold?

    var name: String { url.lastPathComponent }

    /// The same file on the disk, also by another name or a link.
    func isSameFile(as other: CompareFile) -> Bool {
        url.standardizedFileURL == other.url.standardizedFileURL || facts.mark.isSameFile(as: other.url)
    }

    static func == (left: CompareFile, right: CompareFile) -> Bool {
        left.url == right.url && left.facts.modified == right.facts.modified && left.facts.mark == right.facts.mark
    }
}

/// One of the two places.
enum CompareSlot: Sendable, Equatable {
    case empty
    /// The disk has not answered yet.
    case waiting(name: String)
    case file(CompareFile)

    var file: CompareFile? { if case .file(let file) = self { file } else { nil } }
    var isEmpty: Bool { self == .empty }
}

/// A word about what was dropped or done, under the two places or over the buttons.
enum CompareNotice: Sendable, Equatable {
    case folder, notAFile, firstTwo, bothTaken, otherBooks, waitForWrite
    /// A file from Finder found this window busy, and no other window took it.
    case fileWaits(String)
    case reportSaved(String)
    /// In ready words: the report was not saved, Excel did not open the workbook.
    case failure(String)
}

/// A sheet whose rows can be matched by a column, and the columns that are known of it.
struct CompareKeySheet: Sendable, Equatable, Identifiable {
    struct Column: Sendable, Equatable, Identifiable {
        /// From 1.
        let id: Int
        /// The heading.
        let label: String?
        /// A value from it, when there is no heading.
        let sample: String?
    }

    /// The name in the old workbook: that is what `BookCompareOptions.keyColumns` goes by.
    var id: String { name }
    let name: String
    let columns: [Column]
}

/// Two workbooks, compared: what the screen shows and what can be made of it.
struct Compared: Sendable {
    let words: CompareWords
    let listing: CompareListing
    /// Names of the sheets with nothing to tell.
    let unchanged: [String]
    /// "Chart 1: …": sheets of which only the presence was compared, or that were not read. They are not "the same".
    let notLookedInto: [String]
    /// "Not compared: …", of the whole workbook.
    let notCompared: String?
    /// Many rows are nearly the same, or a column was chosen already.
    let asksForKey: Bool
    let keySheets: [CompareKeySheet]
    /// Why there can be no workbook with marks.
    let blocker: ExecutionError?
    let isSigned: Bool
    /// The text of the report.
    let report: @Sendable () -> String
    let write:
        @Sendable (_ target: URL, _ progress: any ExecutionProgress) async -> Result<CompareSaved, ExecutionError>

    init(
        diff: BookDiff, words: CompareWords, blocker: ExecutionError?, isSigned: Bool = false,
        report: @escaping @Sendable () -> String,
        write: @escaping @Sendable (URL, any ExecutionProgress) async -> Result<CompareSaved, ExecutionError>
    ) {
        let words = words.withDifferences()
        self.words = words
        listing = CompareListing(words.sections, filter: CompareFilter())
        // section 0 is the workbook, the sheets follow in the order of `diff`
        let opaque = words.sections.filter { section in
            !section.hasEdits && diff.sheets.indices.contains(section.id - 1) && diff.sheets[section.id - 1].isOpaque
        }
        notLookedInto = opaque.map { $0.summary.isEmpty ? $0.title : $0.title + ": " + $0.summary }
        unchanged = words.sections.filter { section in
            // nothing is said of the workbook itself when it is the same
            !section.hasEdits && section.id != 0 && !opaque.contains { $0.id == section.id }
        }.map(\.title)
        asksForKey = diff.cautions.contains(.similarRows)
        keySheets = CompareKeys.sheets(of: diff)
        self.blocker = blocker
        self.isSigned = isSigned
        notCompared = words.notCompared.isEmpty ? nil : words.notCompared
        self.report = report
        self.write = write
    }
}

/// A saved workbook with marks.
struct CompareSaved: Sendable, Equatable {
    let url: URL
    let markedCells: Int
    /// What the sheet of changes is called.
    let sheetName: String
    /// What the copy could not take over from the new version.
    var losses: [ProtectionLoss] = []
    /// Lines past the end of the sheet of changes.
    var droppedLines = 0
    /// Notes at the changed cells, and the changes that have none.
    var notes = 0
    var notesSkipped = 0
    /// `markedCells` by the reason.
    var marks = MarkedCells()
}

/// What the comparison needs from the core; tests hand in answers of their own.
struct CompareEngine: Sendable {
    typealias Progress = @Sendable (BookComparePhase, Double) -> Void

    /// Off the main actor. `progress` comes from any thread.
    let compare:
        @Sendable (
            _ old: CompareFile, _ new: CompareFile, _ options: BookCompareOptions, _ progress: @escaping Progress
        ) async -> Result<Compared, CompareFailure>
}

/// The columns a person may choose to tell the rows by. The comparison names no sheet and keeps no headings, so they
/// come from the differences themselves.
enum CompareKeys {
    private static let columnLimit = 60
    private static let sampleLength = 30

    static func sheets(of diff: BookDiff) -> [CompareKeySheet] {
        let matched = diff.sheets.filter { $0.kind == .matched && !$0.isOpaque }
        // rows that went here and came there are what a column would bring together
        let torn = matched.filter { $0.counts.rows(.added) > 0 && $0.counts.rows(.removed) > 0 }
        return (torn.isEmpty ? matched.filter(\.hasEdits) : torn).compactMap { sheet in
            guard let name = sheet.oldName else { return nil }
            let columns = columns(of: sheet)
            return columns.isEmpty ? nil : CompareKeySheet(name: name, columns: columns)
        }
    }

    private static func columns(of sheet: SheetDiff) -> [CompareKeySheet.Column] {
        var labels: [Int: String] = [:]
        var samples: [Int: String] = [:]
        var last = 0
        for cell in sheet.cells {
            last = max(last, cell.old.column)
            if labels[cell.old.column] == nil, let label = cell.columnLabel { labels[cell.old.column] = label }
        }
        // the places in an added row are of the new workbook, whose columns may have moved
        for row in sheet.rows where row.kind == .removed {
            for placed in row.preview {
                last = max(last, placed.address.column)
                if samples[placed.address.column] == nil, let sample = sample(placed.cell.value) {
                    samples[placed.address.column] = sample
                }
            }
        }
        guard last > 0 else { return [] }
        return (1...min(last, columnLimit)).map {
            CompareKeySheet.Column(id: $0, label: labels[$0].map(short), sample: samples[$0].map(short))
        }
    }

    private static func sample(_ value: CompareValue) -> String? {
        switch value {
        case .text(let text): text.isEmpty ? nil : text
        // a code; a long fraction would say nothing
        case .number(let number): Int64(exactly: number).map { String($0) }
        case .empty, .boolean, .error: nil
        }
    }

    private static func short(_ text: String) -> String {
        let line = TextSafety.line(text)
        return line.count > sampleLength ? line.prefix(sampleLength) + "…" : line
    }
}
