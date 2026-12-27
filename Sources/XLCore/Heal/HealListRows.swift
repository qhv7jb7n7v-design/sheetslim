import XLPackage

/// The rows of a sheet that RANGE-001 leaves without a single cell and that Excel may clear whole.
///
/// `SheetCutter` applies the rule, exactly as it does for a copy, and says which bytes go; a second reading finds the
/// rows whose cells are all among them. A row that keeps a cell for its look, its height, a merge or a formula is never
/// here. Excel clears more than the cells a file has, so a row must also be free of what stands in it without one.
enum HealListRows {
    struct Found: Equatable {
        /// Ascending; neighbours are one range.
        var rows: [ClosedRange<Int>] = []
        /// Rows without a cell after the cut that must not be cleared whole.
        var leftOut = 0
        var isProtected = false
    }

    static func read(
        _ edit: SheetEdit, in part: PartName, of package: ZipPackage, limits: ReadLimits
    ) throws(HealListError) -> Found {
        try read(edit, in: part, limits: limits) { () throws(PartReadError) in try package.stream(part) }
    }

    /// `open` gives the sheet from its start; it is called twice.
    static func read<Source: ByteSource>(
        _ edit: SheetEdit, in part: PartName, limits: ReadLimits, open: () throws(PartReadError) -> Source
    ) throws(HealListError) -> Found {
        guard let basis = edit.basis, let cells = edit.cells else { throw .unsupportedPlan }
        let sources: (Source, Source)
        do throws(PartReadError) {
            sources = (try open(), try open())
        } catch {
            throw .unreadable(part)
        }
        let cut: SheetCut
        do throws(SheetCutError) {
            cut = try SheetCutter.locate(edit, in: sources.0, limits: limits)
        } catch {
            throw HealListError(error, part)
        }
        let pass = HealListRowsPass(basis, cuts: cut.patches.patches.filter { $0.kind == .element }.map(\.range))
        do throws(SpliceError) {
            _ = try XMLTagWalk.run(
                pass, over: sources.1, vocabulary: HealListRowsPass.vocabulary, tracked: HealListRowsPass.tracked,
                limits: limits)
        } catch {
            throw HealListError(.splice(error), part)
        }
        guard pass.cutCells == cells.expected.cells else { throw .countsDiffer(part) }
        return pass.found()
    }
}

private final class HealListRowsPass: XMLTagHandler {
    private static func main(_ name: String) -> XMLName { XMLName(.spreadsheetML, name) }
    private static func plain(_ name: String) -> XMLName { XMLName(nil, name) }
    static let tracked = ["row", "c"].map(main)
    static let vocabulary = XMLVocabulary(
        tracked + ["sheetData", "cols", "col"].map(main) + ["r", "s", "customFormat", "style"].map(plain)
            + [SheetProtection.element, SheetProtection.isOnName])

    private let row = vocabulary.id(of: main("row"))
    private let cell = vocabulary.id(of: main("c"))
    private let sheetData = vocabulary.id(of: main("sheetData"))
    private let columns = vocabulary.id(of: main("cols"))
    private let column = vocabulary.id(of: main("col"))
    private let number = vocabulary.id(of: plain("r"))
    private let rowStyle = vocabulary.id(of: plain("s"))
    private let customFormat = vocabulary.id(of: plain("customFormat"))
    private let columnStyle = vocabulary.id(of: plain("style"))

    private let protection = vocabulary.id(of: SheetProtection.element)
    private let isOnName = vocabulary.id(of: SheetProtection.isOnName)

    private enum Place { case outside, columns, data }
    private var place = Place.outside
    private let maxRow: Int
    /// By first row.
    private let areas: [CellArea]
    private var nextArea = 0
    /// The last row an area met so far reaches.
    private var areasEnd = 0
    /// Bytes that go, ascending.
    private let cuts: [Range<Int64>]
    private var nextCut = 0

    private(set) var cutCells: Int64 = 0
    /// A cleared cell would lose the style of its column.
    private var hasColumnStyles = false
    private var isProtected = false
    private var rows: [ClosedRange<Int>] = []
    private var emptied = 0

    private var current = 0
    private var rowCells = 0
    private var rowCutCells = 0
    private var rowIsPlain = true

    init(_ basis: SheetBasis, cuts: [Range<Int64>]) {
        maxRow = basis.boundary.maxRow
        areas = (basis.keep.map(\.area) + basis.merged).sorted()
        self.cuts = cuts
    }

    func found() -> HealListRows.Found {
        let kept = hasColumnStyles ? [] : rows
        return HealListRows.Found(
            rows: kept, leftOut: emptied - kept.reduce(0) { $0 + $1.count }, isProtected: isProtected)
    }

    func start(_ element: borrowing XMLStartElement, _ tag: XMLTagSpan, _ window: XMLTagWindow) -> XMLDirective {
        if let name = element.name, name == protection,
            SheetProtection.isOn(isOnName.flatMap { element.attribute($0) })
        {
            isProtected = true
        }
        switch element.depth {
        case 1:
            place = .outside
            guard let name = element.name else { break }
            if name == sheetData { place = .data }
            if name == columns { place = .columns }
        case 2 where place == .columns:
            if element.name != nil, element.name == column, isStyled(element, columnStyle) { hasColumnStyles = true }
        case 2 where place == .data: startRow(element)
        // something Excel may show there, or nobody knows
        case 3 where place == .data: if element.name == nil || element.name != cell { rowIsPlain = false }
        default: break
        }
        return .proceed
    }

    func end(_ name: XMLNameID?, _ element: XMLElementSpan, _ window: XMLTagWindow) -> XMLDirective {
        guard place == .data else { return .proceed }
        if element.depth == 3, name != nil, name == cell {
            rowCells += 1
            if goes(element.range) { rowCutCells += 1 }
        } else if element.depth == 2 {
            endRow()
        }
        return .proceed
    }

    /// The cutter has read the same bytes: the numbers are sound and grow, a row without one follows the row before it.
    private func startRow(_ element: borrowing XMLStartElement) {
        current = number.flatMap { element.integer($0).value }.map { Int(clamping: $0) } ?? current + 1
        rowCells = 0
        rowCutCells = 0
        rowIsPlain = !isStyled(element, rowStyle)
        if let text = customFormat.flatMap({ element.attribute($0) }), text != "0", text != "false" {
            rowIsPlain = false
        }
        while nextArea < areas.count, areas[nextArea].firstRow <= current {
            areasEnd = max(areasEnd, areas[nextArea].lastRow)
            nextArea += 1
        }
    }

    private func isStyled(_ element: borrowing XMLStartElement, _ name: XMLNameID?) -> Bool {
        switch name.map({ element.integer($0) }) ?? .absent {
        case .absent, .value(0): false
        case .invalid, .value: true
        }
    }

    private func goes(_ range: Range<Int64>) -> Bool {
        while nextCut < cuts.count, cuts[nextCut].upperBound <= range.lowerBound { nextCut += 1 }
        return nextCut < cuts.count && cuts[nextCut].lowerBound <= range.lowerBound
            && cuts[nextCut].upperBound >= range.upperBound
    }

    private func endRow() {
        cutCells += Int64(rowCutCells)
        guard current > maxRow, rowCells > 0, rowCells == rowCutCells else { return }
        emptied += 1
        guard rowIsPlain, areasEnd < current else { return }
        if let last = rows.last, last.upperBound + 1 == current {
            rows[rows.count - 1] = last.lowerBound...current
        } else {
            rows.append(current...current)
        }
    }
}
