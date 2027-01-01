import XLReport

/// One answer with something of everything.
enum CompareSamples {
    static func number(_ value: Double, _ kind: CompareNumberKind = .general, formula: String? = nil) -> CompareCell {
        CompareCell(value: .number(value), formula: formula, numberKind: kind)
    }

    static func text(_ value: String) -> CompareCell { CompareCell(value: .text(value)) }

    static func cell(
        _ kind: CellDiff.Kind, _ row: Int, _ column: Int, oldRow: Int? = nil, _ before: CompareCell,
        _ after: CompareCell, row rowLabel: String? = nil, column columnLabel: String? = nil
    ) -> CellDiff {
        CellDiff(
            kind: kind, old: CompareAddress(row: oldRow ?? row, column: column),
            new: CompareAddress(row: row, column: column), before: before, after: after, rowLabel: rowLabel,
            columnLabel: columnLabel)
    }

    static func line(_ kind: LineDiff.Kind, _ old: Int?, _ new: Int?, _ cells: CompareCell...) -> LineDiff {
        LineDiff(
            kind: kind, old: old, new: new,
            preview: cells.enumerated().map {
                PlacedCell(address: CompareAddress(row: new ?? old ?? 1, column: $0.offset + 1), cell: $0.element)
            })
    }

    /// Counts what is listed, and `more` of a kind besides.
    static func counted(_ sheet: SheetDiff, more: [CellDiff.Kind: Int] = [:]) -> SheetDiff {
        var sheet = sheet
        for cell in sheet.cells { sheet.counts.cells[cell.kind.rawValue, default: 0] += 1 }
        for (kind, number) in more { sheet.counts.cells[kind.rawValue, default: 0] += number }
        for row in sheet.rows { sheet.counts.rows[row.kind.rawValue, default: 0] += 1 }
        for column in sheet.columns { sheet.counts.columns[column.kind.rawValue, default: 0] += 1 }
        sheet.counts.notes = sheet.notes.count
        sheet.counts.merges = sheet.merges.count
        return sheet
    }

    static func matched(_ name: String, was: String? = nil, _ place: Int = 0) -> SheetDiff {
        var sheet = SheetDiff(kind: .matched, oldName: was ?? name, newName: name, oldIndex: place, newIndex: place)
        (sheet.oldState, sheet.newState) = (.visible, .visible)
        return sheet
    }

    static var rich: BookDiff {
        var estimate = matched("Смета 2027", was: "Смета")
        estimate.cells = [
            cell(.value, 5, 3, number(1_250), number(1_300.5), row: "Кабель ВВГ 3×2,5", column: "Цена"),
            cell(.value, 9, 3, oldRow: 8, number(0.2, .percent), number(0.22, .percent), row: "НДС", column: "Ставка"),
            cell(.value, 2, 2, number(46_382, .date), number(46_413, .date), row: "Срок сдачи"),
            cell(.value, 6, 1, text("Иванов И. И."), text("Иванов И. И. "), column: "Ответственный"),
            cell(.value, 7, 4, text("1250"), number(1_250), row: "Монтаж", column: "Сумма"),
            cell(
                .formula, 20, 4, oldRow: 18, number(180_000, formula: "SUM(D5:D17)"),
                number(192_500, formula: "SUM(D5:D19)*1.05"), row: "Итого", column: "Сумма"),
            cell(
                .formulaToValue, 12, 4, number(1_250, formula: "B12*C12"), number(1_250), row: "Труба", column: "Сумма"),
            cell(.valueToFormula, 13, 4, number(900), number(950, formula: "B13*C13"), row: "Уголок", column: "Сумма"),
            cell(.filled, 14, 5, .empty, text("согласовано"), row: "Щит", column: "Примечание"),
            cell(.cleared, 15, 5, text("уточнить"), .empty, row: "Лоток", column: "Примечание"),
            cell(.format, 16, 2, number(12), number(12), row: "Гофра", column: "Кол-во"),
            cell(
                .recalculated, 21, 4, oldRow: 19, number(36_000, formula: "D20*0.2"),
                number(42_350, formula: "D20*0.2"),
                row: "НДС", column: "Сумма"),
        ]
        estimate.rows = [
            line(.added, nil, 10, text("Кабель-канал"), text("м"), number(40), number(85.5)),
            line(.added, nil, 11, text("Дюбель"), text("шт"), number(200), number(3)),
            line(.removed, 30, nil, text("Автомат С16"), text("шт"), number(12)),
            line(.removed, 31, nil, text("УЗО"), text("шт"), number(2)),
            line(.moved, 14, 25, text("Доставка"), number(5_000)),
        ]
        estimate.columns = [line(.added, nil, 6, text("Поставщик"), text("ООО «Свет»"))]
        estimate.notes = [TextChange(place: "C5", before: nil, after: "Цена с 1 января")]
        estimate.merges = [TextChange(place: "A1:F1", before: nil, after: "A1:F1")]
        var catalog = matched("Справочник", 1)
        catalog.isMoved = true
        (catalog.oldIndex, catalog.newIndex) = (2, 1)
        catalog.newState = .hidden
        var totals = matched("Итоги", 2)
        totals.cells = [
            cell(
                .recalculated, 3, 2, number(1, formula: "Смета!D20"), CompareCell(value: .error("#REF!"), formula: "x"))
        ]
        return BookDiff(
            sheets: [
                counted(estimate, more: [.recalculated: 338]), counted(catalog),
                SheetDiff(kind: .added, newName: "Акты", newIndex: 2), counted(totals), matched("Реквизиты", 3),
                SheetDiff(kind: .removed, oldName: "Черновик", oldIndex: 4),
            ],
            names: [TextChange(place: "Курс", before: "Справочник!$B$2", after: "Справочник!$B$3")], nameCount: 1,
            objects: [
                ObjectChange(object: .charts, kind: .changed, before: 2, after: 2),
                ObjectChange(object: .macros, kind: .added),
            ], cautions: [.similarRows], comparesFormats: true)
    }
}
