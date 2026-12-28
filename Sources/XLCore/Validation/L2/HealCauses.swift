import XLPackage

/// A formula that gives another value than before.
struct HealChange {
    /// Of `HealWorkbook.sheets`; -1: a sheet the workbook does not name.
    let sheet: Int32
    let row, column: Int32
    let source: HealFormulaSource
    /// It shows an error now.
    var isError = false
    /// What to say if there is no reason.
    var kind = HealDifference.Kind.result
}

/// Why a formula gave another value: it asks for the time or for chance, it asks something outside the workbook, the
/// saved values of another workbook are others, or it refers to a cell that changed for such a reason. The reason has
/// to be in the pair itself: a formula that could have changed is not one that had to. Whatever is not found here stays
/// a difference; only the words of the formulas are read, no function is calculated.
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
        /// Of a name: a relative one is written as `A1` says it.
        var isOfName = false
    }
    /// The cell a formula stands in.
    private struct Origin {
        var sheet: Int32
        var row: Int32 = 1
        var column: Int32 = 1
        /// From the cell that has the text.
        var rows: Int32 = 0
        var columns: Int32 = 0
    }
    private struct Formula {
        /// By itself, or through a name.
        var isMoving = false
        /// What it asks may be out of reach.
        var asksOutside = false
        /// The address is calculated: any cell that changed for a reason is one.
        var refersToAnything = false
        /// More than cells side by side: which cell comes first nobody knows.
        var isCalculated = false
        var references: [Reference] = []
    }

    /// The answer is another one every time, and no cell is to blame (ECMA-376 Part 1, 18.17.7).
    private static let moving: Set<String> = [
        "NOW", "TODAY", "RAND", "RANDBETWEEN", "RANDARRAY", "CELL", "INFO",
    ]
    /// They ask something outside the workbook: only these may have an error for an answer all of a sudden.
    private static let outside: Set<String> = [
        "RTD", "WEBSERVICE", "STOCKHISTORY", "IMAGE", "PY", "COPILOT", "TRANSLATE", "DETECTLANGUAGE", "SQL.REQUEST",
        "CALL", "CUBEKPIMEMBER", "CUBEMEMBER", "CUBEMEMBERPROPERTY", "CUBERANKEDMEMBER", "CUBESET", "CUBESETCOUNT",
        "CUBEVALUE",
    ]
    /// Excel calculates them every time too, but what they give is in cells.
    private static let addressing: Set<String> = ["OFFSET", "INDIRECT"]
    /// Steps over rows of cells that changed. No workbook of a person comes near.
    private static let workLimit = 200_000_000
    private static let passLimit = 100
    /// Changes between two signs of life.
    private static let tickEvery = 4_096

    private let titles: [String: Int]
    private let tables: [String: Table]
    /// Links with other saved values, by their number in formulas.
    private let links: Set<Int>
    private var names: [String: Formula] = [:]
    private var spread = Spread([], [])

    init(_ workbook: HealWorkbook, tables: [Table], links: Set<Int>) {
        self.links = links
        titles = Dictionary(
            workbook.sheets.enumerated().map { (L2Fold.of($1.title), $0) }, uniquingKeysWith: { first, _ in first })
        self.tables = Dictionary(tables.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        // a name may stand on other names
        var bodies: [String: (body: String, scope: Int?)] = [:]
        for name in workbook.names { bodies[Self.key(L2Fold.of(name.name), name.scope)] = (name.body, name.scope) }
        for key in bodies.keys.sorted() {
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
        var called: [(word: String, sheet: Int?)] = []
        var formula = read(body) { called.append(($0, $1)) }
        for (word, sheet) in called {
            for scope in [sheet ?? scope, nil] {
                guard let inner = name(Self.key(word, scope), bodies, &open) else { continue }
                Self.add(inner, to: &formula)
                break
            }
        }
        open.remove(key)
        for index in formula.references.indices { formula.references[index].isOfName = true }
        names[key] = formula
        return formula
    }

    private static func add(_ inner: Formula, to formula: inout Formula) {
        if inner.isMoving { formula.isMoving = true }
        if inner.asksOutside { formula.asksOutside = true }
        if inner.refersToAnything { formula.refersToAnything = true }
        if inner.isCalculated { formula.isCalculated = true }
        // more than this many would only cost time
        formula.references += inner.references.prefix(max(0, 10_000 - formula.references.count))
    }

    // MARK: the words of a formula

    /// `name`: with the sheet it is said to be of.
    private func read(_ text: String, name: (String, Int?) -> Void) -> Formula {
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
                // Excel shows what is saved of the other workbook
                guard word(token) != "0" else { break }
                if token.range.count <= 9, let number = Int(word(token)), links.contains(number) {
                    formula.isMoving = true
                }
                isLost = true
                index += 1
                continue
            case .externalPath:
                isLost = true
                index += 1
                continue
            case .sheetName(let isQuoted):
                var title = word(token)
                if isQuoted { title = title.replacing("''", with: "'") }
                if let number = titles[L2Fold.of(title)] {
                    let isSecond = index > 1 && word(tokens[index - 1]) == ":" && Self.isSheet(tokens[index - 2])
                    sheets =
                        isSecond
                        ? sheets.map { min($0.lowerBound, number)...max($0.upperBound, number) } : number...number
                } else {
                    isLost = isLost || !title.isEmpty
                }
                index += 1
                continue
            case .function:
                var function = word(token).uppercased()
                for prefix in ["_XLFN.", "_XLWS.", "_XLUDF.", "_XLL."] where function.hasPrefix(prefix) {
                    function.removeFirst(prefix.count)
                }
                if Self.moving.contains(function) { formula.isMoving = true }
                if Self.outside.contains(function) { (formula.isMoving, formula.asksOutside) = (true, true) }
                formula.isCalculated = true
                if Self.addressing.contains(function) {
                    if function == "INDIRECT", let text = Self.address(tokens[(index + 1)...], bytes) {
                        // cells it names do not move with the formula
                        for var reference in read(text, name: name).references {
                            (reference.first.isRowFixed, reference.first.isColumnFixed) = (true, true)
                            (reference.last.isRowFixed, reference.last.isColumnFixed) = (true, true)
                            formula.references.append(reference)
                        }
                    } else if function == "OFFSET", let sheet = sheet(tokens[(index + 1)...], bytes) {
                        // from there it may go anywhere, but never to another sheet
                        formula.references.append(Reference(sheets: sheet.number, first: Corner(), last: Corner()))
                    } else {
                        formula.refersToAnything = true
                    }
                }
                // a function of the person, `LAMBDA` under a name
                name(L2Fold.of(function), sheets?.lowerBound)
            case .tableName: refer(toTable: word(token), &formula)
            case .definedName:
                // one of another workbook is none of ours
                if isLost { break }
                name(L2Fold.of(word(token)), sheets?.lowerBound)
                refer(toTable: word(token), &formula)
            case .reference:
                guard let first = Self.corner(bytes[token.range]) else { break }
                var reference = Reference(sheets: sheets, first: first, last: first)
                if index + 2 < tokens.count, word(tokens[index + 1]) == ":", tokens[index + 2].kind == .reference,
                    let last = Self.corner(bytes[tokens[index + 2].range])
                {
                    reference.last = last
                    index += 2
                }
                if !isLost { formula.references.append(reference) }
            default: break
            }
            // the sheet holds for the one thing behind the `!`
            if token.kind != .syntax && token.kind != .op { (sheets, isLost) = (nil, false) }
            index += 1
        }
        return formula
    }

    /// `INDIRECT("A2")`: the text, if it is written out and nothing says that it is `R2C1`.
    private static func address(_ tokens: ArraySlice<FormulaToken>, _ bytes: [UInt8]) -> String? {
        func word(_ token: FormulaToken) -> String { String(decoding: bytes[token.range], as: UTF8.self) }
        guard let open = tokens.first, word(open) == "(" else { return nil }
        var rest = tokens.dropFirst()
        let text = rest.prefix { $0.kind == .string || word($0) == "\"" }
        guard text.contains(where: { $0.kind == .string }) else { return nil }
        rest = rest.dropFirst(text.count)
        if let comma = rest.first, word(comma) == "," {
            guard let kind = rest.dropFirst().first, ["TRUE", "1"].contains(word(kind).uppercased()) else { return nil }
            rest = rest.dropFirst(2)
        }
        guard let end = rest.first, word(end) == ")" else { return nil }
        return text.filter { $0.kind == .string }.map(word).joined().replacing("\"\"", with: "\"")
    }

    /// The sheet of the cell `OFFSET` starts from, if that is written out; no number: the one of the formula.
    private func sheet(_ tokens: ArraySlice<FormulaToken>, _ bytes: [UInt8]) -> (number: ClosedRange<Int>?, Void)? {
        func word(_ token: FormulaToken) -> String { String(decoding: bytes[token.range], as: UTF8.self) }
        guard let open = tokens.first, word(open) == "(" else { return nil }
        var number: ClosedRange<Int>?
        for token in tokens.dropFirst() {
            switch token.kind {
            case .sheetName(let isQuoted):
                let title = isQuoted ? word(token).replacing("''", with: "'") : word(token)
                guard number == nil, let own = titles[L2Fold.of(title)] else { return nil }
                number = own...own
            case .syntax, .op:
                guard ["'", "!"].contains(word(token)) else { return nil }
            case .reference: return (number, ())
            default: return nil
            }
        }
        return nil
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
    mutating func explain(
        _ changes: [HealChange], _ texts: HealFormulaTexts, _ tick: () -> Void = {}
    ) -> [Answer] {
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
                formula = whole(String(decoding: text, as: UTF8.self), scope)
            }
            formulas[change.source.text, default: [:]][scope] = formula
            return formula
        }

        let spread = Spread(changes, order)
        self.spread = spread
        func isPossible(_ change: HealChange, _ formula: Formula) -> Bool { !change.isError || formula.asksOutside }
        for place in order.indices {
            if place % Self.tickEvery == 0 { tick() }
            let change = changes[order[place]]
            let formula = formula(change)
            if formula.isMoving, isPossible(change, formula) { spread.accept(place) }
        }
        // a sum of sums is reached step by step; most chains go down or up a sheet
        var pass = 0
        while spread.goesOn, pass < Self.passLimit {
            let before = spread.explained
            let places = pass % 2 == 0 ? Array(order.indices) : order.indices.reversed()
            for place in places where !spread.isExplained[place] && spread.steps < Self.workLimit {
                if place % Self.tickEvery == 0 { tick() }
                let change = changes[order[place]]
                let formula = formula(change)
                guard isPossible(change, formula) else { continue }
                let origin = Origin(
                    sheet: change.sheet, row: change.row, column: change.column, rows: change.source.rows,
                    columns: change.source.columns)
                if formula.refersToAnything || formula.references.contains(where: { spread.meets($0, origin) }) {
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

    /// With what its names stand for.
    private func whole(_ text: String, _ scope: Int?) -> Formula {
        var called: [(word: String, sheet: Int?)] = []
        var formula = read(text) { called.append(($0, $1)) }
        for (word, sheet) in called {
            guard let inner = names[Self.key(word, sheet ?? scope)] ?? names[Self.key(word, nil)] else { continue }
            Self.add(inner, to: &formula)
        }
        return formula
    }

    /// After `explain`: whether the cells a chart shows changed for a reason. `points`: which of `count` are others; nil:
    /// nobody knows which cell each of them is.
    func excuses(_ text: String, points: [Int], of count: Int?) -> Bool {
        let formula = whole(text, nil)
        if formula.isMoving || formula.refersToAnything && spread.explained > 0 { return true }
        let origin = Origin(sheet: -1)
        guard let count, !formula.isCalculated else {
            return formula.references.contains { spread.meets($0, origin) }
        }
        var words = 0
        let own = read(text) { _, _ in words += 1 }
        guard words == 0 || words == 1 && own.references.isEmpty,
            formula.references.allSatisfy({ $0.sheets?.count == 1 })
        else { return false }
        let areas = formula.references.map(Block.init)
        // of hidden rows a chart keeps no point: then a point is one of so many cells
        let hidden = areas.reduce(0) { $0 + $1.count } - Int64(count)
        guard hidden >= 0 else { return false }
        // a block is read along its rows or along its columns
        return [true, false].contains { isByRows in
            points.allSatisfy { point in
                guard 0..<count ~= point else { return false }
                var (first, last) = (Int64(point), Int64(point) + hidden)
                for area in areas where last >= 0 {
                    if let cells = area.cells(first, last, isByRows), spread.meets(cells, origin) { return true }
                    (first, last) = (first - area.count, last - area.count)
                }
                return false
            }
        }
    }

    /// The cells of a reference by their number.
    private struct Block {
        let reference: Reference
        let top, left, rows, columns: Int64
        /// More than `Int` holds where it has 32 bits.
        var count: Int64 { rows * columns }

        init(_ reference: Reference) {
            self.reference = reference
            func edges(_ first: Int?, _ last: Int?, _ all: Int) -> (Int64, Int64) {
                let ends = [first ?? 1, last ?? all].sorted()
                return (Int64(ends[0]), Int64(ends[1] - ends[0] + 1))
            }
            (top, rows) = edges(reference.first.row, reference.last.row, XMLCellAddress.maxRow)
            (left, columns) = edges(reference.first.column, reference.last.column, XMLCellAddress.maxColumn)
        }

        /// From one number to another, or a few more: whole rows if they are of several. nil: none of these are here.
        func cells(_ first: Int64, _ last: Int64, _ isByRows: Bool) -> Reference? {
            let (first, last) = (max(first, 0), min(last, count - 1))
            guard first <= last else { return nil }
            let width = isByRows ? columns : rows
            var (across, along) = (first / width...last / width, 0...width - 1)
            if across.count == 1 { along = first % width...last % width }
            if !isByRows { swap(&across, &along) }
            func corner(_ row: Int64, _ column: Int64) -> Corner {
                Corner(row: Int(top + row), column: Int(left + column), isRowFixed: true, isColumnFixed: true)
            }
            return Reference(
                sheets: reference.sheets, first: corner(across.lowerBound, along.lowerBound),
                last: corner(across.upperBound, along.upperBound))
        }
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

        /// Whether a formula of the cell `origin` refers here to a cell that has a reason.
        func meets(_ reference: Reference, _ origin: Origin) -> Bool {
            let (rows, columns) = (XMLCellAddress.maxRow, XMLCellAddress.maxColumn)
            let (first, last) = (reference.first, reference.last)
            let (down, right) =
                reference.isOfName ? (origin.row - 1, origin.column - 1) : (origin.rows, origin.columns)
            let row = [
                Self.shift(first.row, first.isRowFixed, down, rows, 1),
                Self.shift(last.row, last.isRowFixed, down, rows, rows),
            ].sorted()
            let column = [
                Self.shift(first.column, first.isColumnFixed, right, columns, 1),
                Self.shift(last.column, last.isColumnFixed, right, columns, columns),
            ].sorted()
            let sheets =
                reference.sheets.map { Int32($0.lowerBound)...Int32($0.upperBound) } ?? origin.sheet...origin.sheet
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
