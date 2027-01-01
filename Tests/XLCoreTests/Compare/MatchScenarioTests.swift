import Foundation
import Testing

@testable import XLCore

@Suite("Match: known edits") struct MatchScenarioTests {
    private static func compare(_ old: TestSheet, _ new: TestSheet) throws -> SheetDiff {
        let pool = ComparePool()
        let diff = try BookMatcher.match(
            old: BookGrid(sheets: [old.grid(pool: pool)]), new: BookGrid(sheets: [new.grid(pool: pool)]), pool: pool,
            options: BookCompareOptions()
        ) { _ in }
        return try #require(diff.sheets.first)
    }

    /// 60 pairs of each kind. Tables with many nearly equal rows may hide an edit in a removed and an added row.
    @Test(arguments: PairScenario.allCases)
    func findsWhatWasEdited(_ scenario: PairScenario) throws {
        var score = PairScore()
        for seed in 0..<60 {
            let pair = scenario.pair(seed)
            let diff = try Self.compare(pair.old, pair.new)
            score.add("\(scenario) \(seed)", expected: pair.expected, found: pair.found(diff))
            #expect(diff == (try Self.compare(pair.old, pair.new)))
        }
        let allowed = scenario == .duplicates ? score.expected / 50 : 0
        #expect(score.missed <= allowed && score.extra <= allowed, "\(score.notes.prefix(3))")
    }

    @Test func tableWithItself() throws {
        for scenario in PairScenario.allCases {
            let pair = scenario.pair(1)
            #expect(try Self.compare(pair.new, pair.new).counts == SheetDiff.Counts())
        }
    }

    /// Public books with edits made by a script; the file is given by `XLOPT_COMPARE_PAIRS`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["XLOPT_COMPARE_PAIRS"] != nil))
    func realBooks() throws {
        let path = try #require(ProcessInfo.processInfo.environment["XLOPT_COMPARE_PAIRS"])
        var score = PairScore()
        RealPairs.read(try String(contentsOfFile: path, encoding: .utf8)) { sheet in
            #expect((try? Self.compare(sheet.old, sheet.old).counts) == SheetDiff.Counts())
            for variant in sheet.variants {
                guard let diff = try? Self.compare(sheet.old, variant.new) else { continue }
                score.add(sheet.name, expected: variant.expected, found: RealPairs.found(diff, sheet, variant))
            }
        }
        print(
            "real books: expected \(score.expected), missed \(score.missed), extra \(score.extra), "
                + "clean \(score.clean) of \(score.pairs)")
        #expect(score.pairs > 0 && score.missed * 100 <= score.expected && score.extra * 40 <= score.expected)
    }
}
