import Foundation
import Synchronization
import XLPackage
import XLReport

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

struct CompareOptions: Equatable {
    var old: String
    var new: String
    var out: String?
    var report: String?
    /// nil: not given.
    var format: ReportFormat?
    var comparesFormats = false
    /// By the name of the sheet, in the order given.
    var keys: [Key] = []
    /// Of `out`: notes at the changed cells.
    var writesNotes = true
    var overwrite = false
    var verbose = false

    struct Key: Equatable {
        var sheet: String
        /// From 1.
        var column: Int
    }
}

enum CompareInvocation: Equatable {
    case help
    case run(CompareOptions)
}

extension ArgumentParser {
    static func compare(_ arguments: [String]) throws(UsageError) -> CompareInvocation {
        let scanned = try scan(
            arguments, valued: ["--out", "--report", "--format", "--lang"],
            flags: ["--formats", "--no-notes", "--overwrite", "--verbose", "--help", "-h"], repeatable: ["--key"])
        let format = try reportFormat(scanned)
        var keys: [CompareOptions.Key] = []
        for text in scanned.repeated["--key"] ?? [] {
            guard let key = compareKey(text) else { throw UsageError("cli.compare.error.badKey", text) }
            guard !keys.contains(where: { $0.sheet.lowercased() == key.sheet.lowercased() }) else {
                throw UsageError("cli.compare.error.keyTwice", key.sheet)
            }
            keys.append(key)
        }
        if scanned.seen.contains("--help") { return .help }

        let files = scanned.files
        guard let old = files.first, !old.isEmpty else { throw UsageError("cli.error.missingFile") }
        guard files.count > 1, !files[1].isEmpty else { throw UsageError("cli.compare.error.missingNew") }
        if files.count > 2 { throw UsageError("cli.error.extraArgument", files[2]) }
        let writesNotes = !scanned.seen.contains("--no-notes")
        if !writesNotes, scanned.values["--out"] == nil { throw UsageError("cli.compare.error.notesWithoutOut") }
        return .run(
            CompareOptions(
                old: old, new: files[1], out: scanned.values["--out"], report: scanned.values["--report"],
                format: format, comparesFormats: scanned.seen.contains("--formats"), keys: keys,
                writesNotes: writesNotes, overwrite: scanned.seen.contains("--overwrite"),
                verbose: scanned.seen.contains("--verbose")))
    }

    /// `Sheet!B`, `'My sheet'!$B` as Excel writes it; the name may hold a "!" itself. nil: neither.
    private static func compareKey(_ text: String) -> CompareOptions.Key? {
        guard let mark = text.lastIndex(of: "!") else { return nil }
        var sheet = String(text[..<mark])
        if sheet.count > 2, sheet.hasPrefix("'"), sheet.hasSuffix("'") {
            sheet = String(sheet.dropFirst().dropLast()).replacing("''", with: "'")
        }
        let letters = text[text.index(after: mark)...].drop { $0 == "$" }.uppercased().utf8
        guard !sheet.isEmpty, (1...3).contains(letters.count), letters.allSatisfy({ (65...90).contains($0) })
        else { return nil }
        let column = letters.reduce(0) { $0 * 26 + Int($1) - 64 }
        return column <= 16_384 ? CompareOptions.Key(sheet: sheet, column: column) : nil
    }
}

/// `xlopt compare <old> <new>` (design 10.1, section 8): what people changed between two versions of a workbook, and a
/// copy of the new one with the changes marked. Both are only read. Exit codes: 0 no edits, 6 there are some, 2 a file
/// cannot be compared or nothing was found but a sheet is not read, 64 usage, 70 internal, 73 the copy or the report is
/// not written, 74 the copy is written and the report is not, 130 interrupted.
struct CompareCommand {
    let options: CompareOptions
    let messages: Messages
    let diagnostics: @Sendable (String) -> Void
    /// Tests hand in an answer of their own.
    var compare:
        @Sendable (PreflightResult, PreflightResult, BookCompareOptions, any BookCompareProgress)
            async throws(BookCompareError) -> BookDiff = {
                old, new, options, progress async throws(BookCompareError) in
                try await BookCompare.run(old: old, new: new, options: options, progress: progress)
            }
    var blocker: @Sendable (PreflightResult) -> ExecutionError? = { MarkedBook.blocker(of: $0) }

    /// What is said of a written copy.
    struct Copy {
        /// What it could not take over from the new version.
        var losses: [ProtectionLoss] = []
        var notes = 0
        var notesSkipped = 0
    }

    var write:
        @Sendable (BookDiff, MarkedSheet, PreflightResult, URL, OutputDestination, any ExecutionProgress)
            async throws(ExecutionError) -> Copy = {
                diff, sheet, new, source, destination, progress async throws(ExecutionError) in
                let report = try await MarkedBook.write(
                    diff, sheet: sheet, new: new, source: source, to: destination, progress: progress)
                return Copy(
                    losses: report.protectionLosses, notes: report.notes, notesSkipped: report.notesSkipped)
            }

    func run() async -> Outcome {
        let start = ContinuousClock.now
        // neither file replaces one of the two workbooks, nor the report the copy
        let books = [(options.new, options.old), (options.old, options.new)]
        let copies = options.out.map { path in
            books.map {
                OutputFile(
                    path: path, input: $0, other: $1, keyFile: nil, keepsExtension: $0 == options.new,
                    overwrite: options.overwrite)
            }
        }
        let reports = options.report.map { path in
            books.map {
                OutputFile(
                    path: path, input: $0, other: $1, keyFile: nil, workbook: options.out, overwrite: options.overwrite)
            }
        }
        if let outcome = refused(copies, isReport: false) ?? refused(reports, isReport: true) { return outcome }
        if let first = FileIdentity(path: options.old), first == FileIdentity(path: options.new) {
            return Outcome(exitCode: ExitCode.usage, errors: [messages.error("cli.validate.error.sameFile")])
        }

        let log = CompareLog(verbose: options.verbose, write: diagnostics)
        let source = URL(filePath: options.new)
        let old = await preflight(URL(filePath: options.old), limits: ReadLimits(), log: log)
        let new = await preflight(source, limits: ReadLimits(), log: log)
        if Task.isCancelled { return interrupted }
        let unfit = [(CompareSide.old, old), (.new, new)].filter { !Self.canCompare($0.1) }
        guard unfit.isEmpty else {
            return Outcome(exitCode: ExitCode.rejected, errors: unfit.map { unsupported($0.0, $0.1) })
        }
        var settings = BookCompareOptions()
        settings.comparesFormats = options.comparesFormats
        let names = (old.context?.sheets.entries ?? []).compactMap { entry -> String? in
            if case .value(let name) = entry.name { name.value } else { nil }
        }
        for key in options.keys {
            // Excel takes names in any case
            let name =
                names.first { $0 == key.sheet } ?? names.first { $0.lowercased() == key.sheet.lowercased() }
            guard let name else {
                return Outcome(
                    exitCode: ExitCode.usage, errors: [messages.error("cli.compare.error.keySheet", [key.sheet])])
            }
            settings.keyColumns[name] = key.column
        }
        // before the work, not after it
        if options.out != nil, let blocker = blocker(new) { return failed(blocker) }

        let diff: BookDiff
        do throws(BookCompareError) {
            diff = try await compare(old, new, settings, CompareLog.Phases(log: log, messages: messages))
        } catch {
            return failed(error, old, new)
        }
        if Task.isCancelled { return interrupted }

        var written: Copy?
        if let out = options.out, diff.hasEdits {
            let sheet = MarkedSheet.make(
                diff, files: CompareFileNames(old: Self.name(options.old), new: Self.name(options.new)),
                language: messages.localizer.language, withNotes: options.writesNotes)
            // once more, for the writer knows the new version only
            if let outcome = refused(copies, isReport: false) { return outcome }
            do throws(ExecutionError) {
                log.phase(messages.text("cli.compare.phase.writing"))
                written = try await write(
                    diff, sheet, new, source, .sibling(URL(filePath: out), overwrite: options.overwrite),
                    CompareLog.Writing())
            } catch {
                return failed(error)
            }
        }
        if options.verbose { diagnostics(messages.error("cli.verbose.total", [milliseconds(since: start)])) }
        let report = CompareReport(
            xloptVersion: xloptVersion, old: book(options.old, old), new: book(options.new, new), diff: diff)
        guard let written, let out = options.out else {
            var outcome = deliver(report, diff, to: reports, copy: nil)
            if options.out != nil, outcome.exitCode != ExitCode.interrupted {
                outcome.errors.append(messages.error("cli.compare.nothingToMark"))
            }
            return outcome
        }
        // the copy is there, and a signal that comes now does not undo it: a task of its own is not cancelled with this
        var outcome = await Task { deliver(report, diff, to: reports, copy: written) }.value
        let copy = messages.error("cli.copyIsWritten", [out])
        if outcome.exitCode != ExitCode.validationFailed {
            outcome.exitCode = ExitCode.reportLost
            outcome.errors.append(copy)
        }
        outcome.outputErrors = [messages.error("cli.error.outputFailed"), copy]
        outcome.errors =
            (new.policy.writeConfirmations.contains(.signedPackage) ? [messages.error("cli.compare.signed")] : [])
            + written.losses.map { messages.error("cli.warning.copy.\($0.rawValue)") } + outcome.errors
        return outcome
    }

    private static func name(_ path: String) -> String { URL(filePath: path).lastPathComponent }

    private func book(_ path: String, _ result: PreflightResult) -> ComparisonBook {
        ComparisonBook(
            name: SensitiveText(value: Self.name(path), sensitivity: .userName),
            size: result.context?.index.fileSize, format: result.format)
    }

    // MARK: output

    private func deliver(_ report: CompareReport, _ diff: BookDiff, to files: [OutputFile]?, copy: Copy?) -> Outcome {
        let code =
            if diff.hasEdits {
                ExitCode.validationFailed
            } else {
                diff.cautions.contains(.sheetUnread) ? ExitCode.rejected : ExitCode.success
            }
        if let copy, files == nil, options.format == nil {
            return Outcome(exitCode: code, output: Data((short(diff, copy) + "\n").utf8))
        }
        let data: Data
        switch options.format ?? .md {
        case .md: data = Data(CompareRenderer(language: messages.localizer.language).render(report).utf8)
        case .json:
            do {
                // the names and the values stay: see `CompareReport`
                data = try ReportExport.document(report, redaction: .random(profile: .userJSON))
            } catch {
                return Outcome(exitCode: ExitCode.software, errors: [messages.error("cli.error.encoding")])
            }
        }
        if Task.isCancelled { return interrupted }
        guard let files, let file = files.first else { return Outcome(exitCode: code, output: data) }
        do {
            // `write` checks its own input again, the other workbook is checked here
            for file in files { try file.check() }
            try file.write(data)
        } catch is CancellationError {
            return interrupted
        } catch let refused as OutputFile.Refusal {
            return Outcome(exitCode: ExitCode.cannotCreate, errors: [refusal(refused, isReport: true)])
        } catch {
            return Outcome(
                exitCode: ExitCode.cannotCreate, errors: [messages.error("cli.error.reportWriteFailed", [file.path])])
        }
        return Outcome(exitCode: code, output: copy.map { Data((short(diff, $0) + "\n").utf8) } ?? Data())
    }

    /// What is said of a written copy when the report does not go to standard output.
    private func short(_ diff: BookDiff, _ copy: Copy) -> String {
        let words = CompareWords.make(diff, language: messages.localizer.language)
        let title = [words.title, words.summary].compactMap(\.self).joined(separator: ": ")
        return
            ([title, words.recalculated].compactMap(\.self) + words.cautions
            + [words.notCompared, messages.text("cli.compare.written", [options.out ?? ""])]
            + [("cli.compare.notes", copy.notes), ("compare.notes.skipped", copy.notesSkipped)]
            .filter { $0.1 > 0 }.map { messages.localizer.string($0.0, [.integer(Int64($0.1))]) })
            .map { TextSafety.line($0) }.joined(separator: "\n")
    }

    // MARK: refusals

    private func refused(_ files: [OutputFile]?, isReport: Bool) -> Outcome? {
        let refusals = (files ?? []).compactMap { file -> OutputFile.Refusal? in
            do throws(OutputFile.Refusal) {
                try file.check()
                return nil
            } catch {
                return error
            }
        }
        // "it exists, add --overwrite" would be bad advice about one of the two workbooks
        guard let refusal = refusals.first(where: { $0 == .isInput }) ?? refusals.first else { return nil }
        return Outcome(exitCode: ExitCode.cannotCreate, errors: [self.refusal(refusal, isReport: isReport)])
    }

    private func refusal(_ refusal: OutputFile.Refusal, isReport: Bool) -> String {
        let path = (isReport ? options.report : options.out) ?? ""
        return switch refusal {
        case .isInput:
            messages.error(isReport ? "cli.validate.error.reportIsInput" : "cli.compare.error.outIsInput")
        case .isWorkbook: messages.error("cli.error.outIsWorkbook")
        case .noFolder(let folder): messages.error("cli.error.folderNotWritable", [folder])
        case .wrongExtension(let expected): messages.error("cli.compare.error.outExtension", [".\(expected)"])
        case .exists: messages.error(isReport ? "cli.error.reportExists" : "cli.error.outExists", [path])
        // there is no key here
        case .notFile, .isKey: messages.error(isReport ? "cli.error.reportNotFile" : "cli.error.outNotFile", [path])
        }
    }

    private var interrupted: Outcome {
        Outcome(
            exitCode: ExitCode.interrupted,
            errors: [messages.error(options.out == nil ? "cli.error.interrupted" : "cli.optimize.interrupted")])
    }

    /// The formats of the design; an add-in is a workbook too, but not one that people edit in versions.
    private static func canCompare(_ book: PreflightResult) -> Bool {
        guard book.context != nil, let kind = book.format.kind else { return false }
        return switch kind {
        case .xlsx, .xlsm, .xltx, .xltm: true
        case .xlam, .xlsb: false
        }
    }

    private func said(_ key: String, _ side: CompareSide) -> String {
        messages.error("cli.compare.error.\(key)", [messages.text("cli.compare.side.\(side.rawValue)")])
    }

    private func unsupported(_ side: CompareSide, _ book: PreflightResult) -> String {
        if book.format.kind == .xlsb { return said("binary", side) }
        if access(side == .old ? options.old : options.new, R_OK) != 0 { return said("notFound", side) }
        return switch book.format.verdict {
        case .encrypted: said("encrypted", side)
        case .legacyXls: said("legacyXls", side)
        case .corrupted: said("corrupted", side)
        case .spreadsheet, .notSpreadsheet, .unsupported: said("unsupported", side)
        }
    }

    private func failed(_ error: BookCompareError, _ old: PreflightResult, _ new: PreflightResult) -> Outcome {
        let line: String
        switch error {
        case .cancelled: return interrupted
        case .unsupported(let side): line = unsupported(side, side == .old ? old : new)
        case .unreadable(let side): line = said("unreadable", side)
        case .tooLarge(let side): line = said("tooLarge", side)
        }
        return Outcome(exitCode: ExitCode.rejected, errors: [line])
    }

    /// `ExecutionError` → exit code and words. Every case is listed: a new one must be placed here. Code 6 is taken by
    /// "there are changes", so a copy that did not pass its check is an internal error.
    private func failed(_ error: ExecutionError) -> Outcome {
        func created(_ line: String) -> Outcome { Outcome(exitCode: ExitCode.cannotCreate, errors: [line]) }
        let path = options.out ?? ""
        switch error {
        case .cancelled: return interrupted
        case .blocked(let blockers) where !blockers.isEmpty:
            let list = blockers.map { messages.text("md.blocker.\($0.rawValue)") }.joined(separator: "; ")
            return created(messages.error("cli.compare.error.noCopy", [list]))
        case .blocked, .sourceNotWritable, .confirmationMissing:
            return created(
                messages.error("cli.compare.error.noCopy", [messages.text("cli.compare.error.notWritable")]))
        case .sourcePartUnreadable:
            return created(messages.error("cli.compare.error.noCopy", [messages.text("cli.compare.error.unsafe")]))
        case .targetIsSource: return created(refusal(.isInput, isReport: false))
        case .targetExists: return created(refusal(.exists, isReport: false))
        case .targetNotRegularFile: return created(refusal(.notFile, isReport: false))
        case .replacementDirectoryUnavailable:
            return created(refusal(.noFolder(URL(filePath: path).deletingLastPathComponent().path), isReport: false))
        case .diskFull(let needed, let available):
            let localizer = messages.localizer
            return created(
                messages.error(
                    "cli.optimize.error.diskFull",
                    [localizer.byteCount(needed), localizer.byteCount(max(0, available))]))
        case .io(let code): return created(messages.error("cli.optimize.error.io", [String(code)]))
        case .sourceChanged:
            return Outcome(exitCode: ExitCode.software, errors: [messages.error("cli.compare.error.changed")])
        case .plan, .validationFailed, .semanticsChanged, .partNotInSource, .unwritable, .nothingToGain,
            .rewriteLengthChanged, .rewriteFailed, .auditFailed:
            // the name of the case only: a description of an error may quote the workbook
            let name = String(String(describing: error).prefix { $0 != "(" })
            return Outcome(
                exitCode: ExitCode.software,
                errors: [
                    messages.error("cli.compare.error.check"), messages.error("cli.repair.error.details", [name]),
                ])
        }
    }
}

/// Whole milliseconds, for `--verbose` only: no time goes into a report.
private func milliseconds(since start: ContinuousClock.Instant) -> String {
    let (seconds, attoseconds) = (ContinuousClock.now - start).components
    return String(seconds * 1_000 + attoseconds / 1_000_000_000_000_000)
}

private struct CompareLog: CoreLog {
    let verbose: Bool
    let write: @Sendable (String) -> Void

    func debug(_ message: @autoclosure () -> String) { phase(message()) }
    func warning(_ message: @autoclosure () -> String) { phase(message()) }

    func phase(_ text: @autoclosure () -> String) {
        if verbose { write("xlopt: " + TextSafety.line(text())) }
    }

    /// Says each phase once, when it begins.
    final class Phases: BookCompareProgress {
        private let log: CompareLog
        private let messages: Messages
        private let said = Mutex<Set<BookComparePhase>>([])

        init(log: CompareLog, messages: Messages) {
            self.log = log
            self.messages = messages
        }

        func report(_ phase: BookComparePhase, fraction: Double) {
            guard log.verbose, said.withLock({ $0.insert(phase).inserted }) else { return }
            log.phase(messages.text("cli.compare.phase.\(phase.rawValue)"))
        }
    }

    /// For the handler of a second SIGINT.
    struct Writing: ExecutionProgress {
        func report(_ phase: ExecutionPhase, done: Int64, total: Int64) {}
        func temporaryFile(_ url: URL?) { OutputFile.pending.withLock { $0 = url?.path } }
    }
}
