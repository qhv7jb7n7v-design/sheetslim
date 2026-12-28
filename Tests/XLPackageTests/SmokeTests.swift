import Synchronization
import Testing
import XLPackage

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

/// A counter tells whoever listened when it was made, wherever it is used later; elsewhere nobody listens.
@Test func readingBeatsOnlyForWhoListens() async {
    let beats = Beats()
    let beat: @Sendable () -> Void = { beats.add() }
    let silent = DecompressionBudget(limit: 10)
    await ReadingPulse.$beat.withValue(beat) {
        #expect(silent.consume(1))
        let heard = await Task { DecompressionBudget(limit: 1) }.value
        #expect(heard.consume(1))
        #expect(!heard.consume(1))
    }
    #expect(ReadingPulse.beat == nil)
    #expect(beats.count == 2)
}

private final class Beats: Sendable {
    private let number = Atomic(0)
    var count: Int { number.load(ordering: .relaxed) }
    func add() { number.add(1, ordering: .relaxed) }
}
