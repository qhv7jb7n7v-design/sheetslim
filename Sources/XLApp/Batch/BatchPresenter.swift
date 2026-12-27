import Foundation
import XLCore
import XLModules
import XLReport

// The words and figures of the batch (design 8.1). A consequence is said with the words of the simple view; only what
// speaks of one workbook there has words of its own here. No SwiftUI.

/// What a question of the batch has to say about some of its workbooks, with the number of them.
enum BatchWarning: Sendable, Equatable, CaseIterable {
    case macros, macrosUnread, formulas, queries, controls
}

/// What the tick takes away.
struct BatchNumbers: Sendable, Equatable {
    /// Names for `.names` and `.plainNames`, sheets for `.printer`.
    var count = 0
    var links = 0
    /// nil: not known, or not worth a figure.
    var savedBytes: Int64?
}

/// The figures of one question with the ticks of the moment.
struct BatchFigures: Sendable, Equatable {
    var total = BatchNumbers()
    /// How many workbooks have the question.
    var books = 0
    var warnings: [BatchWarning: Int] = [:]
    /// By the id of the workbook; one that is not there is shown with the numbers of its own question.
    var byBook: [UUID: BatchNumbers] = [:]
}

/// The questions and the ticks in, the figures of every question out.
typealias BatchCounter =
    @Sendable (_ questions: [BatchQuestion], _ ticked: Set<SimpleQuestion.Kind>) -> [SimpleQuestion.Kind: BatchFigures]

extension BatchFigures {
    /// The plain sums. What goes only when another question is ticked too is not in them.
    static let sums: BatchCounter = { questions, _ in
        Dictionary(questions.map { ($0.kind, sum($0)) }, uniquingKeysWith: { first, _ in first })
    }

    private static func sum(_ question: BatchQuestion) -> BatchFigures {
        var figures = BatchFigures(books: question.entries.count)
        for entry in question.entries {
            let numbers = BatchNumbers(
                count: entry.question.count, links: entry.question.links, savedBytes: entry.question.savedBytes)
            figures.byBook[entry.id] = numbers
            figures.total.count += numbers.count
            figures.total.links += numbers.links
            if let bytes = numbers.savedBytes { figures.total.savedBytes = (figures.total.savedBytes ?? 0) + bytes }
            for warning in entry.warnings { figures.warnings[warning, default: 0] += 1 }
        }
        return figures
    }
}

extension BatchQuestion.Entry {
    /// By the same signs as the question of one workbook in the simple view.
    var warnings: Set<BatchWarning> {
        func warns(_ warning: BookWarning) -> Bool {
            question.warnings.contains { $0.hasSuffix("." + warning.rawValue) }
        }
        var found: Set<BatchWarning> = []
        switch question.kind {
        case .names, .plainNames: if hasMacros || warns(.vba) { found.insert(.macros) }
        case .rules: if hasMacros { found.insert(.macros) }
        case .futureFormat, .blankSheets, .styleMerge:
            if !question.grants.isDisjoint(with: BatchPresenter.ofMacros) { found.insert(.macros) }
        // the title of `.macros` speaks of nothing else
        case .signature, .printer, .macros, .fromAdvanced: break
        }
        if warns(.vbaUnreadable) {
            found.remove(.macros)
            found.insert(.macrosUnread)
        }
        if warns(.indirect) { found.insert(.formulas) }
        if warns(.powerQuery) { found.insert(.queries) }
        if warns(.activeXBinary) { found.insert(.controls) }
        return found
    }
}

struct BatchPresenter: Sendable {
    /// Consents that only a workbook with macros needs.
    static let ofMacros: Set<WriteConfirmation> = [.usedRangeChange, .macrosMayUseStyleNames]
    /// Longer than that, the list hides what is under it, and a line above says that there is something.
    private static let shortList = 5

    private let localizer: Localizer
    private let simple: SimplePresenter
    private let count: BatchCounter

    init(language: ReportLanguage, count: @escaping BatchCounter = BatchFigures.sums) {
        localizer = Localizer(language: language)
        simple = SimplePresenter(language: language)
        self.count = count
    }

    func screen(_ snapshot: BatchSnapshot) -> BatchScreen {
        switch snapshot.state {
        case .listing:
            let screen = BatchProgressScreen(
                title: string(.batchListing), names: [], fraction: nil, cancel: string(.analyzeCancel))
            return BatchScreen(chrome: nil, content: .examining(screen))
        case .examining(let progress):
            var screen = self.progress(progress, title: .batchExamining)
            screen.cancel = string(.analyzeCancel)
            return BatchScreen(chrome: nil, content: .examining(screen))
        case .choosing where snapshot.step == .permissions && snapshot.needsPermissions:
            return BatchScreen(
                chrome: choosing(snapshot, at: .permissions), content: .permissions(permissions(snapshot)))
        case .choosing:
            return BatchScreen(chrome: choosing(snapshot, at: .found), content: .found(found(snapshot)))
        case .writing(let progress):
            let cancel = SimpleButton(
                title: string(.optimizeProgressCancel), action: .cancelWrite, isEnabled: !progress.isCancelling)
            return BatchScreen(
                chrome: chrome(snapshot, at: .copy, safeLine: string(.batchSafe), back: cancel),
                content: .writing(self.progress(progress, title: .batchWriting)))
        case .finished(let result):
            return finished(result, snapshot)
        }
    }

    // MARK: Progress

    private func progress(_ progress: BatchProgress, title: UIKey) -> BatchProgressScreen {
        BatchProgressScreen(
            title: progress.isCancelling
                ? string(.batchCancelling)
                : string(title, .integer(Int64(progress.done)), .integer(Int64(progress.total))),
            names: progress.names.map(TextSafety.line), fraction: min(1, max(0, progress.fraction)),
            canCancel: !progress.isCancelling)
    }

    // MARK: What was found

    private func found(_ snapshot: BatchSnapshot) -> BatchFoundScreen {
        let ready = snapshot.books.filter { $0.verdict.plan != nil }
        let lists = leftOut(snapshot.books, isOpen: ready.isEmpty)
        guard !ready.isEmpty else { return nothing(snapshot, lists) }

        let included = ready.filter { snapshot.included.contains($0.id) }
        // a workbook may be there for the speed of Excel or for a question alone
        let title: UIKey =
            ready.contains { $0.automaticBytes > 0 } ? .batchFoundTitle : .batchFoundTitleOptimize
        var lines: [SimpleLine] = []
        if !included.isEmpty {
            if let removes = removes(included) { lines.append(SimpleLine(text: removes)) }
            lines.append(SimpleLine(text: asks(snapshot, included)))
        }
        let left = lists.reduce(0) { $0 + $1.rows.count }
        if left > 0, ready.count > Self.shortList {
            lines.append(SimpleLine(text: string(.batchFoundLeftOut, .integer(Int64(left)))))
        }
        return BatchFoundScreen(
            title: string(title, .integer(Int64(ready.count))),
            sizes: included.isEmpty ? nil : roughSizes(included, of: ready.count), lines: lines,
            hint: string(.batchFoundList), books: heaviestFirst(ready).map { row($0, isOn: snapshot.included) },
            lists: lists, notes: notes(snapshot.intake))
    }

    private func heaviestFirst(_ books: [BatchBook]) -> [BatchBook] {
        books.enumerated().sorted { ($1.element.size, $0.offset) < ($0.element.size, $1.offset) }.map(\.element)
    }

    private func row(_ book: BatchBook, isOn included: Set<UUID>) -> BatchBookRow {
        let name = TextSafety.line(book.name)
        let before = localizer.byteCount(book.size)
        let sizes = book.automaticBytes > 0 ? before + " \u{2192} " + rough(book.size - book.automaticBytes) : before
        let note = book.looksLikeCopy ? string(.batchFoundCopyLike) : nil
        return BatchBookRow(
            id: book.id, name: name, sizes: sizes, note: note, isOn: included.contains(book.id),
            spoken: [name, sizes, note].compactMap(\.self).joined(separator: ", "))
    }

    private func roughSizes(_ books: [BatchBook], of ready: Int) -> SimpleSizes {
        let before = books.reduce(0) { $0 + $1.size }
        let saved = books.reduce(0) { $0 + max(0, $1.automaticBytes) }
        let status =
            books.count == ready
            ? nil : string(.batchFoundTicked, .integer(Int64(books.count)), .integer(Int64(ready)))
        return sizes(before: before, after: before - saved, isRough: true, status: status)
    }

    /// Only what goes without a question, in the words of the simple view; not by the gain, which is not known here.
    private func removes(_ books: [BatchBook]) -> String? {
        let automatic = books.reduce(into: Set<String>()) { ids, book in
            ids.formUnion(book.verdict.plan?.automatic.map(\.rawValue) ?? [])
        }
        let cleaned: [(id: String, key: UIKey)] = [
            ("RANGE-001", .simplePartCells), ("STYLE-003", .simplePartStyles), ("PKG-003", .simplePartService),
        ]
        let parts = cleaned.filter { automatic.contains($0.id) }.map { string($0.key) }
        if !parts.isEmpty { return string(.simpleFoundWillLead, .literal(parts.joined(separator: ", "))) }
        return automatic.contains("PKG-001") ? string(.batchFoundPackOnly) : nil
    }

    /// What the next step is for, or why there is none.
    private func asks(_ snapshot: BatchSnapshot, _ books: [BatchBook]) -> String {
        guard snapshot.needsPermissions else {
            let isLittleLeft = books.contains { $0.verdict.plan?.advancedOnly.isEmpty == false }
            return string(isLittleLeft ? .batchFoundNoQuestionsLittle : .simpleFoundNoQuestions)
        }
        if snapshot.questions.allSatisfy({ $0.kind == .signature }) { return string(.batchFoundAskSigned) }
        let figures = count(snapshot.questions, Set(snapshot.questions.map(\.kind)))
        let more = figures.values.reduce(0) { $0 + max(0, $1.total.savedBytes ?? 0) }
        return more > 0
            ? string(.batchFoundAskMore, .literal(localizer.byteCount(more))) : string(.batchFoundAsk)
    }

    private func nothing(_ snapshot: BatchSnapshot, _ lists: [BatchList]) -> BatchFoundScreen {
        let compact = snapshot.books.count { $0.verdict == .compact }
        let skipped = snapshot.books.count - compact
        let words: (title: UIKey, text: UIKey?) =
            switch (compact, skipped) {
            case (0, 0): (.batchNoneEmpty, .batchNoneEmptyText)
            case (1, 0): (.simpleCompactTitle, .simpleCompactAlmost)
            case (_, 0): (.batchNoneCompact, .batchNoneCompactText)
            case (0, 1): (.simpleRefusedTitle, nil)
            case (0, _): (.batchNoneRefused, nil)
            default: (.batchNoneMixed, .batchNoneMixedText)
            }
        return BatchFoundScreen(
            title: string(words.title), lines: words.text.map { [SimpleLine(text: string($0))] } ?? [], lists: lists,
            notes: notes(snapshot.intake))
    }

    private func notes(_ intake: BatchIntakeResult) -> [String] {
        [(UIKey.batchFoundInnerFolders, intake.innerFolders), (.batchFoundUnreadableFolders, intake.unreadableFolders)]
            .filter { $0.1 > 0 }.map { string($0.0, .integer(Int64($0.1))) }
    }

    // MARK: Lists

    /// The skipped ones first: something can be done about most of them.
    private func leftOut(_ books: [BatchBook], isOpen: Bool = false) -> [BatchList] {
        let skipped = skippedRows(books)
        let compact = compactRows(books)
        var lists: [BatchList] = []
        if !skipped.isEmpty {
            lists.append(
                BatchList(
                    kind: .skipped, title: string(.batchSkipped, .integer(Int64(skipped.count))), rows: skipped,
                    isOpen: isOpen))
        }
        if !compact.isEmpty {
            // alone on the screen, they have the same words above them
            lists.append(compactList(compact, hasText: !(isOpen && skipped.isEmpty)))
        }
        return lists
    }

    private func compactRows(_ books: [BatchBook]) -> [BatchListRow] {
        books.filter { $0.verdict == .compact }.map {
            BatchListRow(id: $0.id, name: TextSafety.line($0.name), figure: localizer.byteCount($0.size))
        }
    }

    private func compactList(_ rows: [BatchListRow], hasText: Bool = true) -> BatchList {
        BatchList(
            kind: .compact, title: string(.batchCompact, .integer(Int64(rows.count))),
            text: hasText ? string(.batchCompactText) : nil, rows: rows)
    }

    /// Those that Excel may not open are the first: they need the user most.
    private func skippedRows(_ books: [BatchBook]) -> [BatchListRow] {
        let skipped = books.compactMap { book -> (book: BatchBook, why: BatchSkip)? in
            if case .skipped(let why) = book.verdict { (book, why) } else { nil }
        }
        return (skipped.filter { $0.why == .needsRepair } + skipped.filter { $0.why != .needsRepair }).map {
            BatchListRow(id: $0.book.id, name: TextSafety.line($0.book.name), text: string(Self.key($0.why)))
        }
    }

    private static func key(_ skip: BatchSkip) -> UIKey {
        switch skip {
        case .refused(let refusal): SimplePresenter.key(refusal)
        case .needsRepair: .batchSkipNeedsRepair
        case .noPlan: .batchSkipNoPlan
        case .unreadable: .batchSkipUnreadable
        }
    }

    // MARK: Permissions

    private func permissions(_ snapshot: BatchSnapshot) -> BatchPermissionsScreen {
        let figures = count(snapshot.questions, snapshot.ticked)
        let isSignedOnly = snapshot.questions.allSatisfy { $0.kind == .signature }
        return BatchPermissionsScreen(
            title: string(isSignedOnly ? .simplePermTitleSigned : .simplePermTitle),
            hint: string(isSignedOnly ? .batchPermHintSigned : .batchPermHint),
            questions: snapshot.questions.map { question in
                row(question, figures[question.kind] ?? BatchFigures(), isOn: snapshot.ticked.contains(question.kind))
            })
    }

    private func row(_ question: BatchQuestion, _ figures: BatchFigures, isOn: Bool) -> BatchQuestionRow {
        let isSignature = question.kind == .signature
        let common = common(question, figures)
        let title =
            isSignature ? string(.batchQSignedTitle) : simple.title(common)
        let texts = isSignature ? [string(.batchQSignedText)] : texts(question, common, figures)
        let books = TextArgument.integer(Int64(figures.books))
        let figure =
            figures.total.savedBytes.flatMap { $0 > 0 ? $0 : nil }.map {
                string(.batchPermBooksSaving, books, .literal(localizer.byteCount($0)))
            } ?? string(.batchPermBooks, books)
        return BatchQuestionRow(
            kind: question.kind, title: title, figure: figure, texts: texts, isOn: isOn, isImportant: isSignature,
            spoken: ([title, figure] + texts).map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " "),
            booksTitle: string(.batchPermShow),
            books: question.entries.map { bookRow($0, figures.byBook[$0.id]) })
    }

    /// The question of the simple view with the numbers of all the workbooks. What only some of them need is left out:
    /// it is said after this, with the number of those workbooks.
    private func common(_ question: BatchQuestion, _ figures: BatchFigures) -> SimpleQuestion {
        let grants = question.entries.reduce(into: Set<WriteConfirmation>()) { $0.formUnion($1.question.grants) }
        return SimpleQuestion(
            id: "batch", kind: question.kind,
            opportunities: question.entries.reduce(into: []) { $0.formUnion($1.question.opportunities) },
            grants: question.kind == .macros ? grants : grants.subtracting(Self.ofMacros),
            savedBytes: figures.total.savedBytes, isRequired: false, fixesOpening: false, count: figures.total.count,
            links: figures.total.links)
    }

    private func texts(_ question: BatchQuestion, _ common: SimpleQuestion, _ figures: BatchFigures) -> [String] {
        func books(_ condition: (SimpleQuestion) -> Bool) -> TextArgument? {
            let number = question.entries.count { condition($0.question) }
            return number > 0 ? .integer(Int64(number)) : nil
        }
        var texts = [simple.consequence(common, screen: nil, hasMacros: false)]
        if question.kind == .names || question.kind == .plainNames, question.entries.count > 1 {
            texts[0] += " " + string(.batchPermOtherBook)
        }
        if let fixed = books(\.fixesOpening) { texts.append(string(.batchQFixes, fixed)) }
        if let faster = books(\.savesFaster) { texts.append(string(.batchQFaster, faster)) }
        for warning in BatchWarning.allCases {
            guard let number = figures.warnings[warning], number > 0 else { continue }
            let some = TextArgument.integer(Int64(number))
            switch warning {
            case .macros:
                texts.append(([string(.batchWMacros, some)] + ofMacros(question)).joined(separator: " "))
            case .macrosUnread: texts.append(string(.batchWUnread, some))
            case .formulas: texts.append(string(.batchWFormulas, some))
            case .queries: texts.append(string(.batchWQueries, some))
            case .controls: texts.append(string(.batchWControls, some))
            }
        }
        return texts
    }

    /// What a macro may lose, in the words of the simple view.
    private func ofMacros(_ question: BatchQuestion) -> [String] {
        let grants = question.entries.filter { $0.warnings.contains(.macros) }
            .reduce(into: Set<WriteConfirmation>()) { $0.formUnion($1.question.grants) }
        var words: [UIKey] = []
        if grants.contains(.definedNameRemoval) { words.append(.simpleQNamesMacros) }
        if grants.contains(.externalLinkRemoval) { words.append(.simpleQLinksMacros) }
        if question.kind == .rules { words.append(.simpleQRulesMacros) }
        if grants.contains(.macrosMayUseStyleNames) { words.append(.simpleQMergeMacros) }
        if grants.contains(.usedRangeChange) { words.append(.simpleQFormatMacros) }
        return words.map { string($0) }
    }

    private func bookRow(_ entry: BatchQuestion.Entry, _ figures: BatchNumbers?) -> BatchListRow {
        let numbers =
            figures
            ?? BatchNumbers(
                count: entry.question.count, links: entry.question.links, savedBytes: entry.question.savedBytes)
        var words: [String] = []
        func say(_ key: UIKey, _ number: Int) {
            if number > 0 { words.append(string(key, .integer(Int64(number)))) }
        }
        switch entry.question.kind {
        case .names, .plainNames:
            say(.batchPermNames, numbers.count)
            say(.batchPermLinks, numbers.links)
        case .printer: say(.batchPermSheets, numbers.count)
        case .signature, .futureFormat, .blankSheets, .rules, .styleMerge, .macros, .fromAdvanced: break
        }
        if let bytes = numbers.savedBytes, bytes > 0 {
            words.append(string(.batchPermSaving, .literal(localizer.byteCount(bytes))))
        }
        if entry.hasMacros { words.append(string(.batchPermHasMacros)) }
        return BatchListRow(
            id: entry.id, name: TextSafety.line(entry.name), text: words.isEmpty ? nil : words.joined(separator: ", "))
    }

    // MARK: Finished

    private func finished(_ result: BatchResult, _ snapshot: BatchSnapshot) -> BatchScreen {
        let written = result.entries.compactMap { entry -> (id: UUID, copy: BatchCopy)? in
            if case .written(let copy) = entry.outcome { (entry.id, copy) } else { nil }
        }
        let another = SimpleButton(title: string(.batchAnother), action: .anotherBook)
        let finder = SimpleButton(title: string(.optimizeResultFinder), action: .showInFinder)
        let frame = chrome(
            snapshot, at: .copy, isDone: !written.isEmpty, safeLine: string(.batchReadOnly),
            primary: written.isEmpty ? another : finder, extra: written.isEmpty ? [] : [another])

        let stopped = result.wasCancelled || result.stoppedBy != nil
        let lists = finalLists(result, snapshot)
        let reasons = reasons(result, hasCopies: !written.isEmpty)
        guard !written.isEmpty else {
            let isCompact = !stopped && result.entries.allSatisfy { $0.outcome == .nothingToGain }
            let compact = SimpleLine(text: string(.batchDoneCompactText))
            return BatchScreen(
                chrome: frame,
                content: .finished(
                    BatchFinishedScreen(
                        title: string(isCompact ? .batchNoneCompact : .batchDoneNone), hasCopies: false,
                        isComplete: false, reasons: isCompact ? [compact] : reasons,
                        lines: result.originalsVerified ? [SimpleLine(text: string(.batchDoneOriginals))] : [],
                        lists: lists)))
        }

        var lines = [SimpleLine(kind: .passed, text: string(.batchDoneChecked))]
        if result.originalsVerified { lines.append(SimpleLine(kind: .passed, text: string(.batchDoneOriginals))) }
        let withMacros = Set(snapshot.books.filter(\.hasMacros).map(\.id))
        let macros = written.count { withMacros.contains($0.id) }
        if macros > 0 { lines.append(SimpleLine(text: string(.batchDoneMacros, .integer(Int64(macros))))) }
        return BatchScreen(
            chrome: frame,
            content: .finished(
                BatchFinishedScreen(
                    title: string(
                        stopped ? .batchDoneStopped : .batchDoneTitle, .integer(Int64(written.count)),
                        .integer(Int64(result.entries.count))),
                    hasCopies: true, isComplete: !stopped,
                    folder: string(.batchDoneFolder, .literal(TextSafety.line(result.folder.lastPathComponent))),
                    sizes: sizes(
                        before: written.reduce(0) { $0 + $1.copy.before },
                        after: written.reduce(0) { $0 + $1.copy.after }, isRough: false, status: nil),
                    reasons: reasons, cleanup: cleaned(written.map(\.copy.cleanup)), lines: lines, lists: lists)))
    }

    /// Why not all of it is done.
    private func reasons(_ result: BatchResult, hasCopies: Bool) -> [SimpleLine] {
        if let error = result.stoppedBy {
            let advice: UIKey? =
                switch error {
                case .diskFull: .batchDoneFreeSpace
                case .io: .batchDoneCheckDisk
                default: nil
                }
            let words = [simple.reason(error), advice.map { string($0) }].compactMap(\.self).joined(separator: " ")
            return [SimpleLine(kind: .warning, text: words)]
                + (hasCopies ? [SimpleLine(text: string(.batchDoneKept))] : [])
        }
        if result.wasCancelled {
            return [SimpleLine(text: string(hasCopies ? .batchDoneKept : .batchDoneNoneCancelled))]
        }
        return []
    }

    /// Every workbook that was given is in one of them: first those that need the user.
    private func finalLists(_ result: BatchResult, _ snapshot: BatchSnapshot) -> [BatchList] {
        let sizes = Dictionary(snapshot.books.map { ($0.id, $0.size) }, uniquingKeysWith: { first, _ in first })
        var (failed, waiting, gainless, saved): ([BatchListRow], [BatchListRow], [BatchListRow], [BatchListRow]) =
            ([], [], [], [])
        for entry in result.entries {
            let name = TextSafety.line(entry.name)
            switch entry.outcome {
            case .written(let copy):
                saved.append(
                    BatchListRow(
                        id: entry.id, name: TextSafety.line(copy.url.lastPathComponent),
                        figure: localizer.byteCount(copy.before) + " \u{2192} " + localizer.byteCount(copy.after)))
            case .nothingToGain:
                gainless.append(
                    BatchListRow(id: entry.id, name: name, figure: sizes[entry.id].map(localizer.byteCount)))
            case .failed(let failure): failed.append(BatchListRow(id: entry.id, name: name, text: words(failure)))
            case .notStarted: waiting.append(BatchListRow(id: entry.id, name: name))
            }
        }
        let taken = Set(result.entries.map(\.id))
        let unticked = snapshot.books.filter { $0.verdict.plan != nil && !taken.contains($0.id) }
            .map { BatchListRow(id: $0.id, name: TextSafety.line($0.name)) }

        func list(_ kind: BatchList.Kind, _ title: UIKey, _ rows: [BatchListRow], isOpen: Bool = false) -> [BatchList] {
            guard !rows.isEmpty else { return [] }
            return [
                BatchList(kind: kind, title: string(title, .integer(Int64(rows.count))), rows: rows, isOpen: isOpen)
            ]
        }
        let compact = gainless + compactRows(snapshot.books)
        return list(.failed, .batchDoneFailed, failed, isOpen: true)
            + list(.notStarted, .batchDoneNotStarted, waiting)
            + (compact.isEmpty ? [] : [compactList(compact)])
            + list(.skipped, .batchDoneSkipped, skippedRows(snapshot.books))
            + list(.unticked, .batchDoneUnticked, unticked)
            + list(.saved, .batchDoneSaved, saved)
    }

    private func words(_ failure: BatchFailure) -> String {
        switch failure {
        case .sourceChanged: simple.reason(.sourceChanged)
        // a missing consent is a change of the plan too: nobody is asked twice
        case .planChanged, .execution(.confirmationMissing): string(.batchFailPlanChanged)
        case .unreadable: string(.batchSkipUnreadable)
        case .signatureNotAllowed: string(.batchFailSignature)
        // its own words offer to choose another name
        case .execution(.targetExists): string(.batchFailTargetExists)
        case .execution(let error): simple.reason(error)
        }
    }

    /// All the workbooks together. "Was" only when it is known for every workbook something was taken from.
    static func total(_ cleanups: [Cleanup]) -> Cleanup {
        let items = Cleanup.Kind.allCases.compactMap { kind -> Cleanup.Item? in
            let same = cleanups.flatMap(\.items).filter { $0.kind == kind }
            guard !same.isEmpty else { return nil }
            let before = same.compactMap(\.before)
            return Cleanup.Item(
                kind: kind, removed: same.reduce(0) { $0 + $1.removed },
                before: before.count == same.count ? before.reduce(0, +) : nil)
        }
        return Cleanup(items: items, packed: cleanups.reduce(0) { $0 + $1.packed })
    }

    private func cleaned(_ cleanups: [Cleanup]) -> SimpleCleanup {
        let all = simple.cleaned(Self.total(cleanups))
        return all.rows.isEmpty
            ? SimpleCleanup(title: nil, rows: [], note: string(.batchCleanedNothing))
            : SimpleCleanup(title: string(.batchCleanedTitle), rows: all.rows, note: all.note)
    }

    // MARK: Frame

    private func choosing(_ snapshot: BatchSnapshot, at step: SimpleStep) -> SimpleChromeModel {
        let another = SimpleButton(title: string(.batchAnother), action: .anotherBook)
        var safeLine = string(.batchSafe)
        guard snapshot.books.contains(where: { $0.verdict.plan != nil }) else {
            return chrome(snapshot, at: step, safeLine: safeLine, primary: another)
        }
        if snapshot.toWrite > 0, step == .permissions || !snapshot.needsPermissions {
            safeLine += " " + string(.batchSafeWillSave, .integer(Int64(snapshot.toWrite)))
        }
        let asksNext = step == .found && snapshot.needsPermissions
        var blocked: UIKey?
        if snapshot.included.isEmpty {
            blocked = .batchFoundNoneTicked
        } else if !asksNext, snapshot.toWrite == 0 {
            let isSigned =
                snapshot.questions.contains { $0.kind == .signature } && !snapshot.ticked.contains(.signature)
            blocked = isSigned ? .batchPermSignedOnly : .simplePermNothingYet
        }
        return chrome(
            snapshot, at: step, safeLine: safeLine,
            // why the button is off comes before the news
            notice: blocked.map { string($0) } ?? snapshot.folderFailure.map(words),
            primary: SimpleButton(
                title: string(asksNext ? .simpleNext : .batchSave), action: asksNext ? .next : .save,
                isEnabled: blocked == nil),
            back: step == .permissions ? SimpleButton(title: string(.simpleBack), action: .back) : nil,
            // not "Back" on the step 2: Esc would throw the analysis of all the workbooks away
            extra: step == .permissions ? [] : [another])
    }

    private func words(_ failure: BatchFolderFailure) -> String {
        switch failure {
        case .notWritable: string(.batchFolderNotWritable)
        case .noSpace(let needed, let free):
            string(
                .batchFolderNoSpace, .literal(localizer.byteCount(needed)), .literal(localizer.byteCount(free)))
        case .other: string(.batchFolderOther)
        }
    }

    private func chrome(
        _ snapshot: BatchSnapshot, at step: SimpleStep, isDone: Bool = false, safeLine: String, notice: String? = nil,
        primary: SimpleButton? = nil, back: SimpleButton? = nil, extra: [SimpleButton] = []
    ) -> SimpleChromeModel {
        let steps = SimpleStep.allCases.filter { $0 != .permissions || snapshot.needsPermissions }
        let position = (steps.firstIndex(of: step) ?? 0) + 1
        return SimpleChromeModel(
            steps: steps, current: step, isDone: isDone,
            spokenStep: string(
                .simpleStepSpoken, .integer(Int64(position)), .integer(Int64(steps.count)),
                .literal(string(Self.titles[step] ?? step.title))),
            safeLine: safeLine, notice: notice, primary: primary, back: back, extra: extra)
    }

    /// The steps that have another name than for one workbook.
    static let titles: [SimpleStep: UIKey] = [.book: .batchStepBooks, .copy: .batchStepCopies]

    // MARK: Sizes

    private func rough(_ bytes: Int64) -> String { "\u{2248}\u{A0}" + localizer.byteCount(max(0, bytes)) }

    private func sizes(before: Int64, after: Int64, isRough: Bool, status: String?) -> SimpleSizes {
        let was = localizer.byteCount(before)
        let saved = before - after
        guard saved > 0 else {
            return SimpleSizes(
                sizes: isRough ? was : was + " \u{2192} " + localizer.byteCount(after), less: nil, status: status,
                spoken: [was, status].compactMap(\.self).joined(separator: ", "))
        }
        let text = was + " \u{2192} " + (isRough ? rough(after) : localizer.byteCount(after))
        let amount = isRough ? rough(saved) : localizer.byteCount(saved)
        let less = string(.simpleFoundLess, .literal(amount), .literal(simple.percent(saved, of: before)))
        return SimpleSizes(
            sizes: text, less: less, status: status,
            spoken: [text, less, status].compactMap(\.self).joined(separator: ", "))
    }

    private func string(_ key: UIKey, _ arguments: TextArgument...) -> String {
        localizer.string(key.rawValue, arguments)
    }
}
