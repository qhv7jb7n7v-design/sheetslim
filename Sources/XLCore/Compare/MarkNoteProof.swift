import XLPackage

// The check of the notes of a marked copy (design 10.1, section 6.1). Everything is read from the copy by libxml2 alone
// and held against the book and against what the caller asked for, not against what the writer says it did: of the plan
// only the sheets, the names of their parts and the cells are taken, and the cells are looked up in the request.

struct MarkNoteProof {
    let plan: MarkPlan
    /// Of the copy, by their parts.
    let sheets: [PartName: MarkSheetFacts]
    let before: ZipPackage
    let after: ZipPackage
    /// Of the copy.
    let graph: PackageGraph
    let names: SheetDirectory?
    let limits: ReadLimits

    private struct Request: Hashable {
        let sheet: String
        let address: CompareAddress
    }

    private struct Asked {
        let number: Int
        let text: String
    }

    func failures() throws -> [(L1Reason, PartName)] {
        var failures: [(L1Reason, PartName)] = []
        var count = 0
        let requests = Dictionary(
            plan.wantedNotes.enumerated().map { number, note in
                (Request(sheet: note.link.sheet, address: note.link.address), [Asked(number: number, text: note.text)])
            }, uniquingKeysWith: +)
        // by any cell but the first of several that one note speaks of
        var stretches: [Request: [Asked]] = [:]
        for (number, note) in plan.wantedNotes.enumerated() {
            guard let stretch = note.stretch else { continue }
            for address in stretch.others(after: note.link.address) {
                stretches[Request(sheet: note.link.sheet, address: address), default: []]
                    .append(Asked(number: number, text: stretch.text))
            }
        }
        var answered: Set<Int> = []
        // every drawing of the copy: a number may stand in it once. One that is no XML has nothing new in it
        var shapes: [String: Int] = [:]
        for part in after.index.parts where graph.contentTypes.contentType(of: part) == MarkVML.contentType {
            try Task.checkCancellation()
            guard let facts = try? read(MarkDrawingFacts(), part, of: after) else { continue }
            for id in facts.ids { shapes[id, default: 0] += 1 }
        }
        try Task.checkCancellation()
        var seen: Set<PartName> = []
        for (sheet, notes) in plan.notes.sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            count += notes.notes.count
            guard let name = name(of: sheet), let facts = sheets[sheet] else {
                failures.append((.modelDiffers, sheet))
                continue
            }
            // two sheets in one part would each show the notes of the other
            let isOwn = seen.insert(notes.comments).inserted && seen.insert(notes.drawing).inserted
            if !isOwn || !leads(from: sheet, facts, to: notes) { failures.append((.brokenRelationship, sheet)) }
            // at the cell itself, unless a merged area hides it
            let covered = Self.covered(notes.notes.map(\.wanted), by: facts)
            let noted = try cells(of: notes, in: sheet)
            var late: [(first: CompareAddress, place: CompareAddress)] = []
            let isAsked = notes.notes.allSatisfy { note in
                let request = Request(sheet: name, address: note.wanted)
                func answers(_ asked: [Asked]?) -> Int? {
                    asked?.first { !answered.contains($0.number) && Self.holds(note.text, $0.text) }?.number
                }
                let own = XMLCellAddress(row: note.wanted.row, column: note.wanted.column)
                guard covered != nil,
                    XMLCellAddress(row: note.row, column: note.column) == covered?[note.wanted] ?? own
                else { return false }
                if let number = answers(requests[request]) { return answered.insert(number).inserted }
                guard let number = answers(stretches[request]) else { return false }
                late.append((plan.wantedNotes[number].link.address, note.wanted))
                return answered.insert(number).inserted
            }
            if !isAsked || !isFirstTaken(late, noted ?? [], facts) { failures.append((.modelDiffers, sheet)) }
            let drawn = try shown(by: notes, shapes)
            if noted == nil { failures.append((.contentChanged, notes.comments)) }
            // every note, for Excel refuses a book where one has a shape and another has none
            if drawn == nil || !(noted ?? []).isSubset(of: drawn ?? []) {
                failures.append((.contentChanged, notes.drawing))
            }
        }
        if count != plan.noteCount || count > MarkedBook.noteLimit {
            failures.append((.modelDiffers, .contentTypes))
        }
        return failures
    }

    /// A note that is not at the first of its cells: the first one has another note.
    private func isFirstTaken(
        _ late: [(first: CompareAddress, place: CompareAddress)], _ noted: Set<XMLCellAddress>, _ facts: MarkSheetFacts
    ) -> Bool {
        guard !late.isEmpty else { return true }
        guard let covered = Self.covered(late.map(\.first), by: facts) else { return false }
        return late.allSatisfy { item in
            let own = XMLCellAddress(row: item.first.row, column: item.first.column)
            return item.first != item.place && noted.contains(covered[item.first] ?? own)
        }
    }

    private func name(of sheet: PartName) -> String? {
        let found = (names?.entries ?? []).filter { $0.part == sheet }
        guard found.count == 1, case .value(let name) = found.first?.name else { return nil }
        return name.value
    }

    private func read<Handler: MarkNoteFacts>(
        _ handler: Handler, _ part: PartName, of package: ZipPackage
    ) throws -> Handler {
        let summary = try XMLReader(vocabulary: Handler.vocabulary, limits: limits)
            .parse(try package.stream(part), handler: handler)
        if summary.cancelled { throw CancellationError() }
        return handler
    }

    // MARK: the sheet

    private func leads(from sheet: PartName, _ facts: MarkSheetFacts, to notes: MarkSheetNotes) -> Bool {
        let links = graph.relationships(from: sheet).filter { $0.kind.rawValue == "comments" }
        guard links.count == 1, links.first?.target == .part(notes.comments), facts.drawings.count == 1,
            let id = facts.drawings.first ?? nil, let drawing = graph.relationship(from: sheet, id: id)
        else { return false }
        return drawing.kind.rawValue == "vmlDrawing" && drawing.target == .part(notes.drawing)
            && graph.incoming(to: notes.comments).count == 1 && graph.incoming(to: notes.drawing).count == 1
    }

    /// The text is the one that was asked for, or as much of it as a cell takes.
    private static func holds(_ text: String, _ wanted: String) -> Bool {
        var units: [UInt16] = []
        var previous: UInt16 = 0
        for unit in wanted.utf16 where unit != 0 {
            if !(unit == 10 && previous == 13) { units.append(unit == 13 ? 10 : unit) }
            previous = unit
        }
        let own = Array(text.utf16)
        return own == units || (units.count > 32_767 && 32_766...32_767 ~= own.count && units.starts(with: own))
    }

    /// Cells of `wanted` that a merged area hides → the first cell of that.
    private static func covered(
        _ wanted: [CompareAddress], by facts: MarkSheetFacts
    ) -> [CompareAddress: XMLCellAddress]? {
        let byRow = Dictionary(grouping: wanted, by: \.row)
        let rows = byRow.keys.sorted()
        var found: [CompareAddress: XMLCellAddress] = [:]
        for text in facts.merges {
            let ends = text.trimmed.split(separator: ":").map { cellAddress(String($0)) }
            guard let one = ends.first ?? nil, let other = ends.last ?? nil else { return nil }
            let first = XMLCellAddress(row: min(one.row, other.row), column: min(one.column, other.column))
            let height = abs(one.row - other.row) + 1
            let columns = first.column...max(one.column, other.column)
            let range = first.row...first.row + height - 1
            for row in height < rows.count ? Array(range) : rows.filter(range.contains) {
                for address in byRow[row] ?? [] where columns.contains(address.column) && found[address] == nil {
                    found[address] = first
                }
            }
        }
        return found
    }

    // MARK: the parts

    /// Those of all notes and talks of the sheet; nil: a note is not as it should be.
    private func cells(of notes: MarkSheetNotes, in sheet: PartName) throws -> Set<XMLCellAddress>? {
        let old =
            before.index.entry(for: notes.comments) == nil
            ? MarkCommentFacts() : try read(MarkCommentFacts(), notes.comments, of: before)
        let new = try read(MarkCommentFacts(), notes.comments, of: after)
        guard new.authors.count == old.authors.count + 1, new.authors.starts(with: old.authors),
            new.authors.last.flatMap(ExcelText.shown) == plan.noteAuthor,
            new.comments.map(\.digest).starts(with: old.comments.map(\.digest)),
            new.comments.count == old.comments.count + notes.notes.count
        else { return nil }
        var taken = Set(old.comments.compactMap(\.cell))
        // an area, or one cell twice: which shape is whose cannot be told
        guard taken.count == old.comments.count else { return nil }
        for link in graph.relationships(from: sheet) where link.kind.rawValue == "ms:threadedComment" {
            guard case .part(let part) = link.target else { return nil }
            taken.formUnion(try read(MarkTalkFacts(), part, of: after).cells)
        }
        for (note, comment) in zip(notes.notes, new.comments.dropFirst(old.comments.count)) {
            guard let cell = comment.cell, cell.row == note.row, cell.column == note.column, comment.isPlain,
                taken.insert(cell).inserted, comment.author == old.authors.count,
                let text = ExcelText.shown(comment.text), text.utf8.elementsEqual(note.text.utf8)
            else { return nil }
        }
        return taken
    }

    /// The cells that have the shape of a note; nil: a shape is not as it should be.
    private func shown(by notes: MarkSheetNotes, _ shapes: [String: Int]) throws -> Set<XMLCellAddress>? {
        let isNew = before.index.entry(for: notes.drawing) == nil
        let old = isNew ? MarkDrawingFacts() : try read(MarkDrawingFacts(), notes.drawing, of: before)
        let new = try read(MarkDrawingFacts(), notes.drawing, of: after)
        guard new.items.map(\.digest).starts(with: old.items.map(\.digest)),
            new.maps.count == old.maps.count + (isNew ? 1 : 0),
            zip(old.maps, new.maps).allSatisfy({ $1.starts(with: $0) })
        else { return nil }
        var left = Set(notes.notes.map { XMLCellAddress(row: $0.row, column: $0.column) })
        let taken = Set(old.items.compactMap(\.cell))
        var kinds: [MarkDrawingFacts.Kind: Int] = [:]
        for item in new.items.dropFirst(old.items.count) {
            kinds[item.kind, default: 0] += 1
            guard item.kind == .shape else { continue }
            guard let cell = item.cell, left.remove(cell) != nil, !taken.contains(cell), item.isHidden, item.isNote,
                item.type == Self.noteType, Self.isOnSheet(item.anchor),
                let id = item.id, shapes[id] == 1, let number = Int(id.dropFirst("_x0000_s".count)),
                id.hasPrefix("_x0000_s"), number % 1_024 != 0,
                new.maps.first.map({ $0.contains(number / 1_024) }) ?? true
            else { return nil }
        }
        let isRight =
            left.isEmpty && new.types.contains(Self.noteType) && kinds[.shape] == notes.notes.count
            && kinds[.other] == nil
            && kinds[.layout, default: 0] == (isNew ? 1 : 0)
            && kinds[.type, default: 0] == (old.types.contains(Self.noteType) ? 0 : 1)
        return isRight ? Set(new.items.filter { $0.kind == .shape }.compactMap(\.cell)) : nil
    }

    /// The box of text among the kinds of shapes of Office (number 202).
    private static let noteType = "_x0000_t202"

    private static func isOnSheet(_ anchor: [Int]) -> Bool {
        guard anchor.count == 8, anchor.allSatisfy({ $0 >= 0 }) else { return false }
        return anchor[0] < XMLCellAddress.maxColumn && anchor[4] < XMLCellAddress.maxColumn
            && anchor[2] < XMLCellAddress.maxRow && anchor[6] < XMLCellAddress.maxRow
            && (anchor[0], anchor[1]) <= (anchor[4], anchor[5]) && (anchor[2], anchor[3]) <= (anchor[6], anchor[7])
    }
}

// MARK: - what is read

private protocol MarkNoteFacts: XMLEventHandler {
    static var vocabulary: XMLVocabulary { get }
}

/// One number for all that is said from one tag to another.
private struct MarkDigest {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func mix(_ text: String) {
        for byte in text.utf8 { value = (value ^ UInt64(byte)) &* 0x100_0000_01b3 }
        // no byte of UTF-8: two texts are not one
        value = (value ^ 0xFF) &* 0x100_0000_01b3
    }

    mutating func mix(_ element: borrowing XMLStartElement) {
        mix("<\(element.depth) \(element.name?.rawValue ?? -1)")
        var all = ""
        element.forEachNamedAttribute { name, namespace, value in
            all += "\u{1}\(namespace ?? "")\u{2}\(name)\u{3}\(value)"
        }
        mix(all)
    }
}

private func cellAddress(_ text: String) -> XMLCellAddress? {
    Array(text.utf8).withUnsafeBufferPointer { XMLCellAddress($0) }
}

private final class MarkCommentFacts: MarkNoteFacts {
    struct Comment {
        /// Nil: an area, or nothing that is a cell.
        var cell: XMLCellAddress?
        var author: Int?
        var text = ""
        var digest: UInt64 = 0
        /// One run of text and nothing else.
        var isPlain = true
    }

    private static func main(_ local: String) -> XMLName { XMLName(.spreadsheetML, local) }
    static let vocabulary = XMLVocabulary(
        ["author", "comment", "t", "text", "r", "rPr", "sz", "color", "rFont", "family"].map(main)
            + [XMLName(nil, "ref"), XMLName(nil, "authorId")])
    private let author = vocabulary.id(of: main("author"))
    private let comment = vocabulary.id(of: main("comment"))
    private let text = vocabulary.id(of: main("t"))
    private let run = vocabulary.id(of: main("r"))
    private let reference = vocabulary.id(of: XMLName(nil, "ref"))
    private let authorNumber = vocabulary.id(of: XMLName(nil, "authorId"))

    private(set) var authors: [String] = []
    private(set) var comments: [Comment] = []
    private var open: Comment?
    private var digest = MarkDigest()
    private var runs = 0

    let wantsTextRuns = true

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        if element.name != nil, element.name == comment {
            open = Comment(
                cell: reference.flatMap { element.attribute($0) }.flatMap(cellAddress),
                author: authorNumber.flatMap { element.attribute($0) }.flatMap { Int($0) })
            digest = MarkDigest()
            runs = 0
        }
        if open != nil {
            digest.mix(element)
            if element.name == nil { open?.isPlain = false }
            if element.name != nil, element.name == run { runs += 1 }
        }
        return element.name != nil && (element.name == author || element.name == text) ? .collectText : .proceed
    }

    func textRun(_ value: String, depth: Int) -> XMLDirective {
        if open != nil { digest.mix(value) }
        return .proceed
    }

    func text(_ value: String, of name: XMLNameID?, depth: Int) -> XMLDirective {
        if name == author, open == nil { authors.append(value) } else { open?.text += value }
        return .proceed
    }

    func end(_ name: XMLNameID?, depth: Int) -> XMLDirective {
        if open != nil { digest.mix(">\(depth)") }
        if name != nil, name == comment, var found = open {
            found.digest = digest.value
            found.isPlain = found.isPlain && runs == 1
            comments.append(found)
            open = nil
        }
        return .proceed
    }
}

private final class MarkTalkFacts: MarkNoteFacts {
    private static let comment = XMLName(.threadedComments, "threadedComment")
    static let vocabulary = XMLVocabulary([comment, XMLName(nil, "ref")])
    private(set) var cells: [XMLCellAddress] = []

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        if element.name != nil, element.name == Self.vocabulary.id(of: Self.comment),
            let cell = Self.vocabulary.id(of: XMLName(nil, "ref")).flatMap({ element.attribute($0) }).flatMap(
                cellAddress)
        {
            cells.append(cell)
        }
        return .proceed
    }
}

private final class MarkDrawingFacts: MarkNoteFacts {
    enum Kind { case layout, type, shape, other }
    /// A child of the root.
    struct Item {
        let kind: Kind
        var digest: UInt64 = 0
        var id: String?
        /// Of a shape, without its "#".
        var type: String?
        var isHidden = false
        var isNote = false
        var row: Int?
        var column: Int?
        var anchor: [Int] = []

        var cell: XMLCellAddress? {
            guard isNote, let row, let column else { return nil }
            return XMLCellAddress(row: row + 1, column: column + 1)
        }
    }

    private static let layout = XMLName(.vmlOffice, "shapelayout")
    private static let map = XMLName(.vmlOffice, "idmap")
    private static let type = XMLName(.vml, "shapetype")
    private static let shape = XMLName(.vml, "shape")
    private static let client = XMLName(.vmlExcel, "ClientData")
    private static let facts = ["Row", "Column", "Anchor"].map { XMLName(.vmlExcel, $0) }
    private static let plain = ["id", "type", "style", "data", "ObjectType"].map { XMLName(nil, $0) }
    private static let officeID = XMLName(.vmlOffice, "spid")
    static let vocabulary = XMLVocabulary([layout, map, type, shape, client, officeID] + facts + plain)

    private(set) var items: [Item] = []
    /// `data` of each `o:idmap`.
    private(set) var maps: [[Int]] = []
    /// Ids of `shapetype`.
    private(set) var types: Set<String> = []
    /// Of shapes, both kinds.
    private(set) var ids: [String] = []
    private var digest = MarkDigest()

    let wantsTextRuns = true

    private static func id(_ name: XMLName) -> XMLNameID? { vocabulary.id(of: name) }

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        func value(_ name: XMLName) -> String? { Self.id(name).flatMap { element.attribute($0) } }
        func plain(_ name: String) -> String? { value(XMLName(nil, name)) }
        guard element.depth > 0 else { return .proceed }
        let name = element.name
        let kind: Kind
        switch name {
        case nil: kind = .other
        case Self.id(Self.layout): kind = .layout
        case Self.id(Self.type): kind = .type
        case Self.id(Self.shape): kind = .shape
        default: kind = .other
        }
        if element.depth == 1 {
            digest = MarkDigest()
            items.append(Item(kind: kind))
        }
        if name != nil, name == Self.id(Self.map) {
            // the only thing of the old drawing that changes
            guard let data = plain("data") else {
                digest.mix(element)
                return .proceed
            }
            maps.append(data.split(separator: ",").map { Int(String($0).trimmed) ?? -1 })
            return .proceed
        }
        digest.mix(element)
        guard !items.isEmpty, name != nil else { return .proceed }
        let last = items.count - 1
        switch kind {
        case .type: if let id = plain("id") { types.insert(id) }
        case .shape:
            let id = plain("id")
            ids += [id, value(Self.officeID)].compactMap { $0 }
            guard element.depth == 1 else { break }
            items[last].id = id
            items[last].type = plain("type").flatMap { $0.hasPrefix("#") ? String($0.dropFirst()) : nil }
            items[last].isHidden = (plain("style") ?? "").split(separator: ";").contains {
                $0.filter { !$0.isWhitespace } == "visibility:hidden"
            }
        case .layout, .other:
            if name == Self.id(Self.client) { items[last].isNote = plain("ObjectType") == "Note" }
            if Self.facts.contains(where: { Self.id($0) == name }) { return .collectText }
        }
        return .proceed
    }

    func textRun(_ value: String, depth: Int) -> XMLDirective {
        digest.mix(value)
        return .proceed
    }

    func text(_ value: String, of name: XMLNameID?, depth: Int) -> XMLDirective {
        guard !items.isEmpty else { return .proceed }
        let last = items.count - 1
        if name == Self.id(Self.facts[0]) {
            items[last].row = Int(value.trimmed)
        } else if name == Self.id(Self.facts[1]) {
            items[last].column = Int(value.trimmed)
        } else {
            items[last].anchor = value.split(separator: ",").map { Int(String($0).trimmed) ?? -1 }
        }
        return .proceed
    }

    func end(_ name: XMLNameID?, depth: Int) -> XMLDirective {
        guard depth > 0, !items.isEmpty else { return .proceed }
        digest.mix(">\(depth)")
        if depth == 1 { items[items.count - 1].digest = digest.value }
        return .proceed
    }
}
