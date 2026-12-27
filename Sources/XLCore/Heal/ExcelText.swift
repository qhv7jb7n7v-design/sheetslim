/// A name as the workbook writes it → as Excel shows it.
enum ExcelText {
    /// `_xHHHH_` is one UTF-16 unit (ST_Xstring, ECMA-376 Part 1, 22.9.2.19), read in one pass: `_x005F_x0041_` is the
    /// text `_x0041_`. nil: what Excel shows is not known for sure, because of an escape with a capital `X`, a half of a
    /// pair, or a zero.
    static func shown(_ text: String) -> String? {
        let bytes = Array(text.utf8)
        guard bytes.contains(underscore) else { return text }
        var units: [UInt16] = []
        var copied = 0
        var index = 0
        var hasEscape = false
        while index + 7 <= bytes.count {
            guard let unit = escape(bytes[index..<index + 7]) else {
                index += 1
                continue
            }
            guard bytes[index + 1] == UInt8(ascii: "x"), unit != 0 else { return nil }
            units.append(contentsOf: String(decoding: bytes[copied..<index], as: UTF8.self).utf16)
            units.append(unit)
            hasEscape = true
            index += 7
            copied = index
        }
        guard hasEscape else { return text }
        units.append(contentsOf: String(decoding: bytes[copied...], as: UTF8.self).utf16)
        return decoded(units)
    }

    private static let underscore = UInt8(ascii: "_")

    private static func escape(_ bytes: ArraySlice<UInt8>) -> UInt16? {
        let start = bytes.startIndex
        guard bytes[start] == underscore, bytes[start + 1] | 0x20 == UInt8(ascii: "x"), bytes[start + 6] == underscore
        else { return nil }
        var unit: UInt16 = 0
        for byte in bytes[start + 2..<start + 6] {
            let digit: UInt8
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
            default: return nil
            }
            unit = unit << 4 | UInt16(digit)
        }
        return unit
    }

    /// nil: half a pair of surrogates.
    private static func decoded(_ units: [UInt16]) -> String? {
        var result = String.UnicodeScalarView()
        var decoder = UTF16()
        var rest = units.makeIterator()
        while true {
            switch decoder.decode(&rest) {
            case .scalarValue(let scalar): result.append(scalar)
            case .emptyInput: return String(result)
            case .error: return nil
            }
        }
    }
}

/// Which names are borne by one object only. By `NameKey`, wider than Excel compares them: a doubt leaves both alone.
struct SoleNames<Scope: Hashable> {
    private struct Key: Hashable {
        let scope: Scope
        let name: [UInt8]
    }

    private var counts: [Key: Int] = [:]

    mutating func add(_ name: String, in scope: Scope) {
        counts[Key(scope: scope, name: NameKey.of(name)), default: 0] += 1
    }

    func isSole(_ name: String, in scope: Scope) -> Bool { counts[Key(scope: scope, name: NameKey.of(name))] == 1 }
}
