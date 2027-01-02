import XLPackage

// What the check of a marked copy reads for itself. None of it uses `XMLTagWalk`, the outlines or the scans of the
// writer.

private func main(_ names: [String]) -> [XMLName] { names.map { XMLName(.spreadsheetML, $0) } }
private func plain(_ names: [String]) -> [XMLName] { names.map { XMLName(nil, $0) } }

/// What a whole sheet says, in one number: everything but the marks, `tabSelected` and the numbers of the rules, which
/// are kept apart, and so is the drawing of its notes. With `isWhole` false only up to the cells.
final class MarkSheetFacts: XMLEventHandler {
    struct Mark {
        let sqref: String
        let format: Int
        let priority: Int64

        /// Nil: not references as we write them.
        var areas: [(first: XMLCellAddress, last: XMLCellAddress)]? {
            var found: [(XMLCellAddress, XMLCellAddress)] = []
            for text in sqref.split(separator: " ") {
                let ends = text.split(separator: ":", omittingEmptySubsequences: false).map { end in
                    Array(end.utf8).withUnsafeBufferPointer { XMLCellAddress($0) }
                }
                guard ends.count <= 2, let first = ends.first ?? nil, let last = ends.last ?? nil else { return nil }
                found.append((first, last))
            }
            return found
        }
    }

    private static let names = (
        cell: XMLName(.spreadsheetML, "c"), data: XMLName(.spreadsheetML, "sheetData"),
        view: XMLName(.spreadsheetML, "sheetView"), block: XMLName(.spreadsheetML, "conditionalFormatting"),
        rule: XMLName(.spreadsheetML, "cfRule"), newBlock: XMLName(.spreadsheetML2009, "conditionalFormatting"),
        newRule: XMLName(.spreadsheetML2009, "cfRule"), formula: XMLName(.spreadsheetML, "formula"),
        selected: XMLName(nil, "tabSelected"), priority: XMLName(nil, "priority"), pivot: XMLName(nil, "pivot"),
        sqref: XMLName(nil, "sqref"), type: XMLName(nil, "type"), format: XMLName(nil, "dxfId")
    )
    /// The others only so that the digest tells them apart.
    static let vocabulary = XMLVocabulary(
        [
            names.cell, names.data, names.view, names.block, names.rule, names.newBlock, names.newRule, names.formula,
            names.selected, names.priority, names.pivot, names.sqref, names.type, names.format,
        ] + main(["row", "v", "f", "is", "t", "r", "mergeCell", "col"]) + plain(["r", "s", "t", "ref", "si", "ht"])
            + main(beforeDrawing + afterDrawing + ["legacyDrawing"]) + [XMLName(.officeRelationships, "id")]
            + ["AlternateContent", "Choice"].map { XMLName(.markupCompatibility, $0) })
    /// The order of CT_Worksheet around `legacyDrawing` (18.3.1.99).
    private static let beforeDrawing = [
        "sheetPr", "dimension", "sheetViews", "sheetFormatPr", "cols", "sheetData", "sheetCalcPr", "sheetProtection",
        "protectedRanges", "scenarios", "autoFilter", "sortState", "dataConsolidate", "customSheetViews", "mergeCells",
        "phoneticPr", "conditionalFormatting", "dataValidations", "hyperlinks", "printOptions", "pageMargins",
        "pageSetup", "headerFooter", "rowBreaks", "colBreaks", "customProperties", "cellWatches", "ignoredErrors",
        "smartTags", "drawing",
    ]
    private static let afterDrawing = [
        "legacyDrawingHF", "drawingHF", "picture", "oleObjects", "controls", "webPublishItems", "tableParts", "extLst",
    ]
    private static func ids(_ names: [String]) -> Set<XMLNameID> {
        Set(main(names).compactMap { vocabulary.id(of: $0) })
    }

    private let cell = MarkSheetFacts.vocabulary.id(of: names.cell)
    private let data = MarkSheetFacts.vocabulary.id(of: names.data)
    private let view = MarkSheetFacts.vocabulary.id(of: names.view)
    private let block = MarkSheetFacts.vocabulary.id(of: names.block)
    private let rule = MarkSheetFacts.vocabulary.id(of: names.rule)
    private let newBlock = MarkSheetFacts.vocabulary.id(of: names.newBlock)
    private let newRule = MarkSheetFacts.vocabulary.id(of: names.newRule)
    private let formula = MarkSheetFacts.vocabulary.id(of: names.formula)
    private let selected = MarkSheetFacts.vocabulary.id(of: names.selected)
    private let priority = MarkSheetFacts.vocabulary.id(of: names.priority)
    private let pivot = MarkSheetFacts.vocabulary.id(of: names.pivot)
    private let sqref = MarkSheetFacts.vocabulary.id(of: names.sqref)
    private let type = MarkSheetFacts.vocabulary.id(of: names.type)
    private let format = MarkSheetFacts.vocabulary.id(of: names.format)

    private let drawing = MarkSheetFacts.vocabulary.id(of: XMLName(.spreadsheetML, "legacyDrawing"))
    private let merge = MarkSheetFacts.vocabulary.id(of: XMLName(.spreadsheetML, "mergeCell"))
    private let reference = MarkSheetFacts.vocabulary.id(of: XMLName(nil, "ref"))
    private let relationship = MarkSheetFacts.vocabulary.id(of: XMLName(.officeRelationships, "id"))
    private let before = MarkSheetFacts.ids(beforeDrawing)
    private let behind = MarkSheetFacts.ids(afterDrawing)

    /// The relationships of `legacyDrawing`.
    private(set) var drawings: [String?] = []
    /// Nothing that belongs behind it stands before it, and the other way round.
    private(set) var isDrawingInPlace = true
    private var hasPassedDrawing = false
    /// `mc:AlternateContent` of the sheet, which in a Strict book may hold the drawing.
    private struct Wrapper {
        let digest: UInt64
        var choices = 0
        var drawings: [String?] = []
        /// Nothing but that.
        var isPure = true
    }
    private var wrapper: Wrapper?
    private let alternative = MarkSheetFacts.vocabulary.id(of: XMLName(.markupCompatibility, "AlternateContent"))
    private let choice = MarkSheetFacts.vocabulary.id(of: XMLName(.markupCompatibility, "Choice"))
    private(set) var merges: [String] = []

    private let formats: Range<Int>
    private let isWhole: Bool
    private(set) var digest: UInt64 = 0xcbf2_9ce4_8422_2325
    private(set) var cellCount = 0
    private(set) var isSelected = false
    private(set) var hasPivotRules = false
    /// Of the rules that are no marks, in the order of the sheet; nil: no number.
    private(set) var priorities: [Int64?] = []
    private(set) var marks: [Mark] = []

    /// A block of rules that may turn out to be a mark.
    private struct Candidate {
        let digest: UInt64
        let priorityCount: Int
        let sqref: String
        var format = -1
        var priority: Int64 = 0
        var ruleCount = 0
        var isTrue = false
    }
    private var candidate: Candidate?

    init(formats: Range<Int>, isWhole: Bool) {
        self.formats = formats
        self.isWhole = isWhole
    }

    let takesTextPieces = true

    private func mix(_ byte: UInt8) { digest = (digest ^ UInt64(byte)) &* 0x100_0000_01b3 }
    private func mix(_ id: XMLNameID?) {
        mix(UInt8(truncatingIfNeeded: id?.rawValue ?? -1))
    }

    func textPiece(_ bytes: UnsafeBufferPointer<UInt8>) { for byte in bytes { mix(byte) } }

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        let name = element.name
        if element.depth == 1, name == data, !isWhole { return .stop }
        if element.depth == 1, name == block {
            candidate = Candidate(
                digest: digest, priorityCount: priorities.count, sqref: sqref.flatMap { element.attribute($0) } ?? "")
        }
        if name == cell { cellCount += 1 }
        if element.depth == 1, let name {
            if name == drawing {
                add(relationship.flatMap { element.attribute($0) })
                return .proceed
            }
            if name == alternative { wrapper = Wrapper(digest: digest) }
            if behind.contains(name) { hasPassedDrawing = true }
            if before.contains(name), !drawings.isEmpty { isDrawingInPlace = false }
        }
        if element.depth > 1, wrapper != nil {
            if element.depth == 2, name != nil, name == choice {
                wrapper?.choices += 1
            } else if element.depth == 3, name != nil, name == drawing {
                wrapper?.drawings.append(relationship.flatMap { element.attribute($0) })
            } else {
                wrapper?.isPure = false
            }
        }
        if name != nil, name == merge { merges.append(reference.flatMap { element.attribute($0) } ?? "") }
        mix(1)
        mix(UInt8(truncatingIfNeeded: element.depth))
        mix(name)
        let isRule = name != nil && (name == rule || name == newRule)
        let isView = name != nil && name == view
        element.forEachAttribute { [self] attribute, _, value in
            if isRule, attribute != nil, attribute == priority {
                priorities.append(Int64(value.trimmed))
                return
            }
            if isView, attribute != nil, attribute == selected {
                isSelected = isSelected || value.trimmed == "1" || value.trimmed == "true"
                return
            }
            mix(2)
            mix(attribute)
            for byte in value.utf8 { mix(byte) }
        }
        if name != nil, name == block || name == newBlock, let pivot, let value = element.attribute(pivot) {
            hasPivotRules = hasPivotRules || (value.trimmed != "0" && value.trimmed != "false")
        }
        if element.depth == 2, isRule, candidate != nil {
            candidate?.ruleCount += 1
            if let type, element.attribute(type) == "expression", let format, let text = element.attribute(format),
                let number = Int(text), let priority, let own = element.attribute(priority).flatMap({ Int64($0) })
            {
                candidate?.format = number
                candidate?.priority = own
            }
        }
        return element.depth == 3 && candidate != nil && name == formula ? .collectText : .proceed
    }

    private func add(_ drawing: String?) {
        isDrawingInPlace = isDrawingInPlace && !hasPassedDrawing
        drawings.append(drawing)
    }

    func text(_ value: String, of name: XMLNameID?, depth: Int) -> XMLDirective {
        candidate?.isTrue = value == "TRUE"
        return .proceed
    }

    func end(_ name: XMLNameID?, depth: Int) -> XMLDirective {
        if depth == 1, name != nil, name == drawing { return .proceed }
        mix(3)
        mix(UInt8(truncatingIfNeeded: depth))
        if depth == 1, let found = wrapper {
            wrapper = nil
            for drawing in found.drawings { add(drawing) }
            if found.isPure, found.choices == 1, found.drawings.count == 1 { digest = found.digest }
        }
        guard depth == 1, let block = candidate else { return .proceed }
        candidate = nil
        guard block.ruleCount == 1, block.isTrue, formats.contains(block.format) else { return .proceed }
        digest = block.digest
        priorities.removeSubrange(block.priorityCount...)
        marks.append(Mark(sqref: block.sqref, format: block.format, priority: block.priority))
        return .proceed
    }

    /// The rules of the sheet stand in the order they had, and a mark covers them, unless their numbers must stay.
    func keepsRules(of before: MarkSheetFacts) -> Bool {
        guard priorities.count == before.priorities.count, before.marks.isEmpty,
            Set(marks.map(\.priority)).count == marks.count
        else { return false }
        var shift: Int64?
        for (old, new) in zip(before.priorities, priorities) {
            guard let old, let new else {
                if old != new { return false }
                shift = shift ?? 0
                continue
            }
            if let shift, new - old != shift { return false }
            shift = new - old
        }
        let known = priorities.compactMap { $0 }
        guard let lowest = known.min(), let highest = known.max(), let last = marks.map(\.priority).max() else {
            return true
        }
        // a number that is none for the writer either
        if before.hasPivotRules || known.count < priorities.count || lowest < 0 { return shift == 0 }
        // numbers at the end of what a rule can have leave no room
        return last < lowest || (shift == 0 && highest + Int64(marks.count) + 1 - lowest > Int64(Int32.max))
    }
}

final class MarkWorkbookFacts: XMLEventHandler {
    struct Sheet: Equatable { let name, number, relationship, state: String? }
    struct Name: Equatable {
        let name: String?
        var place: Int?
        var body = ""
    }

    private static let sheet = XMLName(.spreadsheetML, "sheet")
    private static let view = XMLName(.spreadsheetML, "workbookView")
    private static let definedNames = [XMLNamespace.spreadsheetML, .spreadsheetML2009].map {
        XMLName($0, "definedName")
    }
    private static let relationship = XMLName(.officeRelationships, "id")
    static let vocabulary = XMLVocabulary(
        [sheet, view, relationship] + definedNames
            + plain(["name", "sheetId", "state", "localSheetId", "activeTab", "firstSheet"]))

    private(set) var sheets: [Sheet] = []
    private(set) var names: [Name] = []
    private(set) var views: [[Int]] = []

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        guard let name = element.name else { return .proceed }
        let ids = Self.vocabulary
        var values: [String: String] = [:]
        for attribute in ["name", "sheetId", "state", "localSheetId", "activeTab", "firstSheet"] {
            if let id = ids.id(of: XMLName(nil, attribute)) { values[attribute] = element.attribute(id) }
        }
        if name == ids.id(of: Self.sheet) {
            let id = ids.id(of: Self.relationship).flatMap { element.attribute($0) }
            sheets.append(
                Sheet(name: values["name"], number: values["sheetId"], relationship: id, state: values["state"]))
        } else if name == ids.id(of: Self.view) {
            views.append([values["activeTab"], values["firstSheet"]].map { $0.map { Int($0.trimmed) ?? -1 } ?? 0 })
        } else if Self.definedNames.contains(where: { ids.id(of: $0) == name }) {
            names.append(Name(name: values["name"], place: values["localSheetId"].map { Int($0.trimmed) ?? -9 }))
            return .collectText
        }
        return .proceed
    }

    func text(_ value: String, of name: XMLNameID?, depth: Int) -> XMLDirective {
        if !names.isEmpty { names[names.count - 1].body = value }
        return .proceed
    }
}

/// The lengths of the lists of a part of styles, and the colours of its `dxf`.
final class MarkStyleFacts: XMLEventHandler {
    private static let lists = [
        ("fonts", "font"), ("fills", "fill"), ("borders", "border"), ("cellStyleXfs", "xf"), ("cellXfs", "xf"),
        ("dxfs", "dxf"),
    ]
    static let vocabulary = XMLVocabulary(
        main(Array(Set(lists.flatMap { [$0.0, $0.1] })).sorted() + ["bgColor"]) + plain(["count", "rgb"]))

    private(set) var counts: [String: Int] = [:]
    private(set) var declared: [String: Int] = [:]
    private(set) var formatColors: [String] = []
    private var list: (name: String, item: XMLNameID?)?

    private static func id(_ name: String) -> XMLNameID? { vocabulary.id(of: XMLName(.spreadsheetML, name)) }

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        if element.depth == 1 {
            list = nil
            for (name, item) in Self.lists where element.name != nil && element.name == Self.id(name) {
                list = (name, Self.id(item))
                counts[name] = counts[name] ?? 0
                if let id = Self.vocabulary.id(of: XMLName(nil, "count")), let text = element.attribute(id) {
                    declared[name] = Int(text.trimmed) ?? -1
                }
            }
            return list == nil ? .skipChildren : .proceed
        }
        guard element.depth > 1, let list else { return .proceed }
        if element.depth == 2, element.name != nil, element.name == list.item {
            counts[list.name, default: 0] += 1
            if list.name == "dxfs" { formatColors.append("") }
        } else if list.name == "dxfs", element.name != nil, element.name == Self.id("bgColor"), !formatColors.isEmpty,
            let id = Self.vocabulary.id(of: XMLName(nil, "rgb"))
        {
            formatColors[formatColors.count - 1] += element.attribute(id) ?? "?"
        }
        return .proceed
    }
}

/// The new sheet, as Excel would read it.
final class MarkListFacts: XMLEventHandler {
    static let vocabulary = XMLVocabulary(main(["c", "f", "t", "hyperlink"]) + plain(["s"]))

    private(set) var texts: [String] = []
    private(set) var highestStyle = -1
    private(set) var linkCount = 0
    private(set) var hasFormula = false

    private let cell = MarkListFacts.vocabulary.id(of: XMLName(.spreadsheetML, "c"))
    private let formula = MarkListFacts.vocabulary.id(of: XMLName(.spreadsheetML, "f"))
    private let string = MarkListFacts.vocabulary.id(of: XMLName(.spreadsheetML, "t"))
    private let link = MarkListFacts.vocabulary.id(of: XMLName(.spreadsheetML, "hyperlink"))
    private let style = MarkListFacts.vocabulary.id(of: XMLName(nil, "s"))

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        switch element.name {
        case nil: break
        case cell:
            texts.append("")
            let number = style.flatMap { element.attribute($0) }.flatMap { Int($0) } ?? .max
            highestStyle = max(highestStyle, number)
        case formula: hasFormula = true
        case link: linkCount += 1
        case string: return .collectText
        default: break
        }
        return .proceed
    }

    func text(_ value: String, of name: XMLNameID?, depth: Int) -> XMLDirective {
        if !texts.isEmpty { texts[texts.count - 1] += value }
        return .proceed
    }
}
