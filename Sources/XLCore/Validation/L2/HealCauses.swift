import XLPackage

/// A formula that gives another value than before.
struct HealChange {
    /// Of `HealWorkbook.sheets`; -1: a sheet the workbook does not name.
    let sheet: Int32
    let row, column: Int32
    let source: HealFormulaSource
}

/// Why a formula gave another value: it asks for the time, for chance or for another workbook, or it refers to a cell
/// that changed for such a reason. Whatever is not found here stays a difference; only the words of the formulas are
/// read, no function is calculated.
struct HealCauses {
    /// Stands for the text of a data table.
    static let anything = Array("\u{1}".utf8)

    struct Table {
        let name: String
        let sheet: Int
        let area: CellArea
    }

    enum Answer { case explained, unexplained, undecided }

    private struct Corner {
        var row: Int?
        var column: Int?
        var isRowFixed = false
        var isColumnFixed = false
    }
    private struct Reference {
        /// nil: of the sheet of the formula.
        var sheets: ClosedRange<Int>?
        var first: Corner
        var last: Corner
    }
    private struct Formula {
        /// By itself, or through a name.
        var isMoving = false
        /// Any cell that changed is a reason.
        var refersToAnything = false
        var references: [Reference] = []
    }

    /// Excel calculates them every time (ECMA-376 Part 1, 18.17.7, and the list of volatile functions), or they ask
    /// something outside the workbook.
    private static let moving: Set<String> = [
        "NOW", "TODAY", "RAND", "RANDBETWEEN", "RANDARRAY", "OFFSET", "INDIRECT", "CELL", "INFO", "RTD", "WEBSERVICE",
        "STOCKHISTORY", "IMAGE", "PY", "COPILOT", "TRANSLATE", "DETECTLANGUAGE", "SQL.REQUEST", "CALL", "CUBEKPIMEMBER",
        "CUBEMEMBER", "CUBEMEMBERPROPERTY", "CUBERANKEDMEMBER", "CUBESET", "CUBESETCOUNT", "CUBEVALUE",
    ]
    /// Steps over rows of cells that changed. No workbook of a person comes near.
    private static let workLimit = 200_000_000
    private static let passLimit = 100

    private let titles: [String: Int]
    private let tables: [String: Table]
    private var names: [String: Formula] = [:]
    private var work = 0

    init(_ workbook: HealWorkbook, tables: [Table]) {
        titles = Dictionary(
            workbook.sheets.enumerated().map { (L2Fold.of($1.title), $0) }, uniquingKeysWith: { first, _ in first })
        self.tables = Dictionary(tables.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        // a name may stand on other names
        var bodies: [String: (body: String, scope: Int?)] = [:]
        for name in workbook.names { bodies[Self.key(L2Fold.of(name.name), name.scope)] = (name.body, name.scope) }
        for key in bodies.keys {
            var open: Set<String> = []
            _ = name(key, bodies, &open)
        }
    }

    private static func key(_ name: String, _ scope: Int?) -> String { "\(scope ?? -1):\(name)" }

    private mutating func name(
        _ key: String, _ bodies: [String: (body: String, scope: Int?)], _ open: inout Set<String>
    ) -> Formula? {
        if let known = names[key] { return known }
        guard let (body, scope) = bodies[key], open.count < 64, open.insert(key).inserted else { return nil }
        var called: [String] = []
        var formula = read(body) { called.append($0) }
        for word in called {
            for scope in [scope, nil] {
                guard let inner = name(Self.key(word, scope), bodies, &open) else { continue }
                Self.add(inner, to: &formula)
                break
            }
        }
        open.remove(key)
        // a relative reference of a name counts from the cell that says the name: any row, any column
        for index in formula.references.indices {
            for end in [\Reference.first, \Reference.last] {
                if !formula.references[index][keyPath: end].isRowFixed {
                    formula.references[index][keyPath: end].row = nil
                }
                if !formula.references[index][keyPath: end].isColumnFixed {
                    formula.references[index][keyPath: end].column = nil
                }
            }
        }
        names[key] = formula
        return formula
    }

    private static func add(_ inner: Formula, to formula: inout Formula) {
        if inner.isMoving { formula.isMoving = true }
        if inner.refersToAnything { formula.refersToAnything = true }
        // more than this many would only cost time
        formula.references += inner.references.prefix(max(0, 10_000 - formula.references.count))
    }

    // MARK: the words of a formula

    private func read(_ text: String, name: (String) -> Void) -> Formula {
        var formula = Formula()
        let bytes = Array(text.utf8)
        func word(_ token: FormulaToken) -> String { String(decoding: bytes[token.range], as: UTF8.self) }
        let tokens = FormulaLexer.tokens(of: text).filter { $0.kind != .whitespace }
        var sheets: ClosedRange<Int>?
        // a sheet nobody knows: what stands after it is no cell of this workbook
        var isLost = false
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            switch token.kind {
            case .externalIndex:
                if word(token) != "0" { formula.isMoving = true }
            case .externalPath: formula.isMoving = true
            case .sheetName(let isQuoted):
                var title = word(token)
                if isQuoted { title = title.replacing("''", with: "'") }
                if let number = titles[L2Fold.of(title)] {
                    let isSecond = index > 1 && word(tokens[index - 1]) == ":" && Self.isSheet(tokens[index - 2])
                    sheets =
                        isSecond
                        ? sheets.map { min($0.lowerBound, number)...max($0.upperBound, number) } : number...number
                } else {
                    isLost = !title.isEmpty
                }
                index += 1
                continue
            case .function:
                var function = word(token).uppercased()
                for prefix in ["_XLFN.", "_XLWS.", "_XLUDF.", "_XLL."] where function.hasPrefix(prefix) {
                    function.removeFirst(prefix.count)
                }
                if Self.moving.contains(function) { formula.isMoving = true }
                // a function of the person, `LAMBDA` under a name
                name(L2Fold.of(function))
            case .tableName: refer(toTable: word(token), &formula)
            case .definedName:
                name(L2Fold.of(word(token)))
                refer(toTable: word(token), &formula)
            case .reference:
                guard !isLost, let first = Self.corner(bytes[token.range]) else { break }
                var reference = Reference(sheets: sheets, first: first, last: first)
                if index + 2 < tokens.count, word(tokens[index + 1]) == ":", tokens[index + 2].kind == .reference,
                    let last = Self.corner(bytes[tokens[index + 2].range])
                {
                    reference.last = last
                    index += 2
                }
                if index + 1 < tokens.count, tokens[index + 1].kind == .op, word(tokens[index + 1]) == "#" {
                    // as far as the array goes
                    reference.last = Corner(
                        row: XMLCellAddress.maxRow, column: XMLCellAddress.maxColumn, isRowFixed: true,
                        isColumnFixed: true)
                }
                formula.references.append(reference)
            default: break
            }
            // the sheet holds for the one thing behind the `!`
            if token.kind != .syntax && token.kind != .op { (sheets, isLost) = (nil, false) }
            index += 1
        }
        return formula
    }

    private static func isSheet(_ token: FormulaToken) -> Bool {
        if case .sheetName = token.kind { true } else { false }
    }

    private func refer(toTable name: String, _ formula: inout Formula) {
        guard let table = tables[L2Fold.of(name)] else { return }
        func corner(_ row: Int, _ column: Int) -> Corner {
            Corner(row: row, column: column, isRowFixed: true, isColumnFixed: true)
        }
        formula.references.append(
            Reference(
                sheets: table.sheet...table.sheet, first: corner(table.area.firstRow, table.area.firstColumn),
                last: corner(table.area.lastRow, table.area.lastColumn)))
    }

    /// `$A$1`, `B`, `3`
    private static func corner(_ text: ArraySlice<UInt8>) -> Corner? {
        var corner = Corner()
        var rest = text
        func takesDollar() -> Bool {
            guard rest.first == UInt8(ascii: "$") else { return false }
            rest = rest.dropFirst()
            return true
        }
        var isFixed = takesDollar()
        let letters = rest.prefix { 65...90 ~= $0 & 0xDF }
        guard letters.count <= 3 else { return nil }
        if !letters.isEmpty {
            corner.column = letters.reduce(0) { $0 * 26 + Int($1 & 0xDF) - 64 }
            corner.isColumnFixed = isFixed
            rest = rest.dropFirst(letters.count)
            isFixed = takesDollar()
        }
        guard rest.count <= 7, rest.allSatisfy({ 48...57 ~= $0 }) else { return nil }
        if !rest.isEmpty {
            corner.row = rest.reduce(0) { $0 * 10 + Int($1) - 48 }
            corner.isRowFixed = isFixed
        }
        return corner.row == nil && corner.column == nil ? nil : corner
    }

    // MARK: the answer

    /// `changes` in any order; the answers are in the same one.
    mutating func explain(_ changes: [HealChange], _ texts: HealFormulaTexts) -> [Answer] {
        let order = changes.indices.sorted {
            (changes[$0].sheet, changes[$0].row, changes[$0].column)
                < (changes[$1].sheet, changes[$1].row, changes[$1].column)
        }
        var formulas = [Int32: [Int?: Formula]]()
        func formula(_ change: HealChange) -> Formula {
            let scope = change.sheet < 0 ? nil : Int(change.sheet)
            if let known = formulas[change.source.text]?[scope] { return known }
            let text = texts.texts[Int(change.source.text)]
            var formula = Formula()
            if text == Self.anything {
                formula.refersToAnything = true
            } else {
                var called: [String] = []
                formula = read(String(decoding: text, as: UTF8.self)) { called.append($0) }
                for word in called {
                    guard let inner = names[Self.key(word, scope)] ?? names[Self.key(word, nil)] else { continue }
                    Self.add(inner, to: &formula)
                }
            }
            formulas[change.source.text, default: [:]][scope] = formula
            return formula
        }

        let spread = Spread(changes, order)
        for place in order.indices where formula(changes[order[place]]).isMoving { spread.accept(place) }
        // a sum of sums is reached step by step; most chains go down or up a sheet
        var pass = 0
        while spread.goesOn, pass < Self.passLimit {
            let before = spread.explained
            let places = pass % 2 == 0 ? Array(order.indices) : order.indices.reversed()
            for place in places where !spread.isExplained[place] && spread.steps < Self.workLimit {
                let change = changes[order[place]]
                let formula = formula(change)
                if formula.refersToAnything || formula.references.contains(where: { spread.meets($0, change) }) {
                    spread.accept(place)
                }
            }
            pass += 1
            // whoever is left refers to nobody explained
            if spread.explained == before { break }
        }
        let isDecided = pass < Self.passLimit && spread.steps < Self.workLimit
        var answers = [Answer](repeating: isDecided ? .unexplained : .undecided, count: changes.count)
        for place in order.indices where spread.isExplained[place] { answers[order[place]] = .explained }
        return answers
    }

    /// The cells that changed, by sheet and row, and which of them have a reason by now.
    private final class Spread {
        private struct Line {
            let row: Int32
            let cells: Range<Int>
            var explained = 0
        }
        private let changes: [HealChange]
        private let order: [Int]
        private var lines: [Int32: [Line]] = [:]
        private(set) var isExplained: [Bool]
        private(set) var explained = 0
        private(set) var steps = 0

        init(_ changes: [HealChange], _ order: [Int]) {
            self.changes = changes
            self.order = order
            isExplained = [Bool](repeating: false, count: order.count)
            var start = 0
            while start < order.count {
                let first = changes[order[start]]
                var end = start + 1
                while end < order.count, changes[order[end]].sheet == first.sheet, changes[order[end]].row == first.row
                {
                    end += 1
                }
                lines[first.sheet, default: []].append(Line(row: first.row, cells: start..<end))
                start = end
            }
        }

        var goesOn: Bool { explained > 0 && explained < order.count && steps < HealCauses.workLimit }

        func accept(_ place: Int) {
            isExplained[place] = true
            explained += 1
            let change = changes[order[place]]
            guard let own = lines[change.sheet] else { return }
            let line = HealCauses.first(own.count) { own[$0].row >= change.row }
            lines[change.sheet]?[line].explained += 1
        }

        /// Whether the formula of `change` refers here to a cell that has a reason.
        func meets(_ reference: Reference, _ change: HealChange) -> Bool {
            let (rows, columns) = (XMLCellAddress.maxRow, XMLCellAddress.maxColumn)
            let (first, last, source) = (reference.first, reference.last, change.source)
            let row = [
                Self.shift(first.row, first.isRowFixed, source.rows, rows, 1),
                Self.shift(last.row, last.isRowFixed, source.rows, rows, rows),
            ].sorted()
            let column = [
                Self.shift(first.column, first.isColumnFixed, source.columns, columns, 1),
                Self.shift(last.column, last.isColumnFixed, source.columns, columns, columns),
            ].sorted()
            let sheets =
                reference.sheets.map { Int32($0.lowerBound)...Int32($0.upperBound) } ?? change.sheet...change.sheet
            for sheet in sheets {
                guard let own = lines[sheet] else { continue }
                var line = HealCauses.first(own.count) { Int(own[$0].row) >= row[0] }
                while line < own.count, Int(own[line].row) <= row[1] {
                    steps += 1
                    if own[line].explained > 0 {
                        for place in own[line].cells where isExplained[place] {
                            steps += 1
                            if column[0]...column[1] ~= Int(changes[order[place]].column) { return true }
                        }
                    }
                    line += 1
                }
            }
            return false
        }

        private static func shift(_ value: Int?, _ isFixed: Bool, _ offset: Int32, _ all: Int, _ edge: Int) -> Int {
            guard let value else { return edge }
            guard !isFixed else { return value }
            // off the edge a reference goes on at the other one
            return (value - 1 + Int(offset) + all) % all + 1
        }
    }

    /// The first index `isPast` holds for, by halves.
    private static func first(_ count: Int, _ isPast: (Int) -> Bool) -> Int {
        var (low, high) = (0, count)
        while low < high {
            let middle = (low + high) / 2
            if isPast(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
