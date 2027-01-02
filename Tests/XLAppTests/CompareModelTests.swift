import Foundation
import Synchronization
import Testing
import XLCore
import XLReport

@testable import XLApp

// Design 10.1, section 8: the model of the comparison, with answers of its own instead of the core.

/// Answers for the core. Holds the work until it is told to go on or is cancelled.
final class CompareStandIn: Sendable {
    struct State {
        var answers: [Result<Compared, CompareFailure>] = []
        var calls: [(old: String, new: String, options: BookCompareOptions)] = []
        var isHeld = false
        var ended = 0
        var opened: [String] = []
        var closed: [String] = []
        var said: [String] = []
    }

    let state = Mutex(State())

    var engine: CompareEngine {
        CompareEngine { old, new, options, progress in
            self.state.withLock { $0.calls.append((old.name, new.name, options)) }
            progress(.readingNew, 0.5)
            while self.state.withLock({ $0.isHeld }), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1))
            }
            return self.state.withLock { state in
                state.ended += 1
                if Task.isCancelled { return .failure(.cancelled) }
                return state.answers.count > 1 ? state.answers.removeFirst() : state.answers[0]
            }
        }
    }

    init(_ answers: Result<Compared, CompareFailure>...) { state.withLock { $0.answers = answers } }

    var access: CompareModel.Access {
        { url in
            self.state.withLock { $0.opened.append(url.lastPathComponent) }
            return { self.state.withLock { $0.closed.append(url.lastPathComponent) } }
        }
    }

    func hold(_ isHeld: Bool) { state.withLock { $0.isHeld = isHeld } }

    /// `days`: when the files were changed, by the name; a name without one is a folder.
    @MainActor func model(
        days: [String: Int] = ["old.xlsx": 1, "new.xlsx": 2, "third.xlsx": 3], quitGuard: QuitGuard = QuitGuard(),
        language: ReportLanguage = .en
    ) -> CompareModel {
        CompareModel(
            engine: engine, language: language,
            look: { url in
                let day = days[url.lastPathComponent]
                return CompareFile.Facts(
                    isDirectory: day == nil, modified: day.map { Date(timeIntervalSince1970: Double($0) * 86_400) },
                    size: 1, mark: SourceMark(url))
            },
            access: access, quitGuard: quitGuard, refresh: .milliseconds(1),
            say: { words in self.state.withLock { $0.said.append(words) } })
    }
}

enum CompareSamples {
    static func file(_ name: String) -> URL { URL(filePath: "/nowhere/\(name)") }
    static let pair = [file("old.xlsx"), file("new.xlsx")]

    static func line(
        _ id: Int, _ group: CompareLine.Group, _ place: String, context: String? = nil, before: String? = nil,
        after: String? = nil
    ) -> CompareLine {
        CompareLine(
            id: id, group: group, tone: group == .recalculated ? .recalculated : .edited, place: place,
            context: context, what: "changed", before: before, after: after)
    }

    static let sections = [
        CompareSection(
            id: 1, title: "Estimate", summary: "3 changes", hasEdits: true,
            lines: [
                line(0, .cells, "B2", context: "Cable · Price", before: "120", after: "135"),
                line(1, .rows, "Row 4", after: "Lamp"),
                line(2, .recalculated, "C2", before: "240", after: "270"),
                line(3, .cells, "B9", before: "1"),
            ]),
        CompareSection(
            id: 2, title: "Stock", summary: "1 change", hasEdits: true, lines: [line(0, .cells, "A1", after: "cable")]),
        CompareSection(id: 3, title: "Notes", summary: "No changes", hasEdits: false, lines: []),
        CompareSection(
            id: 4, title: "Totals", summary: "No changes", hasEdits: false,
            lines: [line(0, .recalculated, "B1", before: "5", after: "6")]),
    ]

    static func compared(
        _ sections: [CompareSection] = sections, diff: BookDiff = BookDiff(sheets: []),
        cautions: [String] = [], blocker: ExecutionError? = nil, isSigned: Bool = false,
        write: @escaping @Sendable (URL, any ExecutionProgress) async -> Result<CompareSaved, ExecutionError> = {
            url, _ in .success(CompareSaved(url: url, markedCells: 3, sheetName: "Changes"))
        }
    ) -> Compared {
        Compared(
            diff: diff,
            words: CompareWords(
                title: "4 changes found", summary: "3 cells, 1 row", recalculated: "2 more were recalculated",
                cautions: cautions, sections: sections),
            blocker: blocker, isSigned: isSigned, report: { "the report" }, write: write)
    }

    /// Rows of "Estimate" went here and came there.
    static let torn: BookDiff = {
        var sheet = SheetDiff(kind: .matched, oldName: "Estimate", newName: "Estimate")
        sheet.counts.rows = ["added": 2, "removed": 2]
        sheet.rows = [
            LineDiff(
                kind: .removed, old: 7, new: nil,
                preview: [
                    PlacedCell(address: .init(row: 7, column: 1), cell: .init(value: .number(4_417))),
                    PlacedCell(address: .init(row: 7, column: 3), cell: .init(value: .text("Lamp\nLED"))),
                ])
        ]
        sheet.cells = [
            CellDiff(
                kind: .value, old: .init(row: 2, column: 2), new: .init(row: 2, column: 2), before: .empty,
                after: .empty, columnLabel: "Name")
        ]
        return BookDiff(sheets: [sheet], cautions: [.similarRows])
    }()
}

@MainActor extension CompareModel {
    /// With both places taken and the comparison done.
    func ready() async {
        start()
        put(CompareSamples.pair, into: nil)
        await looking?.value
        compare()
        await task?.value
    }

    var names: [String?] { [old.file?.name, new.file?.name] }
}

@MainActor @Suite struct CompareModelTests {
    // MARK: The two places

    @Test func theOlderOfTwoFilesIsBefore() async {
        let stand = CompareStandIn(.success(CompareSamples.compared()))
        let model = stand.model()
        model.start()
        #expect(model.need == .both && !model.canCompare)
        model.put(CompareSamples.pair.reversed(), into: .new)
        #expect(model.old == .waiting(name: "new.xlsx") && !model.canCompare)
        await model.looking?.value
        #expect(model.names == ["old.xlsx", "new.xlsx"] && model.canCompare && !model.looksSwapped)

        model.swap()
        #expect(model.names == ["new.xlsx", "old.xlsx"] && model.canCompare && model.looksSwapped)
        #expect(stand.state.withLock { $0.said }.last?.contains("new.xlsx") == true)
    }

    @Test(arguments: [(59.0, false), (60, true)]) func secondsDoNotSwapTheVersions(later: Double, swapped: Bool) async {
        let engine = CompareStandIn(.success(CompareSamples.compared())).engine
        let model = CompareModel(
            engine: engine, language: .en,
            look: { url in
                let time = url.lastPathComponent == "old.xlsx" ? later : 0
                return CompareFile.Facts(modified: Date(timeIntervalSince1970: time), size: 1, mark: SourceMark(url))
            },
            access: { _ in {} })
        model.start()
        model.put([CompareSamples.pair[0]], into: .old)
        await model.looking?.value
        model.put([CompareSamples.pair[1]], into: .new)
        await model.looking?.value
        #expect(model.canCompare && model.looksSwapped == swapped)
    }

    @Test func aFileGoesToTheFreePlaceOrWhereItIsDropped() async {
        let stand = CompareStandIn(.success(CompareSamples.compared()))
        let model = stand.model()
        model.put(CompareSamples.pair, into: nil)  // no comparison is open yet
        #expect(model.old.isEmpty)
        model.start()
        model.put([CompareSamples.file("new.xlsx")], into: nil)
        await model.looking?.value
        #expect(model.names == ["new.xlsx", nil] && model.need == .new)
        model.put([CompareSamples.file("old.xlsx")], into: nil)
        await model.looking?.value
        #expect(model.names == ["new.xlsx", "old.xlsx"])
        model.put([CompareSamples.file("third.xlsx")], into: nil)
        #expect(model.names == ["new.xlsx", "old.xlsx"] && model.notice == .bothTaken)
        model.put([CompareSamples.file("third.xlsx")], into: .old)
        await model.looking?.value
        #expect(model.names == ["third.xlsx", "old.xlsx"] && model.notice == nil)
        // the one that is replaced is let go
        #expect(stand.state.withLock { $0.closed } == ["new.xlsx"])
        model.another()
        #expect(model.old.isEmpty && model.new.isEmpty && model.isActive)
        #expect(stand.state.withLock { $0.closed.count == $0.opened.count })
    }

    @Test func whatIsNotAWorkbookLeavesThePlaceAsItWas() async {
        let model = CompareStandIn(.success(CompareSamples.compared())).model()
        model.start()
        model.put([CompareSamples.file("old.xlsx")], into: .old)
        await model.looking?.value
        model.put([CompareSamples.file("a folder")], into: .old)
        await model.looking?.value
        #expect(model.names == ["old.xlsx", nil] && model.notice == .folder)
        model.put([URL(string: "https://example.com/new.xlsx")].compactMap(\.self), into: .new)
        #expect(model.notice == .notAFile && model.new.isEmpty)
        model.put(CompareSamples.pair + [CompareSamples.file("third.xlsx")], into: nil)
        await model.looking?.value
        #expect(model.names == ["old.xlsx", "new.xlsx"] && model.notice == .firstTwo && model.canCompare)
    }

    @Test func aLaterFileWinsOverASlowOne() async {
        let gate = DispatchSemaphore(value: 0)
        let stand = CompareStandIn(.success(CompareSamples.compared()))
        let model = CompareModel(
            engine: stand.engine, language: .en,
            look: { url in
                if url.lastPathComponent == "slow.xlsx" { gate.wait() }
                return CompareFile.Facts(modified: nil, size: nil, mark: SourceMark(url))
            }, access: stand.access, quitGuard: QuitGuard(), say: { _ in })
        model.start()
        model.put([CompareSamples.file("slow.xlsx")], into: .old)
        model.put([CompareSamples.file("quick.xlsx")], into: .old)
        gate.signal()
        await model.looking?.value
        #expect(model.names == ["quick.xlsx", nil])
    }

    @Test func oneFileTwiceIsNotTwoVersions() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let book = try folder.copy("F-01/pos_xlsx_minimal.xlsx")
        let link = folder.url.appending(path: "another name.xlsx")
        try FileManager.default.linkItem(at: book, to: link)
        let stand = CompareStandIn(.success(CompareSamples.compared()))
        let model = CompareModel(
            engine: stand.engine, language: .en, access: stand.access, quitGuard: QuitGuard(), say: { _ in })
        model.start()
        for other in [book, link] {
            model.put([book], into: .old)
            model.put([other], into: .new)
            await model.looking?.value
            #expect(model.need == .anotherFile && !model.canCompare)
        }
        model.compare()
        #expect(model.phase == .choosing && stand.state.withLock { $0.calls.isEmpty })
    }

    // MARK: The comparison

    @Test func theFilesStayOnTheWayBack() async {
        let stand = CompareStandIn(.success(CompareSamples.compared()))
        let model = stand.model()
        model.start()
        model.put(CompareSamples.pair, into: nil)
        await model.looking?.value
        model.setComparesFormats(true)
        model.compare()
        await model.task?.value
        #expect(model.phase == .compared && model.hasChanges && model.canSave)
        #expect(stand.state.withLock { $0.calls.map(\.options.comparesFormats) } == [true])
        #expect(stand.state.withLock { $0.said } == ["4 changes found. 3 cells, 1 row"])

        model.put([CompareSamples.file("third.xlsx")], into: nil)
        #expect(model.notice == .otherBooks && model.phase == .compared)
        #expect(
            model.back() && model.phase == .choosing && model.names == ["old.xlsx", "new.xlsx"] && model.canCompare)
        #expect(!model.back())  // out of the comparison: the desk closes it
    }

    @Test func aRefusalStandsAtItsFile() async {
        let stand = CompareStandIn(.failure(.refused([.old: .xls])), .success(CompareSamples.compared()))
        let model = stand.model()
        await model.ready()
        #expect(model.phase == .choosing && model.refusals == [.old: .xls] && model.need == .replacement)
        #expect(stand.state.withLock { $0.said }.last?.contains("Before: This is the old .xls format") == true)
        model.swap()
        #expect(model.refusals == [.new: .xls] && !model.canCompare)
        model.put([CompareSamples.file("third.xlsx")], into: .new)
        await model.looking?.value
        #expect(model.refusals.isEmpty && model.canCompare)
        model.compare()
        await model.task?.value
        #expect(model.phase == .compared)
    }

    @Test func cancellingLeadsBackToTheTwoPlaces() async throws {
        let stand = CompareStandIn(.success(CompareSamples.compared()))
        let model = stand.model()
        model.start()
        model.put(CompareSamples.pair, into: nil)
        await model.looking?.value
        stand.hold(true)
        model.compare()
        #expect(
            try await until {
                if case .comparing(.readingNew, let fraction) = model.phase {
                    abs(fraction - 0.525) < 0.001
                } else {
                    false
                }
            })
        model.cancel()
        #expect(model.isCancelling)
        await model.task?.value
        #expect(model.phase == .choosing && !model.isCancelling && model.canCompare && model.result == nil)
    }

    @Test func aClosedWindowEndsTheWorkAndThenTheAccess() async throws {
        let stand = CompareStandIn(.success(CompareSamples.compared()))
        let model = stand.model()
        model.start()
        model.put(CompareSamples.pair, into: nil)
        await model.looking?.value
        stand.hold(true)
        model.compare()
        #expect(try await until { stand.state.withLock { $0.calls.count } == 1 })
        let task = model.task
        model.shutDown()
        #expect(!model.isActive && model.old.isEmpty && model.phase == .choosing)
        await task?.value
        #expect(stand.state.withLock { $0.ended } == 1 && model.result == nil)
        #expect(try await until { stand.state.withLock { $0.closed.count } == 2 })
        #expect(stand.state.withLock { $0.said.isEmpty })
    }

    // MARK: A key column

    @Test func theRowsAreMatchedByAColumn() async {
        let again = CompareSamples.compared(diff: CompareSamples.torn)
        let stand = CompareStandIn(.success(again))
        let model = stand.model()
        await model.ready()
        #expect(model.result?.asksForKey == true)
        #expect(
            model.result?.keySheets == [
                CompareKeySheet(
                    name: "Estimate",
                    columns: [
                        .init(id: 1, label: nil, sample: "4417"), .init(id: 2, label: "Name", sample: nil),
                        .init(id: 3, label: nil, sample: "Lamp LED"),
                    ])
            ])
        model.compareAgain(keys: [:])  // nothing new
        #expect(model.phase == .compared)
        stand.hold(true)
        model.compareAgain(keys: ["Estimate": 1])
        model.cancel()
        await model.task?.value
        #expect(model.phase == .compared && model.keyColumns.isEmpty)
        stand.hold(false)
        model.compareAgain(keys: ["Estimate": 1])
        await model.task?.value
        #expect(stand.state.withLock { $0.calls.last?.options.keyColumns } == ["Estimate": 1])
        #expect(model.keyColumns == ["Estimate": 1])
        // the columns of other workbooks are other columns
        #expect(model.back())
        model.put([CompareSamples.file("third.xlsx")], into: .old)
        #expect(model.keyColumns.isEmpty)
    }

    // MARK: The filter

    @Test func theFilterIsCountedAndTheLastOneWins() async {
        let model = CompareStandIn(.success(CompareSamples.compared())).model()
        await model.ready()
        model.fold(1, isOpen: false)
        model.setFilter(CompareFilter(search: "nowhere"))
        model.setFilter(CompareFilter(group: .cells, search: "CABLE "))
        #expect(model.isFiltering)
        await model.filtering?.value
        #expect(!model.isFiltering && model.folds.isEmpty)
        #expect(model.listing?.sections.map { $0.lines.map(\.place) } == [["B2"], ["A1"]])
        let before = model.listing
        model.setFilter(CompareFilter(group: .cells, search: "CABLE"))  // a space more or less is the same question
        #expect(model.listing == before && !model.isFiltering)
        model.setFilter(CompareFilter())
        #expect(model.listing == model.result?.listing)
    }

    // MARK: The workbook with marks

    private let target = CompareSamples.file("new (comparison).xlsx")

    @Test func theMarkedWorkbookIsSavedAndTheChangesAreStillThere() async {
        let model = CompareStandIn(.success(CompareSamples.compared())).model()
        await model.ready()
        model.write(to: target)
        #expect(model.isWriting && model.isWorking)
        model.put([CompareSamples.file("third.xlsx")], into: .old)
        #expect(model.notice == .waitForWrite)
        await model.task?.value
        #expect(model.phase == .saved(CompareSaved(url: target, markedCells: 3, sheetName: "Changes")))
        #expect(model.notice == nil && !model.canSave)
        #expect(model.back() && model.phase == .compared && model.canSave)
    }

    @Test func aFailureCanBeTriedAgain() async {
        let failing = CompareSamples.compared { _, _ in .failure(.targetExists) }
        let model = CompareStandIn(.success(failing)).model()
        await model.ready()
        model.write(to: target)
        await model.task?.value
        #expect(model.phase == .stopped(.targetExists) && model.canSave)
        #expect(model.back() && model.phase == .compared)
    }

    @Test func nothingIsWrittenWithoutAWay() async {
        let model = CompareStandIn(.success(CompareSamples.compared(blocker: .sourceNotWritable))).model()
        await model.ready()
        #expect(!model.canSave)
        model.write(to: target)
        #expect(model.phase == .compared)
    }

    /// The write cleans up after itself also when it is cancelled, and the end of the program waits for that.
    private func writing(_ quitGuard: QuitGuard) async throws -> (model: CompareModel, cleaned: Cleaned) {
        let cleaned = Cleaned()
        let slow = CompareSamples.compared { _, progress in
            progress.report(.writing, done: 1, total: 2)
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
            cleaned.value.withLock { $0 = true }
            return .failure(.cancelled)
        }
        let model = CompareStandIn(.success(slow)).model(quitGuard: quitGuard)
        await model.ready()
        model.write(to: target)
        #expect(try await until { model.phase == .writing(.writing, fraction: 0.4) })
        return (model, cleaned)
    }

    private final class Cleaned: Sendable { let value = Mutex(false) }

    @Test func quittingAsksAndWaits() async throws {
        let quitGuard = QuitGuard()
        let (model, cleaned) = try await writing(quitGuard)
        #expect(quitGuard.isWriting && quitGuard.mustWait && !quitGuard.isWritingBatch)
        #expect(await quitGuard.prepareToQuit { false } == false)
        #expect(model.isWriting && !model.isCancelling)
        #expect(await quitGuard.prepareToQuit { true })
        #expect(cleaned.value.withLock { $0 } && model.phase == .stopped(.cancelled) && !quitGuard.mustWait)
    }

    @Test func theWriteOfAClosedWindowIsWaitedForWithoutAQuestion() async throws {
        let quitGuard = QuitGuard()
        let (model, cleaned) = try await writing(quitGuard)
        model.shutDown()
        var asked = false
        let may = await quitGuard.prepareToQuit {
            asked = true
            return false
        }
        #expect(may && !asked && cleaned.value.withLock { $0 } && !quitGuard.mustWait)
        #expect(model.phase == .choosing && !model.isActive)
    }
}
