import XLPackage

/// A workbook as a grid of values (design 10.1, section 4).
enum BookGridReader {
    /// Cells of one book: about 200 MB of them, and as much again while the list grows.
    static let maxCells = 6_000_000

    static func read(
        _ book: PreflightResult, side: CompareSide, pool: ComparePool, readsLooks: Bool,
        progress: (Double) -> Void
    ) throws(BookCompareError) -> BookGrid {
        try grid(
            book, side: side, texts: GridTexts(pool), readsLooks: readsLooks, maxCells: maxCells, progress: progress)
    }

    /// The limits are parameters for tests only.
    static func grid(
        _ book: PreflightResult, side: CompareSide, texts: GridTexts, readsLooks: Bool, maxCells: Int,
        progress: (Double) -> Void
    ) throws(BookCompareError) -> BookGrid {
        guard BookComparison.canRead(book), let opened = book.package as? ZipPackage, let context = book.context,
            let mainPart = book.format.mainPart
        else { throw .unsupported(side) }
        guard context.sheets.source == .workbookXML else { throw .unreadable(side) }
        let result = withoutActuallyEscaping(progress) { report -> Result<BookGrid, GridStop> in
            do throws(GridStop) {
                let parts = GridParts(
                    // what Preflight has read says nothing about this pass
                    opened.anotherReading(limits: context.limits), graph: context.graph, mainPart: mainPart,
                    limits: context.limits, report: report)
                let run = GridRun(parts, sheets: context.sheets.entries, texts: texts, room: maxCells)
                return .success(try run.read(readsLooks: readsLooks))
            } catch {
                return .failure(error)
            }
        }
        switch result {
        case .success(let grid):
            progress(1)
            return grid
        case .failure(.cancelled): throw .cancelled
        case .failure(.tooLarge): throw .tooLarge(side)
        case .failure(.broken): throw .unreadable(side)
        }
    }
}

private final class GridRun {
    private let parts: GridParts
    private let sheets: [SheetEntry]
    private let texts: GridTexts
    private var room: Int
    private var objects = GridObjects()

    init(_ parts: GridParts, sheets: [SheetEntry], texts: GridTexts, room: Int) {
        self.parts = parts
        self.sheets = sheets
        self.texts = texts
        self.room = room
    }

    func read(readsLooks: Bool) throws(GridStop) -> BookGrid {
        let workbook = GridWorkbookHandler()
        guard try parts.parse(parts.mainPart, GridWorkbookHandler.vocabulary, workbook), workbook.isRead else {
            throw .broken
        }
        let strings = try only(["sharedStrings"])
        parts.expect((strings.map { [$0] } ?? []) + sheets.compactMap(\.part))

        var basis = GridBasis()
        basis.readsLooks = readsLooks
        basis.limits = parts.limits
        basis.uses1904 = workbook.uses1904
        basis.links.names = workbook.links.map(linkName)
        if let part = try only(["styles"]) { basis.styles = try styles(part) }
        if let strings {
            let handler = GridStringsHandler(texts, limits: parts.limits)
            guard try parts.parse(strings, GridStringsHandler.vocabulary, handler, moves: true), handler.stop == nil
            else {
                throw handler.stop ?? .broken
            }
            basis.strings = handler.numbers
        }

        var grid = BookGrid()
        grid.usesDate1904 = workbook.uses1904
        for sheet in sheets { grid.sheets.append(try read(sheet, basis)) }
        var places: [[String]: Int] = [:]
        for name in workbook.names where !name.isMadeByExcel {
            var owner: String?
            if let index = name.sheet {
                owner = grid.sheets.indices.contains(index) ? grid.sheets[index].name : "#\(index)"
            }
            let body = basis.links.named(name.body)
            // some books hold a name twice, which Excel does not mind: it is one name
            let key = [name.name.lowercased(), owner ?? ""]
            if let twin = places[key] {
                if grid.names[twin].body != body { grid.names[twin].body += "\n" + body }
                continue
            }
            places[key] = grid.names.count
            grid.names.append(GridName(name: name.name, sheet: owner, body: body))
        }
        // always there: a book is counted either way
        objects.add(.calculation, item: Array(workbook.calculation.utf8))
        objects.add(.dateSystem, item: [workbook.uses1904 ? 1 : 0])
        if workbook.locksStructure { objects.add(.protection, item: Array("structure".utf8)) }
        try objects.read(parts, links: basis.links)
        grid.objects = objects.found
        if Task.isCancelled { throw .cancelled }
        return grid
    }

    /// The one part of its kind the workbook has; nil: none. Two of them, or a relationship to nothing, leave open what
    /// the cells say.
    private func only(_ kinds: [String]) throws(GridStop) -> PartName? {
        let (found, isComplete) = parts.targets(kinds, from: parts.mainPart)
        guard isComplete, found.count <= 1 else { throw .broken }
        return found.first
    }

    private func styles(_ part: PartName) throws(GridStop) -> GridStyles {
        var theme = GridTheme()
        if let part = parts.targets(["theme"], from: parts.mainPart).parts.first {
            let handler = GridThemeHandler()
            // without it the colours keep their places in the theme
            if try parts.parse(part, GridThemeHandler.vocabulary, handler) { theme = handler.theme }
        }
        let handler = GridStylesHandler(theme: theme)
        guard try parts.parse(part, GridStylesHandler.vocabulary, handler), handler.isRead else { throw .broken }
        return handler.styles
    }

    /// The file behind the relationship of an `externalReference`.
    private func linkName(_ id: String) -> String? {
        guard case .part(let part) = parts.graph.relationship(from: parts.mainPart, id: id)?.target else { return nil }
        let addresses = parts.graph.relationships(from: part).compactMap { relationship -> (String, Bool)? in
            guard case .external(let address) = relationship.target else { return nil }
            // the other addresses of the same book (`xxl21:alternateUrls`) come second
            let kind = relationship.kind.rawValue
            return (address, kind == "externalLinkPath" || kind.hasPrefix("ms:xl"))
        }
        return (addresses.first(where: \.1) ?? addresses.first).flatMap { GridLinks.fileName($0.0) }
    }

    // MARK: a sheet

    private func read(_ entry: SheetEntry, _ basis: GridBasis) throws(GridStop) -> SheetGrid {
        let state: CompareSheetState =
            switch entry.state {
            case .value(.hidden): .hidden
            case .value(.veryHidden): .veryHidden
            case .value(.visible), .absent, .unavailable: .visible
            }
        var grid = SheetGrid(
            name: entry.name.known?.value ?? entry.part?.rawValue ?? "",
            sheetID: Int(clamping: entry.sheetId.known ?? 0), state: state)
        guard let part = entry.part, let kind = entry.kind else {
            // Excel keeps the macro modules of very old books as sheets with an empty id: there is nothing behind them
            (grid.isOpaque, grid.isUnread) = (true, entry.relationshipId != "")
            return grid
        }
        guard kind != .chartsheet, kind != .dialogsheet else {
            grid.isOpaque = true
            return grid
        }
        guard let handler = GridSheetHandler(basis, texts: texts, room: room) else { throw .broken }
        let isWhole = try parts.parse(part, GridSheetHandler.vocabulary, handler, moves: true)
        do throws(GridStop) {
            guard isWhole || handler.stop != nil else { throw .broken }
            try handler.finish()
        } catch {
            guard error == .broken else { throw error }
            (grid.isOpaque, grid.isUnread) = (true, true)
            return grid
        }
        room -= handler.cells.count
        grid.cells = handler.cells
        grid.lineLooks = handler.lineLooks
        grid.merges = handler.mergedAreas.filter { $0.firstRow != $0.lastRow || $0.firstColumn != $0.lastColumn }
            .sorted { ($0.firstRow, $0.firstColumn) < ($1.firstRow, $1.firstColumn) }
        for object in [CompareObject.conditionalFormats, .dataValidation] {
            for item in handler.rules.items(object) { objects.add(object, item: item) }
        }
        objects.add(handler.facts, sheet: part, id: grid.sheetID, parts)
        if let id = handler.background { try objects.addBackground(id, of: part, parts) }
        try readNotes(of: part, into: &grid)
        return grid
    }

    /// Notes that cannot be read leave the cells as they are: the sheet is marked as unread all the same.
    private func readNotes(of sheet: PartName, into grid: inout SheetGrid) throws(GridStop) {
        var talks: [GridArea: String] = [:]
        let threads = parts.targets(["ms:threadedComment"], from: sheet)
        let comments = parts.targets(["comments"], from: sheet)
        if !threads.isComplete || !comments.isComplete { grid.isUnread = true }
        for part in threads.parts {
            let handler = GridThreadsHandler()
            if try !parts.parse(part, GridThreadsHandler.vocabulary, handler) || handler.isBroken {
                grid.isUnread = true
            }
            for remark in handler.remarks {
                talks[remark.place] = talks[remark.place].map { $0 + "\n" + remark.text } ?? remark.text
            }
        }
        var notes = talks
        for part in comments.parts {
            let handler = GridNotesHandler()
            if try !parts.parse(part, GridNotesHandler.vocabulary, handler) || handler.isBroken { grid.isUnread = true }
            for note in handler.notes where talks[note.place] == nil { notes[note.place] = note.text }
        }
        grid.notes = notes.map {
            GridNote(row: $0.key.firstRow, column: $0.key.firstColumn, text: texts.number($0.value))
        }
        .sorted { ($0.row, $0.column) < ($1.row, $1.column) }
        if texts.isFull { throw .tooLarge }
    }
}

extension Observed {
    fileprivate var known: Value? {
        if case .value(let value) = self { value } else { nil }
    }
}

/// What `workbook.xml` says beside its sheets.
private final class GridWorkbookHandler: XMLEventHandler {
    struct Name {
        let name: String
        let sheet: Int?
        let isHidden: Bool
        var body = ""

        /// The filter of a sheet, and the marks of functions newer than some version of Excel.
        var isMadeByExcel: Bool {
            let name = name.lowercased()
            return name == "_xlnm._filterdatabase" || isHidden && (name.hasPrefix("_xlfn.") || name.hasPrefix("_xlpm."))
        }
    }

    private static func main(_ local: String) -> XMLName { XMLName(.spreadsheetML, local) }
    private static let relationship = XMLName(.officeRelationships, "id")
    private static let attributes = ["name", "localSheetId", "hidden", "date1904", "lockStructure"].map {
        XMLName(nil, $0)
    }
    static let vocabulary = XMLVocabulary(
        ["workbook", "definedName", "externalReference", "workbookPr", "calcPr", "workbookProtection"].map(main)
            + attributes + [relationship])

    private let root = vocabulary.id(of: main("workbook"))
    private let definedName = vocabulary.id(of: main("definedName"))
    private let link = vocabulary.id(of: main("externalReference"))
    private let properties = vocabulary.id(of: main("workbookPr"))
    private let recalculation = vocabulary.id(of: main("calcPr"))
    private let protection = vocabulary.id(of: main("workbookProtection"))
    private let lockID = vocabulary.id(of: attributes[4])
    private let nameID = vocabulary.id(of: attributes[0])
    private let sheetID = vocabulary.id(of: attributes[1])
    private let hiddenID = vocabulary.id(of: attributes[2])
    private let date1904ID = vocabulary.id(of: attributes[3])
    private let relationshipID = vocabulary.id(of: relationship)
    private(set) var isRead = false
    private(set) var uses1904 = false
    private(set) var locksStructure = false
    /// What of it changes the results.
    private(set) var calculation = ""
    private(set) var names: [Name] = []
    private(set) var links: [String] = []

    private static func calculation(_ element: borrowing XMLStartElement) -> String {
        var said: [String: String] = [:]
        element.forEachNamedAttribute { name, namespace, value in if namespace == nil { said[name] = value } }
        func flag(_ name: String, _ usual: Bool) -> Bool { said[name].map { $0 == "1" || $0 == "true" } ?? usual }
        var words: [String] = []
        if let mode = said["calcMode"], mode != "auto" { words.append(mode) }
        if flag("iterate", false) {
            // as numbers: `0.001` and `1E-3`
            words.append("iterate \(said["iterateCount"] ?? "100")")
            words.append("\(said["iterateDelta"].flatMap(Double.init) ?? 0.001)")
        }
        if !flag("fullPrecision", true) { words.append("as shown") }
        return words.joined(separator: " ")
    }

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        if element.depth == 0 {
            isRead = element.name != nil && element.name == root
            return isRead ? .proceed : .stop
        }
        func value(_ id: XMLNameID?) -> String? {
            guard let id else { return nil }
            return element.attribute(id)
        }
        guard let name = element.name else { return .proceed }
        switch name {
        case properties: uses1904 = ["1", "true"].contains(value(date1904ID) ?? "")
        case protection: locksStructure = ["1", "true"].contains(value(lockID) ?? "")
        case recalculation: calculation = Self.calculation(element)
        case link: links.append(value(relationshipID) ?? "")
        case definedName:
            names.append(
                Name(
                    name: value(nameID) ?? "", sheet: value(sheetID).flatMap { Int($0) },
                    isHidden: ["1", "true"].contains(value(hiddenID) ?? "")))
            return .collectText
        default: break
        }
        return .proceed
    }

    func text(_ value: String, of name: XMLNameID?, depth: Int) -> XMLDirective {
        if let last = names.indices.last { names[last].body = value }
        return .proceed
    }
}

@available(*, unavailable)
extension GridWorkbookHandler: Sendable {}
