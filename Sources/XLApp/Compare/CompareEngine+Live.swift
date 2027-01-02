import Foundation
import XLCore
import XLReport

extension CompareEngine {
    /// The comparison of the program.
    static func live(language: ReportLanguage) -> CompareEngine {
        CompareEngine { old, new, options, progress in
            let before = await open(old)
            let after = await open(new)
            guard !Task.isCancelled else { return .failure(.cancelled) }
            switch (before, after) {
            case (.success(let before), .success(let after)):
                return await compare(
                    old: before, new: after, source: new.url,
                    names: CompareFileNames(old: old.name, new: new.name), options, language: language, progress)
            default:
                var reasons: [CompareSide: CompareRefusal] = [:]
                if case .failure(let refusal) = before { reasons[.old] = refusal.reason }
                if case .failure(let refusal) = after { reasons[.new] = refusal.reason }
                return .failure(.refused(reasons))
            }
        }
    }

    private struct Refusal: Error {
        let reason: CompareRefusal
    }

    /// Reads the format, no more.
    private static func open(_ file: CompareFile) async -> Result<PreflightResult, Refusal> {
        // a cancellation is all it throws, and the caller looks for that
        guard let result = try? await RunnerService(analyzers: []).run(file.url, progress: { _ in }) else {
            return .failure(Refusal(reason: .noAccess))
        }
        if result.snapshot.format.diagnostics.contains(where: { $0.key == "reason" && $0.value.hasPrefix("io.") }) {
            return .failure(Refusal(reason: .noAccess))
        }
        if let reason = refusal(result.snapshot.policy) { return .failure(Refusal(reason: reason)) }
        guard let preflight = result.preflight else { return .failure(Refusal(reason: .unreadable)) }
        return .success(preflight)
    }

    /// Known before a cell is read. Errors in the package do not stop a comparison, which changes neither workbook.
    static func refusal(_ policy: FormatPolicy) -> CompareRefusal? {
        switch policy.displayVerdict {
        case .supported: nil
        case .packageOnly: .xlsb
        case .analysisOnly: policy.writeBlockers.contains(.addIn) ? .addIn : nil
        case .encrypted: .password
        case .legacyXls: .xls
        case .notSpreadsheet: .notBook
        case .corrupted: .damaged
        case .unsupported: .unreadable
        }
    }

    private static func compare(
        old: PreflightResult, new: PreflightResult, source: URL, names: CompareFileNames,
        _ options: BookCompareOptions, language: ReportLanguage, _ progress: @escaping Progress
    ) async -> Result<Compared, CompareFailure> {
        let diff: BookDiff
        do throws(BookCompareError) {
            diff = try await BookCompare.run(old: old, new: new, options: options, progress: Steps(report: progress))
        } catch {
            return .failure(failure(error, old: old.policy, new: new.policy))
        }
        guard !Task.isCancelled else { return .failure(.cancelled) }
        let words = CompareWords.make(diff, language: language)
        return .success(
            Compared(
                diff: diff, words: words, blocker: MarkedBook.blocker(of: new),
                isSigned: new.policy.writeConfirmations.contains(.signedPackage),
                report: {
                    CompareRenderer(language: language).render(
                        CompareReport(
                            xloptVersion: xloptVersion, old: book(names.old, old), new: book(names.new, new), diff: diff
                        ))
                },
                write: { target, progress in
                    let sheet = MarkedSheet.make(diff, files: names, language: language)
                    do throws(ExecutionError) {
                        let report = try await MarkedBook.write(
                            diff, sheet: sheet, new: new, source: source, to: .replacementDirectory(target),
                            progress: AnyProgress(progress))
                        return .success(
                            CompareSaved(
                                url: report.target, markedCells: report.markedCells, sheetName: report.sheetName,
                                losses: report.protectionLosses, droppedLines: report.droppedRows,
                                notes: report.notes, notesSkipped: report.notesSkipped, marks: report.marks))
                    } catch {
                        return .failure(error)
                    }
                }))
    }

    private static func book(_ name: String, _ result: PreflightResult) -> ComparisonBook {
        ComparisonBook(
            name: SensitiveText(value: name, sensitivity: .userName), size: result.context?.index.fileSize,
            format: result.format)
    }

    static func failure(_ error: BookCompareError, old: FormatPolicy, new: FormatPolicy) -> CompareFailure {
        switch error {
        case .cancelled: return .cancelled
        case .unsupported(let side):
            let policy = side == .old ? old : new
            let reason = policy.writeBlockers.contains(.extensionMismatch) ? .extensionMismatch : refusal(policy)
            return .refused([side: reason ?? .unreadable])
        case .unreadable(let side): return .refused([side: .unreadable])
        case .tooLarge(let side): return .refused([side: .tooLarge])
        }
    }

    private struct Steps: BookCompareProgress {
        let report: Progress
        func report(_ phase: BookComparePhase, fraction: Double) { report(phase, fraction) }
    }

    /// `write` takes a concrete type.
    private struct AnyProgress: ExecutionProgress {
        let base: any ExecutionProgress
        init(_ base: any ExecutionProgress) { self.base = base }
        func report(_ phase: ExecutionPhase, done: Int64, total: Int64) { base.report(phase, done: done, total: total) }
        func temporaryFile(_ url: URL?) { base.temporaryFile(url) }
    }
}
