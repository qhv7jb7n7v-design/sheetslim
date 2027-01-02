import Foundation
import Synchronization
import Testing
import XLCore
import XLReport

@testable import XLApp

/// Does what it was told about each workbook, by the name of its file. A held workbook stays in work until it is let go
/// or cancelled.
final class BatchStandIn: BatchWorker {
    struct Job: Sendable, Equatable {
        let name: String
        let order: BatchOrder
        let target: URL
    }

    private struct State {
        var held: Set<String> = []
        /// Finish as they were told, whatever happens.
        var deaf: Set<String> = []
        var inWork: [String] = []
        var most = 0
        var examined: [String] = []
        var written: [Job] = []
        var progress: [String: @Sendable (Double) -> Void] = [:]
        var heldSizes: Set<String> = []
        /// Go on counting when they are cancelled, until they are let go.
        var deafSizes: Set<String> = []
        var counting: [String] = []
        var counted: [Count] = []
    }

    struct Count: Sendable, Equatable {
        let name: String
        let order: BatchOrder
    }

    let verdicts: [String: BatchVerdict]
    let outcomes: [String: BatchOutcome]
    let silent: Set<String>
    /// 5 bytes for the others.
    let sizes: [String: BatchSize]
    /// No size comes for them, though nobody cancelled.
    let unmeasured: Set<String>
    private let state = Mutex(State())

    init(
        verdicts: [String: BatchVerdict] = [:], outcomes: [String: BatchOutcome] = [:], silent: Set<String> = [],
        sizes: [String: BatchSize] = [:], unmeasured: Set<String> = []
    ) {
        self.verdicts = verdicts
        self.outcomes = outcomes
        self.silent = silent
        self.sizes = sizes
        self.unmeasured = unmeasured
    }

    func holdSize(_ names: String...) { state.withLock { $0.heldSizes.formUnion(names) } }
    func ignoreCancelOfSize(_ name: String) { state.withLock { _ = $0.deafSizes.insert(name) } }
    func releaseSize(_ names: String...) { state.withLock { $0.heldSizes.subtract(names) } }
    var counting: [String] { state.withLock(\.counting) }
    /// Every call, the cancelled ones too.
    var counted: [Count] { state.withLock(\.counted) }

    func hold(_ names: String...) { state.withLock { $0.held.formUnion(names) } }
    func ignoreCancel(_ name: String) { state.withLock { _ = $0.deaf.insert(name) } }
    func release(_ names: String...) { state.withLock { $0.held.subtract(names) } }
    var inWork: Set<String> { state.withLock { Set($0.inWork) } }
    var most: Int { state.withLock(\.most) }
    var examined: [String] { state.withLock(\.examined) }
    var written: [Job] { state.withLock(\.written) }
    /// From another thread, as the real work does.
    func tell(_ name: String, _ fraction: Double) async {
        let progress = state.withLock { $0.progress[name] }
        await Task.detached { progress?(fraction) }.value
    }

    func examine(_ file: BatchFile, progress: @escaping @Sendable (Double) -> Void) async -> BatchBook? {
        state.withLock { $0.examined.append(file.name) }
        guard await work(file.name, progress), !silent.contains(file.name) else { return nil }
        return BatchBook(
            id: file.id, url: file.url, size: file.size ?? 0, sha256: file.name,
            verdict: verdicts[file.name] ?? .ready(Self.plan()), automaticBytes: 1, hasMacros: false,
            looksLikeCopy: file.looksLikeCopy)
    }

    func write(
        _ book: BatchBook, _ order: BatchOrder, to target: URL, progress: @escaping @Sendable (Double) -> Void
    ) async -> BatchOutcome {
        state.withLock { $0.written.append(Job(name: book.name, order: order, target: target)) }
        guard await work(book.name, progress) else { return .notStarted }
        return outcomes[book.name]
            ?? .written(BatchCopy(url: target, before: 10, after: 5, cleanup: Cleanup(items: [], packed: 5)))
    }

    func measure(_ book: BatchBook, _ order: BatchOrder) async -> BatchSize? {
        let name = book.name
        state.withLock {
            $0.counted.append(Count(name: name, order: order))
            $0.counting.append(name)
            $0.most = max($0.most, $0.inWork.count + $0.counting.count)
        }
        defer {
            state.withLock { state in
                if let index = state.counting.firstIndex(of: name) { state.counting.remove(at: index) }
            }
        }
        await Task.yield()
        while state.withLock({ $0.heldSizes.contains(name) }) {
            if Task.isCancelled, !state.withLock({ $0.deafSizes.contains(name) }) { return nil }
            try? await Task.sleep(for: .milliseconds(1))
        }
        guard !Task.isCancelled, !unmeasured.contains(name) else { return nil }
        return sizes[name] ?? .bytes(5)
    }

    /// False: cancelled.
    private func work(_ name: String, _ progress: @escaping @Sendable (Double) -> Void) async -> Bool {
        state.withLock {
            $0.inWork.append(name)
            $0.most = max($0.most, $0.inWork.count + $0.counting.count)
            $0.progress[name] = progress
        }
        defer { state.withLock { $0.inWork.removeAll { $0 == name } } }
        await Task.yield()
        while state.withLock({ $0.held.contains(name) }) {
            if Task.isCancelled, !state.withLock({ $0.deaf.contains(name) }) { return false }
            // an interrupted sleep returns at once: a deaf one goes round until it is let go
            try? await Task.sleep(for: .milliseconds(1))
        }
        return state.withLock({ $0.deaf.contains(name) }) || !Task.isCancelled
    }

    // MARK: Plans

    static func plan(_ kinds: SimpleQuestion.Kind...) -> SimplePlan {
        SimplePlan(
            automatic: [OpportunityID(rawValue: "PKG-001")],
            questions: kinds.map {
                SimpleQuestion(
                    id: "\($0)", kind: $0, opportunities: $0 == .signature ? [] : [OpportunityID(rawValue: "\($0)")],
                    grants: [], savedBytes: nil, isRequired: $0 == .signature, fixesOpening: false)
            }, advancedOnly: [], advancedOnlyBytes: 0)
    }
}

/// A batch with everything around it stood in for.
@MainActor final class BatchBench {
    /// What happened around the model, told from any thread.
    final class Log: Sendable {
        struct Entries {
            var opened: [String] = []
            var closed: [String] = []
            var needed: [Int64] = []
            var made = 0
            var removed: [URL] = []
        }
        let entries = Mutex(Entries())
        var now: (opened: [String], closed: [String], needed: [Int64], made: Int, removed: [URL]) {
            entries.withLock { ($0.opened, $0.closed, $0.needed, $0.made, $0.removed) }
        }
    }

    nonisolated static let parent = URL(filePath: "/copies", directoryHint: .isDirectory)
    nonisolated static let folder = URL(filePath: "/copies/Optimized", directoryHint: .isDirectory)

    let worker: BatchStandIn
    let log = Log()
    let quitGuard = QuitGuard()
    let model: BatchModel
    private(set) var ended = 0
    private(set) var questionRuns = 0
    private(set) var awake = 0
    private(set) var awakeTimes = 0

    init(
        _ files: [BatchFile], _ worker: BatchStandIn = BatchStandIn(), space: BatchFolderFailure? = nil,
        failure: BatchFolderFailure? = nil, refresh: Duration = .milliseconds(1)
    ) {
        self.worker = worker
        let log = log
        final class Box { weak var bench: BatchBench? }
        let box = Box()
        let gate = Gate()
        self.gate = gate
        model = BatchModel(
            worker: worker,
            look: { _ in BatchIntakeResult(files: files, innerFolders: 1, unreadableFolders: 0) },
            rules: BatchModel.Rules(
                questions: { books, included in
                    box.bench?.questionRuns += 1
                    return Self.questions(books, included)
                },
                order: { book, ticked in
                    guard let plan = book.verdict.plan else { return nil }
                    if plan.questions.contains(where: \.isRequired), !ticked.contains(.signature) { return nil }
                    let given = plan.questions.filter { ticked.contains($0.kind) }
                    let selection = given.reduce(plan.automatic) { $0.union($1.opportunities) }
                    return selection.isEmpty ? nil : BatchOrder(selection: selection, granted: [])
                },
                names: { Dictionary(uniqueKeysWithValues: $0.map { ($0.id, "copy of \($0.name)") }) }),
            folder: BatchModel.Folder(
                checkSpace: { _, needed throws(BatchFolderFailure) in
                    log.entries.withLock { $0.needed.append(needed) }
                    if let space { throw space }
                },
                create: { _ throws(BatchFolderFailure) in
                    await gate.pass()
                    if let failure { throw failure }
                    log.entries.withLock { $0.made += 1 }
                    return Self.folder
                },
                removeIfEmpty: { url in log.entries.withLock { $0.removed.append(url) } }),
            access: { url in
                log.entries.withLock { $0.opened.append(url.lastPathComponent) }
                return { log.entries.withLock { $0.closed.append(url.lastPathComponent) } }
            },
            keepAwake: {
                box.bench?.awake += 1
                box.bench?.awakeTimes += 1
                return { box.bench?.awake -= 1 }
            }, quitGuard: quitGuard, refresh: refresh)
        box.bench = self
        model.onEnd = { [weak self] in self?.ended += 1 }
    }

    let gate: Gate

    /// Closed until it is opened; a cancelled task waits like any other.
    final class Gate: Sendable {
        private let isClosed = Mutex(false)
        private let waiting = Mutex(0)
        var isWaitedAt: Bool { waiting.withLock { $0 > 0 } }
        func close() { isClosed.withLock { $0 = true } }
        func open() { isClosed.withLock { $0 = false } }
        func pass() async {
            waiting.withLock { $0 += 1 }
            while isClosed.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(1)) }
            waiting.withLock { $0 -= 1 }
        }
    }

    static func questions(_ books: [BatchBook], _ included: Set<UUID>) -> [BatchQuestion] {
        [SimpleQuestion.Kind.signature, .names, .styleMerge].compactMap { kind in
            let entries = books.filter { included.contains($0.id) }.compactMap { book in
                book.verdict.plan?.questions.first { $0.kind == kind }.map {
                    BatchQuestion.Entry(id: book.id, name: book.name, question: $0, hasMacros: false)
                }
            }
            return entries.isEmpty ? nil : BatchQuestion(kind: kind, entries: entries)
        }
    }

    static func file(_ name: String, size: Int64? = 10, looksLikeCopy: Bool = false) -> BatchFile {
        BatchFile(url: URL(filePath: "/books/\(name)"), size: size, looksLikeCopy: looksLikeCopy)
    }

    static func files(_ names: String...) -> [BatchFile] { names.map { file($0) } }

    var snapshot: BatchSnapshot { model.snapshot }
    var result: BatchResult? { if case .finished(let result) = snapshot.state { result } else { nil } }
    var progress: BatchProgress? {
        switch snapshot.state {
        case .examining(let progress), .writing(let progress): progress
        case .listing, .choosing, .finished: nil
        }
    }
    var isChoosing: Bool { snapshot.state == .choosing }

    func id(_ name: String) -> UUID? { snapshot.books.first { $0.name == name }?.id }
    func outcomes() -> [String: BatchOutcome] {
        Dictionary(uniqueKeysWithValues: (result?.entries ?? []).map { ($0.name, $0.outcome) })
    }

    func start() { model.start([URL(filePath: "/books", directoryHint: .isDirectory)]) }
    func analyze() async {
        start()
        await model.task?.value
    }
    /// The exact sizes of the ticks of now.
    func measure() async throws {
        #expect(try await until { !snapshot.isMeasuring && model.measuring.isEmpty })
    }
    func write() async {
        model.write(into: Self.parent)
        await model.task?.value
    }
}

extension BatchOutcome {
    var isWritten: Bool { if case .written = self { true } else { false } }
}
