import XLCore

extension MarkedSheet {
    /// A sheet of Excel holds more, but nobody reads even this many.
    static let rowLimit = 100_000

    /// The sheet "Изменения" of the marked book.
    public static func make(_ diff: BookDiff, files: CompareFileNames, language: ReportLanguage) -> MarkedSheet {
        make(diff, files: files, language: language, limit: rowLimit)
    }

    static func make(
        _ diff: BookDiff, files: CompareFileNames, language: ReportLanguage, limit: Int
    ) -> MarkedSheet {
        let wording = CompareWording(language)
        let words = wording.words(diff, foldsRemoved: false)
        var intro = [
            wording.string("sheet.old", TextSafety.line(files.old)),
            wording.string("sheet.new", TextSafety.line(files.new)),
            [words.title, words.summary].compactMap(\.self).joined(separator: ": "),
        ]
        if let recalculated = words.recalculated { intro.append(recalculated) }
        intro += words.cautions
        if words.sections.contains(where: { $0.lines.contains { $0.tone == .removed } }) {
            intro.append(wording.string("sheet.gone"))
        }
        intro.append(wording.string("sheet.uncolor"))
        if words.showsFormulas, language == .ru { intro.append(wording.string("report.formulas")) }

        let sections = words.sections.filter { !$0.lines.isEmpty || $0.cut != nil }
        // the edits of the last sheet before the consequences of the first one
        let edits = sections.reduce(0) { $0 + $1.lines.count { $0.group != .recalculated } }
        var (roomForEdits, roomForResults) = (limit, max(0, limit - edits))
        var rows: [Row] = []
        for section in sections {
            // the title says what the sheet was called: the column has the name alone
            let name = section.id == 0 ? section.title : TextSafety.line(Self.name(diff.sheets[section.id - 1]))
            rows.append(Row(isHeading: true, cells: [section.title, "", section.summary, "", "", ""]))
            var left = section.missing
            for line in section.lines {
                let isResult = line.group == .recalculated
                guard (isResult ? roomForResults : roomForEdits) > 0 else {
                    if isResult { left.recalculated += 1 } else { left.edits += 1 }
                    continue
                }
                if isResult { roomForResults -= 1 } else { roomForEdits -= 1 }
                rows.append(
                    Row(
                        cells: [
                            name, line.place, line.what, line.before ?? "", line.after ?? "", line.context ?? "",
                        ], tone: line.tone, link: line.link))
            }
            if let cut = wording.cut(left) { rows.append(Row(cells: [name, "", cut, "", "", ""])) }
        }
        let tones = CompareTone.allCases.map { ($0, wording.string("sheet.legend.\($0.rawValue)")) }
        return MarkedSheet(
            name: wording.string("sheet.name"), intro: intro,
            legend: Dictionary(tones, uniquingKeysWith: { first, _ in first }),
            headers: ["sheet", "place", "what", "before", "after", "context"].map { wording.string("header.\($0)") },
            rows: rows)
    }

    private static func name(_ sheet: SheetDiff) -> String { sheet.newName ?? sheet.oldName ?? "" }
}

extension CompareWords {
    /// Whether there is a formula to read: a note about the names of functions is for that only.
    var showsFormulas: Bool {
        sections.contains { section in
            section.lines.contains { $0.before?.hasPrefix("=") == true || $0.after?.hasPrefix("=") == true }
        }
    }
}
