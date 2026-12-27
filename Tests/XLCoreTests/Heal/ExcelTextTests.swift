import Testing

@testable import XLCore

@Suite struct ExcelTextTests {
    @Test func oneUnitAtATime() {
        #expect(ExcelText.shown("Total") == "Total")
        #expect(ExcelText.shown("_x0041_bc") == "Abc")
        #expect(ExcelText.shown("a_x0009_b_x000A_") == "a\tb\n")
        // what one pass gives is not read again
        #expect(ExcelText.shown("_x005F_x0041_") == "_x0041_")
        #expect(ExcelText.shown("_x005f_") == "_")
        #expect(ExcelText.shown("_x0041__x0042_") == "AB")
        #expect(ExcelText.shown("Ж_x0416_") == "ЖЖ")
    }

    @Test func noEscape() {
        for text in ["", "_", "_x", "_x0041", "_x00G1_", "x0041_", "_x004_", "__x_", "_X41_"] {
            #expect(ExcelText.shown(text) == text)
        }
    }

    @Test func pairsOfSurrogates() {
        #expect(ExcelText.shown("_xD83D__xDE00_") == "\u{1F600}")
        #expect(ExcelText.shown("_xD83D_") == nil)
        #expect(ExcelText.shown("_xDE00__xD83D_") == nil)
        #expect(ExcelText.shown("_xD83D_a_xDE00_") == nil)
    }

    /// Nobody has seen what Excel makes of these.
    @Test func doubtful() {
        #expect(ExcelText.shown("_X0041_") == nil)
        #expect(ExcelText.shown("a_x0000_b") == nil)
    }

    /// The check after healing finds a name by the spellings of `L2StyleText`.
    @Test(arguments: ["Total", "_x0041_bc", "_x005F_x0041_", "_x00G1_", "__x0041_", "_x0041__x0042_", "Ж_x0416_", "_x"])
    func theCheckReadsTheSame(_ text: String) {
        #expect(ExcelText.shown(text) == L2StyleText(text).spellings.last)
    }

    @Test func soleNames() {
        var names = SoleNames<Int>()
        for (name, scope) in [("Total", 0), ("TOTAL", 1), ("Rate", 0), ("rate", 0)] { names.add(name, in: scope) }
        #expect(names.isSole("total", in: 0))
        #expect(names.isSole("Total", in: 1))
        #expect(!names.isSole("Rate", in: 0))
        #expect(!names.isSole("Other", in: 0))
    }
}
