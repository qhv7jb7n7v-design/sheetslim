// Whether two formulas are the same one after lines came, went or moved. A formula is read once: a skeleton (all but
// the references, case and blanks levelled) and its references as numbers.

/// A reference of a formula.
struct FormulaReference {
    enum Shape: UInt8 {
        case cell, area, columns, rows
        /// Only the sheet: what follows it is a name or an error.
        case sheetOnly
    }

    static let ownSheet: Int32 = -1
    /// In another book: its lines are not ours to translate, its name is in the skeleton.
    static let otherBook: Int32 = -2

    var shape: Shape
    /// A number of `FormulaReader.sheetNames`, or one of the two above.
    var sheet: Int32 = ownSheet
    /// The second sheet of `First:Last!A1`; -1: none.
    var lastSheet: Int32 = -1
    var row: Int32 = 0
    var lastRow: Int32 = 0
    var column: Int32 = 0
    var lastColumn: Int32 = 0
    /// `$` before: 1 the row, 2 the last row, 4 the column, 8 the last column.
    var fixed: UInt8 = 0
}

final class FormulaReader {
    struct Parsed {
        var skeleton: Int32
        var references: Range<Int>
    }

    private let pool: ComparePool
    private(set) var references: [FormulaReference] = []
    /// In lower case.
    private(set) var sheetNames: [String] = []
    private var sheetNumbers: [String: Int32] = [:]
    private let skeletons = ComparePool()
    private var parsed: [Parsed] = []
    /// By the number of the text: an index of `parsed`, -1: not read yet.
    private var known: [Int32] = []
    private var shapes: [UInt64] = []
    /// References looked at so far: one shared formula may stand in every cell of a sheet and hold thousands of them.
    private(set) var work: Int64 = 0
    private static let workLimit: Int64 = 1_000_000_000
    /// A formula of more references is worth remembering what came out of it.
    static let longFormula = 8

    func checkWork() throws(BookCompareError) {
        if work > Self.workLimit { throw .tooLarge(.new) }
    }

    func addWork(_ count: Int) { work += Int64(count) }

    init(pool: ComparePool) { self.pool = pool }

    /// Read formulas are kept up to this many references.
    private static let keepLimit = 3_000_000

    /// Between the sheets only: gives the memory of a large sheet back.
    func forgetIfLarge() {
        guard references.count > Self.keepLimit else { return }
        references = []
        parsed = []
        known = []
    }

    func read(_ text: Int32) -> Parsed {
        let index = Int(text)
        if index >= known.count {
            known.append(contentsOf: repeatElement(-1, count: max(pool.count, index + 1) - known.count))
        }
        if known[index] >= 0 { return parsed[Int(known[index])] }
        let result = pool.bytes(text) { parse(Array($0)) }
        known[index] = Int32(parsed.count)
        parsed.append(result)
        return result
    }

    /// A rough hash of a formula without its references, cheap enough for every cell of a column: letters next to a
    /// digit and digits are left out. Only used to tell columns apart.
    func roughShape(_ text: Int32) -> UInt64 {
        let index = Int(text)
        if index >= shapes.count {
            shapes.append(contentsOf: repeatElement(0, count: max(pool.count, index + 1) - shapes.count))
        }
        if shapes[index] != 0 { return shapes[index] }
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        var word: UInt64 = 0
        var letters = 0
        func add(_ value: UInt64) { hash = (hash ^ value) &* 0x100_0000_01B3 }
        func endWord() {
            if letters > 0 { add(word) }
            word = 0
            letters = 0
        }
        pool.bytes(text) { bytes in
            var lost = 0
            for (index, byte) in bytes.enumerated() {
                // a reference whose line went is a reference still
                if byte == UInt8(ascii: "#"), bytes.dropFirst(index).starts(with: "#REF!".utf8) { lost = index + 5 }
                if index < lost { continue }
                switch byte {
                case 48...57:
                    word = 0
                    letters = 0
                case 36, 32, 10, 13, 46: continue
                case 65...90, 97...122:
                    word = word &* 31 &+ UInt64(byte | 32)
                    letters += 1
                default:
                    endWord()
                    add(UInt64(byte))
                }
            }
        }
        endWord()
        shapes[index] = MatchHash.mix(hash)
        return shapes[index]
    }

    /// A hash of a formula as it looks from its own cell: near relative references by their distance, far ones only
    /// as such, for an inserted line changes those. `column` gives the partner of a column in the new book.
    func relativeShape(_ text: Int32, row: Int32, column: (Int32) -> Int32) -> UInt64 {
        let formula = read(text)
        work += Int64(formula.references.count)
        var hash = MatchHash.mix(UInt64(formula.skeleton) | 1 << 61)
        for index in formula.references {
            let reference = references[index]
            hash = MatchHash.join(hash, UInt64(reference.shape.rawValue) << 8 | UInt64(reference.fixed))
            guard reference.sheet == FormulaReference.ownSheet, reference.shape != .sheetOnly else { continue }
            if reference.shape != .columns {
                hash = MatchHash.join(hash, Self.distance(reference.row, row, reference.fixed & 1 != 0))
                hash = MatchHash.join(hash, Self.distance(reference.lastRow, row, reference.fixed & 2 != 0))
            }
            if reference.shape != .rows {
                hash = MatchHash.join(hash, UInt64(UInt32(bitPattern: column(reference.column))))
                hash = MatchHash.join(hash, UInt64(UInt32(bitPattern: column(reference.lastColumn))))
            }
        }
        return hash
    }

    /// The rows a cell must stand near to for `relativeShape` to depend on its row; nil: it never does.
    func nearRows(_ text: Int32) -> ClosedRange<Int32>? {
        var rows: ClosedRange<Int32>?
        func add(_ row: Int32) {
            rows = min(rows?.lowerBound ?? row, row)...max(rows?.upperBound ?? row, row)
        }
        for index in read(text).references {
            let reference = references[index]
            guard reference.sheet == FormulaReference.ownSheet, reference.shape != .sheetOnly,
                reference.shape != .columns
            else { continue }
            if reference.fixed & 1 == 0 { add(reference.row) }
            if reference.fixed & 2 == 0 { add(reference.lastRow) }
        }
        return rows.map { ($0.lowerBound - Self.nearDistance)...($0.upperBound + Self.nearDistance) }
    }

    private static let nearDistance: Int32 = 3

    private static func distance(_ line: Int32, _ from: Int32, _ isFixed: Bool) -> UInt64 {
        if isFixed { return 100 }
        let distance = line - from
        return abs(distance) <= nearDistance ? UInt64(distance + 10) : 101
    }

    private func sheetNumber(_ name: String) -> Int32 {
        if let known = sheetNumbers[name] { return known }
        let number = Int32(sheetNames.count)
        sheetNames.append(name)
        sheetNumbers[name] = number
        return number
    }

    // MARK: reading

    private func parse(_ bytes: [UInt8]) -> Parsed {
        let tokens = FormulaLexer.tokens(of: bytes).filter { $0.kind != .whitespace }
        let first = references.count
        var skeleton: [UInt8] = []
        skeleton.reserveCapacity(bytes.count + tokens.count)
        var sheets: [Int32] = []
        var isOtherBook = false
        var isPrefixed = false
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            let text = bytes[token.range]
            index += 1
            switch token.kind {
            case .sheetName(let isQuoted):
                sheets.append(sheetNumber(Self.sheetName(text, isQuoted: isQuoted)))
                continue
            case .externalIndex, .externalPath:
                isOtherBook = true
                Self.add(Self.folded(text), to: &skeleton)
                continue
            case .reference:
                var reference = FormulaReference(shape: .cell)
                if isPrefixed {
                    reference.sheet = isOtherBook ? FormulaReference.otherBook : sheets.first ?? -1
                    reference.lastSheet = !isOtherBook && sheets.count > 1 ? sheets[1] : -1
                }
                var last: ArraySlice<UInt8>?
                if index + 1 < tokens.count, tokens[index + 1].kind == .reference, tokens[index].range.count == 1,
                    bytes[tokens[index].range.lowerBound] == UInt8(ascii: ":")
                {
                    last = bytes[tokens[index + 1].range]
                    index += 2
                }
                Self.fill(&reference, from: text, to: last)
                references.append(reference)
                Self.add([1], to: &skeleton)
            case .syntax where text.count == 1 && text.first == UInt8(ascii: "'"):
                continue  // round a sheet name: with and without them it is the same sheet
            case .syntax where text.count == 1 && text.first == UInt8(ascii: "!"):
                isPrefixed = true
                if isOtherBook {
                    for sheet in sheets { Self.add(Array(sheetNames[Int(sheet)].utf8), to: &skeleton) }
                }
                Self.add(text, to: &skeleton)
                if !isOtherBook, let sheet = sheets.first, index >= tokens.count || tokens[index].kind != .reference {
                    var reference = FormulaReference(shape: .sheetOnly, sheet: sheet)
                    if sheets.count > 1 { reference.lastSheet = sheets[1] }
                    references.append(reference)
                    Self.add([2], to: &skeleton)
                } else if index < tokens.count, tokens[index].kind == .reference {
                    continue  // the prefix belongs to it
                }
            case .op where !sheets.isEmpty && !isPrefixed:
                continue  // the colon of `First:Last!`
            case .number: Self.add(FormulaNumber.plain(text), to: &skeleton)
            case .string, .error, .other, .syntax, .op:
                Self.add(text, to: &skeleton)
            default:
                Self.add(Self.folded(text), to: &skeleton)
            }
            sheets = []
            isPrefixed = false
            isOtherBook = isOtherBook && token.kind == .syntax && text.first == UInt8(ascii: "]")
        }
        return Parsed(skeleton: skeletons.number(skeleton), references: first..<references.count)
    }

    /// Tokens stay apart: `A B` is not `AB`.
    private static func add(_ text: some Sequence<UInt8>, to skeleton: inout [UInt8]) {
        skeleton.append(contentsOf: text)
        skeleton.append(0)
    }

    private static func folded(_ text: ArraySlice<UInt8>) -> [UInt8] {
        if text.contains(where: { $0 >= 0x80 }) {
            return Array(String(decoding: text, as: UTF8.self).uppercased().utf8)
        }
        return text.map { $0 >= 97 && $0 <= 122 ? $0 - 32 : $0 }
    }

    private static func sheetName(_ text: ArraySlice<UInt8>, isQuoted: Bool) -> String {
        guard isQuoted, text.contains(UInt8(ascii: "'")) else {
            return String(decoding: text, as: UTF8.self).lowercased()
        }
        var name: [UInt8] = []
        var isSecond = false
        for byte in text {
            if byte == UInt8(ascii: "'"), !isSecond {
                isSecond = true  // `''` stands for one
                continue
            }
            isSecond = false
            name.append(byte)
        }
        return String(decoding: name, as: UTF8.self).lowercased()
    }

    private static func fill(
        _ reference: inout FormulaReference, from first: ArraySlice<UInt8>, to last: ArraySlice<UInt8>?
    ) {
        let start = place(first)
        let end = last.map(place) ?? start
        reference.shape = start.column == 0 ? .rows : start.row == 0 ? .columns : last == nil ? .cell : .area
        let isRowSwapped = start.row > end.row
        let isColumnSwapped = start.column > end.column
        let (top, bottom) = isRowSwapped ? (end, start) : (start, end)
        let (left, right) = isColumnSwapped ? (end, start) : (start, end)
        reference.row = top.row
        reference.lastRow = bottom.row
        reference.column = left.column
        reference.lastColumn = right.column
        reference.fixed =
            (top.fixesRow ? 1 : 0) | (bottom.fixesRow ? 2 : 0) | (left.fixesColumn ? 4 : 0)
            | (right.fixesColumn ? 8 : 0)
    }

    private struct Place {
        var row: Int32 = 0
        var column: Int32 = 0
        var fixesRow = false
        var fixesColumn = false
    }

    private static func place(_ text: ArraySlice<UInt8>) -> Place {
        var place = Place()
        var hasDollar = false
        for byte in text {
            if byte == FormulaLexer.dollar {
                hasDollar = true
            } else if let letter = FormulaLexer.letterValue(byte) {
                if hasDollar { place.fixesColumn = true }
                hasDollar = false
                place.column = place.column &* 26 &+ Int32(letter)
            } else {
                if hasDollar { place.fixesRow = true }
                hasDollar = false
                place.row = place.row &* 10 &+ Int32(byte & 15)
            }
        }
        return place
    }
}

/// A number of a formula as one text however it is written: Google Sheets gives `1.1149502013E10` and 17 digits, Excel
/// saves the same formula with `11149502013` and 15.
enum FormulaNumber {
    private static let maxDigits = 15

    /// The digits without noughts at the ends, and the place of the point before them.
    static func plain(_ text: ArraySlice<UInt8>) -> [UInt8] {
        var digits: [UInt8] = []
        var point = 0
        var isAfterPoint = false
        var index = text.startIndex
        while index < text.endIndex {
            let byte = text[index]
            if 48...57 ~= byte {
                if !digits.isEmpty || byte != 48 { digits.append(byte) }
                if isAfterPoint {
                    if digits.isEmpty { point -= 1 }
                } else if !digits.isEmpty {
                    point += 1
                }
            } else if byte == UInt8(ascii: "."), !isAfterPoint {
                isAfterPoint = true
            } else {
                break
            }
            index += 1
        }
        if index < text.endIndex {
            guard text[index] | 32 == UInt8(ascii: "e"),
                let exponent = Int(String(decoding: text[(index + 1)...], as: UTF8.self)), abs(exponent) < 10_000
            else { return Array(text) }
            point += exponent
        }
        if digits.count > maxDigits {
            let isUp = digits[maxDigits] >= 53
            digits.removeSubrange(maxDigits...)
            if isUp {
                while digits.last == 57 { digits.removeLast() }
                if let last = digits.popLast() {
                    digits.append(last + 1)
                } else {
                    digits = [49]
                    point += 1
                }
            }
        }
        while digits.last == 48 { digits.removeLast() }
        return digits.isEmpty ? [48] : digits + "E\(point)".utf8
    }
}

/// How the lines of one sheet went: the columns, and the rows of each band of columns. Most sheets have one band;
/// tables side by side that were sorted or filled apart have one each.
struct SheetLayout {
    struct Band {
        var rows: LineMap
    }

    var columns: LineMap
    var bands: [Band]
    /// By the old and by the new column; columns out of the list are in band 0.
    var bandOfOld: [Int32]
    var bandOfNew: [Int32]

    init(columns: LineMap, rows: LineMap) {
        self.columns = columns
        bands = [Band(rows: rows)]
        bandOfOld = []
        bandOfNew = []
    }

    func rows(old column: Int) -> LineMap {
        bands[column < bandOfOld.count ? Int(bandOfOld[column]) : 0].rows
    }

    func rows(new column: Int) -> LineMap {
        bands[column < bandOfNew.count ? Int(bandOfNew[column]) : 0].rows
    }

    var isSteady: Bool { columns.isSteady && bands.allSatisfy(\.rows.isSteady) }

    /// The address in the new sheet of a cell of the old one; nil: its line is gone.
    func new(row: Int, column: Int) -> (row: Int, column: Int)? {
        let newRow = rows(old: column).new(row)
        let newColumn = columns.new(column)
        return newRow == 0 || newColumn == 0 ? nil : (newRow, newColumn)
    }
}

/// Compares formulas of the two books over the layouts of all their sheets.
final class FormulaComparer {
    /// Where the two cells stand; zeros: the formula of a name.
    struct Places {
        var oldRow = 0
        var oldColumn = 0
        var newRow = 0
        var newColumn = 0
    }

    private let reader: FormulaReader
    /// By the old sheet; nil: there is no grid or no partner.
    private let layouts: [SheetLayout?]
    private let newOfOld: [Int?]
    private let oldNumbers: [String: Int]
    private let newNumbers: [String: Int]
    /// By the number of a name in the reader: the place of the sheet, -1: no such sheet, -2: not looked up.
    private var oldSheets: [Int32] = []
    private var newSheets: [Int32] = []
    private struct LongPair: Hashable {
        var old: Int32
        var new: Int32
        var sheet: Int
    }
    /// Of long formulas, where the answer did not depend on the place of the cell.
    private var known: [LongPair: Bool] = [:]
    private var usesPlaces = false
    /// Nothing moved anywhere and every sheet kept its name: equal texts are equal formulas.
    private let isSteady: Bool

    init(reader: FormulaReader, old: BookGrid, new: BookGrid, newOfOld: [Int?], layouts: [SheetLayout?]) {
        self.reader = reader
        self.layouts = layouts
        self.newOfOld = newOfOld
        oldNumbers = Self.numbers(old)
        newNumbers = Self.numbers(new)
        var steady = true
        for (index, partner) in newOfOld.enumerated() {
            guard let partner else { continue }  // a text with the name of a sheet that is gone did not move
            if old.sheets[index].name.lowercased() != new.sheets[partner].name.lowercased() { steady = false }
            if let layout = layouts[index], !layout.isSteady { steady = false }
        }
        isSteady = steady
    }

    private static func numbers(_ book: BookGrid) -> [String: Int] {
        var numbers: [String: Int] = [:]
        for (index, sheet) in book.sheets.enumerated() where numbers[sheet.name.lowercased()] == nil {
            numbers[sheet.name.lowercased()] = index
        }
        return numbers
    }

    func checkWork() throws(BookCompareError) { try reader.checkWork() }

    /// `sheet`: the old number of the sheet both formulas stand on; nil: of a name of the book.
    func isSame(_ old: Int32, _ new: Int32, sheet: Int?, at places: Places) -> Bool {
        if old == new, isSteady { return true }
        let a = reader.read(old)
        let b = reader.read(new)
        guard a.skeleton == b.skeleton, a.references.count == b.references.count else { return false }
        let isLong = a.references.count > FormulaReader.longFormula
        let key = LongPair(old: old, new: new, sheet: sheet ?? -1)
        if isLong, let answer = known[key] { return answer }
        usesPlaces = false
        reader.addWork(a.references.count)
        let own = sheet.flatMap { layouts[$0] }
        var answer = true
        for (i, j) in zip(a.references, b.references)
        where !isSame(reader.references[i], reader.references[j], own: own, at: places) {
            answer = false
            break
        }
        if isLong, !usesPlaces { known[key] = answer }
        return answer
    }

    private func isSame(
        _ a: FormulaReference, _ b: FormulaReference, own: SheetLayout?, at places: Places
    ) -> Bool {
        guard a.shape == b.shape, a.fixed == b.fixed else { return false }
        var target: SheetLayout?
        if a.sheet >= 0, b.sheet >= 0 {
            guard isSameSheet(a.sheet, b.sheet), (a.lastSheet < 0) == (b.lastSheet < 0),
                a.lastSheet < 0 || isSameSheet(a.lastSheet, b.lastSheet)
            else { return false }
            let index = Int(oldSheets[Int(a.sheet)])
            if index >= 0 { target = layouts[index] }
        } else {
            guard a.sheet == b.sheet else { return false }
            if a.sheet == FormulaReference.ownSheet { target = own }
        }
        if a.shape == .sheetOnly { return true }
        let isOwn = a.sheet == FormulaReference.ownSheet
        // a reference through several sheets may keep its text: lines of one of them do not move it
        if a.lastSheet >= 0, a.row == b.row, a.lastRow == b.lastRow, a.column == b.column,
            a.lastColumn == b.lastColumn
        {
            return true
        }
        if a.shape != .rows {
            let line = Line(
                old: Int(a.column)...Int(a.lastColumn), new: Int(b.column)...Int(b.lastColumn),
                isFixed: (a.fixed & 4 != 0, a.fixed & 8 != 0), isRange: a.shape != .cell, isOwn: isOwn,
                oldAt: places.oldColumn, newAt: places.newColumn)
            guard isSame(line, in: target?.columns, own: own?.columns) else { return false }
        }
        if a.shape != .columns {
            let line = Line(
                old: Int(a.row)...Int(a.lastRow), new: Int(b.row)...Int(b.lastRow),
                isFixed: (a.fixed & 1 != 0, a.fixed & 2 != 0), isRange: a.shape != .cell, isOwn: isOwn,
                oldAt: places.oldRow, newAt: places.newRow)
            let column = a.shape == .rows ? 1 : Int(a.column)
            guard isSame(line, in: target?.rows(old: column), own: own?.rows(old: places.oldColumn)) else {
                return false
            }
        }
        return true
    }

    private struct Line {
        var old: ClosedRange<Int>
        var new: ClosedRange<Int>
        var isFixed: (Bool, Bool)
        var isRange: Bool
        var isOwn: Bool
        var oldAt: Int
        var newAt: Int
    }

    private func isSame(_ line: Line, in map: LineMap?, own: LineMap?) -> Bool {
        if let map {
            if line.isRange ? map.isSame(line.old, line.new) : map.isSame(line.old.lowerBound, line.new.lowerBound) {
                return true
            }
        } else if line.old == line.new {
            return true
        }
        // sorting leaves the text of a reference to the sorted lines as it is
        if line.old == line.new, map?.hasMoves == true { return true }
        usesPlaces = true
        // and keeps the distance of a relative one from its own cell, as copying does
        guard line.oldAt > 0, own?.hasMoves == true || line.isOwn && !line.isRange else { return false }
        let keepsFirst =
            line.isFixed.0
            ? line.old.lowerBound == line.new.lowerBound
            : line.old.lowerBound - line.oldAt == line.new.lowerBound - line.newAt
        let keepsLast =
            line.isFixed.1
            ? line.old.upperBound == line.new.upperBound
            : line.old.upperBound - line.oldAt == line.new.upperBound - line.newAt
        guard keepsFirst, keepsLast else { return false }
        if own?.hasMoves == true { return true }
        // copied on over a line that came or went: a running total goes on through it
        guard let map else { return false }
        return map.old(line.new.lowerBound) == 0 || map.new(line.old.lowerBound) == 0
    }

    private func isSameSheet(_ old: Int32, _ new: Int32) -> Bool {
        while oldSheets.count < reader.sheetNames.count {
            let name = reader.sheetNames[oldSheets.count]
            oldSheets.append(oldNumbers[name].map(Int32.init) ?? -1)
            newSheets.append(newNumbers[name].map(Int32.init) ?? -1)
        }
        let a = oldSheets[Int(old)]
        let b = newSheets[Int(new)]
        if a >= 0, let partner = newOfOld[Int(a)] { return b == Int32(partner) }
        return old == new
    }
}
