import Foundation
import XLCore
import XLModules
import XLReport

/// The questions of many workbooks brought together, and back: what a workbook is written with (design 8.1, section 2).
/// Pure functions of the plans of the simple view; each is linear in the workbooks and cheap enough for a redraw.
enum BatchQuestions {
    /// Of the ticked `.ready` workbooks. The signature first, then the greatest saving; equal ones in the order of
    /// `SimpleQuestion.Kind`. The ticks move nothing.
    static func questions(_ books: [BatchBook], included: Set<UUID>) -> [BatchQuestion] {
        var entries: [SimpleQuestion.Kind: [BatchQuestion.Entry]] = [:]
        for book in books where included.contains(book.id) {
            for question in own(book) {
                entries[question.kind, default: []].append(
                    BatchQuestion.Entry(id: book.id, name: book.name, question: question, hasMacros: book.hasMacros))
            }
        }
        func saved(_ entry: BatchQuestion.Entry) -> Int64 { entry.question.savedBytes ?? 0 }
        // `sorted` is stable
        return SimpleQuestion.Kind.allCases
            .compactMap { kind in
                entries[kind].map { found in
                    BatchQuestion(
                        kind: kind,
                        entries: found.sorted {
                            saved($0) == saved($1)
                                ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                                : saved($0) > saved($1)
                        })
                }
            }
            .map { (question: $0, bytes: $0.entries.reduce(0) { $0 + saved($1) }) }
            .sorted {
                let (left, right) = ($0.question.kind == .signature, $1.question.kind == .signature)
                return left == right ? $0.bytes > $1.bytes : left
            }
            .map(\.question)
    }

    /// What the simple view would write this workbook with, were the same questions ticked in it: the automatic
    /// operations and those of its own ticked questions, with the consents of these questions only. nil: it is signed
    /// and the signature is not ticked, or there is nothing to write.
    static func order(for book: BatchBook, ticked: Set<SimpleQuestion.Kind>) -> BatchOrder? {
        guard let plan = book.verdict.plan else { return nil }
        let questions = own(book)
        guard questions.allSatisfy({ !$0.isRequired || ticked.contains($0.kind) }) else { return nil }
        let agreed = questions.filter { ticked.contains($0.kind) }
        var selection = agreed.reduce(into: plan.automatic) { $0.formUnion($1.opportunities) }
        var granted = agreed.reduce(into: Set<WriteConfirmation>()) { $0.formUnion($1.grants) }

        // links of which none goes with these names are not written, as in `OptimizationModel.writeSelection`
        let links = OpportunityID(rawValue: LinkOptimizer.moduleID.rawValue)
        if selection.contains(links), selection.count > 1,
            agreed.allSatisfy({ $0.shown(for: selection).links == 0 })
        {
            selection.remove(links)
            granted.remove(.externalLinkRemoval)
        }
        return selection.isEmpty ? nil : BatchOrder(selection: selection, granted: granted)
    }

    /// The row of a question with these ticks. Ticked or not, it says what its tick gives; the names that go only
    /// together with those of the other question are counted when that one is ticked in the same workbook.
    static func shown(_ question: BatchQuestion, ticked: Set<SimpleQuestion.Kind>) -> BatchQuestionShown {
        let entries = question.entries.map { entry in
            BatchQuestion.Entry(
                id: entry.id, name: entry.name, question: shown(entry.question, ticked: ticked),
                hasMacros: entry.hasMacros)
        }
        func sum(_ value: (SimpleQuestion) -> Int) -> Int { entries.reduce(0) { $0 + value($1.question) } }
        func count(_ holds: (SimpleQuestion) -> Bool) -> Int { entries.count { holds($0.question) } }
        let isAboutNames = question.kind == .names || question.kind == .plainNames
        let isAboutPrinter = question.kind == .printer

        var grants: [WriteConfirmation: Int] = [:]
        var warnings: [BatchQuestionShown.Warning] = []
        for entry in entries {
            for grant in entry.question.grants { grants[grant, default: 0] += 1 }
            for text in SimplePresenter.unseen(entry.question, hasMacros: entry.hasMacros) {
                if let index = warnings.firstIndex(where: { $0.text == text }) {
                    warnings[index].books += 1
                } else {
                    warnings.append(BatchQuestionShown.Warning(text: text, books: 1))
                }
            }
        }
        return BatchQuestionShown(
            kind: question.kind, isOn: ticked.contains(question.kind), entries: entries,
            names: isAboutNames ? sum(\.count) : 0, links: isAboutNames ? sum(\.links) : 0,
            sheets: isAboutPrinter ? sum(\.count) : 0,
            bytes: entries.reduce(0) { $0 + ($1.question.savedBytes ?? 0) },
            macroBooks: entries.count { $0.hasMacros }, openingBooks: count(\.fixesOpening),
            fasterBooks: count(\.savesFaster),
            grants: grants.map { BatchQuestionShown.Grant(confirmation: $0.key, books: $0.value) }
                .sorted { $0.confirmation < $1.confirmation },
            warnings: warnings)
    }

    /// `.fromAdvanced` cannot be here, for nothing is selected before the plan is made; were it, nobody would be shown
    /// its words, so it is not taken.
    private static func own(_ book: BatchBook) -> [SimpleQuestion] {
        book.verdict.plan?.questions.filter { $0.kind != .fromAdvanced } ?? []
    }

    private static func shown(_ question: SimpleQuestion, ticked: Set<SimpleQuestion.Kind>) -> SimpleQuestion {
        let other: SimpleQuestion.Kind
        switch question.kind {
        case .names: other = .plainNames
        case .plainNames: other = .names
        default: return question
        }
        // the only other operations in the keys are those of the other question: nothing comes from the advanced view
        let rest = question.removals.keys.reduce(into: Set<OpportunityID>()) { $0.formUnion($1) }
            .subtracting(question.opportunities)
        return question.shown(for: ticked.contains(other) ? rest.union(question.opportunities) : [])
    }
}

/// One row of the step "Permissions" of the batch: everything `BatchPresenter` needs for its words, and no words but
/// the keys of the warnings, which are the same as in the simple view. All sums are over `entries`.
struct BatchQuestionShown: Sendable, Equatable, Identifiable {
    /// What a tick consents to, and in how many of the workbooks: "a macro that looks for the last row…" may be about
    /// some of them only.
    struct Grant: Sendable, Equatable {
        let confirmation: WriteConfirmation
        let books: Int
    }

    /// What could not be looked through, and in how many of the workbooks.
    struct Warning: Sendable, Equatable {
        let text: UIKey
        var books: Int
    }

    let kind: SimpleQuestion.Kind
    let isOn: Bool
    /// The workbooks, in the order of the question; the numbers in their `question` are for these ticks.
    let entries: [BatchQuestion.Entry]
    /// `.names`, `.plainNames`: in the ticked rows they add up to what the copies lose. 0 for the others.
    let names: Int
    let links: Int
    /// `.printer`: the sheets whose settings of the printer go. 0 for the others.
    let sheets: Int
    /// A guess of the modules; 0: not worth a figure.
    let bytes: Int64
    let macroBooks: Int
    /// In so many it removes every reason why Excel may not open the workbook.
    let openingBooks: Int
    /// So many Excel saves faster.
    let fasterBooks: Int
    /// In the order of `WriteConfirmation`.
    let grants: [Grant]
    let warnings: [Warning]

    var id: SimpleQuestion.Kind { kind }
    var books: Int { entries.count }
}
