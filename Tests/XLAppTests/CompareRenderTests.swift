import AppKit
import SwiftUI
import Testing
import XLCore
import XLReport

@testable import XLApp

// Every step of the comparison in both languages, in the smallest window and a larger one, light and dark. With
// XLOPT_COMPARE_SHOTS=<folder> the pictures are kept.

@MainActor private final class NoPanel: SavePanel {
    func choose(_ request: SavePanelRequest) async -> URL? { nil }
    func refuse(title: String, message: String) async {}
}

/// The rich answer of `CompareWordsTests` (that target is not to be imported), in the language of the window.
private struct Estimate {
    let language: ReportLanguage

    private static let english = [
        "Иванов И. И.": "J. Smith",
        "Иванов И. И. ": "J. Smith ",
        "согласовано": "agreed",
        "уточнить": "to check",
        "Кабель-канал": "Trunking",
        "м": "m",
        "Дюбель": "Plug",
        "шт": "pcs",
        "Автомат С16": "Breaker C16",
        "УЗО": "RCD",
        "Доставка": "Delivery",
        "Поставщик": "Supplier",
        "ООО «Свет»": "Light Ltd",
        "Смета 2027": "Estimate 2027",
        "Смета": "Estimate",
        "Кабель ВВГ 3×2,5": "Cable 3×2.5",
        "Цена": "Price",
        "НДС": "VAT",
        "Ставка": "Rate",
        "Срок сдачи": "Due date",
        "Ответственный": "Owner",
        "Монтаж": "Assembly",
        "Сумма": "Total",
        "Итого": "Grand total",
        "Труба": "Pipe",
        "Уголок": "Angle",
        "Щит": "Panel",
        "Примечание": "Note",
        "Лоток": "Tray",
        "Гофра": "Sleeve",
        "Кол-во": "Quantity",
        "Цена с 1 января": "Price from January 1",
        "Справочник": "Lists",
        "Итоги": "Totals",
        "Смета!D20": "Estimate!D20",
        "Акты": "Acts",
        "Реквизиты": "Details",
        "Черновик": "Draft",
        "Курс": "Rate",
        "Справочник!$B$2": "Lists!$B$2",
        "Справочник!$B$3": "Lists!$B$3",
    ]

    private func t(_ text: String) -> String { language == .ru ? text : Self.english[text] ?? text }

    var files: [URL] {
        let name = language == .ru ? "Смета корпус Б.xlsx" : "Estimate, building B.xlsx"
        return [
            "/Projects/" + (language == .ru ? "Архив/" : "Archive/"),
            "/Projects/" + (language == .ru ? "Январь/" : "January/"),
        ]
        .map { URL(filePath: $0 + name) }
    }

    var words: CompareWords { CompareWords.make(rich, language: language) }

    func number(_ value: Double, _ kind: CompareNumberKind = .general, formula: String? = nil) -> CompareCell {
        CompareCell(value: .number(value), formula: formula, numberKind: kind)
    }

    func text(_ value: String) -> CompareCell { CompareCell(value: .text(value)) }

    func cell(
        _ kind: CellDiff.Kind, _ row: Int, _ column: Int, oldRow: Int? = nil, _ before: CompareCell,
        _ after: CompareCell, row rowLabel: String? = nil, column columnLabel: String? = nil
    ) -> CellDiff {
        CellDiff(
            kind: kind, old: CompareAddress(row: oldRow ?? row, column: column),
            new: CompareAddress(row: row, column: column), before: before, after: after, rowLabel: rowLabel,
            columnLabel: columnLabel)
    }

    func line(_ kind: LineDiff.Kind, _ old: Int?, _ new: Int?, _ cells: CompareCell...) -> LineDiff {
        LineDiff(
            kind: kind, old: old, new: new,
            preview: cells.enumerated().map {
                PlacedCell(address: CompareAddress(row: new ?? old ?? 1, column: $0.offset + 1), cell: $0.element)
            })
    }

    /// Counts what is listed, and `more` of a kind besides.
    func counted(_ sheet: SheetDiff, more: [CellDiff.Kind: Int] = [:]) -> SheetDiff {
        var sheet = sheet
        for cell in sheet.cells { sheet.counts.cells[cell.kind.rawValue, default: 0] += 1 }
        for (kind, number) in more { sheet.counts.cells[kind.rawValue, default: 0] += number }
        for row in sheet.rows { sheet.counts.rows[row.kind.rawValue, default: 0] += 1 }
        for column in sheet.columns { sheet.counts.columns[column.kind.rawValue, default: 0] += 1 }
        sheet.counts.notes = sheet.notes.count
        sheet.counts.merges = sheet.merges.count
        return sheet
    }

    func matched(_ name: String, was: String? = nil, _ place: Int = 0) -> SheetDiff {
        var sheet = SheetDiff(kind: .matched, oldName: was ?? name, newName: name, oldIndex: place, newIndex: place)
        (sheet.oldState, sheet.newState) = (.visible, .visible)
        return sheet
    }

    var rich: BookDiff {
        var estimate = matched(t("Смета 2027"), was: t("Смета"))
        estimate.cells = [
            cell(.value, 5, 3, number(1_250), number(1_300.5), row: t("Кабель ВВГ 3×2,5"), column: t("Цена")),
            cell(
                .value, 9, 3, oldRow: 8, number(0.2, .percent), number(0.22, .percent), row: t("НДС"),
                column: t("Ставка")),
            cell(.value, 2, 2, number(46_382, .date), number(46_413, .date), row: t("Срок сдачи")),
            cell(.value, 6, 1, text(t("Иванов И. И.")), text(t("Иванов И. И. ")), column: t("Ответственный")),
            cell(.value, 7, 4, text("1250"), number(1_250), row: t("Монтаж"), column: t("Сумма")),
            cell(
                .formula, 20, 4, oldRow: 18, number(180_000, formula: "IF(SUM(D5:D17)>150000,ROUND(SUM(D5:D17),2),0)"),
                number(192_500, formula: "IF(SUM(D5:D17)>150000,ROUND(SUM(D5:D17),2),0)+G2"), row: t("Итого"),
                column: t("Сумма")),
            cell(
                .formulaToValue, 12, 4, number(1_250, formula: "B12*C12"), number(1_250), row: t("Труба"),
                column: t("Сумма")),
            cell(
                .valueToFormula, 13, 4, number(900), number(950, formula: "B13*C13"), row: t("Уголок"),
                column: t("Сумма")),
            cell(.filled, 14, 5, .empty, text(t("согласовано")), row: t("Щит"), column: t("Примечание")),
            cell(.cleared, 15, 5, text(t("уточнить")), .empty, row: t("Лоток"), column: t("Примечание")),
            cell(.format, 16, 2, number(12), number(12), row: t("Гофра"), column: t("Кол-во")),
            cell(
                .recalculated, 21, 4, oldRow: 19, number(36_000, formula: "D20*0.2"),
                number(42_350, formula: "D20*0.2"),
                row: t("НДС"), column: t("Сумма")),
        ]
        estimate.rows = [
            line(.added, nil, 10, text(t("Кабель-канал")), text(t("м")), number(40), number(85.5)),
            line(.added, nil, 11, text(t("Дюбель")), text(t("шт")), number(200), number(3)),
            line(.removed, 30, nil, text(t("Автомат С16")), text(t("шт")), number(12)),
            line(.removed, 31, nil, text(t("УЗО")), text(t("шт")), number(2)),
            line(.moved, 14, 25, text(t("Доставка")), number(5_000)),
        ]
        estimate.columns = [line(.added, nil, 6, text(t("Поставщик")), text(t("ООО «Свет»")))]
        estimate.notes = [TextChange(place: "C5", before: nil, after: t("Цена с 1 января"))]
        estimate.merges = [TextChange(place: "A1:F1", before: nil, after: "A1:F1")]
        var catalog = matched(t("Справочник"), 1)
        catalog.isMoved = true
        (catalog.oldIndex, catalog.newIndex) = (2, 1)
        catalog.newState = .hidden
        var totals = matched(t("Итоги"), 2)
        totals.cells = [
            cell(
                .recalculated, 3, 2, number(1, formula: t("Смета!D20")),
                CompareCell(value: .error("#REF!"), formula: "x"))
        ]
        return BookDiff(
            sheets: [
                counted(estimate, more: [.recalculated: 338]), counted(catalog),
                SheetDiff(kind: .added, newName: t("Акты"), newIndex: 2), counted(totals), matched(t("Реквизиты"), 3),
                SheetDiff(kind: .removed, oldName: t("Черновик"), oldIndex: 4),
            ],
            names: [TextChange(place: t("Курс"), before: t("Справочник!$B$2"), after: t("Справочник!$B$3"))],
            nameCount: 1,
            objects: [
                ObjectChange(object: .charts, kind: .changed, before: 2, after: 2),
                ObjectChange(object: .macros, kind: .added),
            ], cautions: [.similarRows], comparesFormats: true)
    }
}

@MainActor @Suite(.serialized) struct CompareRenderTests {
    private func desk(
        _ language: ReportLanguage, _ answer: Result<Compared, CompareFailure>, folder: [String] = []
    ) -> CompareDesk {
        let stand = CompareStandIn(answer)
        let session = AnalysisSession(language: language)
        let old = Estimate(language: language).files[0]
        return CompareDesk(
            session: session,
            batch: BatchDesk(session: session, batch: .live(language: language), choose: { _ in nil }),
            model: CompareModel(
                engine: stand.engine, language: language,
                look: { url in
                    CompareFile.Facts(
                        modified: Date(timeIntervalSince1970: url == old ? 1_797_084_300 : 1_798_700_000), size: 1,
                        mark: SourceMark(url))
                }, access: stand.access, quitGuard: QuitGuard(), refresh: .milliseconds(1), say: { _ in }),
            panel: NoPanel(), choose: { _ in [] },
            excel: ExcelOpener(application: { URL(filePath: "/Excel.app") }, launch: { _, _ in nil }),
            quitGuard: QuitGuard())
    }

    private func compared(_ language: ReportLanguage, torn: Bool = false, blocker: ExecutionError? = nil) -> Compared {
        let estimate = Estimate(language: language)
        var words = estimate.words
        if !torn { words.cautions = [] }
        return Compared(
            diff: torn ? CompareSamples.torn : estimate.rich, words: words, blocker: blocker, report: { "" },
            write: { url, progress in
                progress.report(.writing, done: 1, total: 2)
                return .success(
                    CompareSaved(
                        url: url, markedCells: 10, sheetName: Localizer(language: language).t(.compareStepChanges),
                        notes: 8, notesSkipped: 2))
            })
    }

    private func draw(
        _ desk: CompareDesk, _ name: String, large: CGFloat = 900, expanded: Bool = false
    ) throws {
        let sizes = [
            (CGSize(width: WindowMetrics.minimumWidth, height: WindowMetrics.minimumHeight), false, "min"),
            (CGSize(width: 900, height: large), false, "light"), (CGSize(width: 900, height: large), true, "dark"),
        ]
        for (size, dark, suffix) in sizes {
            let view = CompareRootView(desk: desk)
                .environment(\.opensSimpleDisclosures, expanded).background(Color(.windowBackgroundColor))
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []  // the window keeps the size of the picture
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.setContentSize(size)
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
            }
            if let scroll = scroller(in: host), let page = scroll.documentView {
                #expect(page.frame.width <= scroll.contentSize.width + 0.5, "\(name) is wider than the window")
            }
            #expect(host.frame.size == size)
            let picture = try png(of: host, name)
            if let folder = ProcessInfo.processInfo.environment["XLOPT_COMPARE_SHOTS"] {
                try picture.write(
                    to: URL(filePath: folder).appending(path: "\(name)-\(desk.model.language.rawValue)-\(suffix).png"))
            }
        }
    }

    private func scroller(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scroller(in: $0) }.first
    }

    private func put(_ desk: CompareDesk) async {
        desk.open()
        desk.model.put(Estimate(language: desk.model.language).files, into: nil)
        await desk.model.looking?.value
    }

    @Test(arguments: ReportLanguage.allCases)
    func theTwoPlaces(language: ReportLanguage) async throws {
        let desk = desk(language, .failure(.refused([.old: .xls, .new: .password])))
        desk.open()
        try draw(desk, "1-empty", large: 620)
        await put(desk)
        try draw(desk, "2-chosen", large: 620)
        desk.perform(.compare)
        await desk.model.task?.value
        try draw(desk, "3-refused", large: 620)
    }

    @Test(arguments: ReportLanguage.allCases)
    func theChanges(language: ReportLanguage) async throws {
        let desk = desk(language, .success(compared(language)))
        await put(desk)
        desk.perform(.compare)
        try draw(desk, "4-work", large: 620)
        await desk.model.task?.value
        desk.model.foldRecalculated(isOpen: true)
        try draw(desk, "5-changes", large: 1_950)
        desk.model.setFilter(CompareFilter(group: .rows, search: language == .ru ? "дюбель" : "plug"))
        await desk.model.filtering?.value
        try draw(desk, "6-search", large: 620)
        desk.model.setFilter(CompareFilter(search: "zzz"))
        await desk.model.filtering?.value
        try draw(desk, "7-nothing-found", large: 620)

        desk.model.write(
            to: URL(filePath: "/nowhere/" + (language == .ru ? "Смета (сравнение).xlsx" : "Estimate (comparison).xlsx"))
        )
        await desk.model.task?.value
        try draw(desk, "8-saved", large: 620)
    }

    @Test(arguments: ReportLanguage.allCases)
    func theLessUsual(language: ReportLanguage) async throws {
        let torn = desk(language, .success(compared(language, torn: true, blocker: .sourceNotWritable)))
        await put(torn)
        torn.perform(.compare)
        await torn.model.task?.value
        try draw(torn, "9-similar-rows", large: 800, expanded: true)

        let localizer = Localizer(language: language)
        let same = Compared(
            diff: BookDiff(sheets: [Estimate(language: language).matched("A")]),
            words: CompareWords.make(BookDiff(sheets: [Estimate(language: language).matched("A")]), language: language),
            blocker: nil, report: { "" }, write: { _, _ in .failure(.sourceNotWritable) })
        let none = desk(language, .success(same))
        await put(none)
        none.perform(.compare)
        await none.model.task?.value
        try draw(none, "10-no-changes", large: 620)
        #expect(!localizer.t(.compareOpen).isEmpty)

        let failing = Compared(
            diff: BookDiff(sheets: []), words: Estimate(language: language).words, blocker: nil, report: { "" },
            write: { _, _ in .failure(.diskFull(needed: 8_000_000, available: 1_200_000)) })
        let failed = desk(language, .success(failing))
        await put(failed)
        failed.perform(.compare)
        await failed.model.task?.value
        failed.model.write(to: URL(filePath: "/nowhere/x.xlsx"))
        await failed.model.task?.value
        try draw(failed, "11-not-saved", large: 620)
    }

    /// However far the list is scrolled, the search stands over it (design 10.2, З-10).
    @Test(arguments: [false, true])
    func theSearchStaysOverTheList(dark: Bool) async throws {
        let desk = desk(.ru, .success(compared(.ru)))
        await put(desk)
        desk.perform(.compare)
        await desk.model.task?.value
        let host = NSHostingView(rootView: CompareRootView(desk: desk).background(Color(.windowBackgroundColor)))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 620), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        func settle() {
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
            }
        }
        settle()
        let scroll = try #require(scroller(in: host))
        let page = try #require(scroll.documentView)
        /// From the upper edge of the list as it is seen now.
        func depth() throws -> CGFloat {
            let field = try #require(fields(in: page).first)
            let frame = field.convert(field.bounds, to: scroll)
            return scroll.isFlipped ? frame.minY : scroll.bounds.height - frame.maxY
        }
        let before = try depth()
        page.scroll(CGPoint(x: 0, y: 600))
        settle()
        #expect(scroll.contentView.bounds.minY > 400, "the page is long enough to be scrolled")
        let after = try depth()
        #expect(after >= 0 && after < 60 && after < before, "\(before) → \(after)")
        let picture = try png(of: host, "scrolled")
        if let folder = ProcessInfo.processInfo.environment["XLOPT_COMPARE_SHOTS"] {
            try picture.write(to: URL(filePath: folder).appending(path: "12-scrolled-\(dark ? "dark" : "light").png"))
        }
    }

    private func fields(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + view.subviews.flatMap { fields(in: $0) }
    }

    /// Twenty thousand open lines: a lazy column makes only those on the screen. No limit of time here, it would
    /// depend on the machine; the figure is printed.
    @Test func aLongListIsDrawn() async throws {
        let lines = (0..<20_000).map {
            CompareLine(
                id: $0, group: .cells, tone: .edited, place: "B\($0)", context: "Cable \($0) · Price",
                what: "Value changed", before: "\($0)", after: "\($0 + 1)")
        }
        let long = CompareSamples.compared(
            (1...3).map { CompareSection(id: $0, title: "Sheet \($0)", summary: "", hasEdits: true, lines: lines) })
        let desk = desk(.en, .success(long))
        await put(desk)
        desk.perform(.compare)
        await desk.model.task?.value
        let host = NSHostingView(rootView: CompareRootView(desk: desk).frame(width: 900, height: 600))
        let clock = ContinuousClock()
        let first = clock.measure { host.layoutSubtreeIfNeeded() }
        let second = clock.measure {
            desk.model.fold(2, isOpen: true)
            desk.model.fold(3, isOpen: true)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            host.layoutSubtreeIfNeeded()
        }
        print("comparison: 20,000 lines laid out in \(first), two more sheets opened in \(second)")
        #expect(desk.model.listing?.sections.count == 3)
    }

    /// The empty window with the quiet button, in the smallest size.
    @Test(arguments: ReportLanguage.allCases)
    func theWayIn(language: ReportLanguage) throws {
        let view = IntakeEmptyView(
            localizer: Localizer(language: language), notice: nil, choose: {}, dismiss: {}, compare: {}
        )
        .frame(width: WindowMetrics.minimumWidth, height: WindowMetrics.minimumHeight)
        .background(Color(.windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        host.frame.size = CGSize(width: WindowMetrics.minimumWidth, height: WindowMetrics.minimumHeight)
        let picture = try png(of: host, "0-start")
        if let folder = ProcessInfo.processInfo.environment["XLOPT_COMPARE_SHOTS"] {
            try picture.write(to: URL(filePath: folder).appending(path: "0-start-\(language.rawValue).png"))
        }
    }
}
