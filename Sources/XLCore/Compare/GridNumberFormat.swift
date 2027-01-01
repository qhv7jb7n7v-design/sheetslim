/// What a number format makes of a number: only so much of ECMA-376 Part 1, 18.8.31 as tells a date from an amount.
enum GridNumberFormat {
    /// - Parameter code: the book's own code of this number; nil: the number is one of the built-in ones.
    static func kind(id: Int, code: String?) -> CompareNumberKind {
        guard let code else { return builtIn(id) }
        return kind(of: code)
    }

    /// 18.8.30, with the numbers that only some languages use (27 to 36, 50 to 58).
    private static func builtIn(_ id: Int) -> CompareNumberKind {
        switch id {
        case 9, 10: .percent
        case 14...17, 27...31, 34...36, 50...58: .date
        case 18...21, 32, 33, 45...47: .time
        case 22: .dateTime
        default: .general
        }
    }

    /// The code of a built-in number, so that it equals the same code written out; nil: its look depends on the language
    /// of the system, or it is not known here.
    static func builtInCode(_ id: Int) -> String? {
        switch id {
        case 0: "General"
        case 1: "0"
        case 2: "0.00"
        case 3: "#,##0"
        case 4: "#,##0.00"
        case 9: "0%"
        case 10: "0.00%"
        case 11: "0.00E+00"
        case 12: "# ?/?"
        case 13: "# ??/??"
        case 15: "d-mmm-yy"
        case 16: "d-mmm"
        case 17: "mmm-yy"
        case 18: "h:mm AM/PM"
        case 19: "h:mm:ss AM/PM"
        case 20: "h:mm"
        case 21: "h:mm:ss"
        case 45: "mm:ss"
        case 46: "[h]:mm:ss"
        case 47: "mmss.0"
        case 48: "##0.0E+0"
        case 49: "@"
        default: nil
        }
    }

    static func kind(of code: String) -> CompareNumberKind {
        let bytes = Array(code.utf8)
        func lower(_ index: Int) -> UInt8 {
            guard index < bytes.count else { return 0 }
            return 65...90 ~= bytes[index] ? bytes[index] + 32 : bytes[index]
        }
        func reads(_ word: StaticString, at index: Int) -> Bool {
            word.withUTF8Buffer { word in word.indices.allSatisfy { lower(index + $0) == word[$0] } }
        }
        var (hasDate, hasTime, hasMonth, hasPercent) = (false, false, false, false)
        var index = 0
        scan: while index < bytes.count {
            switch lower(index) {
            case UInt8(ascii: "\""):
                index += 1
                while index < bytes.count, bytes[index] != UInt8(ascii: "\"") { index += 1 }
            // the next character as it is, a space as wide as it, or it over and over
            case UInt8(ascii: "\\"), UInt8(ascii: "_"), UInt8(ascii: "*"):
                index += 1
                while index + 1 < bytes.count, bytes[index + 1] & 0xC0 == 0x80 { index += 1 }
            case UInt8(ascii: "["):
                // `[h]`, `[mm]`: hours past a day; `[Red]`, `[>100]`, `[$-419]` say nothing
                let start = index + 1
                while index < bytes.count, bytes[index] != UInt8(ascii: "]") { index += 1 }
                if let letter = [UInt8(ascii: "h"), UInt8(ascii: "m"), UInt8(ascii: "s")].first(where: {
                    $0 == lower(start)
                }), start < index, (start..<min(index, bytes.count)).allSatisfy({ lower($0) == letter }) {
                    hasTime = true
                }
            case UInt8(ascii: ";"): break scan  // the form of a positive number decides
            case UInt8(ascii: "%"): hasPercent = true
            case UInt8(ascii: "g") where reads("general", at: index): index += 6
            case UInt8(ascii: "a") where reads("am/pm", at: index):
                hasTime = true
                index += 4
            case UInt8(ascii: "a") where reads("a/p", at: index):
                hasTime = true
                index += 2
            case UInt8(ascii: "y"), UInt8(ascii: "d"), UInt8(ascii: "g"), UInt8(ascii: "b"): hasDate = true
            case UInt8(ascii: "e"):
                // `0.00E+00`; alone it is a year of an era
                if [UInt8(ascii: "+"), UInt8(ascii: "-")].contains(lower(index + 1)) {
                    index += 1
                } else {
                    hasDate = true
                }
            case UInt8(ascii: "h"), UInt8(ascii: "s"): hasTime = true
            case UInt8(ascii: "m"): hasMonth = true
            default: break
            }
            index += 1
        }
        switch (hasDate || hasMonth && !hasTime, hasTime) {
        case (true, true): return .dateTime
        case (true, false): return .date
        case (false, true): return .time
        case (false, false): return hasPercent ? .percent : .general
        }
    }
}

/// `t="d"`: an ISO 8601 date in a cell. Excel keeps the number that the same date has anywhere else.
enum GridDate {
    /// nil: not a date, or one before the calendar of Excel.
    static func number(_ text: String, uses1904: Bool) -> (value: Double, kind: CompareNumberKind)? {
        var bytes = Array(text.utf8)[...]
        func digits(_ count: Int) -> Int? {
            guard bytes.count >= count, bytes.prefix(count).allSatisfy({ 48...57 ~= $0 }) else { return nil }
            defer { bytes = bytes.dropFirst(count) }
            return bytes.prefix(count).reduce(0) { $0 * 10 + Int($1 - 48) }
        }
        func skips(_ character: UInt8) -> Bool {
            guard bytes.first == character else { return false }
            bytes = bytes.dropFirst()
            return true
        }
        let (dash, colon) = (UInt8(ascii: "-"), UInt8(ascii: ":"))
        var day: Int?
        if bytes.dropFirst(4).first == dash {
            guard let year = digits(4), skips(dash), let month = digits(2), skips(dash), let date = digits(2),
                1...12 ~= month, 1...31 ~= date, let serial = serial(year, month, date, uses1904: uses1904)
            else { return nil }
            day = serial
            if bytes.isEmpty { return (Double(serial), .date) }
            guard skips(UInt8(ascii: "T")) else { return nil }
        }
        guard let hour = digits(2), skips(colon), let minute = digits(2), hour <= 24, minute < 60 else { return nil }
        var seconds = Double(hour * 3600 + minute * 60)
        if skips(colon) {
            guard let second = digits(2), second <= 60 else { return nil }
            seconds += Double(second)
            if skips(UInt8(ascii: ".")) {
                var unit = 0.1
                while let digit = digits(1) {
                    seconds += Double(digit) * unit
                    unit /= 10
                }
            }
        }
        _ = skips(UInt8(ascii: "Z"))
        guard bytes.isEmpty else { return nil }
        return (Double(day ?? 0) + seconds / 86_400, day == nil ? .time : .dateTime)
    }

    private static func serial(_ year: Int, _ month: Int, _ day: Int, uses1904: Bool) -> Int? {
        // days since 1970-01-01, years counted from March
        let shifted = month <= 2 ? year - 1 : year
        let era = shifted / 400
        let ofEra = shifted - era * 400
        let ofYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146_097 + ofEra * 365 + ofEra / 4 - ofEra / 100 + ofYear - 719_468
        if uses1904 {
            let serial = days + 24_107
            return serial >= 0 ? serial : nil
        }
        // the calendar of 1900 has a 29th of February that never was
        let serial = days + 25_569
        return serial >= 61 ? serial : serial >= 1 ? serial - 1 : nil
    }
}
