import Foundation
import Observation
import XLCore
import XLReport

/// The batch of one window (design 8.1): looks at the workbooks, keeps the common choice, writes the copies. The steps
/// follow the work itself and not the window that draws them. Whoever owns it calls `shutDown` when the window closes:
/// SwiftUI may keep the state of a closed window, so nothing waits for `deinit`.
@MainActor @Observable
final class BatchModel {
    /// Starts the access to what the person gave and returns what ends it. A refusal of the system is no error: the
    /// reading tells.
    typealias Access = @Sendable (URL) -> @Sendable () -> Void

    /// The disk around the copies. All of it runs off the main actor.
    struct Folder: Sendable {
        /// Whether so many bytes fit where the folder is to be made.
        let checkSpace: @Sendable (_ parent: URL, _ needed: Int64) async throws(BatchFolderFailure) -> Void
        let create: @Sendable (_ parent: URL) async throws(BatchFolderFailure) -> URL
        /// A folder with anything in it stays.
        let removeIfEmpty: @Sendable (_ folder: URL) async -> Void
    }

    /// Rules over the plans of the workbooks.
    struct Rules {
        /// All the workbooks of the list and those of them that are ticked.
        let questions: ([BatchBook], Set<UUID>) -> [BatchQuestion]
        /// nil: nothing of this workbook is written with these ticks.
        let order: (BatchBook, Set<SimpleQuestion.Kind>) -> BatchOrder?
        /// The names of the copies in one new folder, of the workbooks that are written.
        /// Asks the disk for the real extensions.
        let names: @Sendable ([BatchBook]) async -> [UUID: String]
    }

    /// `ticked` is only of the questions there are; a tick is remembered for the workbooks it was given for, and for no
    /// others.
    private(set) var snapshot = BatchModel.blank
    /// There is a batch to show. False before `start`, after a cancelled analysis and after `shutDown`.
    private(set) var isActive = false

    /// "Cancel" ended the analysis: the window is to be an empty one. Not called by `shutDown`.
    @ObservationIgnored var onEnd: @MainActor () -> Void = {}

    @ObservationIgnored private let worker: any BatchWorker
    @ObservationIgnored private let look: @Sendable ([URL]) -> BatchIntakeResult
    @ObservationIgnored private let rules: Rules
    @ObservationIgnored private let folder: Folder
    @ObservationIgnored private let access: Access
    @ObservationIgnored private let keepAwake: SleepBlocker.Hold
    @ObservationIgnored private let quitGuard: QuitGuard
    @ObservationIgnored private let atOnce: Int
    @ObservationIgnored private let refresh: Duration

    /// Ends the access to what was given.
    @ObservationIgnored private var releases: [@Sendable () -> Void] = []
    /// Changes with every start and end: what an older task brings is dropped.
    @ObservationIgnored private var run = 0
    /// The last one started; the next begins after it. Tests wait for it.
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var ledger: BatchLedger?
    /// By the place in the list, while they are analyzed.
    @ObservationIgnored private var examined: [Int: BatchBook] = [:]
    /// The workbooks that were in the question when it was ticked, also those that are left out now. A consent is not
    /// carried to a workbook the person did not see there (НФТ-5).
    @ObservationIgnored private var agreed: [SimpleQuestion.Kind: Set<UUID>] = [:]
    /// What "Save Copies…" of now would write.
    @ObservationIgnored private var orders: [UUID: BatchOrder] = [:]
    /// The exact sizes so far, also of ticks that were taken back.
    @ObservationIgnored private var known: [Measured: BatchSize] = [:]
    /// In work, the cancelled ones too until they have let go of their files and memory. Tests wait for them.
    @ObservationIgnored private(set) var measuring: [Measured: Task<Void, Never>] = [:]
    @ObservationIgnored private var cancelWasAsked = false

    private static let blank = BatchSnapshot(
        state: .listing, step: .found, intake: BatchIntakeResult(files: [], innerFolders: 0, unreadableFolders: 0))

    /// `refresh`: how often the progress reaches the screen.
    init(
        worker: any BatchWorker, look: @escaping @Sendable ([URL]) -> BatchIntakeResult, rules: Rules, folder: Folder,
        access: @escaping Access = BatchModel.securityScope,
        keepAwake: @escaping SleepBlocker.Hold = SleepBlocker.system,
        quitGuard: QuitGuard = .shared, atOnce: Int = 2, refresh: Duration = .milliseconds(100)
    ) {
        self.worker = worker
        self.look = look
        self.rules = rules
        self.folder = folder
        self.access = access
        self.keepAwake = keepAwake
        self.quitGuard = quitGuard
        self.atOnce = atOnce
        self.refresh = refresh
        quitGuard.register(self)
    }

    /// In the sandbox a file or a folder from a drop or a panel may need this.
    nonisolated static let securityScope: Access = { url in
        let started = url.startAccessingSecurityScopedResource()
        return {
            if started { url.stopAccessingSecurityScopedResource() }
        }
    }

    // MARK: What the window asks

    /// Listing, analysis or writing.
    var isWorking: Bool {
        guard isActive else { return false }
        return switch snapshot.state {
        case .listing, .examining, .writing: true
        case .choosing, .finished: false
        }
    }

    /// From "Save Copies…" until the last temporary file is gone. A closed window writes nothing the person can see.
    var isWriting: Bool {
        guard isActive, case .writing = snapshot.state else { return false }
        return true
    }

    /// Files and folders of one drop or panel; in place of the batch there was. Not while copies are written.
    func start(_ urls: [URL]) {
        guard !urls.isEmpty, !isWriting else { return }
        end()
        isActive = true
        releases = urls.map(access)
        let run = run
        let previous = [task].compactMap(\.self) + measuring.values
        task = Task {
            for work in previous { await work.value }
            guard self.run == run else { return }
            let sleepAgain = keepAwake()
            defer { sleepAgain() }
            await examine(urls, run: run)
        }
    }

    /// `.save`, `.showInFinder` and `.anotherBooks` are for the window, which has the panels.
    func perform(_ action: BatchAction) {
        guard isActive else { return }
        if case .cancel = action { return cancel() }
        guard case .choosing = snapshot.state else { return }
        var new = snapshot
        switch action {
        case .next:
            guard new.step == .found, new.needsPermissions else { return }
            new.step = .permissions
        case .back:
            guard new.step == .permissions else { return }
            new.step = .found
        case .includeBook(let id, let isOn):
            guard new.included.contains(id) != isOn,
                new.books.contains(where: { $0.id == id && $0.verdict.plan != nil })
            else { return }
            if isOn { new.included.insert(id) } else { new.included.remove(id) }
            new.questions = rules.questions(new.books, new.included)
            count(&new)
            if !new.needsPermissions { new.step = .found }
        case .tick(let kind, let isOn):
            guard new.ticked.contains(kind) != isOn, let question = new.questions.first(where: { $0.kind == kind })
            else { return }
            agreed[kind] = isOn ? agreed[kind, default: []].union(question.entries.map(\.id)) : nil
            count(&new)
        case .save, .cancel, .showInFinder, .anotherBooks: return
        }
        new.folderFailure = nil
        snapshot = new
        measure()
    }

    /// Writes the copies into a new folder in `parent`, which the panel gave. Only what the choice of now says.
    func write(into parent: URL) {
        guard isActive, case .choosing = snapshot.state, !orders.isEmpty else { return }
        let chosen = snapshot.books.filter { snapshot.included.contains($0.id) }
        let list = Writing(
            books: chosen.filter { orders[$0.id] != nil }, orders: orders,
            left: chosen.filter { orders[$0.id] == nil }.reduce(into: [:]) { left, book in
                let isUnsigned = book.verdict.plan?.questions.contains { $0.kind == .signature } == true
                // `order` is nil without a consent only: a workbook with nothing to remove is "compact" from the start
                left[book.id] =
                    isUnsigned && !snapshot.ticked.contains(.signature) ? .failed(.signatureNotAllowed) : .notAllowed
            }, all: chosen, step: snapshot.step)
        let ledger = BatchLedger(list.books.map { ($0.name, $0.size) })
        self.ledger = ledger
        cancelWasAsked = false
        run += 1
        let run = run
        snapshot.folderFailure = nil
        snapshot.fileCameWhileWriting = false
        snapshot.step = .copy
        snapshot.state = .writing(ledger.progress)
        // the sizes are not waited for, but what counts them has to let go of the files and the memory first
        let previous = [task].compactMap(\.self) + stopMeasuring()
        // the guard holds the task, and the task holds the model: the end of the program waits for its cleanup
        task = quitGuard.guarded(owner: self, cleans: true) {
            for work in previous { await work.value }
            let sleepAgain = self.keepAwake()
            defer { sleepAgain() }
            await self.write(list, ledger, into: parent, run: run)
        }
    }

    /// A file came into the window during the write: it is not taken, and the screen says so.
    func noteFileWhileWriting() {
        guard isWriting else { return }
        snapshot.fileCameWhileWriting = true
    }

    /// The window is closed, or other workbooks are chosen: nothing goes on. A write is cancelled, its cleanup is waited
    /// for by the end of the program only. The access to the originals ends with the work.
    func shutDown() {
        end()
    }

    /// For the end of the program: when this returns, the copies in work are gone and the finished ones are whole.
    func cancelWriteAndWait() async {
        guard isWriting else { return }
        cancel()
        await task?.value
    }

    // MARK: The end

    private func cancel() {
        switch snapshot.state {
        case .listing, .examining:
            end()
            onEnd()
        case .writing:
            cancelWasAsked = true
            ledger?.cancel()
            task?.cancel()
            publish()
        case .choosing, .finished: break
        }
    }

    private func end() {
        let isBusy = isWorking
        run += 1
        if isActive { isActive = false }
        let releases = releases
        self.releases = []
        var atWork = stopMeasuring()
        if isBusy, let task {
            task.cancel()
            atWork.append(task)
        }
        if atWork.isEmpty {
            for release in releases { release() }
        } else if !releases.isEmpty {
            // the files are read until the tasks end
            Task {
                for work in atWork { await work.value }
                for release in releases { release() }
            }
        }
        examined = [:]
        orders = [:]
        known = [:]
        agreed = [:]
        ledger = nil
        if snapshot != Self.blank { snapshot = Self.blank }
    }

    // MARK: Progress

    /// The callbacks of the work come from any thread and as often as they like: the screen asks by itself.
    private func watch(_ run: Int) -> Task<Void, Never> {
        let refresh = refresh
        return Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.run == run else { return }
                self.publish()
                try? await Task.sleep(for: refresh)
            }
        }
    }

    /// What is known now goes to the screen; nothing when it is there already.
    func publish() {
        guard isActive, let ledger else { return }
        var new = snapshot
        switch new.state {
        case .examining:
            new.state = .examining(ledger.progress)
            if new.books.count != examined.count { take(&new) }
        case .writing: new.state = .writing(ledger.progress)
        case .listing, .choosing, .finished: return
        }
        if new != snapshot { snapshot = new }
    }

    /// The analyzed workbooks in the order of the list, ticked but for our own copies.
    private func take(_ new: inout BatchSnapshot) {
        new.books = examined.sorted { $0.key < $1.key }.map(\.value)
        new.included = Set(new.books.filter { $0.verdict.plan != nil && !$0.looksLikeCopy }.map(\.id))
    }

    // MARK: The analysis

    private func examine(_ urls: [URL], run: Int) async {
        let look = look
        guard let intake = await OffMain.run({ look(urls) }), self.run == run else { return }
        let files = intake.files
        let ledger = BatchLedger(files.map { ($0.name, $0.size) })
        self.ledger = ledger
        snapshot.intake = intake
        snapshot.state = .examining(ledger.progress)
        let watching = watch(run)
        defer { watching.cancel() }
        let worker = worker
        await BatchQueue.run(count: files.count, atOnce: atOnce, ledger: ledger) { index, progress in
            await worker.examine(files[index], progress: progress)
        } ended: { index, book in
            guard self.run == run else { return false }
            examined[index] = book ?? Self.unreadable(files[index])
            return true
        }
        guard self.run == run else { return }
        var new = snapshot
        take(&new)
        new.questions = rules.questions(new.books, new.included)
        count(&new)
        new.state = .choosing
        examined = [:]
        snapshot = new
        measure()
    }

    /// No answer though nobody cancelled: the list has every file all the same.
    private static func unreadable(_ file: BatchFile) -> BatchBook {
        BatchBook(
            id: file.id, url: file.url, size: file.size ?? 0, sha256: "", verdict: .skipped(.unreadable),
            automaticBytes: 0, hasMacros: false, looksLikeCopy: file.looksLikeCopy)
    }

    /// What the ticks give, after the questions are known.
    private func count(_ new: inout BatchSnapshot) {
        new.ticked = Set(
            new.questions.filter { question in
                agreed[question.kind].map { $0.isSuperset(of: question.entries.map(\.id)) } ?? false
            }.map(\.kind))
        orders = [:]
        for book in new.books where new.included.contains(book.id) {
            orders[book.id] = rules.order(book, new.ticked)
        }
        takeSizes(&new)
    }

    // MARK: The exact sizes

    struct Measured: Hashable, Sendable {
        /// Of the `BatchBook`.
        let book: UUID
        let order: BatchOrder
    }

    /// What is known of the orders of now.
    private func takeSizes(_ new: inout BatchSnapshot) {
        new.sizes = [:]
        for (book, order) in orders { new.sizes[book] = known[Measured(book: book, order: order)] }
        new.toMeasure = orders.count
        new.toWrite = orders.count - new.sizes.values.count { $0 == .noGain }
    }

    /// Counts what the orders of now still need, a few workbooks at once, and ends the rest. A cancelled one keeps its
    /// place until it is over: there are never more workbooks in memory than that.
    private func measure() {
        guard isActive, case .choosing = snapshot.state else { return }
        let missing = snapshot.books.compactMap { book in
            orders[book.id].map { (book: book, key: Measured(book: book.id, order: $0)) }
        }.filter { known[$0.key] == nil }
        let needed = Set(missing.map(\.key))
        for (key, work) in measuring where !needed.contains(key) { work.cancel() }
        let (run, worker) = (run, worker)
        for (book, key) in missing {
            guard measuring.count < atOnce else { return }
            if measuring[key] != nil { continue }
            measuring[key] = Task { [weak self] in
                let size = await worker.measure(book, key.order)
                // no answer though nobody cancelled: it must not be asked again and again
                self?.measured(key, size ?? (Task.isCancelled ? nil : .failed(.unreadable)), run: run)
            }
        }
    }

    private func measured(_ key: Measured, _ size: BatchSize?, run: Int) {
        measuring[key] = nil
        guard self.run == run else { return }
        if let size {
            known[key] = size
            var new = snapshot
            takeSizes(&new)
            let plan = new.books.first { $0.id == key.book }?.verdict.plan
            if size == .noGain, plan?.questions.allSatisfy({ $0.kind == .signature }) == true {
                new.gainless.insert(key.book)
            }
            if new != snapshot { snapshot = new }
        }
        measure()
    }

    private func stopMeasuring() -> [Task<Void, Never>] {
        for work in measuring.values { work.cancel() }
        return Array(measuring.values)
    }

    // MARK: The writing

    private struct Writing {
        let books: [BatchBook]
        let orders: [UUID: BatchOrder]
        /// Chosen, but nothing of them is written: what the result says of them.
        let left: [UUID: BatchOutcome]
        let all: [BatchBook]
        /// Where a failure of the folder leads back to.
        let step: SimpleStep
    }

    private func write(_ list: Writing, _ ledger: BatchLedger, into parent: URL, run: Int) async {
        let made: URL
        do throws(BatchFolderFailure) {
            guard let new = try await makeFolder(for: list.books, in: parent) else {
                return backToChoice(list, nil, run: run)
            }
            made = new
        } catch {
            return backToChoice(list, Task.isCancelled ? nil : error, run: run)
        }
        let names = await rules.names(list.books)
        let jobs = list.books.compactMap { book in
            list.orders[book.id].map { order in
                (book, order, made.appending(component: names[book.id] ?? book.name, directoryHint: .notDirectory))
            }
        }
        let watching = watch(run)
        defer { watching.cancel() }
        let worker = worker
        var outcomes = list.left
        var stoppedBy: ExecutionError?
        await BatchQueue.run(count: jobs.count, atOnce: atOnce, ledger: ledger) { index, progress in
            let (book, order, target) = jobs[index]
            return await worker.write(book, order, to: target, progress: progress)
        } ended: { index, outcome in
            outcomes[jobs[index].0.id] = outcome == .failed(.execution(.cancelled)) ? .notStarted : outcome
            guard case .failed(let failure) = outcome, failure.stopsBatch else { return true }
            if stoppedBy == nil, !Task.isCancelled, case .execution(let error) = failure { stoppedBy = error }
            return false
        }
        let entries = list.all.map {
            BatchResult.Entry(id: $0.id, name: $0.name, outcome: outcomes[$0.id] ?? .notStarted)
        }
        if !entries.contains(where: { if case .written = $0.outcome { true } else { false } }) {
            await removeIfEmpty(made)
        }
        guard self.run == run else { return }
        self.ledger = nil
        snapshot.state = .finished(
            BatchResult(
                folder: made, entries: entries,
                // a cancel that came after the last copy changed nothing
                wasCancelled: cancelWasAsked && stoppedBy == nil && entries.contains { $0.outcome == .notStarted },
                stoppedBy: stoppedBy,
                originalsVerified: !entries.contains {
                    if case .failed(let failure) = $0.outcome { failure.sawSourceChange } else { false }
                }))
    }

    /// nil: cancelled, and no folder is left.
    private func makeFolder(for books: [BatchBook], in parent: URL) async throws(BatchFolderFailure) -> URL? {
        guard !Task.isCancelled else { return nil }
        try await folder.checkSpace(parent, books.reduce(0) { $0 + $1.size })
        guard !Task.isCancelled else { return nil }
        let create = folder.create
        // a task of its own is not cancelled: a folder nobody waited for would stay behind
        let made = await Task { () -> Result<URL, BatchFolderFailure> in
            do throws(BatchFolderFailure) { return .success(try await create(parent)) } catch { return .failure(error) }
        }.value
        let url = try made.get()
        guard !Task.isCancelled else {
            await removeIfEmpty(url)
            return nil
        }
        return url
    }

    /// Also when the write is cancelled.
    private func removeIfEmpty(_ url: URL) async {
        let remove = folder.removeIfEmpty
        await Task { await remove(url) }.value
    }

    /// No folder: the choice is as it was.
    private func backToChoice(_ list: Writing, _ failure: BatchFolderFailure?, run: Int) {
        guard self.run == run else { return }
        ledger = nil
        var new = snapshot
        new.step = list.step
        new.folderFailure = failure
        new.state = .choosing
        snapshot = new
        measure()
    }
}
