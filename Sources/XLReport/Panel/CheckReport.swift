import XLCore

/// The answer to `check` (design 9.1, sections 3 and 5): what the comparison of the two exports has found, in words.
/// Nothing in it is taken from the request but what the things asked for are called.
public struct CheckReport: Encodable, Sendable {
    public static let schemaVersion = 1

    public let schema: Int
    public let result: CheckResult
    /// Whether the account below may be held against a list of what was done.
    public let account: Account
    /// Asked for and gone, as the check has counted; nil: not known, which is not zero.
    public let removed: HealCounts?
    /// Asked for and still there, item by item and all of it: the pane holds it against its journal. nil: the whole list
    /// is not known (`account`), and a part of it is not passed for one.
    public let notRemoved: HealTasks?
    /// The numbers of `notRemoved`, exact in any case; nil: not known.
    public let notRemovedCounts: HealCounts?
    /// Cells with the same formula and another value, each for a reason that was found.
    public let recalculated: Int64
    /// What should not be different, `HealReport.listLimit` at most.
    public let differences: [Place]
    public let moreDifferences: Int64
    /// Links to other workbooks Excel dropped with the last names that led there; nil: none.
    public let linksGone: Int64?

    public enum Account: String, Encodable, Sendable, CaseIterable {
        /// Everything asked for is in `removed` or in `notRemoved`, item by item.
        case exact
        /// The numbers are exact, but what stayed is not known by name.
        case numbers
        /// Something was not read, or was not there to begin with. Neither numbers nor lists.
        case unknown
    }
}

public enum CheckResult: String, Encodable, Sendable, CaseIterable {
    case asPlanned, recalculated
    /// Something asked for is still there, and nothing else is different.
    case partlyDone
    /// Whatever was or was not removed: something else is different.
    case different
    /// The two could not be compared to the end. Never to be shown as done.
    case failed
}

public struct HealCounts: Encodable, Sendable, Equatable {
    public let names, styles, rows: Int64

    init(_ counts: HealReport.Counts) {
        names = Int64(counts.names)
        styles = Int64(counts.styles)
        rows = Int64(counts.rows)
    }

    init(names: Int64, styles: Int64, rows: Int64) {
        self.names = names
        self.styles = styles
        self.rows = rows
    }

    init(_ tasks: HealTasks) {
        self.init(names: Int64(tasks.names.count), styles: Int64(tasks.styles.count), rows: tasks.rowCount)
    }

    static let zero = HealCounts(names: 0, styles: 0, rows: 0)

    static func + (left: Self, right: Self) -> Self {
        Self(names: left.names + right.names, styles: left.styles + right.styles, rows: left.rows + right.rows)
    }
}

extension CheckReport {
    /// - Parameter asked: the tasks of the request, whatever was done of them.
    public static func make(
        before: PreflightResult, after: PreflightResult, asked: HealTasks, language: ReportLanguage,
        progress: (@Sendable (HealProgress) -> Void)? = nil
    ) async throws(CancellationError) -> CheckReport {
        let ticked = HealRemoval(
            names: asked.names.map { .init($0.name, sheet: $0.sheet) }, styles: asked.styles,
            rows: asked.rows.map { .init(sheet: $0.sheet, first: $0.first, last: $0.last) })
        let found = try await HealCheck.compare(before: before, after: after, ticked: ticked, progress: progress)
        return CheckReport(found, asked: asked, sheets: after.context?.sheets, language: language)
    }

    init(_ found: HealReport, asked: HealTasks, sheets: SheetDirectory?, language: ReportLanguage) {
        let localizer = Localizer(language: language)
        let places = PanelPlaces(sheets, localizer)
        let shown = found.differences.prefix(HealReport.listLimit).map { Self.place($0, places, localizer) }
        // every thing asked for is on one side or the other, or nothing is known of any of them
        let (gone, kept) = (HealCounts(found.removed), HealCounts(found.kept))
        let isKnown =
            found.outcome != .unreadable && found.unreadableCount == 0 && HealCounts(found.unknown) == .zero
            && gone + kept == HealCounts(asked)
        let left = isKnown ? Self.left(found, asked) : nil

        schema = Self.schemaVersion
        result = Self.result(found, isKnown: isKnown)
        account = !isKnown ? .unknown : left == nil ? .numbers : .exact
        removed = isKnown ? gone : nil
        notRemoved = left
        notRemovedCounts = isKnown ? kept : nil
        recalculated = Int64(found.recalculatedCount)
        differences = shown
        moreDifferences = max(0, Int64(found.differenceCount) - Int64(shown.count))
        linksGone = found.emptyLinks > 0 ? Int64(found.emptyLinks) : nil
    }

    /// The word of `HealReport` is believed only when its numbers do not speak against it.
    private static func result(_ found: HealReport, isKnown: Bool) -> CheckResult {
        if found.differenceCount > 0 || !found.differences.isEmpty || found.outcome == .different { return .different }
        guard isKnown else { return .failed }
        let isAll = HealCounts(found.kept) == .zero
        switch found.outcome {
        case .same: return isAll ? .asPlanned : .partlyDone
        case .recalculated: return isAll ? .recalculated : .partlyDone
        case .different: return .different
        case .unreadable: return .failed
        }
    }

    /// nil when `HealReport` has cut its list short. A kind of which nothing went is known from the request itself.
    private static func left(_ found: HealReport, _ asked: HealTasks) -> HealTasks? {
        let items = found.keptItems
        let hidden = Set(asked.names.filter(\.isHidden).map { HealRemoval.Name($0.name, sheet: $0.sheet) })
        let names = items.names.map { NameTask(name: $0.name, sheet: $0.sheet, isHidden: hidden.contains($0)) }
        let rows = items.rows.map { RowsTask(sheet: $0.sheet, first: $0.first, last: $0.last) }
        let (kept, whole) = (HealCounts(found.kept), HealCounts(asked))
        let left = HealTasks(
            names: kept.names == whole.names ? asked.names : names,
            styles: kept.styles == whole.styles ? asked.styles : items.styles,
            rows: kept.rows == whole.rows ? asked.rows : rows)
        return HealCounts(left) == kept ? left : nil
    }

    // MARK: words

    static func place(_ difference: HealDifference, _ places: PanelPlaces, _ localizer: Localizer) -> Place {
        let key = "panel.difference.\(difference.kind.rawValue)"
        func words(_ key: String, _ name: String? = nil) -> Place {
            let text = localizer.string(key, name.map { [.literal($0)] } ?? [])
            return Place(text: text, sheet: nil, address: nil, visibility: nil)
        }
        switch difference.kind {
        case .value, .formula, .result, .format, .cells, .emptyLook, .emptyCells, .rowHeight, .rowFormat, .rowOther,
            .column, .conditionalFormatting, .sheetOther:
            guard let sheet = difference.sheet, !sheet.isEmpty else { return words("panel.differed.unnamed") }
            let address = difference.place.flatMap { PanelPlaces.isAddress($0) ? $0 : nil }
            let place = places.place(titled: sheet, address)
            // the place, then what is different there
            let text = localizer.string(
                "panel.difference.line", [.literal(place.text), .literal(localizer.string(key))])
            return Place(text: text, sheet: sheet, address: address, visibility: place.visibility)
        case .nameRemoved, .nameAdded, .nameChanged, .nameInUse, .styleRemoved, .styleAdded, .styleChanged,
            .styleInUse:
            guard let name = difference.name, !name.isEmpty else { return words("panel.differed.unnamed") }
            return words(key, name)
        case .externalLink:
            return words(
                key, difference.name.flatMap(PanelPlaces.bookName) ?? localizer.string("panel.link.unknown"))
        // `name` is an element of the file here: not for a person
        case .styleSheet, .sheetList, .workbookOther, .partRemoved, .partAdded, .partChanged, .contentType,
            .relationship:
            return words(key)
        }
    }
}
