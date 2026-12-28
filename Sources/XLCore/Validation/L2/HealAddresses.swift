import XLPackage

/// `INDIRECT` with a text that is put together: which names can it be? `INDIRECT("A"&ROW())` is no name but `A12`, and
/// `INDIRECT("'"&B1&"'!C3")` no name but `C3`. Anything this code does not see through may be every name.
struct HealAddresses {
    /// As `L2Fold` has them.
    let names: [String]

    /// Functions that give a number or an error, whatever they are asked.
    private static let numeric: Set<String> = [
        "ROW", "ROWS", "COLUMN", "COLUMNS", "MATCH", "COUNT", "COUNTA", "COUNTIF", "COUNTIFS", "COUNTBLANK", "SUM",
        "INT", "ROUND", "LEN", "YEAR", "MONTH", "DAY", "MOD", "ABS",
    ]
    private enum Piece {
        case text(String)
        case number
    }

    /// Whether some computed call of the formula may lead to one of the names.
    func mayReach(_ formula: String) -> Bool {
        guard L2Formula.computedCalls(formula).contains(.indirect) else { return false }
        var bytes = Array(formula.utf8)
        let tokens = FormulaLexer.tokens(of: formula).filter { $0.kind != .whitespace }
        for (place, token) in tokens.enumerated() where token.kind == .function {
            guard String(decoding: bytes[token.range], as: UTF8.self).uppercased() == "INDIRECT",
                let pieces = pieces(tokens[(place + 1)...], bytes),
                !pieces.contains(where: { one in names.contains { matches($0, one) } })
            else { continue }
            // read through: the word is taken out, and what is left is asked once more
            bytes[token.range.lowerBound] = UInt8(ascii: "X")
        }
        return L2Formula.computedCalls(String(decoding: bytes, as: UTF8.self)).contains(.indirect)
    }

    /// What the text of the address is made of behind its last `!`: one for each name or cell it may say, for `A1:B2` and
    /// `A1 B2` say two. nil: nobody knows.
    private func pieces(_ tokens: ArraySlice<FormulaToken>, _ bytes: [UInt8]) -> [[Piece]]? {
        func word(_ token: FormulaToken) -> String { String(decoding: bytes[token.range], as: UTF8.self) }
        guard let open = tokens.first, word(open) == "(" else { return nil }
        var operands: [[FormulaToken]] = [[]]
        var depth = 0
        for token in tokens.dropFirst() {
            let text = word(token)
            if depth == 0, token.kind == .op || token.kind == .syntax {
                if text == ")" || text == "," { break }
                if text == "&" {
                    operands.append([])
                    continue
                }
                // a comparison gives a word of the language
                if ["=", "<", ">", "<=", ">=", "<>", ";"].contains(text) { return nil }
            }
            if token.kind == .op || token.kind == .syntax {
                if text == "(" || text == "{" { depth += 1 }
                if text == ")" || text == "}" { depth -= 1 }
            }
            operands[operands.count - 1].append(token)
        }
        // from the end on
        var pieces: [[Piece]] = [[]]
        func take(_ text: String) {
            let words = text.split(omittingEmptySubsequences: false) { ":, ".contains($0) }
            for (index, word) in words.reversed().enumerated() {
                if index > 0 { pieces.append([]) }
                pieces[pieces.count - 1].insert(.text(L2Fold.of(String(word))), at: 0)
            }
        }
        for operand in operands.reversed() {
            if operand.contains(where: { $0.kind == .string }),
                operand.allSatisfy({ [.string, .syntax].contains($0.kind) })
            {
                let text = operand.filter { $0.kind == .string }.map(word).joined().replacing("\"\"", with: "\"")
                if let mark = text.lastIndex(of: "!") {
                    take(String(text[text.index(after: mark)...]))
                    return pieces
                }
                take(text)
            } else if isNumber(operand, bytes) {
                pieces[pieces.count - 1].insert(.number, at: 0)
            } else {
                return nil
            }
        }
        return pieces
    }

    private func isNumber(_ operand: [FormulaToken], _ bytes: [UInt8]) -> Bool {
        func word(_ token: FormulaToken) -> String { String(decoding: bytes[token.range], as: UTF8.self) }
        guard let first = operand.first else { return false }
        if operand.count == 1 { return first.kind == .number }
        var depth = 0
        var calls = 0
        for (index, token) in operand.enumerated() {
            let text = word(token)
            // arithmetic gives a number, whatever stands around it
            if depth == 0, index > 0, token.kind == .op, ["+", "-", "*", "/", "^"].contains(text) { return true }
            if text == "(" { depth += 1 }
            if text == ")" { depth -= 1 }
            if depth == 0, token.kind == .function { calls += 1 }
        }
        return calls == 1 && first.kind == .function && Self.numeric.contains(word(first).uppercased())
            && word(operand[1]) == "("
    }

    private func matches(_ name: String, _ pieces: [Piece]) -> Bool {
        let digits = Set("0123456789.,-+e".utf8)
        func rest(_ name: ArraySlice<UInt8>, _ index: Int) -> Bool {
            guard index < pieces.count else { return name.isEmpty }
            switch pieces[index] {
            case .text(let text):
                return name.starts(with: text.utf8) && rest(name.dropFirst(text.utf8.count), index + 1)
            case .number:
                var left = name
                while let digit = left.first, digits.contains(digit) {
                    left = left.dropFirst()
                    if rest(left, index + 1) { return true }
                }
                return false
            }
        }
        return rest(Array(name.utf8)[...], 0)
    }
}

/// Every text and every attribute of a part, whatever the elements are called.
final class HealTexts: XMLEventHandler {
    private let look: (String) -> Bool

    /// `look`: false when it has seen enough.
    init(_ look: @escaping (String) -> Bool) { self.look = look }

    var wantsTextRuns: Bool { true }

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        var goesOn = true
        element.forEachAttribute { _, _, value in if goesOn { goesOn = look(value) } }
        return goesOn ? .proceed : .stop
    }

    func textRun(_ value: String, depth: Int) -> XMLDirective { look(value) ? .proceed : .stop }
}
