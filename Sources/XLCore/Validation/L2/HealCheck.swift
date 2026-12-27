import Crypto
import Foundation
import XLPackage

/// Two exports of one open workbook, compared (design 9.1, section 5). Excel writes a file anew: numbers of formats
/// and of texts, the list of names, the time of saving are others even if nobody touched the workbook, so neither
/// `xlopt validate` nor the check of our own copies fits. Compared is what the workbook says.
///
/// Both files must come from one and the same Excel: the markup of cells, texts and rules is compared as it is written.
/// A difference in spelling alone is a difference here, never the other way round.
public enum HealCheck {
    /// - Parameters:
    ///   - before, after: opened by `preflight`.
    ///   - ticked: what the person agreed to. The comparison does not look at it until it knows what went.
    public static func compare(
        before: PreflightResult, after: PreflightResult, ticked: HealRemoval
    ) async throws(CancellationError) -> HealReport {
        let run = HealRun(ticked)
        do throws(HealFailure) {
            guard let old = HealBook(before, side: .source) else {
                throw HealFailure(before.format.mainPart ?? .contentTypes, .source, .unclear)
            }
            guard let new = HealBook(after, side: .copy) else {
                throw HealFailure(after.format.mainPart ?? .contentTypes, .copy, .unclear)
            }
            try await run.compare(old, new)
        } catch {
            run.fail(error)
        }
        if Task.isCancelled { throw CancellationError() }
        return run.report()
    }
}

/// Rows or columns next to each other are one place.
private struct HealRuns {
    private(set) var ranges: [ClosedRange<Int>] = []

    mutating func add(_ number: Int) {
        if let last = ranges.last, last.upperBound + 1 == number {
            ranges[ranges.count - 1] = last.lowerBound...number
        } else {
            ranges.append(number...number)
        }
    }
}

private final class HealRun {
    private let ticked: HealRemoval
    private var differences: [HealDifference] = []
    private var differenceCount = 0
    private var unreadable: Set<BookUnreadablePart> = []
    private var removed = HealReport.Counts()
    private var kept = HealReport.Counts()
    private var keptItems = HealRemoval()
    private var unknown = HealReport.Counts()
    private var unknownItems = HealRemoval()
    private var changes: [HealChange] = []
    private var changesPart: [Int32: PartName] = [:]
    private var recalculated: [HealRecalculated] = []
    private var recalculatedCount = 0
    private var changedCharts: [PartName] = []
    private var recalculatedCharts = 0
    private var builtInStyles = 0
    private var emptyLinks = 0
    private var links = HealLinkChanges([], [])
    private var workbook: HealWorkbook?

    /// Sorted for the report; only so many are worth the memory.
    private static let storeLimit = 20_000
    /// Rows whose cells are looked at one by one to say what is different.
    private static let detailedRows = 200
    private static let changeLimit = 1_000_000

    init(_ ticked: HealRemoval) { self.ticked = ticked }

    func fail(_ failure: HealFailure) {
        unreadable.insert(BookUnreadablePart(part: failure.part, side: failure.side, reason: failure.reason))
    }

    private func differs(
        _ kind: HealDifference.Kind, _ part: PartName, sheet: String? = nil, place: String? = nil, name: String? = nil
    ) {
        differenceCount += 1
        guard differences.count < Self.storeLimit else { return }
        differences.append(HealDifference(kind, part, sheet: sheet, place: place, name: name))
    }

    func report() -> HealReport {
        let kinds = Dictionary(
            HealDifference.Kind.allCases.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        // a kind of difference that is rare must not be hidden by thousands of another one: the first of each kind first
        var seen: [HealDifference.Kind: Int] = [:]
        let ranked = differences.enumerated().map { index, difference in
            seen[difference.kind, default: 0] += 1
            return (difference, seen[difference.kind] ?? 0, kinds[difference.kind] ?? 0, index)
        }
        let shown = ranked.sorted { ($0.1, $0.2, $0.3) < ($1.1, $1.2, $1.3) }.prefix(HealReport.listLimit)
            .sorted { ($0.2, $0.3) < ($1.2, $1.3) }.map(\.0)
        let outcome: HealOutcome =
            differenceCount > 0
            ? .different
            : !unreadable.isEmpty ? .unreadable : recalculatedCount + recalculatedCharts > 0 ? .recalculated : .same
        func cut(_ items: HealRemoval) -> HealRemoval {
            HealRemoval(
                names: Array(items.names.prefix(HealReport.listLimit)),
                styles: Array(items.styles.prefix(HealReport.listLimit)),
                rows: Array(items.rows.prefix(HealReport.listLimit)))
        }
        return HealReport(
            outcome: outcome, removed: removed, kept: kept, keptItems: cut(keptItems), unknown: unknown,
            unknownItems: cut(unknownItems), differences: shown, differenceCount: differenceCount,
            recalculated: Array(recalculated.prefix(HealReport.listLimit)), recalculatedCount: recalculatedCount,
            recalculatedCharts: recalculatedCharts, builtInStyles: builtInStyles, emptyLinks: emptyLinks,
            unreadable: Array(unreadable.sorted().prefix(HealReport.listLimit)), unreadableCount: unreadable.count)
    }

    // MARK: the whole

    func compare(_ old: HealBook, _ new: HealBook) async throws(HealFailure) {
        try old.readRoles()
        try new.readRoles()
        guard old.workbook.asciiLowercased == new.workbook.asciiLowercased else {
            differs(.partRemoved, old.workbook)
            return
        }
        let numbers = HealNumbers()
        links = HealLinkChanges(try old.readExternals(numbers), try new.readExternals(numbers))
        let before = try HealWorkbook(old, numbers, links.old)
        let after = try HealWorkbook(new, numbers, links.new)
        workbook = before
        let gone = compareWorkbooks(old, before, after)
        compareParts(old, new)

        // without formats and texts no cell can be judged
        let (oldStyles, newStyles) = (try styles(of: old, numbers), try styles(of: new, numbers))
        let (oldStrings, newStrings) = (try strings(of: old), try strings(of: new))
        var used = Set<Int>()
        for part in old.package.index.parts where old.role(of: part) == .sheet {
            guard !Task.isCancelled else { return }
            guard let twin = new.name(of: part), new.role(of: twin) == .sheet else { continue }
            let pair = HealSheetPair(
                old: (old, part, oldStyles, oldStrings, links.old),
                new: (new, twin, newStyles, newStrings, links.new), numbers: numbers)
            do throws(HealFailure) {
                used.formUnion(try compareSheets(pair))
            } catch {
                fail(error)
            }
        }
        for sheet in Set(ticked.rows.map(\.sheet)) where !before.sheets.contains(where: { $0.title == sheet }) {
            for rows in ticked.rows where rows.sheet == sheet {
                unknown.rows += HealTickedRows([rows]).count
                unknownItems.rows.append(rows)
            }
        }
        try explainChanges(old, before)
        let goneStyles = compareStyles(old, oldStyles, newStyles, used)
        compareExternals(old, new, before, gone)
        guard !Task.isCancelled else { return }
        await findStyles(goneStyles, in: old)
        guard !Task.isCancelled else { return }
        findNames(gone, old, new, before)
    }

    private func styles(of book: HealBook, _ numbers: HealNumbers) throws(HealFailure) -> HealStyles {
        guard let part = book.styles else { return HealStyles(none: numbers) }
        return try HealStyles(part, in: book, numbers)
    }

    private func strings(of book: HealBook) throws(HealFailure) -> [HealDigest] {
        guard let part = book.strings else { return [] }
        return try HealStrings.read(part, in: book)
    }

    // MARK: names and the workbook

    private func compareWorkbooks(
        _ old: HealBook, _ before: HealWorkbook, _ after: HealWorkbook
    ) -> [HealWorkbook.Name] {
        let part = old.workbook
        if before.sheetList != after.sheetList { differs(.sheetList, part) }
        for name in Self.differing(before.others, after.others) { differs(.workbookOther, part, name: name) }

        let found = HealNameChanges(before, after)
        var wanted: [String: HealRemoval.Name] = [:]
        for name in ticked.names { wanted[HealWorkbook.key(name.name, name.sheet)] = name }
        func take(_ name: HealWorkbook.Name) -> HealRemoval.Name? {
            for spelling in name.spellings {
                if let found = wanted.removeValue(forKey: HealWorkbook.key(spelling, name.sheet)) { return found }
            }
            return nil
        }
        for name in found.removed {
            // no list may have the areas for the printer
            if take(name) != nil, !name.isBuiltIn {
                removed.names += 1
            } else {
                differs(.nameRemoved, part, sheet: name.sheet, name: name.name)
            }
        }
        for name in found.added { differs(.nameAdded, part, sheet: name.sheet, name: name.name) }
        for name in found.changed { differs(.nameChanged, part, sheet: name.sheet, name: name.name) }
        for name in before.names {
            guard let left = take(name) else { continue }
            kept.names += 1
            keptItems.names.append(left)
        }
        unknown.names = wanted.count
        unknownItems.names = wanted.values.sorted { ($0.name, $0.sheet ?? "") < ($1.name, $1.sheet ?? "") }
        return found.removed
    }

    /// After everything else has been read: only then it is known what uses a link.
    private func compareExternals(
        _ old: HealBook, _ new: HealBook, _ before: HealWorkbook, _ gone: [HealWorkbook.Name]
    ) {
        for link in links.added { differs(.externalLink, link.part, name: link.target) }
        for (link, twin) in links.changed {
            do throws(HealFailure) {
                guard try old.meaning(of: link) != new.meaning(of: twin) else { continue }
                differs(.externalLink, link.part, name: link.target)
            } catch {
                fail(error)
            }
        }
        let positions = Set(gone.map(\.position))
        var used = links.old.used
        for name in before.names where !positions.contains(name.position) { used.formUnion(name.links) }
        let emptied = gone.reduce(into: Set<Int>()) { $0.formUnion($1.links) }
        for (number, link) in links.gone.sorted(by: { $0.key < $1.key }) {
            if emptied.contains(number), !used.contains(number) {
                emptyLinks += 1
            } else {
                differs(.externalLink, link.part, name: link.target)
            }
        }
    }

    private static func differing(
        _ old: [(name: String, content: UInt32)], _ new: [(name: String, content: UInt32)]
    ) -> [String] {
        func lists(_ items: [(name: String, content: UInt32)]) -> [String: [UInt32]] {
            Dictionary(grouping: items, by: \.name).mapValues { $0.map(\.content) }
        }
        let (old, new) = (lists(old), lists(new))
        return Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }.sorted()
    }

    /// Whether anything left says a name that went (NAME-001 §2; design 4.2, section 7).
    private func findNames(_ gone: [HealWorkbook.Name], _ old: HealBook, _ new: HealBook, _ before: HealWorkbook) {
        guard !gone.isEmpty else { return }
        let part = old.workbook
        let texts = gone.flatMap { name in name.spellings.map { (RemovedNames.hash(of: $0), name) } }
        let byHash = Dictionary(texts, uniquingKeysWith: { first, _ in first })
        let positions = Set(gone.map(\.position))
        let macroSheets = ReservedNames.macroSheets(old.context)
        let mentions = CopyMentions(
            source: old.fresh, copy: new.fresh, workbook: part, graph: new.graph, limits: old.limits)
        let kinds: RemovedNameKinds
        let names: RemovedNames
        var calls: L2Calls
        do throws(SheetFormError) {
            kinds = try RemovedNameKinds.read(
                positions, mentions.open(part, in: mentions.source), macroSheets: macroSheets, limits: old.limits)
            let left = try NameCallers.read(
                { () throws(SheetFormError) in try mentions.open(part, in: mentions.copy) }, macroSheets: macroSheets,
                limits: old.limits)
            names = RemovedNames(byHash.keys, callers: left.callers)
            calls = left.own
        } catch {
            return fail(HealFailure(part, nil, .unclear))
        }
        for name in gone where kinds.reserved.contains(name.position) && !name.isBuiltIn {
            differs(.nameInUse, part, sheet: name.sheet, name: name.name)
        }

        var hidden = Set<PartName>()
        func note(_ found: RemovedNames.Found, _ place: PartName) {
            for hash in found.hashes {
                differs(.nameInUse, place, sheet: before.title(of: place), name: byHash[hash]?.name)
            }
            calls.formUnion(found.calls)
            // a computed address may lead to any of them, or to none
            if kinds.areReached(by: found.calls) { hidden.insert(place) }
        }
        if kinds.areReached(by: calls) { hidden.insert(part) }
        let parts = new.package.index.parts
        for place in parts where new.role(of: place) != .passing {
            guard !Task.isCancelled else { return }
            do throws(SheetFormError) {
                switch try mentions.read(
                    place, names: names, targets: nil, positions: positions, limit: HealReport.listLimit)
                {
                case .read(let found, _): note(found, place)
                case .unreadable(let sourceReads):
                    if sourceReads || kinds.hasLive { fail(HealFailure(place, .copy, .macros)) }
                }
            } catch {
                fail(HealFailure(place, .copy, .unclear))
            }
        }
        if calls.contains(.address) {
            for place in parts where mentions.content(of: place) == .formulas {
                guard !Task.isCancelled else { return }
                do throws(SheetFormError) {
                    note(try mentions.readCells(place, names: names, limit: HealReport.listLimit), place)
                } catch {
                    fail(HealFailure(place, .copy, .unclear))
                }
            }
        }
        for place in hidden { fail(HealFailure(place, .copy, .unclear)) }
    }

    // MARK: styles

    private func compareStyles(
        _ book: HealBook, _ old: HealStyles, _ new: HealStyles, _ used: Set<Int>
    ) -> [HealStyles.Style] {
        let part = book.styles ?? book.workbook
        let found = HealStyleChanges(old, new)
        var wanted: [String: String] = [:]
        for style in ticked.styles { wanted[L2Fold.of(style)] = style }
        func take(_ style: HealStyles.Style) -> String? {
            for spelling in style.spellings {
                if let found = wanted.removeValue(forKey: L2Fold.of(spelling)) { return found }
            }
            return nil
        }
        let usedSamples = Set(used.map { old.samples[$0] })
        for style in found.removed {
            let isTicked = take(style) != nil
            let isUsed = usedSamples.contains(style.sample)
            if isUsed { differs(.styleInUse, part, name: style.name) }
            if isTicked, !style.isBuiltIn {
                removed.styles += 1
            } else if style.isBuiltIn, !style.isCustomized, !isUsed, !isTicked {
                // Excel has it all the same
                builtInStyles += 1
            } else {
                differs(.styleRemoved, part, name: style.name)
            }
        }
        let samplesOfFormats = new.samplesOfFormats
        for style in found.added {
            if style.isBuiltIn, !style.isCustomized, !samplesOfFormats.contains(style.sample) {
                builtInStyles += 1
            } else {
                differs(.styleAdded, part, name: style.name)
            }
        }
        for style in found.changed { differs(.styleChanged, part, name: style.name) }
        for name in found.others { differs(.styleSheet, part, name: name) }
        for style in old.styles {
            guard let left = take(style) else { continue }
            kept.styles += 1
            keptItems.styles.append(left)
        }
        unknown.styles = wanted.count
        unknownItems.styles = wanted.values.sorted()
        return found.removed.filter { !$0.isBuiltIn }
    }

    /// Tables, macros and whatever else may name a style, in the workbook as it was.
    private func findStyles(_ gone: [HealStyles.Style], in book: HealBook) async {
        guard !gone.isEmpty else { return }
        func search(_ styles: [HealStyles.Style]) async -> L2StyleMentions.Answer? {
            let removal = L2StyleRemoval(gone: styles.flatMap(\.spellings))
            let mentions = L2StyleMentions(book.package, contentTypes: book.graph.contentTypes, limits: book.limits)
            do throws(L2Error) {
                return try await mentions.search(for: removal)
            } catch {
                return nil
            }
        }
        guard let answer = await search(gone) else { return }
        for part in answer.unreadable { fail(HealFailure(part, .source, .unclear)) }
        guard answer.isUsed else { return }
        // which one: by halves, for each question reads the whole workbook
        var suspects = gone
        while suspects.count > 1, !Task.isCancelled {
            let half = Array(suspects.prefix(suspects.count / 2))
            suspects = await search(half)?.isUsed == true ? half : Array(suspects.dropFirst(half.count))
        }
        differs(.styleInUse, book.styles ?? book.workbook, name: suspects.first?.name)
    }

    // MARK: parts

    private func compareParts(_ old: HealBook, _ new: HealBook) {
        let oldParts = old.package.index.parts
        var pairs: [(old: PartName, new: PartName)] = []
        for part in oldParts where part.relationshipsSource == nil && part != .contentTypes {
            if let twin = new.name(of: part) {
                pairs.append((part, twin))
            } else if ![.passing, .link].contains(old.role(of: part)) {
                differs(.partRemoved, part, sheet: workbook?.title(of: part))
            }
        }
        for part in new.package.index.parts
        where part.relationshipsSource == nil && part != .contentTypes && old.name(of: part) == nil
            && ![.passing, .link].contains(new.role(of: part))
        {
            differs(.partAdded, part)
        }
        for (part, twin) in pairs {
            guard !Task.isCancelled else { return }
            let (role, other) = (old.role(of: part), new.role(of: twin))
            if role == other, role == .passing || role == .link { continue }
            if old.contentType(of: part) != new.contentType(of: twin) {
                differs(.contentType, part, sheet: workbook?.title(of: part))
            }
            guard role == other else {
                differs(.partChanged, part, sheet: workbook?.title(of: part))
                continue
            }
            guard role == .other else { continue }
            do throws(HealFailure) {
                let (own, others) = (try old.digest(of: part), try new.digest(of: twin))
                if links.old.isShifted, own.hasLinks || others.hasLinks {
                    // the same letters may lead to another workbook, and others to the same one
                    try compareLinked(part, old, twin, new)
                } else if own.sum != others.sum {
                    try compareChanged(part, old, twin, new)
                }
            } catch {
                fail(error)
            }
        }
        compareLinks(pairs.map(\.old), old, new)
    }

    /// Other bytes: a chart keeps the numbers of its cells, a chart sheet the way it is shown.
    private func compareChanged(
        _ part: PartName, _ old: HealBook, _ twin: PartName, _ new: HealBook
    ) throws(HealFailure) {
        let sheet = workbook?.title(of: part)
        guard let root = try old.root(of: part) else { return differs(.partChanged, part, sheet: sheet) }
        let isChart = root.local == "chartSpace" && Self.chartNamespaces.contains(root.uri)
        let isSheet = HealBook.mainNamespaces.contains(root.uri) && ["chartsheet", "dialogsheet"].contains(root.local)
        guard isChart || isSheet else { return differs(.partChanged, part, sheet: sheet) }
        var canonical =
            isSheet
            ? HealSheetReader.view
            : HealCanonical(skipsElement: { uri, local in
                Self.chartNamespaces.contains(uri)
                    && ["numCache", "strCache", "multiLvlStrCache", "lvl"].contains(local)
            })
        func said(_ part: PartName, _ book: HealBook) throws(HealFailure) -> [UInt8] {
            canonical.links = book.side == .source ? links.old : links.new
            let tree = try book.tree(of: part)
            guard let bytes = canonical.bytes(of: 0, in: tree) else { throw book.failure(part, .unclear) }
            return bytes
        }
        guard try said(part, old) == said(twin, new) else { return differs(.partChanged, part, sheet: sheet) }
        if isChart { changedCharts.append(part) }
    }

    private func compareLinked(
        _ part: PartName, _ old: HealBook, _ twin: PartName, _ new: HealBook
    ) throws(HealFailure) {
        // not markup: nobody knows what `[1]` is there, and Excel does not write such bytes anew
        guard try old.root(of: part) != nil else {
            if try old.digest(of: part).sum != new.digest(of: twin).sum { differs(.partChanged, part) }
            return
        }
        let trees = (try old.tree(of: part), try new.tree(of: twin))
        guard let own = HealCanonical(links: links.old).bytes(of: 0, in: trees.0),
            let others = HealCanonical(links: links.new).bytes(of: 0, in: trees.1)
        else { throw old.failure(part, .unclear) }
        if own != others { try compareChanged(part, old, twin, new) }
    }

    private static let chartNamespaces: Set<String> = [
        "http://schemas.openxmlformats.org/drawingml/2006/chart", "http://purl.oclc.org/ooxml/drawingml/chart",
        "http://schemas.microsoft.com/office/drawing/2014/chartex",
    ]

    /// The lists of parts in both workbooks; a list of a part that came or went is one difference with it.
    private func compareLinks(_ parts: [PartName], _ old: HealBook, _ new: HealBook) {
        for owner in [nil] + parts.map(Optional.some) {
            if let owner, [.passing, .link].contains(old.role(of: owner)) { continue }
            let rels = owner?.relationshipsPart ?? .rootRelationships
            func read(_ book: HealBook) throws(HealFailure) -> [HealLink: Int] {
                guard let own = book.name(of: rels) else { return [:] }
                var links: [HealLink: Int] = [:]
                for link in try book.links(in: own, from: owner) {
                    if let part = link.part {
                        let roles = [old.role(of: part), new.role(of: part)].compactMap { $0 }
                        if !roles.isEmpty, roles.allSatisfy({ $0 == .passing || $0 == .link }) { continue }
                    }
                    // `workbook.xml` has been read by what its numbers lead to
                    // and nothing names a line of the list of the package
                    let isNamed = owner.map { book.role(of: $0) != .workbook } ?? false
                    links[isNamed ? link : link.withoutID, default: 0] += 1
                }
                return links
            }
            do throws(HealFailure) {
                if try read(old) != read(new) {
                    differs(.relationship, rels, sheet: owner.flatMap { workbook?.title(of: $0) })
                }
            } catch {
                fail(error)
            }
        }
        // lists of parts that are not there
        func lost(_ book: HealBook) -> Set<String> {
            Set(
                book.package.index.parts.compactMap { part in
                    guard case .part(let owner) = part.relationshipsSource, book.name(of: owner) == nil else {
                        return nil
                    }
                    return part.asciiLowercased
                })
        }
        for part in lost(old).symmetricDifference(lost(new)).sorted() {
            differs(.relationship, PartName(rawValue: part))
        }
    }

    // MARK: sheets

    /// Returns the formats the sheet had in use.
    private func compareSheets(_ pair: HealSheetPair) throws(HealFailure) -> Set<Int> {
        let part = pair.old.part
        let title = workbook?.title(of: part)
        let rows = HealTickedRows(ticked.rows.filter { title != nil && $0.sheet == title })
        var found = HealRowFindings()
        var before: [HealRow] = []
        let oldForm = try pair.read(.old, .rows { before.append($0) })
        var next = 0
        let newForm = try pair.read(
            .new,
            .rows { row in
                while next < before.count, before[next].number < row.number {
                    found.compare(before[next], HealRow(), before[next].number, rows)
                    next += 1
                }
                if next < before.count, before[next].number == row.number {
                    found.compare(before[next], row, row.number, rows)
                    next += 1
                } else {
                    found.compare(HealRow(), row, row.number, rows)
                }
            })
        while next < before.count {
            found.compare(before[next], HealRow(), before[next].number, rows)
            next += 1
        }
        before = []

        func say(_ kind: HealDifference.Kind, _ runs: HealRuns) {
            for run in runs.ranges { differs(kind, part, sheet: title, place: "\(run.lowerBound):\(run.upperBound)") }
        }
        say(.emptyLook, found.looks)
        say(.emptyCells, found.empties)
        say(.rowHeight, found.heights)
        say(.rowFormat, found.formats)
        say(.rowOther, found.others)
        removed.rows += found.removed
        if let title {
            for run in found.kept.ranges {
                kept.rows += run.count
                keptItems.rows.append(.init(sheet: title, first: run.lowerBound, last: run.upperBound))
            }
            unknown.rows += rows.count - found.known
            if found.known == 0 { unknownItems.rows += ticked.rows.filter { $0.sheet == title } }
        }

        if let place = Self.differingColumns(oldForm.columns, newForm.columns) {
            differs(.column, part, sheet: title, place: place)
        }
        for name in Self.differing(oldForm.others, newForm.others) {
            differs(.sheetOther, part, sheet: title, name: name)
        }
        compareFormatting(oldForm, newForm, part, title)
        try compareCells(pair, found, title)
        return Set(oldForm.usedFormats.indices.filter { oldForm.usedFormats[$0] })
    }

    private func compareFormatting(_ old: HealSheetForm, _ new: HealSheetForm, _ part: PartName, _ title: String?) {
        guard old.formatting.map(\.content) != new.formatting.map(\.content) else { return }
        var left: [UInt32: Int] = [:]
        for block in old.formatting { left[block.content, default: 0] += 1 }
        var places: [String] = []
        for block in new.formatting {
            if let count = left[block.content], count > 0 {
                left[block.content] = count - 1
            } else {
                places.append(block.sqref)
            }
        }
        for block in old.formatting {
            guard let count = left[block.content], count > 0 else { continue }
            left[block.content] = count - 1
            if !places.contains(block.sqref) { places.append(block.sqref) }
        }
        // the same blocks in another order: which rule comes first may have changed
        for place in places.isEmpty ? [nil] : places.map(Optional.some) {
            differs(.conditionalFormatting, part, sheet: title, place: place)
        }
    }

    private static func differingColumns(_ old: [HealColumns], _ new: [HealColumns]) -> String? {
        func content(_ list: [HealColumns], _ column: Int) -> UInt32 {
            list.first { $0.first <= column && column <= $0.last }?.content ?? 0
        }
        // a value changes only where a stretch begins or ends
        let edges = Set((old + new).flatMap { [$0.first, $0.last + 1] }).sorted()
        let differing = edges.indices.filter { content(old, edges[$0]) != content(new, edges[$0]) }
        guard let first = differing.first, let last = differing.last else { return nil }
        let end = last + 1 < edges.count ? edges[last + 1] - 1 : XMLCellAddress.maxColumn
        return letters(edges[first]) + ":" + letters(end)
    }

    fileprivate static func letters(_ column: Int) -> String {
        var (column, text) = (column, "")
        while column > 0 {
            text = String(UnicodeScalar(UInt8(65 + (column - 1) % 26))) + text
            column = (column - 1) / 26
        }
        return text
    }

    /// The rows with another content once more, cell by cell.
    private func compareCells(_ pair: HealSheetPair, _ found: HealRowFindings, _ title: String?) throws(HealFailure) {
        let part = pair.old.part
        let detailed = found.fixed.prefix(Self.detailedRows)
        var runs = HealRuns()
        for row in found.fixed.dropFirst(Self.detailedRows) { runs.add(Int(row)) }
        for run in runs.ranges { differs(.cells, part, sheet: title, place: "\(run.lowerBound):\(run.upperBound)") }
        let rows = (detailed + found.computed).sorted()
        guard !rows.isEmpty else { return }

        var before: [HealCell] = []
        var isTooMuch = false
        _ = try pair.read(
            .old,
            .cells(of: rows, nil) { cell in
                if before.count < Self.changeLimit { before.append(cell) } else { isTooMuch = true }
            })
        guard !isTooMuch else { throw HealFailure(part, nil, .limit) }

        let index = workbook?.sheets.firstIndex { $0.part?.asciiLowercased == part.asciiLowercased } ?? -1
        changesPart[Int32(index)] = part
        var cells: [HealDifference.Kind: [(row: Int32, column: Int32)]] = [:]
        var said = Set<Int32>()
        func note(_ kind: HealDifference.Kind, _ cell: HealCell) {
            cells[kind, default: []].append((cell.row, cell.column))
            said.insert(cell.row)
        }
        var next = 0
        _ = try pair.read(
            .new,
            .cells(of: rows, formulas) { cell in
                while next < before.count, (before[next].row, before[next].column) < (cell.row, cell.column) {
                    note(before[next].formula == nil ? .value : .formula, before[next])
                    next += 1
                }
                guard next < before.count, before[next].row == cell.row, before[next].column == cell.column else {
                    return note(cell.formula == nil ? .value : .formula, cell)
                }
                let old = before[next]
                next += 1
                if old.format != cell.format { note(.format, cell) }
                if old.formula != cell.formula {
                    note(.formula, cell)
                } else if old.value != cell.value {
                    if let source = cell.source, self.changes.count < Self.changeLimit {
                        self.changes.append(
                            HealChange(sheet: Int32(index), row: cell.row, column: cell.column, source: source))
                    } else {
                        note(cell.source == nil ? .value : .result, cell)
                    }
                }
            })
        while next < before.count {
            note(before[next].formula == nil ? .value : .formula, before[next])
            next += 1
        }
        // both passes read alike; if they ever do not, the row is still another one
        for row in detailed where !said.contains(row) {
            differs(.cells, part, sheet: title, place: "\(row):\(row)")
        }
        for (kind, places) in cells {
            for place in Self.places(places) { differs(kind, part, sheet: title, place: place) }
        }
    }

    private let formulas = HealFormulaTexts()

    /// Cells side by side are one place, and so are the same columns in rows below one another.
    private static func places(_ cells: [(row: Int32, column: Int32)]) -> [String] {
        var areas: [(first: (row: Int32, column: Int32), last: (row: Int32, column: Int32))] = []
        // areas that end in the row before, by their first column
        var open: [Int32: Int] = [:]
        let sorted = cells.sorted { ($0.row, $0.column) < ($1.row, $1.column) }
        var index = 0
        while index < sorted.count {
            let first = sorted[index]
            while index + 1 < sorted.count, sorted[index + 1].row == first.row,
                sorted[index + 1].column == sorted[index].column + 1
            { index += 1 }
            let last = sorted[index]
            index += 1
            if let above = open[first.column], areas[above].last.row + 1 == first.row,
                areas[above].last.column == last.column
            {
                areas[above].last.row = last.row
            } else {
                open[first.column] = areas.count
                areas.append((first, last))
            }
        }
        return areas.map { area in
            let start = letters(Int(area.first.column)) + String(area.first.row)
            return area.first == area.last
                ? start : start + ":" + letters(Int(area.last.column)) + String(area.last.row)
        }
    }

    // MARK: other values of the same formulas

    private func explainChanges(_ old: HealBook, _ before: HealWorkbook) throws(HealFailure) {
        guard !changes.isEmpty || !changedCharts.isEmpty else { return }
        var causes = HealCauses(before, tables: tables(old, before))
        let answers = causes.explain(changes, formulas)
        var cells: [Int32: [HealCauses.Answer: [(row: Int32, column: Int32)]]] = [:]
        for (change, answer) in zip(changes, answers) {
            cells[change.sheet, default: [:]][answer, default: []].append((change.row, change.column))
        }
        for sheet in cells.keys.sorted() {
            let title = sheet < 0 ? nil : before.sheets[Int(sheet)].title
            let part = changesPart[sheet] ?? old.workbook
            for place in Self.places(cells[sheet]?[.unexplained] ?? []) {
                differs(.result, part, sheet: title, place: place)
            }
            if cells[sheet]?[.undecided] != nil { fail(HealFailure(part, nil, .limit)) }
            let explained = cells[sheet]?[.explained] ?? []
            recalculatedCount += explained.count
            recalculated += Self.places(explained).map { HealRecalculated(sheet: title, place: $0) }
        }
        // a chart shows what its cells have; without a cell that changed for a reason nothing excuses it
        if recalculatedCount > 0 {
            recalculatedCharts = changedCharts.count
        } else {
            for part in changedCharts { differs(.partChanged, part) }
        }
    }

    private func tables(_ book: HealBook, _ workbook: HealWorkbook) -> [HealCauses.Table] {
        var tables: [HealCauses.Table] = []
        for (index, sheet) in workbook.sheets.enumerated() {
            guard let part = sheet.part, let links = try? book.links(of: part) else { continue }
            for link in links where link.type.hasSuffix("/table") {
                // one that cannot be read explains nothing
                guard let part = link.part, let tree = try? book.tree(of: part),
                    let area = tree.attribute(0, "ref").flatMap({ L2Reference.areas(Array($0.utf8)) })?.first
                else { continue }
                for name in ["name", "displayName"] {
                    guard let name = tree.attribute(0, name) else { continue }
                    tables.append(HealCauses.Table(name: L2Fold.of(name), sheet: index, area: area))
                }
            }
        }
        return tables
    }
}

/// One sheet in both exports.
private struct HealSheetPair {
    typealias Side = (
        book: HealBook, part: PartName, styles: HealStyles, strings: [HealDigest],
        links: HealLinkNumbers
    )
    enum Which { case old, new }

    let old, new: Side
    let numbers: HealNumbers

    func read(_ which: Which, _ job: HealSheetReader.Job) throws(HealFailure) -> HealSheetForm {
        let side = which == .old ? old : new
        let reader = HealSheetReader(
            job, styles: side.styles, strings: side.strings, numbers: numbers, links: side.links)
        let source = try side.book.open(side.part)
        do throws(PartReadError) {
            try reader.read(source, limits: side.book.limits)
        } catch {
            throw HealFailure(side.part, side.book.side, error)
        }
        return reader.form
    }
}

/// The rows of one sheet the person ticked.
private struct HealTickedRows {
    private var ranges: [ClosedRange<Int>] = []
    private(set) var count = 0

    init(_ rows: [HealRemoval.Rows]) {
        let sheet = 1...XMLCellAddress.maxRow
        let valid = rows.filter { $0.first <= $0.last && sheet.overlaps($0.first...$0.last) }
            .map { ($0.first...$0.last).clamped(to: sheet) }
        for range in valid.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = ranges.last, range.lowerBound <= last.upperBound + 1 {
                ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                ranges.append(range)
            }
        }
        count = ranges.reduce(0) { $0 + $1.count }
    }

    func contains(_ row: Int) -> Bool {
        var (low, high) = (0, ranges.count)
        while low < high {
            let middle = (low + high) / 2
            if ranges[middle].upperBound < row { low = middle + 1 } else { high = middle }
        }
        return low < ranges.count && ranges[low].contains(row)
    }
}

/// What the rows of one sheet say about each other.
private struct HealRowFindings {
    /// Rows to look at cell by cell: constants, formulas and formats; values of formulas alone.
    private(set) var fixed: [Int32] = []
    private(set) var computed: [Int32] = []
    private(set) var looks = HealRuns()
    private(set) var empties = HealRuns()
    private(set) var heights = HealRuns()
    private(set) var formats = HealRuns()
    private(set) var others = HealRuns()
    private(set) var kept = HealRuns()
    private(set) var removed = 0
    /// Ticked rows that had empty cells to lose.
    private(set) var known = 0

    mutating func compare(_ old: HealRow, _ new: HealRow, _ number: Int, _ ticked: HealTickedRows) {
        if old.fixed != new.fixed {
            fixed.append(Int32(number))
        } else if old.computed != new.computed {
            computed.append(Int32(number))
        }
        if old.height != new.height { heights.add(number) }
        if old.format != new.format { formats.add(number) }
        if old.other != new.other { others.add(number) }

        let isTicked = old.empty != 0 && ticked.contains(number)
        if isTicked { known += 1 }
        guard old.empty != new.empty else {
            if isTicked { kept.add(number) }
            // the same cells show something else: so do the row or the column under them, which is told there
            return
        }
        // a cell in a column with a format is cleared by the plain format, for no cell would mean that of the column
        let isCleared = new.empty == 0 || new.isPlain
        // the tick is for cells nobody sees
        if old.emptyLook != new.emptyLook || isCleared && old.isHeldUp { looks.add(number) }
        if isTicked, isCleared {
            removed += 1
        } else if old.emptyLook == new.emptyLook, !(isCleared && old.isHeldUp) {
            empties.add(number)
        }
    }
}
