import XLPackage

#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Half of a SHA-256.
struct HealDigest: Hashable, Sendable {
    private let high, low: UInt64

    init(_ digest: [UInt8]) {
        var halves: (UInt64, UInt64) = (0, 0)
        for byte in digest.prefix(8) { halves.0 = halves.0 << 8 | UInt64(byte) }
        for byte in digest.dropFirst(8).prefix(8) { halves.1 = halves.1 << 8 | UInt64(byte) }
        (high, low) = halves
    }

    func append(to other: inout L2Digest) {
        for half in [high, low] {
            other.append(Int(truncatingIfNeeded: half >> 32))
            other.append(Int(truncatingIfNeeded: half))
        }
    }
}

enum HealDigits {
    /// Up to nine digits, so that any `Int` holds them.
    static func read(_ range: Range<Int>, in bytes: UnsafeBufferPointer<UInt8>) -> Int? {
        range.count <= 9 ? L2Tag.integer(range, in: bytes).map { Int($0) } : nil
    }
}

/// What one row says, small enough to keep for every row of a sheet. 0 and nil: nothing.
struct HealRow {
    var number = 0
    /// Every cell with content: address, format, formula, and the value if it is a constant.
    var fixed: HealDigest?
    /// The values of formulas.
    var computed: HealDigest?
    // numbers of `HealNumbers`
    var height: UInt32 = 0
    var format: UInt32 = 0
    var other: UInt32 = 0
    /// Empty cells with a format of their own.
    var empty: UInt32 = 0
    /// Of them: what is seen where it is not what the row or the column shows anyway.
    var emptyLook: UInt32 = 0
    /// All of them are of the format every cell has until it gets one.
    var isPlain = true
    /// One of them has a font that may hold the row up, and nothing else fixes the height.
    var isHeldUp = false
}

/// A cell with content, for the few rows that are read a second time.
struct HealCell {
    let row, column: Int32
    let format: UInt32
    /// nil: a constant.
    let formula: HealDigest?
    let value: HealDigest
    let source: HealFormulaSource?
    /// It shows an error; it has a value at all.
    let isError, hasValue: Bool
    /// It looks like a place without a cell.
    let isPlain: Bool
    /// The cells an array formula of this one fills. How many they are is up to the result, so `formula` leaves it out.
    let array: CellArea?
    /// The formula is one that spills (`cm`, ECMA-376 Part 1, 18.3.1.4): Excel itself never makes another array larger.
    let isDynamic: Bool
    /// An array formula of another cell has put the value here.
    let isFilled: Bool
}

/// Whose formula gave the value.
struct HealFormulaSource {
    /// Of `HealFormulaTexts`.
    let text: Int32
    /// How far a cell of a shared formula is from the one that has the text.
    let rows, columns: Int32
}

/// The formulas of cells that changed, each text once.
final class HealFormulaTexts {
    private var known: [[UInt8]: Int32] = [:]
    private(set) var texts: [[UInt8]] = []

    func number(of text: [UInt8]) -> Int32 {
        if let number = known[text] { return number }
        let number = Int32(texts.count)
        known[text] = number
        texts.append(text)
        return number
    }
}

struct HealColumns {
    let first, last: Int
    let content: UInt32
}

/// A sheet without its rows.
struct HealSheetForm {
    var columns: [HealColumns] = []
    /// By the name of the element.
    var others: [(name: String, content: UInt32)] = []
    var formatting: [(content: UInt32, sqref: String)] = []
    /// By `cellXfs` index: a cell, a row or a column has it.
    var usedFormats: [Bool] = []
}

/// One pass over a sheet. libxml2 says what an element is, its bytes say the rest.
final class HealSheetReader: XMLTagHandler {
    enum Job {
        /// Every row, in the order of the sheet.
        case rows((HealRow) -> Void)
        /// The cells with content of these rows, sorted. `texts` nil: whose formulas they are is of no interest.
        case cells(of: [Int32], HealFormulaTexts?, (HealCell) -> Void)
    }

    private static func main(_ name: String) -> XMLName { XMLName(.spreadsheetML, name) }
    private static let roots = [main("worksheet"), XMLName(.excel2006, "macrosheet")]
    private static let elements = ["sheetData", "row", "c", "v", "f"].map(main)
    private static let vocabulary = XMLVocabulary(roots + elements)

    private let rootIDs = roots.map(vocabulary.id(of:))
    private let ids = elements.map(vocabulary.id(of:))
    private let styles: HealStyles
    private let strings: [HealDigest]
    private let numbers: HealNumbers
    private let links: HealLinkNumbers
    private let task: Job

    private(set) var form = HealSheetForm()
    private var rootTag: [UInt8] = []
    private var hasRows = false
    private var isInRows = false
    private var attributes: [L2Attribute] = []
    private var defaultHeight: Double?
    private var columnStyles: [(first: Int, last: Int, style: Int)] = []
    private var columnIndex = 0

    private var row = HealRow()
    private var rowStyle: Int?
    private var isHeightFixed = false
    private var lastRow = 0
    private var fixed = L2Digest()
    private var computed = L2Digest()
    private var empty: [UInt8] = []
    private var emptyRun: (first: Int, last: Int, format: UInt32)?
    private var look: [UInt8] = []
    private var lookRun: (first: Int, last: Int, look: L2Styles.Look)?
    /// Of the rows asked for.
    private var nextWanted = 0
    private var isWanted = true

    private struct Cell {
        var column = 0
        var style = 0
        /// Attributes besides the address, the style and the type, as they are written.
        var extra: [UInt8] = []
        var type: [UInt8] = []
        var value: Range<Int64>?
        var formula: (tag: Range<Int64>, content: Range<Int64>)?
        /// Any other element in it.
        var others: [Range<Int64>] = []
        var start: Int64 = 0
    }
    private var cell = Cell()
    private var scratch = L2Digest()
    /// Of the formula of the cell being read.
    private var array: CellArea?

    private struct Master {
        let row, column: Int
        let digest: HealDigest
        let text: Int32
    }
    private var shared: [Int: Master] = [:]
    /// Array formulas and data tables that reach the row being read or later ones.
    private var arrays: [(area: CellArea, text: Int32)] = []
    private static let arrayLimit = 20_000
    /// The cameras of the sheet: a control or an object may say the number of a shape.
    var shapes: [String: Int] = [:]

    init(_ task: Job, styles: HealStyles, strings: [HealDigest], numbers: HealNumbers, links: HealLinkNumbers) {
        self.links = links
        self.task = task
        self.styles = styles
        self.strings = strings
        self.numbers = numbers
        form.usedFormats = [Bool](repeating: false, count: styles.formats.count)
    }

    func read(_ source: some ByteSource, limits: ReadLimits) throws(PartReadError) {
        do throws(SpliceError) {
            let summary = try XMLTagWalk.run(
                self, over: source, vocabulary: Self.vocabulary, tracked: Self.roots + Self.elements, limits: limits)
            guard !summary.stoppedEarly else { throw .desync }
        } catch {
            if case .read(let reason) = error { throw reason }
            // the caller sees that the task is cancelled
            throw .xml(line: 0, column: 0, offset: 0)
        }
    }

    private var texts: HealFormulaTexts? {
        if case .cells(_, let texts, _) = task { texts } else { nil }
    }

    private var takesRows: Bool { if case .rows = task { true } else { false } }

    // MARK: events

    func start(_ element: borrowing XMLStartElement, _ tag: XMLTagSpan, _ window: XMLTagWindow) -> XMLDirective {
        if isInRows {
            switch element.depth {
            case 2: return element.name == ids[1] && startRow(tag, window) ? .proceed : .stop
            case 3:
                guard element.name == ids[2] else { return .stop }
                window.hold(from: tag.start)
                return startCell(tag, window) ? .proceed : .stop
            default: return .skipChildren
            }
        }
        switch element.depth {
        case 0:
            guard let name = element.name, rootIDs.contains(name) else { return .stop }
            rootTag = window.bytes(tag.range) ?? []
            return .proceed
        case 1:
            if element.name == ids[0] {
                guard !hasRows else { return .stop }
                (hasRows, isInRows) = (true, true)
                return .proceed
            }
            window.hold(from: tag.start)
            return .skipChildren
        default: return .skipChildren
        }
    }

    func end(_ name: XMLNameID?, _ element: XMLElementSpan, _ window: XMLTagWindow) -> XMLDirective {
        if isInRows {
            switch element.depth {
            case 1: isInRows = false
            case 2: endRow()
            case 3:
                let isRead = endCell(element, window)
                window.release()
                return isRead ? .proceed : .stop
            case 4:
                if name == ids[3] {
                    guard cell.value == nil else { return .stop }
                    cell.value = element.content
                } else if name == ids[4] {
                    guard cell.formula == nil else { return .stop }
                    cell.formula = (element.startTag, element.content)
                } else {
                    cell.others.append(element.range)
                }
            default: break
            }
            return .proceed
        }
        guard element.depth == 1 else { return .proceed }
        let isRead = takeChild(element, window)
        window.release()
        return isRead ? .proceed : .stop
    }

    // MARK: outside the rows

    private func takeChild(_ element: XMLElementSpan, _ window: XMLTagWindow) -> Bool {
        guard let bytes = window.bytes(element.range), let tree = ElementTree(bytes, around: [rootTag]),
            tree.tops.count == 1
        else { return false }
        let name = tree.local(0)
        let isMain = HealBook.mainNamespaces.contains(tree.uri(0) ?? "")
        if isMain, name == "dimension" { return true }
        if isMain, name == "cols" { return !hasRows && takeColumns(tree) }
        if isMain, name == "sheetFormatPr", let height = tree.attribute(0, "defaultRowHeight") {
            defaultHeight = Double(height)
        }
        guard takesRows else { return true }
        var canonical = isMain && name == "sheetViews" ? Self.view(in: tree) : HealCanonical()
        canonical.links = links
        canonical.fonts = styles.fonts
        canonical.shapes = shapes
        guard let said = canonical.bytes(of: 0, in: tree) else { return false }
        let content = numbers.number(of: said)
        if isMain, name == "conditionalFormatting" {
            form.formatting.append((content, tree.attribute(0, "sqref") ?? ""))
        } else {
            form.others.append((name, content))
        }
        return true
    }

    /// Where the person has scrolled to, what is selected and how large it is shown. Above a frozen pane the first cell
    /// says which rows and columns nobody can scroll to.
    static func view(in tree: ElementTree) -> HealCanonical {
        let isFrozen = tree.nodes.indices.contains {
            tree.local($0) == "pane" && ["frozen", "frozenSplit"].contains(tree.attribute($0, "state") ?? "")
        }
        let own: Set<String> = [
            "tabSelected", "zoomScale", "zoomScaleNormal", "zoomScaleSheetLayoutView", "zoomScalePageLayoutView",
        ]
        return HealCanonical(
            skipsElement: { uri, local in local == "selection" && HealBook.mainNamespaces.contains(uri) },
            skipsAttribute: { element, uri, local in
                uri.isEmpty
                    && (element == "sheetView" && (own.contains(local) || local == "topLeftCell" && !isFrozen)
                        || element == "pane" && (local == "topLeftCell" || local == "activePane"))
            })
    }

    private func takeColumns(_ tree: ElementTree) -> Bool {
        guard columnStyles.isEmpty, form.columns.isEmpty else { return false }
        let own = HealCanonical(skipsAttribute: { _, uri, local in
            uri.isEmpty && (local == "min" || local == "max" || local == "style")
        })
        for node in tree.children(0) {
            guard tree.local(node) == "col", let first = tree.attribute(node, "min").flatMap({ Int($0) }),
                let last = tree.attribute(node, "max").flatMap({ Int($0) }), first > (columnStyles.last?.last ?? 0),
                first <= last, last <= XMLCellAddress.maxColumn, var bytes = own.bytes(of: node, in: tree),
                let style = Int(tree.attribute(node, "style") ?? "0"), let format = use(style)
            else { return false }
            columnStyles.append((first, last, style))
            HealCanonical.append(format, to: &bytes)
            let content = numbers.number(of: bytes)
            // Excel parts and joins neighbours as it likes
            if let before = form.columns.last, before.last + 1 == first, before.content == content {
                form.columns[form.columns.count - 1] = HealColumns(first: before.first, last: last, content: content)
            } else {
                form.columns.append(HealColumns(first: first, last: last, content: content))
            }
        }
        return true
    }

    /// nil: there is no such format.
    private func use(_ style: Int) -> UInt32? {
        guard let format = styles.format(style) else { return nil }
        form.usedFormats[style] = true
        return format
    }

    // MARK: rows

    private func startRow(_ tag: XMLTagSpan, _ window: XMLTagWindow) -> Bool {
        window.withBytes(tag.range) { bytes in
            guard L2Tag.scan(bytes, into: &attributes) else { return false }
            row = HealRow()
            row.number = lastRow + 1
            rowStyle = nil
            isHeightFixed = false
            var (style, hasStyle) = (0, false)
            var (height, other): (ArraySlice<UInt8>?, [[UInt8]]) = (nil, [])
            for attribute in attributes {
                let name = bytes[attribute.name]
                let value = UnsafeBufferPointer(rebasing: bytes[attribute.value])
                func isName(_ text: StaticString) -> Bool { L2Tag.equals(attribute.name, in: bytes, text) }
                var isOn: Bool { value.elementsEqual("1".utf8) || value.elementsEqual("true".utf8) }
                if isName("r") {
                    guard let number = HealDigits.read(attribute.value, in: bytes) else { return false }
                    row.number = number
                } else if isName("s") {
                    guard let number = HealDigits.read(attribute.value, in: bytes) else { return false }
                    style = number
                } else if isName("customFormat") {
                    hasStyle = isOn
                } else if isName("customHeight") {
                    isHeightFixed = isOn
                } else if isName("ht") {
                    height = Array(value)[...]
                } else if !isName("spans"), !name.elementsEqual("x14ac:dyDescent".utf8) {
                    other.append(Array(bytes[attribute.name]) + [UInt8(ascii: "=")] + Array(value) + [0])
                }
            }
            guard row.number > lastRow, row.number <= XMLCellAddress.maxRow else { return false }
            lastRow = row.number
            if case .cells(let rows, _, _) = task {
                while nextWanted < rows.count, Int(rows[nextWanted]) < row.number { nextWanted += 1 }
                isWanted = nextWanted < rows.count && Int(rows[nextWanted]) == row.number
            }
            columnIndex = 0
            arrays.removeAll { $0.area.lastRow < row.number }
            if hasStyle {
                guard let format = use(style) else { return false }
                row.format = format
                rowStyle = style
            }
            if isHeightFixed, height == nil { row.height = numbers.number(of: [1]) }
            if let height {
                let points = Double(String(decoding: height, as: UTF8.self))
                if isHeightFixed || points == nil || points != defaultHeight {
                    row.height = numbers.number(of: Array(height) + (isHeightFixed ? [1] : [0]))
                }
            }
            if !other.isEmpty {
                other.sort { $0.lexicographicallyPrecedes($1) }
                row.other = numbers.number(of: Array(other.joined()))
            }
            return true
        } ?? false
    }

    private func endRow() {
        guard case .rows(let take) = task else { return }
        closeRuns()
        if !empty.isEmpty { row.empty = numbers.number(of: empty) }
        if !look.isEmpty { row.emptyLook = numbers.number(of: look) }
        empty.removeAll(keepingCapacity: true)
        look.removeAll(keepingCapacity: true)
        row.fixed = fixed.finish().map(HealDigest.init)
        row.computed = computed.finish().map(HealDigest.init)
        take(row)
    }

    private func closeRuns() {
        if let run = emptyRun {
            for number in [UInt32(run.first), UInt32(run.last), run.format] { HealCanonical.append(number, to: &empty) }
        }
        if let run = lookRun {
            for number in [run.first, run.last] { HealCanonical.append(UInt32(number), to: &look) }
            styles.looks.append(run.look, to: &look)
        }
        (emptyRun, lookRun) = (nil, nil)
    }

    // MARK: cells

    private func startCell(_ tag: XMLTagSpan, _ window: XMLTagWindow) -> Bool {
        window.withBytes(tag.range) { bytes in
            guard L2Tag.scan(bytes, into: &attributes) else { return false }
            let last = cell.column
            cell.extra.removeAll(keepingCapacity: true)
            cell.type.removeAll(keepingCapacity: true)
            cell.others.removeAll(keepingCapacity: true)
            (cell.style, cell.value, cell.formula, cell.start) = (0, nil, nil, tag.start)
            cell.column = cellRow == row.number ? last + 1 : 1
            for attribute in attributes {
                let value = UnsafeBufferPointer(rebasing: bytes[attribute.value])
                if L2Tag.equals(attribute.name, in: bytes, "r") {
                    guard let address = XMLCellAddress(value), address.row == row.number,
                        address.column >= cell.column
                    else { return false }
                    cell.column = address.column
                } else if L2Tag.equals(attribute.name, in: bytes, "s") {
                    guard let number = HealDigits.read(attribute.value, in: bytes) else { return false }
                    cell.style = number
                } else if L2Tag.equals(attribute.name, in: bytes, "t") {
                    cell.type.append(contentsOf: value)
                } else {
                    cell.extra.append(contentsOf: bytes[attribute.name])
                    cell.extra.append(UInt8(ascii: "="))
                    cell.extra.append(contentsOf: value)
                    cell.extra.append(0)
                }
            }
            cellRow = row.number
            return true
        } ?? false
    }
    private var cellRow = 0

    /// The style of a place of the row without a cell.
    private var fallback: Int {
        if let rowStyle { return rowStyle }
        while columnIndex < columnStyles.count, columnStyles[columnIndex].last < cell.column { columnIndex += 1 }
        guard columnIndex < columnStyles.count, columnStyles[columnIndex].first <= cell.column else { return 0 }
        return columnStyles[columnIndex].style
    }

    private func endCell(_ element: XMLElementSpan, _ window: XMLTagWindow) -> Bool {
        guard let format = use(cell.style) else { return false }
        guard cell.value != nil || cell.formula != nil || !cell.others.isEmpty || !cell.extra.isEmpty else {
            if takesRows { takeEmpty(format) }
            return true
        }

        var formula: HealDigest?
        var source: HealFormulaSource?
        array = nil
        if let own = cell.formula {
            guard readFormula(own.tag, own.content, window, &formula, &source) else { return false }
        } else if !arrays.isEmpty,
            let array = arrays.first(where: {
                $0.area.firstRow <= row.number && $0.area.firstColumn <= cell.column
                    && cell.column <= $0.area.lastColumn
            })
        {
            // a value an array formula of another cell has put here
            scratch.append([7])
            formula = scratch.finish().map(HealDigest.init)
            source = HealFormulaSource(text: array.text, rows: 0, columns: 0)
        }
        guard isWanted, let value = value(window) else { return !isWanted }
        let isFilled = cell.formula == nil && formula != nil

        switch task {
        case .rows:
            fixed.append(cell.column)
            fixed.append(Int(truncatingIfNeeded: format))
            fixed.append(cell.extra.count)
            fixed.append(cell.extra)
            if let formula {
                fixed.append([1])
                Self.append(formula, to: &fixed)
                computed.append(cell.column)
                Self.append(value, to: &computed)
            } else {
                fixed.append([0])
                Self.append(value, to: &fixed)
            }
        case .cells(_, _, let take):
            // the rest of the tag goes with the formula or, without one, with the value
            var (own, constant) = (formula, value)
            if !cell.extra.isEmpty {
                scratch.append(cell.extra)
                Self.append(formula ?? value, to: &scratch)
                let whole = HealDigest(scratch.finish() ?? [])
                if formula == nil { constant = whole } else { own = whole }
            }
            take(
                HealCell(
                    row: Int32(row.number), column: Int32(cell.column), format: format, formula: own, value: constant,
                    source: source, isError: cell.type.elementsEqual("e".utf8), hasValue: cell.value != nil,
                    isPlain: fallback == cell.style, array: array,
                    isDynamic: cell.extra.starts(with: "cm=".utf8)
                        || cell.extra.split(separator: 0).contains { $0.starts(with: "cm=".utf8) },
                    isFilled: isFilled))
        }
        return true
    }

    private static func append(_ digest: HealDigest, to other: inout L2Digest) { digest.append(to: &other) }

    private func takeEmpty(_ format: UInt32) {
        let column = cell.column
        if format != styles.format(0) { row.isPlain = false }
        if let run = emptyRun, run.last + 1 == column, run.format == format {
            emptyRun?.last = column
        } else {
            if let run = emptyRun {
                for number in [UInt32(run.first), UInt32(run.last), run.format] {
                    HealCanonical.append(number, to: &empty)
                }
            }
            emptyRun = (column, column, format)
        }
        let fallback = fallback
        guard fallback != cell.style else { return }
        if !isHeightFixed, styles.looks.line(FileInt(cell.style)) != 0,
            styles.looks.line(FileInt(cell.style)) != styles.looks.line(FileInt(fallback))
        {
            row.isHeldUp = true
        }
        let own = styles.looks.look(FileInt(cell.style))
        guard own != styles.looks.look(FileInt(fallback)) else { return }
        if let run = lookRun, run.last + 1 == column, run.look == own {
            lookRun?.last = column
        } else {
            if let run = lookRun {
                for number in [run.first, run.last] { HealCanonical.append(UInt32(number), to: &look) }
                styles.looks.append(run.look, to: &look)
            }
            lookRun = (column, column, own)
        }
    }

    /// The type and what stands in the cell besides a formula; nil: a text that is not in the list.
    private func value(_ window: XMLTagWindow) -> HealDigest? {
        let isShared = cell.type.elementsEqual("s".utf8)
        if isShared, let range = cell.value {
            let index = window.withBytes(range) { HealDigits.read(0..<$0.count, in: $0) } ?? nil
            guard let index, strings.indices.contains(index) else { return nil }
            if cell.others.isEmpty { return strings[index] }
            Self.append(strings[index], to: &scratch)
        } else {
            scratch.append(cell.type)
            scratch.append([0])
            if let range = cell.value { window.withBytes(range) { scratch.append($0) } }
        }
        for range in cell.others {
            scratch.append([0])
            window.withBytes(range) { scratch.append($0) }
        }
        return HealDigest(scratch.finish() ?? [])
    }

    /// False: a formula nobody can read.
    private func readFormula(
        _ tag: Range<Int64>, _ content: Range<Int64>, _ window: XMLTagWindow, _ digest: inout HealDigest?,
        _ source: inout HealFormulaSource?
    ) -> Bool {
        var (kind, area): ([UInt8], [CellArea]?) = ([], nil)
        var shared: Int?
        var isRead = true
        var others: [[UInt8]] = []
        window.withBytes(tag) { bytes in
            guard L2Tag.scan(bytes, into: &attributes) else {
                isRead = false
                return
            }
            for attribute in attributes {
                if L2Tag.equals(attribute.name, in: bytes, "si") {
                    shared = HealDigits.read(attribute.value, in: bytes)
                    if shared == nil { isRead = false }
                    continue
                }
                let value = Array(bytes[attribute.value])
                if L2Tag.equals(attribute.name, in: bytes, "t") { kind = value }
                if L2Tag.equals(attribute.name, in: bytes, "ref") { area = L2Reference.areas(value) }
                others.append(Array(bytes[attribute.name]) + [UInt8(ascii: "=")] + value + [0])
            }
        }
        guard isRead else { return false }
        if kind.elementsEqual("array".utf8), !takesRows, area?.count == 1 {
            array = area?.first
            others.removeAll { $0.starts(with: "ref=".utf8) }
        }
        let isShared = kind.elementsEqual("shared".utf8)
        let hasText = !content.isEmpty
        if isShared, !hasText {
            // the cell that has the text says it for all
            guard let shared, let master = self.shared[shared] else { return false }
            scratch.append([9])
            scratch.append(master.row)
            scratch.append(master.column)
            Self.append(master.digest, to: &scratch)
            digest = scratch.finish().map(HealDigest.init)
            source = HealFormulaSource(
                text: master.text, rows: Int32(row.number - master.row), columns: Int32(cell.column - master.column))
            return true
        }
        others.sort { $0.lexicographicallyPrecedes($1) }
        scratch.append([8])
        for other in others { scratch.append(other) }
        scratch.append([0])
        var isRaw = true
        if links.isShifted, window.withBytes(content, { HealLinkNumbers.mayLead($0) }) == true {
            var text: [UInt8] = []
            guard let raw = window.bytes(content), XMLText.append(raw[...], to: &text) else { return false }
            scratch.append(links.read(text).said)
            isRaw = false
        }
        if isRaw { window.withBytes(content) { scratch.append($0) } }
        let own = HealDigest(scratch.finish() ?? [])
        digest = own
        var text: Int32 = -1
        if let texts {
            var said: [UInt8] = []
            guard let raw = window.bytes(content), XMLText.append(raw[...], to: &said) else { return false }
            // the inputs of a data table are no text; whatever changed may be one of them
            text = texts.number(of: kind.elementsEqual("dataTable".utf8) ? HealCauses.anything : said)
        }
        source = HealFormulaSource(text: text, rows: 0, columns: 0)
        if isShared {
            guard let shared else { return false }
            self.shared[shared] = Master(row: row.number, column: cell.column, digest: own, text: text)
        } else if kind.elementsEqual("array".utf8) || kind.elementsEqual("dataTable".utf8) {
            guard let area, area.count == 1, arrays.count < Self.arrayLimit else { return false }
            if area[0].firstRow != area[0].lastRow || area[0].firstColumn != area[0].lastColumn {
                arrays.append((area[0], text))
            }
        }
        return true
    }
}

/// The texts of `xl/sharedStrings.xml`, each by its digest: a cell says a number, and Excel gives new ones.
final class HealStrings: XMLTagHandler {
    private static let names = ["sst", "si"].map { XMLName(.spreadsheetML, $0) }
    private static let vocabulary = XMLVocabulary(names)
    private let ids = names.map(vocabulary.id(of:))
    private(set) var digests: [HealDigest] = []
    private var scratch = L2Digest()
    private let fonts: [[UInt8]]
    private var rootTag: [UInt8] = []
    private static let phonetics = Array("phoneticPr".utf8)

    private init(_ fonts: [[UInt8]]) { self.fonts = fonts }

    /// The word alone in a text costs a second look, no more.
    private static func hasPhonetics(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        // `P` is rare in markup, and the word has one
        for index in bytes.indices.dropFirst(8).dropLast() where bytes[index] == UInt8(ascii: "P") {
            if bytes[(index - 8)...(index + 1)].elementsEqual(phonetics) { return true }
        }
        return false
    }

    static func read(
        _ part: PartName, in book: HealBook, fonts: [[UInt8]]
    ) throws(HealFailure) -> [HealDigest] {
        let handler = HealStrings(fonts)
        let source = try book.open(part)
        do throws(SpliceError) {
            let summary = try XMLTagWalk.run(
                handler, over: source, vocabulary: vocabulary, tracked: names, limits: book.limits)
            guard !summary.stoppedEarly else { throw .desync }
        } catch {
            if case .read(let reason) = error { throw HealFailure(part, book.side, reason) }
            throw book.failure(part, .unclear)
        }
        return handler.digests
    }

    func start(_ element: borrowing XMLStartElement, _ tag: XMLTagSpan, _ window: XMLTagWindow) -> XMLDirective {
        switch element.depth {
        case 0:
            rootTag = window.bytes(tag.range) ?? []
            return element.name == ids[0] ? .proceed : .stop
        default:
            if element.name == ids[1] { window.hold(from: tag.start) }
            return .skipChildren
        }
    }

    func end(_ name: XMLNameID?, _ element: XMLElementSpan, _ window: XMLTagWindow) -> XMLDirective {
        guard element.depth == 1, name == ids[1] else { return .proceed }
        // apart from every other value of a cell
        scratch.append([6])
        let hasFont = window.withBytes(element.content) { bytes in
            scratch.append(bytes)
            // most texts have no element but `t`
            return bytes.count >= Self.phonetics.count && Self.hasPhonetics(bytes)
        }
        if hasFont == true {
            _ = scratch.finish()
            guard let bytes = window.bytes(element.range), let tree = ElementTree(bytes, around: [rootTag]),
                tree.tops.count == 1, let said = HealCanonical(fonts: fonts).bytes(of: 0, in: tree)
            else { return .stop }
            scratch.append([10])
            scratch.append(said)
        }
        window.release()
        digests.append(HealDigest(scratch.finish() ?? []))
        return .proceed
    }
}
