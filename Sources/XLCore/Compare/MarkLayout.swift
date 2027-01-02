import XLPackage

/// Where the rows and columns of a sheet are, in pixels of 1/96 inch: a note is anchored to them, so without their sizes
/// its box would be a line in a sheet of narrow columns. Widths are for a digit 7 pixels wide (Calibri 11); with another
/// font of the book the box comes out a little wider or narrower.
struct MarkLayout {
    private static func main(_ local: String) -> XMLName { XMLName(.spreadsheetML, local) }
    private static func plain(_ local: String) -> XMLName { XMLName(nil, local) }
    static let names =
        ["sheetFormatPr", "col", "mergeCell"].map(main)
        + [
            "defaultColWidth", "baseColWidth", "defaultRowHeight", "zeroHeight", "min", "max", "width", "hidden", "ht",
            "ref",
        ].map(plain)

    private let ids: [String: XMLNameID]
    private let height: XMLNameID?
    private let hidden: XMLNameID?
    private let format: XMLNameID?
    private let column: XMLNameID?
    private let merge: XMLNameID?

    private var columnWidth = 64
    private var rowHeight = 20
    private var columns: [(range: ClosedRange<Int>, width: Int)] = []
    /// Rows with a height of their own.
    private var rows: [(row: Int, height: Int)] = []
    private(set) var merges: [GridArea] = []
    /// A merged area that is no area: what it covers is not known.
    private(set) var hasBadMerge = false

    /// Of every column, and the end of the last one.
    private var columnStarts: [Int] = []
    /// By the place in `rows`: how much longer all rows up to this one are than rows without a height of their own.
    private var surplus: [Int] = []

    init(_ vocabulary: XMLVocabulary) {
        var ids: [String: XMLNameID] = [:]
        for name in Self.names where name.namespace == nil { ids[name.localName] = vocabulary.id(of: name) }
        self.ids = ids
        height = ids["ht"]
        hidden = ids["hidden"]
        format = vocabulary.id(of: Self.main("sheetFormatPr"))
        column = vocabulary.id(of: Self.main("col"))
        merge = vocabulary.id(of: Self.main("mergeCell"))
    }

    // MARK: reading

    private func text(_ attribute: String, _ element: borrowing XMLStartElement) -> String? {
        ids[attribute].flatMap { element.attribute($0) }?.trimmed
    }

    private func number(_ attribute: String, _ element: borrowing XMLStartElement) -> Double? {
        text(attribute, element).flatMap { Double($0) }.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    /// Any element outside the cells.
    mutating func add(_ name: XMLNameID, _ element: borrowing XMLStartElement) {
        if name == merge {
            if let area = text("ref", element).flatMap({ GridArea($0) }) {
                merges.append(area)
            } else {
                hasBadMerge = true
            }
        } else if name == column {
            guard let first = text("min", element).flatMap({ Int($0) }),
                let last = text("max", element).flatMap({ Int($0) }), 1 <= first, first <= last,
                first <= XMLCellAddress.maxColumn
            else { return }
            let isHidden = ["1", "true"].contains(text("hidden", element))
            // without a width Excel takes the column for a hidden one
            let width = isHidden ? 0 : number("width", element).map(Self.pixels(ofWidth:)) ?? 0
            columns.append((first...min(last, XMLCellAddress.maxColumn), width))
        } else if name == format {
            if let width = number("defaultColWidth", element) {
                columnWidth = Self.pixels(ofWidth: width)
            } else if let base = number("baseColWidth", element) {
                columnWidth = Int(min(base, 255)) * 7 + 5
            }
            if let height = number("defaultRowHeight", element) { rowHeight = Self.pixels(ofHeight: height) }
            if ["1", "true"].contains(text("zeroHeight", element)) { rowHeight = 0 }
        }
    }

    mutating func addRow(_ row: Int64, _ element: borrowing XMLStartElement) {
        guard let height, let hidden, element.attributeCount > 0, 1...Int64(XMLCellAddress.maxRow) ~= row else {
            return
        }
        if let value = element.attribute(hidden), ["1", "true"].contains(value.trimmed) {
            rows.append((Int(row), 0))
        } else if let points = number("ht", element) {
            rows.append((Int(row), Self.pixels(ofHeight: points)))
        } else if rowHeight == 0, element.hasAttribute(height) == false {
            // all others are hidden, this one is there
            rows.append((Int(row), 20))
        }
    }

    /// 18.3.1.13, `width`
    private static func pixels(ofWidth width: Double) -> Int { Int((256 * min(width, 255) + 18) / 256 * 7) }
    private static func pixels(ofHeight points: Double) -> Int { Int((min(points, 409.5) * 4 / 3).rounded()) }

    mutating func finish() {
        guard columnStarts.isEmpty else { return }
        var widths = [Int](repeating: columnWidth, count: XMLCellAddress.maxColumn)
        // of ranges that overlap, which is no sheet of Excel, a few at most are worth the time
        for (range, width) in columns.prefix(XMLCellAddress.maxColumn) {
            for column in range { widths[column - 1] = width }
        }
        columnStarts = [0]
        columnStarts.reserveCapacity(widths.count + 1)
        var position = 0
        for width in widths {
            position += width
            columnStarts.append(position)
        }
        if !zip(rows, rows.dropFirst()).allSatisfy({ $0.row < $1.row }) {
            let heights = Dictionary(rows.map { ($0.row, $0.height) }, uniquingKeysWith: { $1 })
            rows = heights.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
        }
        var total = 0
        surplus = rows.map { row in
            total += row.height - rowHeight
            return total
        }
    }

    // MARK: places, all numbers from 0

    private func start(ofColumn column: Int) -> Int { columnStarts.indices.contains(column) ? columnStarts[column] : 0 }

    private func start(ofRow row: Int) -> Int {
        // the rows before it with a height of their own
        let known = Self.first(in: 0..<rows.count) { rows[$0].row > row } - 1
        return row * rowHeight + (known >= 0 ? surplus[known] : 0)
    }

    /// The first number of a range that fits, if all after it do; the end of the range if none does.
    private static func first(in range: Range<Int>, where fits: (Int) -> Bool) -> Int {
        var (low, high) = (range.lowerBound, range.upperBound)
        while low < high {
            let middle = (low + high) / 2
            if fits(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    struct Box {
        struct Corner {
            let column, columnOffset, row, rowOffset: Int
        }
        let first, last: Corner
        let left, top, width, height: Int
    }

    private func corner(x: Int, y: Int) -> Corner {
        // the last one that begins there: those before it are hidden
        let column = max(0, Self.first(in: 0..<XMLCellAddress.maxColumn) { start(ofColumn: $0) > x } - 1)
        let row = max(0, Self.first(in: 0..<XMLCellAddress.maxRow) { start(ofRow: $0) > y } - 1)
        return Corner(
            column: column, columnOffset: max(0, x - start(ofColumn: column)), row: row,
            rowOffset: max(0, y - start(ofRow: row)))
    }
    private typealias Corner = Box.Corner

    /// A box of this size beside the cell, where Excel would put it: to the right and a little higher, or to the left
    /// where the sheet ends. `lastColumn`: of the merged area the cell begins.
    func box(row: Int, column: Int, lastColumn: Int, width: Int, height: Int) -> Box {
        let right = start(ofColumn: XMLCellAddress.maxColumn) - 1
        let bottom = start(ofRow: XMLCellAddress.maxRow) - 1
        let (width, height) = (min(width, max(right, 0)), min(height, max(bottom, 0)))
        var left = start(ofColumn: lastColumn + 1) + 15
        if left + width > right { left = start(ofColumn: column) - 15 - width }
        if left < 0 { left = max(0, right - width) }
        let top = max(0, min(start(ofRow: row) - 10, bottom - height))
        return Box(
            first: corner(x: left, y: top), last: corner(x: left + width, y: top + height), left: left, top: top,
            width: width, height: height)
    }
}
