import XLPackage

/// The check of a marked copy before it may appear (design 10.1, section 6): it is the book, with what was announced and
/// nothing else. The file is read anew, and by other code than the one that wrote it:
/// - the archive: entries that were not to change have the CRC, the sizes and the fields of the source, and every part
///   inflates to its CRC;
/// - the bytes: a changed part is the source with the announced insertions and numbers (`MarkReplay`, not `PatchedSource`);
/// - the meaning: sheets, workbook, styles and the new sheet are parsed by libxml2 alone and held against the book and
///   the list of differences (`MarkFacts.swift`), so a change that was announced and is wrong is found too;
/// - the notes: those of the book are as they were, the new ones are the announced ones, each with a shape of its own
///   (`MarkNoteProof.swift`);
/// - the package: kind, relationships, content types.
struct MarkProof {
    let source: PreflightResult
    /// The source without the limit of compression ratio.
    let reader: ZipPackage
    let result: ReadOnlyFile
    let plan: MarkPlan
    let limits: ReadLimits
    let unbounded: ReadLimits

    func check() throws(L1ValidationError) -> L1Report {
        let clock = ContinuousClock()
        let started = clock.now
        let run = MarkProofRun(self)
        do {
            try run.run()
        } catch is CancellationError {
            throw .cancelled
        } catch {
            // a part of the source that no longer reads, or of the copy: neither may be committed
            run.fail(.packageReadable, .resultUnreadable)
        }
        if Task.isCancelled { throw .cancelled }
        let elapsed = (clock.now - started).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        return L1Report(failures: run.failures, partsChecked: run.partsChecked, duration: Fixed1(rounding: seconds))
    }
}

private final class MarkProofRun {
    private let proof: MarkProof
    private var plan: MarkPlan { proof.plan }
    private var sheets: [PartName: MarkSheetFacts] = [:]
    private(set) var failures: [L1Failure] = []
    private(set) var partsChecked = 0

    init(_ proof: MarkProof) { self.proof = proof }

    func fail(_ check: L1Check, _ reason: L1Reason, _ part: PartName? = nil) {
        failures.append(L1Failure(check, reason, subjects: part.map { [.part($0)] } ?? []))
    }

    func run() throws {
        guard let context = proof.source.context,
            let index = try? ZipArchiveReader.read(proof.result, limits: proof.unbounded)
        else {
            fail(.packageReadable, .zipStructure)
            return
        }
        let copy = ZipPackage(
            file: proof.result, index: index, limits: proof.unbounded,
            budget: DecompressionBudget(limit: SourceIntegrity.budgetBytes))
        checkArchive(index)
        let budget = DecompressionBudget(limit: SourceIntegrity.budgetBytes)
        for position in index.entries.indices {
            try Task.checkCancellation()
            guard let part = index.entries[position].part else { continue }
            do throws(PartReadError) {
                try copy.verify(entryAt: position, budget: budget)
                partsChecked += 1
            } catch {
                fail(.partCRC, error == .crcMismatch ? .crcMismatch : .inflate, part)
            }
        }
        // what follows would only repeat in other words that the file is broken
        guard failures.isEmpty else { return }
        for (part, patches) in plan.changed.sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            let same = try MarkReplay.isSame(
                source: try proof.reader.stream(part), result: try copy.stream(part), patches: patches.patches)
            if !same { fail(.editedParts, .bytesDiffer, part) }
        }
        let opened = preflight(
            proof.result, fileExtension: proof.source.format.kind?.rawValue ?? "xlsx", limits: proof.limits,
            log: context.log)
        checkPackage(context, opened)
        try checkWorkbook(context, opened, copy)
        let styles = try checkStyles(context, opened, copy)
        try checkSheets(context, copy)
        try checkList(copy, styleCount: styles)
        if !plan.notes.isEmpty || !plan.wantedNotes.isEmpty, let graph = opened.context?.graph {
            let notes = MarkNoteProof(
                plan: plan, sheets: sheets, before: proof.reader, after: copy, graph: graph,
                names: opened.context?.sheets, limits: proof.limits)
            for (reason, part) in try notes.failures() { fail(.editedParts, reason, part) }
            if !plan.notes.isEmpty, opened.format.conformance == .strict { fail(.editedParts, .modelDiffers) }
        }
    }

    // MARK: the archive

    private func checkArchive(_ index: PackageIndex) {
        if !index.unaccounted.isEmpty { fail(.packageReadable, .unaccountedBytes) }
        if index.hasLocalHeaderMismatch { fail(.packageReadable, .localHeaderMismatch) }
        let source = proof.reader.index
        let removed = Set(plan.removed.map(\.asciiLowercased))
        let changed = Set(plan.changed.keys.map(\.asciiLowercased))
        let kept = source.entries.indices.filter { position in
            source.entries[position].part.map { !removed.contains($0.asciiLowercased) } ?? true
        }
        let names =
            kept.map { source.entries[$0].entryName } + plan.added.map { String($0.part.rawValue.dropFirst()) }
        guard names.count == index.entries.count,
            zip(names, index.entries).allSatisfy({ $0.utf8.elementsEqual($1.entryName.utf8) })
        else {
            fail(.entrySet, .unexpectedEntry)
            return
        }
        for (position, old) in kept.enumerated() {
            let (before, after) = (source.entries[old], index.entries[position])
            if let part = before.part, changed.contains(part.asciiLowercased) {
                if after.method != .deflated { fail(.editedParts, .headerFieldsDiffer, part) }
                continue
            }
            if before.crc32 != after.crc32 || before.compressedSize != after.compressedSize
                || before.uncompressedSize != after.uncompressedSize || before.method != after.method
                || before.flags != after.flags
            {
                fail(.untouchedBytes, .bytesDiffer, before.part)
            }
        }
        for (part, entry) in zip(plan.added, index.entries.dropFirst(kept.count)) {
            if entry.uncompressedSize != Int64(part.content.count) || entry.crc32 != PartChecksum.crc32(part.content) {
                fail(.editedParts, .bytesDiffer, part.part)
            }
        }
    }

    // MARK: the package

    private struct Edge: Hashable {
        let source: String
        let id: [UInt8]
        let type: [UInt8]
        let target: RelationshipTarget

        init(_ relationship: Relationship) {
            source = relationship.source?.asciiLowercased ?? ""
            id = Array(relationship.id.utf8)
            type = Array(relationship.typeURI.utf8)
            target = relationship.target
        }
    }

    private func checkPackage(_ context: AnalysisContext, _ opened: PreflightResult) {
        guard let graph = opened.context?.graph, opened.format.verdict == .spreadsheet else {
            fail(.packageReadable, .notASpreadsheet)
            return
        }
        if opened.format.kind != proof.source.format.kind { fail(.packageReadable, .kindChanged) }
        if opened.format.conformance != proof.source.format.conformance { fail(.packageReadable, .conformanceChanged) }
        if opened.format.mainPart != proof.source.format.mainPart { fail(.packageReadable, .mainPartChanged) }
        if !opened.policy.writeBlockers.isEmpty { fail(.packageReadable, .newWriteBlocker) }

        func counted(_ graph: PackageGraph) -> [Edge: Int] {
            Dictionary(graph.relationships.map { (Edge($0), 1) }, uniquingKeysWith: +)
        }
        let before = counted(context.graph)
        let after = counted(graph)
        for (edge, count) in before where after[edge, default: 0] < count {
            let isChain = plan.removed.contains { edge.target == .part($0) }
            if !isChain { fail(.opcIntegrity, .declarationLost) }
        }
        let new = after.filter { before[$0.key, default: 0] < $0.value }.keys
        // each new part, but for the lists of relationships, is led to once: by the workbook, or by its sheet
        let main = proof.source.format.mainPart
        let expected = plan.added.filter { $0.part.relationshipsSource == nil }.map { part in
            [(part.owner ?? main)?.asciiLowercased ?? "", part.part.rawValue]
        }
        let found = new.map { [$0.source, $0.target.partName?.rawValue ?? ""] }
        let owners = [main] + plan.notes.keys.sorted().map(Optional.some)
        let areUnique = owners.allSatisfy { owner in
            let ids = graph.relationships(from: owner).map { Array($0.id.utf8) }
            let fresh = Set(new.filter { $0.source == owner?.asciiLowercased ?? "" }.map(\.id))
            return ids.count(where: fresh.contains) == fresh.count
        }
        if Set(found) != Set(expected) || found.count != expected.count || !areUnique
            || new.contains(where: { after[$0] != 1 })
        {
            fail(.opcIntegrity, .modelDiffers)
        }
        for part in proof.reader.index.parts where !plan.removed.contains(part) {
            if graph.contentTypes.contentType(of: part) != context.graph.contentTypes.contentType(of: part) {
                fail(.opcIntegrity, .modelDiffers, part)
            }
        }
        for part in plan.added where graph.contentTypes.contentType(of: part.part) != part.type {
            fail(.opcIntegrity, .partWithoutContentType, part.part)
        }
        for part in plan.removed where graph.contentTypes.hasOverride(for: part) {
            fail(.opcIntegrity, .overrideWithoutPart, part)
        }
    }

    // MARK: the parts

    private func parse(
        _ handler: some XMLEventHandler, _ names: XMLVocabulary, _ part: PartName, of package: ZipPackage
    )
        throws
    {
        let summary = try XMLReader(vocabulary: names, limits: proof.limits)
            .parse(try package.stream(part), handler: handler)
        if summary.cancelled { throw CancellationError() }
    }

    private func checkWorkbook(_ context: AnalysisContext, _ opened: PreflightResult, _ copy: ZipPackage) throws {
        guard let main = proof.source.format.mainPart else { return }
        let before = MarkWorkbookFacts()
        let after = MarkWorkbookFacts()
        try parse(before, MarkWorkbookFacts.vocabulary, main, of: proof.reader)
        try parse(after, MarkWorkbookFacts.vocabulary, main, of: copy)
        guard let new = after.sheets.first, new.name == plan.sheetName, new.state == nil,
            Array(after.sheets.dropFirst()) == before.sheets,
            !before.sheets.contains(where: { $0.number == new.number || $0.relationship == new.relationship }),
            opened.context?.sheets.entries.first?.part == plan.sheetPart
        else {
            fail(.editedParts, .modelDiffers, main)
            return
        }
        let moved = before.names.map { name in
            var name = name
            name.place = name.place.map { $0 + 1 }
            return name
        }
        if after.names != moved || after.views.count != before.views.count
            || after.views.contains(where: { $0.contains { $0 != 0 } })
        {
            fail(.editedParts, .modelDiffers, main)
        }
    }

    /// Returns the length of `cellXfs`.
    private func checkStyles(
        _ context: AnalysisContext, _ opened: PreflightResult, _ copy: ZipPackage
    ) throws -> Int {
        let parts = (opened.context?.graph.relationships(from: proof.source.format.mainPart) ?? [])
            .filter { $0.kind.rawValue == "styles" }
        guard let first = parts.first, case .part(let part) = first.target else {
            fail(.opcIntegrity, .brokenRelationship)
            return 0
        }
        let after = MarkStyleFacts()
        try parse(after, MarkStyleFacts.vocabulary, part, of: copy)
        let before = MarkStyleFacts()
        if proof.reader.index.entry(for: part) != nil {
            try parse(before, MarkStyleFacts.vocabulary, part, of: proof.reader)
        }
        let isShorter = before.counts.contains { after.counts[$0.key, default: 0] < $0.value }
        let isMiscounted = after.counts.contains {
            before.counts[$0.key] != $0.value && after.declared[$0.key].map { $0 } ?? $0.value != $0.value
        }
        let added = after.formatColors.dropFirst(before.counts["dxfs"] ?? 0)
        if isShorter || isMiscounted || Array(added) != plan.tones.map({ MarkStyles.color($0) })
            || (!plan.tones.isEmpty && plan.formatBase != before.counts["dxfs"] ?? 0)
        {
            fail(.editedParts, .modelDiffers, part)
        }
        return after.counts["cellXfs"] ?? 0
    }

    private func checkSheets(_ context: AnalysisContext, _ copy: ZipPackage) throws {
        let formats = plan.formatBase..<plan.formatBase + plan.tones.count
        for part in Set(context.sheets.entries.compactMap(\.part)).sorted() {
            try Task.checkCancellation()
            let notes = plan.notes[part]
            let after = MarkSheetFacts(formats: formats, isWhole: plan.changed[part] != nil || notes != nil)
            try parse(after, MarkSheetFacts.vocabulary, part, of: copy)
            if notes != nil { sheets[part] = after }
            // two selected sheets are a group in Excel: what is typed into one goes into both
            if after.isSelected { fail(.editedParts, .modelDiffers, part) }
            guard plan.changed[part] != nil else { continue }
            let before = MarkSheetFacts(formats: 0..<0, isWhole: true)
            try parse(before, MarkSheetFacts.vocabulary, part, of: proof.reader)
            if before.digest != after.digest || before.cellCount != after.cellCount {
                fail(.editedParts, .contentChanged, part)
            }
            if after.drawings != before.drawings + (notes?.legacyDrawing.map { [$0] } ?? [])
                || notes?.legacyDrawing != nil && !after.isDrawingInPlace
            {
                fail(.editedParts, .modelDiffers, part)
            }
            if !after.keepsRules(of: before) || !marksFit(after.marks, plan.diffs[part]) {
                fail(.editedParts, .modelDiffers, part)
            }
        }
    }

    private struct Place: Hashable { let row, column: Int }

    /// The marks say what the differences say: every edited cell and no other, every new or moved line and no other.
    private func marksFit(_ marks: [MarkSheetFacts.Mark], _ diff: SheetDiff?) -> Bool {
        guard let diff else { return marks.isEmpty }
        let edited = Set(
            diff.cells.filter {
                $0.kind != .recalculated && 1...XMLCellAddress.maxRow ~= $0.new.row
                    && 1...XMLCellAddress.maxColumn ~= $0.new.column
            }.map { Place(row: $0.new.row, column: $0.new.column) })
        var rows: [CompareTone: Set<Int>] = [:]
        var columns: [CompareTone: Set<Int>] = [:]
        for (kind, tone) in [(LineDiff.Kind.added, CompareTone.added), (.moved, .moved)] {
            rows[tone] = Set(diff.rows.filter { $0.kind == kind }.compactMap(\.new))
            columns[tone] = Set(diff.columns.filter { $0.kind == kind }.compactMap(\.new))
        }
        var left = edited
        for mark in marks {
            guard plan.tones.indices.contains(mark.format - plan.formatBase), let areas = mark.areas else {
                return false
            }
            let tone = plan.tones[mark.format - plan.formatBase]
            for (first, last) in areas {
                guard first.row <= last.row, first.column <= last.column else { return false }
                if tone == .edited {
                    for row in first.row...last.row {
                        for column in first.column...last.column
                        where left.remove(Place(row: row, column: column)) == nil { return false }
                    }
                } else if (first.row...last.row).allSatisfy({ rows[tone]?.contains($0) == true }) {
                    continue
                } else if !(first.column...last.column).allSatisfy({ columns[tone]?.contains($0) == true }) {
                    return false
                }
            }
        }
        return left.isEmpty
    }

    private func checkList(_ copy: ZipPackage, styleCount: Int) throws {
        let facts = MarkListFacts()
        try parse(facts, MarkListFacts.vocabulary, plan.sheetPart, of: copy)
        let expected = plan.list.rows.flatMap { $0.compactMap(MarkChangesSheet.content) }
        if facts.texts.map(ExcelText.shown) != expected.map(Optional.some) || facts.hasFormula
            || facts.linkCount != plan.list.links.count || facts.highestStyle >= styleCount
        {
            fail(.editedParts, .modelDiffers, plan.sheetPart)
        }
    }
}

/// Whether one part is another with the announced changes, by reading both side by side.
enum MarkReplay {
    private final class Cursor {
        private let stream: PartStream
        private var buffer = [UInt8](repeating: 0, count: 64 << 10)
        private var index = 0
        private var filled = 0

        init(_ stream: PartStream) { self.stream = stream }

        /// What is there without reading on; empty only at the end.
        func rest() throws -> ArraySlice<UInt8> {
            if index == filled {
                index = 0
                filled = try buffer.withUnsafeMutableBytes { try stream.read(into: $0) }
            }
            return buffer[index..<filled]
        }

        func advance(_ count: Int) { index += count }
    }

    static func isSame(source: PartStream, result: PartStream, patches: [SplicePatch]) throws -> Bool {
        let (old, new) = (Cursor(source), Cursor(result))
        var position: Int64 = 0

        /// As many equal bytes; nil: to the end of both.
        func areEqual(_ count: Int64?) throws -> Bool {
            var left = count ?? .max
            while left > 0 {
                try Task.checkCancellation()
                let (a, b) = (try old.rest(), try new.rest())
                if a.isEmpty || b.isEmpty { return count == nil && a.isEmpty && b.isEmpty }
                let step = Int(min(Int64(min(a.count, b.count)), left))
                guard a.prefix(step) == b.prefix(step) else { return false }
                old.advance(step)
                new.advance(step)
                left -= Int64(step)
            }
            return true
        }

        for patch in patches {
            guard patch.range.lowerBound >= position, try areEqual(patch.range.lowerBound - position) else {
                return false
            }
            var expected = patch.replacement[...]
            while !expected.isEmpty {
                let found = try new.rest()
                let step = min(found.count, expected.count)
                guard step > 0, found.prefix(step) == expected.prefix(step) else { return false }
                new.advance(step)
                expected = expected.dropFirst(step)
            }
            var dropped = patch.range.upperBound - patch.range.lowerBound
            while dropped > 0 {
                let found = try old.rest()
                guard !found.isEmpty else { return false }
                let step = Int(min(Int64(found.count), dropped))
                old.advance(step)
                dropped -= Int64(step)
            }
            position = patch.range.upperBound
        }
        return try areEqual(nil)
    }
}
