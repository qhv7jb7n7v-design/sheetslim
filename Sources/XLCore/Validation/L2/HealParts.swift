import Crypto
import XLPackage

/// Why one side could not be read; `HealCheck` puts it on its list and goes on.
struct HealFailure: Error {
    let part: PartName
    let side: BookSide?
    let reason: BookUnreadablePart.Reason

    init(_ part: PartName, _ side: BookSide?, _ reason: BookUnreadablePart.Reason) {
        self.part = part
        self.side = side
        self.reason = reason
    }

    init(_ part: PartName, _ side: BookSide?, _ error: PartReadError) {
        let reason: BookUnreadablePart.Reason =
            switch error {
            case .crcMismatch, .sizeMismatch, .inflate, .missing: .damaged
            case .limitExceeded: .limit
            case .xml, .dtdForbidden: .xml
            case .io: .io
            }
        self.init(part, side, reason)
    }
}

/// One of the two exports. What a part is, is told by its first tag; a relationship and a content type can only add to
/// that. The lists of the package are read here once more: the check must not miss a part another reader left out.
final class HealBook {
    enum Role: Equatable {
        case workbook, styles, strings, sheet
        /// Another workbook, one of `externalReferences`.
        case link
        /// Excel writes it anew with every export, or it is about the pane itself.
        case passing
        case other
    }

    let side: BookSide
    let package: ZipPackage
    let context: AnalysisContext
    let workbook: PartName
    let limits: ReadLimits
    let graph: PackageGraph
    private let opened: ZipPackage

    private(set) var roles: [String: Role] = [:]
    private var types = HealContentTypes()
    private(set) var workbookLinks: [HealLink] = []
    private(set) var styles: PartName?
    private(set) var strings: PartName?

    static let mainNamespaces: Set<String> = [
        "http://schemas.openxmlformats.org/spreadsheetml/2006/main", "http://purl.oclc.org/ooxml/spreadsheetml/main",
    ]
    private static let macroNamespace = "http://schemas.microsoft.com/office/excel/2006/main"

    /// Lists of the package, `workbook.xml` and `styles.xml` are taken whole.
    private static let wholeLimit = 128 << 20
    private static let headLimit = 64 << 10

    init?(_ result: PreflightResult, side: BookSide) {
        guard BookComparison.canRead(result), let opened = result.package as? ZipPackage, let context = result.context,
            let mainPart = result.format.mainPart
        else { return nil }
        self.side = side
        self.context = context
        self.opened = opened
        workbook = mainPart
        limits = context.limits
        graph = context.graph
        package = Self.again(opened, limits, passes: 4)
    }

    /// The limit for the whole package holds for one pass. A part is read four times at most: its first tag, its bytes
    /// or its elements, and a sheet once more for the cells that differ.
    private static func again(_ package: ZipPackage, _ limits: ReadLimits, passes: Int64) -> ZipPackage {
        ZipPackage(
            file: package.file, index: package.index, limits: limits,
            budget: DecompressionBudget(limit: limits.maxTotalUncompressedBytes * passes))
    }

    var fresh: ZipPackage { Self.again(opened, limits, passes: 1) }

    func name(of part: PartName) -> PartName? { package.index.entry(for: part)?.part }
    func role(of part: PartName) -> Role? { roles[part.asciiLowercased] }

    func setRole(_ role: Role, of part: PartName) { roles[part.asciiLowercased] = role }

    func failure(_ part: PartName, _ reason: BookUnreadablePart.Reason) -> HealFailure {
        HealFailure(part, side, reason)
    }

    // MARK: what the parts are

    func readRoles() throws(HealFailure) {
        types = try HealContentTypes(tree(of: .contentTypes))
        workbookLinks = try links(of: workbook)
        styles = try only("styles")
        strings = try only("sharedStrings")
        var sheets = Set(workbookLinks.filter(\.isSheet).compactMap(\.part?.asciiLowercased))
        for part in package.index.parts {
            let key = part.asciiLowercased
            let type = contentType(of: part)
            if type.hasSuffix("worksheet+xml") || type.hasSuffix("macrosheet+xml") { sheets.insert(key) }
            if key == workbook.asciiLowercased {
                roles[key] = .workbook
            } else if key == styles?.asciiLowercased {
                roles[key] = .styles
            } else if key == strings?.asciiLowercased {
                roles[key] = .strings
            } else if sheets.contains(key) {
                roles[key] = .sheet
            } else {
                // a part that cannot be read is compared by its bytes, and fails there
                roles[key] = (try? role(byRootOf: part)) ?? .other
            }
        }
        // a picture of the first page
        let ofPackage = try rootLinks()
        for link in ofPackage where link.type.hasSuffix("/metadata/thumbnail") {
            guard let part = link.part, role(of: part) == .other, (try? isPicture(part)) == true else { continue }
            roles[part.asciiLowercased] = .passing
        }
    }

    private func role(byRootOf part: PartName) throws(HealFailure) -> Role {
        guard part.relationshipsSource == nil, part != .contentTypes, let root = try root(of: part) else {
            return .other
        }
        switch (root.uri, root.local) {
        case (let uri, "worksheet") where Self.mainNamespaces.contains(uri): return .sheet
        case (Self.macroNamespace, "macrosheet"): return .sheet
        case (let uri, "calcChain") where Self.mainNamespaces.contains(uri): return .passing
        case ("http://schemas.openxmlformats.org/package/2006/metadata/core-properties", "coreProperties"),
            ("http://schemas.openxmlformats.org/officeDocument/2006/extended-properties", "Properties"),
            ("http://purl.oclc.org/ooxml/officeDocument/extendedProperties", "Properties"):
            return .passing
        case (let uri, _) where uri.hasPrefix("http://schemas.microsoft.com/office/webextensions/"): return .passing
        default: return .other
        }
    }

    /// The one part of the workbook of this kind; two of them cannot be decided.
    private func only(_ kind: String) throws(HealFailure) -> PartName? {
        let found = workbookLinks.filter { $0.type.hasSuffix("/" + kind) }
        guard let first = found.first else { return nil }
        guard found.count == 1, let part = first.part, let own = name(of: part) else {
            throw failure(workbook.relationshipsPart, .unclear)
        }
        return own
    }

    /// The first tag; nil: no markup in UTF-8, or a tag that long.
    func root(of part: PartName) throws(HealFailure) -> (uri: String, local: String)? {
        guard let tag = try firstTags(1, of: part).first,
            let tree = ElementTree(tag, around: [], isOpen: true), let uri = tree.uri(0)
        else { return nil }
        return (uri, tree.local(0))
    }

    /// The tags a part begins with, each of them the first thing in the one before.
    func firstTags(_ count: Int, of part: PartName) throws(HealFailure) -> [[UInt8]] {
        let head = try read(part, upTo: Self.headLimit).bytes
        var index = head.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        var tags: [[UInt8]] = []
        while index < head.count, tags.count < count {
            if XMLText.isBlank(head[index]) {
                index += 1
                continue
            }
            if let end = XMLText.endOfMarkup(head[...], index) {
                index = end
                continue
            }
            guard head[index] == UInt8(ascii: "<") else { break }
            var (end, quote) = (index + 1, UInt8(0))
            while end < head.count, quote != 0 || head[end] != UInt8(ascii: ">") {
                if quote != 0 {
                    if head[end] == quote { quote = 0 }
                } else if head[end] == UInt8(ascii: "\"") || head[end] == UInt8(ascii: "'") {
                    quote = head[end]
                }
                end += 1
            }
            guard end < head.count else { break }
            tags.append(Array(head[index...end]))
            index = end + 1
        }
        return tags
    }

    private func isPicture(_ part: PartName) throws(HealFailure) -> Bool {
        L2KnownBytes(try read(part, upTo: 80).bytes).kind == .picture
    }

    func contentType(of part: PartName) -> String { types.type(of: part) }

    // MARK: relationships

    func links(of part: PartName) throws(HealFailure) -> [HealLink] {
        guard let rels = name(of: part.relationshipsPart) else { return [] }
        return try links(in: rels, from: part)
    }

    private func rootLinks() throws(HealFailure) -> [HealLink] {
        guard let rels = name(of: .rootRelationships) else { throw failure(.rootRelationships, .damaged) }
        return try links(in: rels, from: nil)
    }

    func links(in rels: PartName, from source: PartName?) throws(HealFailure) -> [HealLink] {
        let tree = try tree(of: rels)
        var links: [HealLink] = []
        for node in tree.tops.flatMap(tree.children) {
            guard let attributes = tree.attributes(node) else { throw failure(rels, .xml) }
            func value(_ name: String) -> String? { attributes.first { $0.local == name && $0.uri.isEmpty }?.value }
            let target = value("Target")
            let isOutside = value("TargetMode") == "External"
            links.append(
                HealLink(
                    id: value("Id"), type: value("Type") ?? "", target: target, isOutside: isOutside,
                    part: isOutside || target?.hasPrefix("#") != false
                        ? nil : target.map { PartName.resolve(target: $0, from: source) }))
        }
        return links
    }

    // MARK: bytes

    func open(_ part: PartName) throws(HealFailure) -> PartStream {
        do throws(PartReadError) {
            return try package.stream(part)
        } catch {
            throw HealFailure(part, side, error)
        }
    }

    /// Hands the content of a part on in pieces, until `body` has enough.
    private func forEachPiece(
        _ part: PartName, size: Int = 256 << 10, _ body: (UnsafeRawBufferPointer) -> Bool
    ) throws(HealFailure) {
        let stream = try open(part)
        var buffer = [UInt8](repeating: 0, count: size)
        while !Task.isCancelled {
            var outcome: Result<Int, PartReadError> = .success(0)
            buffer.withUnsafeMutableBytes { bytes in
                do throws(PartReadError) {
                    outcome = .success(try stream.read(into: bytes))
                } catch {
                    outcome = .failure(error)
                }
            }
            switch outcome {
            case .failure(let error): throw HealFailure(part, side, error)
            case .success(0): return
            case .success(let count):
                let goesOn = buffer.withUnsafeBytes { body(UnsafeRawBufferPointer(rebasing: $0[..<count])) }
                if !goesOn { return }
            }
        }
    }

    private func read(_ part: PartName, upTo limit: Int) throws(HealFailure) -> (bytes: [UInt8], isWhole: Bool) {
        var bytes: [UInt8] = []
        var isWhole = true
        try forEachPiece(part, size: min(limit, 256 << 10)) { piece in
            bytes.append(contentsOf: piece.prefix(limit - bytes.count))
            if bytes.count == limit { isWhole = false }
            return isWhole
        }
        return (bytes, isWhole)
    }

    /// `hasLinks`: somewhere in it stands `[12]`, in any encoding of XML.
    func digest(of part: PartName) throws(HealFailure) -> (sum: SHA256Digest, hasLinks: Bool) {
        var hasher = SHA256()
        // 1: after `[`, 2: after a digit behind it
        var (state, hasLinks) = (0, false)
        try forEachPiece(part) { piece in
            hasher.update(bufferPointer: piece)
            for byte in piece where !hasLinks && byte != 0 {
                switch byte {
                case HealLinkNumbers.open: state = 1
                case 48...57 where state > 0: state = 2
                case UInt8(ascii: "]") where state == 2: hasLinks = true
                default: state = 0
                }
            }
            return true
        }
        return (hasher.finalize(), hasLinks)
    }

    /// A whole part in elements. libxml2 has to take it first: it knows what is well formed, and refuses a DTD.
    func tree(of part: PartName) throws(HealFailure) -> ElementTree {
        guard let own = name(of: part) else { throw failure(part, .damaged) }
        var (bytes, isWhole) = try read(own, upTo: Self.wholeLimit)
        guard isWhole else { throw failure(own, .limit) }
        do throws(PartReadError) {
            let summary = try XMLReader(vocabulary: XMLVocabulary([]), limits: limits)
                .parse(HealBytes(bytes), handler: HealNothing())
            // the caller sees that the task is cancelled
            guard !summary.cancelled else { throw .missing }
        } catch {
            throw HealFailure(own, side, error)
        }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        // UTF-16 among others: Excel writes no such part
        guard let tree = ElementTree(bytes, around: []), tree.tops.count == 1 else { throw failure(own, .unclear) }
        return tree
    }
}

private final class HealNothing: XMLEventHandler {
    func start(_ element: borrowing XMLStartElement) -> XMLDirective { .proceed }
}

private final class HealBytes: ByteSource {
    private let bytes: [UInt8]
    private var place = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    func read(into buffer: UnsafeMutableRawBufferPointer) throws(PartReadError) -> Int {
        let count = min(buffer.count, bytes.count - place)
        buffer.copyBytes(from: bytes[place..<(place + count)])
        place += count
        return count
    }
}

/// One line of a `.rels`, as it is written.
struct HealLink: Hashable {
    let id: String?
    let type: String
    let target: String?
    let isOutside: Bool
    /// The part it leads to, there or not.
    let part: PartName?

    var withoutID: HealLink { HealLink(id: nil, type: type, target: target, isOutside: isOutside, part: part) }

    var isSheet: Bool {
        ["/worksheet", "/xlMacrosheet", "/xlIntlMacrosheet"].contains(where: type.hasSuffix)
    }
}

/// `[Content_Types].xml`
struct HealContentTypes {
    private var byName: [String: String] = [:]
    private var byExtension: [String: String] = [:]

    init() {}

    init(_ tree: ElementTree) {
        for node in tree.tops.flatMap(tree.children) {
            let type = (tree.attribute(node, "ContentType") ?? "").lowercased()
            if let name = tree.attribute(node, "PartName") {
                byName[PartName(rawValue: name).asciiLowercased] = type
            } else if let name = tree.attribute(node, "Extension") {
                byExtension[name.lowercased()] = type
            }
        }
    }

    /// "": there is none.
    func type(of part: PartName) -> String {
        byName[part.asciiLowercased] ?? byExtension[part.opcExtension] ?? ""
    }
}

/// An element by what it says: names with their namespaces, attributes in one order, texts with references replaced.
/// Two elements that say the same give the same bytes, and only those.
struct HealCanonical {
    /// Elements that are left out, by namespace and name.
    var skipsElement: (_ uri: String, _ local: String) -> Bool = { _, _ in false }
    /// Attributes, by the element they are of.
    var skipsAttribute: (_ element: String, _ uri: String, _ local: String) -> Bool = { _, _, _ in false }

    /// The list of the part: `r:id` stands for what it leads to.
    var relations: [HealLink]?
    /// `[2]` in a formula stands for another workbook.
    var links: HealLinkNumbers?
    /// False for a name: it is in use only if it stays.
    var marksLinks = true

    /// Texts that are formulas (ECMA-376 Part 1, 18.3, 18.5.1, 21.2; MS-XLSX 2.4 and 2.6; MS-ODRAWXML 2.24), and texts
    /// people read. In any other one a number of a link counts both as it is written and by what it stands for.
    private static let formulas: Set<String> = [
        "f", "formula", "formula1", "formula2", "definedName", "calculatedColumnFormula", "totalsRowFormula", "fmla",
        "FmlaMacro", "FmlaLink", "FmlaRange", "FmlaPict", "FmlaGroup", "FmlaTxbx",
    ]
    private static let words: Set<String> = ["t", "v", "text", "author", "oddHeader", "oddFooter"]
    private static let formulaAttributes: Set<String> = [
        "link", "macro", "textlink", "fmlaLink", "fmlaRange", "fmlaMacro", "fmlaPict", "fmlaGroup", "fmlaTxbx",
    ]

    /// A line of a `.rels` without its `Id`.
    static func said(_ link: HealLink) -> [UInt8] {
        var out: [UInt8] = []
        append(link.type, to: &out)
        append(link.part?.asciiLowercased ?? link.target ?? "", to: &out)
        out.append(link.isOutside ? 1 : 0)
        return out
    }

    private func said(_ attribute: ElementTree.Attribute) -> [UInt8]? {
        let value = Array(attribute.value.utf8)
        if let relations, attribute.uri.hasSuffix("/relationships") {
            let own = relations.filter { $0.id == attribute.value }
            // two lines with one `Id` can be read two ways; none at all is a fact
            return own.count > 1 ? nil : own.first.map(Self.said) ?? [2] + value
        }
        guard let links, links.isShifted, HealLinkNumbers.mayHaveNumber(value) else { return value }
        return Self.formulaAttributes.contains(attribute.local)
            ? links.readAll(value) : value + [0] + links.readAll(value)
    }

    private func said(_ text: [UInt8], in element: String) -> [UInt8] {
        guard let links, links.isShifted, !Self.words.contains(element), HealLinkNumbers.mayHaveNumber(text) else {
            return text
        }
        return Self.formulas.contains(element)
            ? links.read(text, marks: marksLinks).said : text + [0] + links.readAll(text)
    }

    /// Never a part of what a sheet says: a number Excel gives to the object, the list of prefixes, and the depth of
    /// letters below the line.
    static func isNoise(_ uri: String, _ local: String) -> Bool {
        switch local {
        case "uid": uri.contains("/spreadsheetml/") && uri.contains("/revision")
        case "Ignorable": uri == "http://schemas.openxmlformats.org/markup-compatibility/2006"
        case "dyDescent": uri == "http://schemas.microsoft.com/office/spreadsheetml/2009/9/ac"
        default: false
        }
    }

    /// nil: something in it is not understood.
    func bytes(of node: Int, in tree: ElementTree) -> [UInt8]? {
        var out: [UInt8] = []
        return append(node, of: tree, to: &out) ? out : nil
    }

    private func append(_ node: Int, of tree: ElementTree, to out: inout [UInt8]) -> Bool {
        guard let uri = tree.uri(node), let attributes = tree.attributes(node) else { return false }
        let local = tree.local(node)
        out.append(1)
        Self.append(uri, to: &out)
        Self.append(local, to: &out)
        for attribute in Self.sorted(attributes)
        where !Self.isNoise(attribute.uri, attribute.local) && !skipsAttribute(local, attribute.uri, attribute.local) {
            out.append(2)
            Self.append(attribute.uri, to: &out)
            Self.append(attribute.local, to: &out)
            guard let value = said(attribute) else { return false }
            Self.append(value, to: &out)
        }
        let children = tree.children(node)
        let pieces = tree.pieces(node)
        for index in pieces.indices {
            var text: [UInt8] = []
            guard XMLText.append(pieces[index], to: &text) else { return false }
            // blanks around children say nothing
            if !text.isEmpty, children.isEmpty || !text.allSatisfy(XMLText.isBlank) {
                out.append(3)
                Self.append(said(text, in: local), to: &out)
            }
            guard children.indices.contains(index) else { continue }
            let child = children[index]
            guard let childURI = tree.uri(child) else { return false }
            if skipsElement(childURI, tree.local(child)) { continue }
            guard append(child, of: tree, to: &out) else { return false }
        }
        out.append(4)
        return true
    }

    static func sorted(_ attributes: [ElementTree.Attribute]) -> [ElementTree.Attribute] {
        guard attributes.count > 1 else { return attributes }
        return attributes.sorted {
            $0.local.utf8.elementsEqual($1.local.utf8)
                ? $0.uri.utf8.lexicographicallyPrecedes($1.uri.utf8)
                : $0.local.utf8.lexicographicallyPrecedes($1.local.utf8)
        }
    }

    static func append(_ text: String, to out: inout [UInt8]) { append(Array(text.utf8), to: &out) }

    static func append(_ bytes: [UInt8], to out: inout [UInt8]) {
        append(UInt32(truncatingIfNeeded: bytes.count), to: &out)
        out += bytes
    }

    static func append(_ number: UInt32, to out: inout [UInt8]) {
        for shift in stride(from: 0, to: 32, by: 8) { out.append(UInt8(truncatingIfNeeded: number >> UInt32(shift))) }
    }
}

/// Gives equal bytes one number, in both exports. 0 is "nothing".
final class HealNumbers {
    private var known: [[UInt8]: UInt32] = [[]: 0]
    private var texts: [[UInt8]] = [[]]

    func number(of bytes: [UInt8]) -> UInt32 {
        if let number = known[bytes] { return number }
        let number = UInt32(texts.count)
        known[bytes] = number
        texts.append(bytes)
        return number
    }

    func bytes(of number: UInt32) -> [UInt8] { texts[Int(number)] }
}
