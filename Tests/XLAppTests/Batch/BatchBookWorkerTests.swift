import Foundation
import Synchronization
import Testing
import XLCore

@testable import XLApp
@testable import XLReport

/// One workbook of the batch against the same workbook opened alone.
@Suite struct BatchBookWorkerTests {
    /// Everything is worth a question: the workbooks here are of a few kilobytes.
    private let worker = BatchBookWorker(threshold: .zero)

    private func file(_ url: URL) -> BatchFile { BatchFile(url: url, size: nil) }

    private func examined(_ url: URL) async throws -> BatchBook {
        try #require(await worker.examine(file(url)) { _ in })
    }

    private func write(
        _ book: BatchBook, _ order: BatchOrder, to target: URL,
        at progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async -> BatchOutcome {
        await worker.write(book, order, to: target, progress: progress)
    }

    // MARK: The same copy

    /// Every fifth fixture and all of the public corpus, with no tick (but the signature) and with all of them. Every
    /// write waits for the disk, so all 860 workbooks, two minutes, are only for `XLOPT_BATCH_ALL=1`.
    @Test func theCopyIsTheOneOfTheSimpleView() async throws {
        let isWhole = ProcessInfo.processInfo.environment["XLOPT_BATCH_ALL"] != nil
        let folder = try Workfolder()
        defer { folder.remove() }
        let books = isWhole ? Self.allBooks : Self.someBooks
        #expect(books.count > (isWhole ? 800 : 150))
        let copies = await withTaskGroup(of: Int.self) { group in
            var waiting = books.enumerated().makeIterator()
            func add() {
                guard let (index, url) = waiting.next() else { return }
                group.addTask {
                    await compare(url, in: folder.url.appending(path: "\(index)"))
                }
            }
            for _ in 0..<8 { add() }
            var copies = 0
            for await written in group {
                copies += written
                add()
            }
            return copies
        }
        #expect(copies > (isWhole ? 600 : 100))
    }

    private func compare(_ url: URL, in folder: URL) async -> Int {
        guard let book = await worker.examine(file(url), progress: { _ in }), let plan = book.verdict.plan,
            let alone = try? await RunnerService(analyzers: []).run(url, progress: { _ in }).preflight,
            (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
        else { return 0 }
        var orders = [BatchOrder.all(plan)]
        let least = BatchOrder.none(plan)
        if least != orders[0] { orders.append(least) }
        let service = SessionService(preflight: alone, sourceURL: url)
        var written = 0
        for (number, order) in orders.enumerated() {
            let ours = folder.appending(path: "batch\(number)")
            let theirs = folder.appending(path: "simple\(number)")
            let outcome = await write(book, order, to: ours)
            // the promise before the write: the size of the copy to the byte, or no copy
            let promised = await worker.measure(book, order)
            var single: ExecutionReport?
            var problem: ExecutionError?
            do throws(ExecutionError) {
                single = try await service.execute(order.selection, granted: order.granted, to: theirs) { _, _, _ in }
            } catch {
                problem = error
            }
            switch outcome {
            case .written(let copy):
                written += 1
                #expect(single != nil, "\(url.path): \(String(describing: problem))")
                #expect(promised == .bytes(copy.after), "\(url.path)")
                #expect(copy.after == single?.resultSize && copy.before == single?.sourceSize, "\(url.path)")
                #expect(FileManager.default.contentsEqual(atPath: ours.path, andPath: theirs.path), "\(url.path)")
            case .nothingToGain:
                #expect(promised == .noGain, "\(url.path)")
                guard
                    order.selection.isEmpty
                        || problem.map({ if case .nothingToGain = $0 { true } else { false } }) == true
                else {
                    Issue.record("\(url.path): nothing to gain, alone \(String(describing: problem))")
                    continue
                }
            case .failed(let reason):
                Issue.record("\(url.path): \(reason), alone \(String(describing: problem))")
            case .notStarted, .notAllowed:
                Issue.record("\(url.path): not started")
            }
        }
        try? FileManager.default.removeItem(at: folder)
        return written
    }

    /// Workbooks that are not in the repository: `XLOPT_BATCH_FOLDER`, the top level of it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["XLOPT_BATCH_FOLDER"] != nil))
    func thePromiseForTheBooksOfAFolder() async throws {
        let given = URL(filePath: ProcessInfo.processInfo.environment["XLOPT_BATCH_FOLDER"] ?? "/")
        let folder = try Workfolder()
        defer { folder.remove() }
        let worker = BatchBookWorker()
        for file in BatchIntake.look([given]).files {
            guard let book = await worker.examine(file, progress: { _ in }), let plan = book.verdict.plan else {
                print("\(file.name): no plan")
                continue
            }
            for (index, order) in [BatchOrder.none(plan), .all(plan)].enumerated() {
                let target = folder.url.appending(path: "\(index) \(file.name)")
                let promised = await worker.measure(book, order)
                let outcome = await write(book, order, to: target)
                if case .written(let copy) = outcome {
                    let size = try Int64(Data(contentsOf: target).count)
                    #expect(copy.after == size && promised == .bytes(size), "\(file.name)")
                    print("\(file.name), \(order.selection.count) operations: \(book.size) to \(size), as promised")
                } else {
                    #expect(outcome == .nothingToGain && promised == .noGain, "\(file.name): \(outcome)")
                    print("\(file.name): no gain")
                }
            }
        }
    }

    private static let allBooks: [URL] = {
        let tests = AnalysisFixtures.url("").deletingLastPathComponent()
        return ["Fixtures", "Corpus/public"].flatMap { root -> [URL] in
            let walker = FileManager.default.enumerator(
                at: tests.appending(path: root), includingPropertiesForKeys: nil)
            return (walker?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension.hasPrefix("xl") }
        }.sorted { $0.path < $1.path }
    }()

    private static let someBooks = allBooks.enumerated().filter {
        $0.offset % 5 == 0 || $0.element.path.contains("/Corpus/public/")
    }.map(\.element)

    // MARK: The verdicts

    @Test(arguments: [
        ("F-01/neg_lo_encrypted.xlsx", BatchSkip.refused(.encrypted)),
        ("F-01/neg_lo_xls_biff8.xls", .refused(.legacyXls)), ("F-01/neg_random.xlsx", .refused(.notSpreadsheet)),
        ("F-01/pos_xlam_addin.xlam", .refused(.addIn)),
        ("F-01/pos_xlsm_as_xlsx_ext.xlsx", .refused(.wrongExtension)),
        ("REPAIR-001/pos_theme_missing.xlsx", .needsRepair), ("GSHEET-002/pos_braces.xlsx", .needsRepair),
        ("F-01/none.xlsx", .unreadable), ("F-01", .unreadable),
    ])
    func whatIsLeftOut(fixture: String, reason: BatchSkip) async throws {
        let book = try await examined(AnalysisFixtures.url(fixture))
        #expect(book.verdict == .skipped(reason))
        #expect(book.sha256.isEmpty == (reason == .unreadable))
        #expect(book.automaticBytes == 0)
    }

    /// The plan is there, but a part that no operation reads is damaged.
    @Test func aDamagedPart() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let url = try folder.copy("A-03/pos_basic_png_jpeg.xlsx")
        var bytes = try Data(contentsOf: url)
        let name = try #require(bytes.range(of: Data("xl/media/image1.png".utf8)))
        bytes[name.upperBound + 40] ^= 0xFF
        try bytes.write(to: url)
        #expect(try await examined(url).verdict == .skipped(.refused(.corrupted)))
    }

    /// The same workbooks go to the repair as with one workbook in a window.
    @Test @MainActor func whatIsRepairedAlone() async throws {
        var repaired = 0
        for url in Self.someBooks {
            let session = AnalysisSession(language: .en)
            session.open([url])
            await session.task?.value
            let isRepaired = session.repair != nil
            session.close()
            if isRepaired { repaired += 1 }
            #expect(try await (examined(url).verdict == .skipped(.needsRepair)) == isRepaired, "\(url.path)")
        }
        #expect(repaired > 10)
    }

    @Test func aWorkbookThatIsTaken() async throws {
        let url = AnalysisFixtures.url("NAME-001/pos_groups_all.xlsx")
        let given = BatchFile(url: url, size: 1, looksLikeCopy: true)
        let shown = Mutex<[Double]>([])
        let book = try #require(await worker.examine(given) { step in shown.withLock { $0.append(step) } })
        #expect(book.id == given.id && book.url == url && book.looksLikeCopy && !book.hasMacros)
        #expect(try book.sha256 == sha(url) && book.size == Int64(Data(contentsOf: url).count))
        #expect(book.verdict.plan?.questions.contains { $0.kind != .signature } == true)
        #expect(book.automaticBytes > 0)
        let steps = shown.withLock(\.self)
        #expect(steps.count > 3 && steps == steps.sorted() && steps.last == 1 && steps.allSatisfy { 0...1 ~= $0 })

        let withMacros = try await examined(AnalysisFixtures.url("PKG-001/pos_vba.xlsm"))
        #expect(withMacros.hasMacros)
    }

    /// The plan is that of the simple view before the exact figures, and so is "already compact".
    @Test func theThresholdIsThatOfTheSimpleView() async throws {
        let url = AnalysisFixtures.url("PKG-001/neg_nothing_to_gain.xlsx")
        var never = SimpleQuestions.Threshold.standard
        never.copyBytes = .max
        never.copyPercentOfFile = 101
        let compact = await BatchBookWorker(threshold: never).examine(file(url)) { _ in }
        #expect(compact?.verdict == .compact)
        // a question is a reason for a copy whatever it weighs
        let names = AnalysisFixtures.url("NAME-001/pos_groups_all.xlsx")
        #expect(await BatchBookWorker(threshold: never).examine(file(names)) { _ in }?.verdict.plan != nil)
    }

    // MARK: Nothing stays open

    @Test func theFileIsClosedAfterEveryCall() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let url = try folder.copy("NAME-001/pos_groups_all.xlsx")
        let whileOpen = Mutex(0)
        let book = try #require(
            await worker.examine(file(url)) { _ in whileOpen.withLock { $0 = max($0, Self.descriptors(of: url)) } })
        #expect(whileOpen.withLock(\.self) > 0)  // the count sees them
        #expect(Self.descriptors(of: url) == 0)
        let order = BatchOrder.all(try #require(book.verdict.plan))
        let copy = folder.url.appending(path: "copy.xlsx")
        guard case .written = await write(book, order, to: copy) else {
            Issue.record("not written")
            return
        }
        #expect(Self.descriptors(of: url) == 0 && Self.descriptors(of: copy) == 0)
        _ = await write(book, order, to: copy)  // refused
        #expect(Self.descriptors(of: url) == 0)
    }

    /// How many descriptors of this process lead to the file.
    private static func descriptors(of url: URL) -> Int {
        var wanted = stat()
        guard stat(url.path, &wanted) == 0 else { return 0 }
        return (0..<getdtablesize()).count { descriptor in
            var found = stat()
            return fstat(descriptor, &found) == 0 && found.st_ino == wanted.st_ino && found.st_dev == wanted.st_dev
        }
    }

    // MARK: The write

    private struct Ready {
        let folder: Workfolder
        let source: URL
        let book: BatchBook
        let order: BatchOrder
        var target: URL { folder.url.appending(path: "copies/copy.xlsx") }

        /// What lies in the folder of the copies.
        var copies: [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)) ?? []
        }
    }

    private func ready(_ fixture: String = "NAME-001/pos_groups_all.xlsx") async throws -> Ready {
        let folder = try Workfolder()
        let source = try folder.copy(fixture)
        let book = try await examined(source)
        let made = Ready(
            folder: folder, source: source, book: book, order: .all(try #require(book.verdict.plan)))
        try FileManager.default.createDirectory(
            at: made.target.deletingLastPathComponent(), withIntermediateDirectories: true)
        return made
    }

    @Test func whatTheCopySays() async throws {
        let ready = try await ready("RANGE-001/pos_data_and_form.xlsx")
        defer { ready.folder.remove() }
        let before = try sha(ready.source)
        let shown = Mutex<[Double]>([])
        let outcome = await write(ready.book, ready.order, to: ready.target) { step in
            shown.withLock { $0.append(step) }
        }
        guard case .written(let copy) = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(copy.url == ready.target && copy.before == ready.book.size)
        #expect(try copy.after == Int64(Data(contentsOf: ready.target).count))
        #expect(ready.copies == ["copy.xlsx"])
        #expect(try sha(ready.source) == before)
        let steps = shown.withLock(\.self)
        #expect(steps.count > 5 && steps == steps.sorted() && steps.last == 1)
        // "was N" comes from the analysis of the same worker
        let cells = try #require(copy.cleanup.items.first { $0.kind == .cells })
        #expect(try #require(cells.before) >= cells.removed)
        // another worker knows only what went
        let again = ready.folder.url.appending(path: "copies/again.xlsx")
        guard
            case .written(let other) = await BatchBookWorker().write(
                ready.book, ready.order, to: again, progress: { _ in })
        else {
            Issue.record("not written again")
            return
        }
        #expect(
            other.cleanup.items.first { $0.kind == .cells } == .init(kind: .cells, removed: cells.removed, before: nil))
    }

    private enum Swap { case inPlace, renamed, gone }

    private static func swap(_ file: URL, _ way: Swap) {
        let manager = FileManager.default
        switch way {
        case .inPlace:
            // the same inode and the same size: only the digest tells
            guard let handle = try? FileHandle(forUpdating: file) else { return }
            defer { try? handle.close() }
            guard let end = try? handle.seekToEnd() else { return }
            try? handle.seek(toOffset: end / 2)
            let byte = (try? handle.read(upToCount: 1))?.first ?? 0
            try? handle.seek(toOffset: end / 2)
            try? handle.write(contentsOf: Data([~byte]))
        case .renamed:
            let other = file.deletingLastPathComponent().appending(path: "other")
            try? manager.copyItem(at: AnalysisFixtures.url("NAME-001/pos_unused.xlsx"), to: other)
            _ = rename(other.path, file.path)
        case .gone: try? manager.removeItem(at: file)
        }
    }

    @Test(arguments: [Swap.inPlace, .renamed, .gone])
    private func aFileThatChangedSinceTheAnalysis(way: Swap) async throws {
        let ready = try await ready()
        defer { ready.folder.remove() }
        Self.swap(ready.source, way)
        let outcome = await write(ready.book, ready.order, to: ready.target)
        #expect(outcome == .failed(way == .gone ? .unreadable : .sourceChanged))
        #expect(await worker.measure(ready.book, ready.order) == .failed(way == .gone ? .unreadable : .sourceChanged))
        #expect(ready.copies.isEmpty)
    }

    @Test func theCountLeavesNothingOpenAndEndsWhenItIsCancelled() async throws {
        let ready = try await ready()
        defer { ready.folder.remove() }
        guard case .bytes = await worker.measure(ready.book, ready.order) else {
            Issue.record("not counted")
            return
        }
        #expect(Self.descriptors(of: ready.source) == 0 && ready.copies.isEmpty)
        let begun = Latch()
        let run = Task {
            await begun.wait()
            return await worker.measure(ready.book, ready.order)
        }
        run.cancel()
        await begun.open()
        #expect(await run.value == nil)
        #expect(Self.descriptors(of: ready.source) == 0)
    }

    /// Between the look at the file and the check of its parts (the plan is made there), and while the copy is written.
    @Test(arguments: [Swap.inPlace, .renamed, .gone], [0.15, 0.7])
    private func aFileThatChangesDuringTheWrite(way: Swap, at moment: Double) async throws {
        let ready = try await ready()
        defer { ready.folder.remove() }
        let once = OnceFlag()
        let source = ready.source
        let outcome = await write(ready.book, ready.order, to: ready.target) { step in
            if step >= moment, once.take() { Self.swap(source, way) }
        }
        if way == .inPlace, moment > 0.5, case .failed(.execution(.validationFailed)) = outcome {
            // the byte is in a part, so the comparison of the parts sees it too: that is what one workbook gets as well
        } else {
            #expect(outcome == .failed(.sourceChanged))
        }
        #expect(ready.copies.isEmpty)
    }

    /// Another file with the same bytes is the workbook that was agreed to.
    @Test func theSameBytesInAnotherFile() async throws {
        let ready = try await ready()
        defer { ready.folder.remove() }
        try FileManager.default.removeItem(at: ready.source)
        _ = try ready.folder.copy("NAME-001/pos_groups_all.xlsx")
        guard case .written = await write(ready.book, ready.order, to: ready.target) else {
            Issue.record("not written")
            return
        }
    }

    @Test func nothingIsReplaced() async throws {
        let ready = try await ready()
        defer { ready.folder.remove() }
        try Data("mine".utf8).write(to: ready.target)
        #expect(await write(ready.book, ready.order, to: ready.target) == .failed(.execution(.targetExists)))
        #expect(try Data(contentsOf: ready.target) == Data("mine".utf8))
        #expect(ready.copies == ["copy.xlsx"])
        // it came while the copy was written
        let late = ready.folder.url.appending(path: "copies/late.xlsx")
        let once = OnceFlag()
        let outcome = await write(ready.book, ready.order, to: late) { step in
            if step >= 0.7, once.take() { try? Data("mine".utf8).write(to: late) }
        }
        #expect(outcome == .failed(.execution(.targetExists)))
        #expect(try Data(contentsOf: late) == Data("mine".utf8))
        #expect(ready.copies.sorted() == ["copy.xlsx", "late.xlsx"])
    }

    @Test func theFolderIsGone() async throws {
        let ready = try await ready()
        defer { ready.folder.remove() }
        try FileManager.default.removeItem(at: ready.target.deletingLastPathComponent())
        let outcome = await write(ready.book, ready.order, to: ready.target)
        guard case .failed(let reason) = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(reason.stopsBatch, "\(reason)")
    }

    @Test(arguments: [0.05, 0.25, 0.7]) func aCancelledWriteLeavesNothing(moment: Double) async throws {
        let ready = try await ready()
        defer { ready.folder.remove() }
        let task = Mutex<Task<BatchOutcome, Never>?>(nil)
        let begun = Latch()
        let seen = Mutex<[String]>([])
        let run = Task {
            await begun.wait()
            return await write(ready.book, ready.order, to: ready.target) { step in
                guard step >= moment else { return }
                seen.withLock { $0 += ready.copies }
                task.withLock { $0?.cancel() }
            }
        }
        task.withLock { $0 = run }
        await begun.open()
        #expect(await run.value == .notStarted)
        #expect(seen.withLock { $0.isEmpty } == (moment < 0.7))  // the temporary file was there
        #expect(ready.copies.isEmpty)
    }

    @Test func aCancelledAnalysisIsNoBook() async throws {
        let url = AnalysisFixtures.url("NAME-001/pos_groups_all.xlsx")
        let task = Mutex<Task<BatchBook?, Never>?>(nil)
        let begun = Latch()
        let run = Task {
            await begun.wait()
            return await worker.examine(file(url)) { _ in task.withLock { $0?.cancel() } }
        }
        task.withLock { $0 = run }
        await begun.open()
        #expect(await run.value == nil)
    }

    // MARK: Consents

    @Test func aSignedWorkbookNeedsItsTick() async throws {
        let ready = try await ready("PKG-001/pos_signed.xlsx")
        defer { ready.folder.remove() }
        #expect(ready.order.granted.contains(.signedPackage))
        let without = BatchOrder(
            selection: ready.order.selection, granted: ready.order.granted.subtracting([.signedPackage]))
        #expect(await write(ready.book, without, to: ready.target) == .failed(.signatureNotAllowed))
        #expect(ready.copies.isEmpty)
        guard case .written = await write(ready.book, ready.order, to: ready.target) else {
            Issue.record("not written")
            return
        }
    }

    @Test func nothingIsDoneWithoutItsConsent() async throws {
        let ready = try await ready()
        defer { ready.folder.remove() }
        #expect(!ready.order.granted.isEmpty)
        for consent in ready.order.granted {
            let less = BatchOrder(
                selection: ready.order.selection, granted: ready.order.granted.subtracting([consent]))
            #expect(await write(ready.book, less, to: ready.target) == .failed(.planChanged), "\(consent)")
            #expect(await worker.measure(ready.book, less) == .failed(.planChanged), "\(consent)")
        }
        // an operation the workbook does not offer
        let more = BatchOrder(
            selection: ready.order.selection.union([OpportunityID(rawValue: "RANGE-003")]),
            granted: Set(WriteConfirmation.allCases))
        #expect(await write(ready.book, more, to: ready.target) == .failed(.planChanged))
        #expect(ready.copies.isEmpty)
    }

    @Test func noGainIsNoError() async throws {
        // a copy of ours has nothing left to give, and only the write knows
        let first = try await ready("A-01/pos_minimal.xlsx")
        defer { first.folder.remove() }
        guard case .written = await write(first.book, first.order, to: first.target) else {
            Issue.record("not written")
            return
        }
        let book = try await examined(first.target)
        let order = BatchOrder.all(try #require(book.verdict.plan))
        let target = first.folder.url.appending(path: "copies/second.xlsx")
        #expect(await write(book, order, to: target) == .nothingToGain)
        #expect(await write(book, BatchOrder(selection: [], granted: []), to: target) == .nothingToGain)
        #expect(first.copies == ["copy.xlsx"])
    }
}

extension BatchOrder {
    /// All the ticks.
    static func all(_ plan: SimplePlan) -> BatchOrder {
        BatchOrder(
            selection: plan.automatic.union(plan.questions.flatMap(\.opportunities)),
            granted: Set(plan.questions.flatMap(\.grants)))
    }

    /// Only what cannot be done without: the signature.
    static func none(_ plan: SimplePlan) -> BatchOrder {
        BatchOrder(selection: plan.automatic, granted: Set(plan.questions.filter(\.isRequired).flatMap(\.grants)))
    }
}
