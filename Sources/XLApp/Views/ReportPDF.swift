import CoreText
import Foundation
import XLReport

/// A report as a PDF (design 10.2, З-8): A4, text that can be selected, tables that go on over pages under their
/// header, the number of the page. Drawn by CoreText into a context of its own, so it may run on any thread. There is
/// nothing to click in it: no link is ever written.
enum ReportPDF {
    /// What goes in, in lines and bytes of the Markdown: a longer report would take minutes to draw and thousands of
    /// pages nobody reads. The PDF says how much is not there.
    struct Limit {
        var lines = 20_000
        var bytes = 6_000_000
    }

    static func data(
        markdown: String, title: String, language: ReportLanguage = Localizer.app.language, limit: Limit = Limit()
    ) throws -> Data {
        let lines = ReportMarkdown.lines(of: markdown)
        let shown = shownCount(lines, limit)
        let missing = lines[shown...].count(where: ReportMarkdown.hasContent)
        let localizer = Localizer(language: language)
        let cut = missing == 0 ? nil : localizer.string(UIKey.exportPdfCut.rawValue, [.integer(Int64(missing))])
        let pages = try PDFPages(title: TextSafety.line(title)) {
            localizer.string(UIKey.exportPdfPage.rawValue, [.integer(Int64($0))])
        }
        var writer = PDFWriter(pages: pages)
        var isNoteDue = cut != nil
        for line in lines[..<shown] {
            autoreleasepool {
                let parsed = ReportMarkdown.parse(line)
                // said at the top too, right under the title: nobody has to reach the last page to learn it
                if isNoteDue, parsed != .blank {
                    if case .heading(level: 1, _) = parsed {
                    } else if let cut {
                        writer.add(.quote([.init(text: cut)]))
                        isNoteDue = false
                    }
                }
                writer.add(parsed)
            }
        }
        if let cut { writer.add(.quote([.init(text: cut)])) }
        writer.finish()
        return pages.close()
    }

    private static func shownCount(_ lines: [Substring], _ limit: Limit) -> Int {
        var bytes = 0
        for (index, line) in lines.enumerated() {
            bytes += line.utf8.count
            if index >= limit.lines || bytes > limit.bytes { return index }
        }
        return lines.count
    }
}

/// The sheets of paper: where the next line goes, the line at the foot, the end.
private final class PDFPages {
    static let size = CGSize(width: 595.28, height: 841.89)
    static let margin: CGFloat = 48
    static let width = size.width - 2 * margin
    private static let top = size.height - 48
    private static let bottom: CGFloat = 56
    static let height = top - bottom

    let context: CGContext
    private let output: NSMutableData
    private let title: String
    private let pageText: (Int) -> String
    private var number = 0
    /// The upper edge of what comes next.
    private(set) var y = top

    var room: CGFloat { y - Self.bottom }
    var isAtTop: Bool { y == Self.top }

    init(title: String, pageText: @escaping (Int) -> String) throws {
        let output = NSMutableData()
        var box = CGRect(origin: .zero, size: Self.size)
        let info = [kCGPDFContextTitle: title, kCGPDFContextCreator: "SheetSlim"] as CFDictionary
        guard let consumer = CGDataConsumer(data: output),
            let context = CGContext(consumer: consumer, mediaBox: &box, info)
        else { throw ExportError.pdf }
        (self.output, self.context, self.title, self.pageText) = (output, context, title, pageText)
        open()
    }

    private func open() {
        number += 1
        y = Self.top
        context.beginPDFPage(nil)
        context.textMatrix = .identity
    }

    private func endPage() {
        let style = PDFStyle(size: 8, isBold: false, color: PDFStyle.gray)
        let foot: CGFloat = 32
        let page = PDFText.line(pageText(number), style)
        let pageWidth = CTLineGetTypographicBounds(page, nil, nil, nil)
        draw(page, x: Self.size.width - Self.margin - pageWidth, baseline: foot)
        let name = PDFText.line(title, style)
        let end = PDFText.line("\u{2026}", style)
        if let short = CTLineCreateTruncatedLine(name, Self.width - pageWidth - 24, .middle, end) {
            draw(short, x: Self.margin, baseline: foot)
        }
        context.endPDFPage()
    }

    func turn() {
        endPage()
        open()
    }

    func move(_ height: CGFloat) { y -= height }

    func draw(_ line: CTLine, x: CGFloat, baseline: CGFloat) {
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, context)
    }

    func fill(_ rect: CGRect, _ color: CGColor) {
        context.setFillColor(color)
        context.fill(rect)
    }

    func close() -> Data {
        endPage()
        context.closePDF()
        return output as Data
    }
}

private struct PDFStyle {
    // on white paper in both themes; the gray is 7 : 1
    static let black = CGColor(gray: 0.1, alpha: 1)
    static let gray = CGColor(gray: 0.35, alpha: 1)
    static let rule = CGColor(gray: 0.82, alpha: 1)
    static let band = CGColor(gray: 0.94, alpha: 1)

    let plain: [CFString: Any]
    let bold: [CFString: Any]
    let code: [CFString: Any]
    let lineHeight: CGFloat
    let ascent: CGFloat
    let isBold: Bool

    init(size: CGFloat, isBold: Bool, color: CGColor = black) {
        func attributes(_ name: String, _ size: CGFloat) -> [CFString: Any] {
            // no ligatures: text that is copied or searched has the letters of the report
            [
                kCTFontAttributeName: CTFontCreateWithName(name as CFString, size, nil),
                kCTForegroundColorAttributeName: color, kCTLigatureAttributeName: 0,
            ]
        }
        plain = attributes("HelveticaNeue", size)
        bold = attributes("HelveticaNeue-Bold", size)
        code = attributes("Menlo-Regular", size * 0.9)
        lineHeight = (size * 1.36).rounded(.up)
        ascent = size * 1.02
        self.isBold = isBold
    }
}

private enum PDFText {
    static func line(_ text: String, _ style: PDFStyle) -> CTLine {
        CTLineCreateWithAttributedString(attributed([.init(text: text)], style))
    }

    static func attributed(_ runs: [ReportMarkdown.Run], _ style: PDFStyle) -> CFAttributedString {
        let result = NSMutableAttributedString()
        for run in runs {
            let attributes = run.isCode ? style.code : run.isBold || style.isBold ? style.bold : style.plain
            // the text has been through it once; here it must not depend on who wrote the Markdown
            if let piece = CFAttributedStringCreate(
                nil, TextSafety.line(run.text) as CFString, attributes as CFDictionary)
            {
                result.append(piece)
            }
        }
        return result
    }

    /// Lines no wider than `width`; a word that is too long breaks inside.
    static func wrapped(_ runs: [ReportMarkdown.Run], _ style: PDFStyle, _ width: CGFloat) -> [CTLine] {
        let text = attributed(runs, style)
        let length = CFAttributedStringGetLength(text)
        guard length > 0 else { return [] }
        let whole = CTLineCreateWithAttributedString(text)
        if CTLineGetTypographicBounds(whole, nil, nil, nil) <= width { return [whole] }
        let setter = CTTypesetterCreateWithAttributedString(text)
        var (lines, start): ([CTLine], CFIndex) = ([], 0)
        while start < length {
            let count = max(1, CTTypesetterSuggestLineBreak(setter, start, width))
            lines.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
            start += count
        }
        return lines
    }

    static func width(_ runs: [ReportMarkdown.Run], _ style: PDFStyle) -> CGFloat {
        CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed(runs, style)), nil, nil, nil)
    }

    /// Of the longest word.
    static func wordWidth(_ runs: [ReportMarkdown.Run], _ style: PDFStyle) -> CGFloat {
        runs.reduce(0) { widest, run in
            let word = run.text.split(separator: " ").max { $0.utf16.count < $1.utf16.count }
            guard let word else { return widest }
            return max(widest, width([.init(text: String(word), isBold: run.isBold, isCode: run.isCode)], style))
        }
    }
}

/// Puts the lines of a report on the pages. Of a table it holds only the first rows, to choose the columns by them.
private struct PDFWriter {
    private static let sample = 200

    private let pages: PDFPages
    private let body = PDFStyle(size: 9.5, isBold: false)
    private let quote = PDFStyle(size: 9.5, isBold: false, color: PDFStyle.gray)
    private let cell = PDFStyle(size: 8.5, isBold: false)
    private let head = PDFStyle(size: 8.5, isBold: true)
    private let headings = [18, 13, 11, 9.5].map { PDFStyle(size: $0, isBold: true) }

    private var table: Table?
    private var isInList = false

    private struct Table {
        let header: [[ReportMarkdown.Run]]
        var alignments: [ReportMarkdown.Alignment] = []
        var waiting: [[[ReportMarkdown.Run]]] = []
        /// Empty until the columns are chosen.
        var columns: [CGFloat] = []
        var headerLines: [[CTLine]] = []
    }

    init(pages: PDFPages) { self.pages = pages }

    mutating func add(_ line: ReportMarkdown.Line) {
        switch line {
        case .row(let cells):
            addRow(cells)
            return
        case .ruler(let alignments):
            table?.alignments = alignments
            return
        default: closeTable()
        }
        // what follows a list stands apart from it
        if isInList, line == .blank { pages.move(4) }
        if case .item = line { isInList = true } else { isInList = false }
        switch line {
        case .heading(let level, let runs):
            let style = headings[min(level, headings.count) - 1]
            // a heading is not left alone at the foot of a page
            if pages.room < 90 { pages.turn() }
            if !pages.isAtTop { pages.move(level <= 2 ? 16 : 10) }
            put(runs, style, indent: 0)
            pages.move(level <= 2 ? 6 : 4)
        case .paragraph(let runs):
            put(runs, body, indent: 0)
            pages.move(5)
        case .item(let depth, let runs):
            let indent = CGFloat(min(depth, 8)) * 14
            put(runs, body, indent: indent + 12, mark: depth == 0 ? "\u{2022}" : "\u{2013}")
            pages.move(2)
        case .quote(let runs):
            pages.move(2)
            put(runs, quote, indent: 12, hasBar: true)
            pages.move(8)
        case .blank, .row, .ruler: break
        }
    }

    mutating func finish() { closeTable() }

    private func put(
        _ runs: [ReportMarkdown.Run], _ style: PDFStyle, indent: CGFloat, mark: String? = nil, hasBar: Bool = false
    ) {
        let lines = PDFText.wrapped(runs, style, PDFPages.width - indent)
        for (index, line) in lines.enumerated() {
            if pages.room < style.lineHeight { pages.turn() }
            if hasBar {
                pages.fill(
                    CGRect(x: PDFPages.margin, y: pages.y - style.lineHeight, width: 2, height: style.lineHeight),
                    PDFStyle.rule)
            }
            if index == 0, let mark {
                pages.draw(
                    PDFText.line(mark, style), x: PDFPages.margin + indent - 10, baseline: pages.y - style.ascent)
            }
            pages.draw(line, x: PDFPages.margin + indent, baseline: pages.y - style.ascent)
            pages.move(style.lineHeight)
        }
    }

    // MARK: tables

    private static let padding = CGSize(width: 5, height: 3)

    private mutating func addRow(_ cells: [[ReportMarkdown.Run]]) {
        guard table != nil else {
            table = Table(header: cells)
            return
        }
        if table?.columns.isEmpty == false {
            if let table { draw(cells, of: table) }
            return
        }
        table?.waiting.append(cells)
        if let count = table?.waiting.count, count >= Self.sample { startTable() }
    }

    private mutating func closeTable() {
        startTable()
        if table != nil { pages.move(10) }
        table = nil
    }

    /// The columns are known: the header and the rows that waited.
    private mutating func startTable() {
        guard var table, table.columns.isEmpty else { return }
        table.columns = columns(of: table)
        table.headerLines = zip(table.header, table.columns).map {
            PDFText.wrapped($0, head, $1 - 2 * Self.padding.width)
        }
        // the header and at least one row
        if pages.room < height(table.headerLines) + 40 { pages.turn() }
        drawHeader(table)
        for cells in table.waiting { draw(cells, of: table) }
        table.waiting = []
        self.table = table
    }

    /// As wide as their text when it fits; else no narrower than the longest word, and the rest by need.
    private func columns(of table: Table) -> [CGFloat] {
        let count = max(1, table.header.count)
        var (words, texts) = ([CGFloat](repeating: 0, count: count), [CGFloat](repeating: 0, count: count))
        for (row, style) in [(table.header, head)] + table.waiting.map({ ($0, cell) }) {
            for (index, runs) in row.prefix(count).enumerated() {
                words[index] = max(words[index], PDFText.wordWidth(runs, style))
                texts[index] = max(texts[index], PDFText.width(runs, style))
            }
        }
        let room = PDFPages.width - CGFloat(count) * 2 * Self.padding.width
        let wanted = texts.map { min($0 + 1, room) }
        let total = wanted.reduce(0, +)
        let inner: [CGFloat]
        if total <= room {
            // the spare width goes to all alike
            inner = wanted.map { $0 + (room - total) / CGFloat(count) }
        } else {
            let most = room / CGFloat(count) * 1.3
            var least = words.map { min($0 + 1, most) }
            let taken = least.reduce(0, +)
            if taken > room { least = least.map { $0 * room / taken } }
            let needs = zip(wanted, least).map { max(0, $0 - $1).squareRoot() }
            let need = max(1, needs.reduce(0, +))
            let spare = max(0, room - least.reduce(0, +))
            inner = zip(least, needs).map { $0 + spare * $1 / need }
        }
        return inner.map { $0 + 2 * Self.padding.width }
    }

    private func height(_ cells: [[CTLine]]) -> CGFloat {
        CGFloat(max(1, cells.map(\.count).max() ?? 1)) * cell.lineHeight + 2 * Self.padding.height
    }

    private func drawHeader(_ table: Table) {
        let height = height(table.headerLines)
        pages.fill(
            CGRect(x: PDFPages.margin, y: pages.y - height, width: PDFPages.width, height: height), PDFStyle.band)
        draw(table.headerLines, from: 0, count: Int.max, of: table)
    }

    private func draw(_ cells: [[ReportMarkdown.Run]], of table: Table) {
        let lines = zip(cells, table.columns).map { PDFText.wrapped($0, cell, $1 - 2 * Self.padding.width) }
        let count = max(1, lines.map(\.count).max() ?? 1)
        var start = 0
        // a header that fills half a page is not worth repeating
        let repeats = height(table.headerLines) < PDFPages.height / 3
        while start < count {
            let room = Int((pages.room - 2 * Self.padding.height) / cell.lineHeight)
            // a row that fits a page stays whole; of a longer one each page takes what it can
            let fits = room >= count - start || (height(lines) > PDFPages.height / 2 && room >= 3)
            if !fits {
                pages.turn()
                if repeats { drawHeader(table) }
                continue
            }
            draw(lines, from: start, count: room, of: table)
            start += room
        }
        pages.fill(
            CGRect(x: PDFPages.margin, y: pages.y, width: PDFPages.width, height: 0.5), PDFStyle.rule)
    }

    /// A piece of a row: of every cell the lines from `start`.
    private func draw(_ cells: [[CTLine]], from start: Int, count: Int, of table: Table) {
        var (x, tallest) = (PDFPages.margin, 1)
        for (index, lines) in cells.enumerated() {
            let shown = lines.dropFirst(start).prefix(count)
            tallest = max(tallest, shown.count)
            let isTrailing = index < table.alignments.count && table.alignments[index] == .trailing
            for (row, line) in shown.enumerated() {
                let left =
                    isTrailing
                    ? x + table.columns[index] - Self.padding.width
                        - (CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
                    : x + Self.padding.width
                let top = pages.y - Self.padding.height - CGFloat(row) * cell.lineHeight
                pages.draw(line, x: left, baseline: top - cell.ascent)
            }
            x += table.columns[index]
        }
        pages.move(CGFloat(tallest) * cell.lineHeight + 2 * Self.padding.height)
    }
}
