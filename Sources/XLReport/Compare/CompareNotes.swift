import XLCore

// Notes at the changed cells of the marked book (design 10.1, section 6.1), in the words of the list.

extension CompareWording {
    /// At most one for a cell. The sheets in their order, and on each the cells before its rows and columns; what only
    /// looks different comes after everything else, for the writer leaves out the last ones.
    ///
    /// - Parameter limit: for the memory; the list has as many lines at most.
    func notes(_ diff: BookDiff, limit: Int) -> [MarkedSheet.Note] {
        let sheets = diff.sheets.filter { $0.kind == .matched && !$0.isOpaque }
        var notes = Notes(limit: limit)
        for sheet in sheets {
            guard let name = sheet.newName else { continue }
            for cell in sheet.cells where cell.kind != .recalculated && cell.kind != .format {
                notes.add(name, cell.new) { text(cell) }
            }
            for (lines, isRow) in [(sheet.rows, true), (sheet.columns, false)] {
                for run in Self.runs(lines, foldsRemoved: true) {
                    guard let address = Self.firstCell(of: run, isRow: isRow) else { continue }
                    notes.add(name, address) { text(run, isRow: isRow) }
                }
            }
        }
        for sheet in sheets {
            guard let name = sheet.newName else { continue }
            for cell in sheet.cells where cell.kind == .format { notes.add(name, cell.new) { text(cell) } }
        }
        return notes.all
    }

    private func text(_ cell: CellDiff) -> String {
        let (what, before, after) = told(cell)
        return [
            what, before.map { string("note.before", $0) }, after.map { string("note.after", $0) },
            cell.old == cell.new ? nil : string("note.place", cell.old.text),
        ].compactMap(\.self).joined(separator: "\n")
    }

    /// "Строка добавлена", "Добавлены строки 14–16": a person sees what is in them.
    private func text(_ run: ArraySlice<LineDiff>, isRow: Bool) -> String {
        guard let first = run.first, let last = run.last else { return "" }
        let isOne = run.count == 1
        let form = (isRow ? "row" : "column") + (isOne ? "" : "s")
        func numbered(_ key: String, _ number: (LineDiff) -> Int?) -> String {
            let texts = (isOne ? [first] : [first, last]).compactMap(number).map { place in
                isRow ? String(place) : CompareAddress.letters(place)
            }
            return localizer.string("compare.note." + form + "." + key, texts.map { .literal($0) })
        }
        let what = isOne ? string("what.\(form).\(first.kind.rawValue)") : numbered(first.kind.rawValue, \.new)
        return first.kind == .moved ? what + "\n" + numbered("place", \.old) : what
    }

    private struct Notes {
        let limit: Int
        private(set) var all: [MarkedSheet.Note] = []
        private var places: [MarkedSheet.Link: Int] = [:]

        init(limit: Int) { self.limit = limit }

        mutating func add(_ sheet: String, _ address: CompareAddress, _ text: () -> String) {
            let link = MarkedSheet.Link(sheet: sheet, address: address)
            if let place = places[link] {
                all[place].text += "\n" + text()
            } else if all.count < limit {
                places[link] = all.count
                all.append(MarkedSheet.Note(link: link, text: text()))
            }
        }
    }
}
