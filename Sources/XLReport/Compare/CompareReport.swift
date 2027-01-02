import XLCore

/// The report of `xlopt compare` and of "Save the Report…" (design 10.1, section 7). Unlike the other reports it holds
/// what is in the cells: without that it would say nothing. It says so itself, in both formats.
public struct CompareReport: Encodable, Sendable {
    public static let version = 1

    public let compareReportVersion: Int
    public let xloptVersion: String
    /// For a program that passes reports on.
    public let containsWorkbookData: Bool
    public let old: ComparisonBook
    public let new: ComparisonBook
    public let diff: BookDiff

    public init(xloptVersion: String, old: ComparisonBook, new: ComparisonBook, diff: BookDiff) {
        compareReportVersion = Self.version
        self.xloptVersion = xloptVersion
        containsWorkbookData = true
        self.old = old
        self.new = new
        self.diff = diff
    }
}

public struct CompareRenderer: Sendable {
    private let language: ReportLanguage

    public init(language: ReportLanguage) { self.language = language }

    /// Of one sheet; the JSON has all.
    static let lineLimit = 2_000
    /// Nobody typed them: a few show what they look like.
    static let recalculatedLimit = 20

    /// Markdown.
    public func render(_ report: CompareReport) -> String {
        let wording = CompareWording(language)
        let words = wording.words(report.diff, foldsRemoved: false)
        func text(_ key: String, _ values: String...) -> String {
            TextSafety.markdown(
                wording.localizer.string("compare." + key, values.map { .literal($0) }))
        }
        func name(_ book: ComparisonBook) -> String {
            TextSafety.line(book.name.value)
                + (book.size.map { " (" + wording.localizer.byteCount($0) + ")" } ?? "")
        }
        var lines = ["# " + text("report.title"), "", "> " + text("report.warning"), ""]
        lines += ["- " + text("report.old", name(report.old)), "- " + text("report.new", name(report.new)), ""]
        lines += ["**" + TextSafety.markdown(words.title) + "**", ""]
        for line in [words.summary, words.recalculated].compactMap(\.self) + words.cautions {
            lines += [TextSafety.markdown(line), ""]
        }
        lines += [TextSafety.markdown(words.notCompared), ""]
        for section in words.sections where !section.lines.isEmpty || section.cut != nil {
            lines += ["## " + TextSafety.markdown(section.title), "", TextSafety.markdown(section.summary), ""]
            let edits = section.lines.filter { $0.group != .recalculated }
            let results = section.lines.filter { $0.group == .recalculated }
            lines += table(edits.prefix(Self.lineLimit), wording)
            if !results.isEmpty {
                lines += ["### " + text("report.recalculated"), ""]
                lines += table(results.prefix(Self.recalculatedLimit), wording)
            }
            var left = section.missing
            left.edits += edits.dropFirst(Self.lineLimit).reduce(0) { $0 + $1.changes }
            left.recalculated += max(0, results.count - Self.recalculatedLimit)
            if let cut = wording.cut(left) { lines += [TextSafety.markdown(cut), ""] }
        }
        let same = words.sections.filter { $0.lines.isEmpty && $0.cut == nil && $0.id > 0 }
            .filter { !report.diff.sheets[$0.id - 1].isOpaque }
        if !same.isEmpty {
            lines += [text("report.unchanged", same.map(\.title).joined(separator: ", ")), ""]
        }
        for section in words.sections
        where section.id > 0 && section.lines.isEmpty && report.diff.sheets[section.id - 1].isOpaque {
            lines += [TextSafety.markdown(section.title + ": " + section.summary), ""]
        }
        if !report.diff.objects.isEmpty { lines += [text("report.objects"), ""] }
        if language == .ru, words.showsFormulas { lines += [text("report.formulas"), ""] }
        return lines.joined(separator: "\n")
    }

    private func table(_ lines: ArraySlice<CompareLine>, _ wording: CompareWording) -> [String] {
        guard !lines.isEmpty else { return [] }
        let headers = ["place", "what", "before", "after", "context"]
        func row(_ cells: [String?]) -> String {
            "| " + cells.map { $0.map(TextSafety.markdown) ?? "" }.joined(separator: " | ") + " |"
        }
        return [row(headers.map { wording.string("header.\($0)") }), "|" + headers.map { _ in " --- |" }.joined()]
            + lines.map { row([$0.place, $0.what, $0.before, $0.after, $0.context]) } + [""]
    }
}
