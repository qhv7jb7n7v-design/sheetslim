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
            for stretch in Self.edited(sheet) { add(stretch, name, &notes) }
            for (lines, isRow) in [(sheet.rows, true), (sheet.columns, false)] {
                for run in Self.runs(lines, foldsRemoved: true) {
                    guard let address = Self.firstCell(of: run, isRow: isRow) else { continue }
                    notes.add(name, address) { text(run, isRow: isRow) }
                }
            }
        }
        for sheet in sheets {
            guard let name = sheet.newName else { continue }
            for stretch in Self.reformatted(sheet) { add(stretch, name, &notes) }
        }
        return notes.all
    }

    private func add(_ stretch: CompareStretch, _ sheet: String, _ notes: inout Notes) {
        guard let first = stretch.cells.first, let last = stretch.cells.last else { return }
        notes.add(sheet, first.new, upTo: stretch.isOne ? nil : last.new) { text(stretch) }
    }

    private func text(_ stretch: CompareStretch) -> String {
        guard let cell = stretch.cells.first else { return "" }
        let (what, before, after) = told(stretch)
        if !stretch.isOne {
            return [
                what, string("note.cells", stretch.place), before.map { string("note.before", $0) },
                after.map { string("note.after", $0) }, stretch.oldPlace.map { string("note.cells.place", $0) },
            ].compactMap(\.self).joined(separator: "\n")
        }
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

        /// - Parameter last: of several cells the note is about.
        mutating func add(
            _ sheet: String, _ address: CompareAddress, upTo last: CompareAddress? = nil, _ text: () -> String
        ) {
            let link = MarkedSheet.Link(sheet: sheet, address: address)
            guard let place = places[link] else {
                guard all.count < limit else { return }
                let text = text()
                places[link] = all.count
                all.append(
                    MarkedSheet.Note(
                        link: link, text: text, stretch: last.map { MarkedSheet.Stretch(last: $0, text: text) }))
                return
            }
            let text = text()
            all[place].text += "\n" + text
            if let last, all[place].stretch == nil {
                all[place].stretch = MarkedSheet.Stretch(last: last, text: text)
            }
        }
    }
}
