import XLPackage

/// The sheet of changes as a part: what is compared, the colours, the table. All of it is text of the cells themselves
/// (`inlineStr`), so neither the strings of the book change nor can a text become a formula.
struct MarkChangesSheet {
    static let maximumRows = XMLCellAddress.maxRow
    /// Excel keeps no more links on a sheet; the rows after them have none.
    static let maximumLinks = 65_530
    /// Of the rows that stay on the screen when the table is scrolled.
    private static let maximumFrozenRows = 14

    struct Cell {
        let text: String
        let look: MarkStyles.Look
    }

    /// By row, from 1; an empty list is an empty row.
    private(set) var rows: [[Cell]] = []
    private(set) var links: [(row: Int, location: String)] = []
    private(set) var headerRow = 0
    /// Rows of the table that did not fit.
    private(set) var dropped = 0
    private let columnCount: Int
    private var widths: [Int]

    /// `sheets`: names a link may lead to.
    init(_ sheet: MarkedSheet, sheets: Set<String>) {
        columnCount = max(1, min(sheet.headers.count, XMLCellAddress.maxColumn))
        widths = [Int](repeating: 8, count: columnCount)
        for (number, line) in sheet.intro.enumerated() {
            add([Cell(text: line, look: MarkStyles.Look(font: number == 0 ? .title : .plain, wraps: false))])
        }
        let tones = CompareTone.allCases.filter { sheet.legend[$0] != nil }
        let legend = tones.map {
            Cell(text: sheet.legend[$0] ?? "", look: MarkStyles.Look(fill: .tone($0), wraps: false))
        }
        if !rows.isEmpty { add([]) }
        // one row: everything above the table stays on the screen, and a screen may be small
        if !legend.isEmpty, legend.count <= columnCount {
            measure(legend)
            add(legend)
        } else {
            for cell in legend { add([cell]) }
            if !legend.isEmpty { add([]) }
        }
        add(
            sheet.headers.prefix(columnCount).map {
                Cell(text: $0, look: MarkStyles.Look(font: .header, fill: .header))
            })
        headerRow = rows.count
        measure(rows[headerRow - 1])
        let room = Self.maximumRows - headerRow
        dropped = max(0, sheet.rows.count - room)
        rows.reserveCapacity(rows.count + sheet.rows.count - dropped)
        for row in sheet.rows.prefix(room) { add(row, sheets: sheets) }
    }

    private mutating func add(_ cells: [Cell]) { rows.append(cells) }

    private mutating func add(_ row: MarkedSheet.Row, sheets: Set<String>) {
        var isLinked = false
        if let link = row.link, sheets.contains(link.sheet), links.count < Self.maximumLinks {
            links.append((rows.count + 1, MarkText.location(link)))
            isLinked = true
        }
        let cells = row.cells.prefix(columnCount).enumerated().map { number, text in
            var look = MarkStyles.Look()
            if row.isHeading {
                look = MarkStyles.Look(font: number == 0 && isLinked ? .boldLink : .bold, wraps: number > 0)
            } else if number == 0, isLinked {
                look.font = .link
            }
            if number == 0, let tone = row.tone { look.fill = .tone(tone) }
            return Cell(text: text, look: look)
        }
        // a heading runs over the cells beside it
        if !row.isHeading { measure(cells) }
        add(cells)
    }

    private mutating func measure(_ cells: [Cell]) {
        for (column, cell) in cells.enumerated() where widths[column] < 60 {
            for line in cell.text.split(separator: "\n") { widths[column] = max(widths[column], line.prefix(60).count) }
        }
    }

    /// The text as the cell holds it, or nil where the cell is left out.
    static func content(_ cell: Cell) -> String? {
        let text = MarkText.fitted(cell.text)
        return text.isEmpty && cell.look == MarkStyles.Look() ? nil : text
    }

    /// - Parameter views: the windows of the book; every one needs its own view of the sheet.
    func part(styles: inout MarkStyles, isStrict: Bool, views: Int) throws(ExecutionError) -> [UInt8] {
        let lastColumn = CompareAddress.letters(columnCount)
        let whole = "A1:\(lastColumn)\(rows.count)"
        var out: [UInt8] = []
        func put(_ text: String) { out += Array(text.utf8) }
        put(MarkText.declaration)
        put("<worksheet xmlns=\"\(MarkText.namespace(isStrict: isStrict))\">")
        put("<sheetPr><pageSetUpPr fitToPage=\"1\"/></sheetPr><dimension ref=\"\(whole)\"/><sheetViews>")
        for view in 0..<max(1, min(views, 64)) {
            put("<sheetView tabSelected=\"1\" workbookViewId=\"\(view)\"")
            if headerRow <= Self.maximumFrozenRows, rows.count > headerRow {
                put(
                    """
                    ><pane ySplit="\(headerRow)" topLeftCell="A\(headerRow + 1)" activePane="bottomLeft" \
                    state="frozen"/><selection pane="bottomLeft" activeCell="A\(headerRow + 1)" \
                    sqref="A\(headerRow + 1)"/></sheetView>
                    """)
            } else {
                put("/>")
            }
        }
        put("</sheetViews><sheetFormatPr defaultRowHeight=\"15\"/><cols>")
        for (number, width) in widths.enumerated() {
            put("<col min=\"\(number + 1)\" max=\"\(number + 1)\" width=\"\(width + 3)\" customWidth=\"1\"/>")
        }
        put("</cols><sheetData>")
        var numbers: [MarkStyles.Look: Int] = [:]
        for (index, row) in rows.enumerated() {
            guard !row.isEmpty else { continue }
            put("<row r=\"\(index + 1)\">")
            for (column, cell) in row.enumerated() {
                guard let text = Self.content(cell) else { continue }
                let style: Int
                if let known = numbers[cell.look] {
                    style = known
                } else {
                    style = styles.index(of: cell.look)
                    numbers[cell.look] = style
                }
                put("<c r=\"\(CompareAddress.letters(column + 1))\(index + 1)\" s=\"\(style)\"")
                if text.isEmpty {
                    put("/>")
                    continue
                }
                guard let escaped = XMLEscape.text(MarkText.escaped(text)) else { throw .unwritable(reason: "text") }
                put(" t=\"inlineStr\"><is><t xml:space=\"preserve\">")
                out += escaped
                put("</t></is></c>")
            }
            put("</row>")
            if index % 4_096 == 0 { try Executor.checkCancellation() }
        }
        put("</sheetData>")
        if rows.count > headerRow, rows[headerRow - 1].count == columnCount {
            put("<autoFilter ref=\"A\(headerRow):\(lastColumn)\(rows.count)\"/>")
        }
        if !links.isEmpty {
            put("<hyperlinks>")
            for link in links {
                guard let location = XMLEscape.attribute(MarkText.escaped(link.location)) else {
                    throw .unwritable(reason: "text")
                }
                put("<hyperlink ref=\"A\(link.row)\" location=\"")
                out += location
                put("\"/>")
            }
            put("</hyperlinks>")
        }
        put("<pageMargins left=\"0.5\" right=\"0.5\" top=\"0.5\" bottom=\"0.5\" header=\"0.3\" footer=\"0.3\"/>")
        put("<pageSetup orientation=\"landscape\" fitToHeight=\"0\"/>")
        // numbers and dates are told as texts here, and that is no error
        put("<ignoredErrors><ignoredError sqref=\"\(whole)\" twoDigitTextYear=\"1\" numberStoredAsText=\"1\"/>")
        put("</ignoredErrors></worksheet>")
        return out
    }
}
