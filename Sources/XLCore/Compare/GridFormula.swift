import XLPackage

#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A formula taken apart once, so that a shared formula can be written out for each of its cells without reading it
/// again (ECMA-376 Part 1, 18.3.1.40: the text belongs to the cell it stands in).
struct GridFormula {
    /// One end of a reference. 0: it has no row (`A:C`) or no column (`1:3`).
    struct Place: Equatable {
        var row: Int32 = 0
        var column: Int32 = 0
        var isRowFixed = false
        var isColumnFixed = false

        /// nil: off the sheet.
        func moved(rows: Int32, columns: Int32) -> Place? {
            var place = self
            if row > 0, !isRowFixed {
                place.row += rows
                guard 1...Int32(XMLCellAddress.maxRow) ~= place.row else { return nil }
            }
            if column > 0, !isColumnFixed {
                place.column += columns
                guard 1...Int32(XMLCellAddress.maxColumn) ~= place.column else { return nil }
            }
            return place
        }
    }

    enum Piece {
        case text(Range<Int>)
        case place(Place)
        case area(Place, Place)
    }

    private let bytes: [UInt8]
    private(set) var pieces: [Piece] = []
    /// It has a reference that moves with its cell.
    private(set) var isMovable = false

    init(_ text: String) {
        bytes = Array(text.utf8)
        let tokens = FormulaLexer.tokens(of: text)
        var from = 0
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            guard token.kind == .reference, let first = Self.place(bytes[token.range]) else {
                index += 1
                continue
            }
            if from < token.range.lowerBound { pieces.append(.text(from..<token.range.lowerBound)) }
            var end = token.range.upperBound
            index += 1
            if index + 1 < tokens.count, tokens[index].kind == .op, tokens[index].range.count == 1,
                bytes[tokens[index].range.lowerBound] == UInt8(ascii: ":"), tokens[index + 1].kind == .reference,
                let last = Self.place(bytes[tokens[index + 1].range])
            {
                end = tokens[index + 1].range.upperBound
                index += 2
                pieces.append(.area(first, last))
                isMovable = isMovable || Self.moves(first) || Self.moves(last)
            } else {
                pieces.append(.place(first))
                isMovable = isMovable || Self.moves(first)
            }
            from = end
        }
        if from < bytes.count { pieces.append(.text(from..<bytes.count)) }
    }

    private static func moves(_ place: Place) -> Bool {
        place.row > 0 && !place.isRowFixed || place.column > 0 && !place.isColumnFixed
    }

    private static func place(_ text: ArraySlice<UInt8>) -> Place? {
        var place = Place()
        var index = text.startIndex
        func skipsDollar() -> Bool {
            guard index < text.endIndex, text[index] == FormulaLexer.dollar else { return false }
            index += 1
            return true
        }
        let isFirstFixed = skipsDollar()
        while index < text.endIndex, let letter = FormulaLexer.letterValue(text[index]), place.column <= 16_384 {
            place.column = place.column * 26 + Int32(letter)
            index += 1
        }
        if place.column > 0 {
            place.isColumnFixed = isFirstFixed
            place.isRowFixed = skipsDollar()
        } else {
            place.isRowFixed = isFirstFixed
        }
        while index < text.endIndex, FormulaLexer.isDigit(text[index]), place.row <= 1_048_576 {
            place.row = place.row * 10 + Int32(text[index] - 48)
            index += 1
        }
        return index == text.endIndex && (place.row > 0 || place.column > 0) ? place : nil
    }

    // MARK: writing

    private static let lost = Array("#REF!".utf8)

    /// The formula as it reads `rows` below and `columns` to the right of its own cell.
    func write(rows: Int32, columns: Int32, to out: inout [UInt8]) {
        for piece in pieces {
            switch piece {
            case .text(let range): out.append(contentsOf: bytes[range])
            case .place(let place):
                guard let place = place.moved(rows: rows, columns: columns) else {
                    out.append(contentsOf: Self.lost)
                    continue
                }
                Self.append(place, to: &out)
            case .area(let first, let last):
                guard var first = first.moved(rows: rows, columns: columns),
                    var last = last.moved(rows: rows, columns: columns)
                else {
                    out.append(contentsOf: Self.lost)
                    continue
                }
                // `A19:A$20` two rows on is `A$20:A21`: an area starts at its upper left cell
                if first.row > last.row {
                    swap(&first.row, &last.row)
                    swap(&first.isRowFixed, &last.isRowFixed)
                }
                if first.column > last.column {
                    swap(&first.column, &last.column)
                    swap(&first.isColumnFixed, &last.isColumnFixed)
                }
                Self.append(first, to: &out)
                out.append(UInt8(ascii: ":"))
                Self.append(last, to: &out)
            }
        }
    }

    /// The formula with its moving references as distances from a cell: the same for every cell that shares it.
    func writeRelative(row: Int32, column: Int32, to out: inout [UInt8]) {
        func append(_ place: Place) {
            if place.row > 0 {
                let text = place.isRowFixed ? "R\(place.row)" : "R[\(place.row - row)]"
                out.append(contentsOf: text.utf8)
            }
            if place.column > 0 {
                let text = place.isColumnFixed ? "C\(place.column)" : "C[\(place.column - column)]"
                out.append(contentsOf: text.utf8)
            }
        }
        for piece in pieces {
            switch piece {
            case .text(let range): out.append(contentsOf: bytes[range])
            case .place(let place): append(place)
            case .area(let first, let last):
                append(first)
                out.append(UInt8(ascii: ":"))
                append(last)
            }
        }
    }

    private static func append(_ place: Place, to out: inout [UInt8]) {
        if place.column > 0 {
            if place.isColumnFixed { out.append(FormulaLexer.dollar) }
            var number = place.column
            let start = out.count
            while number > 0 {
                out.insert(UInt8(65 + (number - 1) % 26), at: start)
                number = (number - 1) / 26
            }
        }
        if place.row > 0 {
            if place.isRowFixed { out.append(FormulaLexer.dollar) }
            var number = place.row
            var divisor: Int32 = 1
            while number / divisor >= 10 { divisor *= 10 }
            while divisor > 0 {
                out.append(UInt8(48 + number / divisor))
                number %= divisor
                divisor /= 10
            }
        }
    }
}

/// The workbooks behind the numbers `[N]` of external links: a number is a place in a list and moves when another link
/// goes, a name does not.
struct GridLinks {
    /// By `N - 1`; nil: no address is known, the number stays.
    var names: [String?] = []

    /// `[1]Sheet1!A1` → `'[Prices.xlsx]Sheet1'!A1`. Always in quotes: so `FormulaLexer` reads the name as the path of
    /// another workbook and not as a column of a table.
    func named(_ formula: String) -> String {
        guard !names.isEmpty, RawFormula.mayHoldNumber(formula) else { return formula }
        let bytes = Array(formula.utf8)
        let tokens = FormulaLexer.tokens(of: formula)
        let quote = UInt8(ascii: "'")
        func isSyntax(_ index: Int, _ byte: UInt8) -> Bool {
            tokens.indices.contains(index) && tokens[index].kind == .syntax && tokens[index].range.count == 1
                && bytes[tokens[index].range.lowerBound] == byte
        }
        var out: [UInt8] = []
        var closesBeforeMark = false
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            if token.kind == .externalIndex, out.last == UInt8(ascii: "["), let name = name(bytes[token.range]) {
                if isSyntax(index - 3, quote) {
                    out.append(contentsOf: name)
                    continue
                }
                out.removeLast()
                out.append(contentsOf: [quote, UInt8(ascii: "[")])
                out.append(contentsOf: name)
                out.append(UInt8(ascii: "]"))
                index += 1  // the bracket
                if isSyntax(index, quote) {
                    index += 1  // `[1]'My sheet'!A1`: the name brings its own closing quote
                } else {
                    closesBeforeMark = true
                }
                continue
            }
            if closesBeforeMark, isSyntax(index - 1, UInt8(ascii: "!")) {
                out.append(quote)
                closesBeforeMark = false
            }
            out.append(contentsOf: bytes[token.range])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// nil: this book (`[0]`), or a link nobody knows.
    private func name(_ digits: ArraySlice<UInt8>) -> [UInt8]? {
        guard let number = Int(String(decoding: digits, as: UTF8.self)), names.indices.contains(number - 1),
            let name = names[number - 1]
        else { return nil }
        return name.utf8.flatMap { byte -> [UInt8] in
            switch byte {
            case UInt8(ascii: "'"): [byte, byte]
            case UInt8(ascii: "["): [UInt8(ascii: "(")]
            case UInt8(ascii: "]"): [UInt8(ascii: ")")]
            default: [byte]
            }
        }
    }

    /// `file:///C:\Reports\Prices%202026.xlsx` → `Prices 2026.xlsx`.
    static func fileName(_ address: String) -> String? {
        var bytes = Array(address.utf8)
        if address.hasPrefix("http"), let query = bytes.firstIndex(of: UInt8(ascii: "?")) {
            bytes.removeSubrange(query...)
        }
        let last = bytes.split(whereSeparator: { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "\\") }).last
        guard let last else { return nil }
        var name: [UInt8] = []
        var index = last.startIndex
        while index < last.endIndex {
            if last[index] == UInt8(ascii: "%"), index + 2 < last.endIndex,
                let value = UInt8(String(decoding: last[(index + 1)...(index + 2)], as: UTF8.self), radix: 16)
            {
                name.append(value)
                index += 3
            } else {
                name.append(last[index])
                index += 1
            }
        }
        return composed(String(validating: name, as: UTF8.self) ?? String(decoding: last, as: UTF8.self))
    }

    /// Excel for Mac saves `й` of an address as two characters, as file names are kept there.
    static func composed(_ text: String) -> String {
        text.utf8.contains { $0 >= 0xCC } ? text.precomposedStringWithCanonicalMapping : text
    }
}
