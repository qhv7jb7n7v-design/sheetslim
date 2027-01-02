import Foundation
import Testing
import XLCore
import XLReport

@testable import XLApp

/// The queue, the choice and the result of the batch (design 8.1).
/// CI runs the suite apart from the busy ones (`CLOCK_TESTS` in `ci.yml`).
@MainActor @Suite(.timeLimit(.minutes(10))) struct BatchModelTests {
    typealias Bench = BatchBench

    // MARK: The analysis

    @Test func twoHundredWorkbooksGoThroughInTheOrderOfTheListTwoAtOnce() async {
        let files = (0..<200).map { Bench.file("\($0).xlsx", size: Int64($0)) }
        let bench = Bench(files)
        await bench.analyze()
        #expect(bench.isChoosing && bench.snapshot.step == .found && bench.snapshot.intake.innerFolders == 1)
        #expect(bench.snapshot.books.map(\.name) == files.map(\.name))
        #expect(bench.snapshot.included.count == 200 && bench.snapshot.toWrite == 200)
        #expect(bench.questionRuns == 1)

        await bench.write()
        #expect(bench.result?.entries.map(\.name) == files.map(\.name))
        #expect(bench.result?.entries.allSatisfy(\.outcome.isWritten) == true)
        #expect(bench.result?.wasCancelled == false && bench.result?.stoppedBy == nil)
        #expect(bench.result?.originalsVerified == true && bench.result?.folder == Bench.folder)
        #expect(bench.worker.most <= 2)
        #expect(bench.log.now.needed == [(0..<200).reduce(0, +)])
        #expect(bench.log.now.removed.isEmpty && bench.awake == 0 && bench.awakeTimes == 2)
        #expect(Set(bench.worker.written.map(\.target.path)).count == 200)
    }

    @Test func theSecondWorkbookDoesNotWaitForTheFirstAndTheOrderStays() async throws {
        let bench = Bench(Bench.files("a", "b", "c"))
        bench.worker.hold("a", "c")
        bench.start()
        #expect(bench.model.isWorking && !bench.model.isWriting)
        #expect(try await until { bench.worker.inWork == ["a", "c"] })
        #expect(try await until { bench.snapshot.books.map(\.name) == ["b"] })
        #expect(bench.progress?.names == ["a", "c"] && bench.progress?.done == 1 && bench.progress?.total == 3)
        #expect(bench.awake == 1)
        bench.worker.release("c")
        #expect(try await until { bench.snapshot.books.map(\.name) == ["b", "c"] })
        bench.worker.release("a")
        await bench.model.task?.value
        #expect(bench.snapshot.books.map(\.name) == ["a", "b", "c"])
        #expect(bench.worker.most == 2 && !bench.model.isWorking)
    }

    @Test func theProgressIsByBytesAndNeverGoesBack() async throws {
        let bench = Bench([Bench.file("big", size: 75), Bench.file("small", size: 25)])
        bench.worker.hold("big", "small")
        bench.start()
        #expect(try await until { bench.worker.inWork.count == 2 })
        await bench.worker.tell("big", 0.4)
        bench.model.publish()
        #expect(abs((bench.progress?.fraction ?? 0) - 0.3) < 1e-9)
        for wrong in [0.1, -1, .nan] { await bench.worker.tell("big", wrong) }
        bench.model.publish()
        #expect(abs((bench.progress?.fraction ?? 0) - 0.3) < 1e-9)
        await bench.worker.tell("small", 7)
        bench.model.publish()
        #expect(abs((bench.progress?.fraction ?? 0) - 0.55) < 1e-9)
        bench.model.shutDown()
        await bench.model.task?.value
    }

    /// Without a tick of the clock nothing but the work itself moves the batch on.
    @Test func theStepsDoNotDependOnTheRefreshOfTheScreen() async {
        let bench = Bench(Bench.files("a", "b"), refresh: .seconds(3600))
        await bench.analyze()
        #expect(bench.isChoosing)
        await bench.write()
        #expect(bench.result?.entries.count == 2)
    }

    @Test func aFolderWithoutWorkbooksAndAnAnswerThatIsMissing() async {
        let empty = Bench([])
        await empty.analyze()
        #expect(empty.isChoosing && empty.snapshot.books.isEmpty && empty.snapshot.toWrite == 0)
        await empty.write()
        #expect(empty.isChoosing && empty.log.now.made == 0)

        let bench = Bench(Bench.files("a", "b"), BatchStandIn(silent: ["a"]))
        await bench.analyze()
        #expect(bench.snapshot.books.map(\.verdict).first == .skipped(.unreadable))
        #expect(bench.snapshot.included.count == 1)
    }

    // MARK: The choice

    @Test func copiesOfOursAndWorkbooksWithoutAPlanAreNotTicked() async throws {
        let bench = Bench(
            Bench.files("a", "compact", "skipped") + [Bench.file("a (optimized)", looksLikeCopy: true)],
            BatchStandIn(verdicts: ["compact": .compact, "skipped": .skipped(.needsRepair)]))
        await bench.analyze()
        let (a, copy) = (try #require(bench.id("a")), try #require(bench.id("a (optimized)")))
        #expect(bench.snapshot.included == [a])
        bench.model.perform(.includeBook(try #require(bench.id("compact")), true))
        bench.model.perform(.includeBook(try #require(bench.id("skipped")), true))
        #expect(bench.snapshot.included == [a])
        bench.model.perform(.includeBook(copy, true))
        #expect(bench.snapshot.included == [a, copy] && bench.snapshot.toWrite == 2)
        bench.model.perform(.includeBook(a, false))
        await bench.write()
        #expect(bench.result?.entries.map(\.name) == ["a (optimized)"])
    }

    @Test func aTickOfAWorkbookLeftOutIsRememberedButNotWritten() async throws {
        let bench = Bench(
            Bench.files("plain", "names"), BatchStandIn(verdicts: ["names": .ready(BatchStandIn.plan(.names))]))
        await bench.analyze()
        let book = try #require(bench.id("names"))
        bench.model.perform(.next)
        #expect(bench.snapshot.step == .permissions && bench.snapshot.ticked.isEmpty)
        bench.model.perform(.tick(.names, true))
        bench.model.perform(.tick(.rules, true))  // nobody asked
        #expect(bench.snapshot.ticked == [.names] && bench.questionRuns == 1)

        bench.model.perform(.includeBook(book, false))
        #expect(bench.snapshot.questions.isEmpty && bench.snapshot.ticked.isEmpty)
        #expect(bench.snapshot.step == .found)  // there is no such step any more
        bench.model.perform(.next)
        #expect(bench.snapshot.step == .found)

        bench.model.perform(.includeBook(book, true))
        #expect(bench.snapshot.ticked == [.names] && bench.snapshot.step == .found)
        await bench.write()
        let names = OpportunityID(rawValue: "names")
        let orders = Dictionary(
            uniqueKeysWithValues: bench.worker.written.map { ($0.name, $0.order.selection.contains(names)) })
        #expect(orders == ["plain": false, "names": true])
    }

    /// Review 1.4, Б-1: "names" of `a` say nothing of a workbook that was not in the question.
    @Test func aTickIsNotCarriedToAnotherWorkbook() async throws {
        let asked = BatchVerdict.ready(BatchStandIn.plan(.signature, .names))
        let bench = Bench(
            [Bench.file("a"), Bench.file("z", looksLikeCopy: true)], BatchStandIn(verdicts: ["a": asked, "z": asked]))
        await bench.analyze()
        let (a, z) = (try #require(bench.id("a")), try #require(bench.id("z")))
        bench.model.perform(.tick(.names, true))
        bench.model.perform(.tick(.signature, true))
        bench.model.perform(.includeBook(a, false))
        bench.model.perform(.includeBook(z, true))
        #expect(bench.snapshot.ticked.isEmpty && bench.snapshot.toWrite == 0)
        // beside a workbook with the consent there is none for both
        bench.model.perform(.includeBook(a, true))
        #expect(bench.snapshot.ticked.isEmpty)
        bench.model.perform(.tick(.names, true))
        #expect(bench.snapshot.ticked == [.names])
        bench.model.perform(.includeBook(z, false))
        #expect(bench.snapshot.ticked == [.names, .signature])
        // and a tick that was taken back is gone for all
        bench.model.perform(.tick(.names, false))
        bench.model.perform(.includeBook(z, true))
        #expect(bench.snapshot.ticked.isEmpty)
    }

    @Test func nextAndBackAndWithoutQuestionsNoStepOfThem() async {
        let asked = Bench(Bench.files("a"), BatchStandIn(verdicts: ["a": .ready(BatchStandIn.plan(.names))]))
        await asked.analyze()
        asked.model.perform(.back)
        #expect(asked.snapshot.step == .found)
        asked.model.perform(.next)
        asked.model.perform(.back)
        #expect(asked.snapshot.step == .found)

        let bench = Bench(Bench.files("a"))
        await bench.analyze()
        bench.model.perform(.next)
        #expect(bench.snapshot.step == .found && !bench.snapshot.needsPermissions)
        await bench.write()
        #expect(bench.result?.entries.count == 1 && bench.snapshot.step == .copy)
    }

    @Test func theSignedOnesWaitForTheirTick() async {
        let worker = { BatchStandIn(verdicts: ["signed": .ready(BatchStandIn.plan(.signature))]) }
        let without = Bench(Bench.files("a", "signed", "b"), worker())
        await without.analyze()
        #expect(without.snapshot.toWrite == 2)
        await without.write()
        #expect(without.result?.entries.map(\.name) == ["a", "signed", "b"])
        #expect(without.outcomes()["signed"] == .failed(.signatureNotAllowed))
        #expect(without.log.now.needed == [20] && without.result?.wasCancelled == false)

        let with = Bench(Bench.files("a", "signed", "b"), worker())
        await with.analyze()
        with.model.perform(.tick(.signature, true))
        #expect(with.snapshot.toWrite == 3)
        await with.write()
        #expect(with.outcomes()["signed"]?.isWritten == true)
    }

    @Test func aWorkbookWithNothingToWriteIsInTheResultToo() async {
        let idle = SimplePlan(
            automatic: [], questions: BatchStandIn.plan(.names).questions, advancedOnly: [], advancedOnlyBytes: 0)
        let bench = Bench(Bench.files("idle", "a"), BatchStandIn(verdicts: ["idle": .ready(idle)]))
        await bench.analyze()
        #expect(bench.snapshot.toWrite == 1)
        await bench.write()
        #expect(bench.outcomes()["idle"] == .notAllowed && bench.outcomes()["a"]?.isWritten == true)
        #expect(bench.worker.written.map(\.name) == ["a"])
        #expect(bench.worker.written.first?.target.lastPathComponent == "copy of a")
    }

    // MARK: The exact sizes

    private static let names = BatchVerdict.ready(BatchStandIn.plan(.names))

    @Test func theSizesAreCountedTwoAtOnceAndRemembered() async throws {
        let bench = Bench(Bench.files("a", "b", "c"), BatchStandIn(verdicts: ["b": Self.names]))
        bench.worker.holdSize("a", "b", "c")
        await bench.analyze()
        #expect(try await until { bench.worker.counting.count == 2 })
        #expect(bench.snapshot.isMeasuring && bench.snapshot.sizes.isEmpty && bench.snapshot.toMeasure == 3)
        #expect(bench.model.measuring.count == 2)
        bench.worker.releaseSize("a", "b", "c")
        try await bench.measure()
        #expect(bench.snapshot.sizes.count == 3 && bench.worker.counted.map(\.name).sorted() == ["a", "b", "c"])

        // a tick counts again only the workbook it changes, and taken back it counts nothing
        bench.model.perform(.tick(.names, true))
        #expect(bench.snapshot.isMeasuring && bench.snapshot.sizes.count == 2)
        try await bench.measure()
        #expect(bench.worker.counted.count == 4 && bench.worker.counted.last?.name == "b")
        #expect(bench.worker.counted.last?.order.selection.count == 2)
        bench.model.perform(.tick(.names, false))
        #expect(!bench.snapshot.isMeasuring && bench.model.measuring.isEmpty)
        bench.model.perform(.tick(.names, true))
        let a = try #require(bench.id("a"))
        bench.model.perform(.includeBook(a, false))
        #expect(bench.snapshot.toMeasure == 2 && bench.snapshot.sizes[a] == nil && !bench.snapshot.isMeasuring)
        bench.model.perform(.includeBook(a, true))
        #expect(bench.snapshot.sizes[a] == .bytes(5) && bench.worker.counted.count == 4 && bench.worker.most <= 2)
    }

    /// The cancelled ones keep their places until they have let go: a third workbook does not join them.
    @Test func aTickEndsWhatIsNotNeededAnyMore() async throws {
        let bench = Bench(Bench.files("a", "b"), BatchStandIn(verdicts: ["a": Self.names, "b": Self.names]))
        bench.worker.holdSize("a", "b")
        for name in ["a", "b"] { bench.worker.ignoreCancelOfSize(name) }
        await bench.analyze()
        #expect(try await until { bench.worker.counting.count == 2 })
        bench.model.perform(.tick(.names, true))
        #expect(bench.model.measuring.count == 2 && bench.model.measuring.values.allSatisfy(\.isCancelled))
        #expect(bench.worker.counted.count == 2)
        bench.worker.releaseSize("a", "b")
        try await bench.measure()
        #expect(bench.worker.counted.count == 4 && bench.worker.most == 2)
        #expect(bench.worker.counted.suffix(2).allSatisfy { $0.order.selection.count == 2 })

        // and one that is wanted again after its cancel is counted after all
        bench.worker.holdSize("a")
        bench.model.perform(.tick(.names, false))
        bench.model.perform(.tick(.names, true))
        bench.model.perform(.tick(.names, false))
        bench.worker.releaseSize("a")
        try await bench.measure()
        #expect(bench.snapshot.sizes.count == 2)
    }

    @Test func theCopiesDoNotWaitForTheSizesButForTheirMemory() async throws {
        let bench = Bench(Bench.files("a", "b", "c"))
        bench.worker.holdSize("a", "b", "c")
        bench.worker.ignoreCancelOfSize("a")
        await bench.analyze()
        #expect(try await until { bench.worker.counting.count == 2 })
        bench.model.write(into: Bench.parent)
        #expect(bench.model.isWriting)
        #expect(try await until { bench.worker.counting == ["a"] })
        #expect(bench.worker.written.isEmpty && bench.log.now.made == 0)
        bench.worker.releaseSize("a")
        await bench.model.task?.value
        #expect(bench.result?.entries.allSatisfy(\.outcome.isWritten) == true)
        #expect(bench.worker.most == 2 && bench.worker.counted.count == 2 && bench.model.measuring.isEmpty)
    }

    @Test func withoutAFolderTheCountGoesOn() async throws {
        let bench = Bench(Bench.files("a"), failure: .notWritable)
        bench.worker.holdSize("a")
        await bench.analyze()
        await bench.write()
        #expect(bench.isChoosing && bench.snapshot.isMeasuring)
        bench.worker.releaseSize("a")
        try await bench.measure()
        #expect(bench.snapshot.sizes.count == 1 && bench.snapshot.folderFailure == .notWritable)
    }

    @Test func aFailedCountIsNotRepeatedAndTheCopyIsTriedAllTheSame() async throws {
        let bench = Bench(
            Bench.files("a", "silent", "changed"),
            BatchStandIn(sizes: ["changed": .failed(.sourceChanged)], unmeasured: ["silent"]))
        await bench.analyze()
        try await bench.measure()
        #expect(bench.worker.counted.count == 3 && bench.snapshot.toWrite == 3)
        #expect(bench.snapshot.sizes[try #require(bench.id("silent"))] == .failed(.unreadable))
        #expect(bench.snapshot.sizes[try #require(bench.id("changed"))] == .failed(.sourceChanged))
        await bench.write()
        #expect(bench.worker.written.count == 3)
    }

    @Test func aWorkbookWithoutGainIsNotCountedAsACopy() async throws {
        let bench = Bench(
            Bench.files("a", "dense", "asked"),
            BatchStandIn(verdicts: ["asked": Self.names], sizes: ["dense": .noGain, "asked": .noGain]))
        await bench.analyze()
        try await bench.measure()
        // the other one may get smaller with another tick
        #expect(bench.snapshot.gainless == [try #require(bench.id("dense"))])
        #expect(bench.snapshot.toWrite == 1 && bench.snapshot.toMeasure == 3)
    }

    // MARK: The writing

    @Test func oneFailureDoesNotStopTheOthers() async {
        let bench = Bench(
            Bench.files("a", "b", "c", "d"),
            BatchStandIn(outcomes: ["b": .failed(.sourceChanged), "c": .nothingToGain]))
        await bench.analyze()
        await bench.write()
        #expect(bench.result?.entries.count == 4 && bench.result?.stoppedBy == nil)
        #expect(bench.outcomes()["b"] == .failed(.sourceChanged) && bench.outcomes()["c"] == .nothingToGain)
        #expect(bench.outcomes()["a"]?.isWritten == true && bench.outcomes()["d"]?.isWritten == true)
        #expect(bench.result?.originalsVerified == false && bench.log.now.removed.isEmpty)
    }

    @Test func withoutACopyTheFolderGoes() async {
        let bench = Bench(Bench.files("a"), BatchStandIn(outcomes: ["a": .nothingToGain]))
        await bench.analyze()
        await bench.write()
        #expect(bench.log.now.removed == [Bench.folder] && bench.result?.entries.count == 1)
    }

    @Test func aFullDiskStopsTheBatchAndTheOtherWorkbookInWork() async throws {
        let full = ExecutionError.diskFull(needed: 2, available: 1)
        let bench = Bench(
            Bench.files("done", "full", "slow", "never", "neither"),
            BatchStandIn(outcomes: ["full": .failed(.execution(full))]))
        await bench.analyze()
        bench.worker.hold("full", "slow")
        bench.model.write(into: Bench.parent)
        #expect(try await until { bench.worker.inWork == ["full", "slow"] })
        bench.worker.release("full")
        await bench.model.task?.value
        #expect(bench.result?.stoppedBy == full && bench.result?.wasCancelled == false)
        #expect(bench.result?.entries.count == 5 && bench.outcomes()["done"]?.isWritten == true)
        #expect(bench.outcomes()["full"] == .failed(.execution(full)))
        for name in ["slow", "never", "neither"] { #expect(bench.outcomes()[name] == .notStarted) }
        #expect(bench.worker.written.count == 3 && bench.log.now.removed.isEmpty && bench.awake == 0)
    }

    @Test(arguments: [BatchFolderFailure.notWritable, .noSpace(needed: 10, free: 1)])
    func withoutAFolderTheChoiceIsAsItWas(_ failure: BatchFolderFailure) async {
        let isSpace = failure != .notWritable
        let bench = Bench(
            Bench.files("a"), BatchStandIn(verdicts: ["a": .ready(BatchStandIn.plan(.names))]),
            space: isSpace ? failure : nil, failure: isSpace ? nil : failure)
        await bench.analyze()
        bench.model.perform(.next)
        bench.model.perform(.tick(.names, true))
        await bench.write()
        #expect(bench.isChoosing && bench.snapshot.step == .permissions && bench.snapshot.ticked == [.names])
        #expect(bench.snapshot.folderFailure == failure && bench.worker.written.isEmpty)
        #expect(!bench.model.isWriting && bench.awake == 0)
        bench.model.perform(.back)
        #expect(bench.snapshot.folderFailure == nil)
    }
}
