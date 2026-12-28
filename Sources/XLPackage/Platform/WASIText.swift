// What the core takes from Foundation beside FoundationEssentials, for WebAssembly (ADR-0016, design 9.1, section 2):
// the whole Foundation brings 37 MB of ICU. Same names, so nobody who calls them has an `#if`; same answers, which
// `Tests/WasmText` proves over every scalar against a table written by Foundation on a Mac.
#if os(WASI)
    // memchr, memmove and the like: Foundation exports the C library, FoundationEssentials does not
    @_exported import WASILibc
    import FoundationEssentials
    // NFC of the standard library
    @_spi(_Unicode) import Swift

    /// The few sets the core asks for.
    package struct CharacterSet: Sendable {
        private let isMember: @Sendable (Unicode.Scalar) -> Bool

        package init(charactersIn text: String) {
            let scalars = Set(text.unicodeScalars)
            isMember = { scalars.contains($0) }
        }

        private init(_ isMember: @escaping @Sendable (Unicode.Scalar) -> Bool) { self.isMember = isMember }

        package func contains(_ scalar: Unicode.Scalar) -> Bool { isMember(scalar) }

        /// U+200B is a blank in Foundation, though not in Unicode since 4.0.1.
        package static let whitespaces = CharacterSet {
            $0.value == 0x09 || $0.value == 0x200B || $0.properties.generalCategory == .spaceSeparator
        }

        package static let whitespacesAndNewlines = CharacterSet {
            (0x0A...0x0D).contains($0.value) || $0.value == 0x85 || (0x2028...0x2029).contains($0.value)
                || whitespaces.contains($0)
        }

        /// Letters, marks and numbers, except for blocks the data of Foundation has not got.
        package static let alphanumerics = CharacterSet {
            switch $0.value {
            case 0x105C0...0x105F3, 0x17000...0x187FF, 0x18D00...0x18D1E: return false
            default: break
            }
            switch $0.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark,
                .spacingMark, .enclosingMark, .decimalNumber, .letterNumber, .otherNumber:
                return true
            default: return false
            }
        }
    }

    /// The name of a file without its extension; the one thing asked of the class.
    package struct NSString {
        private let text: String
        package init(string: String) { text = string }

        package var deletingPathExtension: String {
            guard let dot = text.lastIndex(of: "."), text.index(after: dot) != text.endIndex,
                text[..<dot].contains(where: { $0 != "." }),
                !text[dot...].contains("/"), !text[dot...].contains(" ")
            else { return text }
            return String(text[..<dot])
        }
    }

    package struct TextSearchOptions: OptionSet, Sendable {
        package let rawValue: Int
        package init(rawValue: Int) { self.rawValue = rawValue }
        package static let backwards = TextSearchOptions(rawValue: 1)
    }

    package struct TextFoldingOptions: OptionSet, Sendable {
        package let rawValue: Int
        package init(rawValue: Int) { self.rawValue = rawValue }
        package static let caseInsensitive = TextFoldingOptions(rawValue: 1)
    }

    extension StringProtocol {
        /// By characters, as Foundation: a pattern whose last letter carries a mark is not found.
        package func range(of pattern: String, options: TextSearchOptions = []) -> Range<String.Index>? {
            let found = String(self).ranges(of: pattern)
            guard let range = options.contains(.backwards) ? found.last : found.first else { return nil }
            // the offsets are those of `self` even when it is a part of another text
            let text = String(self).utf8
            let start = utf8.index(
                utf8.startIndex, offsetBy: text.distance(from: text.startIndex, to: range.lowerBound))
            return start..<utf8.index(start, offsetBy: text.distance(from: range.lowerBound, to: range.upperBound))
        }

        /// The same but for marks right after the pattern, where Foundation is of two minds. For `''` in the audit of an
        /// anonymized copy, which no module makes.
        package func replacingOccurrences(of pattern: String, with replacement: String) -> String {
            String(self).replacing(pattern, with: replacement)
        }

        package var precomposedStringWithCanonicalMapping: String {
            // the vowels of Kirat Rai, Unicode 16, which Foundation does not put together
            let unknown: ClosedRange<Unicode.Scalar> = "\u{16D63}"..."\u{16D6A}"
            var result = String.UnicodeScalarView()
            var rest = String(self).unicodeScalars[...]
            while !rest.isEmpty {
                let end = rest.firstIndex(where: unknown.contains) ?? rest.endIndex
                for scalar in String(rest[..<end])._nfc { result.append(scalar) }
                rest = rest[end...]
                if let scalar = rest.popFirst() { result.append(scalar) }
            }
            return String(result)
        }

        /// Full case folding, scalar by scalar: `lowercased()` keeps "ß", "ς" and the ligatures. The mappings there and
        /// back give it for all but ten scalars, which Foundation leaves alone.
        package func folding(options: TextFoldingOptions, locale: Never?) -> String {
            guard options.contains(.caseInsensitive) else { return String(self) }
            func mapped(_ text: String, _ mapping: KeyPath<Unicode.Scalar.Properties, String>) -> String {
                var result = String.UnicodeScalarView()
                for scalar in text.unicodeScalars {
                    result.append(contentsOf: scalar.properties[keyPath: mapping].unicodeScalars)
                }
                return String(result)
            }
            var result = String.UnicodeScalarView()
            for scalar in unicodeScalars {
                switch scalar.value {
                case 0x41...0x5A: result.append(Unicode.Scalar(UInt8(scalar.value) | 0x20))
                case ..<0x80, 0x0131, 0x1C80...0x1C88: result.append(scalar)
                default:
                    let folded = mapped(
                        mapped(scalar.properties.lowercaseMapping, \.uppercaseMapping), \.lowercaseMapping)
                    result.append(contentsOf: folded.unicodeScalars)
                }
            }
            return String(result)
        }

        /// nil for a broken escape or bytes that are no UTF-8, as in Foundation.
        package var removingPercentEncoding: String? {
            func digit(_ byte: UInt8) -> UInt8? {
                switch byte {
                case 0x30...0x39: byte - 0x30
                case 0x41...0x46: byte - 0x41 + 10
                case 0x61...0x66: byte - 0x61 + 10
                default: nil
                }
            }
            var bytes: [UInt8] = []
            var rest = Array(utf8)[...]
            while let byte = rest.popFirst() {
                guard byte == UInt8(ascii: "%") else {
                    bytes.append(byte)
                    continue
                }
                guard let high = rest.popFirst().flatMap(digit), let low = rest.popFirst().flatMap(digit)
                else { return nil }
                bytes.append(high << 4 | low)
            }
            return String(validating: bytes, as: UTF8.self)
        }

        /// Only ASCII can stay as it is, as in Foundation.
        package func addingPercentEncoding(withAllowedCharacters allowed: CharacterSet) -> String? {
            let digits = Array("0123456789ABCDEF".utf8)
            var bytes: [UInt8] = []
            for byte in utf8 {
                if byte < 0x80, allowed.contains(Unicode.Scalar(byte)) {
                    bytes.append(byte)
                } else {
                    bytes += [UInt8(ascii: "%"), digits[Int(byte >> 4)], digits[Int(byte & 15)]]
                }
            }
            return String(decoding: bytes, as: UTF8.self)
        }

        package func trimmingCharacters(in set: CharacterSet) -> String {
            let scalars = String(self).unicodeScalars
            guard let first = scalars.firstIndex(where: { !set.contains($0) }),
                let last = scalars.lastIndex(where: { !set.contains($0) })
            else { return "" }
            return String(scalars[first...last])
        }
    }
#endif
