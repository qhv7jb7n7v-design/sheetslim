import Foundation
import Observation
import Synchronization
import XLCore
import XLReport

/// The comparison of one window (design 10.1, section 8): the two places, the work, what has changed, the workbook with
/// marks. The steps follow the work itself and not the window that draws them. Whoever owns it calls `shutDown` when
/// the window closes: SwiftUI may keep the state of a closed window, so nothing waits for `deinit`.
@MainActor @Observable
final class CompareModel {
    enum Phase: Sendable, Equatable {
        /// The two places.
        case choosing
        case comparing(BookComparePhase, fraction: Double)
        /// What has changed.
        case compared
        case writing(ExecutionPhase, fraction: Double)
        case saved(CompareSaved)
        /// The workbook with marks is not saved.
        case stopped(ExecutionError)
    }

    typealias Access = BatchModel.Access

    /// False before `start` and after `shutDown`: the window shows something else.
    private(set) var isActive = false
    private(set) var phase = Phase.choosing
    private(set) var old = CompareSlot.empty
    private(set) var new = CompareSlot.empty
    /// Why the workbook in this place could not be compared; gone with it.
    private(set) var refusals: [CompareSide: CompareRefusal] = [:]
    private(set) var comparesFormats = false
    private(set) var notice: CompareNotice?
    private(set) var isCancelling = false

    /// Kept until other workbooks are chosen: the way back from the saved workbook leads to it.
    private(set) var result: Compared?
    /// What of it is seen; follows `filter` when it is counted.
    private(set) var listing: CompareListing?
    private(set) var filter = CompareFilter()
    private(set) var isFiltering = false
    /// What the person opened or closed, by the section.
    private(set) var folds: [Int: Bool] = [:]
    private(set) var opensRecalculated = false
    /// By the name of the sheet in the old workbook. What the comparison on the screen was made with.
    private(set) var keyColumns: [String: Int] = [:]

    @ObservationIgnored private let engine: CompareEngine
    @ObservationIgnored private let look: @Sendable (URL) -> CompareFile.Facts
    @ObservationIgnored private let access: Access
    @ObservationIgnored private let quitGuard: QuitGuard
    @ObservationIgnored private let refresh: Duration
    /// What a screen reader is to say when something comes with no key press.
    @ObservationIgnored private let say: @MainActor (String) -> Void
    let language: ReportLanguage

    /// Changes with every start and end: what an older task brings is dropped.
    @ObservationIgnored private var run = 0
    /// The comparison or the write started last; tests wait for it.
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    /// The questions to the disk about the files of each drop; tests wait for the last.
    @ObservationIgnored private(set) var looking: Task<Void, Never>?
    /// Of the last file put into each place: an answer about an older one is dropped.
    @ObservationIgnored private var tickets: [CompareSide: Int] = [:]
    @ObservationIgnored private var lastTicket = 0
    /// The last count of the filter; tests wait for it.
    @ObservationIgnored private(set) var filtering: Task<Void, Never>?

    init(
        engine: CompareEngine, language: ReportLanguage,
        look: @escaping @Sendable (URL) -> CompareFile.Facts = { CompareFile.Facts($0) },
        access: @escaping Access = BatchModel.securityScope, quitGuard: QuitGuard = .shared,
        refresh: Duration = .milliseconds(100), say: @escaping @MainActor (String) -> Void = { Announcement.post($0) }
    ) {
        self.engine = engine
        self.language = language
        self.look = look
        self.access = access
        self.quitGuard = quitGuard
        self.refresh = refresh
        self.say = say
        quitGuard.register(self)
    }

    private var presenter: ComparePresenter { ComparePresenter(language: language) }

    // MARK: The two places

    func start() {
        guard !isActive else { return }
        isActive = true
    }

    func slot(_ side: CompareSide) -> CompareSlot { side == .old ? old : new }

    private func set(_ side: CompareSide, _ slot: CompareSlot) {
        if side == .old { old = slot } else { new = slot }
        refusals[side] = nil
        // another workbook has other sheets and other columns
        keyColumns = [:]
        result = nil
        listing = nil
    }

    /// Two different workbooks, neither of them refused.
    var canCompare: Bool { isActive && phase == .choosing && need == nil }

    /// What is missing before the comparison.
    enum Need: Sendable, Equatable { case both, old, new, anotherFile, replacement }

    var need: Need? {
        switch (old.file, new.file) {
        case (nil, nil): .both
        case (nil, _?): .old
        case (_?, nil): .new
        case (let old?, let new?):
            old.isSameFile(as: new) ? .anotherFile : refusals.isEmpty ? nil : .replacement
        }
    }

    /// The names say "before" and "after", and the dates of the files say the opposite. Not for seconds: the places
    /// show the minute, and two files with the same time in them would be called different.
    var looksSwapped: Bool {
        guard let before = old.file?.facts.modified, let after = new.file?.facts.modified, need == nil else {
            return false
        }
        return before.timeIntervalSince(after) >= 60
    }

    /// Files of one drop or panel. `side`: the place they were given to; nil: the window around the places. Two files
    /// take both places, the older one is "Before".
    func put(_ urls: [URL], into side: CompareSide?) {
        guard isActive, !urls.isEmpty else { return }
        guard phase == .choosing else {
            if isWriting { note(.waitForWrite) } else if !isWorking { note(.otherBooks) }
            return
        }
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return note(.notAFile) }
        if files.count > 1 {
            notice = files.count > 2 ? .firstTwo : nil
            wait(for: Array(files.prefix(2)), sides: [.old, .new])
        } else if let side = side ?? (old.isEmpty ? .old : new.isEmpty ? .new : nil) {
            notice = nil
            wait(for: files, sides: [side])
        } else {
            note(.bothTaken)
        }
    }

    private func wait(for urls: [URL], sides: [CompareSide]) {
        lastTicket += 1
        let ticket = lastTicket
        let before = sides.map(slot)
        for (side, url) in zip(sides, urls) {
            tickets[side] = ticket
            set(side, .waiting(name: url.lastPathComponent))
        }
        let holds = urls.map { CompareFile.Hold(access($0)) }
        let look = look
        let previous = looking
        looking = Task { [weak self] in
            let facts = await OffMain.run { urls.map(look) }
            await previous?.value
            guard let self, let facts else { return }
            let files = zip(urls, facts).enumerated().map { CompareFile(url: $1.0, facts: $1.1, hold: holds[$0]) }
            arrive(files, sides: sides, ticket: ticket, before: before)
        }
    }

    private func arrive(_ files: [CompareFile], sides: [CompareSide], ticket: Int, before: [CompareSlot]) {
        guard isActive else { return }
        if files.contains(where: \.facts.isDirectory) {
            for (side, slot) in zip(sides, before) where tickets[side] == ticket {
                // what was being looked at then has no answer to come any more
                set(side, slot.file.map(CompareSlot.file) ?? .empty)
            }
            return note(.folder)
        }
        var files = files
        if files.count == 2, let first = files[0].facts.modified, let second = files[1].facts.modified, second < first {
            files.swapAt(0, 1)
        }
        for (side, file) in zip(sides, files) where tickets[side] == ticket { set(side, .file(file)) }
    }

    func swap() {
        guard isActive, phase == .choosing, old.file != nil || new.file != nil,
            !(old.isWaiting || new.isWaiting)
        else { return }
        (old, new) = (new, old)
        refusals = Dictionary(uniqueKeysWithValues: refusals.map { ($0.key == .old ? .new : .old, $0.value) })
        keyColumns = [:]
        result = nil
        listing = nil
        notice = nil
        if let old = old.file, let new = new.file { say(presenter.swapped(old.name, new.name)) }
    }

    func setComparesFormats(_ isOn: Bool) {
        guard isActive, phase == .choosing else { return }
        comparesFormats = isOn
    }

    private func note(_ new: CompareNotice) {
        notice = new
        say(presenter.words(new))
    }

    /// The desk has something to tell: a report was saved or was not, Excel did not open the workbook.
    func tell(_ news: CompareNotice) {
        guard isActive else { return }
        note(news)
    }

    // MARK: The comparison

    func compare() {
        guard canCompare else { return }
        begin(keys: keyColumns, from: .choosing)
    }

    /// The same two workbooks with the rows told by these columns.
    func compareAgain(keys: [String: Int]) {
        guard isActive, phase == .compared, keys != keyColumns else { return }
        begin(keys: keys, from: .compared)
    }

    private func begin(keys: [String: Int], from origin: Phase) {
        guard let old = old.file, let new = new.file else { return }
        run += 1
        let run = run
        notice = nil
        isCancelling = false
        phase = .comparing(.readingOld, fraction: 0)
        var options = BookCompareOptions()
        options.comparesFormats = comparesFormats
        options.keyColumns = keys
        let ticker = Ticker<BookComparePhase>(.readingOld)
        let engine = engine
        let previous = task
        task = Task { [weak self] in
            await previous?.value
            guard let watching = self?.watch(run, ticker, { .comparing($0, fraction: $1) }) else { return }
            defer { watching.cancel() }
            let options = options
            let outcome = await engine.compare(old, new, options) { ticker.report($0, Self.whole($0, $1)) }
            guard let self, self.run == run else { return }
            finish(outcome, keys: keys, from: origin)
        }
    }

    private func finish(_ outcome: Result<Compared, CompareFailure>, keys: [String: Int], from origin: Phase) {
        isCancelling = false
        switch outcome {
        case .success(let compared):
            result = compared
            keyColumns = keys
            filter = CompareFilter()
            listing = compared.listing
            folds = [:]
            opensRecalculated = false
            phase = .compared
            say(presenter.news(compared.words))
        case .failure(.cancelled):
            phase = origin
        case .failure(.refused(let reasons)):
            result = nil
            listing = nil
            refusals = reasons
            phase = .choosing
            say(presenter.news(reasons))
        }
    }

    /// The three phases on one bar. Reading the two files takes most of the time.
    private nonisolated static func whole(_ phase: BookComparePhase, _ fraction: Double) -> Double {
        let part = min(1, max(0, fraction))
        return switch phase {
        case .readingOld: part * 0.35
        case .readingNew: 0.35 + part * 0.35
        case .comparing: 0.7 + part * 0.3
        }
    }

    // MARK: What is seen of it

    func setFilter(_ new: CompareFilter) {
        guard let result, new != filter else { return }
        let isTheSame = new.group == filter.group && new.words == filter.words
        filter = new
        if isTheSame { return }
        filtering?.cancel()
        folds = [:]
        guard new.isOn else {
            isFiltering = false
            listing = result.listing
            return
        }
        isFiltering = true
        let sections = result.words.sections
        filtering = Task { [weak self] in
            let counted = await Self.list(sections, new)
            guard !Task.isCancelled, let self else { return }
            listing = counted
            isFiltering = false
        }
    }

    @concurrent private nonisolated static func list(
        _ sections: [CompareSection], _ filter: CompareFilter
    ) async -> CompareListing {
        CompareListing(sections, filter: filter)
    }

    func fold(_ section: Int, isOpen: Bool) { folds[section] = isOpen }
    func foldRecalculated(isOpen: Bool) { opensRecalculated = isOpen }

    // MARK: The workbook with marks

    /// Something to mark, and a workbook that takes the marks.
    var canSave: Bool {
        guard isActive, let result, result.blocker == nil, hasChanges else { return false }
        return switch phase {
        case .compared, .stopped: true
        case .choosing, .comparing, .writing, .saved: false
        }
    }

    var hasChanges: Bool {
        result.map { !$0.listing.sections.isEmpty || !$0.listing.recalculated.isEmpty } ?? false
    }

    /// From the chosen place until the last temporary file is gone.
    var isWriting: Bool {
        guard isActive, case .writing = phase else { return false }
        return true
    }

    /// A comparison or a write.
    var isWorking: Bool {
        guard isActive else { return false }
        return switch phase {
        case .comparing, .writing: true
        case .choosing, .compared, .saved, .stopped: false
        }
    }

    /// `target` has been checked: it is neither of the two workbooks.
    func write(to target: URL) {
        guard canSave, let result else { return }
        run += 1
        let run = run
        notice = nil
        isCancelling = false
        phase = .writing(.verifyingSource, fraction: 0)
        let ticker = Ticker<ExecutionPhase>(.verifyingSource)
        // the write reads the new workbook: its access is held until the end
        let files = [old.file, new.file]
        let previous = task
        // the guard holds the task, and the task holds the model: the end of the program waits for its cleanup
        task = quitGuard.guarded(owner: self, cleans: true) {
            await previous?.value
            guard self.run == run, !Task.isCancelled else {
                if self.run == run { self.phase = .stopped(.cancelled) }
                return
            }
            let watching = self.watch(run, ticker) { .writing($0, fraction: $1) }
            defer { watching.cancel() }
            let outcome = await result.write(target, WriteTicks(ticker: ticker))
            withExtendedLifetime(files) {}
            guard self.run == run else { return }
            self.isCancelling = false
            self.notice = nil
            switch outcome {
            case .success(let saved): self.phase = .saved(saved)
            case .failure(let error): self.phase = .stopped(error)
            }
            self.say(self.presenter.news(self.phase))
        }
    }

    /// For the end of the program: when this returns, the unfinished workbook is gone or the finished one is whole.
    func cancelWriteAndWait() async {
        guard isWriting else { return }
        cancel()
        await task?.value
    }

    // MARK: The ways back

    func cancel() {
        guard isWorking, !isCancelling else { return }
        isCancelling = true
        task?.cancel()
    }

    /// One step back: from the saved workbook to the changes, from the changes to the two places, where the files stay.
    /// False: from the two places the way leads out of the comparison, and that is for the desk.
    func back() -> Bool {
        guard isActive else { return false }
        switch phase {
        case .saved, .stopped:
            notice = nil
            phase = .compared
        case .compared:
            notice = nil
            filtering?.cancel()
            phase = .choosing
        case .comparing, .writing: cancel()
        case .choosing: return false
        }
        return true
    }

    /// Two empty places.
    func another() {
        guard isActive, !isWorking else { return }
        reset()
    }

    /// The window is closed or shows something else: nothing goes on. A write is cancelled, and its cleanup is waited
    /// for by the end of the program only. The access to the files ends with the work.
    func shutDown() {
        guard isActive else { return }
        isActive = false
        task?.cancel()
        reset()
    }

    private func reset() {
        run += 1
        looking?.cancel()
        filtering?.cancel()
        tickets = [:]
        (old, new) = (.empty, .empty)
        refusals = [:]
        comparesFormats = false
        notice = nil
        isCancelling = false
        result = nil
        listing = nil
        filter = CompareFilter()
        isFiltering = false
        folds = [:]
        opensRecalculated = false
        keyColumns = [:]
        phase = .choosing
    }

    // MARK: Progress

    /// The callbacks of the work come from any thread and as often as they like: the screen asks by itself.
    private func watch<Stage: Sendable & Equatable>(
        _ run: Int, _ ticker: Ticker<Stage>, _ make: @escaping (Stage, Double) -> Phase
    ) -> Task<Void, Never> {
        let refresh = refresh
        return Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.run == run, isWorking else { return }
                let (stage, fraction) = ticker.now
                let phase = make(stage, fraction)
                if phase != self.phase { self.phase = phase }
                try? await Task.sleep(for: refresh)
            }
        }
    }
}

extension CompareSlot {
    fileprivate var isWaiting: Bool { if case .waiting = self { true } else { false } }
}

/// The last word of the work, never back.
private final class Ticker<Stage: Sendable>: Sendable {
    private let state: Mutex<(Stage, Double)>

    init(_ stage: Stage) { state = Mutex((stage, 0)) }

    var now: (Stage, Double) { state.withLock { $0 } }

    func report(_ stage: Stage, _ fraction: Double) {
        state.withLock { if fraction >= $0.1 { $0 = (stage, min(1, fraction)) } }
    }
}

private struct WriteTicks: ExecutionProgress {
    let ticker: Ticker<ExecutionPhase>

    func report(_ phase: ExecutionPhase, done: Int64, total: Int64) {
        let (from, share): (Double, Double) =
            switch phase {
            case .verifyingSource: (0, 0.15)
            case .writing: (0.15, 0.5)
            case .validating: (0.65, 0.3)
            case .committing: (0.95, 0.05)
            }
        ticker.report(phase, from + share * (total > 0 ? min(1, Double(done) / Double(total)) : 0))
    }
}
