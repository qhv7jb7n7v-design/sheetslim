import Foundation
import Testing
import XLCore
import XLReport

@testable import XLApp

/// Н-11: what differs in two long texts is bold, the rest of both is as it was.
@Suite struct CompareMarkedTests {
    @MainActor @Test func theMiddleIsBold() throws {
        let long = String(repeating: "B2*", count: 20)
        let (before, after) = (long + "G2", long + "G2+1")
        let found = try #require(CompareDifference(before, after))
        func bold(_ text: AttributedString) -> [String] {
            text.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
                .map { String(text[$0.range].characters) }
        }
        let (old, new) = (
            CompareLineView.marked(before, found.before), CompareLineView.marked(after, found.after)
        )
        #expect(bold(old).isEmpty && bold(new) == ["+1"])
        #expect(String(old.characters) == before && String(new.characters) == after)
        #expect(bold(CompareLineView.marked(after, nil)).isEmpty)
    }
}

@Suite struct CompareListingTests {
    private func listing(
        _ filter: CompareFilter = CompareFilter(), _ sections: [CompareSection] = CompareSamples.sections
    )
        -> CompareListing
    { CompareListing(sections, filter: filter) }

    @Test func whatWasOnlyCalculatedAgainIsNoEdit() {
        let all = listing()
        #expect(all.sections.map(\.title) == ["Estimate", "Stock"])
        #expect(all.sections[0].lines.map(\.place) == ["B2", "Row 4", "B9"])
        #expect(all.recalculated.map(\.title) == ["Estimate", "Totals"] && all.recalculatedCount == 2)
        #expect(all.groups.map(\.group) == [.cells, .rows] && all.groups.map(\.count) == [3, 1])
    }

    @Test func theRowsFollowTheFolds() {
        let all = listing()
        #expect(
            all.rows(folds: [:], opensRecalculated: false) == [
                .section(0), .line(0, 0), .line(0, 1), .line(0, 2), .section(1), .line(1, 0), .recalculated,
            ])
        #expect(
            all.rows(folds: [1: false, 2: false], opensRecalculated: true) == [
                .section(0), .section(1), .recalculated, .recalculatedNote, .recalculatedSheet(0),
                .recalculatedLine(0, 0), .recalculatedSheet(1), .recalculatedLine(1, 0),
            ])
    }

    @Test func aSearchLooksAtEveryWordAndAtTheSheet() {
        #expect(listing(CompareFilter(search: "cable")).sections.map { $0.lines.count } == [1, 1])
        #expect(listing(CompareFilter(search: "135")).sections.map(\.title) == ["Estimate"])
        #expect(listing(CompareFilter(search: "stock")).sections.map { $0.lines.count } == [1])
        #expect(listing(CompareFilter(group: .rows)).sections.map { $0.lines.map(\.place) } == [["Row 4"]])
        let none = listing(CompareFilter(group: .formats))
        #expect(none.sections.isEmpty && none.recalculated.isEmpty)
        #expect(none.groups.count == 2, "the numbers of the kinds do not depend on the filter")
    }

    /// A line about several cells is found by any of them.
    @Test func aSearchFindsACellOfMany() {
        var sheet = SheetDiff(kind: .matched, oldName: "S", newName: "S")
        sheet.cells = (2...60).map { row in
            let place = CompareAddress(row: row, column: 1)
            return CellDiff(
                kind: .formula, old: place, new: place, before: CompareCell(value: .number(1), formula: "B\(row)"),
                after: CompareCell(value: .number(Double(row * 1_001)), formula: "B\(row)+1"), rowLabel: "Cable \(row)x"
            )
        }
        sheet.counts.cells[CellDiff.Kind.formula.rawValue] = 59
        let sections = CompareWords.make(BookDiff(sheets: [sheet]), language: .en).sections
        #expect(sections[0].lines.map(\.place) == ["A2:A60"])
        for words in ["A37", "a2:a60", "cable 37x", "37,037", "B37+1"] {
            let found = listing(CompareFilter(search: words), sections).sections
            #expect(found.map(\.lines.count) == [1], "\(words)")
            #expect(found.map(\.found) == [words == "a2:a60" ? 59 : 1], "\(words)")
        }
        #expect(listing(CompareFilter(search: "A61"), sections).sections.isEmpty)
        // the filter counts changes, as the title does
        #expect(listing(CompareFilter(), sections).groups.map(\.count) == [59])
    }

    @Test func aLongListOpensOnlyItsBeginning() {
        var sections = (1...4).map { number in
            CompareSection(
                id: number, title: "Sheet \(number)", summary: "", hasEdits: true,
                lines: (0..<150).map { CompareSamples.line($0, .cells, "A\($0)") })
        }
        sections[1].missing.edits = 3
        let all = listing(CompareFilter(), sections)
        #expect(all.sections.map(\.startsOpen) == [true, false, false, false])
        #expect(all.rows(folds: [:], opensRecalculated: false).count == 154)
        #expect(all.rows(folds: [1: false, 2: true], opensRecalculated: false).count == 155)
    }

    /// Each part of the page tells what it leaves out itself.
    @Test func whatIsLeftOutIsToldWhereItBelongs() {
        var sections = CompareSamples.sections
        sections[0].missing = .init()
        sections[0].missing.edits = 2
        sections[0].missing.recalculated = 338
        let all = listing(CompareFilter(), sections)
        #expect(all.sections[0].missing == 2 && all.recalculated[0].missing == 338)
        let rows = all.rows(folds: [:], opensRecalculated: true)
        #expect(rows.contains(.cut(0)) && rows.contains(.recalculatedCut(0)))
        #expect(ComparePresenter(language: .ru).cut(recalculated: 338).contains("338 пересчитанных"))
        #expect(listing(CompareFilter(group: .cells), sections).sections[0].missing == 0)
    }

    @Test func tensOfThousandsOfLinesAreCountedAndLaidOutInTime() {
        let sections = (1...5).map { number in
            CompareSection(
                id: number, title: "Sheet \(number)", summary: "", hasEdits: true,
                lines: (0..<20_000).map {
                    CompareSamples.line(
                        $0, .cells, "B\($0)", context: "Cable \($0) · Price", before: "1", after: "\($0)")
                })
        }
        let found = listing(CompareFilter(search: "cable 19999"), sections)
        #expect(found.sections.map { $0.lines.count } == [1, 1, 1, 1, 1])
        let open = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, true) })
        let rows = listing(CompareFilter(), sections).rows(folds: open, opensRecalculated: false)
        #expect(rows.count == 100_005 && Set(rows).count == rows.count)
    }
}

@MainActor @Suite struct ComparePresenterTests {
    private let words = ComparePresenter(language: .en, timeZone: .gmt)

    @Test func aPlaceTellsTheFilesApart() {
        let url = URL(filePath: "/Work/2026/Budget.xlsx")
        let file = CompareFile(
            url: url,
            facts: CompareFile.Facts(
                modified: Date(timeIntervalSince1970: 1_797_084_300), size: 1, mark: SourceMark(url)),
            hold: nil)
        let slot = words.slot(.old, .file(file), .xlsb)
        #expect(slot.name == "Budget.xlsx" && slot.details.count == 2 && slot.details[1] == "Folder “2026”")
        #expect(slot.details[0].contains("2026") && slot.details[0].hasPrefix("Changed on "))
        #expect(slot.refusal?.contains(".xlsb") == true)
        #expect(slot.spoken.hasPrefix("Before, the old version. Budget.xlsx. Changed on"))
        let empty = ComparePresenter(language: .ru).slot(.new, .empty, nil)
        #expect(empty.spoken == "Стало, новая версия. Перетащите книгу сюда" && empty.name == nil)
    }

    @Test(arguments: ReportLanguage.allCases)
    func everyRefusalSaysWhatToDo(language: ReportLanguage) {
        let all = CompareRefusal.allCases.map { Localizer(language: language).t(ComparePresenter.key($0)) }
        #expect(Set(all).count == all.count && all.allSatisfy { !$0.hasPrefix("ui.") })
        #expect(all.allSatisfy { $0.contains(language == .ru ? "ыберите" : "hoose") })
    }

    @Test func aLineIsReadWithoutArrows() {
        let lines = CompareSamples.sections[0].lines
        #expect(words.spoken(lines[0]) == "B2. Cable · Price. changed. Was 120, now 135")
        #expect(words.spoken(lines[1]) == "Row 4. changed. After: Lamp")
        #expect(words.spoken(lines[3]) == "B9. changed. Before: 1")
    }

    @Test func aSheetThatWasNotReadIsNotTheSame() {
        var chart = SheetDiff(kind: .matched, oldName: "Notes", newName: "Notes")
        chart.isOpaque = true
        let plain = SheetDiff(kind: .matched, oldName: "x", newName: "x")
        let compared = CompareSamples.compared(diff: BookDiff(sheets: [plain, plain, chart, plain]))
        #expect(compared.unchanged == ["Totals"] && compared.notLookedInto == ["Notes: No changes"])
        #expect(CompareSamples.compared().unchanged == ["Notes", "Totals"])
    }

    @Test func theSavedWorkbookTellsWhatItLacks() async throws {
        let screen = try await screen(
            CompareSaved(
                url: CompareSamples.file("x.xlsx"), markedCells: 1, sheetName: "Changes",
                losses: [.permissions, .quarantine], droppedLines: 5), .en)
        #expect(screen.lines.count == 6 && screen.lines[3].text.hasPrefix("5 more lines"))
        #expect(screen.lines.suffix(2).allSatisfy { $0.kind == .warning })
        #expect(!screen.lines.contains { $0.text.contains("note") })
    }

    @Test func theNotesOfTheSavedWorkbookAreSaid() async throws {
        let saved = CompareSaved(
            url: CompareSamples.file("x.xlsx"), markedCells: 9, sheetName: "Изменения", notes: 7, notesSkipped: 2)
        let russian = try await screen(saved, .ru).lines.map(\.text)
        #expect(
            russian[2...3] == [
                "Примечаний на листах: 7. Они стоят у изменённых ячеек и у добавленных или переставленных строк и столбцов; "
                    + "на группу соседних одинаковых изменений – одно.",
                "У 2 изменений нет примечаний: они есть в списке на первом листе и выделены цветом.",
            ])
        #expect(russian.count == 5 && russian[4].contains("«Удалить правила»"))
        #expect(russian[4].contains("«Рецензирование»") && russian[4].contains("только в этой копии"))
        let english = try await screen(saved, .en).lines.map(\.text)
        #expect(english[2].hasPrefix("Notes on the sheets: 7.") && english[3].hasPrefix("2 changes have no notes"))
    }

    /// The number of coloured cells is not that of the changes, and the line says why.
    @Test func theColouredCellsAreTakenApart() async throws {
        func line(_ marks: MarkedCells, _ language: ReportLanguage, cells: Int? = nil) async throws -> String {
            try await screen(
                CompareSaved(
                    url: CompareSamples.file("x.xlsx"), markedCells: cells ?? marks.total, sheetName: "C", marks: marks),
                language
            ).lines[1].text
        }
        #expect(
            try await line(MarkedCells(edited: 3, inAddedRows: 32), .ru)
                == "Выделено цветом 35 ячеек: 3 изменённые и 32 в добавленных строках.")
        #expect(
            try await line(
                MarkedCells(edited: 1, inAddedRows: 4, inAddedColumns: 5, inMovedRows: 6, inMovedColumns: 7), .en)
                == "23 cells are highlighted in colour: 1 changed, 4 in added rows, 5 in added columns, "
                + "6 in moved rows and 7 in moved columns.")
        #expect(
            try await line(MarkedCells(inAddedRows: 32), .ru) == "Выделены цветом 32 ячейки: в добавленных строках.")
        #expect(try await line(MarkedCells(edited: 2), .ru) == "На листах выделены цветом 2 изменённые ячейки.")
        // numbers that do not come to the whole are not told
        #expect(
            try await line(MarkedCells(edited: 2, inAddedRows: 1), .ru, cells: 9)
                == "На листах выделены цветом 9 изменённых ячеек.")
    }

    private func screen(_ saved: CompareSaved, _ language: ReportLanguage) async throws -> CompareSavedScreen {
        let model = CompareStandIn(.success(CompareSamples.compared(write: { _, _ in .success(saved) }))).model()
        model.start()
        model.put(CompareSamples.pair, into: nil)
        await model.looking?.value
        model.compare()
        await model.task?.value
        model.write(to: saved.url)
        await model.task?.value
        guard case .saved(let screen) = ComparePresenter(language: language).screen(model) else { throw Missing() }
        return screen
    }

    private func frame(_ model: CompareModel) -> CompareFrame? { words.frame(model, hasExcel: true) }

    @Test func everyStepHasOneMainButton() async throws {
        let model = CompareStandIn(.success(CompareSamples.compared())).model()
        model.start()
        var frame = try #require(self.frame(model))
        #expect(frame.primary?.action == .compare && frame.primary?.isEnabled == false && frame.back?.action == .back)
        #expect(frame.notice == "Choose both workbooks: the old version and the new one.")
        #expect(frame.steps.spokenStep == "Step 1 of 3: Two Versions")
        await model.ready()
        frame = try #require(self.frame(model))
        #expect(frame.primary?.action == .save && frame.primary?.isEnabled == true && frame.notice == nil)
        #expect(frame.extra.map(\.action) == [.saveReport, .another])
        model.write(to: CompareSamples.file("x.xlsx"))
        #expect(self.frame(model) == nil)
        await model.task?.value
        frame = try #require(self.frame(model))
        #expect(frame.primary?.action == .openInExcel && frame.extra.map(\.action) == [.showInFinder, .another])
        #expect(frame.steps.isDone)
        #expect(words.frame(model, hasExcel: false)?.primary?.action == .showInFinder)
        guard case .saved(let saved) = words.screen(model) else { throw Missing() }
        #expect(saved.fileName == "x.xlsx" && saved.lines.contains { $0.text.contains("3 changed cells") })
    }

    private struct Missing: Error {}

    @Test func withoutAWayToMarkTheReportIsLeft() async throws {
        let model = CompareStandIn(.success(CompareSamples.compared(blocker: .blocked([.extensionMismatch])))).model()
        await model.ready()
        let frame = try #require(self.frame(model))
        #expect(frame.primary?.isEnabled == false && frame.extra.first?.action == .saveReport)
        #expect(frame.notice?.contains("extension") == true)
    }

    @Test func theSameWorkbooksHaveNothingToSave() async throws {
        let same = CompareSamples.compared([CompareSection(id: 1, title: "A", summary: "", hasEdits: false, lines: [])])
        let model = CompareStandIn(.success(same)).model()
        await model.ready()
        let frame = try #require(self.frame(model))
        #expect(frame.primary?.action == .another && frame.extra.map(\.action) == [.saveReport] && !model.canSave)
        guard case .result(let screen) = words.screen(model) else { throw Missing() }
        #expect(!screen.hasChanges && screen.unchanged == "Sheets with no changes: A" && screen.groups.isEmpty)
        #expect(screen.nothing == nil && screen.key == nil)
    }

    @Test func aKeyIsOfferedForSimilarRowsAndForASignatureAWarning() async throws {
        let model = CompareStandIn(.success(CompareSamples.compared(diff: CompareSamples.torn, isSigned: true))).model()
        await model.ready()
        guard case .result(let screen) = words.screen(model) else { throw Missing() }
        #expect(screen.cautions.count == 1 && screen.cautions[0].contains("signature"))
        let key = try #require(screen.key)
        #expect(
            key.sheets[0].columns.map(\.title) == [
                "A – for example, “4417”", "B – Name", "C – for example, “Lamp LED”",
            ])
        #expect(key.used == nil)
        model.compareAgain(keys: ["Estimate": 2])
        await model.task?.value
        guard case .result(let again) = words.screen(model) else { throw Missing() }
        #expect(again.key?.used == "Rows are matched by a column: sheet “Estimate”, column B")
    }

    /// No failure speaks of the plan or of an optimized copy.
    @Test(arguments: ReportLanguage.allCases)
    func theFailuresAreAboutThisWorkbook(language: ReportLanguage) async throws {
        let errors: [ExecutionError] = [
            .cancelled, .targetIsSource, .targetExists, .targetNotRegularFile, .sourceChanged, .sourceNotWritable,
            .diskFull(needed: 10, available: 1), .io(errno: 5), .replacementDirectoryUnavailable,
            .confirmationMissing([.signedPackage]), .blocked([.crcMismatchInSource]),
        ]
        for error in errors {
            let model = CompareStandIn(.success(CompareSamples.compared { _, _ in .failure(error) })).model(
                language: language)
            await model.ready()
            model.write(to: CompareSamples.file("x.xlsx"))
            await model.task?.value
            let presenter = ComparePresenter(language: language)
            guard case .stopped(let stopped) = presenter.screen(model) else { throw Missing() }
            let all = [stopped.title, stopped.reason, stopped.assurance ?? ""].joined(separator: " ").lowercased()
            for word in ["ui.", "план", "plan", "оптимиз", "optimiz"] {
                #expect(!all.contains(word), "\(error): \(all)")
            }
            #expect(presenter.frame(model, hasExcel: true)?.back?.action == .back)
        }
    }
}
