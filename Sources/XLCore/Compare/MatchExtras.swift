/// Notes and merged areas of a sheet, names and objects of the book.
enum MatchExtras {
    private struct Found {
        var row: Int
        var column: Int
        var isRemoved: Bool
        var change: TextChange

        static func isBefore(_ a: Found, _ b: Found) -> Bool {
            (a.row, a.column, a.isRemoved ? 1 : 0) < (b.row, b.column, b.isRemoved ? 1 : 0)
        }
    }

    private static func key(_ row: Int, _ column: Int) -> Int64 { Int64(row) << 16 | Int64(column) }

    static func notes(
        _ old: SheetGrid, _ new: SheetGrid, layout: SheetLayout, pool: ComparePool, limit: Int
    ) -> (list: [TextChange], count: Int) {
        var left: [Int64: [GridNote]] = [:]
        for note in new.notes.reversed() { left[key(Int(note.row), Int(note.column)), default: []].append(note) }
        var found: [Found] = []
        for note in old.notes {
            let row = Int(note.row)
            let column = Int(note.column)
            let text = pool.text(note.text)
            guard let place = layout.new(row: row, column: column),
                let partner = left[key(place.row, place.column)]?.popLast()
            else {
                let change = TextChange(
                    place: CompareAddress(row: row, column: column).text, before: text, after: nil)
                found.append(Found(row: row, column: column, isRemoved: true, change: change))
                continue
            }
            guard partner.text != note.text else { continue }
            let change = TextChange(
                place: CompareAddress(row: place.row, column: place.column).text, before: text,
                after: pool.text(partner.text))
            found.append(Found(row: place.row, column: place.column, isRemoved: false, change: change))
        }
        for note in new.notes {
            let row = Int(note.row)
            let column = Int(note.column)
            guard let rest = left[key(row, column)], !rest.isEmpty else { continue }
            left[key(row, column)] = nil
            for added in rest.reversed() {
                let change = TextChange(
                    place: CompareAddress(row: row, column: column).text, before: nil, after: pool.text(added.text))
                found.append(Found(row: row, column: column, isRemoved: false, change: change))
            }
        }
        found.sort(by: Found.isBefore)
        return (found.prefix(limit).map(\.change), found.count)
    }

    static func merges(
        _ old: SheetGrid, _ new: SheetGrid, layout: SheetLayout, limit: Int
    ) -> (list: [TextChange], count: Int) {
        // merged areas do not overlap, so a corner belongs to one of them
        // (a program may write one of them twice)
        let oldAreas = unique(old.merges)
        let newAreas = unique(new.merges)
        var byFirst: [Int64: Int] = [:]
        var byLast: [Int64: Int] = [:]
        for (index, area) in newAreas.enumerated() {
            byFirst[key(Int(area.firstRow), Int(area.firstColumn))] = index
            byLast[key(Int(area.lastRow), Int(area.lastColumn))] = index
        }
        var isTaken = [Bool](repeating: false, count: newAreas.count)
        var found: [Found] = []
        for area in oldAreas {
            let first = layout.new(row: Int(area.firstRow), column: Int(area.firstColumn))
            let last = layout.new(row: Int(area.lastRow), column: Int(area.lastColumn))
            let partners = [
                first.flatMap { byFirst[key($0.row, $0.column)] }, last.flatMap { byLast[key($0.row, $0.column)] },
            ].compactMap { $0 }.filter { !isTaken[$0] }
            if let same = partners.first(where: { isKept(area, newAreas[$0], layout) }) {
                isTaken[same] = true
            } else if let other = partners.first {
                isTaken[other] = true
                let now = newAreas[other]
                found.append(
                    Found(
                        row: Int(now.firstRow), column: Int(now.firstColumn), isRemoved: false,
                        change: TextChange(place: text(now), before: text(area), after: text(now))))
            } else if !wentWithLines(area, layout) {
                found.append(
                    Found(
                        row: Int(area.firstRow), column: Int(area.firstColumn), isRemoved: true,
                        change: TextChange(place: text(area), before: text(area), after: nil)))
            }
        }
        for (index, area) in newAreas.enumerated() where !isTaken[index] && !cameWithLines(area, layout) {
            found.append(
                Found(
                    row: Int(area.firstRow), column: Int(area.firstColumn), isRemoved: false,
                    change: TextChange(place: text(area), before: nil, after: text(area))))
        }
        found.sort(by: Found.isBefore)
        return (found.prefix(limit).map(\.change), found.count)
    }

    private static func unique(_ areas: [GridArea]) -> [GridArea] {
        var seen: Set<GridArea> = []
        return areas.filter { seen.insert($0).inserted }
    }

    /// The same cells, but for the lines that came or went.
    private static func isKept(_ a: GridArea, _ b: GridArea, _ layout: SheetLayout) -> Bool {
        if isSame(a, b, layout) { return true }
        let rows = layout.rows(old: Int(a.firstColumn))
        // the last lines one by one: an empty line before the last one may be gone or not
        var before = a
        while before.lastRow > before.firstRow, rows.isGone(old: Int(before.lastRow)) {
            before.lastRow -= 1
            if isSame(before, b, layout) { return true }
        }
        before = a
        while before.lastColumn > before.firstColumn, layout.columns.isGone(old: Int(before.lastColumn)) {
            before.lastColumn -= 1
            if isSame(before, b, layout) { return true }
        }
        var after = b
        while after.lastRow > after.firstRow, rows.isNew(Int(after.lastRow)) {
            after.lastRow -= 1
            if isSame(a, after, layout) { return true }
        }
        after = b
        while after.lastColumn > after.firstColumn, layout.columns.isNew(Int(after.lastColumn)) {
            after.lastColumn -= 1
            if isSame(a, after, layout) { return true }
        }
        return false
    }

    /// Lines went and left at most one cell of the area: Excel keeps no such area.
    private static func wentWithLines(_ area: GridArea, _ layout: SheetLayout) -> Bool {
        let rows = layout.rows(old: Int(area.firstColumn))
        let left = (
            rows: left(area.firstRow, area.lastRow) { !rows.isGone(old: $0) },
            columns: left(area.firstColumn, area.lastColumn) { !layout.columns.isGone(old: $0) }
        )
        if left.rows == 0 || left.columns == 0 { return true }
        return left == (1, 1) && (area.firstRow < area.lastRow || area.firstColumn < area.lastColumn)
    }

    /// An area of a line that came is told by the line.
    private static func cameWithLines(_ area: GridArea, _ layout: SheetLayout) -> Bool {
        let rows = layout.rows(new: Int(area.firstColumn))
        return left(area.firstRow, area.lastRow) { rows.old($0) != 0 } == 0
            || left(area.firstColumn, area.lastColumn) { layout.columns.old($0) != 0 } == 0
    }

    /// 2: two lines or more.
    private static func left(_ first: Int32, _ last: Int32, _ isLeft: (Int) -> Bool) -> Int {
        var count = 0
        for line in stride(from: Int(first), through: Int(last), by: 1) where isLeft(line) {
            count += 1
            if count == 2 { break }
        }
        return count
    }

    private static func isSame(_ a: GridArea, _ b: GridArea, _ layout: SheetLayout) -> Bool {
        guard a.firstRow <= a.lastRow, a.firstColumn <= a.lastColumn, b.firstRow <= b.lastRow,
            b.firstColumn <= b.lastColumn
        else { return a == b }
        return layout.rows(old: Int(a.firstColumn)).isSame(
            Int(a.firstRow)...Int(a.lastRow), Int(b.firstRow)...Int(b.lastRow))
            && layout.columns.isSame(
                Int(a.firstColumn)...Int(a.lastColumn), Int(b.firstColumn)...Int(b.lastColumn))
    }

    private static func text(_ area: GridArea) -> String {
        CompareAddress(row: Int(area.firstRow), column: Int(area.firstColumn)).text + ":"
            + CompareAddress(row: Int(area.lastRow), column: Int(area.lastColumn)).text
    }

    /// In the order of the new book, then the removed ones.
    static func names(
        _ old: BookGrid, _ new: BookGrid, sheets: SheetMatcher, formulas: FormulaComparer, pool: ComparePool
    ) -> [TextChange] {
        func places(_ book: BookGrid) -> [String: Int] {
            var places: [String: Int] = [:]
            for (index, sheet) in book.sheets.enumerated() where places[sheet.name.lowercased()] == nil {
                places[sheet.name.lowercased()] = index
            }
            return places
        }
        let oldPlaces = places(old)
        let newPlaces = places(new)
        // a name of a sheet goes with the sheet, whatever it is called now
        func key(_ name: GridName, _ scope: String?) -> String { (scope ?? "") + "!" + name.name.lowercased() }
        func shown(_ name: GridName) -> String { name.sheet.map { $0 + "!" + name.name } ?? name.name }
        var left: [String: Int] = [:]
        for (index, name) in old.names.enumerated() {
            var scope = name.sheet?.lowercased()
            if let sheet = scope.flatMap({ oldPlaces[$0] }) {
                scope = sheets.newOfOld[sheet].map { new.sheets[$0].name.lowercased() } ?? "/removed/" + (scope ?? "")
            }
            if left[key(name, scope)] == nil { left[key(name, scope)] = index }
        }
        var isTaken = [Bool](repeating: false, count: old.names.count)
        var changes: [TextChange] = []
        for name in new.names {
            guard let index = left.removeValue(forKey: key(name, name.sheet?.lowercased())) else {
                changes.append(TextChange(place: shown(name), before: nil, after: name.body))
                continue
            }
            isTaken[index] = true
            let sheet = name.sheet.flatMap { newPlaces[$0.lowercased()] }.flatMap { sheets.oldOfNew[$0] }
            let before = old.names[index].body
            if !formulas.isSame(pool.number(before), pool.number(name.body), sheet: sheet, at: .init()) {
                changes.append(TextChange(place: shown(name), before: before, after: name.body))
            }
        }
        for (index, name) in old.names.enumerated() where !isTaken[index] {
            changes.append(TextChange(place: shown(name), before: name.body, after: nil))
        }
        return changes
    }

    static func objects(_ old: BookGrid, _ new: BookGrid) -> [ObjectChange] {
        var changes: [ObjectChange] = []
        for object in CompareObject.allCases {
            let before = old.objects[object] ?? GridObject(count: 0, digest: [])
            let after = new.objects[object] ?? GridObject(count: 0, digest: [])
            let isOther = !before.digest.isEmpty && !after.digest.isEmpty && before.digest != after.digest
            guard before.count != after.count || (isOther && before.count > 0) else { continue }
            changes.append(
                ObjectChange(
                    object: object, kind: before.count == 0 ? .added : after.count == 0 ? .removed : .changed,
                    before: before.count, after: after.count))
        }
        return changes
    }
}
