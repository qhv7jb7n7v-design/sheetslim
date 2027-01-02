import XLCore

/// Makes the lines of `CompareWords`, and those of the sheet of changes and of the report, which differ in one thing:
/// see `foldsRemoved`.
struct CompareWording {
    let localizer: Localizer
    private let values: CompareValues

    init(_ language: ReportLanguage) {
        localizer = Localizer(language: language)
        values = CompareValues(localizer)
    }

    func string(_ key: String, _ texts: String...) -> String {
        localizer.string("compare." + key, texts.map { .literal($0) })
    }

    func count(_ key: String, _ number: Int) -> String {
        localizer.string("compare." + key, [.integer(Int64(number))])
    }

    // MARK: the whole answer

    /// - Parameter foldsRemoved: removed rows that stood together become one line, as added and moved ones do. On the
    ///   screen that reads better; a file that stays must show each of them, for nothing else does.
    func words(_ diff: BookDiff, foldsRemoved: Bool) -> CompareWords {
        var total = Counted()
        var edited: [CompareSection] = []
        var others: [CompareSection] = []
        for (index, sheet) in diff.sheets.enumerated() {
            let counted = Counted(sheet)
            let section = section(sheet, index + 1, counted, foldsRemoved)
            if counted.cells + counted.formats + counted.rows + counted.columns > 0 {
                edited.append(section)
            } else {
                others.append(section)
            }
            total.add(counted)
        }
        var sections = edited + others
        if let (section, counted) = book(diff) {
            sections.append(section)
            total.add(counted)
        }
        let recalculated = diff.sheets.reduce(0) { $0 + ($1.kind == .matched ? $1.counts[.recalculated] : 0) }
        let title =
            if total.changes > 0 {
                count("title.edits", total.changes)
            } else if diff.cautions.contains(.sheetUnread) {
                string("title.incomplete")
            } else {
                string(recalculated > 0 ? "title.noEdits" : "title.same")
            }
        return CompareWords(
            title: title, summary: total.changes > 0 ? parts(of: total).joined(separator: ", ") : nil,
            recalculated: recalculated > 0
                ? count(total.changes > 0 ? "recalculated.more" : "recalculated.only", recalculated) : nil,
            cautions: CompareCaution.allCases.filter(diff.cautions.contains).map { string("caution.\($0.rawValue)") },
            notCompared: string(diff.comparesFormats ? "notCompared.withFormats" : "notCompared"),
            sections: sections)
    }

    /// How many there are of each kind; a sheet that came or went is one change, whatever is on it.
    private struct Counted {
        var cells = 0, formats = 0, rows = 0, columns = 0, sheets = 0, notes = 0, merges = 0, names = 0
        var objects: [CompareObject] = []
        /// Of one sheet: what happened to the sheet itself.
        var ofSheet = 0
        var changes: Int { cells + formats + rows + columns + ofSheet + notes + merges + names + objects.count }

        init() {}

        init(_ sheet: SheetDiff) {
            guard sheet.kind == .matched else {
                (sheets, ofSheet) = (1, 1)
                return
            }
            formats = sheet.counts[.format]
            cells = CellDiff.Kind.allCases.reduce(0) { sum, kind in
                kind == .recalculated || kind == .format ? sum : sum + sheet.counts[kind]
            }
            rows = sheet.counts.rows.values.reduce(0, +)
            columns = sheet.counts.columns.values.reduce(0, +)
            (notes, merges) = (sheet.counts.notes, sheet.counts.merges)
            ofSheet = [sheet.isRenamed, sheet.isMoved, sheet.isStateChanged].count(where: \.self)
            sheets = ofSheet > 0 ? 1 : 0
        }

        mutating func add(_ other: Counted) {
            cells += other.cells
            formats += other.formats
            rows += other.rows
            columns += other.columns
            sheets += other.sheets
            notes += other.notes
            merges += other.merges
            names += other.names
            objects += other.objects
            ofSheet += other.ofSheet
        }
    }

    private func parts(of counted: Counted, sheet: SheetDiff? = nil) -> [String] {
        var parts = [("cells", counted.cells), ("rows", counted.rows), ("columns", counted.columns)]
            .filter { $0.1 > 0 }.map { count("count." + $0.0, $0.1) }
        if let sheet {
            if sheet.isRenamed { parts.append(string("part.renamed")) }
            if sheet.isMoved { parts.append(string("part.moved")) }
            if sheet.isStateChanged { parts.append(string("part.state")) }
        } else if counted.sheets > 0 {
            parts.append(count("count.sheets", counted.sheets))
        }
        parts += [
            ("notes", counted.notes), ("merges", counted.merges), ("names", counted.names),
            ("formats", counted.formats),
        ].filter { $0.1 > 0 }.map { count("count." + $0.0, $0.1) }
        return parts + counted.objects.map { string("part.\($0.rawValue)") }
    }

    private func summary(_ counted: Counted, sheet: SheetDiff? = nil) -> String {
        let parts = parts(of: counted, sheet: sheet)
        // "8 changes: 8 cells" says it twice
        if parts.count == 1 { return string("summary.single", parts[0]) }
        return string("summary.parts", count("count.changes", counted.changes), parts.joined(separator: ", "))
    }

    // MARK: the book itself

    private func book(_ diff: BookDiff) -> (CompareSection, Counted)? {
        guard diff.nameCount > 0 || !diff.objects.isEmpty else { return nil }
        var counted = Counted()
        (counted.names, counted.objects) = (diff.nameCount, diff.objects.map(\.object))
        var lines = Lines()
        for name in diff.names {
            let (before, after) = changed(name, isFormula: true)
            let kind = kind(of: name)
            lines.add(
                .other, tone(of: kind), TextSafety.line(name.place), string("what.name.\(kind)"), before: before,
                after: after)
        }
        for object in diff.objects {
            // "3, 3" would only raise a question, and of a setting there is no number
            let isCounted = object.before != object.after && !Self.settings.contains(object.object)
            func number(_ count: Int?) -> String? {
                isCounted ? count.map { localizer.integer(Int64($0)) } : nil
            }
            let what = string("what.\(object.object.rawValue).\(object.kind.rawValue)")
            let isVague = object.kind == .changed && Self.visible.contains(object.object)
            lines.add(
                .other, tone(of: object.kind.rawValue), string("object.\(object.object.rawValue)"),
                isVague ? string("what.vague", what) : what,
                context: Self.onSheets.contains(object.object) ? onlySheet(diff) : nil,
                before: number(object.before), after: number(object.after))
        }
        let missing = CompareSection.Missing(edits: max(0, diff.nameCount - diff.names.count))
        var section = CompareSection(
            id: 0, title: string("section.book"), summary: summary(counted), hasEdits: true, lines: lines.all,
            cut: cut(missing))
        section.missing = missing
        return (section, counted)
    }

    private static let settings: Set<CompareObject> = [.protection, .headersFooters, .calculation, .dateSystem]
    /// What a person can look at in both books.
    private static let visible: Set<CompareObject> = [
        .charts, .pictures, .pivotTables, .tables, .conditionalFormats, .dataValidation, .shapes, .filters,
        .headersFooters,
    ]
    private static let onSheets = visible.union([.hiddenLines, .hyperlinks, .arrayFormulas])

    /// The comparison does not say on which sheet an object is; where there is one sheet, it is known.
    private func onlySheet(_ diff: BookDiff) -> String? {
        guard diff.sheets.count == 1, let sheet = diff.sheets.first, sheet.kind == .matched, let name = sheet.newName
        else { return nil }
        return string("context.sheet", TextSafety.line(name))
    }

    func cut(_ missing: CompareSection.Missing) -> String? {
        let words = [("cut", missing.edits), ("cut.recalculated", missing.recalculated)]
            .filter { $0.1 > 0 }.map { count($0.0, $0.1) }
        return words.isEmpty ? nil : words.joined(separator: ". ")
    }

    // MARK: a sheet

    private func section(
        _ sheet: SheetDiff, _ id: Int, _ counted: Counted, _ foldsRemoved: Bool
    ) -> CompareSection {
        let name = TextSafety.line(sheet.newName ?? sheet.oldName ?? "")
        let was = TextSafety.line(sheet.oldName ?? "")
        let title =
            switch sheet.kind {
            case .added: string("section.added", name)
            case .removed: string("section.removed", name)
            case .matched: sheet.isRenamed ? string("section.renamed", name, was) : name
            }
        let recalculated = sheet.counts[.recalculated]
        let summary =
            switch sheet.kind {
            case .added: string("summary.added")
            case .removed: string("summary.removed")
            case .matched:
                if counted.changes > 0 {
                    summary(counted, sheet: sheet) + (sheet.isOpaque ? ". " + string("summary.opaque") : "")
                } else if sheet.isOpaque {
                    string("summary.opaque")
                } else if recalculated > 0 {
                    count("summary.recalculated", recalculated)
                } else {
                    string("summary.none")
                }
            }
        var lines = Lines()
        addItself(sheet, name, was, &lines)
        guard sheet.kind == .matched else {
            return CompareSection(id: id, title: title, summary: summary, hasEdits: true, lines: lines.all)
        }
        let linked = sheet.isOpaque ? nil : sheet.newName
        addStretches(Self.edited(sheet), linked, &lines)
        add(sheet.rows, isRow: true, linked, foldsRemoved, &lines)
        add(sheet.columns, isRow: false, linked, foldsRemoved, &lines)
        for note in sheet.notes { add(note, "note", linked, &lines) }
        for merge in sheet.merges { add(merge, "merge", linked, &lines) }
        addStretches(Self.reformatted(sheet), linked, &lines)
        for cell in sheet.cells where cell.kind == .recalculated { add(cell, linked, &lines) }

        let results = lines.all.count { $0.group == .recalculated }
        let told =
            sheet.cells.count + sheet.rows.count + sheet.columns.count + sheet.notes.count + sheet.merges.count
        let missing = CompareSection.Missing(
            edits: max(0, sheet.counts.edits - told + results), recalculated: max(0, recalculated - results))
        var section = CompareSection(
            id: id, title: title, summary: summary, hasEdits: counted.changes > 0, lines: lines.all,
            cut: cut(missing))
        section.missing = missing
        return section
    }

    private func addItself(_ sheet: SheetDiff, _ name: String, _ was: String, _ lines: inout Lines) {
        let link =
            sheet.isOpaque ? nil : sheet.newName.map { MarkedSheet.Link(sheet: $0, address: .init(row: 1, column: 1)) }
        func add(_ what: String, _ tone: CompareTone, _ before: String?, _ after: String?) {
            lines.add(
                .other, tone, string("place.sheet"), string("what.sheet." + what), before: before, after: after,
                link: link)
        }
        switch sheet.kind {
        case .added: add("added", .added, nil, name)
        case .removed: add("removed", .removed, name, nil)
        case .matched:
            if sheet.isRenamed { add("renamed", .edited, was, name) }
            if sheet.isMoved {
                func position(_ index: Int?) -> String? { index.map { string("value.position", String($0 + 1)) } }
                add("moved", .moved, position(sheet.oldIndex), position(sheet.newIndex))
            }
            if sheet.isStateChanged {
                func state(_ state: CompareSheetState?) -> String? {
                    state.map { string("value.state.\($0.rawValue)") }
                }
                add("state", .edited, state(sheet.oldState), state(sheet.newState))
            }
        }
    }

    // MARK: cells

    static func edited(_ sheet: SheetDiff) -> [CompareStretch] {
        CompareStretch.all(sheet.cells.filter { $0.kind != .recalculated && $0.kind != .format })
    }

    static func reformatted(_ sheet: SheetDiff) -> [CompareStretch] {
        CompareStretch.all(sheet.cells.filter { $0.kind == .format })
    }

    /// The same for several cells. A formula is that of the first one, its results are not told: each cell has its own.
    func told(_ stretch: CompareStretch) -> (what: String, before: String?, after: String?) {
        guard let cell = stretch.cells.first else { return ("", nil, nil) }
        var (what, before, after) = told(cell)
        if stretch.isOne { return (what, before, after) }
        func going(_ formula: String) -> String {
            string(stretch.direction == .down ? "value.down" : "value.right", formula)
        }
        if let old = cell.before.formula, let new = cell.after.formula {
            let (old, new) = values.formulas(old, new)
            (before, after) = (going(old), going(new))
        } else if cell.kind != .format {
            if let old = cell.before.formula { before = going(CompareValues.cut(CompareValues.formula(old))) }
            if let new = cell.after.formula { after = going(CompareValues.cut(CompareValues.formula(new))) }
        }
        let count = TextArgument.integer(Int64(stretch.cells.count))
        switch cell.kind {
        case .filled, .cleared: what = localizer.string("compare.what.\(cell.kind.rawValue).many", [count])
        default: what = localizer.string("compare.what.many", [.literal(what), count])
        }
        return (what, before, after)
    }

    private func addStretches(_ stretches: [CompareStretch], _ sheet: String?, _ lines: inout Lines) {
        for stretch in stretches {
            guard let first = stretch.cells.first else { continue }
            if stretch.isOne {
                add(first, sheet, &lines)
                continue
            }
            var parts = Lines()
            for cell in stretch.cells { add(cell, sheet, &parts) }
            let (what, before, after) = told(stretch)
            lines.add(
                first.kind == .format ? .formats : .cells, .edited,
                stretch.oldPlace.map { string("place.cell.moved", stretch.place, $0) } ?? stretch.place, what,
                context: context(stretch), before: before, after: after,
                link: sheet.map { MarkedSheet.Link(sheet: $0, address: first.new) }, changes: stretch.cells.count,
                parts: parts.all)
        }
    }

    /// The heading of the column, or the first text of the row, if all the cells have the same.
    private func context(_ stretch: CompareStretch) -> String? {
        guard var cell = stretch.cells.first else { return nil }
        switch stretch.direction {
        case .down:
            cell.rowLabel = nil
            if !stretch.cells.allSatisfy({ $0.columnLabel == cell.columnLabel }) { return nil }
        case .right:
            cell.columnLabel = nil
            if !stretch.cells.allSatisfy({ $0.rowLabel == cell.rowLabel }) { return nil }
        }
        return context(cell)
    }

    /// What happened to a cell, for its line and for its note. Never a line break in it.
    func told(_ cell: CellDiff) -> (what: String, before: String?, after: String?) {
        var what = cell.kind.rawValue
        var before: String?
        var after: String?
        switch cell.kind {
        case .value:
            let pair = values.pair(cell.before, cell.after)
            (before, after) = (pair.before, pair.after)
            if pair.isSpacing { what = "spaces" }
        case .recalculated:
            let pair = values.pair(cell.before, cell.after)
            (before, after) = (pair.before, pair.after)
        case .formula:
            let (old, new) = values.formulas(cell.before.formula ?? "", cell.after.formula ?? "")
            (before, after) = (old, new)
            // the result is worth a word only if the edit changed it
            if cell.before.value != cell.after.value {
                let pair = values.pair(cell.before, cell.after)
                before = values.withResult(old, of: cell.before, pair.before)
                after = values.withResult(new, of: cell.after, pair.after)
            }
        case .formulaToValue, .valueToFormula:
            let pair = values.pair(cell.before, cell.after)
            func side(_ cell: CompareCell, _ value: String) -> String {
                guard let formula = cell.formula else { return value }
                return values.withResult(CompareValues.cut(CompareValues.formula(formula)), of: cell, value)
            }
            (before, after) = (side(cell.before, pair.before), side(cell.after, pair.after))
            if cell.kind == .formulaToValue {
                switch cell.after.value {
                case .number where [.general, .percent].contains(cell.after.numberKind): what = "formulaToNumber"
                case .text: what = "formulaToText"
                default: break
                }
            }
        case .filled: after = values.full(cell.after)
        case .cleared: before = values.full(cell.before)
        case .format: break
        }
        return (string("what." + what), before, after)
    }

    private func add(_ cell: CellDiff, _ sheet: String?, _ lines: inout Lines) {
        let (what, before, after) = told(cell)
        let group: CompareLine.Group =
            switch cell.kind {
            case .recalculated: .recalculated
            case .format: .formats
            default: .cells
            }
        let place =
            cell.old == cell.new ? cell.new.text : string("place.cell.moved", cell.new.text, cell.old.text)
        lines.add(
            group, cell.kind == .recalculated ? .recalculated : .edited, place, what,
            context: context(cell), before: before, after: after,
            link: sheet.map { MarkedSheet.Link(sheet: $0, address: cell.new) })
    }

    /// "Cable · Price", without the words of the cell itself.
    private func context(_ cell: CellDiff) -> String? {
        let own = [cell.before.value, cell.after.value].compactMap { value -> String? in
            if case .text(let text) = value { text } else { nil }
        }
        let labels = [cell.rowLabel, cell.columnLabel].compactMap(\.self).filter { label in
            !own.contains(label) && label.contains { !$0.isWhitespace }
        }
        return labels.isEmpty
            ? nil : labels.map { CompareValues.cut(TextSafety.line($0), 60) }.joined(separator: Self.separator)
    }

    private static let separator = " \u{B7} "

    // MARK: rows and columns

    private func add(
        _ differences: [LineDiff], isRow: Bool, _ sheet: String?, _ foldsRemoved: Bool, _ lines: inout Lines
    ) {
        for run in Self.runs(differences, foldsRemoved: foldsRemoved) { add(run: run, isRow: isRow, sheet, &lines) }
    }

    /// Lines that stand together and are told together.
    static func runs(_ differences: [LineDiff], foldsRemoved: Bool) -> [ArraySlice<LineDiff>] {
        var runs: [ArraySlice<LineDiff>] = []
        var start = 0
        while start < differences.count {
            var end = start + 1
            while end < differences.count, foldsRemoved || differences[start].kind != .removed,
                follows(differences[end], differences[end - 1])
            {
                end += 1
            }
            runs.append(differences[start..<end])
            start = end
        }
        return runs
    }

    /// The first cell of the new sheet with something in it, or the first one of all; nil: the lines are gone.
    static func firstCell(of run: ArraySlice<LineDiff>, isRow: Bool) -> CompareAddress? {
        guard let first = run.first, let number = first.new else { return nil }
        return run.lazy.compactMap { $0.preview.first?.address }.first
            ?? (isRow ? CompareAddress(row: number, column: 1) : CompareAddress(row: 1, column: number))
    }

    private static func follows(_ next: LineDiff, _ last: LineDiff) -> Bool {
        next.kind == last.kind && next.old == last.old.map { $0 + 1 } && next.new == last.new.map { $0 + 1 }
    }

    private func add(run: ArraySlice<LineDiff>, isRow: Bool, _ sheet: String?, _ lines: inout Lines) {
        guard let first = run.first, let last = run.last else { return }
        func numbers(_ number: (LineDiff) -> Int?) -> [String] {
            (run.count == 1 ? [first] : [first, last]).compactMap(number).map {
                isRow ? String($0) : CompareAddress.letters($0)
            }
        }
        let kind = first.kind
        let form = (isRow ? "row" : "column") + (run.count == 1 ? "" : "s")
        let places: [String] =
            switch kind {
            case .added: numbers(\.new)
            case .removed: numbers(\.old)
            case .moved: numbers(\.new) + numbers(\.old)
            }
        let place = localizer.string(
            "compare.place." + form + (kind == .added ? "" : "." + kind.rawValue), places.map { .literal($0) })
        let content = content(of: run, isRow: isRow)
        let address = Self.firstCell(of: run, isRow: isRow)
        let tone: CompareTone =
            switch kind {
            case .added: .added
            case .removed: .removed
            case .moved: .moved
            }
        lines.add(
            isRow ? .rows : .columns, tone, place, string("what.\(form).\(kind.rawValue)"),
            context: kind == .moved ? content : nil, before: kind == .removed ? content ?? values.empty : nil,
            after: kind == .added ? content ?? values.empty : nil,
            link: kind == .removed
                ? nil : sheet.flatMap { name in address.map { MarkedSheet.Link(sheet: name, address: $0) } },
            changes: run.count)
    }

    /// "Cable · m · 120; Wire · m · 30; and 4 more rows"; nil: all are empty.
    private func content(of run: ArraySlice<LineDiff>, isRow: Bool) -> String? {
        var shown = ""
        for (place, line) in run.enumerated() {
            var text = line.preview.map { values.brief($0.cell) }.joined(separator: Self.separator)
            if line.preview.count >= SheetDiff.previewLimit { text += Self.separator + "\u{2026}" }
            text = CompareValues.cut(text)
            if run.count > 1, text.isEmpty { text = values.empty }
            if place > 0, shown.count + text.count > CompareValues.textLimit {
                return shown + "; " + count("value.more." + (isRow ? "rows" : "columns"), run.count - place)
            }
            shown += (place > 0 ? "; " : "") + text
        }
        return run.allSatisfy(\.preview.isEmpty) ? nil : shown
    }

    // MARK: notes, merges, names

    private func kind(of change: TextChange) -> String {
        change.before == nil ? "added" : change.after == nil ? "removed" : "changed"
    }

    private func tone(of kind: String) -> CompareTone {
        kind == "added" ? .added : kind == "removed" ? .removed : .edited
    }

    private func changed(_ change: TextChange, isFormula: Bool = false) -> (String?, String?) {
        guard let before = change.before, let after = change.after else {
            func one(_ text: String?) -> String? {
                text.map { text in
                    if isFormula { return CompareValues.cut(CompareValues.formula(text)) }
                    return text.isEmpty ? values.empty : CompareValues.cut(TextSafety.line(text))
                }
            }
            return (one(change.before), one(change.after))
        }
        if isFormula { return values.formulas(before, after) }
        let pair = values.texts(before, after)
        return (pair.before, pair.after)
    }

    private func add(_ change: TextChange, _ word: String, _ sheet: String?, _ lines: inout Lines) {
        let kind = kind(of: change)
        // the area of a merge is its place
        let isTold = word == "merge" && kind != "changed"
        let (before, after) = isTold ? (nil, nil) : changed(change)
        lines.add(
            .other, tone(of: kind), TextSafety.line(change.place), string("what.\(word).\(kind)"), before: before,
            after: after,
            link: sheet.flatMap { name in
                Self.address(change.place).map { MarkedSheet.Link(sheet: name, address: $0) }
            })
    }

    /// The first cell of `B12` or `B12:C14`.
    static func address(_ text: String) -> CompareAddress? {
        let cell = text.prefix { $0 != ":" }.utf8
        let letters = cell.prefix { (65...90).contains($0) }
        guard (1...3).contains(letters.count), let row = Int(String(cell.dropFirst(letters.count)) ?? ""),
            (1...1_048_576).contains(row)
        else { return nil }
        let column = letters.reduce(0) { $0 * 26 + Int($1) - 64 }
        return column <= 16_384 ? CompareAddress(row: row, column: column) : nil
    }
}

/// Numbers the lines of a section.
private struct Lines {
    private(set) var all: [CompareLine] = []

    mutating func add(
        _ group: CompareLine.Group, _ tone: CompareTone, _ place: String, _ what: String, context: String? = nil,
        before: String? = nil, after: String? = nil, link: MarkedSheet.Link? = nil, changes: Int = 1,
        parts: [CompareLine] = []
    ) {
        var line = CompareLine(
            id: all.count, group: group, tone: tone, place: place, context: context, what: what, before: before,
            after: after, link: link)
        line.changes = changes
        line.parts = parts
        all.append(line)
    }
}
