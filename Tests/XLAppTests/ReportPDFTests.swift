import Foundation
import PDFKit
import Testing
import XLReport

@testable import XLApp

/// The words of all pages, a line break being a space: a long line is broken on the page.
func pdfText(_ data: Data) -> String {
    (PDFDocument(data: data)?.string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

private func document(_ markdown: String, limit: ReportPDF.Limit = .init()) throws -> PDFDocument {
    let data = try ReportPDF.data(markdown: markdown, title: "Смета.xlsx", language: .ru, limit: limit)
    return try #require(PDFDocument(data: data))
}

private func words(_ document: PDFDocument) -> String {
    (document.string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

private func row(_ cells: String...) -> String {
    "| " + cells.map(TextSafety.markdown).joined(separator: " | ") + " |"
}

@Suite struct ReportMarkdownTests {
    private typealias Run = ReportMarkdown.Run

    @Test func theBlocksOfOurReports() {
        #expect(ReportMarkdown.parse("") == .blank)
        #expect(ReportMarkdown.parse("### Формулы") == .heading(level: 3, [Run(text: "Формулы")]))
        #expect(ReportMarkdown.parse("> Осторожно") == .quote([Run(text: "Осторожно")]))
        #expect(
            ReportMarkdown.parse("  - **Что делать**") == .item(depth: 1, [Run(text: "Что делать", isBold: true)]))
        #expect(
            ReportMarkdown.parse("- `A-02.x` — 5")
                == .item(
                    depth: 0, [Run(text: "A-02.x", isCode: true), Run(text: " — 5")]))
        #expect(ReportMarkdown.parse("| --- | ---: |") == .ruler([.leading, .trailing]))
        #expect(
            ReportMarkdown.parse("| a |  | c |") == .row([[Run(text: "a")], [], [Run(text: "c")]]))
    }

    /// Text of a workbook is text, whatever signs are in it.
    @Test(arguments: [
        "a|b", "**b**", "# h", "<a href=\"x\">", "[x](http://example.com)", "`c`", "\\|", "\\", "- x", "> q", "| --- |",
        "www.example.com", "&amp;", "~~s~~", "_i_", "e\u{301}|\u{301}", "👩‍👩‍👧 | 中文",
    ])
    func escapedTextComesBackAsItWas(text: String) {
        let escaped = TextSafety.markdown(text)
        #expect(ReportMarkdown.runs(Substring(escaped)) == [Run(text: text)])
        #expect(ReportMarkdown.parse(Substring(row(text, "b"))) == .row([[Run(text: text)], [Run(text: "b")]]))
    }
}

@Suite struct ReportPDFTests {
    @Test func theTextOfAReportCanBeReadAndSelected() throws {
        let pdf = try document(
            """
            # Отчёт анализа SheetSlim

            > Просмотрите его

            - Имя: Смета.xlsx
              - **Чем грозит**

            | Лист | Вес |
            | --- | ---: |
            | Данные | 41,4 КБ |
            """)
        #expect(pdf.pageCount == 1)
        let text = words(pdf)
        for part in [
            "Отчёт анализа SheetSlim", "Просмотрите его", "Имя: Смета.xlsx", "Чем грозит", "Лист", "Данные", "41,4 КБ",
            "Страница 1",
        ] { #expect(text.contains(part), "\(part) in \(text)") }
        #expect(!text.contains("**") && !text.contains("|") && !text.contains("---"))
        let size = try #require(pdf.page(at: 0)).bounds(for: .mediaBox).size
        #expect(abs(size.width - 595.28) < 0.1 && abs(size.height - 841.89) < 0.1)
        #expect(pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Смета.xlsx")
    }

    @Test func theSystemsWordsForAFailureAreOurs() {
        for language in ReportLanguage.allCases {
            let words = ReportWriter.failureText(ExportError.pdf, localizer: Localizer(language: language))
            #expect(words.contains("Markdown") && !words.contains("ui."))
        }
    }

    /// Every row is there, and every page of the table begins with its header.
    @Test func aTableGoesOnUnderItsHeader() throws {
        let rows = (1...400).map { row("Лист\($0)", "значение-\($0)") }
        let pdf = try document((["# T", "", row("Место", "Было"), "| --- | --- |"] + rows).joined(separator: "\n"))
        let text = words(pdf)
        for number in 1...400 { #expect(text.contains("Лист\(number) значение-\(number)"), "\(number)") }
        #expect((8...14).contains(pdf.pageCount), "\(pdf.pageCount)")
        for index in 0..<pdf.pageCount {
            let page = try #require(pdf.page(at: index)?.string)
            #expect(page.contains("Место") && page.contains("Страница \(index + 1)"), "\(index)")
        }
    }

    /// A cell of a workbook may hold 32 767 letters, with no space among them.
    @Test(arguments: ["слово ", "Ж"])
    func aRowLongerThanAPageLosesNothing(piece: String) throws {
        let long = String(repeating: piece, count: 32_000 / piece.count)
        let pdf = try document(
            [row("Место", "Было", "Стало"), "| --- | --- | --- |", row("A1", long, "конец"), row("A2", "б", "в")]
                .joined(separator: "\n"))
        #expect(pdf.pageCount > 3)
        let letter: Character = piece.first ?? " "
        let text = words(pdf)
        // the header of each page has none of these letters but in "Место"
        let inHeaders = letter == "с" ? text.components(separatedBy: "Место").count - 1 : 0
        #expect(text.count { $0 == letter } - inHeaders == long.count { $0 == letter })
        #expect(text.contains("конец") && text.contains("A2"))
    }

    /// Signs of Markdown and HTML, an address, what turns the text or drives a terminal: text, and nothing to click.
    @Test func textOfAWorkbookIsOnlyText() throws {
        let sheet = "a|b*c*<b>#1 [x](http://example.com) www.example.com"
        let pdf = try document(
            [row("Лист", "Вес"), "| --- | ---: |", row(sheet, "7"), row("x\u{202E}y\u{7}z\r\n# w", "8")]
                .joined(separator: "\n"))
        let text = words(pdf)
        #expect(text.contains(sheet), "\(text)")
        #expect(!text.unicodeScalars.contains("\u{202E}") && !text.unicodeScalars.contains("\u{7}"))
        #expect(pdf.pageCount == 1)
        for index in 0..<pdf.pageCount { #expect(pdf.page(at: index)?.annotations.isEmpty == true) }
    }

    @Test(arguments: [(5, 7, "7 строк"), (11, 1, "1 строка")])
    func aLongReportSaysHowMuchIsMissing(limit: Int, missing: Int, words expected: String) throws {
        let lines = ["# Отчёт", ""] + (1...10).map { "- пункт-\($0)." }
        let pdf = try document(lines.joined(separator: "\n"), limit: .init(lines: limit))
        let text = words(pdf)
        #expect(text.contains("пункт-\(10 - missing).") && !text.contains("пункт-\(11 - missing)."))
        #expect(text.components(separatedBy: expected).count == 3, "at the top and at the end: \(text)")
        #expect(text.contains("Markdown"))
    }

    @Test func aWholeReportSaysNothingOfTheKind() throws {
        #expect(!words(try document("# Отчёт\n\n- пункт")).contains("Markdown"))
        #expect(try document("").pageCount == 1)
    }

    /// For the eyes and the clock: XLOPT_PDF_SAMPLES is a folder with `*.md`; each becomes a PDF and pictures.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["XLOPT_PDF_SAMPLES"] != nil))
    func samples() throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["XLOPT_PDF_SAMPLES"]))
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where file.pathExtension == "md" {
            let markdown = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            let start = ContinuousClock.now
            let data = try ReportPDF.data(
                markdown: markdown, title: file.deletingPathExtension().lastPathComponent + ".xlsx", language: .ru)
            let took = ContinuousClock.now - start
            try data.write(to: file.deletingPathExtension().appendingPathExtension("pdf"))
            let pdf = try #require(PDFDocument(data: data))
            print(file.lastPathComponent, took, pdf.pageCount, "pages", data.count, "bytes")
            for index in 0..<min(4, pdf.pageCount) {
                let image = try #require(pdf.page(at: index)).thumbnail(
                    of: CGSize(width: 1_190, height: 1_684), for: .mediaBox)
                let bitmap = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
                try bitmap?.representation(using: .png, properties: [:])?.write(
                    to: file.deletingPathExtension().appendingPathExtension("\(index + 1).png"))
            }
        }
    }
}
