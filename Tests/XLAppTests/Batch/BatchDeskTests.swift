import AppKit
import Foundation
import SwiftUI
import Testing
import XLCore

@testable import XLApp

// The whole batch of the program but for the panel: the real rules, worker and folder, from the drop to the copies.

@MainActor @Suite(.serialized) struct BatchDeskTests {
    private func desk(
        _ session: AnalysisSession, into place: URL?, revealed: @escaping @MainActor (URL) -> Void = { _ in }
    ) -> BatchDesk {
        BatchDesk(session: session, batch: .live(language: .en), choose: { _ in place }, reveal: revealed)
    }

    private func books(_ folder: Workfolder) throws -> [URL] {
        try ["PKG-003/pos_calcchain.xlsx", "NAME-001/pos_binary_known.xlsx", "STYLE-003/pos_basic.xlsx"].map(
            folder.copy)
    }

    @Test func aFolderBecomesCopiesInANewFolder() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let given = try books(folder)
        let before = try given.map { try Data(contentsOf: $0) }
        let session = AnalysisSession(language: .en)
        var revealed: [URL] = []
        let desk = desk(session, into: folder.url) { revealed.append($0) }

        desk.open([folder.url])
        await session.task?.value  // the session asks the disk what it is
        await desk.batch.task?.value
        #expect(desk.batch.isActive && desk.stage == .chosen && desk.news != nil)
        if case .empty = session.state {} else { Issue.record("the window has two owners") }
        #expect(desk.batch.snapshot.books.count == given.count)

        if desk.batch.snapshot.needsPermissions {
            #expect(!desk.canSave)
            desk.perform(.next)
            for question in desk.batch.snapshot.questions { desk.perform(.tick(question.kind, true)) }
        }
        #expect(desk.canSave)
        let expected = desk.batch.snapshot.toWrite
        desk.perform(.save)
        await desk.choosing?.value
        await desk.batch.task?.value

        guard case .finished(let result) = desk.batch.snapshot.state else {
            Issue.record("not finished")
            return
        }
        let copies = result.entries.compactMap { if case .written(let copy) = $0.outcome { copy.url } else { nil } }
        #expect(result.entries.count >= expected && !copies.isEmpty && result.originalsVerified)
        #expect(result.folder.deletingLastPathComponent().path == folder.url.path)
        let there = try FileManager.default.contentsOfDirectory(atPath: result.folder.path)
        #expect(Set(there) == Set(copies.map(\.lastPathComponent)))
        #expect(there.allSatisfy { $0.hasSuffix(" (optimized).xlsx") })
        #expect(try given.map { try Data(contentsOf: $0) } == before)
        desk.perform(.showInFinder)
        #expect(revealed == copies.first.map { [$0] })
        desk.perform(.anotherBooks)
        #expect(!desk.batch.isActive && desk.stage == .none)
    }

    // MARK: The names of a question (Н-3)

    /// At the step "Permissions" with two workbooks with names, and the lists the questions offer, by the workbook.
    private func asked(
        _ folder: Workfolder
    ) async throws -> (desk: BatchDesk, rows: [(list: SimpleNamesList, book: BatchBook)]) {
        let given = try ["NAME-001/pos_groups_left_holds.xlsx", "NAME-001/pos_groups_all.xlsx"].map(folder.copy)
        let desk = desk(AnalysisSession(language: .en), into: folder.url)
        desk.open(given)
        await desk.batch.task?.value
        desk.perform(.next)
        let shown = desk.batch.snapshot
        guard case .permissions(let screen) = BatchPresenter(language: .ru).screen(shown).content else {
            throw CancellationError()
        }
        let rows = screen.questions.flatMap(\.books).compactMap { row in
            row.names.flatMap { list in shown.books.first { $0.id == row.id }.map { (list: list, book: $0) } }
        }
        try #require(Set(rows.map(\.book.id)).count == 2)
        return (desk, rows)
    }

    /// The same names with the same words as in the list of the workbook opened alone.
    @Test func aWorkbookShowsTheNamesOfItsQuestion() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let (desk, rows) = try await asked(folder)
        for (list, book) in rows {
            let model = try #require(await desk.names(list, of: book.id))
            let (_, found) = await openedSession(book.url)
            let alone = try #require(found)
            await alone.settle()
            let whole = try #require(await alone.namesList())
            let part = whole.part(names: list.names, links: list.links)
            #expect(model.rows == part.rows && !model.rows.isEmpty)
            #expect(model.nameCount == list.names.count && model.linkCount == list.links.count)
            for id in model.rows {
                model.need(id, language: .ru)
                part.need(id, language: .ru)
            }
            await model.loadTask?.value
            await part.loadTask?.value
            #expect(model.loaded == part.loaded && model.loaded.count == min(model.rows.count, NamesListModel.page))
            model.close()
            part.close()
        }
    }

    @Test func aListOfNamesIsNotKept() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let (desk, rows) = try await asked(folder)
        weak var gone: NamesListModel?
        do {
            let model = await desk.names(rows[0].list, of: rows[0].book.id)
            gone = model
            #expect(gone != nil)
        }
        #expect(gone == nil)
    }

    @Test func aListOfNamesEndsWithTheWindow() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let (desk, rows) = try await asked(folder)
        let open = try #require(await desk.names(rows[0].list, of: rows[0].book.id))
        let late = Task { await desk.names(rows[0].list, of: rows[0].book.id) }
        await Task.yield()
        desk.windowClosed()
        #expect(open.isClosed)
        #expect(await late.value == nil)
        #expect(await desk.names(rows[0].list, of: rows[0].book.id) == nil)
    }

    @Test func aChangedWorkbookHasNoListOfNames() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let (desk, rows) = try await asked(folder)
        let other = try Data(contentsOf: AnalysisFixtures.url("STYLE-003/pos_basic.xlsx"))
        try other.write(to: rows[0].book.url)
        #expect(await desk.names(rows[0].list, of: rows[0].book.id) == nil)
    }

    /// Inside the list of the workbooks: made when it is opened, and its rows are read.
    @Test func theOpenListOfNamesIsDrawn() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let (desk, rows) = try await asked(folder)
        var opened: [NamesListModel] = []
        let view = BatchRootView(
            snapshot: desk.batch.snapshot, language: .ru,
            readNames: { list, id in
                let model = await desk.names(list, of: id)
                if let model { opened.append(model) }
                return model
            }, perform: { _ in }
        )
        .environment(\.opensSimpleDisclosures, true)
        .background(Color(.windowBackgroundColor))
        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: 0, width: 760, height: 1_800), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        for _ in 1...3_000 where opened.count < rows.count || opened.contains(where: \.loaded.isEmpty) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(opened.count == rows.count && opened.allSatisfy { !$0.loaded.isEmpty && !$0.isClosed })
        if let content = window.contentView { _ = try png(of: content, "batch-names-open") }
        window.contentView = nil
    }

    @Test func severalFilesAreABatchAndOneIsNot() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let given = try books(folder)
        let session = AnalysisSession(language: .en)
        let desk = desk(session, into: nil)
        desk.open(given)
        await desk.batch.task?.value
        #expect(desk.batch.isActive && session.openedFirstOf == nil)

        desk.open([given[0]])
        await session.task?.value
        #expect(!desk.batch.isActive)
        if case .report = session.state {} else { Issue.record("one workbook goes the way of one") }

        // and a batch over the report of one
        desk.open(given)
        await desk.batch.task?.value
        #expect(desk.batch.isActive && session.optimization == nil)
    }

    /// Review 1.4, В-1: the disk answers about one file when the copies are being written already.
    @Test func aLateFileDoesNotEndTheWrite() async throws {
        let gate = DispatchSemaphore(value: 0)
        let stand = BatchStandIn()
        let bench = BatchBench(BatchBench.files("a", "b", "c"), stand)
        let session = AnalysisSession(
            service: RunnerService(analyzers: []), language: .en, access: { _ in {} },
            look: { url in
                gate.wait()
                return AnalysisSession.FileFacts(isDirectory: false, size: 1, mark: SourceMark(url))
            })
        let desk = BatchDesk(session: session, batch: bench.model, choose: { _ in BatchBench.parent })
        await bench.analyze()
        desk.open([URL(filePath: "/slow/one.xlsx")])
        stand.hold("a", "b")
        desk.perform(.save)
        await desk.choosing?.value
        #expect(try await until { stand.inWork.count == 2 })
        gate.signal()
        await session.task?.value
        #expect(bench.model.isWriting && bench.snapshot.fileCameWhileWriting)
        stand.release("a", "b")
        await bench.model.task?.value
        #expect(bench.result?.entries.allSatisfy(\.outcome.isWritten) == true)
        if case .empty = session.state {} else { Issue.record("the file took the window") }
    }

    @Test func theFilesOpenedFromFinderComeTogether() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let given = try books(folder)
        let session = AnalysisSession(language: .en)
        let desk = desk(session, into: nil)
        let together = OpenedTogether()
        together.openRest(given)  // no window got the first of them
        together.open(given[0], at: desk)
        together.openRest(Array(given.dropFirst()))
        await session.task?.value
        await desk.batch.task?.value
        #expect(desk.batch.snapshot.books.count == given.count && desk.stage == .chosen)
        if case .empty = session.state {} else { Issue.record("the first one took the window") }

        together.openRest([given[1]])  // no first, nothing to add to
        #expect(desk.batch.snapshot.books.count == given.count)
    }

    /// Design 10.2, М-1: the files with the mark of a download come as a portion of their own.
    @Test func twoPortionsFromFinderAreOneBatch() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let given = try books(folder)
        let session = AnalysisSession(language: .en)
        let desk = desk(session, into: nil)
        let together = OpenedTogether(patience: .seconds(3600))
        together.open(given[0], at: desk)
        await session.task?.value
        #expect(session.optimization != nil)  // open already, as one workbook
        together.open(given[1], at: desk)
        together.openRest([given[2]])
        await desk.batch.task?.value
        #expect(desk.batch.snapshot.books.count == given.count && desk.stage == .chosen)
        #expect(session.optimization == nil)
        #expect(desk.scope(of: given[1]) == given[1])

        desk.open([folder.url])
        await session.task?.value
        await desk.batch.task?.value
        let book = try #require(desk.batch.snapshot.books.first)
        #expect(desk.scope(of: book.url) == folder.url && desk.scope(of: URL(filePath: "/else.xlsx")) == nil)
    }

    @Test func thePanelIsCancelledAndTheChoiceStays() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let desk = desk(AnalysisSession(language: .en), into: nil)
        desk.open(try books(folder))
        await desk.batch.task?.value
        if desk.batch.snapshot.needsPermissions { desk.perform(.next) }
        #expect(try await until { !desk.batch.snapshot.isMeasuring })
        let before = desk.batch.snapshot
        desk.perform(.save)
        await desk.choosing?.value
        #expect(desk.batch.snapshot == before && desk.canSave)
    }

    @Test func theWindowIsClosed() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let session = AnalysisSession(language: .en)
        let desk = desk(session, into: folder.url)
        desk.open(try books(folder))
        desk.windowClosed()
        await desk.batch.task?.value
        #expect(!desk.batch.isActive && !desk.canSave)
        desk.perform(.save)
        #expect(desk.choosing == nil)
    }
}
