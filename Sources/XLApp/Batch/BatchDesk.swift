import AppKit
import Observation
import XLCore
import XLReport

/// The window's side of the batch (design 8.1): what the person gave goes to the session of one workbook or to the
/// batch, the panel of the folder is shown here, and only one of the two is on the screen.
@MainActor @Observable
final class BatchDesk: FilePlace {
    let batch: BatchModel
    /// "Open in a New Window" of a workbook of the batch; the window puts in the real one.
    @ObservationIgnored var openElsewhere: @MainActor (URL) -> Void = { _ in }
    /// What the batch was started with: the access to its workbooks comes from here.
    @ObservationIgnored private var given: [URL] = []
    private let session: AnalysisSession
    @ObservationIgnored private let choose: @MainActor (_ startingAt: URL) async -> URL?
    @ObservationIgnored private let reveal: @MainActor (URL) -> Void
    /// Reads the names of one workbook from its file.
    @ObservationIgnored private let readNames: @Sendable (BatchBook) async -> NamesListModel?
    /// The lists of names that are being read, and those that are open.
    @ObservationIgnored private var reading: [UUID: Task<NamesListModel?, Never>] = [:]
    @ObservationIgnored private var openLists: [OpenList] = []
    /// The panel of the folder is open; tests wait for it.
    @ObservationIgnored private(set) var choosing: Task<Void, Never>?

    init(
        session: AnalysisSession, batch: BatchModel, choose: @escaping @MainActor (URL) async -> URL?,
        reveal: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
        readNames: @escaping @Sendable (BatchBook) async -> NamesListModel? = { await BatchBookWorker.names(of: $0) }
    ) {
        self.session = session
        self.batch = batch
        self.choose = choose
        self.reveal = reveal
        self.readNames = readNames
        // one URL: the session asks the disk what it is
        session.onFolder = { [weak self] in self?.take([$0]) }
        session.onStart = { [weak self] in
            guard let self else { return true }
            guard isFree else { return false }
            self.batch.shutDown()
            return true
        }
    }

    /// The desk of the program.
    convenience init(session: AnalysisSession, in book: BookWindow) {
        let language = session.language
        let localizer = Localizer(language: language)
        let panel = BatchFolderPanel(book: book)
        self.init(session: session, batch: .live(language: language)) { folder in
            await panel.choose(
                startingAt: folder, prompt: localizer.t(.intakeCopiesPrompt), message: localizer.t(.intakeCopiesMessage)
            )
        }
    }

    /// From a drop, the open panel or the system. `scope`: what the access to one file comes from, if not from itself.
    func open(_ urls: [URL], through scope: URL? = nil) {
        guard isFree else { return }
        if urls.count > 1, urls.allSatisfy(\.isFileURL), session.optimization?.isWriting != true {
            take(urls)
        } else {
            session.open(urls, through: scope)  // also the word about a file that came during a write
        }
    }

    /// No copies are being written and no panel is open: the batch may go. A file that comes during a write is told of.
    private var isFree: Bool {
        batch.noteFileWhileWriting()
        return !batch.isWriting && choosing == nil
    }

    private func take(_ urls: [URL]) {
        // a sheet or a panel of the copy is not taken away from the person
        guard isFree, session.optimization?.isChoosing != true else { return }
        session.close()
        given = urls
        batch.start(urls)
    }

    /// What was given and holds this workbook of the batch: the file itself or its folder.
    func scope(of book: URL) -> URL? {
        given.first { $0 == book } ?? given.first { book.path.hasPrefix($0.path + "/") }
    }

    // MARK: The names of a question

    private struct OpenList {
        weak var model: NamesListModel?
    }

    /// The names and links one question takes from one workbook. They are read when the list is opened, and whoever
    /// shows it lets go of it when it is closed: nothing is kept here. nil: the file cannot be read or has changed.
    func names(_ list: SimpleNamesList, of id: UUID) async -> NamesListModel? {
        guard let book = offered(id) else { return nil }
        let key = UUID()
        let work = Task { [readNames] in await readNames(book) }
        reading[key] = work
        let whole = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        reading[key] = nil
        // the window may have been closed meanwhile
        guard let whole, !work.isCancelled, offered(id) == book else { return nil }
        let part = whole.part(names: list.names, links: list.links)
        // fewer than the question says: better no list than a wrong one
        guard part.nameCount == list.names.count, part.linkCount == list.links.count else { return nil }
        openLists = openLists.filter { $0.model != nil } + [OpenList(model: part)]
        return part
    }

    private func offered(_ id: UUID) -> BatchBook? {
        guard batch.isActive, case .choosing = batch.snapshot.state else { return nil }
        return batch.snapshot.books.first { $0.id == id }
    }

    private func closeLists() {
        for work in reading.values { work.cancel() }
        for list in openLists { list.model?.close() }
        openLists = []
    }

    // MARK: Files from outside

    /// Of the workbook and the batch; what else the window has is known to `WindowPlace`.
    var load: WindowLoad {
        if batch.isActive || choosing != nil { return .work }
        return session.load
    }

    var takesMore: Bool {
        guard batch.isActive else { return load != .work }
        let shown = batch.snapshot
        guard choosing == nil, shown.step == .found, shown.ticked.isEmpty else { return false }
        switch shown.state {
        case .listing, .examining: return true
        case .choosing:
            // the checkboxes of the workbooks are as they came
            return shown.included
                == Set(shown.books.filter { $0.verdict.plan != nil && !$0.looksLikeCopy }.map(\.id))
        case .writing, .finished: return false
        }
    }

    func perform(_ action: BatchAction) {
        switch action {
        case .save: save()
        case .showInFinder:
            guard case .finished(let result) = batch.snapshot.state else { return }
            // a file selected opens its folder; the folder alone would open the one around it
            let first = result.entries.lazy.compactMap { entry -> URL? in
                if case .written(let copy) = entry.outcome { copy.url } else { nil }
            }.first
            if let first { reveal(first) }
        case .anotherBooks:
            guard !batch.isWriting else { return }
            batch.shutDown()
        case .next, .back, .cancel, .includeBook, .tick: batch.perform(action)
        }
    }

    /// Whether "Save Copies…" is there to be pressed.
    var canSave: Bool {
        guard batch.isActive, case .choosing = batch.snapshot.state, batch.snapshot.toWrite > 0 else { return false }
        return batch.snapshot.step == .permissions || !batch.snapshot.needsPermissions
    }

    private func save() {
        let shown = batch.snapshot
        guard canSave, choosing == nil, let first = shown.books.first(where: { shown.included.contains($0.id) })
        else { return }
        let folder = first.url.deletingLastPathComponent()
        choosing = Task { [weak self, choose] in
            let place = await choose(folder)
            guard let self else { return }
            choosing = nil
            // a window that was closed meanwhile has no batch any more: `write` does nothing then
            if let place {
                closeLists()
                batch.write(into: place)
            }
        }
    }

    /// What is worth saying aloud when it comes: the work ended, or there is no folder for the copies.
    enum Stage: Equatable {
        case none, chosen
        case noFolder(BatchFolderFailure)
        case finished
    }

    var stage: Stage {
        guard batch.isActive else { return .none }
        return switch batch.snapshot.state {
        case .listing, .examining, .writing: .none
        case .choosing: batch.snapshot.folderFailure.map(Stage.noFolder) ?? .chosen
        case .finished: .finished
        }
    }

    /// The words of the stage: the heading of its screen, or why there is no folder.
    var news: String? {
        guard stage != .none else { return nil }
        let screen = BatchPresenter(language: session.language).screen(batch.snapshot)
        if case .noFolder = stage { return screen.chrome?.notice }
        return switch screen.content {
        case .found(let found): found.title
        case .finished(let finished): finished.title
        case .examining, .writing, .permissions: nil
        }
    }

    /// The window is closed.
    func windowClosed() {
        choosing?.cancel()
        closeLists()
        batch.shutDown()
    }
}

extension BatchModel {
    /// The batch of the program.
    static func live(language: ReportLanguage) -> BatchModel {
        let folder = BatchFolder(language: language)
        return BatchModel(
            worker: BatchBookWorker(), look: { BatchIntake.look($0) },
            rules: Rules(
                questions: { BatchQuestions.questions($0, included: $1) },
                order: { BatchQuestions.order(for: $0, ticked: $1) },
                names: { books in await OffMain.run { folder.names(for: books) } ?? [:] }),
            folder: Folder(
                checkSpace: { (parent, bytes) async throws(BatchFolderFailure) in
                    let checked = await OffMain.run { () -> Result<Void, BatchFolderFailure> in
                        do throws(BatchFolderFailure) {
                            return .success(
                                try BatchFolder.checkSpace(in: parent, needed: bytes + Executor.spareBytes))
                        } catch { return .failure(error) }
                    }
                    try checked?.get()
                },
                create: { (parent) async throws(BatchFolderFailure) in
                    try await BatchFolder.create(in: parent, date: Date(), language: language)
                },
                removeIfEmpty: { folder in _ = await OffMain.run { BatchFolder.removeIfEmpty(folder) } }))
    }
}
