import Crypto
import XLPackage

/// Charts, pictures and the like: how many there are, and a digest over what a person could have changed in them. Excel
/// writes these parts anew with every save, so not their bytes count but what is picked here: no numbers of parts, no
/// saved values, no defaults that Excel adds to a file of another program.
struct GridObjects {
    private struct Kind {
        var count = 0
        var items: [[UInt8]] = []
        /// Something of it cannot be read: only the number is compared.
        var isVague = false
    }

    private var kinds: [CompareObject: Kind] = [:]

    mutating func add(_ object: CompareObject, count: Int = 1, item: [UInt8]?) {
        var kind = kinds[object] ?? Kind()
        kind.count += count
        if let item { kind.items.append(Array(SHA256.hash(data: item))) } else { kind.isVague = true }
        kinds[object] = kind
    }

    /// Only the kinds the book has; the order in which they were found does not count.
    var found: [CompareObject: GridObject] {
        kinds.mapValues { kind in
            let count = max(kind.count, 1)
            guard !kind.isVague else { return GridObject(count: count, digest: []) }
            var hasher = SHA256()
            for item in kind.items.sorted(by: { $0.lexicographicallyPrecedes($1) }) { hasher.update(data: item) }
            return GridObject(count: count, digest: Array(hasher.finalize()))
        }
    }

    mutating func read(_ parts: GridParts, links: GridLinks) throws(GridStop) {
        try pick(.charts, GridPick.chart, of: ["chart", "ms:chartEx"], parts, links)
        try pick(.tables, GridPick.table, of: ["table"], parts, links)
        try readPivots(parts, links)
        try readPictures(parts)
        try readConnections(parts, links)
        readMacros(parts)
        for (index, name) in links.names.enumerated() {
            add(.externalLinks, item: Array((name ?? "link \(index + 1)").utf8))
        }
    }

    /// What one sheet says beside its cells. `id`: what stays of a sheet with a new name.
    mutating func add(
        _ facts: GridSheetFacts, sheet: PartName, id: Int, _ parts: GridParts
    ) {
        func own(_ text: [UInt8]) -> [UInt8] { Array("\(id)\u{1}".utf8) + text }
        addCount(.hiddenLines, facts.hiddenLines)
        addCount(.arrayFormulas, facts.arrayFormulas)
        if let filter = facts.filter { add(.filters, item: own(filter)) }
        if let protection = facts.protection { add(.protection, item: own(protection)) }
        if let headers = facts.headers { add(.headersFooters, item: own(headers)) }
        for link in facts.hyperlinks {
            var text = ""
            if let id = link.id, case .external(let address) = parts.graph.relationship(from: sheet, id: id)?.target {
                text = GridLinks.composed(address)
            }
            add(.hyperlinks, item: Array((text + "#" + GridSheetFacts.place(link.location)).utf8))
        }
    }

    /// Only the number is compared.
    private mutating func addCount(_ object: CompareObject, _ count: Int) {
        if count > 0 { add(object, count: count, item: nil) }
    }

    private mutating func pick(
        _ object: CompareObject, _ pick: GridPick, of kinds: [String], _ parts: GridParts, _ links: GridLinks
    ) throws(GridStop) {
        for part in parts.targets(kinds) { add(object, item: try pick.read(part, parts, links)?.bytes) }
    }

    private mutating func readPivots(_ parts: GridParts, _ links: GridLinks) throws(GridStop) {
        for part in parts.targets(["pivotTable"]) {
            var item = try GridPick.pivot.read(part, parts, links)?.bytes
            for cache in parts.targets(["pivotCacheDefinition"], from: part).parts {
                guard let source = try GridPick.cache.read(cache, parts, links)?.bytes else {
                    item = nil
                    break
                }
                item?.append(contentsOf: source)
            }
            add(.pivotTables, item: item)
        }
    }

    private mutating func readConnections(_ parts: GridParts, _ links: GridLinks) throws(GridStop) {
        for part in parts.targets(["connections"]) {
            let picked = try GridPick.connection.read(part, parts, links)
            if picked?.count != 0 { add(.connections, count: picked?.count ?? 1, item: picked?.bytes) }
        }
        // the queries themselves; a connection says only the name of its query
        for part in parts.targets(["customXml"]) where MashupReader.isCandidate(part) {
            let budget = DecompressionBudget(limit: parts.limits.maxTotalUncompressedBytes)
            switch MashupReader.read(part, in: parts.package, limits: parts.limits, budget: budget) {
            case .absent: break
            // Excel leaves a section without a query behind
            case .queries(let queries) where !queries.text.contains("shared "): break
            case .queries(let queries): add(.connections, count: 0, item: Array(queries.text.utf8))
            case .unreadable: add(.connections, count: 0, item: nil)
            }
        }
    }

    /// A text of a module, not the bytes of the project: Excel compiles and enciphers it anew with every save.
    private mutating func readMacros(_ parts: GridParts) {
        for part in parts.targets(["ms:vbaProject"], from: parts.mainPart).parts {
            guard case .project(let project) = VBAReader.read(part, in: parts.package, limits: parts.limits) else {
                add(.macros, item: nil)
                continue
            }
            // every sheet has a module, mostly with nothing but marks in it
            for module in project.modules where Self.hasCode(module) {
                // the number of a form is a new one with every save
                let lines = module.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    .filter { !$0.hasPrefix("Attribute VB_Base") }
                add(.macros, item: Array(lines.joined(separator: "\n").utf8))
            }
        }
    }

    private static func hasCode(_ module: String) -> Bool {
        module.split(whereSeparator: \.isNewline).contains { line in
            let line = line.drop(while: \.isWhitespace)
            return !line.isEmpty && !line.hasPrefix("Attribute ") && line != "Option Explicit"
        }
    }

    private mutating func readPictures(_ parts: GridParts) throws(GridStop) {
        var digests: [String: [UInt8]?] = [:]
        func digest(_ part: PartName) throws(GridStop) -> [UInt8]? {
            // Excel draws a metafile anew: the "camera", the icon of an object
            if ["emf", "wmf"].contains(part.opcExtension) { return Array(part.opcExtension.utf8) }
            if let known = digests[part.asciiLowercased] { return known }
            let digest = try Self.digest(part, parts)
            digests[part.asciiLowercased] = .some(digest)
            return digest
        }
        for drawing in parts.targets(["drawing"]) {
            let handler = GridDrawingHandler()
            let isWhole = try parts.parse(drawing, GridDrawingHandler.vocabulary, handler)
            for shape in handler.shapes { add(.shapes, item: Array(shape.utf8)) }
            guard isWhole else {
                add(.pictures, count: 1, item: nil)
                continue
            }
            for id in handler.pictures {
                switch id.flatMap({ parts.graph.relationship(from: drawing, id: $0) })?.target {
                case .part(let part): add(.pictures, item: try digest(part))
                case .external(let address): add(.pictures, item: Array((GridLinks.fileName(address) ?? "").utf8))
                case .missingPart, .fragment, nil: add(.pictures, item: Array("none".utf8))
                }
            }
        }
        // the pictures that lie in cells
        for relationship in parts.graph.relationships where relationship.kind.rawValue == "image" {
            guard let source = relationship.source, case .part(let part) = relationship.target,
                parts.graph.isReachable(source),
                parts.graph.incoming(to: source).contains(where: { $0.kind.rawValue == "ms:richValueRel" })
            else { continue }
            add(.pictures, item: try digest(part))
        }
    }

    /// The background of a sheet, by the id of its `picture`. The other images of a sheet are previews of its objects,
    /// which Excel adds when it saves.
    mutating func addBackground(_ id: String, of sheet: PartName, _ parts: GridParts) throws(GridStop) {
        guard case .part(let part) = parts.graph.relationship(from: sheet, id: id)?.target else { return }
        add(.pictures, item: try Self.digest(part, parts))
    }

    /// nil: it cannot be read.
    private static func digest(_ part: PartName, _ parts: GridParts) throws(GridStop) -> [UInt8]? {
        var hasher = SHA256()
        var chunk = [UInt8](repeating: 0, count: 64 << 10)
        do throws(PartReadError) {
            let stream = try parts.package.stream(part)
            while true {
                var outcome: Result<Int, PartReadError> = .success(0)
                chunk.withUnsafeMutableBytes { buffer in
                    do throws(PartReadError) {
                        outcome = .success(try stream.read(into: buffer))
                    } catch {
                        outcome = .failure(error)
                    }
                }
                let count = try outcome.get()
                if count == 0 || Task.isCancelled { break }
                hasher.update(data: chunk[..<count])
            }
        } catch {
            return nil
        }
        if Task.isCancelled { throw .cancelled }
        return Array(hasher.finalize())
    }
}

/// Which pictures a drawing shows, by the ids of its relationships (nil: a picture without one), and what is written in
/// its shapes.
private final class GridDrawingHandler: XMLEventHandler {
    private static let picture = XMLName(.spreadsheetDrawing, "pic")
    private static let blip = XMLName(.drawingML, "blip")
    private static let fallback = XMLName(.markupCompatibility, "Fallback")
    private static let embedded = XMLName(.officeRelationships, "embed")
    private static let linked = XMLName(.officeRelationships, "link")
    static let vocabulary = XMLVocabulary([
        picture, blip, fallback, embedded, linked, shape, text, paragraph, legacy, link,
    ])
    private static let shape = XMLName(.spreadsheetDrawing, "sp")
    private static let text = XMLName(.drawingML, "t")
    private static let paragraph = XMLName(.drawingML, "p")
    /// The mark of a control or an object, which older files have in their VML part only: Excel adds the shape.
    private static let legacy = XMLName(.drawing2010, "compatExt")
    private static let link = XMLName(nil, "textlink")

    private let pictureID = vocabulary.id(of: picture)
    private let blipID = vocabulary.id(of: blip)
    private let fallbackID = vocabulary.id(of: fallback)
    private let embeddedID = vocabulary.id(of: embedded)
    private let linkedID = vocabulary.id(of: linked)
    private let shapeID = vocabulary.id(of: shape)
    private let textID = vocabulary.id(of: text)
    private let paragraphID = vocabulary.id(of: paragraph)
    private let legacyID = vocabulary.id(of: legacy)
    private let linkID = vocabulary.id(of: link)
    private var isInPicture = false
    private var isInShape = false
    private var isLegacy = false
    private var isLinked = false
    private var words = ""
    private(set) var pictures: [String?] = []
    private(set) var shapes: [String] = []

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        guard let name = element.name else { return .proceed }
        if name == fallbackID { return .skipChildren }
        if name == pictureID { isInPicture = true }
        if name == shapeID {
            isInShape = true
            isLegacy = false
            // its text is the value of a cell
            isLinked = linkID.flatMap { element.attribute($0) }.map { !$0.isEmpty } ?? false
            words = ""
        }
        if name == legacyID { isLegacy = true }
        if name == textID, isInShape { return .collectText }
        if name == blipID, isInPicture {
            let embedded = embeddedID.flatMap { element.attribute($0) }
            pictures.append(embedded.flatMap { $0.isEmpty ? nil : $0 } ?? linkedID.flatMap { element.attribute($0) })
        }
        return .proceed
    }

    func end(_ name: XMLNameID?, depth: Int) -> XMLDirective {
        guard let name else { return .proceed }
        if name == pictureID { isInPicture = false }
        if name == paragraphID, isInShape { words += "\n" }
        if name == shapeID {
            isInShape = false
            if !isLegacy { shapes.append(isLinked ? "\u{1}" : words) }
        }
        return .proceed
    }

    func text(_ value: String, of name: XMLNameID?, depth: Int) -> XMLDirective {
        words += value
        return .proceed
    }
}

@available(*, unavailable)
extension GridDrawingHandler: Sendable {}

// MARK: - what is picked

/// The elements, attributes and texts of a part that say what an object is.
struct GridPick {
    struct Element {
        let name: XMLName
        var attributes: [String] = []
        /// Its text counts too; an element with an empty text is as good as none.
        var isText = false
        /// This attribute is an area: only its number of rows counts.
        var area: String?
        /// Excel writes out this value of the first attribute where a file has no such element.
        var usual: String?
    }

    let elements: [Element]
    /// Not looked into.
    let skipped: [XMLName]
    /// The element whose number is the number of objects.
    var counted: XMLName?
    let vocabulary: XMLVocabulary

    init(_ elements: [Element], skipped: [XMLName] = [], counted: XMLName? = nil) {
        self.elements = elements
        self.skipped = skipped
        self.counted = counted
        vocabulary = XMLVocabulary(
            elements.map(\.name) + skipped + elements.flatMap { $0.attributes.map { XMLName(nil, $0) } })
    }

    /// nil: the part cannot be read.
    func read(_ part: PartName, _ parts: GridParts, _ links: GridLinks) throws(GridStop) -> (
        bytes: [UInt8], count: Int
    )? {
        let handler = GridPickHandler(self, links: links)
        guard try parts.parse(part, vocabulary, handler) else { return nil }
        return (handler.bytes, handler.count)
    }

    private static func main(_ name: String, _ attributes: [String] = [], isText: Bool = false) -> Element {
        Element(name: XMLName(.spreadsheetML, name), attributes: attributes, isText: isText)
    }

    /// Kinds of a chart, the ranges it draws and its words. Colours and sizes are not among them.
    static let chart: GridPick = {
        let kinds = [
            "area", "area3D", "bar", "bar3D", "bubble", "doughnut", "line", "line3D", "ofPie", "pie", "pie3D", "radar",
            "scatter", "stock", "surface", "surface3D",
        ].map { Element(name: XMLName(.chart, $0 + "Chart")) }
        return GridPick(
            kinds + [
                Element(name: XMLName(.chart, "barDir"), attributes: ["val"]),
                Element(name: XMLName(.chart, "grouping"), attributes: ["val"], usual: "clustered"),
                Element(name: XMLName(.chart, "f"), isText: true),
                Element(name: XMLName(.chartEx, "series"), attributes: ["layoutId"]),
                Element(name: XMLName(.chartEx, "f"), isText: true),
                Element(name: XMLName(.drawingML, "t"), isText: true),
            ], skipped: [XMLName(.chart, "extLst"), XMLName(.markupCompatibility, "Fallback")])
    }()

    /// The area only by its number of rows: a table that no longer takes in the last ones is another table.
    static let table = GridPick(
        [
            Element(
                name: XMLName(.spreadsheetML, "table"), attributes: ["displayName", "totalsRowCount", "ref"],
                area: "ref"), main("tableColumn", ["name", "totalsRowFunction"]),
            main("calculatedColumnFormula", isText: true), main("totalsRowFormula", isText: true),
        ], skipped: [XMLName(.spreadsheetML, "extLst")])

    static let pivot = GridPick(
        [
            main("pivotTableDefinition", ["name"]), main("pivotField", ["axis", "dataField", "name"]),
            main("rowFields"),
            main("colFields"), main("field", ["x"]), main("pageField", ["fld", "item"]),
            main("dataField", ["name", "fld", "subtotal", "showDataAs"]),
        ], skipped: [XMLName(.spreadsheetML, "extLst")])

    static let cache = GridPick(
        [
            main("cacheSource", ["type"]), main("worksheetSource", ["ref", "name", "sheet"]),
            main("cacheField", ["name", "formula"]),
        ],
        skipped: [
            XMLName(.spreadsheetML, "extLst"), XMLName(.spreadsheetML, "sharedItems"),
            XMLName(.spreadsheetML, "fieldGroup"),
        ])

    static let connection = GridPick(
        [
            main("connection", ["name", "type", "sourceFile"]), main("dbPr", ["connection", "command", "commandType"]),
            main("webPr", ["url"]), main("textPr", ["sourceFile"]),
        ], skipped: [XMLName(.spreadsheetML, "extLst")], counted: XMLName(.spreadsheetML, "connection"))
}

private final class GridPickHandler: XMLEventHandler {
    private static let maxBytes = 64 << 20

    private struct Wanted {
        let number: Int
        let attributes: [XMLNameID]
        let isText: Bool
        let usual: String?
        let area: XMLNameID?
    }

    private let picked: [XMLNameID: Wanted]
    private let skipped: Set<XMLNameID>
    private let counted: XMLNameID?
    private let links: GridLinks
    private(set) var bytes: [UInt8] = []
    private(set) var count = 0

    init(_ pick: GridPick, links: GridLinks) {
        var picked: [XMLNameID: Wanted] = [:]
        for (number, element) in pick.elements.enumerated() {
            guard let id = pick.vocabulary.id(of: element.name) else { continue }
            let attributes = element.attributes.compactMap { pick.vocabulary.id(of: XMLName(nil, $0)) }
            picked[id] = Wanted(
                number: number, attributes: attributes, isText: element.isText, usual: element.usual,
                area: element.area.flatMap { pick.vocabulary.id(of: XMLName(nil, $0)) })
        }
        self.picked = picked
        skipped = Set(pick.skipped.compactMap(pick.vocabulary.id(of:)))
        counted = pick.counted.flatMap(pick.vocabulary.id(of:))
        self.links = links
    }

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        guard let name = element.name else { return .proceed }
        if skipped.contains(name) { return .skipChildren }
        if name == counted { count += 1 }
        guard let wanted = picked[name] else { return .proceed }
        guard bytes.count <= Self.maxBytes else { return .stop }
        if wanted.isText { return .collectText }
        if let usual = wanted.usual, let first = wanted.attributes.first, element.attribute(first) == usual {
            return .proceed
        }
        bytes.append(contentsOf: "\u{1}\(wanted.number)".utf8)
        for attribute in wanted.attributes {
            bytes.append(2)
            guard let value = element.attribute(attribute) else { continue }
            if attribute == wanted.area, let area = GridArea(value) {
                bytes.append(contentsOf: "\(area.lastRow - area.firstRow + 1)".utf8)
                continue
            }
            bytes.append(contentsOf: links.named(value).utf8)
        }
        return .proceed
    }

    func text(_ value: String, of name: XMLNameID?, depth: Int) -> XMLDirective {
        guard !value.isEmpty, let name, let wanted = picked[name] else { return .proceed }
        bytes.append(contentsOf: "\u{1}\(wanted.number)\u{3}".utf8)
        bytes.append(contentsOf: links.named(value).utf8)
        return .proceed
    }
}

@available(*, unavailable)
extension GridPickHandler: Sendable {}
