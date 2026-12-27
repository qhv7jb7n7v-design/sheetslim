import Foundation
import Testing

@testable import XLCore

/// The last names that led to `trial-unused.xlsx` went, Excel dropped the link itself, and `[2]` became `[1]` in every
/// formula: two exports of the probe of 27.12.2026 inside Excel.
@Suite struct HealLinkTests {
    private let sheet = HealPair.sheet
    private let workbook = "xl/workbook.xml"
    private let links = "xl/externalLinks/_rels/externalLink1.xml.rels"
    private let anyName = #"<definedName name="Порог">"#

    private func pair() async throws -> HealPair {
        var pair = try await HealPair("link-0", "link-healed")
        pair.ticked = pair.allTicked
        return pair
    }

    @Test func theNumbersMoved() async throws {
        let report = try await pair().report()
        #expect(report.outcome == .same, "\(report.lines) \(report.unreadable)")
        #expect(report.emptyLinks == 1)
        #expect(report.removed.names == 60)
    }

    @Test func theFormulaLeadsToAnotherWorkbook() async throws {
        var pair = try await pair()
        // the letters of the formulas are the same, the workbook behind the number is not
        pair.new(links, "trial-source.xlsx", "trial-unused.xlsx")
        let report = try await pair.report()
        #expect(report.outcome == .different)
        #expect(Set(report.differences.map(\.kind)) == [.formula, .externalLink])
        #expect(report.lines.contains("externalLink trial-source.xlsx"))
    }

    @Test func theNumberDidNotMoveWithTheLink() async throws {
        var pair = try await pair()
        // both links stay, one formula goes to the other one
        for (part, text) in pair.before
        where part.contains("externalLink") || part.contains("workbook.xml.rels") || part == "[Content_Types].xml" {
            pair.after[part] = text
        }
        let list = #"<externalReferences><externalReference r:id="rId3"/>"#
        pair.new(workbook, list, list + #"<externalReference r:id="rId4"/>"#)
        pair.after[sheet] = pair.after[sheet]?.replacing("[1]Лист1", with: "[2]Лист1")
        #expect(try await pair.report().outcome == .same)
        pair.new(sheet, "<f>[2]Лист1!$A$1+A5</f>", "<f>[1]Лист1!$A$1+A5</f>")
        #expect(try await pair.report().lines == ["formula I5"])
    }

    @Test func theOrderOfLinksIsNotTheirMeaning() async throws {
        var pair = try await pair()
        for (part, text) in pair.before { pair.after[part] = text }
        pair.ticked = .init()
        let (first, second) = (#"<externalReference r:id="rId3"/>"#, #"<externalReference r:id="rId4"/>"#)
        pair.new(workbook, first + second, second + first)
        // every formula and name says the other workbook now
        let report = try await pair.report()
        #expect(Set(report.differences.map(\.kind)) == [.formula, .nameChanged])
    }

    @Test func otherSavedValues() async throws {
        var pair = try await pair()
        pair.new("xl/externalLinks/externalLink1.xml", "<v>5</v>", "<v>6</v>")
        #expect(try await pair.report().lines == ["externalLink trial-source.xlsx"])
    }

    /// Whatever still says `[1]`, the link must not go, and what it says now leads elsewhere.
    @Test(arguments: [
        ("name", "nameChanged Порог"), ("rule", "conditionalFormatting A2:A200"),
        ("validation", "sheetOther dataValidations"), ("formula", "formula I2"), ("chart", "partChanged"),
        ("list", "partChanged"),
    ])
    func aLinkInUseMustNotGo(_ place: String, _ line: String) async throws {
        var pair = try await pair()
        let use = "[1]Лист1!$B$1"
        switch place {
        case "name": pair.both(workbook, anyName + "Настройки!$B$1", anyName + use)
        case "rule": pair.both(sheet, "<formula>50</formula>", "<formula>\(use)</formula>")
        case "validation":
            pair.both(
                sheet, "<pageMargins ",
                #"<dataValidations count="1"><dataValidation type="list" sqref="M1"><formula1>\#(use)</formula1></dataValidation></dataValidations><pageMargins "#
            )
        case "formula":
            pair.old(sheet, "<f>[2]Лист1!$A$1+A2</f>", "<f>\(use)</f>")
            pair.new(sheet, "<f>[1]Лист1!$A$1+A2</f>", "<f>\(use)</f>")
        case "chart":
            pair.add(
                "xl/charts/chart1.xml",
                #"<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart"><c:f>\#(use)</c:f></c:chartSpace>"#
            )
        default:
            // an element this code has never heard of
            pair.add("xl/ctrlProps/ctrlProp1.xml", #"<x xmlns="urn:x" range="\#(use)"/>"#)
        }
        let report = try await pair.report()
        #expect(Set(report.lines) == [line, "externalLink trial-unused.xlsx"], "\(report.unreadable)")
    }

    @Test func aChartMovesWithTheNumbers() async throws {
        var pair = try await pair()
        func chart(_ number: Int, _ title: String) -> String {
            #"<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart"><c:v>\#(title)</c:v><c:f>[\#(number)]Лист1!$A$1</c:f></c:chartSpace>"#
        }
        pair.add("xl/charts/chart1.xml", chart(2, "[2]"))
        pair.after["xl/charts/chart1.xml"] = chart(1, "[2]")
        #expect(try await pair.report().outcome == .same)
        // a title is no formula
        pair.after["xl/charts/chart1.xml"] = chart(1, "[1]")
        #expect(try await pair.report().lines == ["partChanged"])
    }

    @Test func textInAFormulaIsNoLink() async throws {
        var pair = try await pair()
        pair.old(sheet, "<f>[2]Лист1!$A$1+A2</f>", #"<f>"[2]"&amp;[2]Лист1!$A$1</f>"#)
        pair.new(sheet, "<f>[1]Лист1!$A$1+A2</f>", #"<f>"[2]"&amp;[1]Лист1!$A$1</f>"#)
        #expect(try await pair.report().outcome == .same)
        pair.new(sheet, #""[2]""#, #""[1]""#)
        #expect(try await pair.report().lines == ["formula I2"])
    }

    @Test func aLinkNoNameLedToMustNotGo() async throws {
        var pair = try await pair()
        pair.before[workbook] = pair.before[workbook]?.replacing("[1]Лист1", with: "[2]Лист1")
        #expect(try await pair.report().lines == ["externalLink trial-unused.xlsx"])
    }

    /// Saving the workbook with the pane open leaves a trace of the pane in it.
    @Test func thePaneInTheFileDoesNotCount() async throws {
        var pair = try await pair()
        for part in pair.before.keys where part.contains("webextensions") { pair.before[part] = nil }
        pair.before["_rels/.rels"] = pair.before["_rels/.rels"].map { text in
            text.components(separatedBy: "<Relationship ").filter { !$0.contains("webext") }.joined(
                separator: "<Relationship ")
        }
        let report = try await pair.report()
        #expect(report.outcome == .same, "\(report.lines)")
        #expect(try await pair.report(ownAddIns: HealCheck.ownAddIns).lines == ["partChanged"])
    }
}
