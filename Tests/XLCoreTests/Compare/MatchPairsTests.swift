// Pairs of tables with known edits, and the score of what the comparison finds in them. After the trial engine of
// 28.12.2026: formulas are written anew for the new layout, not moved by the engine that is being tested.
@testable import XLCore

/// The same numbers at every run.
struct PairRandom: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0x2545_F491_4F6C_DD1D ^ 0x9E37_79B9 }

    mutating func next() -> UInt64 {
        state = MatchHash.mix(state)
        return state
    }

    mutating func number(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }

    mutating func pick<T>(_ list: [T], or other: T) -> T { list.randomElement(using: &self) ?? other }
}

/// A sheet of a test: cells by their places.
struct TestSheet {
    enum Value: Hashable {
        case number(Double)
        case text(String)
        case boolean(Bool)
    }

    struct Cell: Hashable {
        var value: Value?
        var formula: String?
    }

    struct Place: Hashable, Comparable {
        var row: Int
        var column: Int

        static func < (a: Place, b: Place) -> Bool { (a.row, a.column) < (b.row, b.column) }
    }

    var cells: [Place: Cell] = [:]

    subscript(_ row: Int, _ column: Int) -> Value? {
        get { cells[Place(row: row, column: column)]?.value }
        set { cells[Place(row: row, column: column)] = newValue.map { Cell(value: $0, formula: nil) } }
    }

    mutating func set(_ row: Int, _ column: Int, _ value: Value?, formula: String) {
        cells[Place(row: row, column: column)] = Cell(value: value, formula: formula)
    }

    func grid(_ name: String = "Лист1", id: Int = 1, pool: ComparePool) -> SheetGrid {
        var grid = SheetGrid(name: name, sheetID: id, state: .visible)
        for (place, cell) in cells.sorted(by: { $0.key < $1.key }) {
            let value: GridValue
            switch cell.value {
            case nil: value = .empty
            case .number(let number): value = .number(number)
            case .text(let text): value = .text(pool.number(text))
            case .boolean(let flag): value = .boolean(flag)
            }
            grid.cells.append(
                GridCell(
                    row: Int32(place.row), column: Int32(place.column), value: value,
                    formula: cell.formula.map(pool.number) ?? -1))
        }
        return grid
    }

    /// The values of a row as one text: equal rows may stand for each other.
    func words(_ row: Int, _ columns: [Int]) -> String {
        columns.compactMap { column in
            self[row, column].map { "\(column)=\($0)" }
        }.joined(separator: "|")
    }
}

/// How often each finding was expected or made.
struct PairScore {
    var expected = 0
    var missed = 0
    var extra = 0
    var pairs = 0
    var clean = 0
    var notes: [String] = []

    mutating func add(_ name: String, expected: [String], found: [String]) {
        var counts: [String: Int] = [:]
        for item in expected { counts[item, default: 0] += 1 }
        for item in found { counts[item, default: 0] -= 1 }
        let missed = counts.values.reduce(0) { $0 + max(0, $1) }
        let extra = counts.values.reduce(0) { $0 + max(0, -$1) }
        self.expected += expected.count
        self.missed += missed
        self.extra += extra
        pairs += 1
        if missed + extra == 0 {
            clean += 1
        } else {
            let worst = counts.filter { $0.value != 0 }.sorted { $0.key < $1.key }.prefix(6)
            notes.append(
                "\(name): " + worst.map { "\($0.value > 0 ? "missed" : "extra") \($0.key)" }.joined(separator: " ; "))
        }
    }

    static func + (a: PairScore, b: PairScore) -> PairScore {
        PairScore(
            expected: a.expected + b.expected, missed: a.missed + b.missed, extra: a.extra + b.extra,
            pairs: a.pairs + b.pairs, clean: a.clean + b.clean, notes: a.notes + b.notes)
    }
}

enum PairScenario: String, CaseIterable {
    case edits, inserted, removed, sorted, column, formulaToNumber, duplicates, everything, nothing

    private static let nouns = [
        "кабель", "труба", "щит", "короб", "лоток", "муфта", "анкер", "профиль", "плита", "блок", "клапан", "насос",
        "датчик", "реле", "шкаф", "кран", "фланец", "болт", "гайка", "лист",
    ]
    private static let adjectives = [
        "медный", "стальной", "гибкий", "малый", "большой", "белый", "серый", "усиленный", "наружный", "скрытый",
    ]
    private static let headings = [
        "code": "Код", "name": "Наименование", "unit": "Ед.", "quantity": "Кол-во", "price": "Цена", "sum": "Сумма",
        "note": "Примечание",
    ]

    private struct Row {
        var id: Int
        var code: String
        var name: String
        var unit: String
        var quantity: Double
        var price: Double
        /// Typed over the formula.
        var typed: Double?
        var hasNote = false

        func value(_ column: String) -> TestSheet.Value {
            switch column {
            case "code": return .text(code)
            case "name": return .text(name)
            case "unit": return .text(unit)
            case "quantity": return .number(quantity)
            case "price": return .number(price)
            default: return .text("ок")
            }
        }
    }

    private static func row(_ id: Int, _ random: inout PairRandom, isPlain: Bool) -> Row {
        var name = random.pick(nouns, or: "") + " " + random.pick(adjectives, or: "")
        if !isPlain { name += " \(random.number(10...99))х\(random.number(1...40))" }
        return Row(
            id: id, code: "А-\(1000 + id * 7)", name: name, unit: random.pick(["шт", "м", "кг"], or: ""),
            quantity: Double(random.number(1...400)), price: Double(random.number(1000...900_000)) / 100)
    }

    private static func sheet(_ rows: [Row], _ columns: [String], titles: Int) -> TestSheet {
        var sheet = TestSheet()
        for title in 1...titles { sheet[title, 1] = .text("Ведомость \(title)") }
        let heading = titles + 1
        func place(_ name: String) -> Int { (columns.firstIndex(of: name) ?? 0) + 1 }
        func letters(_ name: String) -> String { CompareAddress.letters(place(name)) }
        for (index, column) in columns.enumerated() { sheet[heading, index + 1] = .text(headings[column] ?? "") }
        var total = 0.0
        for (index, row) in rows.enumerated() {
            let number = heading + 1 + index
            for (place, column) in columns.enumerated() {
                guard column == "sum" else {
                    sheet[number, place + 1] = row.value(column)
                    continue
                }
                let sum = row.typed ?? row.quantity * row.price
                total += sum
                if row.typed != nil {
                    sheet[number, place + 1] = .number(sum)
                } else {
                    sheet.set(
                        number, place + 1, .number(sum),
                        formula: "\(letters("quantity"))\(number)*\(letters("price"))\(number)")
                }
            }
        }
        let end = heading + rows.count
        sheet[end + 1, place("name")] = .text("Итого")
        sheet.set(
            end + 1, place("sum"), .number(total),
            formula: "SUM(\(letters("sum"))\(heading + 1):\(letters("sum"))\(end))")
        return sheet
    }

    /// The two sheets, and what the comparison has to say about them; `found` reads its answer in the same words.
    struct Pair {
        var old: TestSheet
        var new: TestSheet
        var expected: [String]
        var columnsOld: [String]
        var columnsNew: [String]
        var titles: Int
        var lastOld: Int
        var lastNew: Int

        private func words(_ sheet: TestSheet, _ row: Int, _ columns: [String], from: Int, to last: Int) -> String {
            guard row > from, row <= last else { return "service \(row)" }
            return sheet.words(
                row, columns.indices.filter { columns[$0] != "sum" && columns[$0] != "note" }.map { $0 + 1 }
            )
            .split(separator: "|").map { $0.drop { $0 != "=" } }.joined(separator: "|")
        }

        func oldWords(_ row: Int) -> String { words(old, row, columnsOld, from: 2, to: lastOld) }
        func newWords(_ row: Int) -> String { words(new, row, columnsNew, from: titles + 1, to: lastNew) }

        func found(_ diff: SheetDiff) -> [String] {
            var found: [String] = []
            for line in diff.rows {
                if line.kind == .removed, let row = line.old { found.append("removed " + oldWords(row)) }
                if line.kind == .added, let row = line.new { found.append("added " + newWords(row)) }
            }
            for cell in diff.cells where cell.kind != .recalculated {
                found.append(
                    "edit \(oldWords(cell.old.row)) > \(newWords(cell.new.row)) @ \(columnsOld[cell.old.column - 1])")
            }
            for line in diff.columns where line.kind != .moved {
                if let column = line.new { found.append("column " + columnsNew[column - 1]) }
                if line.kind == .removed, let column = line.old { found.append("no column " + columnsOld[column - 1]) }
            }
            return found
        }
    }

    func pair(_ seed: Int, rows count: Int = 120) -> Pair {
        var random = PairRandom(seed &* 31 &+ (Self.allCases.firstIndex(of: self) ?? 0))
        let isPlain = self == .duplicates
        let before = (0..<count).map { Self.row($0, &random, isPlain: isPlain) }
        let columns = ["code", "name", "unit", "quantity", "price", "sum"].filter { !isPlain || $0 != "code" }
        var columnsNew = columns
        var after = before
        var removed: Set<Int> = []
        var edits: [(id: Int, column: String)] = []
        var added: [Int] = []
        if [.removed, .duplicates, .everything].contains(self) {
            removed = Set((0..<count).shuffled(using: &random).prefix(4))
            after.removeAll { removed.contains($0.id) }
        }
        if [.sorted, .everything].contains(self) {
            after.sort { ($0.price, $0.id) < ($1.price, $1.id) }
        }
        if [.edits, .sorted, .formulaToNumber, .duplicates, .everything].contains(self) {
            for index in after.indices.shuffled(using: &random).prefix(6) {
                let id = after[index].id
                if self == .formulaToNumber {
                    let value = (after[index].quantity * after[index].price * 100).rounded() / 100
                    after[index].typed = value + random.pick([0, 0, 100], or: 0)
                    edits.append((id, "sum"))
                    continue
                }
                let column = random.pick(["quantity", "price", "name"], or: "name")
                switch column {
                case "quantity": after[index].quantity += Double(random.number(1...9))
                case "price":
                    after[index].price = ((after[index].price + Double(random.number(1...9))) * 100).rounded() / 100
                default: after[index].name += " новый"
                }
                edits.append((id, column))
            }
        }
        if [.inserted, .duplicates, .everything].contains(self) {
            for number in 0..<4 {
                var row = Self.row(1, &random, isPlain: isPlain)
                row.id = 1_000_000 + number
                row.code = "Н-\(number)"
                after.insert(row, at: random.number(0...after.count))
                added.append(row.id)
            }
        }
        if [.column, .everything].contains(self) { columnsNew.insert("note", at: 3) }
        let titles = self == .everything ? 3 : 1
        var pair = Pair(
            old: Self.sheet(before, columns, titles: 1), new: Self.sheet(after, columnsNew, titles: titles),
            expected: [], columnsOld: columns, columnsNew: columnsNew, titles: titles, lastOld: 2 + before.count,
            lastNew: titles + 1 + after.count)
        var rowOfOld: [Int: Int] = [:]
        var rowOfNew: [Int: Int] = [:]
        for (index, row) in before.enumerated() { rowOfOld[row.id] = index + 3 }
        for (index, row) in after.enumerated() { rowOfNew[row.id] = index + titles + 2 }
        for id in removed.sorted() { pair.expected.append("removed " + pair.oldWords(rowOfOld[id] ?? 0)) }
        for id in added { pair.expected.append("added " + pair.newWords(rowOfNew[id] ?? 0)) }
        for edit in edits {
            pair.expected.append(
                "edit \(pair.oldWords(rowOfOld[edit.id] ?? 0)) > \(pair.newWords(rowOfNew[edit.id] ?? 0)) "
                    + "@ \(edit.column)")
        }
        if columnsNew.count > columns.count { pair.expected.append("column note") }
        for title in stride(from: 2, through: titles, by: 1) { pair.expected.append("added service \(title)") }
        return pair
    }
}

/// Values of real books with edits made by a script outside the repository: one text file, read only when it is given.
struct RealPairs {
    struct Variant {
        var mode: String
        var new: TestSheet
        var expected: [String]
    }

    struct Sheet {
        var name: String
        var old: TestSheet
        var columns: [Int]
        var variants: [Variant] = []
    }

    /// `S name`, `a row column value`, `V mode`, `r new old` (a copied row), `c new column value`, `D old`, `I new`,
    /// `X new old column`. Fields are parted by tabs; a value starts with `n`, `s` or `b`.
    static func read(_ text: String, each: (Sheet) -> Void) {
        var sheet: Sheet?
        var rows: [Int: [(Int, TestSheet.Value)]] = [:]
        var pending: [(kind: Character, a: Int, b: Int, c: Int)] = []
        func finishVariant() {
            guard var done = sheet, let last = done.variants.indices.last else { return }
            let new = done.variants[last].new
            for item in pending {
                switch item.kind {
                case "D": done.variants[last].expected.append("removed " + done.old.words(item.a, done.columns))
                case "I": done.variants[last].expected.append("added " + new.words(item.a, done.columns))
                default:
                    done.variants[last].expected.append(
                        "edit \(words(done.old[item.b, item.c])) > \(words(new[item.a, item.c]))")
                }
            }
            pending = []
            sheet = done
        }
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            func number(_ index: Int) -> Int { index < fields.count ? Int(fields[index]) ?? 0 : 0 }
            switch fields[0] {
            case "S":
                finishVariant()
                if let sheet { each(sheet) }
                sheet = Sheet(name: String(fields[1]), old: TestSheet(), columns: [])
                rows = [:]
            case "a":
                let value = value(fields[3])
                sheet?.old[number(1), number(2)] = value
                rows[number(1), default: []].append((number(2), value))
                if sheet?.columns.contains(number(2)) == false { sheet?.columns.append(number(2)) }
            case "V":
                finishVariant()
                sheet?.columns.sort()
                sheet?.variants.append(Variant(mode: String(fields[1]), new: TestSheet(), expected: []))
            case "r", "c":
                guard let last = sheet?.variants.indices.last else { continue }
                if fields[0] == "c" {
                    sheet?.variants[last].new[number(1), number(2)] = value(fields[3])
                } else {
                    for (column, value) in rows[number(2)] ?? [] {
                        sheet?.variants[last].new[number(1), column] = value
                    }
                }
            case "D", "I", "X": pending.append((fields[0].first ?? "D", number(1), number(2), number(3)))
            default: break
            }
        }
        finishVariant()
        if let sheet { each(sheet) }
    }

    private static func value(_ field: Substring) -> TestSheet.Value {
        let rest = field.dropFirst()
        switch field.first {
        case "n": return .number(Double(rest) ?? 0)
        case "b": return .boolean(rest == "1")
        default: return .text(String(rest))
        }
    }

    private static func words(_ value: TestSheet.Value?) -> String { value.map { "\($0)" } ?? "-" }

    static func found(_ diff: SheetDiff, _ sheet: Sheet, _ variant: Variant) -> [String] {
        var found: [String] = []
        for line in diff.rows {
            if line.kind == .removed, let row = line.old {
                found.append("removed " + sheet.old.words(row, sheet.columns))
            }
            if line.kind == .added, let row = line.new {
                found.append("added " + variant.new.words(row, sheet.columns))
            }
        }
        for cell in diff.cells {
            found.append(
                "edit \(words(sheet.old[cell.old.row, cell.old.column])) > "
                    + words(variant.new[cell.new.row, cell.new.column]))
        }
        for line in diff.columns where line.kind != .moved { found.append("column \(line.kind)") }
        return found
    }
}
