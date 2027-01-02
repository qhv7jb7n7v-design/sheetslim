import XLCore

/// The differences as a person reads them: one source of words for the screen, the report and the sheet of changes
/// (design 10.1, section 7).
public struct CompareLine: Sendable, Hashable, Identifiable {
    public enum Group: String, Sendable, Hashable, CaseIterable {
        /// Typed by a person: values, formulas, filled and cleared cells.
        case cells
        case rows
        case columns
        /// Notes, merges, names, the sheet itself.
        case other
        case formats
        case recalculated
    }

    /// Within its `CompareSection`.
    public var id: Int
    public var group: Group
    public var tone: CompareTone
    /// "B12", "B12 (было B11)", "Строки 14–16"
    public var place: String
    /// "Кабель ВВГ · Цена"; nil: the sheet says nothing of use.
    public var context: String?
    /// "Изменено значение", "Формула заменена числом"
    public var what: String
    /// Nil: there was nothing.
    public var before: String?
    public var after: String?
    /// The cell of the new book; nil: it is gone.
    public var link: MarkedSheet.Link?
    /// How many changes the line tells of.
    public var changes = 1
    /// The lines of the single cells, if it is about several: for a search, not for the eyes.
    public var parts: [CompareLine] = []
    /// What of two long texts differs; only after `CompareWords.withDifferences`.
    public var difference: CompareDifference?

    public init(
        id: Int, group: Group, tone: CompareTone, place: String, context: String? = nil, what: String,
        before: String? = nil, after: String? = nil, link: MarkedSheet.Link? = nil
    ) {
        self.id = id
        self.group = group
        self.tone = tone
        self.place = place
        self.context = context
        self.what = what
        self.before = before
        self.after = after
        self.link = link
    }
}

/// One sheet, or the book itself.
public struct CompareSection: Sendable, Hashable, Identifiable {
    /// 0: the book (names, objects), which comes last; the others: the place in `BookDiff.sheets`, from 1.
    public var id: Int
    /// "Смета", "Лист переименован: «Смета» → «Смета 2»"
    public var title: String
    /// "12 изменений: 8 ячеек, 3 строки, 1 столбец"; "Без изменений"
    public var summary: String
    public var hasEdits: Bool
    public var lines: [CompareLine]
    /// More differences than the lines, in words; nil: all are here.
    public var cut: String?
    /// The numbers in `cut`, for a list that leaves out more.
    public var missing = Missing()

    public struct Missing: Sendable, Hashable {
        public var edits = 0, recalculated = 0

        public init(edits: Int = 0, recalculated: Int = 0) { (self.edits, self.recalculated) = (edits, recalculated) }
    }

    public init(id: Int, title: String, summary: String, hasEdits: Bool, lines: [CompareLine], cut: String? = nil) {
        self.id = id
        self.title = title
        self.summary = summary
        self.hasEdits = hasEdits
        self.lines = lines
        self.cut = cut
    }
}

public struct CompareWords: Sendable, Hashable {
    /// "Найдено 24 изменения", "В значениях и формулах отличий нет"
    public var title: String
    /// "18 ячеек, 4 строки, 1 лист"; nil: nothing is different.
    public var summary: String?
    /// "Ещё 340 ячеек пересчитались сами"; nil: none.
    public var recalculated: String?
    /// `CompareCaution` in words.
    public var cautions: [String]
    /// "Не сравнивали: …": what may differ without a word about it. Always there.
    public var notCompared: String
    /// Sheets with edited cells, rows or columns first, then the other sheets, then the book itself.
    public var sections: [CompareSection]

    public init(
        title: String, summary: String?, recalculated: String?, cautions: [String], notCompared: String = "",
        sections: [CompareSection]
    ) {
        self.title = title
        self.summary = summary
        self.recalculated = recalculated
        self.cautions = cautions
        self.notCompared = notCompared
        self.sections = sections
    }

    public static func make(_ diff: BookDiff, language: ReportLanguage) -> CompareWords {
        CompareWording(language).words(diff, foldsRemoved: true)
    }
}

/// The names of the two files as they are shown.
public struct CompareFileNames: Sendable, Hashable {
    public var old: String
    public var new: String

    public init(old: String, new: String) {
        self.old = old
        self.new = new
    }
}
