import Synchronization
import Testing

@testable import XLPackage

@Suite struct PackageSmokeTests {
    @Test func systemLibrariesLink() {
        NativeLibraries.checkLibXML2()
        #expect(!NativeLibraries.zlibVersion.isEmpty)
    }

    @Test func budgetStopsAtLimit() {
        let budget = DecompressionBudget(limit: 10)
        #expect(budget.consume(10))
        #expect(!budget.consume(1))
    }
}

/// A counter tells its listener of every piece, and so does one made from it; without a listener nobody hears.
@Test func aCounterTellsItsListener() {
    let beats = Beats()
    let heard = DecompressionBudget(limit: 1) { beats.add() }
    #expect(DecompressionBudget(limit: 10).consume(1))
    #expect(heard.consume(1))
    #expect(!heard.consume(1))
    #expect(beats.count == 2)
    #expect(heard.anew(limit: 5).consume(5))
    #expect(beats.count == 3)
    #expect(!heard.consume(1))
}

private final class Beats: Sendable {
    private let number = Atomic(0)
    var count: Int { number.load(ordering: .relaxed) }
    func add() { number.add(1, ordering: .relaxed) }
}
