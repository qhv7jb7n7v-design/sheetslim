import Foundation
import Testing

@testable import XLCore

/// `callsXLMByHand` is what WebAssembly has instead of the regular expression (design 9.1, section 2).
struct NameBodyXLMTests {
    @Test(arguments: [
        ("GET.CELL(6,A1)", true), ("get.cell (6,A1)", true), ("_xlfn.GET.WORKBOOK(1)", true), ("EVALUATE(A1)", true),
        ("_xlfn._xlws.evaluate\u{85}(A1)", true), ("1+EVALUATE\u{1C}\n (A1)", true), ("\"EVALUATE(\"", true),
        ("GET._xlfn.EVALUATE(A1)", false), ("MYEVALUATE(A1)", false), (".EVALUATE(A1)", false), ("ÉGET.CELL(1)", false),
        ("_EVALUATE(A1)", false), ("EVALUATE A1", false), ("GET.(1)", false), ("GET.CELL2(1)", false),
        ("GET.ſ(1)", true), ("_xl\u{212A}.EVALUATE(1)", true), ("_xl.GET.A.(1)", true), ("x_xl.EVALUATE(1)", false),
        ("EVALUATE", false), ("GET.", false), ("", false),
    ])
    func `both read a body the same`(_ body: String, _ expected: Bool) {
        #expect(NameBody.callsXLM(body) == expected)
        #expect(NameBody.callsXLMByHand(body) == expected)
    }

    /// In front of the function, before the bracket and inside the name. Of the ideographs and of planes without letters
    /// one in 101: they are all alike.
    @Test func `both take every scalar for the same`() {
        var different: [String] = []
        let alike: [ClosedRange<UInt32>] = [0x3400...0x9FFF, 0xAC00...0xF8FF, 0x20000...0xE0000, 0xE0200...0x10FFFF]
        for scalar in (UInt32(0)...0x10FFFF).lazy.compactMap(Unicode.Scalar.init) {
            if scalar.value % 101 != 0, alike.contains(where: { $0.contains(scalar.value) }) { continue }
            // what Unicode 16 and later have added two libraries may know or not; the private use is Apple's
            guard let age = scalar.properties.age, age.major < 16, scalar.properties.generalCategory != .privateUse
            else { continue }
            for body in ["\(scalar)EVALUATE(1)", "EVALUATE\(scalar)(1)", "GET.A\(scalar)B(1)"]
            where NameBody.callsXLM(body) != NameBody.callsXLMByHand(body) {
                different.append(String(scalar.value, radix: 16))
            }
        }
        #expect(different.isEmpty)
    }

    @Test func `both read random bodies the same`() {
        let pieces = [
            "GET.", "get.", "GET.CELL", "EVALUATE", "evaluate", "_xlfn.", "_xl", "_xlſK.", ".", "(", "(", " ", "\u{85}",
            "\u{A0}", "a", "ſ", "9", "Ж", "\u{301}", "\u{200D}", "'", "²", "_",
        ]
        for _ in 0..<20_000 {
            let body = (0..<Int.random(in: 1...8)).compactMap { _ in pieces.randomElement() }.joined()
            #expect(NameBody.callsXLM(body) == NameBody.callsXLMByHand(body), "\(body)")
        }
    }
}
