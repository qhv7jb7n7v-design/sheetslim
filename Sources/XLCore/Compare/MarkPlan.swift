import XLPackage

/// Everything a marked copy differs in from the book, known before a file is made: the changed parts, the parts that
/// go, the new ones.
struct MarkPlan {
    struct NewPart {
        let part: PartName
        let type: String
        let content: [UInt8]
        /// The sheet whose relationship leads to it; nil: the workbook has it, or it holds relationships itself.
        var owner: PartName?
    }

    /// What the book itself says, whatever there is to mark: also the answer to "can it be done at all".
    struct Book {
        var workbook: MarkWorkbook
        var relationships: MarkRelationships
        var types: MarkTypes
        var styles: MarkStyles
        let isStrict: Bool
        /// The relationships of office documents have the types of Strict.
        let hasStrictRelationships: Bool
    }

    private(set) var changed: [PartName: SplicePatchList] = [:]
    private(set) var removed: [PartName] = []
    private(set) var added: [NewPart] = []
    private(set) var sheetName = ""
    private(set) var sheetPart = PartName(rawValue: "")
    private(set) var marks = MarkedCells()
    private(set) var droppedRows = 0

    // for the check of the copy: what was asked for, not how it was done
    /// By the part of the sheet.
    private(set) var diffs: [PartName: SheetDiff] = [:]
    private(set) var list: MarkChangesSheet
    /// The first number of a mark in `dxfs`, and the colours from there on.
    private(set) var formatBase = 0
    private(set) var tones: [CompareTone] = []
    /// By the part of the sheet.
    private(set) var notes: [PartName: MarkSheetNotes] = [:]
    private(set) var wantedNotes: [MarkedSheet.Note] = []
    private(set) var noteAuthor = ""
    private(set) var noteCount = 0

    var cuts: ContentCuts { ContentCuts(parts: changed, removed: removed) }

    static func read(
        _ context: AnalysisContext, _ package: ZipPackage, _ limits: ReadLimits
    ) throws(ExecutionError) -> Book {
        guard let main = context.format.mainPart else { throw .sourceNotWritable }
        guard context.sheets.source == .workbookXML else { throw .sourcePartUnreadable(main) }
        let workbook = try MarkWorkbook(main, package, limits)
        let isStrict = context.format.conformance.map { $0 == .strict } ?? (workbook.conformance == .strict)
        let styles = context.graph.relationships(from: main).filter { $0.kind.rawValue == "styles" }
            .compactMap { relationship in
                if case .part(let part) = relationship.target { part } else { nil }
            }
        return Book(
            workbook: workbook,
            relationships: try MarkRelationships(of: main, isStrict: isStrict, package, limits),
            types: try MarkTypes(package, limits), styles: try MarkStyles(styles.first, package, limits),
            isStrict: workbook.conformance == .strict, hasStrictRelationships: isStrict)
    }

    init(
        _ diff: BookDiff, sheet: MarkedSheet, context: AnalysisContext, package: ZipPackage, limits: ReadLimits
    ) throws(ExecutionError) {
        var book = try Self.read(context, package, limits)
        let main = book.workbook.part
        let folder = String(main.rawValue[...(main.rawValue.lastIndex(of: "/") ?? main.rawValue.startIndex)])
        list = MarkChangesSheet(sheet, sheets: Set(book.workbook.sheetNames))
        droppedRows = list.dropped
        sheetName = MarkText.sheetName(sheet.name, taken: book.workbook.sheetNames)

        // the sheets: first all of them are read, for the styles must know which colours there are
        var wanted: [PartName: SheetDiff] = [:]
        for item in diff.sheets where item.kind == .matched && !item.isOpaque {
            guard let entry = Self.entry(of: item, in: context.sheets) else {
                throw .unwritable(reason: "sheetOfAnotherBook")
            }
            guard let part = entry.part, entry.kind == .worksheet else { continue }
            wanted[part] = item
        }
        wantedNotes = sheet.notes
        noteAuthor = MarkText.noteText(sheet.noteAuthor)
        let sheets = sheet.notes.isEmpty ? [:] : Self.sheetsByName(context.sheets)
        let noted = Set(sheet.notes.compactMap { sheets[$0.link.sheet] })
        var hosts: [PartName: MarkNoteHost] = [:]
        var scans: [(part: PartName, scan: MarkSheetScan, marks: MarkAreas?)] = []
        for part in context.sheets.entries.compactMap(\.part) {
            try Executor.checkCancellation()
            let item = wanted[part].flatMap { Self.hasMarks($0) ? $0 : nil }
            let scan = try MarkSheetScan.read(
                part, from: package, limits: limits, isWhole: item != nil || noted.contains(part),
                isForNotes: noted.contains(part))
            if noted.contains(part) {
                hosts[part] = try MarkNoteHost.read(part, scan, book, context, package, limits)
            }
            let marks = item.map { MarkAreas($0, used: scan.used) }
            scans.append((part, scan, marks))
            if let item, let marks, !marks.areas.isEmpty {
                diffs[part] = item
                self.marks = self.marks + marks.cells
            }
        }
        tones = MarkAreas.tones.filter { tone in scans.contains { $0.marks?.areas[tone] != nil } }
        for tone in tones { book.styles.addFormat(tone) }
        formatBase = tones.first.flatMap { book.styles.formats[$0] } ?? 0
        let free = Self.freeName(package, context.graph, book.types)
        try addNotes(
            MarkNoteChoice(sheet.notes, sheets: sheets, hosts: hosts), hosts, context, package, &book.types,
            folder: folder, name: free)
        for (part, scan, marks) in scans {
            var patches = try scan.patches(marks: marks, formats: book.styles.formats, part: part)
            if let id = notes[part]?.legacyDrawing { scan.addLegacyDrawing(id, to: &patches) }
            try change(part, patches)
        }

        // the new sheet, and the styles it asks for
        let isStrict = book.isStrict
        let content = try list.part(styles: &book.styles, isStrict: isStrict, views: book.workbook.viewCount)
        let own = added.count
        sheetPart = free(folder + "worksheets/sheet", "xml", 1)
        added.append(NewPart(part: sheetPart, type: Self.worksheetType, content: content))
        let id = book.relationships.add(
            "worksheet", to: String(sheetPart.rawValue.dropFirst(folder.count)),
            isTaken: { [workbook = book.workbook] in workbook.uses(relationship: $0) })
        if let part = book.styles.part {
            try change(part, try book.styles.patches())
        } else {
            let part = free(folder + "styles", "xml", nil)
            added.append(
                NewPart(part: part, type: Self.stylesType, content: try book.styles.newPart(isStrict: isStrict)))
            _ = book.relationships.add("styles", to: String(part.rawValue.dropFirst(folder.count)))
        }
        for part in added[own...] { book.types.add(part.part, type: part.type) }

        // Excel makes the chain anew. One that is not surely a chain stays: it holds ids of sheets, not places
        let witness = PartWitness(package, limits: limits)
        for relationship in context.graph.relationships(from: main) where relationship.kind.rawValue == "calcChain" {
            guard case .part(let chain) = relationship.target, !removed.contains(chain),
                RemovablePart.kind(
                    of: chain, in: context.graph, package: package, witness: witness, limits: limits) == .calcChain
            else { continue }
            removed.append(chain)
            book.relationships.remove(to: chain)
            book.types.remove(chain)
        }
        try change(book.workbook.part, try book.workbook.patches(sheet: sheetName, relationship: id))
        try change(book.relationships.part, try book.relationships.patches())
        try change(book.types.part, try book.types.patches())
    }

    /// Notes of sheets whose name one sheet has, which stands in the list once.
    private static func sheetsByName(_ sheets: SheetDirectory) -> [String: PartName] {
        var found: [String: [SheetEntry]] = [:]
        var uses: [PartName: Int] = [:]
        for entry in sheets.entries {
            if case .value(let name) = entry.name { found[name.value, default: []].append(entry) }
            if let part = entry.part { uses[part, default: 0] += 1 }
        }
        return found.compactMapValues { entries in
            guard entries.count == 1, let entry = entries.first, entry.kind == .worksheet, let part = entry.part,
                uses[part] == 1
            else { return nil }
            return part
        }
    }

    private mutating func addNotes(
        _ choice: MarkNoteChoice, _ hosts: [PartName: MarkNoteHost], _ context: AnalysisContext, _ package: ZipPackage,
        _ types: inout MarkTypes, folder: String, name free: (String, String, Int?) -> PartName
    ) throws(ExecutionError) {
        guard choice.count > 0 else { return }
        var tools = MarkNoteHost.Tools(
            blocks: try MarkShapeBlocks(package, context.graph), folder: folder, author: noteAuthor,
            contentTypes: context.graph.contentTypes)
        for (part, placed) in choice.placed.sorted(by: { $0.key < $1.key }) {
            try Executor.checkCancellation()
            guard var host = hosts[part] else { continue }
            let edits = try host.add(placed, tools: &tools, types: &types) { free($0, $1, 1) }
            for (changed, patches) in edits.changed { try change(changed, patches) }
            added += edits.added
            notes[part] = edits.announced
        }
        noteCount = choice.count
    }

    private mutating func change(_ part: PartName, _ patches: MarkPatches) throws(ExecutionError) {
        if !patches.isEmpty { changed[part] = try patches.list(of: part) }
    }

    static let worksheetType = "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"
    static let stylesType = "application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"

    private static func hasMarks(_ diff: SheetDiff) -> Bool {
        diff.cells.contains { $0.kind != .recalculated } || (diff.rows + diff.columns).contains { $0.kind != .removed }
    }

    /// By its place, which the name must confirm; by the name alone if it has no place.
    private static func entry(of diff: SheetDiff, in sheets: SheetDirectory) -> SheetEntry? {
        func name(_ entry: SheetEntry) -> String? {
            if case .value(let text) = entry.name { text.value } else { nil }
        }
        if let index = diff.newIndex, sheets.entries.indices.contains(index) {
            let entry = sheets.entries[index]
            if diff.newName == nil || name(entry) == diff.newName { return entry }
        }
        guard let wanted = diff.newName else { return nil }
        return sheets.entries.first { name($0) == wanted }
    }

    /// A name nothing in the package has or speaks of, a new one with every call: `sheet1.xml`, `sheet2.xml`, …; or
    /// `styles.xml`, `styles1.xml`, …
    private static func freeName(
        _ package: ZipPackage, _ graph: PackageGraph, _ types: MarkTypes
    ) -> (_ base: String, _ fileExtension: String, _ first: Int?) -> PartName {
        var taken = Set(
            graph.relationships.compactMap { relationship in
                if case .missingPart(let part) = relationship.target { part.asciiLowercased } else { nil }
            })
        var next: [String: Int] = [:]
        return { base, fileExtension, first in
            var number = next[base] ?? first
            while true {
                let part = PartName(rawValue: base + (number.map(String.init) ?? "") + "." + fileExtension)
                number = (number ?? 0) + 1
                if package.index.entry(for: part) == nil, !types.names(part),
                    package.index.entry(for: part.relationshipsPart) == nil,
                    taken.insert(part.asciiLowercased).inserted
                {
                    next[base] = number
                    return part
                }
            }
        }
    }

    /// The new parts as the archive takes them.
    func compressed(limits: ReadLimits) throws(ExecutionError) -> [ZipAppendedPart] {
        var result: [ZipAppendedPart] = []
        for item in added {
            try Executor.checkCancellation()
            guard Int64(item.content.count) <= Deflater.bufferLimit else { throw .unwritable(reason: "bufferLimit") }
            var data = item.content.withUnsafeBytes { Deflater.compress($0) }
            // the reader takes no part that is packed too well, and a long list of equal lines is
            let least = limits.leastCompressedSize(uncompressed: Int64(item.content.count))
            var prefix = StoredPrefix(size: Int64(item.content.count))
            while prefix.grow(from: Int64(data.count), to: least) {
                data = item.content.withUnsafeBytes { Deflater.compress($0, storedPrefix: Int(prefix.length)) }
            }
            result.append(
                ZipAppendedPart(
                    part: item.part, data: data, crc32: PartChecksum.crc32(item.content),
                    uncompressedSize: UInt64(item.content.count)))
        }
        return result
    }
}
