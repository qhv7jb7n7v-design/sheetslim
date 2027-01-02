import Foundation
import Testing
import XLCore
import XLModules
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
    toWrite: Int? = nil, sizes: [UUID: BatchSize]? = nil, inner: Int = 0, unreadable: Int = 0,
    folder: BatchFolderFailure? = nil
) -> BatchSnapshot {
    let chosen = included ?? books.filter { $0.verdict.plan != nil }
    return BatchSnapshot(
        state: state, step: step,
        intake: BatchIntakeResult(files: [], innerFolders: inner, unreadableFolders: unreadable), books: books,
        included: Set(chosen.map(\.id)), questions: questions, ticked: ticked, folderFailure: folder,
        toWrite: toWrite ?? chosen.count, toMeasure: toWrite ?? chosen.count,
        sizes: sizes
            ?? chosen.suffix(toWrite ?? chosen.count).reduce(into: [:]) {
                $0[$1.id] = .bytes($1.size - $1.automaticBytes)
            })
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
    _ snapshot: BatchSnapshot, _ language: ReportLanguage = .ru
) -> BatchScreen {
    BatchPresenter(language: language).screen(snapshot)
}

private func found(_ snapshot: BatchSnapshot) throws -> BatchFoundScreen {
    guard case .found(let found) = screen(snapshot).content else { throw Missing() }
    return found
}

private func permissions(
    _ snapshot: BatchSnapshot, _ language: ReportLanguage = .ru
) throws -> BatchPermissionsScreen {
    guard case .permissions(let shown) = screen(snapshot, language).content else { throw Missing() }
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
        #expect(plain(all.sizes?.sizes) == "40,0 МБ → 30,0 МБ" && all.measuring == nil)
        #expect(plain(all.sizes?.less) == "меньше на 10,0 МБ (25 %)")
        #expect(all.sizes?.status == nil)
        #expect(plain(all.sizes?.spoken) == "было 40,0 МБ, станет 30,0 МБ, меньше на 10,0 МБ (25 %)")
        #expect(plain(all.books.first?.sizes) == "30,0 МБ → 21,0 МБ")
        #expect(plain(all.books.first?.spoken) == "b.xlsx, было 30,0 МБ, станет 21,0 МБ")
        #expect(all.books.map(\.name) == ["b.xlsx", "a.xlsx"], "the heaviest first")

        let one = try found(batchSnapshot(books: [small, big], included: [small]))
        #expect(one.title == all.title, "a heading that changes takes the focus of VoiceOver")
        #expect(plain(one.sizes?.sizes) == "10,0 МБ → 9,0 МБ")
        #expect(one.sizes?.status == "вместе по книгам: 1 из 2")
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
        #expect(shown.sizes?.less == nil)
        #expect(shown.lines.first?.text == "Получено книг: 1. Можно оптимизировать: 1.")
    }

    @Test func theNextStepIsAnnounced() throws {
        let book = batchBook("a.xlsx", 5_000_000, saves: 1_000)
        func words(_ questions: [BatchQuestion], _ books: [BatchBook]) throws -> String? {
            try found(batchSnapshot(books: books, questions: questions)).lines.last.flatMap { plain($0.text) }
        }
        let names = batchAsked(.names, [(book, batchQuestion(.names, grants: [.definedNameRemoval], saves: 2_000_000))])
        #expect(
            try words([names], [book]) == "На некоторые правки нужно ваше разрешение. Спросим на следующем шаге.")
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
        #expect(shown.attention?.title == "Требуют внимания: 3" && shown.attention?.isOpen == true)
        #expect(shown.attention?.rows.map(\.name) == ["broken.xlsx", "old.xls", "x.xlsx"])
        #expect(shown.attention?.rows.first?.text?.contains("починить") == true)
        // an old .xls shows no more by itself than it does here
        #expect(shown.attention?.rows.map { $0.open != nil } == [true, false, true])
        #expect(shown.attention?.rows.first?.open?.spoken == "Открыть в новом окне: broken.xlsx")
        #expect(shown.lists.map(\.title) == ["Уже компактные: 1"] && shown.lists.allSatisfy { !$0.isOpen })
        #expect(
            shown.lines.first?.text
                == "Получено книг: 10. Можно уменьшить: 6, требуют внимания: 3, уже компактные: 1.")
        #expect(shown.notes.count == 2)
    }

    @Test func aCopyByItsNameSaysWhyItIsNotTicked() throws {
        let copy = batchBook("План (оптимизировано).xlsx", 9_000, saves: 10, looksLikeCopy: true)
        let shown = try found(batchSnapshot(books: [copy, batchBook("a.xlsx", 9_000, saves: 10)], included: []))
        #expect(shown.sizes == nil && shown.measuring == nil && shown.lines.count == 1)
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
        let mixed = try found(batchSnapshot(books: [compact, locked]))
        #expect(mixed.attention?.isOpen == true && mixed.attention?.rows.count == 1)
        #expect(mixed.lines.first?.text == "Получено книг: 2. Требуют внимания: 1, уже компактные: 1.")
        #expect(try found(batchSnapshot()).lines.allSatisfy { !$0.text.contains("Получено") })
        let chrome = try #require(screen(batchSnapshot(books: [compact, locked])).chrome)
        #expect(chrome.primary?.action == .anotherBook && chrome.extra.isEmpty)
    }

    // MARK: The exact sizes

    @Test func whileItCountsThereIsNoTotal() throws {
        let books = ["a", "b", "c"].map { batchBook($0 + ".xlsx", 1_000_000, saves: 1) }
        let asked = batchAsked(.names, [(books[0], batchQuestion(.names, grants: [.definedNameRemoval]))])
        func snapshot(_ step: SimpleStep, _ sizes: [BatchSize]) -> BatchSnapshot {
            batchSnapshot(
                step: step, books: books, questions: [asked],
                sizes: Dictionary(uniqueKeysWithValues: zip(books.map(\.id), sizes)))
        }
        let shown = try found(snapshot(.found, [.bytes(400_000)]))
        #expect(shown.sizes == nil && shown.measuring == "Считаем точный размер: 1 из 3")
        #expect(plain(shown.books.first { $0.id == books[0].id }?.sizes) == "1,0 МБ → 400,0 КБ")
        #expect(plain(shown.books.first { $0.id == books[1].id }?.sizes) == "1,0 МБ")
        let waiting = try #require(screen(snapshot(.permissions, [.bytes(400_000)])).chrome)
        #expect(waiting.primary?.isEnabled == true, "the copies do not wait for the figures")
        #expect(waiting.safeLine.hasSuffix("Сохраним копий: 3. Считаем точный размер: 1 из 3."))
        let ready = try #require(
            screen(snapshot(.permissions, [.bytes(400_000), .bytes(400_000), .bytes(700_000)])).chrome)
        #expect(plain(ready.safeLine)?.hasSuffix("Вместе они займут 1,5 МБ вместо 3,0 МБ.") == true)
    }

    @Test func whatCouldNotBeCountedIsNotInTheTotal() throws {
        let books = ["a", "b", "c"].map { batchBook($0 + ".xlsx", 1_000_000, saves: 1) }
        let sizes: [BatchSize] = [.bytes(600_000), .failed(.sourceChanged), .failed(.execution(.io(errno: 5)))]
        let shown = try found(
            batchSnapshot(books: books, sizes: Dictionary(uniqueKeysWithValues: zip(books.map(\.id), sizes))))
        #expect(plain(shown.sizes?.sizes) == "1,0 МБ → 600,0 КБ" && shown.sizes?.status == "вместе по книгам: 1 из 3")
        #expect(
            shown.lines.last
                == SimpleLine(
                    kind: .warning, text: "Не удалось посчитать точный размер книг: 2. В сумму они не входят."))
        let notes = shown.books.reduce(into: [:]) { $0[$1.id] = $1.note }
        #expect(notes[books[1].id]?.contains("изменился после анализа") == true)
        #expect(notes[books[2].id] == "Точный размер посчитать не удалось.")
    }

    @Test func aCopyThatWouldNotBeSmallerIsNotPromised() throws {
        let books = ["a", "b"].map { batchBook($0 + ".xlsx", 1_000_000, saves: 1) }
        var snapshot = batchSnapshot(
            books: books, toWrite: 1, sizes: [books[0].id: .bytes(600_000), books[1].id: .noGain])
        snapshot.toMeasure = 2
        snapshot.gainless = [books[1].id]
        let shown = try found(snapshot)
        #expect(shown.title == "1 книгу можно уменьшить")
        #expect(shown.lines.first?.text == "Получено книг: 2. Можно уменьшить: 1, уже компактные: 1.")
        #expect(shown.books.first { $0.id == books[1].id }?.note?.contains("не стала бы меньше") == true)
        #expect(plain(shown.sizes?.sizes) == "1,0 МБ → 600,0 КБ")

        // and when it is so of all of them, there is nothing to save
        snapshot.sizes[books[0].id] = .noGain
        snapshot.gainless.insert(books[0].id)
        snapshot.toWrite = 0
        #expect(try found(snapshot).title == "Эти книги уже компактные")
        #expect(screen(snapshot).chrome?.primary?.action == .anotherBook)
    }

    /// With a question there may be a gain with another tick.
    @Test func nothingToSaveWithTheseTicks() throws {
        let book = batchBook("a.xlsx", 1_000_000, saves: 1)
        let names = batchAsked(.names, [(book, batchQuestion(.names, grants: [.definedNameRemoval]))])
        var snapshot = batchSnapshot(
            step: .permissions, books: [book], questions: [names], toWrite: 0, sizes: [book.id: .noGain])
        snapshot.toMeasure = 1
        let chrome = try #require(screen(snapshot).chrome)
        #expect(chrome.primary?.isEnabled == false && chrome.notice?.hasPrefix("Сохранять нечего") == true)
    }

    /// М-1: the parts add up to what was given, in every mixture, and there is no part of nothing.
    @Test(arguments: ReportLanguage.allCases, [0, 1, 3]) func theNumbersAddUp(language: ReportLanguage, count: Int)
        throws
    {
        for (ready, attention, compact) in [(count, 2, 0), (count, 0, 1), (count, 2, 5), (3, count, count)] {
            let kinds: [(Int, BatchVerdict)] = [
                (ready, .ready(batchPlan())), (attention, .skipped(.needsRepair)), (compact, .compact),
            ]
            let books = kinds.flatMap { kind in
                (0..<kind.0).map { batchBook("\($0).xlsx", 9_000, saves: 10, kind.1) }
            }
            guard case .found(let shown) = screen(batchSnapshot(books: books), language).content else {
                throw Missing()
            }
            let numbers = try #require(shown.lines.first).text.split { !$0.isNumber }.compactMap { Int($0) }
            #expect(numbers.first == books.count && numbers.dropFirst().reduce(0, +) == books.count)
            #expect(!numbers.contains(0))
        }
    }

    @Test func aFileThatIsNoWorkbookIsNotCountedAsOne() throws {
        let books = [
            batchBook("a.xlsx", 9_000, saves: 10), batchBook("b.txt", 9, .skipped(.refused(.notSpreadsheet))),
        ]
        #expect(
            try found(batchSnapshot(books: books)).lines.first?.text
                == "Получено файлов: 2. Можно уменьшить: 1, требуют внимания: 1.")
    }

    @Test(arguments: ReportLanguage.allCases) func nothingIsAGuess(language: ReportLanguage) {
        let book = batchBook("a.xlsx", 9_000_000, saves: 1_000)
        let asked = batchAsked(
            .names, [(book, batchQuestion(.names, grants: [.definedNameRemoval], saves: 5_000_000, count: 3))])
        for step in [SimpleStep.found, .permissions] {
            let texts = planStrings(of: screen(batchSnapshot(step: step, books: [book], questions: [asked]), language))
            #expect(!texts.contains { $0.contains("\u{2248}") })
        }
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
        #expect(
            plain(row.title)
                == "Убрать неиспользуемые имена: 1 240 (и связи с другими книгами: 3)")
        #expect(row.figure == "В 2 книгах: a.xlsx, b.xlsm")
        #expect(row.texts.first?.hasPrefix(Localizer(language: .ru).t(.simpleQNamesText)) == true)
        #expect(row.texts.contains("Это уберёт причину, по которой Excel может не открыть 1 книгу."))
        #expect(
            row.texts.contains(
                "В 1 книге есть макросы. " + Localizer(language: .ru).t(.simpleQNamesMacros)))
        #expect(plain(row.books.first?.text) == "имён: 1 200, связей с другими книгами: 3")
        #expect(plain(row.books.last?.text) == "имён: 40, есть макросы")
        #expect(!row.isOn)
        #expect(row.texts.allSatisfy { row.spoken.contains($0) }, "the tick is the consent to all of it")
    }

    /// Н-12: the same title as for one workbook, whatever the names of the question are.
    @Test(arguments: ReportLanguage.allCases)
    func theQuestionsAboutNamesAreCalledAsInTheSimpleView(language: ReportLanguage) throws {
        let books = (0..<5).map { batchBook("\($0).xlsx", 9_000) }
        let cases: [(SimpleQuestion.Kind, [NameGroup], Int)] = [
            (.names, [.broken, .external], 0), (.names, [.broken], 0), (.names, [.external], 2),
            (.plainNames, [.ordinary, .hidden], 0),
        ]
        for (kind, groups, links) in cases {
            func question(_ share: Int) -> SimpleQuestion {
                SimpleQuestion(
                    id: "q", kind: kind, opportunities: Set(groups.map(NameOptimizer.opportunityID)),
                    grants: [.definedNameRemoval], savedBytes: nil, isRequired: false, fixesOpening: false,
                    count: 2 * share, links: links * share)
            }
            let asked = batchAsked(kind, books.map { ($0, question(1)) })
            let shown = screen(batchSnapshot(step: .permissions, books: books, questions: [asked]), language)
            guard case .permissions(let permissions) = shown.content else { throw Missing() }
            #expect(permissions.questions.first?.title == SimplePresenter(language: language).title(question(5)))
        }
    }

    /// Н-3: each workbook has the list of its own names, and the numbers are said once.
    @Test func aWorkbookOffersItsOwnNames() throws {
        let (one, two) = (batchBook("a.xlsx", 9_000), batchBook("b.xlsm", 9_000, hasMacros: true))
        var (first, second) = (
            batchQuestion(.names, grants: [.definedNameRemoval], count: 2, links: 1),
            batchQuestion(.names, grants: [.definedNameRemoval], count: 1)
        )
        (first.nameIndexes, first.linkNumbers, second.nameIndexes) = ([4, 7], [1], [0])
        let asked = batchAsked(.names, [(one, first), (two, second)])
        let shown = try permissions(batchSnapshot(step: .permissions, books: [one, two], questions: [asked]))
        let rows = try #require(shown.questions.first).books
        #expect(rows.map { $0.names?.title } == ["Показать имена: 2, связи: 1", "Показать имена: 1"])
        #expect(rows.first?.names?.names == [4, 7] && rows.first?.names?.links == [1])
        #expect(rows.map(\.text) == [nil, "есть макросы"])
    }

    /// A lead with its own number for what is about other workbooks.
    @Test func theNumbersOfMacrosDoNotMix() throws {
        let books = (0..<3).map { batchBook("\($0).xlsm", 9, hasMacros: $0 > 0) }
        let grants: [Set<WriteConfirmation>] = [[], [.usedRangeChange], [.usedRangeChange, .macrosMayUseStyleNames]]
        let merge = batchAsked(
            .styleMerge,
            zip(books, grants).map { ($0, batchQuestion(.styleMerge, grants: $1.union([.namedStyleMerge]))) })
        let row = try permissions(batchSnapshot(step: .permissions, books: books, questions: [merge])).questions.first
        #expect(row?.texts.dropFirst().map { $0.prefix(10) } == ["В 1 книге ", "В 2 книгах"])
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
        let shown = try finished(result, books)
        #expect(shown.title == "Сохранено копий: 1 из 1", "the signed one is left out by the user")
        let rows = shown.lists.flatMap(\.rows)
        #expect(rows.count == books.count && Set(rows.map(\.id)) == Set(books.map(\.id)))
    }

    /// Н-8: the same heading, rows and buttons before the write and after it, when nothing was written too.
    @Test func whatNeedsAttentionIsCalledSoAfterTheWrite() throws {
        let books = [
            batchBook("a.xlsx", 9_000, saves: 10), batchBook("b.xlsx", 9, .skipped(.needsRepair)),
            batchBook("c.xls", 9, .skipped(.refused(.legacyXls))),
        ]
        let before = try #require(try found(batchSnapshot(books: books)).attention)
        for outcome in [batchWritten(books[0], 4), .notStarted] {
            let shown = try finished(batchResult([(books[0], outcome)]), books)
            #expect(shown.lists.first { $0.kind == .skipped } == before)
        }
        #expect(before.title == "Требуют внимания: 2" && before.isOpen && before.rows.first?.open != nil)
        let fine = try finished(batchResult([(books[0], batchWritten(books[0], 4))]), [books[0]])
        #expect(!fine.lists.contains { $0.kind == .skipped })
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
            .sourceChanged, .planChanged, .unreadable, .execution(.targetExists),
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
