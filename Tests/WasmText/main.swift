import XLCore
import XLPackage

// The text of the core under WebAssembly against the text of Foundation (design 9.1, section 2). The same calls, on a
// Mac by Foundation and in the module by `WASIText.swift`:
//
//     swift run wasmtext write > Tests/Fixtures/Unicode/foundation.txt     on a Mac only
//     wasmtext < Tests/Fixtures/Unicode/foundation.txt                     anywhere: silent and 0, or what differs
//
// Every scalar is asked. The table has a line for each that changes; the others must stay as they are.
#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

typealias Rule = @Sendable (String) -> String?

/// What is asked of one text. nil: Foundation refuses it.
let rules: [(name: String, rule: Rule)] = [
    ("fold", { $0.folding(options: .caseInsensitive, locale: nil) }),
    ("nfc", { $0.precomposedStringWithCanonicalMapping }),
    ("trim", { $0.trimmingCharacters(in: .whitespacesAndNewlines) }),
    ("blank", { $0.trimmingCharacters(in: .whitespaces) }),
    ("letter", { String(String.UnicodeScalarView($0.unicodeScalars.filter(CharacterSet.alphanumerics.contains))) }),
    ("quote", { $0.replacingOccurrences(of: "''", with: "'") }),
    ("find", { place($0.range(of: "ab"), $0) }),
    ("findLast", { place($0.range(of: "ab", options: .backwards), $0) }),
    ("decode", { $0.removingPercentEncoding }),
    ("encode", { $0.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abAB09_.-~!$:'()")) }),
    ("stem", { NSString(string: $0).deletingPathExtension }),
    ("macro", { NameBody.callsXLM($0) ? "1" : "0" }),
]
/// Asked of every scalar; the rest only of the texts below.
let scalarRules = ["fold", "nfc", "trim", "blank", "letter"]

func place(_ range: Range<String.Index>?, _ text: String) -> String? {
    range.map {
        "\(text.utf8.distance(from: text.startIndex, to: $0.lowerBound))-"
            + "\(text.utf8.distance(from: text.startIndex, to: $0.upperBound))"
    }
}

func hex(_ text: String) -> String {
    text.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
}

func text(_ hex: Substring) -> String? {
    var result = String.UnicodeScalarView()
    for word in hex.split(separator: " ") {
        guard let scalar = UInt32(word, radix: 16).flatMap(Unicode.Scalar.init) else { return nil }
        result.append(scalar)
    }
    return String(result)
}

func line(_ name: String, _ asked: String, _ answer: String?) -> String {
    "\(name) \(hex(asked)) = \(answer.map(hex) ?? "nil")"
}

func scalars() -> some Sequence<Unicode.Scalar> { (UInt32(0)...0x10FFFF).lazy.compactMap(Unicode.Scalar.init) }

#if os(macOS)
    /// Always the same sequence.
    struct Dice: RandomNumberGenerator {
        var state: UInt64 = 20_261_228
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 31)
        }
    }

    func write() {
        for (name, rule) in rules where scalarRules.contains(name) {
            for scalar in scalars() {
                let asked = String(scalar)
                let answer = rule(asked)
                // most scalars are no letters: for `letter` the line says that one goes, by ranges below
                if name != "letter", answer?.unicodeScalars.elementsEqual(asked.unicodeScalars) != true {
                    print(line(name, asked, answer))
                }
            }
        }
        // the letters, as ranges
        var first: UInt32?
        var last: UInt32 = 0
        for value in UInt32(0)...0x11_0000 {
            let scalar = Unicode.Scalar(value)
            if scalar.map(CharacterSet.alphanumerics.contains) == true {
                first = first ?? value
                last = value
            } else if let start = first {
                print("letters \(String(start, radix: 16)) \(String(last, radix: 16))")
                first = nil
            }
        }
        // every canonical decomposition, and of the syllables of Hangul one in a hundred
        for scalar in scalars() where !(0xAC00...0xD7A3).contains(scalar.value) || scalar.value % 101 == 0 {
            let apart = String(scalar).decomposedStringWithCanonicalMapping
            if !apart.unicodeScalars.elementsEqual(CollectionOfOne(scalar)) {
                print(line("nfc", apart, apart.precomposedStringWithCanonicalMapping))
            }
        }
        var dice = Dice()
        /// `count` texts of the pieces in `pool`.
        func texts(_ names: [String], _ count: Int, _ pool: [String]) {
            for _ in 0..<count {
                let asked = (0..<Int.random(in: 1...7, using: &dice)).map { _ in
                    pool.randomElement(using: &dice) ?? ""
                }.joined()
                for (name, rule) in rules where names.contains(name) { print(line(name, asked, rule(asked))) }
            }
        }
        let marks = [
            "\u{301}", "\u{327}", "\u{345}", "\u{308}", "\u{200D}", "\u{FE0F}", "\u{903}", "\u{1F3FD}", "\u{E33}",
        ]
        texts(
            ["fold", "nfc"], 600,
            ["a", "E", "ß", "İ", "ı", "Σ", "ς", "ﬁ", "é", "\u{1100}", "\u{1161}", "\u{11A8}"] + marks)
        texts(
            ["trim", "blank"], 300, [" ", "\t", "\n", "\r", "\u{A0}", "\u{200B}", "\u{85}", "a", "b", "\u{301}", "\0"])
        texts(["quote"], 400, ["'", "'", "'", "a", "\r", "\n", "é", "\u{301}a"])
        texts(["find", "findLast"], 500, ["a", "b", "ab", "ab", "\0", "\r", "\n", "\u{600}", "\u{AD}"] + marks)
        texts(
            ["decode"], 500,
            ["%", "%2", "%20", "%D0%96", "%d0", "%FF", "%C3%A9", "%00", "a", "Ж", "\u{301}", "%G0", "%+1"])
        texts(["encode"], 200, ["a", "%", " ", "Ж", "é", "\u{1F468}", "'", "/", "\0"])
        texts(["stem"], 300, ["a", ".", ".", "xlsx", " ", "Ж", "-"])
        texts(
            ["macro"], 1500,
            [
                "GET.", "get.", "GET.CELL", "EVALUATE", "evaluate", "_xlfn.", "_xl", "_xlſK.", ".", "(", "(", "(", " ",
                "\u{85}", "\u{1C}", "\u{A0}", "\u{200B}", "a", "ſ", "\u{212A}", "9", "Ж", "\u{301}", "\u{200D}", "'",
                "+",
                "²", "٣", "_", "‿",
            ])
    }
#endif

/// Everything that is not as the table says; the count of its lines.
func check() -> Int {
    let byName = Dictionary(uniqueKeysWithValues: rules.map { ($0.name, $0.rule) })
    var differences = 0
    var lines = 0
    func differs(_ words: String) {
        differences += 1
        if differences <= 40 { print(words) }
    }
    var changed: [String: Set<UInt32>] = [:]
    var letters: Set<UInt32> = []
    while let read = readLine() {
        lines += 1
        if read.hasPrefix("letters ") {
            let ends = read.split(separator: " ").dropFirst().compactMap { UInt32($0, radix: 16) }
            guard ends.count == 2, ends[0] <= ends[1] else {
                differs("not a line of the table: \(read)")
                continue
            }
            letters.formUnion(ends[0]...ends[1])
            continue
        }
        let halves = read.split(separator: "=", omittingEmptySubsequences: false)
        guard halves.count == 2, let end = halves[0].firstIndex(of: " "), let asked = text(halves[0][end...]),
            let rule = byName[String(halves[0][..<end])]
        else {
            differs("not a line of the table: \(read)")
            continue
        }
        let name = String(halves[0][..<end])
        let answer = line(name, asked, rule(asked))
        if answer != read { differs("\(read), here: \(answer)") }
        if asked.unicodeScalars.count == 1, let scalar = asked.unicodeScalars.first {
            changed[name, default: []].insert(scalar.value)
        }
    }
    if lines < 10_000 { differs("the table has only \(lines) lines") }
    for scalar in scalars() {
        let asked = String(scalar)
        if CharacterSet.alphanumerics.contains(scalar) != letters.contains(scalar.value) {
            differs("letter \(hex(asked))")
        }
        for name in scalarRules where name != "letter" && changed[name]?.contains(scalar.value) != true {
            let answer = byName[name]?(asked)
            if answer?.unicodeScalars.elementsEqual(asked.unicodeScalars) != true {
                differs("no line for it, here: \(line(name, asked, answer))")
            }
        }
    }
    if differences > 0 { print("\(differences) differences") }
    return differences
}

#if os(macOS)
    if CommandLine.arguments.dropFirst().first == "write" {
        write()
        exit(0)
    }
#endif
exit(check() == 0 ? 0 : 1)
