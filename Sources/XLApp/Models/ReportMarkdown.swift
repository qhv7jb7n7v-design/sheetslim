/// The Markdown our own renderers write, read back for the PDF: headings, paragraphs, lists by indentation, quotes,
/// tables, bold and code. Not a general parser: everything else is plain text, so text of a workbook, which comes
/// escaped (`TextSafety.markdown`), can't become a heading, a cell or a link here.
enum ReportMarkdown {
    struct Run: Equatable {
        var text: String
        var isBold = false
        var isCode = false
    }

    enum Alignment: Equatable { case leading, trailing }

    enum Line: Equatable {
        case blank
        case heading(level: Int, [Run])
        case paragraph([Run])
        case item(depth: Int, [Run])
        case quote([Run])
        case row([[Run]])
        /// The second line of a table.
        case ruler([Alignment])
    }

    /// Lines as they stand in the text; by bytes, for a mark at the start of a line must not hide the break before it.
    static func lines(of markdown: String) -> [Substring] {
        markdown.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map(Substring.init)
    }

    /// Whether the line says something: neither empty nor the ruler of a table.
    static func hasContent(_ line: Substring) -> Bool {
        line.utf8.contains { !" |-:".utf8.contains($0) }
    }

    /// The words of the heading the report begins with.
    static func title(of markdown: String) -> String {
        let first = markdown.utf8.prefix { $0 != UInt8(ascii: "\n") }
        guard case .heading(_, let runs) = parse(Substring(first)) else { return "" }
        return runs.map(\.text).joined()
    }

    static func parse(_ line: Substring) -> Line {
        let indent = line.utf8.prefix { $0 == UInt8(ascii: " ") }.count
        let rest = line.dropFirst(indent)
        guard let first = rest.unicodeScalars.first else { return .blank }
        switch first {
        case "#":
            let level = rest.utf8.prefix { $0 == UInt8(ascii: "#") }.count
            if level <= 6, rest.dropFirst(level).unicodeScalars.first == " " {
                return .heading(level: level, runs(rest.dropFirst(level + 1)))
            }
        case ">" where rest.unicodeScalars.dropFirst().first == " ":
            return .quote(runs(Substring(rest.unicodeScalars.dropFirst(2))))
        case "-" where rest.unicodeScalars.dropFirst().first == " ":
            return .item(depth: indent / 2, runs(Substring(rest.unicodeScalars.dropFirst(2))))
        case "|":
            let cells = cells(rest)
            return ruler(cells).map(Line.ruler) ?? .row(cells.map(runs))
        default: break
        }
        return .paragraph(runs(rest))
    }

    private static func cells(_ line: Substring) -> [Substring] {
        let scalars = line.unicodeScalars
        var (cells, isEscaped): ([Substring], Bool) = ([], false)
        var start = scalars.index(after: scalars.startIndex)
        for index in scalars.indices.dropFirst() {
            if isEscaped {
                isEscaped = false
            } else if scalars[index] == "\\" {
                isEscaped = true
            } else if scalars[index] == "|" {
                cells.append(trimmed(line[start..<index]))
                start = scalars.index(after: index)
            }
        }
        let tail = trimmed(line[start...])
        return tail.isEmpty ? cells : cells + [tail]
    }

    private static func trimmed(_ text: Substring) -> Substring {
        var scalars = text.unicodeScalars
        while scalars.first == " " { scalars.removeFirst() }
        while scalars.last == " " { scalars.removeLast() }
        return Substring(scalars)
    }

    private static func ruler(_ cells: [Substring]) -> [Alignment]? {
        guard !cells.isEmpty, cells.allSatisfy({ $0.hasPrefix("--") && $0.utf8.allSatisfy { "-:".utf8.contains($0) } })
        else { return nil }
        return cells.map { $0.hasSuffix(":") ? .trailing : .leading }
    }

    /// Bold and code; a backslash before a sign of ASCII leaves the sign.
    static func runs(_ text: Substring) -> [Run] {
        let scalars = Array(text.unicodeScalars)
        var (runs, current): ([Run], String.UnicodeScalarView) = ([], .init())
        var (isBold, index) = (false, 0)
        func close() {
            if !current.isEmpty { runs.append(Run(text: String(current), isBold: isBold)) }
            current = .init()
        }
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\\", index + 1 < scalars.count, isSign(scalars[index + 1]) {
                current.append(scalars[index + 1])
                index += 2
            } else if scalar == "`", let end = scalars[(index + 1)...].firstIndex(of: "`") {
                close()
                var code = String.UnicodeScalarView()
                code.append(contentsOf: scalars[(index + 1)..<end])
                runs.append(Run(text: String(code), isBold: isBold, isCode: true))
                index = end + 1
            } else if scalar == "*", index + 1 < scalars.count, scalars[index + 1] == "*" {
                close()
                isBold.toggle()
                index += 2
            } else {
                current.append(scalar)
                index += 1
            }
        }
        close()
        return runs
    }

    private static func isSign(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x21...0x2F, 0x3A...0x40, 0x5B...0x60, 0x7B...0x7E: true
        default: false
        }
    }
}
