import XLPackage

// Notes at the changed cells (design 10.1, section 6.1): which of them find a place, and what the parts of their sheets
// get. A sheet that cannot take one safely has none; the book is written all the same.

/// The notes of one sheet, as they were announced to the check of the copy.
struct MarkSheetNotes {
    struct Note {
        /// Where it stands: the first cell of a merged area.
        let row, column: Int
        /// The cell it is about.
        let wanted: CompareAddress
        /// As a reader of the copy gets it.
        let text: String
    }

    fileprivate(set) var notes: [Note] = []
    fileprivate(set) var comments = PartName(rawValue: "")
    fileprivate(set) var drawing = PartName(rawValue: "")
    /// The relationship in the `legacyDrawing` that the sheet gets; nil: it has one.
    fileprivate(set) var legacyDrawing: String?
}

/// The parts of a sheet that its notes live in, read before anything is decided.
struct MarkNoteHost {
    private static func main(_ local: String) -> XMLName { XMLName(.spreadsheetML, local) }
    private static let reference = XMLName(nil, "ref")
    private static let vocabulary = XMLVocabulary(
        ["comments", "authors", "author", "commentList", "comment"].map(main) + [reference])
    private static func id(_ local: String) -> XMLNameID? { vocabulary.id(of: main(local)) }
    /// Parts to add to. Larger ones are none of Excel.
    private static let sizeLimit: Int64 = 1 << 30

    private struct Comments {
        let part: PartName
        let outline: MarkOutline
        let authors: MarkNode
        let list: MarkNode
    }

    let scan: MarkSheetScan
    private let sheet: PartName
    private var relationships: MarkRelationships
    private let hasRelationships: Bool
    private var comments: Comments?
    private var drawing: (part: PartName, scan: MarkVMLScan)?
    /// Cells with a note, a talk or the shape of a note. Every note and talk has its shape.
    private(set) var taken: Set<MarkAreas.Cell> = []

    /// Nil: the sheet stays without notes.
    static func read(
        _ sheet: PartName, _ scan: MarkSheetScan, _ book: MarkPlan.Book, _ context: AnalysisContext,
        _ package: ZipPackage, _ limits: ReadLimits
    ) throws(ExecutionError) -> MarkNoteHost? {
        do throws(ExecutionError) {
            return try MarkNoteHost(sheet, scan, book, context.graph, package, limits)
        } catch {
            switch error {
            case .sourcePartUnreadable, .partNotInSource, .plan: return nil
            default: throw error
            }
        }
    }

    private init?(
        _ sheet: PartName, _ scan: MarkSheetScan, _ book: MarkPlan.Book, _ graph: PackageGraph, _ package: ZipPackage,
        _ limits: ReadLimits
    ) throws(ExecutionError) {
        self.sheet = sheet
        self.scan = scan
        // Excel opens no Strict book with a new note, or shows none (seen in Excel for Mac)
        guard !book.isStrict, !book.hasStrictRelationships, !scan.isStrict else { return nil }
        guard scan.isMainRoot, scan.legacyPoint != nil, !scan.hasOddOrder, scan.legacyDrawings.count <= 1,
            !scan.layout.hasBadMerge,
            !graph.duplicateRelationshipIds.contains(where: { $0.source == sheet })
        else { return nil }
        let links = graph.relationships(from: sheet)
        let file = sheet.relationshipsPart
        hasRelationships = package.index.entry(for: file) != nil
        if hasRelationships {
            relationships = try MarkRelationships(
                of: sheet, isStrict: false, mayBeEmpty: true, package, limits)
        } else {
            // a type stated for a part that is not there would become its type
            guard !book.types.names(file) else { return nil }
            relationships = MarkRelationships(newFor: sheet)
        }

        /// The part, if this sheet alone has it, and once, and it is what the relationship says.
        func own(_ relationship: Relationship, _ type: String) -> PartName? {
            guard case .part(let part) = relationship.target, graph.incoming(to: part).count == 1,
                graph.contentTypes.contentType(of: part) == type,
                part != .contentTypes, part.relationshipsSource == nil, let entry = package.index.entry(for: part),
                entry.uncompressedSize <= Self.sizeLimit
            else { return nil }
            return part
        }

        let notes = links.filter { $0.kind.rawValue == "comments" }
        // and no book with a shape for a new note while one of its own has none
        guard notes.count <= 1, notes.isEmpty || !scan.legacyDrawings.isEmpty else { return nil }
        if let link = notes.first {
            guard let part = own(link, Self.commentsType),
                let found = try Self.comments(part, package, limits)
            else { return nil }
            comments = found
            for node in found.outline.nodes where node.name == Self.id("comment") {
                guard let reference = Self.vocabulary.id(of: Self.reference),
                    let text = node.values[reference]?.text,
                    let cell = Array(text.utf8).withUnsafeBufferPointer({ XMLCellAddress($0) }),
                    taken.insert(MarkAreas.Cell(row: Int32(cell.row), column: Int32(cell.column))).inserted
                else { return nil }
            }
        }
        for link in links where link.kind.rawValue == "ms:threadedComment" {
            guard case .part(let part) = link.target, let cells = try Self.talks(part, package, limits) else {
                return nil
            }
            taken.formUnion(cells)
        }
        if let id = scan.legacyDrawings.first {
            // the pictures of the headers have a drawing of their own, and it is not for notes
            guard let link = graph.relationship(from: sheet, id: id), link.kind.rawValue == "vmlDrawing",
                !scan.pageDrawings.contains(id), let part = own(link, MarkVML.contentType),
                let found = try MarkVMLScan.read(part, from: package, limits: limits)
            else { return nil }
            drawing = (part, found)
            guard taken.isSubset(of: found.shown) else { return nil }
            taken.formUnion(found.cells)
        }
        guard taken.isEmpty || drawing != nil else { return nil }
    }

    private static func comments(
        _ part: PartName, _ package: ZipPackage, _ limits: ReadLimits
    ) throws(ExecutionError) -> Comments? {
        let comment = id("comment")
        let outline = try MarkOutline.read(
            part, from: package, limits: limits, vocabulary: vocabulary, elements: [main("comment")],
            attributes: [reference], keeps: { name, _, _ in name != nil && name == comment })
        let authors = outline.nodes.filter { $0.depth == 1 && $0.name == id("authors") }
        let lists = outline.nodes.filter { $0.depth == 1 && $0.name == id("commentList") }
        guard outline.rootName == id("comments"), authors.count == 1, lists.count == 1, let first = authors.first,
            let list = lists.first
        else { return nil }
        return Comments(part: part, outline: outline, authors: first, list: list)
    }

    private static func talks(
        _ part: PartName, _ package: ZipPackage, _ limits: ReadLimits
    ) throws(ExecutionError) -> [MarkAreas.Cell]? {
        let handler = GridThreadsHandler()
        do throws(PartReadError) {
            let reader = XMLReader(vocabulary: GridThreadsHandler.vocabulary, limits: limits)
            _ = try reader.parse(try package.stream(part), handler: handler)
        } catch {
            throw PartTransformer.map(error, part: part)
        }
        // a parse that was cut short says so in its summary only
        try Executor.checkCancellation()
        return handler.isBroken
            ? nil : handler.remarks.map { MarkAreas.Cell(row: $0.place.firstRow, column: $0.place.firstColumn) }
    }

    // MARK: the changes

    /// What the plan of the book does with it: names for new parts, types, numbers of shapes.
    struct Tools {
        var blocks: MarkShapeBlocks
        /// Of the workbook, with the "/" at the end.
        let folder: String
        let author: String
        let contentTypes: ContentTypes
    }

    struct Edits {
        var changed: [(part: PartName, patches: MarkPatches)] = []
        var added: [MarkPlan.NewPart] = []
        var announced = MarkSheetNotes()
    }

    /// `notes` are at cells that are not `taken`, each at its own.
    mutating func add(
        _ notes: [MarkSheetNotes.Note], tools: inout Tools, types: inout MarkTypes,
        name free: (_ base: String, _ fileExtension: String) -> PartName
    ) throws(ExecutionError) -> Edits {
        var edits = Edits()
        edits.announced.notes = notes.sorted { ($0.row, $0.column) < ($1.row, $1.column) }
        let notes = edits.announced.notes
        guard !notes.isEmpty else { return edits }

        if let comments {
            edits.announced.comments = comments.part
            edits.changed.append((comments.part, try Self.patches(comments, notes, author: tools.author)))
        } else {
            let part = free(tools.folder + "comments", "xml")
            edits.announced.comments = part
            edits.added.append(
                MarkPlan.NewPart(
                    part: part, type: Self.commentsType,
                    content: try Self.newComments(notes, author: tools.author), owner: sheet))
            types.add(part, type: Self.commentsType)
            _ = link("comments", part)
        }

        let blocks = (0..<(notes.count + MarkVML.perBlock - 1) / MarkVML.perBlock).map { _ in tools.blocks.takeBlock() }
        if let drawing {
            edits.announced.drawing = drawing.part
            let hasPrefixes = drawing.scan.hasPrefixes
            var patches = MarkPatches()
            if let known = drawing.scan.blocks {
                let all = ([known.text.trimmed].filter { !$0.isEmpty } + blocks.map(String.init))
                patches.set(known.place, to: all.joined(separator: ","))
            }
            patches.insert(
                (drawing.scan.hasNoteType ? "" : MarkVML.shapeType(hasPrefixes: hasPrefixes))
                    + shapes(notes, blocks, order: drawing.scan.childCount, hasPrefixes: hasPrefixes),
                at: drawing.scan.end)
            edits.changed.append((drawing.part, patches))
        } else {
            let part = free(tools.folder + "drawings/vmlDrawing", "vml")
            edits.announced.drawing = part
            let content =
                MarkVML.head(blocks: blocks) + MarkVML.shapeType(hasPrefixes: true)
                + shapes(notes, blocks, order: 0, hasPrefixes: true) + MarkVML.tail
            edits.added.append(
                MarkPlan.NewPart(part: part, type: MarkVML.contentType, content: Array(content.utf8), owner: sheet))
            switch tools.contentTypes.contentType(of: part) {
            case MarkVML.contentType: break
            case nil: types.add(fileExtension: "vml", type: MarkVML.contentType)
            default: types.add(part, type: MarkVML.contentType)
            }
            edits.announced.legacyDrawing = link("vmlDrawing", part)
        }

        if !relationships.isEmpty {
            if hasRelationships {
                edits.changed.append((relationships.part, try relationships.patches()))
            } else {
                let part = relationships.part
                edits.added.append(
                    MarkPlan.NewPart(
                        part: part, type: Self.relationshipsType, content: try relationships.newPart(), owner: nil))
                if tools.contentTypes.contentType(of: part) != Self.relationshipsType {
                    types.add(part, type: Self.relationshipsType)
                }
            }
        }
        return edits
    }

    private mutating func link(_ kind: String, _ part: PartName) -> String {
        let used = scan.usedRelationships
        return relationships.add(kind, to: part.path(from: sheet), isTaken: { used.contains($0.lowercased()) })
    }

    private func shapes(
        _ notes: [MarkSheetNotes.Note], _ blocks: [Int], order: Int, hasPrefixes: Bool
    ) -> String {
        let merges = Dictionary(
            scan.layout.merges.map { (MarkAreas.Cell(row: $0.firstRow, column: $0.firstColumn), $0.lastColumn) },
            uniquingKeysWith: { first, _ in first })
        var markup = ""
        for (index, note) in notes.enumerated() {
            let size = MarkVML.size(of: note.text)
            let cell = MarkAreas.Cell(row: Int32(note.row), column: Int32(note.column))
            let box = scan.layout.box(
                row: note.row - 1, column: note.column - 1,
                lastColumn: merges[cell].map { Int($0) - 1 } ?? note.column - 1, width: size.width, height: size.height)
            markup += MarkVML.shape(
                number: blocks[index / MarkVML.perBlock] * 1_024 + index % MarkVML.perBlock + 1,
                order: order + index + 1, row: note.row - 1, column: note.column - 1, box: box,
                hasPrefixes: hasPrefixes)
        }
        return markup
    }

    // MARK: the texts

    static let commentsType = "application/vnd.openxmlformats-officedocument.spreadsheetml.comments+xml"
    static let relationshipsType = "application/vnd.openxmlformats-package.relationships+xml"

    private static func xstring(_ text: String) throws(ExecutionError) -> String {
        guard let escaped = XMLEscape.text(MarkText.escaped(text)) else { throw .unwritable(reason: "text") }
        return String(decoding: escaped, as: UTF8.self)
    }

    /// The font is the one Excel gives a new note: without one it is not said anywhere what it would be.
    private static func markup(
        _ notes: [MarkSheetNotes.Note], author: Int, prefix p: String
    ) throws(ExecutionError) -> String {
        var markup = ""
        for note in notes {
            markup += """
                <\(p)comment ref="\(CompareAddress(row: note.row, column: note.column).text)" authorId="\(author)" \
                shapeId="0"><\(p)text><\(p)r><\(p)rPr><\(p)sz val="9"/><\(p)color indexed="81"/>\
                <\(p)rFont val="Tahoma"/><\(p)family val="2"/></\(p)rPr><\(p)t xml:space="preserve">
                """
            markup += try xstring(note.text)
            markup += "</\(p)t></\(p)r></\(p)text></\(p)comment>"
        }
        return markup
    }

    private static func patches(
        _ comments: Comments, _ notes: [MarkSheetNotes.Note], author: String
    ) throws(ExecutionError) -> MarkPatches {
        var patches = MarkPatches()
        let p = comments.outline.prefix
        let number = id("author").flatMap { comments.authors.children[$0] } ?? 0
        for (node, markup) in [
            (comments.authors, "<\(p)author>\(try xstring(author))</\(p)author>"),
            (comments.list, try markup(notes, author: number, prefix: p)),
        ] {
            if let opened = node.opened(with: markup) {
                patches.replace(node.span, with: opened)
            } else {
                patches.insert(markup, at: node.lastChildEnd ?? node.contentStart)
            }
        }
        return patches
    }

    private static func newComments(
        _ notes: [MarkSheetNotes.Note], author: String
    ) throws(ExecutionError) -> [UInt8] {
        Array(
            (MarkText.declaration + "<comments xmlns=\"\(MarkText.namespace(isStrict: false))\"><authors><author>"
                + (try xstring(author)) + "</author></authors><commentList>"
                + (try markup(notes, author: 0, prefix: ""))
                + "</commentList></comments>").utf8)
    }
}

/// Which notes get a place.
struct MarkNoteChoice {
    /// Of all texts of one book together, as they are written: a part is made in memory.
    static let textLimit = 64 << 20

    private(set) var placed: [PartName: [MarkSheetNotes.Note]] = [:]
    private(set) var count = 0

    /// In the order of the list, which is that of importance.
    init(
        _ wanted: [MarkedSheet.Note], sheets: [String: PartName], hosts: [PartName: MarkNoteHost]
    ) throws(ExecutionError) {
        guard !hosts.isEmpty else { return }
        let heads = Self.heads(wanted, sheets: sheets, hosts: hosts)
        var taken = hosts.mapValues(\.taken)
        // a note of several cells does not take the place of another one
        var reserved: [PartName: Set<MarkAreas.Cell>] = [:]
        if wanted.contains(where: { $0.stretch != nil }) {
            for note in wanted {
                guard let part = sheets[note.link.sheet], let cell = Self.cell(note.link.address) else { continue }
                reserved[part, default: []].insert(heads[part]?[cell] ?? cell)
            }
        }
        var length = 0
        for (index, note) in wanted.enumerated() where count < MarkedBook.noteLimit {
            if index % 4_096 == 0 { try Executor.checkCancellation() }
            guard let part = sheets[note.link.sheet], let cell = Self.cell(note.link.address), taken[part] != nil else {
                continue
            }
            var (address, place, asked) = (note.link.address, heads[part]?[cell] ?? cell, note.text)
            if taken[part]?.contains(place) == true, let stretch = note.stretch {
                for other in stretch.others(after: note.link.address) {
                    guard let cell = Self.cell(other) else { break }
                    let head = heads[part]?[cell] ?? cell
                    if taken[part]?.contains(head) == true || reserved[part]?.contains(head) == true { continue }
                    (address, place, asked) = (other, head, stretch.text)
                    break
                }
            }
            let text = MarkText.noteText(asked)
            guard !text.isEmpty, taken[part]?.contains(place) == false else { continue }
            length += text.utf8.count
            guard length <= Self.textLimit else { return }
            taken[part]?.insert(place)
            count += 1
            placed[part, default: []].append(
                MarkSheetNotes.Note(row: Int(place.row), column: Int(place.column), wanted: address, text: text))
        }
    }

    private static func cell(_ address: CompareAddress) -> MarkAreas.Cell? {
        guard 1...XMLCellAddress.maxRow ~= address.row, 1...XMLCellAddress.maxColumn ~= address.column else {
            return nil
        }
        return MarkAreas.Cell(row: Int32(address.row), column: Int32(address.column))
    }

    /// Cells inside a merged area → its first cell, the only one that is seen.
    private static func heads(
        _ wanted: [MarkedSheet.Note], sheets: [String: PartName], hosts: [PartName: MarkNoteHost]
    ) -> [PartName: [MarkAreas.Cell: MarkAreas.Cell]] {
        var cells: [PartName: Set<MarkAreas.Cell>] = [:]
        for note in wanted {
            guard let part = sheets[note.link.sheet] else { continue }
            for address in [note.link.address] + (note.stretch?.others(after: note.link.address) ?? []) {
                if let cell = cell(address) { cells[part, default: []].insert(cell) }
            }
        }
        var result: [PartName: [MarkAreas.Cell: MarkAreas.Cell]] = [:]
        for (part, host) in hosts {
            guard let found = cells[part]?.sorted(), !host.scan.layout.merges.isEmpty else { continue }
            for area in host.scan.layout.merges {
                // the first cell in its rows
                var (low, high) = (0, found.count)
                while low < high {
                    let middle = (low + high) / 2
                    if found[middle].row < area.firstRow { low = middle + 1 } else { high = middle }
                }
                while low < found.count, found[low].row <= area.lastRow {
                    let cell = found[low]
                    low += 1
                    guard area.firstColumn <= cell.column, cell.column <= area.lastColumn else { continue }
                    result[part, default: [:]][cell] =
                        result[part]?[cell] ?? MarkAreas.Cell(row: area.firstRow, column: area.firstColumn)
                }
            }
        }
        return result
    }
}

extension PartName {
    /// As a relationship of `owner` names it: `../comments1.xml`.
    func path(from owner: PartName) -> String {
        let here = owner.rawValue.split(separator: "/").dropLast()
        let there = rawValue.split(separator: "/")
        let common = zip(here, there.dropLast()).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: here.count - common) + there.dropFirst(common).map(String.init))
            .joined(separator: "/")
    }
}
