import XLPackage

/// One pass over a sheet of the book: where the marks go in, and what stands in their way. Nothing is kept of the cells
/// but how far they reach.
final class MarkSheetScan: XMLTagHandler {
    private static func names(_ names: [String]) -> [XMLName] { names.map { XMLName(.spreadsheetML, $0) } }
    /// Up to and with `conditionalFormatting`, in the order of CT_Worksheet (ECMA-376 Part 1, 18.3.1.99).
    private static let before = names([
        "sheetPr", "dimension", "sheetViews", "sheetFormatPr", "cols", "sheetData", "sheetCalcPr", "sheetProtection",
        "protectedRanges", "scenarios", "autoFilter", "sortState", "dataConsolidate", "customSheetViews", "mergeCells",
        "phoneticPr", "conditionalFormatting",
    ])
    private static let content = names(["v", "f", "is"])
    private static let views = XMLName(.spreadsheetML, "sheetViews")
    private static let view = XMLName(.spreadsheetML, "sheetView")
    private static let data = XMLName(.spreadsheetML, "sheetData")
    private static let row = XMLName(.spreadsheetML, "row")
    private static let cell = XMLName(.spreadsheetML, "c")
    private static let blocks = [XMLNamespace.spreadsheetML, .spreadsheetML2009].map {
        XMLName($0, "conditionalFormatting")
    }
    private static let rules = [XMLNamespace.spreadsheetML, .spreadsheetML2009].map { XMLName($0, "cfRule") }
    private static let selected = XMLName(nil, "tabSelected")
    private static let priority = XMLName(nil, "priority")
    private static let pivot = XMLName(nil, "pivot")
    private static let reference = XMLName(nil, "r")
    private static let vocabulary = XMLVocabulary(
        before + content + [view, row, cell, selected, priority, pivot, reference] + blocks + rules)

    private static func id(_ name: XMLName) -> XMLNameID? { vocabulary.id(of: name) }
    private let before = Set(MarkSheetScan.before.compactMap(MarkSheetScan.id))
    private let content = Set(MarkSheetScan.content.compactMap(MarkSheetScan.id))
    private let blocks = Set(MarkSheetScan.blocks.compactMap(MarkSheetScan.id))
    private let rules = Set(MarkSheetScan.rules.compactMap(MarkSheetScan.id))
    private let views = MarkSheetScan.id(MarkSheetScan.views)
    private let view = MarkSheetScan.id(MarkSheetScan.view)
    private let data = MarkSheetScan.id(MarkSheetScan.data)
    private let row = MarkSheetScan.id(MarkSheetScan.row)
    private let cell = MarkSheetScan.id(MarkSheetScan.cell)
    private let selected = MarkSheetScan.id(MarkSheetScan.selected)
    private let priority = MarkSheetScan.id(MarkSheetScan.priority)
    private let pivot = MarkSheetScan.id(MarkSheetScan.pivot)
    private let reference = MarkSheetScan.id(MarkSheetScan.reference)

    private let isWhole: Bool
    private(set) var prefix = ""
    private(set) var isMainRoot = false
    private(set) var insertionPoint: Int64?
    private(set) var selections: [Range<Int64>] = []
    private(set) var priorities: [(value: Int64, place: Range<Int64>)] = []
    private(set) var hasBadPriority = false
    /// A pivot table of this sheet has rules: its part says their numbers too.
    private(set) var hasPivotRules = false

    private var currentRow: Int64 = 0
    private var currentColumn: Int64 = 0
    private var first: (row: Int64, column: Int64) = (.max, .max)
    private var last: (row: Int64, column: Int64) = (0, 0)
    private var isInData = false

    /// Of the cells with a value or a formula.
    var used: GridArea? {
        guard last.row > 0, last.row <= XMLCellAddress.maxRow, last.column <= XMLCellAddress.maxColumn else {
            return nil
        }
        return GridArea(
            firstRow: Int32(first.row), firstColumn: Int32(first.column), lastRow: Int32(last.row),
            lastColumn: Int32(last.column))
    }

    private init(isWhole: Bool) { self.isWhole = isWhole }

    /// `isWhole` false: only the views of the sheet, which stand at its beginning.
    static func read(
        _ part: PartName, from package: ZipPackage, limits: ReadLimits, isWhole: Bool
    ) throws(ExecutionError) -> MarkSheetScan {
        let scan = MarkSheetScan(isWhole: isWhole)
        let stream: PartStream
        do throws(PartReadError) {
            stream = try package.stream(part)
        } catch {
            throw PartTransformer.map(error, part: part)
        }
        do throws(SpliceError) {
            let detailed = [view] + rules
            _ = try XMLTagWalk.run(
                scan, over: stream, vocabulary: vocabulary, tracked: before + detailed, detailed: detailed,
                limits: limits)
        } catch {
            throw PartTransformer.map(error, part: part)
        }
        return scan
    }

    func start(_ element: borrowing XMLStartElement, _ tag: XMLTagSpan, _ window: XMLTagWindow) -> XMLDirective {
        let name = element.name
        if isInData {
            switch element.depth {
            case 2 where name == row:
                currentRow += 1
                if let reference, case .value(let number) = element.integer(reference) { currentRow = Int64(number) }
                currentColumn = 0
            case 3 where name == cell:
                currentColumn += 1
                if let reference, case .value(let address) = element.cellAddress(reference) {
                    (currentRow, currentColumn) = (Int64(address.row), Int64(address.column))
                }
            case 4:
                // a row 0 is no place a reference could name
                if let name, content.contains(name), currentRow > 0, currentColumn > 0 {
                    first = (min(first.row, currentRow), min(first.column, currentColumn))
                    last = (max(last.row, currentRow), max(last.column, currentColumn))
                }
            default: break
            }
            return .proceed
        }
        switch element.depth {
        case 0:
            prefix = window.bytes(tag.range).map(MarkOutline.prefix(ofTag:)) ?? ""
            isMainRoot = element.namespace == .spreadsheetML && tag.kind != .empty
        case 1 where name == data && data != nil:
            guard isWhole else { return .stop }
            isInData = true
        case 2 where name == view && view != nil:
            if let selected, let value = element.attribute(selected), ["1", "true"].contains(value.trimmed) {
                // a place that is not found fails the walk
                if let place = window.attribute(selected, of: element, tag) { selections.append(place.value) }
            }
        default: break
        }
        guard let name else { return .proceed }
        if blocks.contains(name), let pivot, let value = element.attribute(pivot) {
            hasPivotRules = hasPivotRules || !["0", "false"].contains(value.trimmed)
        } else if rules.contains(name), let priority {
            switch element.integer(priority) {
            case .absent: break
            case .invalid: hasBadPriority = true
            case .value(let number):
                if let place = window.attribute(priority, of: element, tag) {
                    priorities.append((Int64(number), place.value))
                }
            }
        }
        return .proceed
    }

    func end(_ name: XMLNameID?, _ element: XMLElementSpan, _ window: XMLTagWindow) -> XMLDirective {
        guard element.depth == 1, let name else { return .proceed }
        if before.contains(name) { insertionPoint = element.end }
        if name == data { isInData = false }
        return !isWhole && name == views ? .stop : .proceed
    }

    // MARK: the changes

    /// `formats`: the number of the `dxf` of each colour.
    func patches(
        marks: MarkAreas?, formats: [CompareTone: Int], part: PartName
    ) throws(ExecutionError) -> MarkPatches {
        var patches = MarkPatches()
        for place in selections { patches.set(place, to: 0) }
        let blocks = marks?.blocks ?? []
        guard !blocks.isEmpty else { return patches }
        guard isMainRoot, let insertionPoint else { throw .sourcePartUnreadable(part) }
        var number = 1
        let highest = priorities.map(\.value).max() ?? 0
        let room = Int64(Int32.max)
        if hasPivotRules || hasBadPriority {
            // the numbers of the sheet stay: ours come after them, and a rule of the book may cover a mark
            if highest <= room - Int64(blocks.count) { number = max(Int(highest), 0) + 1 }
        } else if let lowest = priorities.map(\.value).min(), lowest <= Int64(blocks.count),
            highest + Int64(blocks.count) + 1 - lowest <= room
        {
            let shift = Int64(blocks.count) + 1 - lowest
            for (value, place) in priorities { patches.set(place, to: Int(value + shift)) }
        }
        var markup = ""
        for block in blocks {
            guard let format = formats[block.tone] else { throw .unwritable(reason: "markFormat") }
            markup += """
                <\(prefix)conditionalFormatting sqref="\(block.sqref)"><\(prefix)cfRule type="expression" \
                dxfId="\(format)" priority="\(number)"><\(prefix)formula>TRUE</\(prefix)formula></\(prefix)cfRule>\
                </\(prefix)conditionalFormatting>
                """
            number += 1
        }
        patches.insert(markup, at: insertionPoint)
        return patches
    }
}

extension String {
    /// Without the white space a schema type collapses.
    var trimmed: String {
        let bytes = Array(utf8)
        let isSpace = { (byte: UInt8) in byte == 0x20 || 0x09...0x0A ~= byte || byte == 0x0D }
        guard let first = bytes.firstIndex(where: { !isSpace($0) }), let last = bytes.lastIndex(where: { !isSpace($0) })
        else { return "" }
        return String(decoding: bytes[first...last], as: UTF8.self)
    }
}
