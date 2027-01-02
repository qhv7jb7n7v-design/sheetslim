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
    /// From there up to `legacyDrawing`, the drawing of the notes (18.3.1.54).
    private static let beforeLegacy = names([
        "dataValidations", "hyperlinks", "printOptions", "pageMargins", "pageSetup", "headerFooter", "rowBreaks",
        "colBreaks", "customProperties", "cellWatches", "ignoredErrors", "smartTags", "drawing",
    ])
    private static let legacyNames = names(["legacyDrawing", "legacyDrawingHF"])
    private static let behindLegacy = names([
        "legacyDrawingHF", "drawingHF", "picture", "oleObjects", "controls", "webPublishItems", "tableParts", "extLst",
    ])
    private static let relationship = XMLName(.officeRelationships, "id")
    /// Excel puts the drawing of a Strict book into one of these, for VML is no part of Strict.
    private static let alternative = ["AlternateContent", "Choice"].map { XMLName(.markupCompatibility, $0) }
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
        before + content + [view, row, cell, selected, priority, pivot, reference] + blocks + rules + beforeLegacy
            + legacyNames + behindLegacy + alternative + [relationship] + MarkLayout.names)

    private static func id(_ name: XMLName) -> XMLNameID? { vocabulary.id(of: name) }
    private let before = Set(MarkSheetScan.before.compactMap(MarkSheetScan.id))
    private let beforeLegacy = Set((MarkSheetScan.before + MarkSheetScan.beforeLegacy).compactMap(MarkSheetScan.id))
    private let behindLegacy = Set(MarkSheetScan.behindLegacy.compactMap(MarkSheetScan.id))
    private let legacy = MarkSheetScan.id(MarkSheetScan.legacyNames[0])
    private let legacyOfPages = MarkSheetScan.id(MarkSheetScan.legacyNames[1])
    private let alternative = MarkSheetScan.alternative.map(MarkSheetScan.id)
    private let relationship = MarkSheetScan.id(MarkSheetScan.relationship)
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
    private let isForNotes: Bool
    private(set) var prefix = ""
    private(set) var isMainRoot = false
    private(set) var insertionPoint: Int64?
    private(set) var selections: [Range<Int64>] = []
    private(set) var priorities: [(value: Int64, place: Range<Int64>)] = []
    private(set) var hasBadPriority = false
    /// A pivot table of this sheet has rules: its part says their numbers too.
    private(set) var hasPivotRules = false

    // for the notes, and only if there are any
    private(set) var isStrict = false
    private(set) var legacyPoint: Int64?
    /// Relationships of `legacyDrawing`; "" if one names none.
    private(set) var legacyDrawings: [String] = []
    /// It has no place, or stands where none is: the elements of the sheet are not in the order of the schema.
    private(set) var hasOddOrder = false
    private var isBehindLegacy = false
    private var isInAlternative = false
    private var isInChoice = false
    private(set) var pageDrawings: [String] = []
    /// Every relationship the sheet speaks of, in lower case: an id that leads nowhere must not begin to lead to a part.
    private(set) var usedRelationships: Set<String> = []
    private(set) var layout: MarkLayout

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

    private init(isWhole: Bool, isForNotes: Bool) {
        self.isWhole = isWhole
        self.isForNotes = isForNotes
        layout = MarkLayout(Self.vocabulary)
    }

    /// `isWhole` false: only the views of the sheet, which stand at its beginning. `isForNotes`: the sizes of its rows
    /// and columns too, which say where the box of a note goes.
    static func read(
        _ part: PartName, from package: ZipPackage, limits: ReadLimits, isWhole: Bool, isForNotes: Bool = false
    ) throws(ExecutionError) -> MarkSheetScan {
        let scan = MarkSheetScan(isWhole: isWhole, isForNotes: isForNotes)
        let stream: PartStream
        do throws(PartReadError) {
            stream = try package.stream(part)
        } catch {
            throw PartTransformer.map(error, part: part)
        }
        do throws(SpliceError) {
            let detailed = [view] + rules
            _ = try XMLTagWalk.run(
                scan, over: stream, vocabulary: vocabulary, tracked: before + beforeLegacy + detailed,
                detailed: detailed,
                limits: limits)
        } catch {
            throw MarkOutline.unfit(error, part: part)
        }
        scan.layout.finish()
        return scan
    }

    func start(_ element: borrowing XMLStartElement, _ tag: XMLTagSpan, _ window: XMLTagWindow) -> XMLDirective {
        let name = element.name
        if isForNotes {
            for attribute in element.attributes(in: .officeRelationships) {
                usedRelationships.insert(attribute.value.lowercased())
            }
        }
        if isInData {
            switch element.depth {
            case 2 where name == row:
                currentRow += 1
                if let reference, case .value(let number) = element.integer(reference) { currentRow = Int64(number) }
                currentColumn = 0
                if isForNotes { layout.addRow(currentRow, element) }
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
        if element.depth == 1 {
            isInAlternative = name != nil && name == alternative[0]
            isInChoice = false
        } else if element.depth == 2 {
            isInChoice = isInAlternative && name != nil && name == alternative[1]
        }
        switch element.depth {
        case 0:
            prefix = window.bytes(tag.range).map(MarkOutline.prefix(ofTag:)) ?? ""
            isMainRoot = element.namespace == .spreadsheetML && tag.kind != .empty
            isStrict = element.conformance == .strict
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
        if isForNotes {
            let isChoice = element.depth == 3 && isInChoice
            if name == legacy || name == legacyOfPages {
                let id = relationship.flatMap { element.attribute($0) } ?? ""
                if name == legacy { legacyDrawings.append(id) } else { pageDrawings.append(id) }
                if element.depth != 1, !isChoice { hasOddOrder = true }
                if isChoice { isBehindLegacy = true }
            } else {
                layout.add(name, element)
            }
            if element.depth == 1 {
                if beforeLegacy.contains(name), isBehindLegacy { hasOddOrder = true }
                if name == legacy || behindLegacy.contains(name) { isBehindLegacy = true }
            }
        }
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
        if beforeLegacy.contains(name) { legacyPoint = element.end }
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

    /// After the marks: both may go in at one place, and the drawing stands behind the rules.
    func addLegacyDrawing(_ id: String, to patches: inout MarkPatches) {
        guard let legacyPoint else { return }
        let namespace = MarkRelationships.namespace(isStrict: isStrict)
        var markup = "<\(prefix)legacyDrawing xmlns:r=\"\(namespace)\" r:id=\"\(id)\"/>"
        if isStrict {
            markup = """
                <mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
                xmlns:v="urn:schemas-microsoft-com:vml"><mc:Choice Requires="v">\(markup)</mc:Choice>\
                </mc:AlternateContent>
                """
        }
        patches.insert(markup, at: legacyPoint)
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
