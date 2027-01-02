import AppKit
import Foundation
import SwiftUI
import Testing
import XLCore
import XLReport

@testable import XLApp

// The list of names under a question of the simple view: what this very question takes away (design 10.2, З-2).

@MainActor
@Suite struct SimpleNamesTests {
    private struct Book {
        let model: OptimizationModel
        let plan: SimplePlan
    }

    private func open(_ fixture: String, in folder: Workfolder) async throws -> Book {
        let (_, found) = await openedSession(try folder.copy(fixture))
        let model = try #require(found)
        await model.settle()
        let proposal = try #require(model.proposal)
        let plan = SimpleQuestions.plan(
            proposal: proposal, selection: model.selection, separate: model.separate, sourceSize: 5_000,
            opening: model.opening, isOpeningChecked: model.isOpeningChecked)
        return Book(model: model, plan: plan)
    }

    private func rows(_ book: Book, _ selection: Set<OpportunityID>) -> [SimpleQuestionRow] {
        SimplePresenter(language: .ru).permissions(
            book.plan, selection: selection, isSignatureTicked: false, showsSignatureHint: false, screen: nil,
            hasMacros: false
        ).questions
    }

    @Test func eachQuestionListsItsOwnNames() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let book = try await open("NAME-001/pos_groups_left_holds.xlsx", in: folder)
        let asked = book.plan.questions.filter { $0.kind == .names || $0.kind == .plainNames }
        try #require(asked.count == 2)

        let all = asked.reduce(into: Set<OpportunityID>()) { $0.formUnion($1.opportunities) }
        for selection in [[], asked[0].opportunities, asked[1].opportunities, all] {
            for question in asked {
                let shown = question.shown(for: selection)
                let row = try #require(rows(book, selection).first { $0.id == question.id })
                let list = try #require(row.list)
                // the list has as many rows as the title of the question says
                #expect(list.names.count == shown.count && list.links.count == shown.links)
                #expect(list.title == "Показать имена: \(shown.count)")
            }
        }
        let both = rows(book, all).compactMap(\.list).map { Set($0.names) }
        #expect(both.count == 2 && both[0].isDisjoint(with: both[1]))
    }

    @Test func theListIsAPartOfTheWholeOneAndEndsWithIt() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let book = try await open("NAME-001/pos_groups_left_holds.xlsx", in: folder)
        let desk = SimpleDesk()
        let lists = rows(book, []).compactMap(\.list)
        try #require(lists.count == 2)

        let first = try #require(await desk.names(lists[0], model: book.model))
        let second = try #require(await desk.names(lists[1], model: book.model))
        #expect(!first.isClosed && first.rows.map(\.value) == lists[0].names.sorted())
        #expect(second.rows.map(\.value) == lists[1].names.sorted())

        let id = try #require(first.rows.first)
        first.need(id, language: .ru)
        await first.loadTask?.value
        let title = try #require(first.loaded[id]?.title)
        first.search(title)
        await first.searchTask?.value
        #expect(first.rows.contains(id))

        // the sheet of the advanced view makes a list of its own and closes the one before
        let sheet = try #require(await book.model.namesList())
        #expect(first.isClosed && second.isClosed && !sheet.isClosed)
        let again = try #require(await desk.names(lists[0], model: book.model))
        #expect(!again.isClosed && again.rows.count == lists[0].names.count)
    }

    /// The list inside a card of the step "Permissions": it is made when it is opened, its rows are read, and it ends with
    /// the screen.
    @Test func theOpenListIsDrawnUnderItsQuestion() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let book = try await open("NAME-001/pos_groups_left_holds.xlsx", in: folder)
        let desk = SimpleDesk()
        var opened: [NamesListModel] = []
        let screen = SimplePresenter(language: .ru).permissions(
            book.plan, selection: [], isSignatureTicked: false, showsSignatureHint: false, screen: nil,
            hasMacros: false)
        let access = SimpleNamesAccess(text: ReportText(language: .ru)) { list in
            let model = await desk.names(list, model: book.model)
            if let model { opened.append(model) }
            return model
        }
        let view = SimplePermissionsView(screen: screen, names: access, toggle: { _, _ in })
            .environment(\.opensSimpleDisclosures, true)
            .disclosureGroupStyle(WholeLineDisclosureStyle())
            .background(Color(.windowBackgroundColor))
        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: 0, width: 760, height: 1_000), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        for _ in 1...3_000 where opened.count < 2 || opened.contains(where: \.loaded.isEmpty) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(opened.count == 2 && opened.allSatisfy { !$0.loaded.isEmpty && !$0.isClosed })
        if let content = window.contentView { _ = try png(of: content, "permissions-names-open") }
        window.contentView = nil
    }

    @Test func aQuestionAboutSomethingElseHasNoList() async throws {
        let question = SimpleQuestion(
            id: "rules", kind: .rules, opportunities: [], grants: [], savedBytes: 1, isRequired: false,
            fixesOpening: false, count: 3)
        let screen = SimplePresenter(language: .en).permissions(
            SimplePlan(automatic: [], questions: [question], advancedOnly: [], advancedOnlyBytes: 0), selection: [],
            isSignatureTicked: false, showsSignatureHint: false, screen: nil, hasMacros: false)
        #expect(screen.questions.first?.list == nil)
    }
}

@MainActor
@Suite struct QuietTextTests {
    /// Of WCAG 2.
    private func luminance(_ color: NSColor) throws -> Double {
        let rgb = try #require(color.usingColorSpace(.sRGB))
        func linear(_ value: CGFloat) -> Double {
            value <= 0.04045 ? Double(value) / 12.92 : pow((Double(value) + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
    }

    /// On the window, on the card of a question and on the card of a warning, as they are drawn now.
    private func contrasts(isDark: Bool) throws -> [Double] {
        let window = try #require(NSColor.windowBackgroundColor.usingColorSpace(.sRGB))
        let text = try luminance(Color.quietTextColor)
        let orange = try #require(NSColor.systemOrange.usingColorSpace(.sRGB))
        let primary = try #require((isDark ? NSColor.white : .black).usingColorSpace(.sRGB))
        let grounds = [
            window, try #require(window.blended(withFraction: 0.05, of: primary)),
            try #require(window.blended(withFraction: 0.14, of: orange)),
        ]
        return try grounds.map { ground in
            let other = try luminance(ground)
            return (max(text, other) + 0.05) / (min(text, other) + 0.05)
        }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theContrastIsEnoughOnTheWindowAndOnTheCards(name: NSAppearance.Name) throws {
        let appearance = try #require(NSAppearance(named: name))
        var found: [Double] = []
        var thrown: (any Error)?
        appearance.performAsCurrentDrawingAppearance {
            do { found = try contrasts(isDark: name == .darkAqua) } catch { thrown = error }
        }
        #expect(thrown == nil)
        #expect(found.count == 3 && found.allSatisfy { $0 >= 4.5 }, "\(found)")
    }
}
