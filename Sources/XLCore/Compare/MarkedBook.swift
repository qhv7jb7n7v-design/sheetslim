import XLPackage

#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a mark says; one colour each.
public enum CompareTone: String, Sendable, Hashable, Codable, CaseIterable {
    case edited, added, removed, moved, recalculated
}

/// The sheet of changes, in the words of the caller.
public struct MarkedSheet: Sendable, Hashable {
    public struct Row: Sendable, Hashable {
        /// A heading of a sheet, not a change.
        public var isHeading: Bool
        /// One per column of `headers`.
        public var cells: [String]
        public var tone: CompareTone?
        /// The cell of the copy the row leads to; nil: there is none (a removed row).
        public var link: Link?

        public init(isHeading: Bool = false, cells: [String], tone: CompareTone? = nil, link: Link? = nil) {
            self.isHeading = isHeading
            self.cells = cells
            self.tone = tone
            self.link = link
        }
    }

    public struct Link: Sendable, Hashable {
        /// The name in the new book.
        public var sheet: String
        public var address: CompareAddress

        public init(sheet: String, address: CompareAddress) {
            self.sheet = sheet
            self.address = address
        }
    }

    /// What a note at a cell of the copy says (design 10.1, section 6.1).
    public struct Note: Sendable, Hashable {
        public var link: Link
        /// Lines are parted by "\n".
        public var text: String

        public init(link: Link, text: String) {
            self.link = link
            self.text = text
        }
    }

    /// The wished name; another one is made from it if the book has it.
    public var name: String
    /// Lines above the table: what is compared with what, the meaning of the colours.
    public var intro: [String]
    /// The meaning of each colour, drawn with it.
    public var legend: [CompareTone: String]
    public var headers: [String]
    public var rows: [Row]
    /// In the order of importance: past `MarkedBook.noteLimit` the last ones are left out. At most one for a cell.
    public var notes: [Note]
    /// Who the notes are from.
    public var noteAuthor: String

    public init(
        name: String, intro: [String], legend: [CompareTone: String], headers: [String], rows: [Row],
        notes: [Note] = [], noteAuthor: String = "SheetSlim"
    ) {
        self.name = name
        self.intro = intro
        self.legend = legend
        self.headers = headers
        self.rows = rows
        self.notes = notes
        self.noteAuthor = noteAuthor
    }
}

public struct MarkedBookReport: Sendable, Equatable {
    public let target: URL
    public let size: Int64
    /// Cells with a mark.
    public let markedCells: Int
    /// The name the sheet of changes got.
    public let sheetName: String
    public var protectionLosses: [ProtectionLoss] = []
    /// Rows of the list past the last row of a sheet; the marks are there all the same.
    public var droppedRows = 0
    /// Notes the copy got.
    public var notes = 0
    /// Changes that stay with the colour and the line of the list alone: the cell had a note of its own, there were
    /// too many, or the sheet cannot take one safely.
    public var notesSkipped = 0
}

/// The new book with the differences marked: a copy, its cells untouched, with one rule of conditional formatting per
/// colour and a sheet of changes in front (design 10.1, section 6).
public enum MarkedBook {
    /// Notes in one book: each is a drawing that Excel keeps in memory.
    public static let noteLimit = 10_000

    /// Why no such copy can be made of this book; nil: it can. Asked before the button is offered.
    /// `sourcePartUnreadable`, here and from `write`: the book has something that cannot be changed safely.
    ///
    /// Reads the small parts and the first bytes of every sheet, so call it off the main thread. Only damage
    /// that shows when whole parts are read, the disk and the target are left for `write` to refuse.
    public static func blocker(of new: PreflightResult) -> ExecutionError? {
        guard let source = new.package as? ZipPackage, let context = new.context else { return .sourceNotWritable }
        if !new.policy.writeBlockers.isEmpty { return .blocked(new.policy.writeBlockers) }
        // `.xlsb`; the signature of a signed book is no reason: the copy is another document, and its signature void
        guard new.policy.writeScope == .full else { return .sourceNotWritable }
        let package = source.anotherReading(limits: context.limits)
        do throws(ExecutionError) {
            _ = try MarkPlan.read(context, package, context.limits)
            for part in context.sheets.entries.compactMap(\.part) { try checkHead(of: part, in: package) }
            return nil
        } catch {
            return error
        }
    }

    private static func checkHead(of part: PartName, in package: ZipPackage) throws(ExecutionError) {
        if let entry = package.index.entry(for: part), entry.uncompressedSize >= Int64(UInt32.max) {
            throw .sourcePartUnreadable(part)
        }
        var head = [UInt8](repeating: 0, count: 4)
        var outcome: Result<Int, PartReadError> = .success(0)
        do throws(PartReadError) {
            let stream = try package.stream(part)
            head.withUnsafeMutableBytes { bytes in
                do throws(PartReadError) {
                    outcome = .success(try stream.read(into: bytes))
                } catch {
                    outcome = .failure(error)
                }
            }
            _ = try outcome.get()
        } catch {
            throw PartTransformer.map(error, part: part)
        }
        // only UTF-8 is edited; anything else is a write blocker already
        let wide: [[UInt8]] = [[0xFF, 0xFE], [0xFE, 0xFF], [0x3C, 0x00], [0x00, 0x3C]]
        if wide.contains(where: { head.starts(with: $0) }) { throw .sourcePartUnreadable(part) }
    }

    public static func write(
        _ diff: BookDiff, sheet: MarkedSheet, new: PreflightResult, source: URL, to destination: OutputDestination,
        progress: some ExecutionProgress = NoExecutionProgress()
    ) async throws(ExecutionError) -> MarkedBookReport {
        try await write(
            diff, sheet: sheet, new: new, source: source, to: destination, progress: progress, hooks: Executor.Hooks())
    }

    static func write(
        _ diff: BookDiff, sheet: MarkedSheet, new: PreflightResult, source: URL, to destination: OutputDestination,
        progress: some ExecutionProgress, hooks: Executor.Hooks
    ) async throws(ExecutionError) -> MarkedBookReport {
        if let blocker = blocker(of: new) { throw blocker }
        guard let package = new.package as? ZipPackage, let context = new.context else { throw .sourceNotWritable }

        // target ≠ source, space: a large list may take as much as a book does
        let pipeline = try WritePipeline(
            source: new, package: package, limits: context.limits, sourceURL: source, destination: destination,
            needed: Executor.rewriteSpace(sourceSize: package.file.size), hooks: hooks)
        try pipeline.checkSpace()
        try Executor.checkCancellation()
        let integrity = try pipeline.verifySource(known: nil, progress: progress)
        try Executor.checkCancellation()

        // everything is known before there is a file
        let tools = pipeline.makeTools()
        let plan = try MarkPlan(diff, sheet: sheet, context: context, package: tools.reader, limits: context.limits)
        var writer = tools.writer
        writer.appended = try plan.compressed(limits: context.limits)

        let copy = try PendingCopy(for: destination, progress: progress)
        defer { copy.close() }
        let file = try pipeline.createFile(copy)
        let transformer = try PartTransformer(
            content: plan.cuts, package: tools.reader, xmlLimits: context.limits, writer: tools.writer,
            bufferLimit: hooks.bufferLimit)
        let written = try await pipeline.write(transformer, with: writer, to: file, copy, progress: progress)
        try Executor.checkCancellation()

        progress.report(.validating, done: 0, total: 1)
        let result = try pipeline.openResult(copy)
        let proof = MarkProof(
            source: new, reader: tools.reader, result: result, plan: plan, limits: context.limits,
            unbounded: tools.unbounded)
        _ = try pipeline.proveL1 { () throws(L1ValidationError) in try proof.check() }
        // НФТ-1, and the copy is of the bytes that were compared
        let sha256: String?
        do throws(CancellationError) {
            sha256 = try FileFacts.read(package.file, url: source).sha256
        } catch {
            throw .cancelled
        }
        guard sha256 == integrity.sha256 else { throw .sourceChanged }
        progress.report(.validating, done: 1, total: 1)
        try Executor.checkCancellation()

        let losses = try pipeline.commit(copy, result: result, progress: progress)
        return MarkedBookReport(
            target: pipeline.target, size: written.size, markedCells: plan.markedCells, sheetName: plan.sheetName,
            protectionLosses: losses, droppedRows: plan.droppedRows,
            notes: plan.noteCount, notesSkipped: sheet.notes.count - plan.noteCount)
    }
}
