import AppKit
import SwiftUI
import Testing
import XLCore

@testable import XLApp
@testable import XLReport

@MainActor private final class NoPanel: SavePanel {
    func choose(_ request: SavePanelRequest) async -> URL? { nil }
    func refuse(title: String, message: String) async {}
}

/// Design 10.2, М-2 and Л-9: what of a window is work, and what is asked before a repaired copy is lost.
@MainActor @Suite(.serialized) struct WindowPlaceTests {
    @MainActor private final class Bench {
        let folder: Workfolder
        let session: AnalysisSession
        let batch = BatchBench(
            BatchBench.files("a", "b"), BatchStandIn(verdicts: ["a": .ready(BatchStandIn.plan(.names))]))
        let many: BatchDesk
        let compare: CompareDesk
        let simple = SimpleDesk(
            excel: ExcelOpener(application: { nil }, launch: { _, _ in nil }), threshold: .zero,
            flow: SimpleFlow(reading: .zero), reveal: { _ in })
        let book = BookWindow()
        private(set) var place: WindowPlace!
        var asked: [WindowPlace.Leaving] = []
        var answer = WindowPlace.Answer.stay
        /// Whether "Save…" was among the buttons, for each question.
        var offers: [Bool] = []

        init(repairs: Bool = false, look: (@Sendable (URL) -> AnalysisSession.FileFacts)? = nil) throws {
            let folder = try Workfolder()
            self.folder = folder
            let temporary = folder.url.appending(path: "corrected.xlsx")
            let stub = StubRepair(temporary: temporary, list: { _ in RepairSamples.one })
            session = AnalysisSession(
                service: RunnerService(), language: .en, access: { _ in {} },
                repair: { _, _, _ in repairs ? stub : nil },
                look: look ?? { AnalysisSession.FileFacts($0) })
            many = BatchDesk(session: session, batch: batch.model, choose: { _ in nil })
            compare = CompareDesk(
                session: session, batch: many,
                model: CompareModel(
                    engine: CompareStandIn(.success(CompareSamples.compared())).engine, language: .en,
                    quitGuard: QuitGuard(), say: { _ in }),
                panel: NoPanel(), choose: { _ in [] },
                excel: ExcelOpener(application: { nil }, launch: { _, _ in nil }), quitGuard: QuitGuard())
            place = WindowPlace(session: session, many: many, compare: compare, simple: simple, book: book) {
                [weak self] leaving, _, canSave in
                self?.asked.append(leaving)
                self?.offers.append(canSave)
                return self?.answer ?? .stay
            }
        }

        func open(_ fixture: String) async throws {
            place.open([try folder.copy(fixture)], through: nil)
            await session.task?.value
            await session.optimization?.settle()
            simple.refresh(model: session.optimization, mode: .simple, sourceSize: session.result?.file.size)
        }

        func repaired() async throws {
            try await open("A-09/pos_anchor_empty.xlsx")
            await session.repair?.task?.value
            session.repair?.perform(.accept(.record, true))
            session.repair?.repair()
            await session.repair?.task?.value
            await session.optimization?.settle()
        }

        /// Answers the panel that "Save…" opens.
        func panel(_ target: URL?) async throws {
            let model = try #require(session.optimization)
            try #require(
                try await until {
                    if case .choosingTarget = model.phase { true } else { false }
                })
            if let target { model.save(to: target) } else { model.backToPlan() }
        }
    }

    // MARK: Work

    @Test func aWorkbookIsWorkOnceItIsTouched() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        #expect(bench.place.load == .empty)
        try await bench.open("NAME-001/pos_binary_known.xlsx")
        #expect(bench.place.load == .untouched && bench.place.takesMore)
        let model = try #require(bench.session.optimization)
        let id = try #require(model.proposal?.opportunities.first { model.isSelectable($0.id) }?.id)
        model.select([id], !model.selection.contains(id))
        #expect(bench.place.load == .work && !bench.place.takesMore)
        model.select([id], !model.selection.contains(id))
        #expect(bench.place.load == .untouched, "as it was offered: nothing is lost")
        bench.session.close()
        #expect(bench.place.load == .empty)
    }

    @Test func theQuestionsOnTheScreenAreWork() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        try await bench.open("NAME-001/pos_binary_known.xlsx")
        try #require(bench.simple.plan(for: bench.session.optimization)?.needsPermissions == true)
        bench.simple.perform(.next, session: bench.session)
        #expect(bench.simple.step(of: bench.session.optimization) == .permissions && bench.place.load == .work)
    }

    /// The disk is slow: the window is not empty for the next file, and the first one is not lost.
    @Test func aFileOnItsWayIsInTheWindow() async throws {
        let gate = DispatchSemaphore(value: 0)
        let bench = try Bench(look: {
            gate.wait()
            return AnalysisSession.FileFacts($0)
        })
        defer { bench.folder.remove() }
        let file = try bench.folder.copy("PKG-003/pos_calcchain.xlsx")
        bench.place.open([file], through: nil)
        #expect(bench.place.load == .untouched)
        bench.session.close()
        #expect(bench.place.load == .empty)
        gate.signal()
        await bench.session.task?.value
        #expect(bench.place.load == .empty)
    }

    @Test func aBatchIsWorkAndTakesMoreUntilItIsTouched() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        let files = ["a", "b"].map { URL(filePath: "/books/\($0)") }
        bench.place.open(files, through: nil)
        #expect(bench.place.load == .work && bench.place.takesMore)
        await bench.batch.model.task?.value
        #expect(bench.place.load == .work && bench.place.takesMore)
        let first = try #require(bench.batch.id("a"))
        bench.many.perform(.includeBook(first, false))
        #expect(!bench.place.takesMore)
        bench.many.perform(.includeBook(first, true))
        #expect(bench.place.takesMore)
        bench.many.perform(.next)
        bench.many.perform(.tick(.names, true))
        #expect(!bench.place.takesMore)
    }

    @Test func aComparisonIsWorkFromTheFirstFileOn() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        bench.place.openComparison()
        #expect(bench.compare.model.isActive && bench.place.load == .untouched)
        bench.place.take([try bench.folder.copy("PKG-003/pos_calcchain.xlsx")])
        #expect(bench.place.load == .work && !bench.place.takesMore)
        bench.place.refuse([URL(filePath: "/a.xlsx"), URL(filePath: "/b.xlsx")])
        #expect(bench.compare.model.notice == .fileWaits("a.xlsx, b.xlsx"))
        // and one that nobody has begun gives way
        let other = try Bench()
        defer { other.folder.remove() }
        other.place.openComparison()
        try await other.open("PKG-003/pos_calcchain.xlsx")
        #expect(!other.compare.model.isActive && other.session.result != nil)
    }

    /// The whole way: ticks in one window, a file from Finder, and the ticks are still there.
    @Test func aFileFromFinderLeavesTheTicks() async throws {
        let (busy, free) = (try Bench(), try Bench())
        defer {
            busy.folder.remove()
            free.folder.remove()
        }
        try await busy.open("NAME-001/pos_binary_known.xlsx")
        let model = try #require(busy.session.optimization)
        let id = try #require(model.proposal?.opportunities.first { model.isSelectable($0.id) }?.id)
        model.select([id], !model.selection.contains(id))
        let (before, file) = (model.selection, try free.folder.copy("PKG-003/pos_calcchain.xlsx"))
        let together = OpenedTogether(patience: .seconds(3600))
        together.register(free.place)
        together.register(busy.place)
        together.open(file, at: busy.place)
        await free.session.task?.value
        #expect(busy.session.optimization === model && model.selection == before)
        #expect(free.session.given == file && free.place.shows(file))
    }

    @Test func aRefusalIsSaidOverTheWorkAndGoesWithTheNextFile() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        try await bench.open("PKG-003/pos_calcchain.xlsx")
        bench.place.refuse([URL(filePath: "/a.xlsx"), URL(filePath: "/b.xlsx")])
        #expect(bench.session.refused == .fileWaits(["a.xlsx", "b.xlsx"]) && bench.session.result != nil)
        for language in ReportLanguage.allCases {
            let words = IntakeText(localizer: Localizer(language: language)).notice(.fileWaits(["a.xlsx", "b.xlsx"]))
            #expect(words.contains("a.xlsx") && words.contains("b.xlsx") && !words.contains("ui."))
        }
        bench.place.forgetRefusal()
        #expect(bench.session.refused == nil)
    }

    // MARK: The repaired copy

    @Test func aRepairThatIsNotSavedIsAskedAbout() async throws {
        let bench = try Bench(repairs: true)
        defer { bench.folder.remove() }
        #expect(!bench.place.asksToClose)
        try await bench.repaired()
        #expect(bench.session.hasUnsavedRepair && bench.place.load == .work && bench.place.asksToClose)

        // "Open…" and a drop: the workbook stays until the answer is yes
        let other = try bench.folder.copy("PKG-003/pos_calcchain.xlsx")
        let repair = bench.session.repair
        bench.place.take([other])
        await bench.place.question?.value
        bench.place.openComparison()
        await bench.place.question?.value
        #expect(bench.asked == [.another, .another] && bench.session.repair === repair)
        #expect(!bench.compare.model.isActive)
        #expect(await bench.place.mayQuit() == false)
        #expect(await bench.place.mayClose() == false)
        #expect(bench.asked.suffix(2) == [.quit, .close] && bench.session.repair === repair)

        bench.answer = .leave
        bench.place.take([other])
        await bench.place.question?.value
        await bench.session.task?.value
        #expect(bench.session.given == other && !bench.session.hasUnsavedRepair)
        let count = bench.asked.count
        #expect(await bench.place.mayQuit())
        #expect(await bench.place.mayClose())
        #expect(bench.asked.count == count)
    }

    // MARK: "Save…" of the question

    @Test func savingFromTheQuestionGoesOnWithWhatWasBegun() async throws {
        let bench = try Bench(repairs: true)
        defer { bench.folder.remove() }
        try await bench.repaired()
        bench.answer = .save

        // the panel is cancelled: everything stays
        async let cancelled = bench.place.mayClose()
        try await bench.panel(nil)
        #expect(await cancelled == false)
        #expect(bench.session.hasUnsavedRepair && bench.offers == [true])

        // the write fails: the window stays and says why; from there the copy may be saved elsewhere
        async let failed = bench.place.mayClose()
        try await bench.panel(bench.folder.url.appending(path: "copy.txt"))
        #expect(await failed == false)
        guard case .failed(.targetExtension) = bench.session.optimization?.phase else {
            Issue.record("no error")
            return
        }

        let (copy, other) = (
            bench.folder.url.appending(path: "copy.xlsx"), try bench.folder.copy("PKG-003/pos_calcchain.xlsx")
        )
        bench.place.take([other])
        try await bench.panel(copy)
        await bench.place.question?.value
        await bench.session.task?.value
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(bench.session.given == other && bench.offers == [true, true, true])
    }

    /// The system shows no panel while it waits for the answer: the program stays.
    @Test func savingBeforeTheQuitKeepsTheProgram() async throws {
        let bench = try Bench(repairs: true)
        defer { bench.folder.remove() }
        try await bench.repaired()
        bench.answer = .save
        #expect(await bench.place.mayQuit() == false)
        let copy = bench.folder.url.appending(path: "copy.xlsx")
        try await bench.panel(copy)
        await bench.place.saving?.value
        #expect(FileManager.default.fileExists(atPath: copy.path) && !bench.session.hasUnsavedRepair)
        #expect(await bench.place.mayQuit())
        #expect(bench.asked == [.quit])
    }

    /// Back at the checkboxes: with the same answers the file is ready, with others it is not what is on the screen.
    @Test func theCopyIsSavedFromTheCheckboxesToo() async throws {
        let bench = try Bench(repairs: true)
        defer { bench.folder.remove() }
        try await bench.repaired()
        bench.session.repair?.back()
        bench.session.repair?.perform(.accept(.record, false))
        #expect(await bench.place.mayClose() == false)
        bench.session.repair?.perform(.accept(.record, true))
        bench.answer = .save
        async let saved = bench.place.mayClose()
        try await until { bench.session.optimization?.repaired != nil }
        try await bench.panel(bench.folder.url.appending(path: "copy.xlsx"))
        #expect(await saved)
        #expect(bench.offers == [false, true])
    }

    /// "Another Workbook" with a ready copy asks about the copy, not about the ticks it was made with.
    @Test func anotherWorkbookAsksAboutTheCopy() async throws {
        let bench = try Bench(repairs: true)
        defer { bench.folder.remove() }
        bench.simple.askToLeave = { [weak place = bench.place] in place?.leave($0) }
        try await bench.repaired()
        bench.simple.perform(.anotherBook, session: bench.session)
        await bench.place.question?.value
        #expect(bench.asked == [.another] && !bench.session.isEmpty && !bench.simple.asksToLeave(bench.session))
        bench.answer = .leave
        bench.simple.perform(.anotherBook, session: bench.session)
        await bench.place.question?.value
        #expect(bench.session.isEmpty)
    }

    @Test func aSavedCopyAsksNothing() async throws {
        let bench = try Bench(repairs: true)
        defer { bench.folder.remove() }
        try await bench.repaired()
        bench.session.repair?.releaseFile()  // what the model does after the write
        #expect(!bench.place.asksToClose && bench.place.load == .work, "the result is still work")
        #expect(await bench.place.mayQuit())
        #expect(bench.asked.isEmpty)
    }

    /// An ordinary copy that is not saved is no reason to ask.
    @Test func anOrdinaryWorkbookAsksNothing() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        try await bench.open("PKG-003/pos_calcchain.xlsx")
        #expect(!bench.place.asksToClose)
    }

    /// "No" about the repaired copy comes before a write is cancelled for the same quit.
    @Test func theQuestionComesBeforeTheWritesAreStopped() async {
        var wasAsked = false
        let may = await QuitGuard().prepareToQuit(
            unsaved: { false },
            ask: {
                wasAsked = true
                return true
            })
        #expect(!may && !wasAsked)
    }

    @Test(arguments: ReportLanguage.allCases)
    func theQuestionsHaveWords(language: ReportLanguage) {
        let localizer = Localizer(language: language)
        var titles: Set<String> = []
        for leaving in [WindowPlace.Leaving.close, .quit, .another] {
            let words = WindowPlace.words(leaving, fileName: "Book.xlsx", localizer: localizer)
            #expect(words.message.contains("Book.xlsx") && words.stay != words.leave)
            #expect(![words.title, words.message, words.save, words.stay, words.leave].contains { $0.contains("ui.") })
            titles.insert(words.title)
        }
        #expect(titles.count == 3)
        if language == .ru { #expect(titles.contains("Исправленная копия не сохранена. Закрыть?")) }
    }
}

/// The delegate that SwiftUI has at the window goes on as before; only the question comes first.
@MainActor @Suite struct WindowCloseQuestionTests {
    private final class Delegate: NSObject, NSWindowDelegate {
        var resized = 0
        var closed = 0
        func windowDidResize(_ notification: Notification) { resized += 1 }
        func windowWillClose(_ notification: Notification) { closed += 1 }
        func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? { nil }
    }

    private func window() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test func theWindowStaysUntilTheAnswer() async throws {
        let (mine, own) = (window(), Delegate())
        mine.delegate = own
        let book = BookWindow(mine)
        var (asks, answer, asked, ended) = (true, false, 0, 0)
        book.onClose = { ended += 1 }
        book.asksToClose = { asks }
        book.mayClose = {
            asked += 1
            return answer
        }
        mine.performClose(nil)
        #expect(try await until { asked == 1 })
        #expect(ended == 0 && own.closed == 0)
        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: mine)
        #expect(own.resized == 1, "the rest goes on to the delegate of the window")

        answer = true
        #expect(mine.delegate?.windowShouldClose?(mine) == false)
        #expect(try await until { ended == 1 })
        #expect(own.closed == 1 && asked == 2)
        asks = false
        #expect(mine.delegate?.windowShouldClose?(mine) == true && asked == 2)
    }

    /// SwiftUI sets its delegate after the views are in the window.
    @Test func aDelegateThatComesLaterIsKept() {
        let (mine, own) = (window(), Delegate())
        do {
            let book = BookWindow(mine)
            mine.delegate = own
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: mine)
            #expect(mine.delegate !== own && mine.delegate?.responds(to: #selector(Delegate.windowDidResize)) == true)
            withExtendedLifetime(book) {}
        }
        #expect(mine.delegate === own, "and is put back in the end")
    }
}

@MainActor @Suite struct RecentBooksTests {
    @Test func theListOfTheSystemIsShown() {
        var books = [URL(filePath: "/a/Plan.xlsx")]
        let recent = RecentBooks(list: { books }, add: { books.insert($0, at: 0) }, empty: { books = [] })
        #expect(recent.books.isEmpty)
        recent.refresh()
        #expect(recent.books.count == 1)
        recent.note(URL(filePath: "/b/Plan.xlsx"))
        recent.note(URL(filePath: "/b/Sales.xlsx"))
        #expect(RecentBooks.titles(recent.books) == ["Sales.xlsx", "Plan.xlsx – b", "Plan.xlsx – a"])
        recent.clear()
        #expect(recent.books.isEmpty && books.isEmpty)
    }

    /// Only a workbook that was read gets there.
    @Test func whatIsNoted() async throws {
        let session = AnalysisSession(service: RunnerService(), language: .en, access: { _ in {} })
        var noted: [URL] = []
        session.onOpened = { noted.append($0) }
        let good = AnalysisFixtures.url("PKG-003/pos_calcchain.xlsx")
        for file in [AnalysisFixtures.url("F-01/neg_csv_as_xlsx.xlsx"), good] {
            session.open([file])
            await session.task?.value
        }
        #expect(noted == [good])
    }
}
