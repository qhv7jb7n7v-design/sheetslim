import XLPackage

/// Texts of the sheet of changes, as a cell of Excel holds them.
enum MarkText {
    static let declaration = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    /// UTF-16 units in one cell.
    static let maximumLength = 32_767

    static func namespace(isStrict: Bool) -> String {
        isStrict
            ? "http://purl.oclc.org/ooxml/spreadsheetml/main"
            : "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    }

    /// As much of a text as a cell takes, without zeros, which no cell can hold.
    static func fitted(_ text: String) -> String {
        if text.utf16.count <= maximumLength, !text.unicodeScalars.contains("\0") { return text }
        var result = String.UnicodeScalarView()
        var length = 0
        for scalar in text.unicodeScalars where scalar != "\0" {
            length += scalar.value > 0xFFFF ? 2 : 1
            if length > maximumLength { break }
            result.append(scalar)
        }
        return String(result)
    }

    /// The text of a note: as much as of a cell, and every end of a line the one a note has.
    static func noteText(_ text: String) -> String {
        let hasReturn = text.utf8.contains(0x0D)
        return fitted(hasReturn ? text.replacing("\r\n", with: "\n").replacing("\r", with: "\n") : text)
    }

    /// ST_Xstring (ECMA-376 Part 1, 22.9.2.19): what XML cannot hold becomes `_xHHHH_`, and a text that looks like that
    /// gets its "_" written so.
    static func escaped(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            switch scalar.value {
            case 0x09, 0x0A: result.append(scalar)
            case 0..<0x20, 0xFFFE, 0xFFFF: result.append(contentsOf: code(scalar.value).unicodeScalars)
            case 0x5F where looksEscaped(scalars[index...]): result.append(contentsOf: code(0x5F).unicodeScalars)
            default: result.append(scalar)
            }
        }
        return String(result)
    }

    private static func code(_ value: UInt32) -> String {
        let digits = String(value, radix: 16, uppercase: true)
        return "_x" + String(repeating: "0", count: max(0, 4 - digits.count)) + digits + "_"
    }

    private static func looksEscaped(_ scalars: ArraySlice<Unicode.Scalar>) -> Bool {
        guard scalars.count >= 7 else { return false }
        let start = scalars.startIndex
        return (scalars[start + 1] == "x" || scalars[start + 1] == "X") && scalars[start + 6] == "_"
            && scalars[start + 2..<start + 6].allSatisfy { $0.isASCII && $0.properties.isASCIIHexDigit }
    }

    /// A name Excel takes for a sheet, near the one that is wished, and not one of `taken`.
    static func sheetName(_ wished: String, taken: [String]) -> String {
        let forbidden: Set<Unicode.Scalar> = [":", "\\", "/", "?", "*", "[", "]"]
        var scalars = String.UnicodeScalarView()
        for scalar in wished.unicodeScalars {
            let isControl = scalar.value < 0x20 || 0x7F...0x9F ~= scalar.value || scalar.value & 0xFFFE == 0xFFFE
            scalars.append(forbidden.contains(scalar) || isControl ? " " : scalar)
        }
        func cut(_ name: String, _ length: Int) -> String {
            var result = ""
            for character in name {
                if (result + String(character)).utf16.count > length { break }
                result.append(character)
            }
            while let last = result.last, last == "'" || last == " " { result.removeLast() }
            while let first = result.first, first == "'" || first == " " { result.removeFirst() }
            return result
        }
        // names as they are written and as they are shown; and one that Excel keeps for itself
        let taken = taken + taken.compactMap(ExcelText.shown) + ["History"]
        let base = cut(String(scalars), .max).isEmpty ? "Changes" : String(scalars)
        for number in 1...taken.count + 2 {
            let suffix = number == 1 ? "" : " (\(number))"
            let name = cut(base, SheetNameRule.maximumLength - suffix.utf16.count) + suffix
            if SheetNameRule.check(name, taken: taken) == nil { return name }
        }
        // the wished one is no name at all
        var number = 1
        while SheetNameRule.check("Changes \(number)", taken: taken) != nil { number += 1 }
        return "Changes \(number)"
    }

    /// `'O''Brien'!B12`
    static func location(_ link: MarkedSheet.Link) -> String {
        "'" + link.sheet.replacing("'", with: "''") + "'!" + link.address.text
    }
}
