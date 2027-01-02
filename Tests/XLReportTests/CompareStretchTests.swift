import Foundation
import Testing

@testable import XLReport

// Equal edits of neighbouring cells as one line and one note (design 10.2, З-10). The one error that must not be: a
// cell with another edit hidden in a line. So every line is taken apart again, and its cells are compared by code of
// this file that knows nothing of `CompareStretch`.

private typealias Sample = CompareSamples

/// A formula written for the eyes of this test: every reference as a distance from its cell.
private struct PlainFormula {
    private static func isWord(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || "_.\\?".contains(character)
    }

    static func relative(_ formula: String, _ cell: CompareAddress) -> String {
        let text = Array(formula)
        var result = ""
        var index = 0
        while index < text.count {
            let character = text[index]
            if character == "\"" || character == "'" {
                let start = index
                index += 1
                while index < text.count, text[index] != character { index += 1 }
                index = min(text.count, index + 1)
                result += String(text[start..<index])
            } else if character == "[" {
                let start = index
                var depth = 0
                repeat {
                    if text[index] == "[" { depth += 1 } else if text[index] == "]" { depth -= 1 }
                    index += 1
                } while index < text.count && depth > 0
                result += String(text[start..<index])
            } else if character == "$" || isWord(character) {
                let start = index
                while index < text.count, text[index] == "$" || isWord(text[index]) { index += 1 }
                let word = String(text[start..<index])
                let next = index < text.count ? text[index] : " "
                let isPart = next == "(" || next == "!" || next == "["
                let isLine = next == ":" || (start > 0 && text[start - 1] == ":")
                result += (isPart ? nil : reference(word, cell, isLine: isLine)) ?? word
            } else {
                result.append(character)
                index += 1
            }
        }
        return result
    }

    private static func reference(_ word: String, _ cell: CompareAddress, isLine: Bool) -> String? {
        guard let found = word.wholeMatch(of: /(\$?)([A-Za-z]{0,3})(\$?)([0-9]{0,7})/) else { return nil }
        let (letters, digits) = (String(found.2), String(found.4))
        if letters.isEmpty || digits.isEmpty, !isLine { return nil }
        let isRowFixed = letters.isEmpty ? !found.1.isEmpty || !found.3.isEmpty : !found.3.isEmpty
        var place = "<"
        if !letters.isEmpty {
            let column = letters.uppercased().unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 }
            place += found.1.isEmpty ? "c\(column - cell.column)" : "C\(column)"
        }
        if let row = Int(digits) { place += isRowFixed ? "R\(row)" : "r\(row - cell.row)" }
        return place + ">"
    }
}

/// nil: one and the same edit; otherwise what is different.
private func difference(_ one: CellDiff, _ other: CellDiff) -> String? {
    if one.kind != other.kind { return "kind" }
    if one.kind == .recalculated { return "recalculated" }
    // nothing but "it looks different" is known or said of it
    if one.kind == .format { return nil }
    for (side, a, b) in [
        ("before", (one.before, one.old), (other.before, other.old)),
        ("after", (one.after, one.new), (other.after, other.new)),
    ] {
        switch (a.0.formula, b.0.formula) {
        case (let first?, let second?):
            let (first, second) = (PlainFormula.relative(first, a.1), PlainFormula.relative(second, b.1))
            if !first.unicodeScalars.elementsEqual(second.unicodeScalars) { return "\(side): \(first) | \(second)" }
        case (nil, nil):
            let isSame =
                switch (a.0.value, b.0.value) {
                case (.empty, .empty): true
                case (.number(let x), .number(let y)):
                    (x == y || (x.isNaN && y.isNaN)) && a.0.numberKind == b.0.numberKind
                case (.text(let x), .text(let y)), (.error(let x), .error(let y)):
                    x.unicodeScalars.elementsEqual(y.unicodeScalars)
                case (.boolean(let x), .boolean(let y)): x == y
                default: false
                }
            if !isSame { return side }
        default: return side + ": formula and value"
        }
    }
    return nil
}

private func cells(_ range: String) -> [CompareAddress]? {
    let ends = range.split(separator: ":").compactMap { CompareWording.address(String($0)) }
    guard let first = ends.first, let last = ends.last, first.row == last.row || first.column == last.column,
        first.row <= last.row, first.column <= last.column
    else { return nil }
    return (first.row...last.row).flatMap { row in
        (first.column...last.column).map { CompareAddress(row: row, column: $0) }
    }
}

/// Takes the lines and the notes of an answer apart. Gives how many cells stand in lines of several.
@discardableResult
private func check(_ diff: BookDiff, _ name: String) -> Int {
    var folded = 0
    let words = CompareWords.make(diff, language: .ru)
    let notes = MarkedSheet.make(diff, files: CompareFileNames(old: "a", new: "b"), language: .en).notes
    for section in words.sections where section.id > 0 {
        let sheet = diff.sheets[section.id - 1]
        guard sheet.kind == .matched else { continue }
        for groups in [[CompareLine.Group.cells], [.formats]] {
            let edits = sheet.cells.filter {
                $0.kind != .recalculated && ($0.kind == .format) == (groups == [.formats])
            }
            var left = Dictionary(grouping: edits, by: \.new)
            for line in section.lines where groups.contains(line.group) {
                let place = line.place.split(separator: " ").first.map(String.init) ?? ""
                guard let places = cells(place), places.count == line.changes else {
                    Issue.record("\(name): \(line.place), \(line.changes)")
                    continue
                }
                var own: [CellDiff] = []
                for address in places {
                    guard let edit = left[address]?.popLast() else {
                        Issue.record("\(name): nothing has changed in \(address.text), \(line.place)")
                        continue
                    }
                    own.append(edit)
                }
                guard let first = own.first, own.count == places.count else { continue }
                #expect(line.link == nil || line.link?.address == first.new)
                if line.changes > 1 {
                    #expect(line.changes >= 3 && line.parts.count == line.changes)
                    folded += line.changes
                    for edit in own {
                        if let other = difference(first, edit) {
                            Issue.record("\(name): \(edit.new.text) is not as the others in \(line.place): \(other)")
                        }
                    }
                    let isShifted = line.place.contains("раньше")
                    let isOne = own.allSatisfy {
                        $0.new.row - $0.old.row == first.new.row - first.old.row
                            && $0.new.column - $0.old.column == first.new.column - first.old.column
                    }
                    #expect(isShifted == (isOne && first.old != first.new), "\(name): \(line.place)")
                }
            }
            #expect(!left.values.contains { !$0.isEmpty }, "\(name): a changed cell without a line")
        }
        // the notes: each changed cell is spoken of
        var noted: Set<CompareAddress> = []
        for note in notes where note.link.sheet == sheet.newName {
            noted.insert(note.link.address)
            if let stretch = note.stretch {
                noted.formUnion(cells(note.link.address.text + ":" + stretch.last.text) ?? [])
                #expect(note.text.hasPrefix(stretch.text))
            }
        }
        if !sheet.isOpaque {
            #expect(sheet.cells.allSatisfy { $0.kind == .recalculated || noted.contains($0.new) }, "\(name)")
        }
        let told = section.lines.reduce(0) { $0 + ($1.group == .recalculated || $1.group == .other ? 0 : $1.changes) }
        let other = section.lines.count { $0.group == .other }
        #expect(told + other >= sheet.counts.edits - section.missing.edits, "\(name)")
    }
    return folded
}

@Suite struct CompareStretchTests {
    private func lines(_ cells: [CellDiff], _ language: ReportLanguage = .ru) -> [CompareLine] {
        var sheet = Sample.matched("S")
        sheet.cells = cells.sorted { ($0.new.row, $0.new.column) < ($1.new.row, $1.new.column) }
        let diff = BookDiff(sheets: [Sample.counted(sheet)])
        check(diff, "hand-made")
        return CompareWords.make(diff, language: language).sections[0].lines
    }

    private func plusOne(_ row: Int, _ column: Int = 1, oldColumn: Int? = nil) -> CellDiff {
        let source = CompareAddress.letters(column + 1)
        var cell = Sample.cell(
            .formula, row, column, Sample.number(Double(row), formula: "\(source)\(row)"),
            Sample.number(Double(row + 1), formula: "\(source)\(row)+1"), row: "строка \(row)", column: "Итог")
        cell.old.column = oldColumn ?? column
        return cell
    }

    @Test func oneFormulaDownAColumn() {
        let found = lines((2...3_799).map { plusOne($0) })
        #expect(found.count == 1 && found[0].place == "A2:A3799" && found[0].changes == 3_798)
        #expect(found[0].what == "Изменена формула, ячеек: 3\u{A0}798" && found[0].context == "Итог")
        #expect(found[0].before == "=B2 …и так далее вниз" && found[0].after == "=B2+1 …и так далее вниз")
        let english = lines((2...4).map { plusOne($0) }, .en)
        #expect(english[0].what == "Formula changed, cells: 3" && english[0].after == "=B2+1 …and so on down")
    }

    @Test func fewerThanThreeStayAlone() {
        #expect(lines([plusOne(2), plusOne(3)]).map(\.place) == ["A2", "A3"])
        #expect(lines([plusOne(2), plusOne(3), plusOne(5)]).map(\.place) == ["A2", "A3", "A5"])
    }

    /// A cell in the middle with another edit keeps its own line, whatever the other edit is.
    @Test func anotherEditIsNeverHidden() {
        let usual = (1...9).map { Sample.cell(.value, $0, 2, Sample.number(1), Sample.number(2)) }
        let others = [
            Sample.cell(.value, 5, 2, Sample.number(1), Sample.number(2.0000000000000004)),
            Sample.cell(.value, 5, 2, Sample.number(1.0000000000000002), Sample.number(2)),
            Sample.cell(.value, 5, 2, Sample.text("1"), Sample.number(2)),
            Sample.cell(.value, 5, 2, Sample.number(1), Sample.text("2")),
            Sample.cell(.value, 5, 2, Sample.number(1), Sample.number(2, .date)),
            Sample.cell(.filled, 5, 2, .empty, Sample.number(2)),
            Sample.cell(.cleared, 5, 2, Sample.number(1), .empty),
            Sample.cell(.format, 5, 2, Sample.number(1), Sample.number(1)),
            Sample.cell(.valueToFormula, 5, 2, Sample.number(1), Sample.number(2, formula: "C5")),
            Sample.cell(.recalculated, 5, 2, Sample.number(1, formula: "C5"), Sample.number(2, formula: "C5")),
        ]
        for other in others {
            var cells = usual
            cells[4] = other
            let places = lines(cells).map(\.place).sorted()
            #expect(places == ["B1:B4", "B5", "B6:B9"], "\(other.kind)")
        }
        // the same letter in two spellings
        var texts = (1...5).map { Sample.cell(.filled, $0, 1, .empty, Sample.text("\u{439}")) }
        texts[2].after = Sample.text("\u{438}\u{306}")
        #expect(lines(texts).count == 5)
        for formula in ["B5+2", "B4+1", "$B5+1", "B$5+1", "C5+1", "'x'!B5+1", "b5+1"] {
            var formulas = (1...9).map { plusOne($0) }
            formulas[4].after.formula = formula
            #expect(lines(formulas).contains { $0.place == "A5" } || formula == "b5+1", "\(formula)")
        }
    }

    @Test func alongARowAndAcross() {
        let row = (2...7).map { Sample.cell(.value, 4, $0, Sample.number(1), Sample.number(2), row: "Труба") }
        let found = lines(row)
        #expect(found.map(\.place) == ["B4:G4"] && found[0].context == "Труба")
        let formulas = lines((2...5).map { plusOne(4, $0) })
        #expect(formulas[0].after == "=C4+1 …и так далее вправо")
        // a block goes along its longer side, a cross loses nothing
        let block = (1...2).flatMap { row in
            (1...5).map { Sample.cell(.value, row, $0, Sample.number(1), Sample.number(2)) }
        }
        #expect(lines(block).map(\.place) == ["A1:E1", "A2:E2"])
        let cross =
            (1...9).map { Sample.cell(.value, $0, 4, Sample.number(1), Sample.number(2)) }
            + [1, 2, 3, 5, 6, 7].map { Sample.cell(.value, 5, $0, Sample.number(1), Sample.number(2)) }
        #expect(lines(cross).map(\.place) == ["D1:D9", "A5:C5", "E5:G5"])
    }

    /// "Earlier" is said of all cells or of none.
    @Test func whereTheyWere() {
        let moved = lines((2...5).map { plusOne($0, 1, oldColumn: 2) })
        #expect(moved.map(\.place) == ["A2:A5 (раньше B2:B5)"])
        let values = (2...9).map {
            Sample.cell(.value, $0 + 1, 1, oldRow: $0, Sample.number(1), Sample.number(2))
        }
        #expect(lines(values).map(\.place) == ["A3:A10 (раньше A2:A9)"])
        var torn = values
        torn[7].old.row = 20
        #expect(lines(torn).map(\.place) == ["A3:A10"])
        #expect(lines(torn)[0].parts.last?.place == "A10 (раньше A20)")
    }

    @Test func theOtherKinds() {
        #expect(
            lines((1...3).map { Sample.cell(.filled, $0, 1, .empty, Sample.text("да")) })[0].what
                == "Заполнены пустые ячейки: 3")
        let cleared = lines((1...3).map { Sample.cell(.cleared, $0, 1, Sample.text("да"), .empty) })[0]
        #expect(cleared.what == "Очищены ячейки: 3" && cleared.before == "да" && cleared.after == nil)
        let looks = lines((1...3).map { Sample.cell(.format, $0, 1, Sample.number(1), Sample.number(Double($0))) })[0]
        #expect(looks.what == "Изменено оформление, ячеек: 3" && looks.before == nil && looks.group == .formats)
        let frozen = lines(
            (1...3).map {
                Sample.cell(.formulaToValue, $0, 1, Sample.number(Double($0), formula: "B\($0)"), Sample.number(7))
            })
        #expect(frozen.map(\.before) == ["=B1 …и так далее вниз"] && frozen[0].after == "7")
        #expect(frozen[0].what == "Формула заменена числом, ячеек: 3")
    }

    @Test func aNoteForAll() {
        var sheet = Sample.matched("S")
        sheet.cells = (2...5).map { plusOne($0) }
        sheet.rows = [Sample.line(.moved, 9, 2, Sample.number(1))]
        let notes = MarkedSheet.make(
            BookDiff(sheets: [Sample.counted(sheet)]), files: CompareFileNames(old: "a", new: "b"), language: .ru
        ).notes
        let text =
            "Изменена формула, ячеек: 4\nВ ячейках A2:A5\nБыло: =B2 …и так далее вниз\n"
            + "Стало: =B2+1 …и так далее вниз"
        #expect(notes.count == 1 && notes[0].text == text + "\nСтрока переставлена\nРаньше: строка 9")
        #expect(
            notes[0].stretch == MarkedSheet.Stretch(last: CompareAddress(row: 5, column: 1), text: text),
            "the word about the row belongs to the first cell alone")
    }

    /// What does not fit is counted in cells, as the title does.
    @Test func whatIsLeftOutIsCountedInCells() {
        var sheet = Sample.matched("S")
        sheet.cells =
            [Sample.cell(.value, 1, 1, Sample.number(1), Sample.number(2))] + (3...12).map { plusOne($0) }
        let marked = MarkedSheet.make(
            BookDiff(sheets: [Sample.counted(sheet)]), files: CompareFileNames(old: "a", new: "b"), language: .ru,
            limit: 1)
        #expect(marked.rows.last?.cells[2] == "Ещё 10 отличий в список не вошли")
    }

    /// Sheets of random edits: most cells have the edit of the cell above or beside them, and a few have one that is
    /// nearly the same.
    @Test func randomBooks() {
        var random = SeededRandom(state: 20_270_102)
        var folded = 0
        for book in 0..<120 {
            let (height, width) = (Int.random(in: 1...24, using: &random), Int.random(in: 1...8, using: &random))
            let (isAcross, steadiness) = (Bool.random(using: &random), Double.random(in: 0.5...0.97, using: &random))
            var sheet = Sample.matched("S")
            var last: [Int: Choice] = [:]
            for row in 1...height {
                for column in 1...width where Int.random(in: 0...15, using: &random) > 0 {
                    let line = isAcross ? row : column
                    let isSteady = Double.random(in: 0...1, using: &random) < steadiness
                    let choice = last[line].flatMap { isSteady ? $0 : nil } ?? Choice(&random)
                    last[line] = choice
                    sheet.cells.append(choice.cell(row, column))
                }
            }
            folded += check(BookDiff(sheets: [Sample.counted(sheet)]), "random \(book)")
        }
        print("stretches: \(folded) random cells in lines of several")
        #expect(folded > 1_000)
    }

    private struct Choice {
        private static let kinds: [CellDiff.Kind] = [
            .formula, .value, .format, .valueToFormula, .formulaToValue, .filled, .cleared, .recalculated,
        ]
        private static let values = [
            Sample.number(1), Sample.text("1"), Sample.number(1, .percent), Sample.number(1.0000000000000002),
        ]
        let kind: CellDiff.Kind
        let before, after, shift: Int

        init(_ random: inout SeededRandom) {
            kind = Self.kinds[Int.random(in: 0..<Self.kinds.count, using: &random)]
            before = Int.random(in: 0...3, using: &random)
            after = Int.random(in: 0...3, using: &random)
            shift = Int.random(in: 0...5, using: &random) / 5
        }

        private static func formula(_ number: Int, _ address: CompareAddress) -> CompareCell {
            let next = CompareAddress(row: address.row, column: address.column + 1).text
            let fixed = "$" + CompareAddress.letters(address.column + 1) + String(address.row)
            let formulas = [next + "*2", "SUM(\(next):\(next))&\"A1\"", fixed + "*2", "B7*2"]
            return Sample.number(Double(address.row), formula: formulas[number])
        }

        func cell(_ row: Int, _ column: Int) -> CellDiff {
            let (old, new) = (
                CompareAddress(row: row + shift, column: column), CompareAddress(row: row, column: column)
            )
            func side(_ number: Int, _ address: CompareAddress, _ formulas: [CellDiff.Kind]) -> CompareCell {
                formulas.contains(kind) ? Self.formula(number, address) : Self.values[number]
            }
            return CellDiff(
                kind: kind, old: old, new: new,
                before: kind == .filled ? .empty : side(before, old, [.formula, .formulaToValue, .recalculated]),
                after: kind == .cleared ? .empty : side(after, new, [.formula, .valueToFormula, .recalculated]))
        }
    }

    /// Books of the fixtures and of the open corpus, each with the next one of its folder: nearly equal ones and quite
    /// different ones. Every fourth pair; with `STRETCH_BOOKS`, which names one more folder, all.
    @Test func realBooks() async throws {
        let roots =
            [Fixtures.root, Fixtures.root.deletingLastPathComponent().appending(path: "Corpus/public")]
            + (ProcessInfo.processInfo.environment["STRETCH_BOOKS"].map { [URL(filePath: $0)] } ?? [])
        let isAll = roots.count > 2
        var (pairs, folded) = (0, 0)
        for root in roots {
            let names = FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String } ?? []
            let books = names.filter { ["xlsx", "xlsm", "xltx"].contains($0.lowercased().suffix(4)) }.sorted()
            for (number, (old, new)) in zip(books, books.dropFirst()).enumerated() where isAll || number % 4 == 0 {
                let (first, second) = (root.appending(path: old), root.appending(path: new))
                let sizes = [first, second].compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
                guard sizes.count == 2, sizes.allSatisfy({ $0 < 400_000 }) else { continue }
                let before = await preflight(first, limits: ReadLimits(), log: QuietLog())
                let after = await preflight(second, limits: ReadLimits(), log: QuietLog())
                var options = BookCompareOptions()
                options.comparesFormats = true
                guard before.context != nil, after.context != nil,
                    let diff = try? await BookCompare.run(old: before, new: after, options: options)
                else { continue }
                pairs += 1
                folded += check(diff, old + " → " + new)
            }
        }
        print("stretches: \(pairs) pairs of books, \(folded) cells in lines of several")
        #expect(pairs > 100 && folded > 100)
    }

    /// One pass: ten times the cells take about ten times the work, which a long list shows by ending at all.
    @Test func aHundredThousandCells() {
        let column = (1...50_000).map { plusOne($0) }
        let board = (1...50_000).map { Sample.cell(.value, $0, 3, Sample.number(Double($0 % 2)), Sample.number(5)) }
        let cells = zip(column, board).flatMap { [$0, $1] }
        let stretches = CompareStretch.all(cells)
        #expect(stretches.count == 50_001 && stretches[0].cells.count == 50_000)
    }
}

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
