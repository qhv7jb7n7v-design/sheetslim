import Foundation
import Synchronization
import Testing

@testable import XLApp
@testable import XLCore
@testable import XLReport

// The common questions of the batch and the order of each workbook (design 8.1, section 2): on questions made by hand
// for the sums, on every fixture of the optimizers against what the simple view writes with the same ticks.

private typealias Kind = SimpleQuestion.Kind

private let pack = OpportunityID(rawValue: "PKG-001")

private func question(
    _ kind: Kind, _ ids: [String] = [], grants: Set<WriteConfirmation> = [], saves: Int64? = nil, count: Int = 0,
    warnings: Set<String> = []
) -> SimpleQuestion {
    SimpleQuestion(
        id: "\(kind)", kind: kind, opportunities: Set(ids.map(OpportunityID.init)), grants: grants, savedBytes: saves,
        isRequired: kind == .signature, fixesOpening: false, count: count, warnings: warnings)
}

private let signature = question(.signature, grants: [.signedPackage])

private func printer(_ bytes: Int64?, sheets: Int = 1) -> SimpleQuestion {
    question(
        .printer, ["META-001.printerSettings"], grants: [.printerSettingsReset], saves: bytes, count: sheets)
}

private func format(_ bytes: Int64?, macros: Bool = false) -> SimpleQuestion {
    question(
        .futureFormat, ["RANGE-002"], grants: macros ? [.futureInputFormat, .usedRangeChange] : [.futureInputFormat],
        saves: bytes)
}

private func book(
    _ name: String, _ questions: [SimpleQuestion], automatic: Set<OpportunityID> = [pack], macros: Bool = false
) -> BatchBook {
    let plan = SimplePlan(automatic: automatic, questions: questions, advancedOnly: [], advancedOnlyBytes: 0)
    return book(name, .ready(plan), macros: macros)
}

private func book(_ name: String, _ verdict: BatchVerdict, macros: Bool = false) -> BatchBook {
    BatchBook(
        id: UUID(), url: URL(filePath: "/books/\(name)"), size: 1_000_000, sha256: "0", verdict: verdict,
        automaticBytes: 0, hasMacros: macros, looksLikeCopy: false)
}

private func subsets(_ kinds: [Kind]) -> [Set<Kind>] {
    kinds.reduce(into: [[]]) { found, kind in found += found.map { $0.union([kind]) } }
}

private func ids(_ books: [BatchBook]) -> Set<UUID> { Set(books.map(\.id)) }

@Suite struct BatchQuestionsTests {
    // MARK: The questions

    @Test func theSignatureThenTheGreatestSaving() {
        let books = [
            book("a.xlsx", [printer(100), format(400)]), book("b.xlsx", [printer(500), signature]),
            book("c.xlsx", [question(.names, ["NAME-001.broken"], count: 1), question(.rules, ["RANGE-003"])]),
        ]
        let asked = BatchQuestions.questions(books, included: ids(books))
        #expect(asked.map(\.kind) == [.signature, .printer, .futureFormat, .names, .rules])
        #expect(asked[1].entries.map(\.name) == ["b.xlsx", "a.xlsx"])
        #expect(asked[1].entries.map(\.id) == [books[1].id, books[0].id])
        // the order of the workbooks decides nothing
        let other = BatchQuestions.questions(books.reversed(), included: ids(books))
        #expect(other == asked)
    }

    @Test func equalSavingsAreByName() {
        let books = ["10.xlsx", "9.xlsx", "б.xlsx", "а.xlsx"].map { book($0, [printer(nil)]) }
        let asked = BatchQuestions.questions(books, included: ids(books))
        #expect(asked[0].entries.map(\.name) == ["9.xlsx", "10.xlsx", "а.xlsx", "б.xlsx"])
    }

    @Test func onlyWhatIsTickedAndReady() {
        let books = [
            book("a.xlsx", [printer(1)]), book("b.xlsx", [format(1)]), book("c.xlsx", .compact),
            book("d.xlsx", .skipped(.needsRepair)),
        ]
        #expect(BatchQuestions.questions(books, included: ids(books)).map(\.kind) == [.futureFormat, .printer])
        #expect(BatchQuestions.questions(books, included: [books[0].id]).map(\.kind) == [.printer])
        #expect(BatchQuestions.questions(books, included: []).isEmpty)
    }

    /// Nothing is selected before the plan of a workbook is made; were it, it is neither asked nor done.
    @Test func whatTheAdvancedViewSelectedIsNotHere() {
        let odd = book("a.xlsx", [question(.fromAdvanced, ["PKG-003"], grants: [.iterativeCalculation], saves: 9)])
        #expect(BatchQuestions.questions([odd], included: [odd.id]).isEmpty)
        let order = BatchQuestions.order(for: odd, ticked: Set(Kind.allCases))
        #expect(order == BatchOrder(selection: [pack], granted: []))
    }

    // MARK: The order

    @Test func aBookGetsOnlyItsOwn() {
        let plain = book("a.xlsx", [printer(1), format(1)])
        let macros = book("b.xlsm", [format(1, macros: true)], macros: true)
        let ticked: Set<Kind> = [.futureFormat, .rules]
        let format = OpportunityID(rawValue: "RANGE-002")
        // the consent about macros was shown for the second workbook only
        #expect(
            BatchQuestions.order(for: plain, ticked: ticked)
                == BatchOrder(selection: [pack, format], granted: [.futureInputFormat]))
        #expect(
            BatchQuestions.order(for: macros, ticked: ticked)
                == BatchOrder(selection: [pack, format], granted: [.futureInputFormat, .usedRangeChange]))
        #expect(BatchQuestions.order(for: macros, ticked: []) == BatchOrder(selection: [pack], granted: []))
    }

    @Test func aSignedBookNeedsItsTick() {
        let signed = book("a.xlsx", [signature, printer(1)])
        #expect(BatchQuestions.order(for: signed, ticked: [.printer]) == nil)
        #expect(
            BatchQuestions.order(for: signed, ticked: [.signature])
                == BatchOrder(selection: [pack], granted: [.signedPackage]))
        #expect(
            BatchQuestions.order(for: book("b.xlsx", [printer(1)]), ticked: [.signature])
                == BatchOrder(selection: [pack], granted: []))
    }

    /// With both ticks the number of a link that must stay would move, so no link goes: nor is it asked of the write.
    @Test func linksThatDoNotGoAreNotOrdered() {
        let (external, ordinary, links) = ("NAME-001.external", "NAME-001.ordinary", "LINK-001")
        func removals(_ found: [([String], Int, Int)]) -> [Set<OpportunityID>: SimpleQuestion.Removal] {
            Dictionary(
                uniqueKeysWithValues: found.map {
                    (
                        Set($0.0.map(OpportunityID.init)),
                        .init(names: $0.1, links: $0.2, fixesOpening: false, mightFixOpening: false)
                    )
                })
        }
        var names = question(.names, [external, links], grants: [.definedNameRemoval, .externalLinkRemoval], count: 1)
        names.removals = removals([([external, links], 1, 1), ([external, links, ordinary], 1, 0)])
        var plain = question(.plainNames, [ordinary], grants: [.definedNameRemoval, .plainNameRemoval], count: 1)
        plain.removals = removals([([ordinary], 1, 0), ([external, links, ordinary], 1, 0)])
        let one = book("a.xlsx", [names, plain])
        #expect(
            BatchQuestions.order(for: one, ticked: [.names])
                == BatchOrder(
                    selection: Set([pack.rawValue, external, links].map(OpportunityID.init)), granted: names.grants))
        #expect(
            BatchQuestions.order(for: one, ticked: [.names, .plainNames])
                == BatchOrder(
                    selection: Set([pack.rawValue, external, ordinary].map(OpportunityID.init)),
                    granted: [.definedNameRemoval, .plainNameRemoval]))
    }

    @Test func nothingToWrite() {
        let only = book("a.xlsx", [printer(1)], automatic: [])
        #expect(BatchQuestions.order(for: only, ticked: []) == nil)
        #expect(BatchQuestions.order(for: only, ticked: [.printer]) != nil)
        for verdict in [BatchVerdict.compact, .skipped(.noPlan)] {
            #expect(BatchQuestions.order(for: book("b.xlsx", verdict), ticked: Set(Kind.allCases)) == nil)
        }
    }

    // MARK: The rows

    @Test func theSumsOfARow() throws {
        let vba: Set<String> = ["NAME-001.vba"]
        func names(_ count: Int, _ warnings: Set<String> = []) -> SimpleQuestion {
            var asked = question(
                .names, ["NAME-001.broken"], grants: [.definedNameRemoval], saves: 10, count: count,
                warnings: warnings)
            asked.links = 1
            return asked
        }
        let books = [
            book("a.xlsx", [names(2), printer(5, sheets: 3)]),
            book("b.xlsm", [names(3, vba), printer(nil, sheets: 4)], macros: true),
            book("c.xlsm", [names(4, ["NAME-001.vbaUnreadable", "NAME-001.powerQuery"])], macros: true),
            book("d.xlsm", [names(5, ["NAME-001.powerQuery"]), format(7, macros: true)], macros: true),
            book("e.xlsx", [format(8)]),
        ]
        let asked = BatchQuestions.questions(books, included: ids(books))
        func row(_ kind: Kind, _ ticked: Set<Kind> = []) throws -> BatchQuestionShown {
            BatchQuestions.shown(try #require(asked.first { $0.kind == kind }), ticked: ticked)
        }
        let first = try row(.names, [.names])
        #expect(first.isOn && first.names == 14 && first.links == 4 && first.sheets == 0 && first.bytes == 40)
        #expect(first.books == 4 && first.macroBooks == 3)
        #expect(first.grants == [.init(confirmation: .definedNameRemoval, books: 4)])
        #expect(Set(first.warnings.map(\.text)) == [.simpleQNamesMacros, .simpleQMacrosUnread, .simpleQNamesQueries])
        #expect(first.warnings.first { $0.text == .simpleQNamesMacros }?.books == 2)
        #expect(first.warnings.first { $0.text == .simpleQNamesQueries }?.books == 2)
        #expect(first.warnings.first { $0.text == .simpleQMacrosUnread }?.books == 1)

        let second = try row(.printer)
        #expect(!second.isOn && second.sheets == 7 && second.names == 0 && second.bytes == 5 && second.books == 2)
        let third = try row(.futureFormat)
        #expect(third.grants.first { $0.confirmation == .usedRangeChange }?.books == 1)
        #expect(third.grants.first { $0.confirmation == .futureInputFormat }?.books == 2)
    }

    /// The other tick counts only in the workbooks that have both questions.
    @Test func theNamesThatGoOnlyTogether() {
        func removal(_ names: Int, _ links: Int = 0) -> SimpleQuestion.Removal {
            .init(names: names, links: links, fixesOpening: false, mightFixOpening: false)
        }
        let (broken, ordinary) = (
            OpportunityID(rawValue: "NAME-001.broken"), OpportunityID(rawValue: "NAME-001.ordinary")
        )
        var names = question(.names, [broken.rawValue], count: 1)
        names.removals = [[broken]: removal(1), [broken, ordinary]: removal(1)]
        var plain = question(.plainNames, [ordinary.rawValue], count: 2)
        plain.removals = [[ordinary]: removal(2), [broken, ordinary]: removal(5, 1)]
        var alone = question(.plainNames, [ordinary.rawValue], count: 7)
        alone.removals = [[ordinary]: removal(7)]
        let books = [book("a.xlsx", [names, plain]), book("b.xlsx", [alone])]
        let asked = BatchQuestions.questions(books, included: ids(books))
        func numbers(_ ticked: Set<Kind>) -> [[Int]] {
            asked.map { BatchQuestions.shown($0, ticked: ticked) }.map { [$0.names, $0.links] }
        }
        #expect(asked.map(\.kind) == [.names, .plainNames])
        #expect(numbers([]) == [[1, 0], [9, 0]])
        #expect(numbers([.plainNames]) == [[1, 0], [9, 0]])
        #expect(numbers([.names]) == [[1, 0], [12, 1]])
        #expect(numbers([.names, .plainNames]) == [[1, 0], [12, 1]])
        let entries = BatchQuestions.shown(asked[1], ticked: [.names]).entries
        #expect(entries.map(\.question.count) == [5, 7])
    }
}

// MARK: - Real workbooks

/// Notes what a write was asked with, and writes nothing.
private final class Asked: Sendable {
    private let state = Mutex<BatchOrder?>(nil)
    func note(_ order: BatchOrder) { state.withLock { $0 = order } }
    func take() -> BatchOrder? {
        state.withLock { order in
            defer { order = nil }  // by name: the compiler of the CI does not take `$0` inside `defer`
            return order
        }
    }
}

private struct AskedService: OptimizationService {
    let inner: any OptimizationService
    let asked: Asked

    func proposals() async -> PlanProposal { await inner.proposals() }
    func verifySource() async throws(ExecutionError) -> SourceIntegrityReport { try await inner.verifySource() }
    func heuristic(selection: Set<OpportunityID>) async -> HeuristicEstimate {
        await inner.heuristic(selection: selection)
    }
    func figures(for selection: Set<OpportunityID>) async -> AsyncStream<PlanFigures> {
        await inner.figures(for: selection)
    }
    func execute(
        _ selection: Set<OpportunityID>, granted: Set<WriteConfirmation>, to target: URL,
        progress: @escaping @Sendable (ExecutionPhase, Int64, Int64) -> Void
    ) async throws(ExecutionError) -> ExecutionReport {
        asked.note(BatchOrder(selection: selection, granted: granted))
        throw .cancelled
    }
    func cancel() async { await inner.cancel() }
}

@MainActor @Suite struct BatchQuestionsRealBookTests {
    /// Every fixture and every choice of ticks: the order is what the simple view writes, no wider than what was
    /// ticked, and the rows add up to the names and links that go.
    @Test(arguments: [
        "META-001", "PKG-001", "PKG-003", "NAME-001", "LINK-001", "RANGE-001", "RANGE-002", "RANGE-003", "STYLE-002",
        "STYLE-003", "A-08",
    ])
    func theOrderIsThatOfTheSimpleView(folder: String) async throws {
        let place = try Workfolder()
        defer { place.remove() }
        let files = try FileManager.default.contentsOfDirectory(
            at: AnalysisFixtures.url(folder), includingPropertiesForKeys: nil
        ).filter { $0.pathExtension.hasPrefix("xl") }
        var compared = 0
        for file in files {
            let what = Comment(rawValue: file.lastPathComponent)
            let asked = Asked()
            let (session, found) = await openedSession(file) { AskedService(inner: $0, asked: asked) }
            guard let model = found, let size = session.result?.file.size else { continue }
            await model.settle()
            let desk = SimpleDesk(threshold: .zero, flow: SimpleFlow(reading: .zero))
            for _ in 1...2 { desk.refresh(model: model, mode: .simple, sourceSize: size) }
            guard let proposal = model.proposal, proposal.canWrite, let plan = desk.plan(for: model) else { continue }
            let one = book(file.lastPathComponent, .ready(plan))
            let start = model.selection
            let kinds = plan.questions.map(\.kind)

            for ticked in subsets(kinds) {
                let order = BatchQuestions.order(for: one, ticked: ticked)
                if let order { check(order, plan, proposal, ticked, what) }

                // the same in the simple view: its two steps, the ticks, the save
                model.reselect(start)
                await model.settle()
                if plan.needsPermissions { desk.perform(.next, session: session) }
                for question in plan.questions {
                    desk.toggle(question.id, ticked.contains(question.kind), model: model)
                }
                await model.settle()
                desk.perform(.save, session: session)
                if case .choosingTarget = model.phase {
                    model.save(to: place.url.appending(path: "copy." + file.pathExtension))
                    await model.writeTask?.value
                    #expect(asked.take() == order, what)
                    compared += 1
                } else {
                    // no gain, or the signature is not ticked; never a sheet with more to agree to
                    guard case .plan = model.phase else {
                        Issue.record("\(file.lastPathComponent): \(model.phase)")
                        return
                    }
                }
                if desk.step(of: model) == .permissions { desk.perform(.back, session: session) }
            }
        }
        #expect(compared > 0)
    }

    private func check(
        _ order: BatchOrder, _ plan: SimplePlan, _ proposal: PlanProposal, _ ticked: Set<Kind>, _ what: Comment
    ) {
        let agreed = plan.questions.filter { ticked.contains($0.kind) }
        #expect(order.selection.isSubset(of: agreed.reduce(plan.automatic) { $0.union($1.opportunities) }), what)
        #expect(order.granted.isSubset(of: agreed.flatMap(\.grants)), what)
        #expect(Set(proposal.requiredConfirmations(for: order.selection)) == order.granted, what)

        let one = book("a.xlsx", .ready(plan))
        let rows = BatchQuestions.questions([one], included: [one.id])
            .map { BatchQuestions.shown($0, ticked: ticked) }.filter(\.isOn)
        let policy = FormatPolicy(verdict: .spreadsheet, canAnalyze: true, writeScope: .full)
        let write = (try? Planner(policy: policy, opportunities: proposal.opportunities))
            .flatMap { try? $0.plan(selection: order.selection) }
        #expect(write != nil, what)
        #expect(rows.reduce(0) { $0 + $1.names } == write?.book?.removedNames.count ?? 0, what)
        #expect(rows.reduce(0) { $0 + $1.links } == write?.book?.removedLinks.count ?? 0, what)
    }
}
