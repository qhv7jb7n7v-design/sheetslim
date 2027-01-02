import XLCore

/// Values, formulas and texts of a workbook in the words of a person (design 10.1, section 7): as Excel shows them, but
/// two values that differ never look the same.
struct CompareValues {
    /// Of a shown text, in characters.
    static let textLimit = 200
    /// Of two long texts that differ far from their beginning: so much of the beginning is shown, and so much of what
    /// is equal in front of the first difference.
    private static let head = 40, lead = 40

    let localizer: Localizer

    init(_ localizer: Localizer) { self.localizer = localizer }

    private var isRussian: Bool { localizer.language == .ru }

    private func string(_ key: String, _ texts: String...) -> String {
        localizer.string("compare.value." + key, texts.map { .literal($0) })
    }

    var empty: String { string("empty") }

    // MARK: one value

    /// The whole cell: a formula with its result.
    func full(_ cell: CompareCell) -> String {
        guard let formula = cell.formula else { return value(cell) }
        return withResult(Self.cut(Self.formula(formula)), of: cell)
    }

    /// Among other cells of a row: a formula must be seen, and leave room for the others.
    func brief(_ cell: CompareCell) -> String {
        guard let formula = cell.formula else { return value(cell) }
        return withResult(Self.cut(Self.formula(formula), 60), of: cell)
    }

    func value(_ cell: CompareCell) -> String { Self.cut(text(cell, .usual)) }

    func withResult(_ formula: String, of cell: CompareCell, _ result: String? = nil) -> String {
        cell.value == .empty ? formula : string("formula", formula, result ?? value(cell))
    }

    /// The prefixes are for the file only: in Excel the function has none.
    static func formula(_ text: String) -> String {
        var shown = text
        for prefix in ["_xlfn.", "_xlws.", "_xlpm."] { shown = shown.replacing(prefix, with: "") }
        return "=" + TextSafety.line(shown)
    }

    // MARK: two values

    /// Two values side by side. `isSpacing`: two texts with the same letters, so the signs between them are shown.
    struct Pair: Equatable {
        var before, after: String
        var isSpacing = false
    }

    func pair(_ old: CompareCell, _ new: CompareCell) -> Pair {
        if case .text(let before) = old.value, case .text(let after) = new.value { return texts(before, after) }
        for precision in Precision.allCases where !Self.isNumberAsText(old, new) && !Self.isNumberAsText(new, old) {
            let (before, after) = (text(old, precision), text(new, precision))
            if before != after || old.value == new.value {
                return Pair(before: Self.cut(before), after: Self.cut(after))
            }
        }
        func named(_ cell: CompareCell) -> String {
            if case .text(let text) = cell.value { return string("asText", Self.cut(TextSafety.line(text))) }
            return value(cell)
        }
        return Pair(before: named(old), after: named(new))
    }

    /// 1250 typed as text and the number 1250: without a word about it nobody sees what changed.
    private static func isNumberAsText(_ first: CompareCell, _ second: CompareCell) -> Bool {
        guard case .text(let text) = first.value, case .number = second.value, text.utf8.count < 40 else {
            return false
        }
        let digits = String(String.UnicodeScalarView(letters(text))).replacing(",", with: ".")
        return Double(digits) != nil
    }

    func texts(_ before: String, _ after: String) -> Pair {
        let isSpacing = before != after && Self.letters(before).elementsEqual(Self.letters(after))
        if isSpacing {
            let (old, new) = Self.cut(Self.withSigns(before), Self.withSigns(after))
            return Pair(before: string("quoted", old), after: string("quoted", new), isSpacing: true)
        }
        let (old, new) = Self.cut(TextSafety.line(before), TextSafety.line(after))
        return Pair(before: old.isEmpty ? empty : old, after: new.isEmpty ? empty : new)
    }

    func formulas(_ before: String, _ after: String) -> (String, String) {
        let (old, new) = (Self.formula(before), Self.formula(after))
        // only the prefix differs
        return old == new ? Self.cut("=" + TextSafety.line(before), "=" + TextSafety.line(after)) : Self.cut(old, new)
    }

    private static func letters(_ text: String) -> some Sequence<Unicode.Scalar> {
        text.unicodeScalars.lazy.filter { !$0.properties.isWhitespace && $0.value != 0x200B }
    }

    /// Line breaks, tabs and no-break spaces as signs, those of Word.
    private static func withSigns(_ text: String) -> String {
        var shown = String.UnicodeScalarView()
        var last: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n" where last == "\r": break
            case "\n", "\r", "\u{2028}", "\u{2029}": shown.append("\u{21B5}")
            case "\t": shown.append("\u{21E5}")
            case "\u{A0}", "\u{202F}", "\u{200B}": shown.append("\u{B0}")
            default: shown.append(scalar)
            }
            last = scalar
        }
        return TextSafety.line(String(shown))
    }

    // MARK: long texts

    static func cut(_ text: String, _ limit: Int = textLimit) -> String {
        guard let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex), end < text.endIndex
        else { return text }
        return String(text[..<end]) + "\u{2026}"
    }

    /// The first difference is seen in both: where it is far, the beginning, an ellipsis and the text around it. By
    /// characters, so that none is cut in two.
    static func cut(_ before: String, _ after: String) -> (String, String) {
        guard before.utf8.count > textLimit || after.utf8.count > textLimit else { return (before, after) }
        let (old, new) = (Array(before), Array(after))
        let common = zip(old, new).prefix { $0 == $1 }.count
        let isFar = common > textLimit - lead
        let start = isFar ? common - lead : 0
        func window(_ text: [Character]) -> String {
            let end = min(text.count, start + (isFar ? textLimit - head : textLimit))
            return (isFar ? String(text[..<head]) + "\u{2026}" : "") + String(text[start..<end])
                + (end < text.count ? "\u{2026}" : "")
        }
        return (window(old), window(new))
    }

    // MARK: numbers

    /// From what Excel shows to what the file holds: the next one is taken when two values look the same.
    private enum Precision: CaseIterable { case usual, fine, exact }

    private func text(_ cell: CompareCell, _ precision: Precision) -> String {
        switch cell.value {
        case .empty: empty
        case .text(let text): text.isEmpty ? empty : TextSafety.line(text)
        case .boolean(let value): string(value ? "true" : "false")
        case .error(let code): isRussian ? Self.russianErrors[code] ?? TextSafety.line(code) : TextSafety.line(code)
        case .number(let number): text(number, cell.numberKind, precision)
        }
    }

    private static let russianErrors = [
        "#NUM!": "#ЧИСЛО!", "#N/A": "#Н/Д", "#DIV/0!": "#ДЕЛ/0!", "#REF!": "#ССЫЛКА!", "#NAME?": "#ИМЯ?",
        "#VALUE!": "#ЗНАЧ!", "#NULL!": "#ПУСТО!",
    ]

    private func text(_ number: Double, _ kind: CompareNumberKind, _ precision: Precision) -> String {
        // Excel keeps 15 digits
        let digits = precision == .usual ? 15 : 17
        switch kind {
        case .percent: return DecimalText(number, digits: digits, shift: 2).text(isRussian) + "%"
        case .date, .time, .dateTime:
            if precision != .exact, let date = Self.moment(number) { return text(date, kind, precision) }
        case .general: break
        }
        return DecimalText(number, digits: digits).text(isRussian)
    }

    // MARK: dates

    private struct Moment {
        /// Of the 1900 system: 1 is the first of January 1900.
        var day: Int
        var second: Int
    }

    /// Nil: Excel shows no date for such a number.
    private static func moment(_ number: Double) -> Moment? {
        guard number >= 0, number < 2_958_466 else { return nil }
        let seconds = Int((number * 86_400).rounded())
        return Moment(day: seconds / 86_400, second: seconds % 86_400)
    }

    private func text(_ moment: Moment, _ kind: CompareNumberKind, _ precision: Precision) -> String {
        func two(_ number: Int) -> String { (number < 10 ? "0" : "") + String(number) }
        func clock(_ second: Int, _ hours: Int) -> String {
            let text = two(hours) + ":" + two(second / 60 % 60)
            return second % 60 == 0 && precision == .usual ? text : text + ":" + two(second % 60)
        }
        // a duration: 1.5 is 36 hours
        if kind == .time, moment.day < 1_000 {
            return clock(moment.second, moment.day * 24 + moment.second / 3_600)
        }
        let (year, month, day) = Self.civil(moment.day)
        let date =
            isRussian ? "\(two(day)).\(two(month)).\(year)" : "\(year)-\(two(month))-\(two(day))"
        if kind == .date, precision == .usual || moment.second == 0 { return date }
        return date + " " + clock(moment.second, moment.second / 3_600)
    }

    private static func civil(_ serial: Int) -> (year: Int, month: Int, day: Int) {
        // Excel has a day 0 and a 29 February 1900
        if serial == 0 { return (1900, 1, 0) }
        if serial == 60 { return (1900, 2, 29) }
        // days since 0000-03-01, in the eras of the Gregorian calendar
        let days = serial + (serial < 60 ? 1 : 0) - 25_569 + 719_468
        let era = days / 146_097
        let dayOfEra = days % 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shifted = (5 * dayOfYear + 2) / 153
        let month = shifted < 10 ? shifted + 3 : shifted - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, dayOfYear - (153 * shifted + 2) / 5 + 1)
    }
}

/// A number written out in decimal digits. Not a formatter of Foundation: what it gives depends on the system.
private struct DecimalText {
    private var isNegative: Bool
    private var digits: [UInt8] = []
    /// Where the point stands: after so many digits.
    private var point = 0
    private let fallback: String?

    /// - Parameter shift: so many places to the left: a percentage.
    init(_ number: Double, digits limit: Int, shift: Int = 0) {
        isNegative = number < 0
        fallback = number.isFinite ? nil : "\(number)"
        guard number.isFinite, number != 0 else { return }
        // the fewest digits that give the number back: "1234.5", "1e-07"
        let parts = "\(number.magnitude)".split(separator: "e")
        let mantissa = (parts.first ?? "").split(separator: ".", omittingEmptySubsequences: false)
        let whole = mantissa.first ?? ""
        digits = (whole + (mantissa.count > 1 ? mantissa[1] : "")).utf8.map { $0 - 48 }
        point = whole.count + shift + (parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
        let zeros = digits.prefix { $0 == 0 }.count
        digits.removeFirst(zeros)
        point -= zeros
        if digits.count > limit { round(to: limit) }
        while digits.last == 0 { digits.removeLast() }
    }

    private mutating func round(to limit: Int) {
        let isUp = digits[limit] >= 5
        digits.removeLast(digits.count - limit)
        guard isUp else { return }
        var place = limit - 1
        while place >= 0, digits[place] == 9 {
            digits[place] = 0
            place -= 1
        }
        if place >= 0 {
            digits[place] += 1
        } else {
            digits.insert(1, at: 0)
            point += 1
        }
    }

    func text(_ isRussian: Bool) -> String {
        if let fallback { return fallback }
        guard !digits.isEmpty else { return "0" }
        func string(_ digits: some Sequence<UInt8>) -> String {
            String(decoding: digits.map { $0 + 48 }, as: UTF8.self)
        }
        let sign = isNegative ? "-" : ""
        let separator = isRussian ? "," : "."
        // Excel too leaves the plain form there
        guard (-8...21).contains(point) else {
            let exponent = point - 1
            let rest = digits.dropFirst()
            let size = exponent.magnitude < 10 ? "0\(exponent.magnitude)" : "\(exponent.magnitude)"
            return sign + string(digits.prefix(1)) + (rest.isEmpty ? "" : separator + string(rest)) + "E"
                + (exponent < 0 ? "-" : "+") + size
        }
        let zeros = [UInt8](repeating: 0, count: max(0, point < 0 ? -point : point - digits.count))
        let whole = point <= 0 ? [0] : Array(digits.prefix(point)) + (point > digits.count ? zeros : [])
        let fraction = point <= 0 ? zeros + digits : Array(digits.dropFirst(point))
        return sign + Self.grouped(string(whole), by: isRussian ? "\u{A0}" : ",")
            + (fraction.isEmpty ? "" : separator + string(fraction))
    }

    /// Four digits stay together: 2026 is mostly a year.
    private static func grouped(_ digits: String, by separator: String) -> String {
        guard digits.count > 4 else { return digits }
        var text = ""
        for (place, digit) in digits.enumerated() {
            if place > 0, (digits.count - place) % 3 == 0 { text += separator }
            text.append(digit)
        }
        return text
    }
}
