import XLPackage

/// What a book is read with, the same for all its sheets.
struct GridBasis {
    var strings: [Int32] = []
    var styles = GridStyles()
    var links = GridLinks()
    var uses1904 = false
    var readsLooks = false
    var limits = ReadLimits()
}

/// Reads the cells, the merges and the rules of one sheet in one pass. No text of the sheet is kept: a value goes into
/// the pool or into a number when its cell ends.
final class GridSheetHandler: XMLEventHandler {
    private static func main(_ local: String) -> XMLName { XMLName(.spreadsheetML, local) }
    private static let cellName = main("c")
    private static let valueName = main("v")
    private static let formulaName = main("f")
    private static let rowName = main("row")
    private static let inlineName = main("is")
    private static let textName = main("t")
    private static let phoneticName = main("rPh")
    private static let attributes = [
        "r", "s", "t", "si", "ref", "r1", "r2", "dt2D", "dtr", "del1", "del2", "customFormat", "min", "max", "style",
        "hidden", "width", "ht", "zeroHeight", "location",
    ]
    .map { XMLName(nil, $0) }
    private static let places = [
        "sheetData", "mergeCells", "mergeCell", "dataValidations", "extLst", "cols", "col", "picture",
        "hyperlink", "sheetFormatPr", "hyperlinks",
    ].map(main)
    private static let relationship = XMLName(.officeRelationships, "id")
    /// A linear list looks for the names: those of every cell come first.
    static let vocabulary = XMLVocabulary(
        [cellName, valueName, formulaName, rowName, textName, inlineName, phoneticName, main("r")] + places
            + GridRules.elementNames.map(main)
            + GridRules.elementNames.map { XMLName(.spreadsheetML2009, $0) }
            + [XMLName(.spreadsheetML2009, "conditionalFormattings"), XMLName(.spreadsheetML2009, "dataValidations")]
            + [XMLName(.excel2006, "f"), XMLName(.excel2006, "sqref"), relationship]
            + GridSheetFacts.elementNames.map(main) + attributes)

    /// A shared formula is written out for thousands of cells; Excel takes 8 192 characters at most.
    private static let maxSharedBytes = 32 << 10

    private let cell = vocabulary.id(of: cellName)
    private let value = vocabulary.id(of: valueName)
    private let formula = vocabulary.id(of: formulaName)
    private let row = vocabulary.id(of: rowName)
    private let inline = vocabulary.id(of: inlineName)
    private let text = vocabulary.id(of: textName)
    private let phonetic = vocabulary.id(of: phoneticName)
    private let data = vocabulary.id(of: places[0])
    private let merges = vocabulary.id(of: places[1])
    private let merge = vocabulary.id(of: places[2])
    private let validations = vocabulary.id(of: places[3])
    private let extensions = vocabulary.id(of: places[4])
    private let columns = vocabulary.id(of: places[5])
    private let column = vocabulary.id(of: places[6])
    private let picture = vocabulary.id(of: places[7])
    private let hyperlink = vocabulary.id(of: places[8])
    private let defaults = vocabulary.id(of: places[9])
    private let factIDs = Set(GridSheetFacts.sectionNames.compactMap { vocabulary.id(of: main($0)) })
    private let relationshipID = vocabulary.id(of: relationship)
    private let ruleIDs = Set(
        [
            main("conditionalFormatting"), main("dataValidation"), XMLName(.spreadsheetML2009, "conditionalFormatting"),
            XMLName(.spreadsheetML2009, "dataValidation"),
        ].compactMap(vocabulary.id(of:)))
    private let attribute: [XMLNameID]
    private var address: XMLNameID { attribute[0] }
    private var style: XMLNameID { attribute[1] }
    private var type: XMLNameID { attribute[2] }
    private var sharedIndex: XMLNameID { attribute[3] }
    private var reference: XMLNameID { attribute[4] }

    private enum Section { case none, data, merges, rules, columns }
    private enum Capture { case none, value, formula }
    private enum FormulaKind { case none, plain, shared, table }

    private struct Shared {
        let formula: GridFormula
        let number: Int32
        let row: Int32
        let column: Int32
    }

    private let basis: GridBasis
    private let texts: GridTexts
    /// How many cells the book may still have.
    private var room: Int
    private let textLimit: Int

    private(set) var cells: [GridCell] = []
    private(set) var mergedAreas: [GridArea] = []
    private(set) var rules: GridRules
    private(set) var facts = GridSheetFacts()
    /// The relationship of the picture behind the cells.
    private(set) var background: String?
    private(set) var lineLooks = GridLineLooks()
    private(set) var stop: GridStop?
    /// By style: the number of its look, -1: not asked for yet.
    private var looks: [Int32] = []
    /// By style: what is seen of an empty cell; -1: nothing, -2: not asked for yet.
    private var emptyLooks: [Int32] = []
    /// Of the current row, if it has a style.
    private var rowLook: Int32?

    private var section = Section.none
    private var capture = Capture.none
    private var builder = GridNodeBuilder(GridRules.elementNames + GridSheetFacts.elementNames, in: vocabulary)
    private var currentRow: Int32 = 0
    private var currentColumn: Int32 = 0
    private var isOrdered = true
    private var valueBytes: [UInt8] = []
    private var formulaBytes: [UInt8] = []
    private var outBytes: [UInt8] = []
    private var hasValue = false
    private var isInline = false
    private var cellType: UInt64 = 0
    private var cellStyle = 0
    private var formulaKind = FormulaKind.none
    private var sharedNumber: FileInt?
    private var isMaster = false
    private var isWaiting = false
    private var tableFormula = ""
    private var shared: [FileInt: Shared] = [:]
    /// Cells of a shared formula whose text has not come yet.
    private var waiting: [(cell: Int, index: FileInt)] = []

    /// nil: never, the vocabulary holds its own names.
    init?(_ basis: GridBasis, texts: GridTexts, room: Int) {
        attribute = Self.attributes.compactMap(Self.vocabulary.id(of:))
        guard attribute.count == Self.attributes.count else { return nil }
        self.basis = basis
        self.texts = texts
        self.room = room
        textLimit = basis.limits.maxTextAccumulationBytes
        rules = GridRules(styles: basis.styles, links: basis.links)
        looks = [Int32](repeating: -1, count: max(basis.styles.formats.count, 1))
        emptyLooks = [Int32](repeating: -2, count: looks.count)
    }

    // MARK: events

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        guard stop == nil else { return .stop }
        switch section {
        case .data: return startInData(element)
        case .merges:
            guard element.name == merge else { return .skipChildren }
            if let text = element.attribute(reference) {
                guard let area = GridArea(text) else { return fail(.broken) }
                mergedAreas.append(area)
            }
            return .skipChildren
        case .columns:
            if element.name == column { addColumns(element) }
            return .skipChildren
        case .rules: return builder.start(element) ? .proceed : fail(.broken)
        case .none: break
        }
        guard element.depth > 0 else { return .proceed }
        guard let name = element.name else {
            return element.namespace == .spreadsheetML && element.depth > 1 ? .proceed : .skipChildren
        }
        if element.depth == 1 {
            if name == data {
                section = .data
                return .proceed
            }
            if name == columns {
                section = .columns
                return .proceed
            }
            if name == defaults, flag(attribute[18], element) { facts.hiddenLines += 1 }  // all other rows
            if factIDs.contains(name) {
                section = .rules
                return builder.start(element) ? .proceed : fail(.broken)
            }
            if name == picture, let relationshipID { background = element.attribute(relationshipID) }
            if name == merges {
                section = .merges
                return .proceed
            }
        }
        if name == hyperlink {
            facts.hyperlinks.append(
                GridSheetFacts.Hyperlink(
                    id: relationshipID.flatMap { element.attribute($0) },
                    location: element.attribute(attribute[19]) ?? ""))
        }
        if ruleIDs.contains(name) {
            section = .rules
            return builder.start(element) ? .proceed : fail(.broken)
        }
        // `extLst`, its lists of rules, `dataValidations`: the rules stand inside
        return .proceed
    }

    private func startInData(_ element: borrowing XMLStartElement) -> XMLDirective {
        guard let name = element.name else { return .skipChildren }
        switch name {
        case cell:
            currentColumn += 1
            switch element.cellAddress(address) {
            case .absent: break
            case .invalid: return fail(.broken)
            case .value(let place):
                currentRow = Int32(place.row)
                currentColumn = Int32(place.column)
            }
            guard currentRow > 0, currentColumn <= 16_384 else { return fail(.broken) }
            cellType = element.shortCode(type) ?? 0x6E
            cellStyle = styleNumber(element, style)
            hasValue = false
            isInline = false
            isWaiting = false
            formulaKind = .none
            valueBytes.removeAll(keepingCapacity: true)
            formulaBytes.removeAll(keepingCapacity: true)
        case value:
            hasValue = true
            capture = .value
        case text:
            capture = isInline ? .value : .none
        case formula: startFormula(element)
        case inline:
            isInline = true
            hasValue = true
        case phonetic: return .skipChildren
        case row:
            switch element.integer(address) {
            case .absent: currentRow += 1
            case .invalid: return fail(.broken)
            case .value(let number):
                guard 1...1_048_576 ~= number else { return fail(.broken) }
                currentRow = Int32(number)
            }
            guard currentRow <= 1_048_576 else { return fail(.broken) }
            currentColumn = 0
            if flag(attribute[15], element) || isNought(attribute[17], element) { facts.hiddenLines += 1 }
            if basis.readsLooks {
                rowLook = flag(attribute[11], element) ? emptyLook(styleNumber(element, style)) : nil
                if let rowLook { lineLooks.addRow(currentRow, look: rowLook) }
            }
        default: break  // a run of an inline text
        }
        return .proceed
    }

    private func styleNumber(_ element: borrowing XMLStartElement, _ name: XMLNameID) -> Int {
        element.integer(name).value.map(Int.init(index:)) ?? 0
    }

    private func addColumns(_ element: borrowing XMLStartElement) {
        guard let first = element.integer(attribute[12]).value, let last = element.integer(attribute[13]).value,
            1 <= first, first <= last, last <= 16_384
        else { return }
        // a column without a width is hidden for Excel; the rest of the sheet is one thing and not sixteen thousand
        if flag(attribute[15], element) || isNought(attribute[16], element) || !element.hasAttribute(attribute[16]) {
            facts.hiddenLines += last == 16_384 ? 1 : Int(last - first) + 1
        }
        guard basis.readsLooks else { return }
        lineLooks.columns.append(
            GridLineLooks.Lines(
                first: Int32(first), last: Int32(last), look: emptyLook(styleNumber(element, attribute[14]))))
    }

    private func startFormula(_ element: borrowing XMLStartElement) {
        capture = .formula
        formulaKind = .plain
        guard element.attributeCount > 0 else { return }
        switch element.attribute(type) {
        case "shared":
            guard let index = element.integer(sharedIndex).value else { return }
            formulaKind = .shared
            sharedNumber = index
            isMaster = element.hasAttribute(reference)
        case "dataTable":
            formulaKind = .table
            func input(_ name: Int, lost: Int) -> String {
                flag(attribute[lost], element) ? "#REF!" : element.attribute(attribute[name]) ?? ""
            }
            let first = input(5, lost: 9)
            if flag(attribute[7], element) {
                tableFormula = "TABLE(\(first),\(input(6, lost: 10)))"
            } else {
                // one input: of the row above the table, or of the column beside it
                tableFormula = flag(attribute[8], element) ? "TABLE(\(first),)" : "TABLE(,\(first))"
            }
        case "array": facts.arrayFormulas += 1
        default: break
        }
    }

    private func flag(_ name: XMLNameID, _ element: borrowing XMLStartElement) -> Bool {
        let text = element.shortCode(name)
        return text == 0x31 || text == 0x7472_7565  // `1`, `true`
    }

    private func isNought(_ name: XMLNameID, _ element: borrowing XMLStartElement) -> Bool {
        element.shortCode(name) == 0x30
    }

    func end(_ name: XMLNameID?, depth: Int) -> XMLDirective {
        guard stop == nil else { return .stop }
        switch section {
        case .data:
            if name == cell {
                finishCell()
            } else if depth == 1 {
                section = .none
            } else {
                capture = .none
            }
        case .merges: if depth == 1 { section = .none }
        case .columns:
            if depth == 1 {
                section = .none
                lineLooks.sort()
            }
        case .rules:
            if let node = builder.end() {
                if GridSheetFacts.sectionNames.contains(node.name) { facts.add(node) } else { rules.add(node) }
                section = .none
            }
        case .none: break
        }
        return stop == nil ? .proceed : .stop
    }

    var takesTextPieces: Bool { true }

    func textPiece(_ piece: UnsafeBufferPointer<UInt8>) {
        switch capture {
        case .none:
            if section == .rules, !builder.add(piece, limit: textLimit) { stop = .broken }
        case .value:
            guard piece.count <= textLimit - valueBytes.count else {
                stop = .broken
                return
            }
            valueBytes.append(contentsOf: piece)
        case .formula:
            guard piece.count <= textLimit - formulaBytes.count else {
                stop = .broken
                return
            }
            formulaBytes.append(contentsOf: piece)
        }
    }

    private func fail(_ reason: GridStop) -> XMLDirective {
        stop = reason
        return .stop
    }

    // MARK: a cell

    private func finishCell() {
        var cell = GridCell(row: currentRow, column: currentColumn, value: .empty)
        if formulaKind != .none { cell.formula = formulaNumber() }
        readValue(into: &cell)
        if case .number = cell.value, cell.numberKind == .general { cell.numberKind = basis.styles.kind(cellStyle) }
        // dates of a book that counts from 1904, in the numbers of all others: the same day is the same number
        if basis.uses1904, case .number(let number) = cell.value, [.date, .dateTime].contains(cell.numberKind) {
            cell.value = .number(number + 1462)
        }
        guard stop == nil else { return }
        let isEmpty = cell.value == .empty && cell.formula < 0 && !isWaiting
        if basis.readsLooks { cell.look = isEmpty ? emptyLook(cellStyle) : look(cellStyle) }
        // without the cell its row or column would be seen
        if isEmpty, !basis.readsLooks || cell.look == rowLook ?? columnLook(currentColumn) { return }
        room -= 1
        guard room >= 0, !texts.isFull else {
            stop = .tooLarge
            return
        }
        if let last = cells.last, (last.row, last.column) >= (cell.row, cell.column) { isOrdered = false }
        cells.append(cell)
    }

    private func readValue(into cell: inout GridCell) {
        if isInline {
            cell.value = .text(texts.shownNumber(valueBytes))
            return
        }
        guard hasValue else { return }
        switch cellType {
        case 0x6E:  // n, or no type
            guard !valueBytes.isEmpty else { return }
            cell.value = GridNumber.value(valueBytes).map { .number($0) } ?? .text(texts.number(valueBytes))
        case 0x73:  // s
            guard let index = valueBytes.withUnsafeBufferPointer(GridNumber.index), index < basis.strings.count else {
                stop = .broken
                return
            }
            cell.value = .text(basis.strings[index])
        case 0x73_7472:  // str
            cell.value = .text(texts.shownNumber(valueBytes))
        case 0x62:  // b
            guard !valueBytes.isEmpty else { return }
            cell.value = .boolean(valueBytes == [UInt8(ascii: "1")] || valueBytes == Array("true".utf8))
        case 0x65:  // e
            cell.value = .error(texts.number(valueBytes))
        case 0x64:  // d
            guard !valueBytes.isEmpty else { return }
            let text = String(decoding: valueBytes, as: UTF8.self)
            guard let date = GridDate.number(text, uses1904: basis.uses1904) else {
                cell.value = .text(texts.number(text))
                return
            }
            cell.value = .number(date.value)
            let kind = basis.styles.kind(cellStyle)
            cell.numberKind = kind == .general ? date.kind : kind
        default:
            cell.value = .text(texts.shownNumber(valueBytes))
        }
    }

    private func formulaNumber() -> Int32 {
        if formulaKind == .table { return texts.number(tableFormula) }
        guard !formulaBytes.isEmpty else {
            guard formulaKind == .shared, let index = sharedNumber else { return -1 }
            guard let known = shared[index] else {
                waiting.append((cells.count, index))
                isWaiting = true
                return -1
            }
            return written(known, row: currentRow, column: currentColumn)
        }
        let number: Int32
        if formulaBytes.contains(UInt8(ascii: "[")) {
            number = texts.number(basis.links.named(String(decoding: formulaBytes, as: UTF8.self)))
        } else {
            number = texts.number(formulaBytes)
        }
        if formulaKind == .shared, let index = sharedNumber, isMaster || shared[index] == nil {
            guard formulaBytes.count <= Self.maxSharedBytes else {
                stop = .broken
                return -1
            }
            shared[index] = Shared(
                formula: GridFormula(texts.pool.text(number)), number: number, row: currentRow, column: currentColumn)
        }
        return number
    }

    private func written(_ known: Shared, row: Int32, column: Int32) -> Int32 {
        guard known.formula.isMovable else { return known.number }
        outBytes.removeAll(keepingCapacity: true)
        known.formula.write(rows: row - known.row, columns: column - known.column, to: &outBytes)
        return texts.writtenNumber(outBytes)
    }

    private func look(_ style: Int) -> Int32 {
        guard looks.indices.contains(style) else { return texts.number(basis.styles.look(style)) }
        if looks[style] < 0 { looks[style] = texts.number(basis.styles.look(style)) }
        return looks[style]
    }

    private func emptyLook(_ style: Int) -> Int32 {
        guard emptyLooks.indices.contains(style) else { return -1 }
        if emptyLooks[style] == -2 { emptyLooks[style] = basis.styles.emptyLook(style).map(texts.number) ?? -1 }
        return emptyLooks[style]
    }

    private func columnLook(_ column: Int32) -> Int32 {
        GridLineLooks.find(column, lineLooks.columns) ?? -1
    }

    // MARK: the end

    /// By row and column; of two cells at one place the later one stays.
    func finish() throws(GridStop) {
        if let stop { throw stop }
        for (place, index) in waiting {
            // no cell of the sheet holds the text: the value is all that is known
            guard let known = shared[index] else { continue }
            if texts.isFull { throw .tooLarge }
            cells[place].formula = written(known, row: cells[place].row, column: cells[place].column)
        }
        waiting = []
        lineLooks.sort()
        if texts.isFull { throw .tooLarge }
        guard !isOrdered else { return }
        let sorted = cells.enumerated().sorted {
            ($0.element.row, $0.element.column, $0.offset) < ($1.element.row, $1.element.column, $1.offset)
        }
        cells.removeAll(keepingCapacity: true)
        for (_, cell) in sorted {
            if let last = cells.last, last.row == cell.row, last.column == cell.column { cells.removeLast() }
            cells.append(cell)
        }
    }
}

@available(*, unavailable)
extension GridSheetHandler: Sendable {}

enum GridNumber {
    private static let powers: [Double] = [
        1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19,
        1e20,
        1e21, 1e22,
    ]

    /// Up to 15 digits without an exponent are exact by one division; anything else is left to the standard library.
    /// nil: not a finite number.
    static func value(_ bytes: [UInt8]) -> Double? {
        var mantissa: UInt64 = 0
        var (digits, decimals) = (0, 0)
        var hasPoint = false
        var index = 0
        let isNegative = bytes.first == UInt8(ascii: "-")
        if isNegative { index = 1 }
        while index < bytes.count {
            let digit = bytes[index] &- 48
            if digit <= 9 {
                mantissa = mantissa &* 10 &+ UInt64(digit)
                digits += 1
                if hasPoint { decimals += 1 }
            } else if bytes[index] == UInt8(ascii: "."), !hasPoint {
                hasPoint = true
            } else {
                return slowValue(bytes)
            }
            if digits > 15 { return slowValue(bytes) }
            index += 1
        }
        guard digits > 0 else { return nil }
        let value = Double(mantissa) / powers[decimals]
        return isNegative ? -value : value
    }

    private static func slowValue(_ bytes: [UInt8]) -> Double? {
        let isSpace = { (byte: UInt8) in byte == 32 || 9...13 ~= byte }
        let trimmed = bytes.drop(while: isSpace).reversed().drop(while: isSpace).reversed()
        guard let value = Double(String(decoding: Array(trimmed), as: UTF8.self)), value.isFinite else { return nil }
        return value
    }

    /// The number of a shared text.
    static func index(_ bytes: UnsafeBufferPointer<UInt8>) -> Int? {
        var value = 0
        var digits = 0
        for byte in bytes where byte != 32 && byte != 10 && byte != 13 && byte != 9 {
            guard byte &- 48 <= 9, value < 100_000_000 else { return nil }
            value = value * 10 + Int(byte - 48)
            digits += 1
        }
        return digits > 0 ? value : nil
    }
}
