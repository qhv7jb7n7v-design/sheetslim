import XLCore

extension MarkedSheet {
    /// A sheet of Excel holds more, but nobody reads even this many.
    static let rowLimit = 100_000

    /// The sheet "Изменения" of the marked book.
    ///
    /// - Parameter withNotes: notes at the changed cells too.
    public static func make(
        _ diff: BookDiff, files: CompareFileNames, language: ReportLanguage, withNotes: Bool = true
    ) -> MarkedSheet {
        make(diff, files: files, language: language, withNotes: withNotes, limit: rowLimit)
    }

    static func make(
        _ diff: BookDiff, files: CompareFileNames, language: ReportLanguage, withNotes: Bool = true, limit: Int
    ) -> MarkedSheet {
        let wording = CompareWording(language)
        let words = wording.words(diff, foldsRemoved: false)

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
                    if isResult { left.recalculated += line.changes } else { left.edits += line.changes }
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
        let notes = withNotes ? wording.notes(diff, limit: limit) : []
        let tones = CompareTone.allCases.map { ($0, wording.string("sheet.legend.\($0.rawValue)")) }
        return MarkedSheet(
            name: wording.string("sheet.name"), intro: intro(words, wording, files, hasNotes: !notes.isEmpty),
            legend: Dictionary(tones, uniquingKeysWith: { first, _ in first }),
            headers: ["sheet", "place", "what", "before", "after", "context"].map { wording.string("header.\($0)") },
            rows: rows, notes: notes, noteAuthor: "SheetSlim")
    }

    /// These lines stay on the screen when the table is scrolled, so there are at most `introLimit` of them.
    private static func intro(
        _ words: CompareWords, _ wording: CompareWording, _ files: CompareFileNames, hasNotes: Bool
    ) -> [String] {
        func line(_ parts: [String]) -> [String] { parts.isEmpty ? [] : [parts.joined(separator: " ")] }
        let hasGone = words.sections.contains { $0.lines.contains { $0.tone == .removed } }
        let showsFormulas = wording.localizer.language == .ru && words.showsFormulas
        let head = [
            wording.string("report.title"),
            wording.string("sheet.files", TextSafety.line(files.old), TextSafety.line(files.new)),
        ]
        let found = [words.title, words.summary].compactMap(\.self).joined(separator: ": ")
        let about =
            line(words.cautions)
            + line(
                [
                    hasGone ? wording.string("sheet.gone") : nil,
                    showsFormulas ? wording.string("report.formulas") : nil,
                ].compactMap(\.self))
        let results = words.recalculated.map { [found, $0] } ?? [found]
        let hints = (hasNotes ? [wording.string("sheet.notes")] : []) + [wording.string("sheet.uncolor")]
        let others = head.count + about.count + 1
        if others + results.count + hints.count <= introLimit {
            return head + results + about + hints + [words.notCompared]
        }
        return head + [results.joined(separator: ". ")] + about
            + (others + 1 + hints.count <= introLimit ? hints : line(hints)) + [words.notCompared]
    }

    /// With an empty row and that of the colours, nine rows above the table.
    static let introLimit = 7

    private static func name(_ sheet: SheetDiff) -> String { sheet.newName ?? sheet.oldName ?? "" }
}

extension CompareWords {
    /// Whether there is a formula to read: a note about the names of functions is for that only.
    var showsFormulas: Bool {
        sections.contains { section in
            section.lines.contains { line in
                // also among the cells of a row: "Труба · =B2*C2"
                [line.before, line.after, line.context].contains { text in
                    text?.hasPrefix("=") == true || text?.contains(" \u{B7} =") == true
                        || text?.contains("; =") == true
                }
            }
        }
    }
}
