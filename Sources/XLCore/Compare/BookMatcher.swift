/// Which sheet, column, row and cell is which, and what is different in them (design 10.1, section 5).
enum BookMatcher {
    static func match(
        old: BookGrid, new: BookGrid, pool: ComparePool, options: BookCompareOptions, progress: (Double) -> Void
    ) throws(BookCompareError) -> BookDiff {
        try MatchCancel.check()
        progress(0)
        let sheets = try SheetMatcher(old: old, new: new)
        let plan = sheets.diffs(old: old, new: new)
        let reader = FormulaReader(pool: pool)
        var keyColumns: [String: Int] = [:]
        for name in options.keyColumns.keys.sorted() { keyColumns[name.lowercased()] = options.keyColumns[name] }
        var unusedKeys = Set(keyColumns.keys)

        // the lines of all sheets first: a formula of one sheet is read by the lines of another
        var layouts = [SheetLayout?](repeating: nil, count: old.sheets.count)
        var unsure = 0
        var rowCount = 0
        let total = Double(max(1, plan.count))
        for (index, item) in plan.enumerated() {
            defer { progress(0.05 + 0.55 * Double(index + 1) / total) }
            guard let left = item.old, let right = item.new, !item.diff.isOpaque else { continue }
            let a = GridIndex(old.sheets[left].cells)
            let b = GridIndex(new.sheets[right].cells)
            let found = try LayoutFinder(old: a, new: b, reader: reader, pool: pool).find(
                keyColumn: keyColumns[old.sheets[left].name.lowercased()])
            layouts[left] = found.layout
            unsure += found.unsure
            if found.usesKey { unusedKeys.remove(old.sheets[left].name.lowercased()) }
            rowCount += max(a.lastRow, b.lastRow)
            reader.forgetIfLarge()
        }

        let formulas = FormulaComparer(
            reader: reader, old: old, new: new, newOfOld: sheets.newOfOld, layouts: layouts)
        var diffs: [SheetDiff] = []
        var isCut = false
        var isSure = true
        for (index, item) in plan.enumerated() {
            var diff = item.diff
            if let left = item.old, let right = item.new, let layout = layouts[left] {
                let isComplete = try SheetComparer(
                    old: GridIndex(old.sheets[left].cells, lineLooks: old.sheets[left].lineLooks),
                    new: GridIndex(new.sheets[right].cells, lineLooks: new.sheets[right].lineLooks), layout: layout,
                    sheet: left, formulas: formulas, pool: pool, options: options
                ).fill(&diff)
                let notes = MatchExtras.notes(
                    old.sheets[left], new.sheets[right], layout: layout, pool: pool, limit: options.listLimit)
                diff.notes = notes.list
                diff.counts.notes = notes.count
                let merges = MatchExtras.merges(
                    old.sheets[left], new.sheets[right], layout: layout, limit: options.listLimit)
                diff.merges = merges.list
                diff.counts.merges = merges.count
                isSure = isSure && isComplete
                isCut = isCut || Self.isCut(diff)
                reader.forgetIfLarge()
            }
            diffs.append(diff)
            progress(0.6 + 0.4 * Double(index + 1) / total)
        }
        try MatchCancel.check()

        let names = MatchExtras.names(old, new, sheets: sheets, formulas: formulas, pool: pool)
        var result = BookDiff(
            sheets: diffs, names: Array(names.prefix(options.listLimit)), nameCount: names.count,
            objects: MatchExtras.objects(old, new), comparesFormats: options.comparesFormats)
        if isCut || names.count > result.names.count { result.cautions.append(.listsCut) }
        if !isSure || (old.sheets + new.sheets).contains(where: \.isUnread) { result.cautions.append(.sheetUnread) }
        if old.usesDate1904 != new.usesDate1904 { result.cautions.append(.dateSystems) }
        if !unusedKeys.isEmpty { result.cautions.append(.keyUnused) }
        if unsure >= 20 || (unsure >= 5 && unsure * 10 >= rowCount) { result.cautions.append(.similarRows) }
        return result
    }

    private static func isCut(_ diff: SheetDiff) -> Bool {
        diff.counts.cells.values.reduce(0, +) > diff.cells.count
            || diff.counts.rows.values.reduce(0, +) > diff.rows.count
            || diff.counts.columns.values.reduce(0, +) > diff.columns.count || diff.counts.notes > diff.notes.count
            || diff.counts.merges > diff.merges.count
    }
}
