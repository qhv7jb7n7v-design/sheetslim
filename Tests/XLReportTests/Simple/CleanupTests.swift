import Foundation
import Testing
import XLCore
import XLModules
import XLReport

/// What a plan is going to take away, against the copy that is written from it.
@Suite struct CleanupTests {
    @Test(arguments: [
        ("NAME-001/pos_groups_all.xlsx", [Cleanup.Kind.names]), ("LINK-001/pos_after_names.xlsx", [.names, .links]),
        ("RANGE-001/pos_data_and_form.xlsx", [.cells]), ("RANGE-003/pos_exact_copy.xlsx", [.rules]),
        ("STYLE-002/pos_merge_basic.xlsx", [.styles]), ("STYLE-003/pos_macro_book.xlsm", [.styles]),
        ("PKG-003/pos_calcchain.xlsx", [.calcChain]), ("META-001/pos_printer_settings.xlsx", [.printer]),
    ])
    func thePlanAlreadyKnows(fixture: String, kinds: [Cleanup.Kind]) async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let book = try #require(try await RealBook(try folder.copy(fixture)))
        let (offered, findings) = (book.proposal.opportunities, book.proposal.findings)
        let all = Set(offered.map(\.id))

        let estimate = try await book.session.estimate(all)
        let planned = Cleanup(
            of: offered, selected: all, savings: estimate.savings, sheets: book.sheets, findings: findings)
        let guessed = Cleanup(of: offered, selected: all, sheets: book.sheets, findings: findings)
        let report = try await book.session.execute(
            all, granted: Set(WriteConfirmation.allCases),
            to: .sibling(folder.url.appending(path: "copy.xlsx"), overwrite: false), progress: NoExecutionProgress())
        let written = Cleanup(report, of: offered, sheets: book.sheets, findings: findings)

        #expect(planned == written)
        #expect(Set(written.items.map(\.kind)).isSuperset(of: kinds), "\(written.items)")
        // without a dry run only what is counted in bytes is missing
        #expect(guessed.items == written.items.filter { $0.kind != .calcChain })
        #expect(guessed.packed == 0)
    }

    /// Only what is selected goes: a name that one of another group holds stays, and nothing selected takes nothing.
    @Test func aPartOfThePlan() async throws {
        let book = try #require(try await RealBook(Fixtures.url("NAME-001/pos_groups_left_holds.xlsx")))
        let offered = book.proposal.opportunities
        func names(_ selected: Set<OpportunityID>) -> Cleanup.Item? {
            Cleanup(of: offered, selected: selected, sheets: book.sheets, findings: []).items
                .first { $0.kind == .names }
        }
        let groups = offered.filter { $0.module == NameOptimizer.moduleID }.map(\.id)
        let whole = try #require(names(Set(groups)))
        let alone = groups.compactMap { names([$0])?.removed }
        #expect(alone.reduce(0, +) < whole.removed)
        #expect(names([]) == nil)
        #expect(Cleanup(of: offered, selected: [], sheets: book.sheets, findings: []).items.isEmpty)
    }
}
