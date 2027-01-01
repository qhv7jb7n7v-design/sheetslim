import XLPackage

// The parts that every marked copy changes: the list of sheets, the relationships of the workbook, the content types.
// Each is read once into a `MarkOutline`, which also tells before the write whether it can be changed at all.

private func name(_ local: String) -> XMLName { XMLName(.spreadsheetML, local) }
private func plain(_ local: String) -> XMLName { XMLName(nil, local) }

/// Names of `vocabulary` for the values of a node.
private struct Keys {
    let vocabulary: XMLVocabulary

    func value(_ attribute: XMLName, _ node: MarkNode) -> MarkNode.Value? {
        vocabulary.id(of: attribute).flatMap { node.values[$0] }
    }

    func text(_ attribute: XMLName, _ node: MarkNode) -> String? { value(attribute, node)?.text }

    func nodes(_ element: XMLName, in outline: MarkOutline, depth: Int) -> [MarkNode] {
        guard let id = vocabulary.id(of: element) else { return [] }
        return outline.nodes.filter { $0.depth == depth && $0.name == id }
    }
}

/// `xl/workbook.xml`.
struct MarkWorkbook {
    private static let relationship = XMLName(.officeRelationships, "id")
    private static let definedNames = [XMLNamespace.spreadsheetML, .spreadsheetML2009].map {
        XMLName($0, "definedName")
    }
    private static let elements = [name("sheet"), name("workbookView")] + definedNames
    private static let attributes =
        ["name", "sheetId", "localSheetId", "activeTab", "firstSheet"].map(plain) + [relationship]
    private static let vocabulary = XMLVocabulary([name("workbook"), name("sheets")] + elements + attributes)
    private static let keys = Keys(vocabulary: vocabulary)

    let part: PartName
    let conformance: Conformance
    let sheetNames: [String]
    let viewCount: Int
    private let outline: MarkOutline
    private let listStart: Int64
    private let sheetID: Int
    private let usedRelationships: Set<String>

    init(_ part: PartName, _ package: ZipPackage, _ limits: ReadLimits) throws(ExecutionError) {
        let wanted = Set(Self.elements.compactMap { Self.vocabulary.id(of: $0) })
        outline = try MarkOutline.read(
            part, from: package, limits: limits, vocabulary: Self.vocabulary, elements: Self.elements,
            attributes: Self.attributes, keeps: { name, _, _ in name.map(wanted.contains) ?? false })
        let keys = Self.keys
        guard outline.rootName == Self.vocabulary.id(of: name("workbook")), let conformance = outline.conformance,
            let list = keys.nodes(name("sheets"), in: outline, depth: 1).first, list.emptyTag == nil
        else { throw .sourcePartUnreadable(part) }
        self.part = part
        self.conformance = conformance
        listStart = list.contentStart
        let sheets = keys.nodes(name("sheet"), in: outline, depth: 2)
        sheetNames = sheets.compactMap { keys.text(plain("name"), $0) }
        usedRelationships = Set(sheets.compactMap { keys.text(Self.relationship, $0)?.lowercased() })
        let numbers = Set(sheets.compactMap { keys.text(plain("sheetId"), $0).flatMap { Int($0.trimmed) } })
        // up to 65 534 (ST_SheetId of Excel); the next one, or a free one among them
        let next = (numbers.max() ?? 0) + 1
        sheetID = 1...65_534 ~= next ? next : (1...65_534).first { !numbers.contains($0) } ?? 1
        viewCount = keys.nodes(name("workbookView"), in: outline, depth: 2).count
    }

    func uses(relationship id: String) -> Bool { usedRelationships.contains(id.lowercased()) }

    /// The new sheet first, and every number that counts sheets one higher.
    func patches(sheet title: String, relationship id: String) throws(ExecutionError) -> MarkPatches {
        var patches = MarkPatches()
        guard let escaped = XMLEscape.attribute(MarkText.escaped(title)) else { throw .unwritable(reason: "sheetName") }
        let namespace =
            conformance == .strict
            ? "http://purl.oclc.org/ooxml/officeDocument/relationships"
            : "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        patches.insert(
            """
            <\(outline.prefix)sheet xmlns:r="\(namespace)" name="\(String(decoding: escaped, as: UTF8.self))" \
            sheetId="\(sheetID)" r:id="\(id)"/>
            """, at: listStart)
        let keys = Self.keys
        for node in outline.nodes {
            for attribute in ["activeTab", "firstSheet"] {
                if let value = keys.value(plain(attribute), node), value.text.trimmed != "0" {
                    patches.set(value, to: 0)
                }
            }
            if let value = keys.value(plain("localSheetId"), node) {
                guard let number = Int(value.text.trimmed), 0...100_000 ~= number else {
                    throw .sourcePartUnreadable(part)
                }
                patches.set(value, to: number + 1)
            }
        }
        return patches
    }
}

/// The `.rels` of the workbook.
struct MarkRelationships {
    private static let element = XMLName(.packageRelationships, "Relationship")
    private static let attributes = ["Id", "Type", "Target", "TargetMode"].map(plain)
    private static let root = XMLName(.packageRelationships, "Relationships")
    private static let vocabulary = XMLVocabulary([root, element] + attributes)

    let part: PartName
    private let owner: PartName
    private let outline: MarkOutline
    private let isStrict: Bool
    private var added: [(id: String, kind: String, target: String)] = []
    private var removed: [Range<Int64>] = []
    private var next: Int
    private let ids: Set<String>

    init(of owner: PartName, isStrict: Bool, _ package: ZipPackage, _ limits: ReadLimits) throws(ExecutionError) {
        // as the archive spells it
        let wanted = owner.relationshipsPart
        guard let part = package.index.entry(for: wanted)?.part else { throw .sourcePartUnreadable(wanted) }
        self.part = part
        self.owner = owner
        self.isStrict = isStrict
        outline = try MarkOutline.read(
            part, from: package, limits: limits, vocabulary: Self.vocabulary, elements: [Self.element],
            attributes: Self.attributes)
        guard outline.rootName == Self.vocabulary.id(of: Self.root), !outline.isRootEmpty else {
            throw .sourcePartUnreadable(part)
        }
        let keys = Keys(vocabulary: Self.vocabulary)
        ids = Set(outline.nodes.compactMap { keys.text(plain("Id"), $0)?.lowercased() })
        let numbers = ids.filter { $0.hasPrefix("rid") }.compactMap { Int($0.dropFirst(3)) }
        next = (numbers.filter { $0 < 1_000_000 }.max() ?? 0) + 1
    }

    /// Returns the id. `target` stands in the folder of the owner, or below.
    mutating func add(_ kind: String, to target: String, isTaken: (String) -> Bool = { _ in false }) -> String {
        while ids.contains("rid\(next)") || isTaken("rId\(next)") { next += 1 }
        let id = "rId\(next)"
        next += 1
        added.append((id, kind, target))
        return id
    }

    mutating func remove(to target: PartName) {
        let keys = Keys(vocabulary: Self.vocabulary)
        for node in outline.nodes {
            guard let text = keys.text(plain("Target"), node),
                keys.text(plain("TargetMode"), node) != "External",
                PartName.resolve(target: text, from: owner).asciiLowercased == target.asciiLowercased
            else { continue }
            removed.append(node.span)
        }
    }

    static func type(_ kind: String, isStrict: Bool) -> String {
        (isStrict
            ? "http://purl.oclc.org/ooxml/officeDocument/relationships/"
            : "http://schemas.openxmlformats.org/officeDocument/2006/relationships/") + kind
    }

    func patches() throws(ExecutionError) -> MarkPatches {
        var patches = MarkPatches()
        for range in removed { patches.cut(range) }
        for item in added {
            guard let target = XMLEscape.attribute(item.target) else { throw .unwritable(reason: "partName") }
            patches.insert(
                """
                <\(outline.prefix)Relationship Id="\(item.id)" Type="\(Self.type(item.kind, isStrict: isStrict))" \
                Target="\(String(decoding: target, as: UTF8.self))"/>
                """, at: outline.nodes.last?.span.upperBound ?? outline.contentStart)
        }
        return patches
    }
}

/// `[Content_Types].xml`.
struct MarkTypes {
    private static let element = XMLName(.contentTypes, "Override")
    private static let root = XMLName(.contentTypes, "Types")
    private static let attributes = [plain("PartName")]
    private static let vocabulary = XMLVocabulary([root, element] + attributes)

    let part: PartName
    private let outline: MarkOutline
    private let named: Set<String>
    private var added: [(part: PartName, type: String)] = []
    private var removed: Set<String> = []

    init(_ package: ZipPackage, _ limits: ReadLimits) throws(ExecutionError) {
        guard let part = package.index.entry(for: .contentTypes)?.part else {
            throw .sourcePartUnreadable(.contentTypes)
        }
        self.part = part
        outline = try MarkOutline.read(
            part, from: package, limits: limits, vocabulary: Self.vocabulary, elements: [Self.element],
            attributes: Self.attributes)
        guard outline.rootName == Self.vocabulary.id(of: Self.root), !outline.isRootEmpty else {
            throw .sourcePartUnreadable(part)
        }
        let keys = Keys(vocabulary: Self.vocabulary)
        named = Set(
            outline.nodes.compactMap { keys.text(plain("PartName"), $0).map { PartName(rawValue: $0).asciiLowercased } }
        )
    }

    /// A type may be stated for a part that is not there; a new part must not come under it.
    func names(_ part: PartName) -> Bool { named.contains(part.asciiLowercased) }

    mutating func add(_ part: PartName, type: String) { added.append((part, type)) }

    mutating func remove(_ part: PartName) { removed.insert(part.asciiLowercased) }

    func patches() throws(ExecutionError) -> MarkPatches {
        var patches = MarkPatches()
        let keys = Keys(vocabulary: Self.vocabulary)
        for node in outline.nodes {
            guard let text = keys.text(plain("PartName"), node),
                removed.contains(PartName(rawValue: text).asciiLowercased)
            else { continue }
            patches.cut(node.span)
        }
        for item in added {
            guard let target = XMLEscape.attribute(item.part.rawValue) else { throw .unwritable(reason: "partName") }
            patches.insert(
                """
                <\(outline.prefix)Override PartName="\(String(decoding: target, as: UTF8.self))" \
                ContentType="\(item.type)"/>
                """, at: outline.nodes.last?.span.upperBound ?? outline.contentStart)
        }
        return patches
    }
}
