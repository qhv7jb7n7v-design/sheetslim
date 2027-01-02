import Foundation
import XLCore
import XLModules
import XLReport

// The words and figures of the batch (design 8.1). A consequence is said with the words of the simple view; only what
// speaks of one workbook there has words of its own here. No SwiftUI.

struct BatchPresenter: Sendable {
    /// Consents that only a workbook with macros needs.
    static let ofMacros: Set<WriteConfirmation> = [.usedRangeChange, .macrosMayUseStyleNames]
    /// So many workbooks of a question are named in its card, or one fewer and how many more there are.
    private static let named = 3

    private let localizer: Localizer
    private let simple: SimplePresenter

    init(language: ReportLanguage) {
        localizer = Localizer(language: language)
        simple = SimplePresenter(language: language)
    }

    func screen(_ given: BatchSnapshot) -> BatchScreen {
        let snapshot = Self.settled(given)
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
                chrome: chrome(
                    snapshot, at: .copy, safeLine: string(.batchSafe),
                    notice: snapshot.fileCameWhileWriting ? string(.batchWaitForWrite) : nil, back: cancel),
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
        guard !ready.isEmpty else { return nothing(snapshot) }

        let included = ready.filter { snapshot.included.contains($0.id) }
        var lines = [received(snapshot)].compactMap(\.self)
        if !included.isEmpty {
            if let removes = removes(included) { lines.append(SimpleLine(text: removes)) }
            lines.append(SimpleLine(text: asks(snapshot, included)))
            let waiting = included.count - snapshot.toMeasure
            if waiting > 0 { lines.append(SimpleLine(text: string(.batchFoundWaiting, .integer(Int64(waiting))))) }
        }
        let failed = snapshot.sizes.values.count { if case .failed = $0 { true } else { false } }
        if failed > 0 {
            lines.append(SimpleLine(kind: .warning, text: string(.batchSizeFailed, .integer(Int64(failed)))))
        }
        let shrinking = ready.count { !snapshot.gainless.contains($0.id) }
        return BatchFoundScreen(
            title: string(
                Self.onlyShrink(ready) ? .batchFoundTitle : .batchFoundTitleOptimize, .integer(Int64(shrinking))),
            sizes: total(snapshot, of: ready.count), measuring: measuring(snapshot), lines: lines,
            attention: attention(snapshot.books), hint: string(.batchFoundList),
            books: heaviestFirst(ready).map { row($0, snapshot) }, lists: compactLists(snapshot.books),
            notes: notes(snapshot.intake))
    }

    /// A workbook may be there for the speed of Excel or for a question alone: then "smaller" would promise too much.
    private static func onlyShrink(_ ready: [BatchBook]) -> Bool { ready.allSatisfy { $0.automaticBytes > 0 } }

    /// "Workbooks received: 5. Can be made smaller: 3, need your attention: 2": each is in one of the numbers.
    private func received(_ snapshot: BatchSnapshot) -> SimpleLine? {
        let books = snapshot.books
        guard !books.isEmpty else { return nil }
        let ready = books.filter { $0.verdict.plan != nil }
        let gainless = ready.count { snapshot.gainless.contains($0.id) }
        let compact = gainless + books.count { $0.verdict == .compact }
        let parts: [(UIKey, Int)] = [
            (Self.onlyShrink(ready) ? .batchReceivedSmaller : .batchReceivedOptimize, ready.count - gainless),
            (.batchReceivedAttention, books.count - ready.count - compact + gainless), (.batchReceivedCompact, compact),
        ]
        let words = parts.filter { $0.1 > 0 }.map { string($0.0, .integer(Int64($0.1))) }.joined(separator: ", ")
        // what was given by itself is listed whatever it is
        let isAllBooks = !books.contains { $0.verdict == .skipped(.refused(.notSpreadsheet)) }
        let all = string(isAllBooks ? .batchReceivedWorkbooks : .batchReceivedFiles, .integer(Int64(books.count)))
        return SimpleLine(text: all + " " + words.prefix(1).uppercased() + words.dropFirst() + ".")
    }

    /// When the count has shown that there is nothing to save in any of them, they are what the analysis calls compact.
    private static func settled(_ snapshot: BatchSnapshot) -> BatchSnapshot {
        let ready = snapshot.books.filter { $0.verdict.plan != nil }
        guard snapshot.state == .choosing, !ready.isEmpty, ready.allSatisfy({ snapshot.gainless.contains($0.id) })
        else { return snapshot }
        var new = snapshot
        for index in new.books.indices where new.books[index].verdict.plan != nil {
            new.books[index].verdict = .compact
        }
        (new.included, new.questions, new.sizes, new.toMeasure) = ([], [], [:], 0)
        return new
    }

    private func heaviestFirst(_ books: [BatchBook]) -> [BatchBook] {
        books.enumerated().sorted { ($1.element.size, $0.offset) < ($0.element.size, $1.offset) }.map(\.element)
    }

    private func row(_ book: BatchBook, _ snapshot: BatchSnapshot) -> BatchBookRow {
        let name = TextSafety.line(book.name)
        var (sizes, spoken) = (localizer.byteCount(book.size), localizer.byteCount(book.size))
        var notes = [
            book.looksLikeCopy ? string(.batchFoundCopyLike) : nil,
            book.isPartlyExamined ? string(.batchFoundPartly) : nil,
        ]
        switch snapshot.sizes[book.id] {
        case .bytes(let after): (sizes, spoken) = change(book.size, after, spokenAs: .batchSizeSpoken)
        case .noGain: notes.append(string(.batchSizeNoGain))
        case .failed(.sourceChanged): notes.append(words(BatchFailure.sourceChanged))
        case .failed: notes.append(string(.batchSizeFailedBook))
        case nil where snapshot.gainless.contains(book.id): notes.append(string(.batchSizeNoGain))
        case nil: break
        }
        let said = notes.compactMap(\.self)
        let note = said.isEmpty ? nil : said.joined(separator: " ")
        return BatchBookRow(
            id: book.id, name: name, sizes: sizes, note: note, isOn: snapshot.included.contains(book.id),
            spoken: [name, spoken, note].compactMap(\.self).joined(separator: ", "))
    }

    private func change(_ before: Int64, _ after: Int64, spokenAs key: UIKey) -> (shown: String, spoken: String) {
        let (was, now) = (localizer.byteCount(before), localizer.byteCount(after))
        return (was + " \u{2192} " + now, string(key, .literal(was), .literal(now)))
    }

    // MARK: The exact sizes

    /// The workbooks a copy of which will be saved, before and after; nil until all of it is counted.
    private func counted(_ snapshot: BatchSnapshot) -> (before: Int64, after: Int64, books: Int)? {
        guard !snapshot.isMeasuring else { return nil }
        let pairs = snapshot.books.compactMap { book -> (before: Int64, after: Int64)? in
            if case .bytes(let after) = snapshot.sizes[book.id] { (book.size, after) } else { nil }
        }
        guard !pairs.isEmpty else { return nil }
        return (pairs.reduce(0) { $0 + $1.before }, pairs.reduce(0) { $0 + $1.after }, pairs.count)
    }

    private func total(_ snapshot: BatchSnapshot, of ready: Int) -> SimpleSizes? {
        counted(snapshot).map { sum in
            sizes(
                before: sum.before, after: sum.after,
                status: sum.books == ready
                    ? nil : string(.batchSizeOfBooks, .integer(Int64(sum.books)), .integer(Int64(ready))),
                spokenAs: .batchSizeSpoken)
        }
    }

    private func measuring(_ snapshot: BatchSnapshot) -> String? {
        guard snapshot.isMeasuring else { return nil }
        return string(
            .batchSizeCounting, .integer(Int64(snapshot.sizes.count)), .integer(Int64(snapshot.toMeasure)))
    }

    /// Only what goes without a question, in the words of the simple view; not by the gain, which is not known here.
    private func removes(_ books: [BatchBook]) -> String? {
        let automatic = books.reduce(into: Set<String>()) { ids, book in
            ids.formUnion(book.verdict.plan?.automatic.map(\.rawValue) ?? [])
        }
        let cleaned: [(id: String, key: UIKey)] = [
            ("RANGE-001", .simplePartCells), ("STYLE-003", .simplePartStyles), ("PKG-003", .batchPartCalcChain),
        ]
        let parts = cleaned.filter { automatic.contains($0.id) }.map { string($0.key) }
        let packs = automatic.contains("PKG-001")
        if !parts.isEmpty {
            return string(
                packs ? .batchFoundPackAndRemove : .batchFoundRemove, .literal(parts.joined(separator: ", ")))
        }
        return packs ? string(.batchFoundPackOnly) : nil
    }

    /// What the next step is for, or why there is none.
    private func asks(_ snapshot: BatchSnapshot, _ books: [BatchBook]) -> String {
        guard snapshot.needsPermissions else {
            let isLittleLeft = books.contains { $0.verdict.plan?.advancedOnly.isEmpty == false }
            return string(isLittleLeft ? .batchFoundNoQuestionsLittle : .simpleFoundNoQuestions)
        }
        if snapshot.questions.allSatisfy({ $0.kind == .signature }) { return string(.batchFoundAskSigned) }
        // how much they give is known only for the ticks there are
        return string(.batchFoundAsk)
    }

    private func nothing(_ snapshot: BatchSnapshot) -> BatchFoundScreen {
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
            title: string(words.title),
            lines: [received(snapshot), words.text.map { SimpleLine(text: string($0)) }].compactMap(\.self),
            attention: attention(snapshot.books),
            // alone on the screen, they have the same words above them
            lists: compactLists(snapshot.books, hasText: skipped > 0), notes: notes(snapshot.intake))
    }

    private func notes(_ intake: BatchIntakeResult) -> [String] {
        [(UIKey.batchFoundInnerFolders, intake.innerFolders), (.batchFoundUnreadableFolders, intake.unreadableFolders)]
            .filter { $0.1 > 0 }.map { string($0.0, .integer(Int64($0.1))) }
    }

    // MARK: Lists

    /// Something can be done about most of them, so they are seen at once.
    private func attention(_ books: [BatchBook]) -> BatchList? {
        let rows = skippedRows(books)
        guard !rows.isEmpty else { return nil }
        return BatchList(
            kind: .skipped, title: string(.batchAttention, .integer(Int64(rows.count))), rows: rows, isOpen: true)
    }

    private func compactLists(_ books: [BatchBook], hasText: Bool = true) -> [BatchList] {
        let rows = compactRows(books)
        return rows.isEmpty ? [] : [compactList(rows, hasText: hasText)]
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
            let name = TextSafety.line($0.book.name)
            return BatchListRow(
                id: $0.book.id, name: name, text: string(Self.key($0.why)), open: Self.opens($0.why) ? open(name) : nil)
        }
    }

    private func open(_ name: String) -> BatchOpenButton {
        BatchOpenButton(
            title: string(.batchAttentionOpen), spoken: string(.batchAttentionOpenSpoken, .literal(name)))
    }

    /// By itself the workbook shows more here than why it is left out.
    private static func opens(_ skip: BatchSkip) -> Bool {
        switch skip {
        case .needsRepair, .noPlan, .refused(.addIn), .refused(.analysisOnly), .refused(.wrongExtension): true
        case .unreadable, .refused(.legacyXls), .refused(.encrypted), .refused(.corrupted),
            .refused(.notSpreadsheet), .refused(.unsupported):
            false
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
        let isSignedOnly = snapshot.questions.allSatisfy { $0.kind == .signature }
        return BatchPermissionsScreen(
            title: string(isSignedOnly ? .simplePermTitleSigned : .simplePermTitle),
            hint: string(isSignedOnly ? .batchPermHintSigned : .batchPermHint),
            questions: snapshot.questions.map { row(BatchQuestions.shown($0, ticked: snapshot.ticked)) })
    }

    private func row(_ shown: BatchQuestionShown) -> BatchQuestionRow {
        let isSignature = shown.kind == .signature
        let common = common(shown)
        let title = isSignature ? string(.batchQSignedTitle) : title(common)
        let texts = isSignature ? [string(.batchQSignedText)] : texts(shown, common)
        // no bytes: only the sum of all the ticks is counted exactly, and it stands under the questions
        let figure =
            string(.batchPermBooks, .integer(Int64(shown.books))) + ": "
            + names(shown.entries.map { TextSafety.line($0.name) })
        return BatchQuestionRow(
            kind: shown.kind, title: title, figure: figure, texts: texts, isOn: shown.isOn,
            isImportant: isSignature,
            spoken: ([title, figure] + texts).map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " "),
            booksTitle: string(.batchPermShow), books: shown.entries.map(bookRow))
    }

    private func names(_ names: [String]) -> String {
        guard names.count > Self.named else { return names.joined(separator: ", ") }
        let first = names.prefix(Self.named - 1)
        return string(
            .batchPermAndMore, .literal(first.joined(separator: ", ")), .integer(Int64(names.count - first.count)))
    }

    /// The two questions about names are told apart by what the names are: those of `.names` are broken or lead to other
    /// workbooks, by the operations the question really has; those of `.plainNames` work.
    private func title(_ question: SimpleQuestion) -> String {
        let count = TextArgument.integer(Int64(question.count))
        guard question.count > 0 else { return simple.title(question) }
        switch question.kind {
        case .plainNames: return string(.batchQNamesPlain, count)
        case .names:
            func has(_ group: NameGroup) -> Bool {
                question.opportunities.contains(NameOptimizer.opportunityID(of: group))
            }
            let names =
                switch (has(.broken), has(.external)) {
                case (true, false): string(.batchQNamesBroken, count)
                case (false, true): string(.batchQNamesExternal, count)
                case (true, true), (false, false): string(.batchQNamesBoth, count)
                }
            return question.links > 0
                ? string(.batchQNamesWithLinks, .literal(names), .integer(Int64(question.links))) : names
        default: return simple.title(question)
        }
    }

    /// The question of the simple view with the numbers of all the workbooks. What only some of them need is left out:
    /// it is said after this, with the number of those workbooks.
    private func common(_ shown: BatchQuestionShown) -> SimpleQuestion {
        let grants = Set(shown.grants.map(\.confirmation))
        return SimpleQuestion(
            id: "batch", kind: shown.kind,
            opportunities: shown.entries.reduce(into: []) { $0.formUnion($1.question.opportunities) },
            grants: shown.kind == .macros ? grants : grants.subtracting(Self.ofMacros), savedBytes: shown.bytes,
            isRequired: false, fixesOpening: false, count: shown.names + shown.sheets, links: shown.links)
    }

    private func texts(_ shown: BatchQuestionShown, _ common: SimpleQuestion) -> [String] {
        var texts = [simple.consequence(common, screen: nil, hasMacros: false)]
        if shown.kind == .names || shown.kind == .plainNames, shown.books > 1 {
            texts[0] += " " + string(.batchPermOtherBook)
        }
        func say(_ key: UIKey, _ books: Int) {
            if books > 0 { texts.append(string(key, .integer(Int64(books)))) }
        }
        say(.batchQFixes, shown.openingBooks)
        say(.batchQFaster, shown.fasterBooks)
        texts += ofMacros(shown)
        for warning in shown.warnings where !Self.macroWarnings.contains(warning.text) {
            if let key = Self.counted[warning.text] {
                say(key, warning.books)
            } else {
                texts.append(string(warning.text))
            }
        }
        return texts
    }

    private static let macroWarnings: Set<UIKey> = [.simpleQNamesMacros, .simpleQLinksMacros]
    /// The warnings of the simple view that speak of "the workbook", and the same of several.
    private static let counted: [UIKey: UIKey] = [
        .simpleQMacrosUnread: .batchWUnread, .simpleQNamesFormulas: .batchWFormulas,
        .simpleQNamesQueries: .batchWQueries, .simpleQNamesControls: .batchWControls,
    ]

    /// What a macro may lose, in the words of the simple view, after the number of the workbooks it is about.
    private func ofMacros(_ shown: BatchQuestionShown) -> [String] {
        // the title of `.macros` speaks of nothing else
        guard shown.kind != .macros else { return [] }
        var said = shown.warnings.filter { Self.macroWarnings.contains($0.text) }
        func add(_ text: UIKey, _ books: Int) {
            if books > 0 { said.append(BatchQuestionShown.Warning(text: text, books: books)) }
        }
        func books(_ grant: WriteConfirmation) -> Int { shown.grants.first { $0.confirmation == grant }?.books ?? 0 }
        if shown.kind == .rules { add(.simpleQRulesMacros, shown.macroBooks) }
        add(.simpleQMergeMacros, books(.macrosMayUseStyleNames))
        add(.simpleQFormatMacros, books(.usedRangeChange))
        // one lead for all that is about the same number of workbooks
        var leads: [Int] = []
        for warning in said where !leads.contains(warning.books) { leads.append(warning.books) }
        return leads.map { number in
            ([string(.batchWMacros, .integer(Int64(number)))]
                + said.filter { $0.books == number }.map { string($0.text) }).joined(separator: " ")
        }
    }

    private func bookRow(_ entry: BatchQuestion.Entry) -> BatchListRow {
        let question = entry.question
        var words: [String] = []
        func say(_ key: UIKey, _ number: Int) {
            if number > 0 { words.append(string(key, .integer(Int64(number)))) }
        }
        switch question.kind {
        case .names, .plainNames:
            say(.batchPermNames, question.count)
            say(.batchPermLinks, question.links)
        case .printer: say(.batchPermSheets, question.count)
        case .signature, .futureFormat, .blankSheets, .rules, .styleMerge, .macros, .fromAdvanced: break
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

        // those left out by the user's own choice are not among "of 74"
        let asked = result.entries.count { $0.outcome != .failed(.signatureNotAllowed) && $0.outcome != .notAllowed }
        let stopped = result.wasCancelled || result.stoppedBy != nil
        let lists = finalLists(result, snapshot)
        let reasons = reasons(result, hasCopies: !written.isEmpty)
        guard !written.isEmpty else {
            let isCompact = !stopped && asked > 0 && result.entries.count { $0.outcome == .nothingToGain } == asked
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
                        .integer(Int64(asked))),
                    hasCopies: true, isComplete: !stopped,
                    folder: string(.batchDoneFolder, .literal(TextSafety.line(result.folder.lastPathComponent))),
                    sizes: sizes(
                        before: written.reduce(0) { $0 + $1.copy.before },
                        after: written.reduce(0) { $0 + $1.copy.after }, status: nil, spokenAs: .batchSizeSpokenDone),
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
        var (failed, signed, waiting): ([BatchListRow], [BatchListRow], [BatchListRow]) = ([], [], [])
        var (gainless, saved, declined): ([BatchListRow], [BatchListRow], [BatchListRow]) = ([], [], [])
        for entry in result.entries {
            let name = TextSafety.line(entry.name)
            switch entry.outcome {
            case .written(let copy):
                let size = change(copy.before, copy.after, spokenAs: .batchSizeSpokenDone)
                saved.append(
                    BatchListRow(
                        id: entry.id, name: TextSafety.line(copy.url.lastPathComponent), figure: size.shown,
                        spokenFigure: size.spoken))
            case .nothingToGain:
                gainless.append(
                    BatchListRow(id: entry.id, name: name, figure: sizes[entry.id].map(localizer.byteCount)))
            case .failed(.signatureNotAllowed): signed.append(BatchListRow(id: entry.id, name: name))
            case .failed(let failure):
                failed.append(
                    BatchListRow(
                        id: entry.id, name: name, text: words(failure), open: failure.isForOneBook ? open(name) : nil))
            case .notAllowed: declined.append(BatchListRow(id: entry.id, name: name))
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
            + list(.signed, .batchDoneSigned, signed)
            + list(.declined, .batchDoneDeclined, declined)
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
        case .signatureNotAllowed: string(.batchQSignedTitle)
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
            blocked =
                snapshot.toMeasure > 0
                ? .batchPermNothingLeft : isSigned ? .batchPermSignedOnly : .simplePermNothingYet
        }
        if step == .permissions, blocked == nil {
            // always in sight, and a tick moves nothing on the page
            if let measuring = measuring(snapshot) {
                safeLine += " " + measuring + "."
            } else if let sum = counted(snapshot) {
                safeLine +=
                    " "
                    + string(
                        .batchSizeTogether, .literal(localizer.byteCount(sum.after)),
                        .literal(localizer.byteCount(sum.before)))
            }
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

    private func sizes(before: Int64, after: Int64, status: String?, spokenAs key: UIKey) -> SimpleSizes {
        let size = change(before, after, spokenAs: key)
        let saved = before - after
        let less =
            saved > 0
            ? string(
                .simpleFoundLess, .literal(localizer.byteCount(saved)), .literal(simple.percent(saved, of: before)))
            : nil
        return SimpleSizes(
            sizes: size.shown, less: less, status: status,
            spoken: [size.spoken, less, status].compactMap(\.self).joined(separator: ", "))
    }

    private func string(_ key: UIKey, _ arguments: TextArgument...) -> String {
        localizer.string(key.rawValue, arguments)
    }
}
