import Foundation
import Testing

@testable import XLCore
@testable import XLReport

private let part = PartName(rawValue: "/xl/worksheets/sheet1.xml")

private func counts(_ names: Int = 0, _ styles: Int = 0, _ rows: Int = 0) -> HealReport.Counts {
    var counts = HealReport.Counts()
    (counts.names, counts.styles, counts.rows) = (names, styles, rows)
    return counts
}

/// Of `asked` names some went, some stayed, some were never there.
private func found(
    _ outcome: HealOutcome, removed: Int = 0, kept: Int = 0, unknown: Int = 0, differences: [HealDifference] = [],
    differenceCount: Int? = nil, unreadable: Int = 0, links: Int = 0, listed: Int = .max
) -> HealReport {
    let left = (0..<kept).map { HealRemoval.Name("n\(removed + $0)") }
    return HealReport(
        outcome: outcome, removed: counts(removed), kept: counts(kept),
        keptItems: HealRemoval(names: Array(left.prefix(listed))), unknown: counts(unknown),
        unknownItems: HealRemoval(), differences: differences, differenceCount: differenceCount ?? differences.count,
        recalculated: [], recalculatedCount: outcome == .recalculated ? 7 : 0, recalculatedCharts: 0, builtInStyles: 0,
        emptyLinks: links, unreadable: [], unreadableCount: unreadable)
}

private func asked(_ count: Int) -> HealTasks {
    HealTasks(names: (0..<count).map { NameTask(name: "n\($0)", sheet: nil, isHidden: $0 % 2 == 1) })
}

private func check(_ found: HealReport, _ count: Int, _ language: ReportLanguage = .ru) -> CheckReport {
    CheckReport(found, asked: asked(count), sheets: nil, language: language)
}

@Suite struct CheckReportTests {
    private let difference = HealDifference(.value, part, sheet: "План", place: "B5")

    @Test(arguments: HealOutcome.allCases)
    func everyOutcome(_ outcome: HealOutcome) {
        let lines = outcome == .different ? [difference] : []
        let whole = check(found(outcome, removed: 3, differences: lines), 3)
        let half = check(found(outcome, removed: 1, kept: 2, differences: lines), 3)
        let alien = check(found(outcome, removed: 2, unknown: 1, differences: lines), 3)
        switch outcome {
        case .same: #expect(whole.result == .asPlanned && half.result == .partlyDone && alien.result == .failed)
        case .recalculated:
            #expect(whole.result == .recalculated && half.result == .partlyDone && alien.result == .failed)
            #expect(whole.recalculated == 7)
        case .different: #expect([whole, half, alien].allSatisfy { $0.result == .different })
        case .unreadable: #expect([whole, half, alien].allSatisfy { $0.result == .failed })
        }
    }

    /// Unknown is not zero: neither numbers nor lists come with a failure.
    @Test func failureHasNoAccount() throws {
        for report in [
            check(found(.unreadable, removed: 3), 3), check(found(.same, removed: 3, unreadable: 1), 3),
            check(found(.same, removed: 2, unknown: 1), 3), check(found(.same, removed: 2), 3),
        ] {
            #expect(report.result == .failed && report.account == .unknown)
            #expect(report.removed == nil && report.notRemoved == nil && report.notRemovedCounts == nil)
            #expect(!(try panelJSON(report)).contains("emoved\""))
        }
        // the difference is told, the account is not made up
        let lost = check(found(.different, removed: 2, differences: [difference], unreadable: 1), 3)
        #expect(lost.result == .different && lost.account == .unknown && lost.removed == nil)
    }

    @Test(arguments: [HealOutcome.same, .recalculated, .different])
    func accountIsExact(_ outcome: HealOutcome) {
        let lines = outcome == .different ? [difference] : []
        let report = check(found(outcome, removed: 1, kept: 3, differences: lines), 4)
        #expect(report.account == .exact && report.removed == HealCounts(names: 1, styles: 0, rows: 0))
        #expect(report.notRemoved == HealTasks(names: Array(asked(4).names.dropFirst())))
        #expect(report.notRemovedCounts?.names == 3)
        // the list has no limit: only that of the differences has one
        let long = check(found(outcome, removed: 1, kept: 150, differences: lines), 151)
        #expect(long.account == .exact && long.notRemoved?.names == Array(asked(151).names.dropFirst()))
        // a list that was cut on the way is not passed for a whole one
        let cut = check(found(outcome, removed: 1, kept: 150, differences: lines, listed: 100), 151)
        #expect(cut.account == .numbers && cut.notRemoved == nil && cut.notRemovedCounts?.names == 150)
        // nothing went: what stayed is what was asked for
        let none = check(found(outcome, kept: 150, differences: lines, listed: 100), 150)
        #expect(none.account == .exact && none.notRemoved == asked(150))
    }

    @Test func restOfDifferences() {
        let report = check(
            found(
                .different, differences: Array(repeating: difference, count: 100), differenceCount: 1_234, links: 2), 0)
        #expect(report.differences.count == 100 && report.moreDifferences == 1_134 && report.linksGone == 2)
        // the numbers are believed before the word
        #expect(check(found(.same, differenceCount: 1), 0).result == .different)
    }

    @Test(arguments: HealDifference.Kind.allCases)
    func everyKindHasWords(_ kind: HealDifference.Kind) {
        for language in ReportLanguage.allCases {
            let localizer = Localizer(language: language)
            #expect(localizer.hasText(for: "panel.difference.\(kind.rawValue)"))
            let places = PanelPlaces(nil, localizer)
            let whole = HealDifference(kind, part, sheet: "План", place: "B5", name: "Имя")
            for difference in [whole, HealDifference(kind, part)] {
                let place = CheckReport.place(difference, places, localizer)
                expectClean([place.text], language, "\(kind)")
            }
            let place = CheckReport.place(whole, places, localizer)
            #expect(place.sheet == nil || place.address == "B5" && place.text.contains("План, B5"))
        }
        // an element of the file is not a name for a person
        let element = CheckReport.place(
            HealDifference(kind, part, sheet: "План", place: "x", name: "sheetViews"),
            PanelPlaces(nil, Localizer(language: .ru)),
            Localizer(language: .ru))
        #expect(element.address == nil)
        if ![HealDifference.Kind.externalLink].contains(kind), !kind.rawValue.hasPrefix("name"),
            !kind.rawValue.hasPrefix("style") || kind == .styleSheet
        {
            #expect(!element.text.contains("sheetViews"))
        }
    }

    /// Two exports of Excel for Mac. The tasks are those the pane would have been given.
    @Test(arguments: ReportLanguage.allCases)
    func realPair(_ language: ReportLanguage) async throws {
        func read(_ name: String) async -> PreflightResult {
            await preflight(Fixtures.url("heal/\(name).xlsx"), limits: ReadLimits(), log: QuietLog())
        }
        let tasks = try await PanelBook("heal/link-0.xlsx").report().treatments.map(\.tasks)
        let all = HealTasks(names: tasks.flatMap(\.names), styles: tasks.flatMap(\.styles), rows: tasks.flatMap(\.rows))
        let healed = try await CheckReport.make(
            before: await read("link-0"), after: await read("link-healed"), asked: all, language: language)
        try expectGolden(try panelJSON(healed), "panel/check.link.\(language.rawValue).json")

        let same = try await CheckReport.make(
            before: await read("link-0"), after: await read("link-0"), asked: HealTasks(), language: language)
        #expect(same.result == .asPlanned && same.account == .exact && same.removed == .zero)
        // nothing was done
        let idle = try await CheckReport.make(
            before: await read("link-0"), after: await read("link-0"), asked: all, language: language)
        #expect(idle.result == .partlyDone && idle.notRemoved == all && idle.account == .exact)
    }
}
