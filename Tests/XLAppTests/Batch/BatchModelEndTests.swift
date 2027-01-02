import Foundation
import Testing
import XLCore

@testable import XLApp

/// Cancel, a closed window and the end of the program at each moment of a batch.
@MainActor @Suite(.timeLimit(.minutes(10))) struct BatchModelEndTests {
    typealias Bench = BatchBench

    /// Of "a", "b", "c": the first two are being written.
    private func writing() async throws -> Bench {
        let bench = Bench(Bench.files("a", "b", "c"))
        await bench.analyze()
        bench.worker.hold("a", "b")
        bench.model.write(into: Bench.parent)
        #expect(try await until { bench.worker.inWork == ["a", "b"] })
        return bench
    }

    // MARK: Cancel

    @Test func cancelOfTheAnalysisLeavesAnEmptyWindow() async throws {
        let bench = Bench(Bench.files("a", "b", "c"))
        bench.worker.hold("a", "b")
        bench.start()
        bench.model.perform(.cancel)  // the disk is asked
        #expect(!bench.model.isActive && bench.ended == 1)
        await bench.model.task?.value
        #expect(bench.worker.examined.isEmpty)

        bench.start()
        #expect(try await until { bench.worker.inWork == ["a", "b"] })
        // the files are still read: their access stays until the work has ended
        bench.worker.ignoreCancel("a")
        bench.model.perform(.cancel)
        #expect(!bench.model.isActive && !bench.model.isWorking && bench.ended == 2)
        #expect(bench.snapshot.books.isEmpty)
        #expect(bench.log.now.closed.count == 1)
        bench.worker.release("a")
        await bench.model.task?.value
        #expect(try await until { bench.log.now.closed.count == 2 })
        #expect(bench.worker.examined.sorted() == ["a", "b"] && bench.awake == 0)
        #expect(bench.snapshot.books.isEmpty && !bench.model.isActive)
    }

    @Test func cancelOfTheWritingKeepsWhatIsFinished() async throws {
        let bench = Bench(Bench.files("done", "slow", "deaf", "never"))
        await bench.analyze()
        bench.worker.hold("slow", "deaf")
        bench.worker.ignoreCancel("deaf")
        bench.model.write(into: Bench.parent)
        #expect(try await until { bench.worker.inWork == ["slow", "deaf"] })
        bench.model.perform(.cancel)
        #expect(bench.progress?.isCancelling == true && bench.model.isWriting)
        bench.worker.release("deaf")  // its commit had begun: the copy is whole
        await bench.model.task?.value
        #expect(bench.result?.wasCancelled == true && bench.result?.stoppedBy == nil && bench.ended == 0)
        #expect(bench.outcomes()["done"]?.isWritten == true && bench.outcomes()["deaf"]?.isWritten == true)
        #expect(bench.outcomes()["slow"] == .notStarted && bench.outcomes()["never"] == .notStarted)
        #expect(bench.log.now.removed.isEmpty && bench.model.isActive)
    }

    @Test func cancelBeforeAnyCopyTakesTheFolderAway() async throws {
        let bench = try await writing()
        bench.model.perform(.cancel)
        await bench.model.task?.value
        #expect(bench.log.now.removed == [Bench.folder])
        #expect(bench.result?.entries.map(\.outcome) == [.notStarted, .notStarted, .notStarted])
        #expect(bench.result?.wasCancelled == true)
    }

    @Test func cancelAfterTheLastCopyDoesNotSpoilTheResult() async throws {
        let bench = Bench(Bench.files("a"))
        await bench.analyze()
        bench.worker.hold("a")
        bench.worker.ignoreCancel("a")
        bench.model.write(into: Bench.parent)
        #expect(try await until { bench.worker.inWork == ["a"] })
        bench.model.perform(.cancel)
        bench.worker.release("a")
        await bench.model.task?.value
        #expect(bench.result?.wasCancelled == false && bench.outcomes()["a"]?.isWritten == true)
        bench.model.perform(.cancel)
        #expect(bench.result != nil)
    }

    @Test func cancelWhileTheFolderIsMadeLeavesNoFolderAndTheChoiceAsItWas() async throws {
        let bench = Bench(Bench.files("a"))
        await bench.analyze()
        bench.gate.close()
        bench.model.write(into: Bench.parent)
        #expect(try await until { bench.gate.isWaitedAt })
        bench.model.perform(.cancel)
        bench.gate.open()
        await bench.model.task?.value
        #expect(bench.log.now.made == 1 && bench.log.now.removed == [Bench.folder])
        #expect(bench.isChoosing && bench.snapshot.step == .found && bench.snapshot.folderFailure == nil)
        #expect(bench.worker.written.isEmpty)
        // and it can be written after that
        await bench.write()
        #expect(bench.result?.entries.count == 1 && bench.result?.wasCancelled == false)
    }

    // MARK: Other workbooks, a closed window

    @Test func theAccessIsHeldUntilOtherWorkbooksOrTheEnd() async throws {
        let bench = Bench(Bench.files("a"))
        await bench.analyze()
        await bench.write()
        #expect(bench.log.now.opened.count == 1 && bench.log.now.closed.isEmpty)
        await bench.analyze()
        try await bench.measure()
        #expect(bench.log.now.opened.count == 2 && bench.log.now.closed.count == 1)
        #expect(bench.isChoosing && bench.snapshot.step == .found && bench.ended == 0)
        bench.model.shutDown()
        bench.model.shutDown()
        #expect(bench.log.now.closed.count == 2 && !bench.model.isActive && bench.snapshot.books.isEmpty)
        bench.model.perform(.next)
        bench.model.write(into: Bench.parent)
        #expect(!bench.model.isWorking)
    }

    @Test func aClosedWindowEndsTheCountAndThenTheAccess() async throws {
        let bench = Bench(Bench.files("a", "b"))
        bench.worker.holdSize("a", "b")
        bench.worker.ignoreCancelOfSize("a")
        await bench.analyze()
        #expect(try await until { bench.worker.counting.count == 2 })
        #expect(!bench.quitGuard.mustWait)  // nothing of it is on the disk
        bench.model.shutDown()
        #expect(try await until { bench.worker.counting == ["a"] })
        #expect(bench.log.now.closed.isEmpty && !bench.model.isActive)
        bench.worker.releaseSize("a")
        #expect(try await until { bench.log.now.closed.count == 1 })
        #expect(bench.model.measuring.isEmpty && bench.snapshot.sizes.isEmpty && bench.worker.counted.count == 2)
    }

    @Test func otherWorkbooksWaitForTheCountOfTheFirst() async throws {
        let bench = Bench(Bench.files("a"))
        bench.worker.holdSize("a")
        bench.worker.ignoreCancelOfSize("a")
        await bench.analyze()
        #expect(try await until { bench.worker.counting == ["a"] })
        bench.start()
        #expect(try await until { bench.log.now.opened.count == 2 })
        #expect(bench.snapshot.state == .listing && bench.worker.examined.count == 1)
        bench.worker.releaseSize("a")
        await bench.model.task?.value
        try await bench.measure()
        #expect(bench.worker.examined.count == 2 && bench.snapshot.sizes.count == 1 && bench.worker.most == 1)
    }

    @Test func otherWorkbooksDoNotInterruptAWriting() async throws {
        let bench = try await writing()
        bench.start()
        bench.model.write(into: Bench.parent)
        #expect(bench.model.isWriting && bench.log.now.opened.count == 1)
        bench.worker.release("a", "b")
        await bench.model.task?.value
        #expect(bench.result?.entries.count == 3 && bench.log.now.made == 1)
    }

    @Test func aClosedWindowCancelsTheWritingAndTheProgramWaitsForItSilently() async throws {
        let bench = try await writing()
        bench.worker.ignoreCancel("a")
        bench.model.shutDown()
        #expect(!bench.model.isWriting && !bench.quitGuard.isWriting && bench.quitGuard.mustWait)
        #expect(bench.log.now.closed.isEmpty)
        var asked = false
        var hasQuit = false
        let quit = Task {
            let may = await bench.quitGuard.prepareToQuit {
                asked = true
                return false
            }
            hasQuit = true
            return may
        }
        #expect(try await until { bench.worker.inWork == ["a"] })
        #expect(!hasQuit)
        bench.worker.release("a")
        #expect(await quit.value && !asked && !bench.quitGuard.mustWait)
        #expect(bench.worker.inWork.isEmpty && bench.worker.written.count == 2 && bench.awake == 0)
        #expect(bench.snapshot.state == .listing && !bench.model.isActive)
        #expect(try await until { bench.log.now.closed.count == 1 })
    }

    /// The window is gone and nobody but the job of the write keeps the model.
    private func abandoned(_ worker: BatchStandIn) async throws -> (QuitGuard, BatchBench.Log) {
        let bench = Bench(Bench.files("a"), worker)
        await bench.analyze()
        worker.hold("a")
        bench.model.write(into: Bench.parent)
        #expect(try await until { worker.inWork == ["a"] })
        return (bench.quitGuard, bench.log)
    }

    @Test func theWriteOutlivesItsWindow() async throws {
        let worker = BatchStandIn()
        let (guardian, log) = try await abandoned(worker)
        #expect(guardian.isWriting)
        #expect(await guardian.prepareToQuit { true })
        #expect(worker.inWork.isEmpty && log.now.removed == [Bench.folder] && !guardian.mustWait)
    }

    // MARK: Quitting

    @Test func quittingAsksDuringAWritingAndWaitsForItsCleanup() async throws {
        let bench = try await writing()
        #expect(bench.quitGuard.isWriting && bench.quitGuard.mustWait && !bench.quitGuard.isAdapting)
        #expect(await bench.quitGuard.prepareToQuit { false } == false)
        #expect(bench.model.isWriting && bench.progress?.isCancelling == false)
        #expect(await bench.quitGuard.prepareToQuit { true })
        #expect(bench.worker.inWork.isEmpty && bench.worker.written.count == 2)
        #expect(bench.log.now.removed == [Bench.folder])
        #expect(!bench.quitGuard.mustWait && bench.result?.wasCancelled == true)
    }

    @Test func quittingDoesNotWaitForAnAnalysis() async throws {
        let bench = Bench(Bench.files("a"))
        bench.worker.hold("a")
        bench.start()
        #expect(try await until { bench.worker.inWork == ["a"] })
        #expect(!bench.quitGuard.isWriting && !bench.quitGuard.mustWait)
        var asked = false
        let may = await bench.quitGuard.prepareToQuit {
            asked = true
            return false
        }
        #expect(may && !asked)
        bench.model.shutDown()
        await bench.model.task?.value
    }

    @Test func theSystemHoldEnds() {
        let end = SleepBlocker.system()
        end()
    }
}
