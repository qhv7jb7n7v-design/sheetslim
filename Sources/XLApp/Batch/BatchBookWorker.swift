import Foundation
import Synchronization
import XLCore
import XLModules
import XLPackage
import XLReport

/// One workbook of the batch: the analysis and the write (design 8.1). Every call opens the file for itself, and all it
/// has opened goes with it: no file and no package outlives a call.
struct BatchBookWorker: BatchWorker {
    /// `.zero` in tests, whose workbooks are of a few kilobytes.
    private let threshold: SimpleQuestions.Threshold
    private let counted = CountedSheets()

    init(threshold: SimpleQuestions.Threshold = .standard) { self.threshold = threshold }

    // MARK: The analysis

    func examine(_ file: BatchFile, progress: @escaping @Sendable (Double) -> Void) async -> BatchBook? {
        let service = RunnerService()
        let steps = StepProgress(progress)
        let total = Double(service.modules.count + 2)  // the format before the modules and the plan after them
        let ended = Mutex(0.0)
        let result: AnalysisResult
        do {
            result = try await service.run(file.url) { event in
                if case .moduleStarted = event { return }
                steps.report(
                    ended.withLock {
                        $0 += 1
                        return $0 / total
                    })
            }
        } catch {
            return nil  // a cancellation is all it throws
        }
        guard let found = await verdict(of: result, at: file.url), !Task.isCancelled else { return nil }
        steps.report(1)
        let hasMacros = SimplePresenter.hasMacros(ReportPresenter(language: .en).screen(result))
        if found.verdict.plan != nil { counted.keep(AnalyzedRanges(result.snapshot).sheets, of: file.id) }
        return BatchBook(
            id: file.id, url: file.url, size: result.file.size ?? file.size ?? 0, sha256: result.file.sha256 ?? "",
            verdict: found.verdict, automaticBytes: found.automaticBytes, hasMacros: hasMacros,
            looksLikeCopy: file.looksLikeCopy, isPartlyExamined: found.isPartly)
    }

    private typealias Found = (verdict: BatchVerdict, automaticBytes: Int64, isPartly: Bool)

    /// The rules of `AnalysisSession.finish` and `SimplePresenter.finding`, in their order. nil: cancelled.
    private func verdict(of result: AnalysisResult, at url: URL) async -> Found? {
        func skipped(_ reason: BatchSkip) -> Found { (.skipped(reason), 0, false) }
        guard Self.isRead(result), let preflight = result.preflight else { return skipped(.unreadable) }
        let policy = result.snapshot.policy
        let opening = result.snapshot.modules.flatMap(\.findings).filter { ProblemCatalog.topic(of: $0) == .opening }
        if policy.canAnalyze, !opening.isEmpty, preflight.policy.repairable != nil,
            // the mode changes the list of the repair, not whether there is one
            AnalysisSession.repairSession(preflight, url, .repair) != nil
        {
            return skipped(.needsRepair)
        }
        if let refusal = SimplePresenter.refusal(policy) { return skipped(.refused(refusal)) }

        let session = Self.session(preflight, url)
        let proposal = await session.proposals()
        if Task.isCancelled { return nil }
        if !proposal.blockers.isEmpty {
            return skipped(.refused(SimplePresenter.refusal(proposal.blockers) ?? .analysisOnly))
        }
        guard proposal.problem == nil else { return skipped(.noPlan) }
        // a module that failed might have found something: not "already compact"
        let nothing: Found = proposal.failedModules.isEmpty ? (.compact, 0, false) : skipped(.noPlan)
        guard proposal.canWrite else { return nothing }
        let plan = SimpleQuestions.plan(
            proposal: proposal, selection: [], separate: [:], sourceSize: result.file.size, opening: opening,
            isOpeningChecked: OpeningWarning.isChecked(result.snapshot.modules), threshold: threshold)
        let asksForNothing = plan.questions.allSatisfy { $0.kind == .signature }
        if asksForNothing, plan.automatic.isEmpty { return nothing }

        do throws(ExecutionError) {
            // damaged parts: a copy would carry the damage on
            if try await !session.verifySource().writeBlockers.isEmpty { return skipped(.refused(.corrupted)) }
        } catch {
            if error == .cancelled { return nil }
            // the check itself failed: that says nothing about the file, and the write checks again
        }
        // The packing is guessed as a quarter of the file, or all that can be packed if that is less: so a small guess
        // is certain. A great one is not, and a dense workbook is found out only by the write.
        let bytes = max(0, await session.heuristic(selection: plan.automatic).bytes)
        if asksForNothing, !plan.savesFaster, proposal.failedModules.isEmpty,
            !threshold.isWorthCopying(saved: bytes, sourceSize: result.file.size ?? 0)
        {
            return (.compact, 0, false)
        }
        return (.ready(plan), bytes, !proposal.failedModules.isEmpty)
    }

    /// False: the file did not open, or the disk failed on the way. That says nothing about its format.
    private static func isRead(_ result: AnalysisResult) -> Bool {
        result.preflight != nil && result.file.sha256 != nil
            && !result.snapshot.format.diagnostics.contains { $0.key == "reason" && $0.value.hasPrefix("io.") }
    }

    private static func session(_ preflight: PreflightResult, _ url: URL) -> OptimizationSession {
        OptimizationSession(preflight: preflight, optimizers: ModuleCatalog.optimizers05, sourceURL: url)
    }

    // MARK: The names

    /// What the lists of names under the questions are parts of. The file is read anew, and only by the two modules
    /// that find names and links: nothing of this is kept from the analysis. nil: cancelled, or it is not the workbook
    /// that was analyzed any more.
    static func names(of book: BatchBook) async -> NamesListModel? {
        guard let result = try? await RunnerService(analyzers: []).run(book.url, progress: { _ in }), isRead(result),
            let preflight = result.preflight, result.file.sha256 == book.sha256
        else { return nil }
        let service = SessionService(
            preflight: preflight, sourceURL: book.url, optimizers: [NameOptimizer(), LinkOptimizer()])
        let proposal = await service.proposals()
        guard !Task.isCancelled, let source = await service.listSource() else { return nil }
        return await NamesListModel(
            source: source, readers: FileReaders(path: book.url.path) ?? .owner,
            opportunities: proposal.opportunities)
    }

    // MARK: The write

    func write(
        _ book: BatchBook, _ order: BatchOrder, to target: URL, progress: @escaping @Sendable (Double) -> Void
    ) async -> BatchOutcome {
        guard !order.selection.isEmpty else { return .nothingToGain }
        let steps = StepProgress(progress)
        let (session, proposal, needed): Agreed
        switch await reopen(book, order, steps) {
        case .success(let agreed): (session, proposal, needed) = agreed
        case .failure(let refusal): return refusal.reason.map(BatchOutcome.failed) ?? .notStarted
        }

        do throws(ExecutionError) {
            // The write takes the digest of this check for that of the source and compares the file with it before the
            // commit. So it has to be the digest of the analysis: the file may have been rewritten in place since then.
            let source = try await session.verifySource()
            guard source.sha256 == book.sha256 else { return .failed(.sourceChanged) }
            steps.report(0.25)
            let report = try await session.execute(
                order.selection, granted: needed, to: .sibling(target, overwrite: false), requireSaving: true,
                progress: WriteSteps(steps: steps))
            steps.report(1)
            return .written(
                BatchCopy(
                    url: target, before: report.sourceSize, after: report.resultSize,
                    cleanup: Cleanup(
                        report, of: proposal.opportunities, sheets: counted.take(book.id),
                        findings: proposal.findings)))
        } catch {
            // of the original or of the folder? Only the second one ends the batch
            if case .io = error, !Task.isCancelled, await !Self.canRead(book.url) { return .failed(.unreadable) }
            return Self.outcome(error)
        }
    }

    /// The dry run of the write: the same file, operations and consents, and a counter in place of the copy.
    func measure(_ book: BatchBook, _ order: BatchOrder) async -> BatchSize? {
        guard !order.selection.isEmpty else { return .noGain }
        let session: OptimizationSession
        switch await reopen(book, order, StepProgress { _ in }) {
        case .success(let agreed): session = agreed.session
        case .failure(let refusal): return refusal.reason.map(BatchSize.failed)
        }
        do throws(ExecutionError) {
            let estimate = try await session.estimate(order.selection)
            return estimate.isWorthWriting ? .bytes(estimate.resultSize) : .noGain
        } catch {
            switch Self.outcome(error) {
            case .failed(let reason): return .failed(reason)
            case .nothingToGain: return .noGain
            case .written, .notAllowed, .notStarted: return nil
            }
        }
    }

    private typealias Agreed = (
        session: OptimizationSession, proposal: PlanProposal, needed: Set<WriteConfirmation>
    )

    /// The workbook that was analyzed, with the operations and the consents of the order.
    private func reopen(
        _ book: BatchBook, _ order: BatchOrder, _ steps: StepProgress
    ) async -> Result<Agreed, Refusal> {
        let result: AnalysisResult
        do {
            // without modules it is the look at the format and the digest
            result = try await RunnerService(analyzers: []).run(book.url) { _ in }
        } catch {
            return .failure(.cancelled)  // a cancellation is all it throws
        }
        guard Self.isRead(result), let preflight = result.preflight else {
            return .failure(Refusal(reason: .unreadable))
        }
        guard result.file.sha256 == book.sha256 else { return .failure(Refusal(reason: .sourceChanged)) }
        steps.report(0.05)

        let session = Self.session(preflight, book.url)
        let proposal = await session.proposals()
        if Task.isCancelled { return .failure(.cancelled) }
        steps.report(0.15)
        return Self.consents(for: order, proposal).map { (session, proposal, $0) }
    }

    /// The whole file once more.
    private static func canRead(_ url: URL) async -> Bool {
        guard let again = try? await RunnerService(analyzers: []).run(url, progress: { _ in }) else { return true }
        return isRead(again)
    }

    private struct Refusal: Error {
        static let cancelled = Refusal(reason: nil)
        /// nil: cancelled.
        let reason: BatchFailure?
    }

    /// The consents the order needs, and no others. Every operation has to be offered again, never a HIGH one, and all
    /// that it asks for has to have been granted.
    private static func consents(
        for order: BatchOrder, _ proposal: PlanProposal
    ) -> Result<Set<WriteConfirmation>, Refusal> {
        let chosen = proposal.opportunities.filter { order.selection.contains($0.id) && $0.risk != .high }
        guard proposal.canWrite, Set(chosen.map(\.id)) == order.selection else {
            return .failure(Refusal(reason: .planChanged))
        }
        let ofFormat = Set(proposal.confirmations)
        if ofFormat.contains(.signedPackage), !order.granted.contains(.signedPackage) {
            return .failure(Refusal(reason: .signatureNotAllowed))
        }
        let needed = ofFormat.union(chosen.flatMap(\.confirmations))
        guard needed.isSubset(of: order.granted) else { return .failure(Refusal(reason: .planChanged)) }
        return .success(needed)
    }

    private static func outcome(_ error: ExecutionError) -> BatchOutcome {
        switch error {
        case .nothingToGain: return .nothingToGain
        case .cancelled: return .notStarted
        case .confirmationMissing: return .failed(.planChanged)
        default: break
        }
        // which failures of L1 are about the source is decided there; the language does not matter
        let isAboutSource =
            ExecutionFailurePresenter(language: .en).presentation(error: error).action == .reopenSource
        return .failed(isAboutSource ? .sourceChanged : .execution(error))
    }
}

/// What the analysis counted on the sheets, for "was N" of the result: a few numbers a sheet, kept from the analysis to
/// the write of the same worker. Without them the result only says how many went.
private final class CountedSheets: Sendable {
    private let books = Mutex<[UUID: [RangeSheet]]>([:])

    func keep(_ sheets: [RangeSheet], of book: UUID) { books.withLock { $0[book] = sheets } }
    /// Once: a workbook is written once.
    func take(_ book: UUID) -> [RangeSheet] { books.withLock { $0.removeValue(forKey: book) ?? [] } }
}

/// 0...1, and never back: the events of the analysis come from several tasks at once.
private final class StepProgress: Sendable {
    private let last = Mutex(0.0)
    private let callback: @Sendable (Double) -> Void

    init(_ callback: @escaping @Sendable (Double) -> Void) { self.callback = callback }

    func report(_ fraction: Double) {
        // the callback under the lock: only so do the numbers arrive in their order
        last.withLock { last in
            guard fraction > last else { return }
            last = min(1, fraction)
            callback(last)
        }
    }
}

/// The phases of the write, after the file was opened and checked.
private struct WriteSteps: ExecutionProgress {
    let steps: StepProgress

    func report(_ phase: ExecutionPhase, done: Int64, total: Int64) {
        let (from, share) =
            switch phase {
            case .verifyingSource: (0.15, 0.1)
            case .writing: (0.25, 0.45)
            case .validating: (0.7, 0.25)
            case .committing: (0.95, 0.05)
            }
        steps.report(from + share * (total > 0 ? min(1, Double(done) / Double(total)) : 0))
    }
}
