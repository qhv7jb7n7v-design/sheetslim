import Foundation
import Testing
import XLCore
import XLReport

@testable import XLApp

// Design 8.1: the words and figures of the batch. The workbooks are made up; no file is read.

func batchPlan(_ questions: [SimpleQuestion] = [], advancedOnly: Set<OpportunityID> = []) -> SimplePlan {
    SimplePlan(
        automatic: Set(["PKG-001", "RANGE-001", "STYLE-003"].map { OpportunityID(rawValue: $0) }), questions: questions,
        advancedOnly: advancedOnly,
        advancedOnlyBytes: 0)
}

let batchFailedCheck = L1Report(failures: [], partsChecked: 0, duration: Fixed1(rounding: 0))

func batchBook(
    _ name: String, _ size: Int64, saves: Int64 = 0, _ verdict: BatchVerdict = .ready(batchPlan()),
    hasMacros: Bool = false, looksLikeCopy: Bool = false
) -> BatchBook {
    BatchBook(
        id: UUID(), url: URL(filePath: "/Books/" + name), size: size, sha256: "0", verdict: verdict,
        automaticBytes: saves, hasMacros: hasMacros, looksLikeCopy: looksLikeCopy)
}

func batchQuestion(
    _ kind: SimpleQuestion.Kind, grants: Set<WriteConfirmation>, saves: Int64? = nil, fixes: Bool = false,
    count: Int = 0, links: Int = 0, warnings: Set<String> = [], faster: Bool = false
) -> SimpleQuestion {
    SimpleQuestion(
        id: "q", kind: kind, opportunities: [OpportunityID(rawValue: "NAME-001")], grants: grants, savedBytes: saves,
        isRequired: kind == .signature, fixesOpening: fixes, count: count, links: links, warnings: warnings,
        savesFaster: faster)
}

func batchAsked(_ kind: SimpleQuestion.Kind, _ of: [(BatchBook, SimpleQuestion)]) -> BatchQuestion {
    BatchQuestion(
        kind: kind,
        entries: of.map { BatchQuestion.Entry(id: $0.id, name: $0.name, question: $1, hasMacros: $0.hasMacros) })
}

func batchSnapshot(
    _ state: BatchState = .choosing, step: SimpleStep = .found, books: [BatchBook] = [],
    included: [BatchBook]? = nil, questions: [BatchQuestion] = [], ticked: Set<SimpleQuestion.Kind> = [],
    toWrite: Int? = nil, inner: Int = 0, unreadable: Int = 0, folder: BatchFolderFailure? = nil
) -> BatchSnapshot {
    let chosen = included ?? books.filter { $0.verdict.plan != nil }
    return BatchSnapshot(
        state: state, step: step,
        intake: BatchIntakeResult(files: [], innerFolders: inner, unreadableFolders: unreadable), books: books,
        included: Set(chosen.map(\.id)), questions: questions, ticked: ticked, folderFailure: folder,
        toWrite: toWrite ?? chosen.count)
}

func batchResult(
    _ outcomes: [(BatchBook, BatchOutcome)], cancelled: Bool = false, stoppedBy: ExecutionError? = nil,
    verified: Bool = true
) -> BatchResult {
    BatchResult(
        folder: URL(filePath: "/Copies/Оптимизировано 27.12.2026 10.45", directoryHint: .isDirectory),
        entries: outcomes.map { BatchResult.Entry(id: $0.id, name: $0.name, outcome: $1) }, wasCancelled: cancelled,
        stoppedBy: stoppedBy, originalsVerified: verified)
}

func batchWritten(_ book: BatchBook, _ after: Int64, _ items: [Cleanup.Item] = [], packed: Int64 = 0) -> BatchOutcome {
    .written(
        BatchCopy(
            url: URL(filePath: "/Copies/" + book.name), before: book.size, after: after,
            cleanup: Cleanup(items: items, packed: packed)))
}

private func screen(
    _ snapshot: BatchSnapshot, _ language: ReportLanguage = .ru, count: @escaping BatchCounter = BatchFigures.sums
) -> BatchScreen {
    BatchPresenter(language: language, count: count).screen(snapshot)
}

private func found(_ snapshot: BatchSnapshot) throws -> BatchFoundScreen {
    guard case .found(let found) = screen(snapshot).content else { throw Missing() }
    return found
}

private func permissions(
    _ snapshot: BatchSnapshot, _ language: ReportLanguage = .ru, count: @escaping BatchCounter = BatchFigures.sums
) throws -> BatchPermissionsScreen {
    guard case .permissions(let shown) = screen(snapshot, language, count: count).content else { throw Missing() }
    return shown
}

private func finished(_ result: BatchResult, _ books: [BatchBook]) throws -> BatchFinishedScreen {
    guard case .finished(let shown) = screen(batchSnapshot(.finished(result), step: .copy, books: books)).content
    else { throw Missing() }
    return shown
}

private struct Missing: Error {}

/// With ordinary spaces, to compare with what is typed here.
private func plain(_ text: String?) -> String? { text?.replacing("\u{A0}", with: " ") }

@Suite struct BatchPresenterTests {
    // MARK: Findings

    @Test func theSizesAreOfTheTickedBooksAndOfWhatGoesWithoutAsking() throws {
        let (small, big) = (
            batchBook("a.xlsx", 10_000_000, saves: 1_000_000), batchBook("b.xlsx", 30_000_000, saves: 9_000_000)
        )
        let all = try found(batchSnapshot(books: [small, big]))
        #expect(all.title == "2 книги можно уменьшить")
        #expect(plain(all.sizes?.sizes) == "40,0 МБ → ≈ 30,0 МБ")
        #expect(plain(all.sizes?.less) == "меньше на ≈ 10,0 МБ (25 %)")
        #expect(all.sizes?.status == nil)
        #expect(all.books.map(\.name) == ["b.xlsx", "a.xlsx"], "the heaviest first")

        let one = try found(batchSnapshot(books: [small, big], included: [small]))
        #expect(one.title == all.title, "a heading that changes takes the focus of VoiceOver")
        #expect(plain(one.sizes?.sizes) == "10,0 МБ → ≈ 9,0 МБ")
        #expect(one.sizes?.status == "по отмеченным книгам: 1 из 2")
        #expect(one.books.map(\.isOn) == [false, true])
    }

    @Test(arguments: [(1, "1 книгу"), (3, "3 книги"), (5, "5 книг"), (21, "21 книгу")])
    func theNumberAgreesWithTheWord(number: Int, words: String) throws {
        let books = (0..<number).map { batchBook("\($0).xlsx", 1_000_000, saves: 1_000) }
        #expect(try found(batchSnapshot(books: books)).title == words + " можно уменьшить")
    }

    @Test func aBookForQuestionsAloneIsNotPromisedToShrink() throws {
        let shown = try found(batchSnapshot(books: [batchBook("a.xlsx", 5_000_000)]))
        #expect(shown.title == "1 книгу можно оптимизировать")
        #expect(plain(shown.sizes?.sizes) == "5,0 МБ" && shown.sizes?.less == nil)
    }

    @Test func theNextStepIsAnnounced() throws {
        let book = batchBook("a.xlsx", 5_000_000, saves: 1_000)
        func words(_ questions: [BatchQuestion], _ books: [BatchBook]) throws -> String? {
            try found(batchSnapshot(books: books, questions: questions)).lines.last.flatMap { plain($0.text) }
        }
        let names = batchAsked(.names, [(book, batchQuestion(.names, grants: [.definedNameRemoval], saves: 2_000_000))])
        #expect(
            try words([names], [book]) == "С вашего разрешения можно убрать ещё ≈ 2,0 МБ. Спросим на следующем шаге.")
        let signed = batchAsked(.signature, [(book, batchQuestion(.signature, grants: [.signedPackage]))])
        #expect(try words([signed], [book])?.contains("подписанные") == true)
        #expect(try words([], [book]) == "Правок, на которые нужно ваше разрешение, мы не нашли.")
        let little = batchBook(
            "b.xlsx", 5_000_000, saves: 1_000, .ready(batchPlan(advancedOnly: [OpportunityID(rawValue: "NAME-001")])))
        #expect(try words([], [little])?.hasPrefix("Спрашивать вас не о чем") == true)
    }

    @Test func theSkippedAreNamedWithTheReason() throws {
        let books =
            [
                batchBook("old.xls", 1, .skipped(.refused(.legacyXls))), batchBook("x.xlsx", 1, .skipped(.noPlan)),
                batchBook("c.xlsx", 2_000, .compact), batchBook("broken.xlsx", 1, .skipped(.needsRepair)),
            ] + (0..<6).map { batchBook("\($0).xlsx", 1_000_000, saves: 1_000) }
        let shown = try found(batchSnapshot(books: books, inner: 2, unreadable: 1))
        #expect(shown.lists.map(\.title) == ["Пропустим: 3", "Уже компактные: 1"])
        #expect(shown.lists.first?.rows.map(\.name) == ["broken.xlsx", "old.xls", "x.xlsx"])
        #expect(shown.lists.first?.rows.first?.text?.contains("починить") == true)
        #expect(shown.lists.allSatisfy { !$0.isOpen })
        #expect(shown.lines.contains { $0.text.hasPrefix("Ещё 4 книги не возьмём") })
        #expect(shown.notes.count == 2)
    }

    @Test func aCopyByItsNameSaysWhyItIsNotTicked() throws {
        let copy = batchBook("План (оптимизировано).xlsx", 9_000, saves: 10, looksLikeCopy: true)
        let shown = try found(batchSnapshot(books: [copy, batchBook("a.xlsx", 9_000, saves: 10)], included: []))
        #expect(shown.sizes == nil && shown.lines.isEmpty)
        #expect(shown.books.first { $0.id == copy.id }?.note != nil)
        #expect(shown.books.first { $0.id == copy.id }?.spoken.contains("готовая копия") == true)
    }

    @Test func nothingToDoSaysWhy() throws {
        let compact = batchBook("a.xlsx", 9_000, .compact)
        let locked = batchBook("b.xlsx", 9_000, .skipped(.refused(.encrypted)))
        func title(_ books: [BatchBook]) throws -> String { try found(batchSnapshot(books: books)).title }
        #expect(try title([compact, batchBook("c.xlsx", 1, .compact)]) == "Эти книги уже компактные")
        #expect(try title([compact]) == "Эта книга уже компактная")
        #expect(try title([locked]) == "Эту книгу оптимизировать нельзя")
        #expect(
            try title([locked, batchBook("d.xlsx", 1, .skipped(.unreadable))]) == "Эти книги оптимизировать нельзя")
        #expect(try title([compact, locked]) == "Оптимизировать здесь нечего")
        #expect(try title([]) == "Книг Excel здесь не нашлось")
        #expect(try found(batchSnapshot(books: [compact, locked])).lists.first?.isOpen == true)
        let chrome = try #require(screen(batchSnapshot(books: [compact, locked])).chrome)
        #expect(chrome.primary?.action == .anotherBook && chrome.extra.isEmpty)
    }

    // MARK: Frame

    @Test func theMainButtonLeadsToTheQuestionsOrToThePanel() throws {
        let book = batchBook("a.xlsx", 5_000_000, saves: 1_000)
        let names = batchAsked(.names, [(book, batchQuestion(.names, grants: [.definedNameRemoval]))])
        let plainChrome = try #require(screen(batchSnapshot(books: [book])).chrome)
        #expect(plainChrome.steps == [.book, .found, .copy] && plainChrome.primary?.action == .save)
        #expect(plainChrome.spokenStep == "Шаг 2 из 3: Что нашли")
        #expect(plainChrome.safeLine == "Исходные книги не изменяются. Сохраним копий: 1.")
        #expect(plainChrome.back == nil, "Esc would throw the analysis away")
        let asks = try #require(screen(batchSnapshot(books: [book], questions: [names])).chrome)
        #expect(asks.steps.count == 4 && asks.primary?.action == .next)
        let step = try #require(screen(batchSnapshot(step: .permissions, books: [book], questions: [names])).chrome)
        #expect(step.primary?.action == .save && step.back?.action == .back)
        #expect(step.primary?.title == "Сохранить копии…")
    }

    @Test func aButtonThatIsOffSaysWhy() throws {
        let book = batchBook("a.xlsx", 5_000_000, saves: 1_000)
        let none = try #require(screen(batchSnapshot(books: [book], included: [])).chrome)
        #expect(none.primary?.isEnabled == false && none.notice == "Отметьте хотя бы одну книгу.")
        let signed = batchAsked(.signature, [(book, batchQuestion(.signature, grants: [.signedPackage]))])
        let snapshot = batchSnapshot(step: .permissions, books: [book], questions: [signed], toWrite: 0)
        let blocked = try #require(screen(snapshot).chrome)
        #expect(blocked.primary?.isEnabled == false && blocked.notice?.contains("подписаны") == true)
        let full = batchSnapshot(books: [book], folder: .noSpace(needed: 5_000_000, free: 1_000_000))
        let chrome = try #require(screen(full).chrome)
        #expect(
            chrome.primary?.isEnabled == true
                && plain(chrome.notice)?.contains("нужно до 5,0 МБ, свободно 1,0 МБ") == true)
    }

    // MARK: Permissions

    @Test func aQuestionAddsTheBooksUp() throws {
        let (one, two) = (batchBook("a.xlsx", 9_000_000), batchBook("b.xlsm", 9_000_000, hasMacros: true))
        let grants: Set<WriteConfirmation> = [.definedNameRemoval]
        let names = batchAsked(
            .names,
            [
                (one, batchQuestion(.names, grants: grants, saves: 2_000_000, count: 1_200, links: 3)),
                (two, batchQuestion(.names, grants: grants, saves: 1_000_000, fixes: true, count: 40)),
            ])
        let shown = try permissions(batchSnapshot(step: .permissions, books: [one, two], questions: [names]))
        let row = try #require(shown.questions.first)
        #expect(plain(row.title) == "Убрать неиспользуемые имена: 1 240 (и связи с другими книгами: 3)")
        #expect(plain(row.figure) == "В 2 книгах, меньше на ≈ 3,0 МБ")
        #expect(row.texts.first?.hasPrefix(Localizer(language: .ru).t(.simpleQNamesText)) == true)
        #expect(row.texts.contains("Это уберёт причину, по которой Excel может не открыть 1 книгу."))
        #expect(
            row.texts.contains(
                "В 1 книге есть макросы. " + Localizer(language: .ru).t(.simpleQNamesMacros)))
        #expect(plain(row.books.first?.text) == "имён: 1 200, связей с другими книгами: 3, меньше на ≈ 2,0 МБ")
        #expect(plain(row.books.last?.text) == "имён: 40, меньше на ≈ 1,0 МБ, есть макросы")
        #expect(!row.isOn)
        #expect(row.texts.allSatisfy { row.spoken.contains($0) }, "the tick is the consent to all of it")
    }

    @Test func theFiguresComeFromTheCounter() throws {
        let book = batchBook("a.xlsx", 9_000_000)
        let names = batchAsked(.names, [(book, batchQuestion(.names, grants: [.definedNameRemoval], count: 5))])
        let id = book.id
        let counter: BatchCounter = { _, ticked in
            let numbers = BatchNumbers(count: ticked.contains(.plainNames) ? 12 : 7)
            return [.names: BatchFigures(total: numbers, books: 4, warnings: [.queries: 2], byBook: [id: numbers])]
        }
        func row(_ ticked: Set<SimpleQuestion.Kind>) throws -> BatchQuestionRow? {
            let snapshot = batchSnapshot(step: .permissions, books: [book], questions: [names], ticked: ticked)
            return try permissions(snapshot, count: counter).questions.first
        }
        #expect(try row([])?.title == "Убрать неиспользуемые имена: 7")
        #expect(try row([.plainNames])?.title == "Убрать неиспользуемые имена: 12")
        #expect(try row([])?.figure == "В 4 книгах")
        #expect(try row([])?.texts.last?.hasPrefix("В 2 книгах есть запросы Power Query") == true)
        #expect(try row([])?.books.first?.text == "имён: 7")
    }

    /// Every consent of every workbook has its words, and a warning of macros is not said to all.
    @Test(arguments: ReportLanguage.allCases)
    func theConsequenceIsSaidWhole(language: ReportLanguage) throws {
        let words = Localizer(language: language)
        let (calm, macros) = (batchBook("a.xlsx", 9), batchBook("b.xlsm", 9, hasMacros: true))
        func texts(_ kind: SimpleQuestion.Kind, _ grants: Set<WriteConfirmation>, ofMacros: Set<WriteConfirmation>)
            throws
            -> [String]
        {
            let question = batchAsked(
                kind,
                [
                    (calm, batchQuestion(kind, grants: grants)),
                    (macros, batchQuestion(kind, grants: grants.union(ofMacros))),
                ])
            let snapshot = batchSnapshot(step: .permissions, books: [calm, macros], questions: [question])
            return try permissions(snapshot, language).questions.first?.texts ?? []
        }
        let lead = words.t(.batchWMacros, [.integer(1)])
        let format = try texts(.futureFormat, [.futureInputFormat], ofMacros: [.usedRangeChange])
        #expect(format == [words.t(.simpleQFormatText), lead + " " + words.t(.simpleQFormatMacros)])
        let blank = try texts(.blankSheets, [.blankSheetFormats], ofMacros: [.usedRangeChange])
        #expect(blank == [words.t(.simpleQBlankText), lead + " " + words.t(.simpleQFormatMacros)])
        let merge = try texts(.styleMerge, [.namedStyleMerge], ofMacros: [.macrosMayUseStyleNames])
        #expect(merge == [words.t(.simpleQMergeText), lead + " " + words.t(.simpleQMergeMacros)])
        let rules = try texts(.rules, [.conditionalFormatMerge], ofMacros: [])
        #expect(rules == [words.t(.simpleQRulesText), lead + " " + words.t(.simpleQRulesMacros)])
        let sheets = try texts(.macros, [.usedRangeChange], ofMacros: [.macrosMayUseStyleNames])
        #expect(
            sheets == [
                [UIKey.simpleQMacrosCells, .simpleQMacrosStyles, .simpleQMacrosText].map { words.t($0) }
                    .joined(separator: " ")
            ])
        // a consent that no question of today has gets the words of its card
        let other = try texts(.printer, [.printerSettingsReset, .iterativeCalculation], ofMacros: [])
        #expect((other.first?.count ?? 0) > words.t(.simpleQPrinterText).count + 40)
    }

    @Test func theSignatureTellsWhatHappensWithoutTheTick() throws {
        let book = batchBook("a.xlsx", 9_000)
        let signed = batchAsked(.signature, [(book, batchQuestion(.signature, grants: [.signedPackage]))])
        let shown = try permissions(batchSnapshot(step: .permissions, books: [book], questions: [signed]))
        #expect(shown.title == "Нужно ваше согласие")
        #expect(shown.questions.first?.isImportant == true)
        #expect(shown.questions.first?.texts.joined().contains("Без отметки копии этих книг мы не сохраним") == true)
    }

    // MARK: Copies

    @Test func theResultCountsOnlyWhatWasWritten() throws {
        let books = (0..<4).map { batchBook("\($0).xlsx", 10_000_000) } + [batchBook("c.xlsx", 9, .compact)]
        let names = Cleanup.Item(kind: .names, removed: 100, before: 130)
        let styles = Cleanup.Item(kind: .styles, removed: 5, before: nil)
        let result = batchResult([
            (books[0], batchWritten(books[0], 4_000_000, [names, styles], packed: 1_000)),
            (books[1], batchWritten(books[1], 6_000_000, [names, .init(kind: .styles, removed: 2, before: 9)])),
            (books[2], .failed(.sourceChanged)), (books[3], .nothingToGain),
        ])
        let shown = try finished(result, books)
        #expect(shown.title == "Сохранено копий: 2 из 4" && shown.isComplete)
        #expect(plain(shown.sizes?.sizes) == "20,0 МБ → 10,0 МБ")
        #expect(shown.cleanup?.title == "Что убрано из книг")
        #expect(
            shown.cleanup?.rows.map(\.change) == [nil, "260 → 60"], "a sum of what is known would be a wrong 'was'")
        #expect(shown.cleanup?.rows.map(\.removed) == ["(−7)", "(−200)"])
        #expect(shown.lines.contains { $0.text == "Исходные книги не изменились." })
        #expect(shown.lists.map(\.title) == ["Не сохранены: 1", "Уже компактные: 2", "Сохранённые копии: 2"])
        #expect(shown.lists.first?.rows.first?.text?.contains("изменился после анализа") == true)
    }

    @Test func unverifiedOriginalsAreNotCalledUnchanged() throws {
        let book = batchBook("a.xlsx", 10_000_000)
        let result = batchResult([(book, batchWritten(book, 4_000_000))], verified: false)
        let screen = screen(batchSnapshot(.finished(result), step: .copy, books: [book]))
        #expect(!planStrings(of: screen).contains { $0.contains("не изменились") || $0.contains("не изменяются") })
    }

    @Test func theEndsHaveTheirOwnWords() throws {
        let (one, two) = (batchBook("a.xlsx", 10_000_000), batchBook("b.xlsx", 10_000_000))
        let copy = batchWritten(one, 4_000_000)
        let cancelled = try finished(batchResult([(one, copy), (two, .notStarted)], cancelled: true), [one, two])
        #expect(cancelled.title == "Сохранение остановлено. Готово копий: 1 из 2" && !cancelled.isComplete)
        #expect(cancelled.lists.first?.title == "Не начаты: 1")
        let full = ExecutionError.diskFull(needed: 5_000_000, available: 1_000_000)
        let stopped = try finished(
            batchResult([(one, copy), (two, .failed(.execution(full)))], stoppedBy: full), [one, two])
        #expect(stopped.reasons.first?.kind == .warning)
        #expect(plain(stopped.reasons.first?.text)?.contains("нужно 5,0 МБ, свободно 1,0 МБ") == true)
        let none = try finished(batchResult([(one, .notStarted)], cancelled: true), [one])
        #expect(none.title == "Ни одна копия не сохранена" && none.sizes == nil && none.folder == nil)
        let compact = try finished(batchResult([(one, .nothingToGain), (two, .nothingToGain)]), [one, two])
        #expect(compact.title == "Эти книги уже компактные")
        let chrome = try #require(
            screen(batchSnapshot(.finished(batchResult([(one, .notStarted)])), step: .copy, books: [one])).chrome)
        #expect(chrome.primary?.action == .anotherBook && !chrome.isDone)
    }

    /// The acceptance of the design: the lists add up to the workbooks that were given.
    @Test func everyBookIsInOneOfTheLists() throws {
        let books = [
            batchBook("a.xlsx", 9_000), batchBook("b.xlsx", 9_000), batchBook("c.xlsx", 9, .compact),
            batchBook("d.xls", 9, .skipped(.refused(.legacyXls))), batchBook("e (optimized).xlsx", 9_000),
        ]
        let result = batchResult([(books[0], batchWritten(books[0], 4)), (books[1], .failed(.signatureNotAllowed))])
        let rows = try finished(result, books).lists.flatMap(\.rows)
        #expect(rows.count == books.count && Set(rows.map(\.id)) == Set(books.map(\.id)))
    }

    // MARK: Words

    @Test(arguments: ReportLanguage.allCases)
    func aNameFromTheDiskCannotTurnTheText(language: ReportLanguage) {
        let bad = batchBook("a\u{202E}\nb.xlsx", 10_000_000, saves: 1_000)
        let asked = batchAsked(.rules, [(bad, batchQuestion(.rules, grants: [.conditionalFormatMerge]))])
        let working = BatchProgress(done: 1, total: 2, names: [bad.name], fraction: 0.5)
        let states: [BatchSnapshot] = [
            batchSnapshot(.examining(working)), batchSnapshot(.writing(working)), batchSnapshot(books: [bad]),
            batchSnapshot(step: .permissions, books: [bad], questions: [asked]),
            batchSnapshot(.finished(batchResult([(bad, batchWritten(bad, 9))])), step: .copy, books: [bad]),
        ]
        for state in states {
            let texts = planStrings(of: screen(state, language))
            #expect(!texts.contains { $0.contains("\u{202E}") || $0.contains("\n") })
            #expect(planRawKeys(in: screen(state, language)) == [])
        }
    }

    @Test(arguments: ReportLanguage.allCases)
    func everyFailureHasWords(language: ReportLanguage) throws {
        let book = batchBook("a.xlsx", 9_000)
        let failures: [BatchFailure] = [
            .sourceChanged, .planChanged, .unreadable, .signatureNotAllowed, .execution(.targetExists),
            .execution(.io(errno: 5)), .execution(.confirmationMissing([.usedRangeChange])),
            .execution(.replacementDirectoryUnavailable), .execution(.validationFailed(batchFailedCheck)),
        ]
        for failure in failures {
            let state = batchSnapshot(.finished(batchResult([(book, .failed(failure))])), step: .copy, books: [book])
            guard case .finished(let shown) = screen(state, language).content else { throw Missing() }
            let words = try #require(shown.lists.first?.rows.first?.text)
            for jargon in ["операци", "operation", "вернитесь к плану"] {
                #expect(!words.localizedCaseInsensitiveContains(jargon), "\(words)")
            }
        }
    }
}
