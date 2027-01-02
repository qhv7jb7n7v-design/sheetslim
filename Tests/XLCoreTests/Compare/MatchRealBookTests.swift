import Foundation
import Testing
import XLPackage

@testable import XLCore

/// What Excel does to a book when a line is inserted or removed: written apart from the matcher, which has to undo it.
private struct LineShift {
    enum Kind: CaseIterable { case insertRow, removeRow, insertColumn, removeColumn }

    var kind: Kind
    var line: Int
    var sheetName: String

    var isRow: Bool { kind == .insertRow || kind == .removeRow }
    var isInsertion: Bool { kind == .insertRow || kind == .insertColumn }

    /// 0: the line is gone.
    func shifted(_ place: Int) -> Int {
        if isInsertion { return place >= line ? place + 1 : place }
        return place == line ? 0 : place > line ? place - 1 : place
    }

    /// Nil: nothing is left of it.
    func shifted(_ first: Int, _ last: Int) -> (Int, Int)? {
        let limit = isRow ? GridIndex.rowLimit : GridIndex.columnLimit
        if last == limit {
            return first == 1 ? (1, limit) : (max(1, shifted(first) == 0 ? line : shifted(first)), limit)
        }
        if isInsertion { return (shifted(first), shifted(last)) }
        if first == line, last == line { return nil }
        return (first == line ? line : shifted(first), last == line ? line - 1 : shifted(last))
    }

    private struct End {
        var letters = ""
        var digits = ""
        var fixesColumn = false
        var fixesRow = false

        init(_ text: String) {
            for character in text {
                if character == "$" {
                    if letters.isEmpty, digits.isEmpty { fixesColumn = true } else { fixesRow = true }
                } else if character.isNumber {
                    digits.append(character)
                } else {
                    letters.append(character)
                }
            }
            if letters.isEmpty { (fixesRow, fixesColumn) = (fixesColumn, false) }
        }

        var column: Int {
            letters.uppercased().utf8.reduce(0) { $0 * 26 + Int($1) - 64 }
        }

        var text: String {
            (letters.isEmpty ? "" : (fixesColumn ? "$" : "") + letters)
                + (digits.isEmpty ? "" : (fixesRow ? "$" : "") + digits)
        }
    }

    /// `isOwn`: the formula stands on the sheet itself.
    func formula(_ formula: String, isOwn: Bool) -> String {
        let bytes = Array(formula.utf8)
        let tokens = FormulaLexer.tokens(of: formula)
        func text(_ index: Int) -> String { String(decoding: bytes[tokens[index].range], as: UTF8.self) }
        var result = ""
        var names: [String] = []
        var isExternal = false
        var applies = isOwn
        var index = 0
        while index < tokens.count {
            switch tokens[index].kind {
            case .externalIndex, .externalPath: isExternal = true
            case .sheetName: names.append(text(index).replacingOccurrences(of: "''", with: "'").lowercased())
            case .syntax where text(index) == "!":
                applies = !isExternal && names == [sheetName.lowercased()]
                result += "!"
                index += 1
                if index < tokens.count, tokens[index].kind != .reference {
                    applies = isOwn
                }
                names = []
                isExternal = false
                continue
            case .reference:
                var isRange = false
                if index + 2 < tokens.count, text(index + 1) == ":", tokens[index + 2].kind == .reference {
                    isRange = true
                }
                let first = End(text(index))
                let last = isRange ? End(text(index + 2)) : first
                result += applies ? moved(first, last, isRange: isRange) : first.text + (isRange ? ":" + last.text : "")
                index += isRange ? 3 : 1
                applies = isOwn
                continue
            default: break
            }
            result += text(index)
            index += 1
        }
        return result
    }

    private func moved(_ first: End, _ last: End, isRange: Bool) -> String {
        var first = first
        var last = last
        if isRow ? first.digits.isEmpty : first.letters.isEmpty { return first.text + (isRange ? ":" + last.text : "") }
        let from = isRow ? Int(first.digits) ?? 0 : first.column
        let to = isRow ? Int(last.digits) ?? 0 : last.column
        guard let now = shifted(min(from, to), max(from, to)) else { return "#REF!" }
        if isRow {
            first.digits = String(now.0)
            last.digits = String(now.1)
        } else {
            first.letters = CompareAddress.letters(now.0)
            last.letters = CompareAddress.letters(now.1)
        }
        return first.text + (isRange ? ":" + last.text : "")
    }

    func apply(to book: BookGrid, sheet number: Int, pool: ComparePool) -> BookGrid {
        var book = book
        for index in book.sheets.indices {
            for cell in book.sheets[index].cells.indices where book.sheets[index].cells[cell].formula >= 0 {
                let text = pool.text(book.sheets[index].cells[cell].formula)
                book.sheets[index].cells[cell].formula = pool.number(formula(text, isOwn: index == number))
            }
        }
        for index in book.names.indices { book.names[index].body = formula(book.names[index].body, isOwn: false) }
        func place(_ row: Int32, _ column: Int32) -> (Int32, Int32)? {
            let now = isRow ? (shifted(Int(row)), Int(column)) : (Int(row), shifted(Int(column)))
            return now.0 == 0 || now.1 == 0 ? nil : (Int32(now.0), Int32(now.1))
        }
        var sheet = book.sheets[number]
        sheet.cells = sheet.cells.compactMap { cell in
            guard let now = place(cell.row, cell.column) else { return nil }
            var cell = cell
            (cell.row, cell.column) = now
            return cell
        }
        sheet.notes = sheet.notes.compactMap { note in
            place(note.row, note.column).map { GridNote(row: $0.0, column: $0.1, text: note.text) }
        }
        sheet.merges = sheet.merges.compactMap { area in
            let lines = isRow ? (area.firstRow, area.lastRow) : (area.firstColumn, area.lastColumn)
            guard let now = shifted(Int(lines.0), Int(lines.1)) else { return nil }
            var area = area
            if isRow {
                (area.firstRow, area.lastRow) = (Int32(now.0), Int32(now.1))
            } else {
                (area.firstColumn, area.lastColumn) = (Int32(now.0), Int32(now.1))
            }
            return area
        }
        book.sheets[number] = sheet
        return book
    }
}

private struct SilentLog: CoreLog {
    func debug(_ message: @autoclosure () -> String) {}
    func warning(_ message: @autoclosure () -> String) {}
}

/// Books from a folder given by `XLOPT_COMPARE_BOOKS`, read by the real reader, changed as Excel would and compared.
@Suite("Match: real books", .enabled(if: ProcessInfo.processInfo.environment["XLOPT_COMPARE_BOOKS"] != nil))
struct MatchRealBookTests {
    private static let folder = ProcessInfo.processInfo.environment["XLOPT_COMPARE_BOOKS"] ?? "/nowhere"

    private static func books() -> [URL] {
        let files = FileManager.default.enumerator(at: URL(filePath: folder), includingPropertiesForKeys: nil)
        return (files?.allObjects as? [URL] ?? []).filter { ["xlsx", "xlsm"].contains($0.pathExtension) }
            .sorted { $0.path < $1.path }
    }

    private static func words(_ grid: SheetGrid, _ row: Int, _ pool: ComparePool) -> String {
        grid.cells.filter { $0.row == row && $0.formula < 0 }.map { "\($0.column)=\($0.value)" }.joined(separator: "|")
    }

    private static func edits(_ diff: BookDiff) -> Int {
        diff.sheets.reduce(0) { $0 + $1.counts.edits + $1.counts[.recalculated] + ($1.hasEdits ? 1 : 0) }
            + diff.nameCount
            + diff.objects.count
    }

    @Test func changedLikeInExcel() async throws {
        var scores: [String: PairScore] = [:]
        var read = 0
        for url in Self.books() {
            let pool = ComparePool()
            let opened = await preflight(url, limits: ReadLimits(), log: SilentLog())
            guard
                let book = try? await BookGridReader.read(
                    opened, side: .old, pool: pool, readsLooks: false, progress: { _ in })
            else { continue }
            read += 1
            let same = try BookMatcher.match(old: book, new: book, pool: pool, options: .init()) { _ in }
            #expect(Self.edits(same) == 0, "\(url.lastPathComponent)")
            guard book.sheets.reduce(0, { $0 + $1.cells.count }) < 40_000 else { continue }
            for (number, sheet) in book.sheets.enumerated().prefix(6) where sheet.cells.count >= 20 {
                let rows = Set(sheet.cells.map(\.row)).sorted()
                let columns = Set(sheet.cells.map(\.column)).sorted()
                guard rows.count >= 8, columns.count >= 3 else { continue }
                for (index, kind) in LineShift.Kind.allCases.enumerated() {
                    var random = PairRandom(number * 10 + index + url.lastPathComponent.utf8.count)
                    let isRow = kind == .insertRow || kind == .removeRow
                    let line = Int(random.pick(isRow ? Array(rows.dropFirst()) : Array(columns.dropFirst()), or: 2))
                    let shift = LineShift(kind: kind, line: line, sheetName: sheet.name)
                    let (name, expected, found) = try Self.change(book, number, shift, pool, rows, columns, &random)
                    scores[name, default: PairScore()].add(
                        "\(url.lastPathComponent)/\(sheet.name) \(kind) \(line)", expected: expected, found: found)
                }
            }
        }
        var all = PairScore()
        for (name, score) in scores.sorted(by: { $0.key < $1.key }) {
            print(
                "\(name): expected \(score.expected), missed \(score.missed), extra \(score.extra), clean \(score.clean) of \(score.pairs)"
            )
            for note in score.notes.prefix(25) { print("   ", note.prefix(700)) }
            all = all + score
        }
        print(
            "books \(read), all: expected \(all.expected), missed \(all.missed), extra \(all.extra), clean \(all.clean) of \(all.pairs)"
        )
        #expect(all.pairs > 0 && all.missed * 100 <= all.expected && all.extra * 1000 <= all.expected * 25)
    }

    private static func change(
        _ book: BookGrid, _ number: Int, _ shift: LineShift, _ pool: ComparePool, _ rows: [Int32], _ columns: [Int32],
        _ random: inout PairRandom
    ) throws -> (String, [String], [String]) {
        let old = book.sheets[number]
        var new = shift.apply(to: book, sheet: number, pool: pool)
        var expected: [String] = []
        // three values typed in
        let constants = new.sheets[number].cells.indices.filter {
            new.sheets[number].cells[$0].formula < 0 && new.sheets[number].cells[$0].value != .empty
        }
        for index in constants.shuffled(using: &random).prefix(3) {
            let before = new.sheets[number].cells[index].value
            var after = GridValue.text(pool.number("правка \(random.number(1000...9999))"))
            if case .number(let value) = before { after = .number(value + 17.5) }
            new.sheets[number].cells[index].value = after
            expected.append("value \(before) > \(after)")
        }
        // the new line
        var line: [GridCell] = []
        if shift.isInsertion {
            for (index, other) in (shift.isRow ? columns.prefix(4).map { $0 } : rows).enumerated() {
                let value = GridValue.text(pool.number("новое \(random.number(1000...9999)) \(index)"))
                line.append(
                    GridCell(
                        row: shift.isRow ? Int32(shift.line) : other, column: shift.isRow ? other : Int32(shift.line),
                        value: value))
            }
            new.sheets[number].cells = (new.sheets[number].cells + line).sorted {
                ($0.row, $0.column) < ($1.row, $1.column)
            }
        }
        switch shift.kind {
        case .insertRow: expected.append("row added " + words(new.sheets[number], shift.line, pool))
        case .removeRow: expected.append("row removed " + words(old, shift.line, pool))
        case .insertColumn: expected.append("column added")
        case .removeColumn: expected.append("column removed")
        }
        // references to what is gone
        let lost =
            (new.sheets.flatMap(\.cells).filter { $0.formula >= 0 && pool.text($0.formula).contains("#REF!") }.count)
            - (book.sheets.flatMap(\.cells).filter { $0.formula >= 0 && pool.text($0.formula).contains("#REF!") }.count)
        let diff = try BookMatcher.match(old: book, new: new, pool: pool, options: .init()) { _ in }
        var found: [String] = []
        for (index, sheet) in diff.sheets.enumerated() {
            for cell in sheet.cells {
                if cell.kind == .formula, lost > 0, cell.after.formula?.contains("#REF!") == true { continue }
                if cell.kind == .value, index == number {
                    func value(_ value: CompareValue) -> GridValue {
                        switch value {
                        case .number(let number): .number(number)
                        case .text(let text): .text(pool.number(text))
                        case .boolean(let flag): .boolean(flag)
                        case .error(let text): .error(pool.number(text))
                        case .empty: .empty
                        }
                    }
                    found.append("value \(value(cell.before.value)) > \(value(cell.after.value))")
                } else {
                    found.append(
                        "\(cell.kind) \(cell.old.text) \(cell.before.formula ?? "-") > \(cell.new.text) \(cell.after.formula ?? "-")"
                    )
                }
            }
            for row in sheet.rows {
                var text = ""
                if let place = row.old {
                    text = words(old, place, pool)
                } else if let place = row.new {
                    text = words(new.sheets[number], place, pool)
                }
                found.append("row \(row.kind) " + text)
            }
            for column in sheet.columns { found.append("column \(column.kind)") }
            // the last column of two cells or less: whether it was removed or cleared cannot be told
            let last = Int(old.cells.map(\.column).max() ?? 0)
            let count = old.cells.count { Int($0.column) == last }
            if shift.kind == .removeColumn, shift.line == last, count <= 2, sheet.columns.isEmpty,
                sheet.cells.count(where: { $0.kind == .cleared && $0.old.column == last }) == count
            {
                found.removeAll { $0.hasPrefix("cleared \(CompareAddress.letters(last))") }
                found.append("column removed")
            }
            for note in sheet.notes
            where !(shift.kind == .removeRow || shift.kind == .removeColumn) || note.after != nil {
                found.append("note \(note.place)")
            }
            for merge in sheet.merges {
                found.append("merge \(merge.place) \(merge.before ?? "-") > \(merge.after ?? "-")")
            }
            if sheet.kind != .matched || sheet.isMoved || sheet.isRenamed { found.append("sheet \(sheet.kind)") }
        }
        for name in diff.names where name.after?.contains("#REF!") != true {
            found.append("name \(name.place) \(name.before ?? "-") > \(name.after ?? "-")")
        }
        return ("\(shift.kind)", expected, found)
    }
}
