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

private struct Estimate {
    let language: ReportLanguage

    private func t(_ ru: String, _ en: String) -> String { language == .ru ? ru : en }

    var files: [URL] {
        [
            URL(filePath: t("/Проекты/Архив/Смета корпус Б.xlsx", "/Projects/Archive/Estimate, building B.xlsx")),
            URL(filePath: t("/Проекты/Январь/Смета корпус Б.xlsx", "/Projects/January/Estimate, building B.xlsx")),
        ]
    }

    private func line(
        _ id: Int, _ group: CompareLine.Group, _ tone: CompareTone, _ place: String, _ context: String?, _ what: String,
        _ before: String? = nil, _ after: String? = nil
    ) -> CompareLine {
        CompareLine(
            id: id, group: group, tone: tone, place: place, context: context, what: what, before: before, after: after)
    }

    var words: CompareWords {
        let price = t("Цена", "Price")
        let value = t("Изменено значение", "Value changed")
        let long = t(
            "Поставка в течение 10 рабочих дней после оплаты, разгрузка силами заказчика",
            "Delivery within 10 working days after the payment, unloaded by the customer")
        let sections = [
            CompareSection(
                id: 0, title: t("Книга", "Workbook"), summary: t("1 изменение: 1 имя", "1 change: 1 name"),
                hasEdits: true,
                lines: [
                    line(
                        0, .other, .edited, t("Ставка_НДС", "VAT_rate"), nil, t("Изменено имя", "Name changed"),
                        t("=Справочник!$B$2", "=Lists!$B$2"), t("=Справочник!$B$3", "=Lists!$B$3"))
                ]),
            CompareSection(
                id: 1, title: t("Смета", "Estimate"),
                summary: t("8 изменений: 5 ячеек, 3 строки", "8 changes: 5 cells, 3 rows"), hasEdits: true,
                lines: [
                    line(
                        0, .cells, .edited, "D12", t("Кабель ВВГ 3×2,5", "Cable 3×2.5") + " · " + price, value,
                        "118,40", "131,00"),
                    line(
                        1, .cells, .edited, t("E12 (было E11)", "E12 (was E11)"),
                        t("Кабель ВВГ 3×2,5 · Сумма", "Cable 3×2.5 · Total"),
                        t("Формула заменена числом", "Formula replaced with a number"), "=C12*D12", "15 720"),
                    line(
                        2, .rows, .added, t("Строка 14", "Row 14"), nil, t("Строка добавлена", "Row added"), nil,
                        t("Светильник LED 36 Вт · шт. · 24 · 1 150,00", "LED lamp 36 W · pcs · 24 · 1,150.00")),
                    line(
                        3, .rows, .removed, t("Строка 21 (была)", "Row 21 (before)"), nil,
                        t("Строка удалена", "Row removed"),
                        t("Розетка двойная · шт. · 40 · 320,00", "Double socket · pcs · 40 · 320.00")),
                    line(
                        4, .rows, .moved, t("Строка 30", "Row 30"), t("Монтаж щита", "Panel assembly"),
                        t("Строка переставлена: была 26", "Row moved: it was 26")),
                    line(
                        5, .cells, .added, "F18", t("Труба гофрированная · Примечание", "Corrugated pipe · Note"),
                        t("Ячейка заполнена", "Cell filled"), nil, long),
                    line(
                        6, .cells, .edited, "F19", t("Автомат 16 А · Примечание", "Breaker 16 A · Note"), value, long,
                        long + t(", доставка до объекта входит в цену", ", delivery to the site is included")),
                    line(7, .cells, .removed, "G40", nil, t("Ячейка очищена", "Cell cleared"), t("проверить", "check")),
                ]),
            CompareSection(
                id: 2,
                title: t("Лист переименован: «Склад» → «Склад январь»", "Sheet renamed: “Stock” → “Stock January”"),
                summary: t("4 изменения: 4 ячейки", "4 changes: 4 cells"), hasEdits: true,
                lines: (0..<4).map {
                    line(
                        $0, .cells, .edited, "C\($0 + 5)",
                        t("Позиция \($0 + 1) · Остаток", "Item \($0 + 1) · In stock"),
                        value, "\(12 * ($0 + 1))", "\(10 * ($0 + 2))")
                }),
            CompareSection(id: 3, title: t("Справочник", "Lists"), summary: "", hasEdits: false, lines: []),
            CompareSection(
                id: 4, title: t("Итоги", "Totals"), summary: "", hasEdits: false,
                lines: [
                    line(
                        0, .recalculated, .recalculated, "B3", t("Всего с НДС", "Total with VAT"),
                        t("Пересчиталось", "Recalculated"), "1 204 300", "1 231 870")
                ]),
        ]
        return CompareWords(
            title: t("Найдено 13 изменений", "13 changes found"),
            summary: t("9 ячеек, 3 строки, 1 имя", "9 cells, 3 rows, 1 name"),
            recalculated: t("Ещё 1 ячейка пересчиталась сама", "1 more cell was recalculated"),
            cautions: [], sections: sections)
    }

    var caution: String {
        t(
            "На некоторых листах много почти одинаковых строк: часть правок могла показаться как удалённая и добавленная строка.",
            "Some sheets have many rows that are nearly the same: some edits may be shown as a removed and an added row."
        )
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
        if torn { words.cautions = [estimate.caution] }
        return Compared(
            diff: torn ? CompareSamples.torn : BookDiff(sheets: []), words: words, blocker: blocker, report: { "" },
            write: { url, progress in
                progress.report(.writing, done: 1, total: 2)
                return .success(
                    CompareSaved(
                        url: url, markedCells: 10, sheetName: Localizer(language: language).t(.compareStepChanges)))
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
        try draw(desk, "5-changes", large: 1_250)
        desk.model.setFilter(CompareFilter(group: .rows, search: language == .ru ? "розетка" : "socket"))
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
            diff: BookDiff(sheets: []),
            words: CompareWords(
                title: language == .ru ? "Отличий нет" : "No differences", summary: nil, recalculated: nil,
                cautions: [],
                sections: [CompareSection(id: 1, title: "A", summary: "", hasEdits: false, lines: [])]),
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
