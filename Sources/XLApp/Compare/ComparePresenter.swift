import Foundation
import XLCore
import XLReport

/// The words of the comparison (design 10.1, section 8). What the changes are called comes from `CompareWords`.
struct ComparePresenter {
    let language: ReportLanguage
    /// Of the dates of the files; tests have one of their own.
    var timeZone = TimeZone.current

    private var localizer: Localizer { Localizer(language: language) }
    private var simple: SimplePresenter { SimplePresenter(language: language) }

    private func string(_ key: UIKey, _ arguments: TextArgument...) -> String { localizer.t(key, arguments) }

    /// A name or a value inside a sentence of ours.
    private func literal(_ text: String) -> TextArgument { .literal(TextSafety.line(text)) }

    static let titles: [SimpleStep: UIKey] = [
        .book: .compareStepBooks, .found: .compareStepChanges, .copy: .compareStepMarked,
    ]

    // MARK: The screen of now

    @MainActor func screen(_ model: CompareModel) -> CompareScreen {
        switch model.phase {
        case .choosing: .choice(choice(model))
        case .comparing(let phase, let fraction):
            .work(
                work(
                    model.isCancelling ? .compareWorkStopping : Self.title(phase), fraction,
                    names: [
                        phase == .readingNew ? nil : model.old.file?.name,
                        phase == .readingOld ? nil : model.new.file?.name,
                    ], canCancel: !model.isCancelling))
        case .writing(let phase, let fraction):
            .work(
                work(
                    model.isCancelling ? .compareWorkStopping : Self.title(phase), fraction, names: [],
                    canCancel: !model.isCancelling && phase != .committing))
        case .compared: result(model).map(CompareScreen.result) ?? .choice(choice(model))
        case .saved(let saved): .saved(self.saved(saved))
        case .stopped(let error): .stopped(stopped(error))
        }
    }

    // MARK: The two places

    @MainActor private func choice(_ model: CompareModel) -> CompareChoiceScreen {
        CompareChoiceScreen(
            title: string(.compareChooseTitle), text: string(.compareChooseText),
            old: slot(.old, model.old, model.refusals[.old]), new: slot(.new, model.new, model.refusals[.new]),
            swap: string(.compareSwap), canSwap: model.old.file != nil || model.new.file != nil,
            looks: string(.compareLooks), looksNote: string(.compareLooksNote),
            comparesFormats: model.comparesFormats)
    }

    func slot(_ side: CompareSide, _ slot: CompareSlot, _ refusal: CompareRefusal?) -> CompareSlotScreen {
        let title = string(side == .old ? .compareOld : .compareNew)
        let note = string(side == .old ? .compareOldNote : .compareNewNote)
        var name: String?
        var details: [String] = []
        var isWaiting = false
        switch slot {
        case .empty: break
        case .waiting(let waited):
            name = TextSafety.line(waited)
            details = [string(.compareSlotWaiting)]
            isWaiting = true
        case .file(let file):
            name = TextSafety.line(file.name)
            if let modified = file.facts.modified {
                details.append(string(.compareSlotModified, .literal(date(modified))))
            }
            // two versions are often called the same: the folder tells them apart
            let folder = file.url.deletingLastPathComponent().lastPathComponent
            if !folder.isEmpty, folder != "/" { details.append(string(.compareSlotFolder, literal(folder))) }
        }
        let words = refusal.map { string(Self.key($0)) }
        return CompareSlotScreen(
            side: side, title: title, note: note, name: name, details: details, isWaiting: isWaiting, refusal: words,
            drop: string(.compareSlotDrop), button: string(name == nil ? .compareSlotChoose : .compareSlotChange),
            spoken: ([title + ", " + note, name ?? string(.compareSlotDrop)] + details + [words].compactMap(\.self))
                .joined(separator: ". "))
    }

    private func date(_ date: Date) -> String {
        var style = Date.FormatStyle(
            date: .long, time: .shortened, locale: Locale(identifier: language == .ru ? "ru_RU" : "en_US"))
        style.timeZone = timeZone
        return date.formatted(style)
    }

    static func key(_ refusal: CompareRefusal) -> UIKey {
        switch refusal {
        case .xlsb: .compareRefusedXlsb
        case .xls: .compareRefusedXls
        case .password: .compareRefusedPassword
        case .damaged: .compareRefusedDamaged
        case .addIn: .compareRefusedAddIn
        case .extensionMismatch: .compareRefusedExtension
        case .notBook: .compareRefusedNotBook
        case .noAccess: .compareRefusedNoAccess
        case .unreadable: .compareRefusedUnreadable
        case .tooLarge: .compareRefusedTooLarge
        }
    }

    // MARK: The work

    private func work(_ title: UIKey, _ fraction: Double, names: [String?], canCancel: Bool) -> CompareWorkScreen {
        CompareWorkScreen(
            title: string(title), names: names.compactMap { $0.map(TextSafety.line) }, fraction: fraction,
            cancel: string(.analyzeCancel), canCancel: canCancel)
    }

    private static func title(_ phase: BookComparePhase) -> UIKey {
        switch phase {
        case .readingOld: .compareWorkOld
        case .readingNew: .compareWorkNew
        case .comparing: .compareWorkCompare
        }
    }

    private static func title(_ phase: ExecutionPhase) -> UIKey {
        switch phase {
        case .verifyingSource, .writing, .committing: .compareWorkMarking
        case .validating: .compareWorkChecking
        }
    }

    // MARK: What has changed

    @MainActor private func result(_ model: CompareModel) -> CompareResultScreen? {
        guard let result = model.result, let listing = model.listing else { return nil }
        let words = result.words
        let whole = result.listing
        let count = whole.groups.reduce(0) { $0 + $1.count }
        let isFiltered = listing.filter.isOn
        var cautions = words.cautions
        if result.isSigned, model.hasChanges { cautions.append(string(.compareSigned)) }
        return CompareResultScreen(
            title: words.title, hasChanges: model.hasChanges, pair: pair(model),
            summary: words.summary, cautions: cautions, key: key(model, result),
            groups: whole.groups.count < 2
                ? []
                : [CompareChoiceOfGroup(group: nil, title: string(.compareFilterAll))]
                    + whole.groups.map {
                        // no number: a line may be several rows, and the title counts rows
                        CompareChoiceOfGroup(group: $0.group, title: string(Self.title($0.group)))
                    },
            // a handful of lines is read faster than searched
            hasSearch: count + whole.recalculatedCount > 10,
            recalculated: words.recalculated ?? "",
            unchanged: result.unchanged.isEmpty || isFiltered
                ? nil
                : string(
                    .compareUnchanged, .literal(result.unchanged.map(TextSafety.line).joined(separator: ", "))),
            notLookedInto: isFiltered ? [] : result.notLookedInto.map(TextSafety.line),
            notCompared: isFiltered ? nil : result.notCompared,
            nothing: isFiltered && listing.sections.isEmpty && listing.recalculated.isEmpty
                ? string(model.isFiltering ? .compareSearchSearching : .compareSearchNothing) : nil)
    }

    @MainActor private func pair(_ model: CompareModel) -> String {
        guard let old = model.old.file, let new = model.new.file else { return "" }
        let isOneName = old.name == new.name
        func named(_ file: CompareFile) -> TextArgument {
            let folder = file.url.deletingLastPathComponent().lastPathComponent
            return isOneName
                ? .literal(string(.comparePairFolder, literal(file.name), literal(folder))) : literal(file.name)
        }
        return string(.comparePair, named(old), named(new))
    }

    static func title(_ group: CompareLine.Group) -> UIKey {
        switch group {
        case .cells, .recalculated: .compareFilterCells
        case .rows: .compareFilterRows
        case .columns: .compareFilterColumns
        case .other: .compareFilterOther
        case .formats: .compareFilterFormats
        }
    }

    /// nil: the rows are told apart without it.
    @MainActor private func key(_ model: CompareModel, _ result: Compared) -> CompareKeyScreen? {
        guard !result.keySheets.isEmpty || !model.keyColumns.isEmpty, result.asksForKey || !model.keyColumns.isEmpty
        else { return nil }
        // a sheet whose rows have all come together has no torn rows any more, and the way back is still needed
        let used = model.keyColumns.sorted { $0.key < $1.key }
        let gone = used.filter { chosen in !result.keySheets.contains { $0.name == chosen.key } }
        let sheets =
            result.keySheets
            + gone.map {
                CompareKeySheet(name: $0.key, columns: [CompareKeySheet.Column(id: $0.value, label: nil, sample: nil)])
            }
        return CompareKeyScreen(
            title: string(.compareKeyTitle), text: string(.compareKeyText), sheetLabel: string(.compareKeySheet),
            columnLabel: string(.compareKeyColumn), none: string(.compareKeyNone), button: string(.compareKeyRun),
            used: used.isEmpty
                ? nil
                : string(
                    .compareKeyUsed,
                    .literal(
                        used.map {
                            string(.compareKeyUsedItem, literal($0.key), .literal(CompareAddress.letters($0.value)))
                        }.joined(separator: "; "))),
            sheets: sheets.map { sheet in
                CompareKeyScreen.Sheet(
                    id: sheet.name, title: TextSafety.line(sheet.name),
                    columns: sheet.columns.map { CompareKeyScreen.Column(id: $0.id, title: column($0)) })
            },
            chosen: model.keyColumns)
    }

    private func column(_ column: CompareKeySheet.Column) -> String {
        let letters = CompareAddress.letters(column.id)
        if let label = column.label { return string(.compareKeyNamed, .literal(letters), literal(label)) }
        if let sample = column.sample { return string(.compareKeySample, .literal(letters), literal(sample)) }
        return letters
    }

    /// The heading of a sheet in the list: how many were found while something is looked for.
    func summary(_ section: CompareListing.Section, filter: CompareFilter) -> String {
        filter.isOn ? string(.compareSectionFound, .integer(Int64(section.found))) : section.summary
    }

    /// The words of the report for what the list leaves out.
    func cut(edits count: Int) -> String { localizer.string("compare.cut", [.integer(Int64(count))]) }
    func cut(recalculated count: Int) -> String {
        localizer.string("compare.cut.recalculated", [.integer(Int64(count))])
    }

    /// "B12. Cable · Price. The value is changed. Was 120, now 135": an arrow would be read as an arrow.
    func spoken(_ line: CompareLine) -> String {
        let change: String? =
            switch (line.before, line.after) {
            case (let before?, let after?): string(.compareSpokenBeforeAfter, .literal(before), .literal(after))
            case (let before?, nil): string(.compareSpokenBefore, .literal(before))
            case (nil, let after?): string(.compareSpokenAfter, .literal(after))
            case (nil, nil): nil
            }
        return [line.place, line.context, line.what, change].compactMap(\.self).joined(separator: ". ")
    }

    // MARK: The workbook with marks

    private func saved(_ saved: CompareSaved) -> CompareSavedScreen {
        var lines = [SimpleLine(text: string(.compareSavedSheet, literal(saved.sheetName)))]
        if saved.markedCells > 0 {
            lines.append(SimpleLine(text: marked(saved)))
        }
        if saved.notes > 0 {
            lines.append(SimpleLine(text: string(.compareSavedNotes, .integer(Int64(saved.notes)))))
        }
        if saved.notesSkipped > 0 {
            // the command says the same
            lines.append(
                SimpleLine(text: localizer.string("compare.notes.skipped", [.integer(Int64(saved.notesSkipped))])))
        }
        if saved.markedCells > 0 || saved.notes > 0 {
            lines.append(SimpleLine(text: string(saved.notes > 0 ? .compareSavedRemoveNotes : .compareSavedRemove)))
        }
        if saved.droppedLines > 0 {
            lines.append(SimpleLine(text: string(.compareSavedDropped, .integer(Int64(saved.droppedLines)))))
        }
        lines += saved.losses.map { loss in
            SimpleLine(
                kind: .warning,
                text: string(
                    loss == .permissions ? .compareSavedPermissions : .compareSavedQuarantine))
        }
        return CompareSavedScreen(
            title: string(.compareSavedTitle), fileName: TextSafety.line(saved.url.lastPathComponent), lines: lines)
    }

    /// "35 cells are highlighted: 3 changed and 32 in added rows": the number is not that of the changes, so it is taken
    /// apart. The parts are those of the count itself.
    private func marked(_ saved: CompareSaved) -> String {
        let (marks, total) = (saved.marks, TextArgument.integer(Int64(saved.markedCells)))
        guard marks.total == saved.markedCells, marks.edited != marks.total else {
            return string(.compareSavedMarks, total)
        }
        let lines: [(Int, UIKey)] = [
            (marks.inAddedRows, .compareSavedMarksAddedRows), (marks.inAddedColumns, .compareSavedMarksAddedColumns),
            (marks.inMovedRows, .compareSavedMarksMovedRows), (marks.inMovedColumns, .compareSavedMarksMovedColumns),
        ].filter { $0.0 > 0 }
        var parts = lines.map { localizer.integer(Int64($0.0)) + " " + string($0.1) }
        if marks.edited > 0 { parts.insert(string(.compareSavedMarksEdited, .integer(Int64(marks.edited))), at: 0) }
        // the only number has been said
        if parts.count == 1 { parts = lines.map { string($0.1) } }
        guard let last = parts.popLast() else { return string(.compareSavedMarks, total) }
        let text =
            parts.isEmpty
            ? last : string(.compareSavedMarksAnd, .literal(parts.joined(separator: ", ")), .literal(last))
        return string(.compareSavedMarksParts, total, .literal(text))
    }

    private func stopped(_ error: ExecutionError) -> SimpleStopped {
        if error == .cancelled {
            return SimpleStopped(
                title: string(.compareFailedTitle), reason: string(.compareFailedCancelled), assurance: nil)
        }
        let shown = ExecutionFailurePresenter(language: language).presentation(error: error)
        let reason: String
        switch shown.action {
        case .reopenSource: reason = string(.compareFailedSource)
        case .chooseTargetAgain: reason = error == .targetIsSource ? string(.compareTargetIsNew) : shown.body
        case .backToPlan, .confirmAgain, .repairAgain:
            switch error {
            case .blocked(let blockers): reason = blocked(blockers)
            // the disk and a part that cannot be read have words that fit here too
            case .io, .sourcePartUnreadable: reason = shown.body
            default: reason = string(.compareFailedCheck)
            }
        }
        return SimpleStopped(
            title: string(.compareFailedTitle), reason: reason, assurance: string(.compareFailedSafe),
            details: shown.details.isEmpty
                ? nil
                : SimpleDisclosure(
                    title: shown.detailsTitle,
                    items: shown.details.enumerated().map { SimpleItem(id: $0.offset, title: "", text: $0.element) }))
    }

    private func blocked(_ blockers: [WriteBlocker]) -> String {
        let reason: UIKey =
            blockers.contains(.extensionMismatch)
            ? .compareBlockedExtension : blockers.isEmpty ? .compareBlockedOther : .compareBlockedErrors
        return string(.compareBlocked, .literal(string(reason)))
    }

    private func words(blocker: ExecutionError) -> String {
        if case .blocked(let blockers) = blocker { return blocked(blockers) }
        return string(.compareBlocked, .literal(string(.compareBlockedOther)))
    }

    // MARK: The frame

    /// nil: the work has a screen without steps and buttons, as the analysis has.
    @MainActor func frame(_ model: CompareModel, hasExcel: Bool) -> CompareFrame? {
        let back = CompareButton(title: string(.compareClose), action: .back)
        let report = CompareButton(title: string(.compareReport), action: .saveReport)
        let another = CompareButton(title: string(.compareAnother), action: .another)
        let news = model.notice.map(words)
        switch model.phase {
        case .comparing, .writing: return nil
        case .choosing:
            let order = model.looksSwapped ? string(.compareNoticeOrder) : nil
            return CompareFrame(
                steps: steps(at: .book, safeLine: string(.compareSafe)),
                notice: news ?? model.need.map { string(Self.key($0)) } ?? order,
                primary: CompareButton(title: string(.compareRun), action: .compare, isEnabled: model.canCompare),
                back: back)
        case .compared:
            guard model.hasChanges else {
                return CompareFrame(
                    steps: steps(at: .found, safeLine: string(.compareSafe)), notice: news, primary: another,
                    back: back, extra: [report])
            }
            let blocker = model.result?.blocker.map(words(blocker:))
            return CompareFrame(
                steps: steps(at: .found, safeLine: string(.compareSafeMarked)),
                notice: [news, blocker].compactMap(\.self).first,
                primary: CompareButton(title: string(.compareSave), action: .save, isEnabled: blocker == nil),
                back: back, extra: [report, another])
        case .saved:
            let finder = CompareButton(title: string(.compareSavedFinder), action: .showInFinder)
            let excel = CompareButton(title: string(.compareSavedExcel), action: .openInExcel)
            return CompareFrame(
                steps: steps(at: .copy, isDone: true, safeLine: string(.compareSavedSources)), notice: news,
                primary: hasExcel ? excel : finder,
                back: CompareButton(title: string(.compareSavedBack), action: .back),
                extra: (hasExcel ? [finder] : []) + [another])
        case .stopped(let error):
            let isSourceGone =
                ExecutionFailurePresenter(language: language).presentation(error: error).action == .reopenSource
            return CompareFrame(
                steps: steps(at: .copy, safeLine: string(.compareSafeMarked)), notice: news,
                primary: isSourceGone
                    ? nil : CompareButton(title: string(.compareFailedAgain), action: .save, isEnabled: model.canSave),
                back: CompareButton(title: string(.compareSavedBack), action: .back), extra: [report])
        }
    }

    private static func key(_ need: CompareModel.Need) -> UIKey {
        switch need {
        case .both: .compareNeedBoth
        case .old: .compareNeedOld
        case .new: .compareNeedNew
        case .anotherFile: .compareNeedAnother
        case .replacement: .compareNeedReplace
        }
    }

    private func steps(at step: SimpleStep, isDone: Bool = false, safeLine: String) -> SimpleChromeModel {
        let steps: [SimpleStep] = [.book, .found, .copy]
        return SimpleChromeModel(
            steps: steps, current: step, isDone: isDone,
            spokenStep: string(
                .simpleStepSpoken, .integer(Int64((steps.firstIndex(of: step) ?? 0) + 1)), .integer(Int64(steps.count)),
                .literal(string(Self.titles[step] ?? step.title))),
            safeLine: safeLine, notice: nil, primary: nil, back: nil)
    }

    // MARK: What is said aloud

    func words(_ notice: CompareNotice) -> String {
        switch notice {
        case .folder: string(.compareNoticeFolder)
        case .notAFile: string(.compareNoticeNotAFile)
        case .firstTwo: string(.compareNoticeFirstTwo)
        case .bothTaken: string(.compareNoticeBothTaken)
        case .otherBooks: string(.compareNoticeAnother)
        case .waitForWrite: string(.compareNoticeWait)
        case .fileWaits(let name): string(.compareNoticeFileWaits, literal(name))
        case .reportSaved(let name): string(.compareReportSaved, literal(name))
        case .failure(let words): words
        }
    }

    func swapped(_ old: String, _ new: String) -> String { string(.compareSwapped, literal(old), literal(new)) }

    func news(_ words: CompareWords) -> String {
        ([words.title, words.summary].compactMap(\.self) + words.cautions).joined(separator: ". ")
    }

    func news(_ refusals: [CompareSide: CompareRefusal]) -> String {
        [CompareSide.old, .new].compactMap { side in
            refusals[side].map {
                string(
                    .compareRefusedSpoken, .literal(string(side == .old ? .compareOld : .compareNew)),
                    .literal(string(Self.key($0))))
            }
        }.joined(separator: " ")
    }

    func news(_ phase: CompareModel.Phase) -> String {
        switch phase {
        case .saved(let saved): [string(.compareSavedTitle), saved.url.lastPathComponent].joined(separator: ". ")
        case .stopped(let error):
            { [$0.title, $0.reason].joined(separator: ". ") }(stopped(error))
        case .choosing, .comparing, .compared, .writing: ""
        }
    }
}
