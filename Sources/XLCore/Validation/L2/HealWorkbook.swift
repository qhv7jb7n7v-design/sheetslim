import XLPackage

/// `xl/workbook.xml` as `HealCheck` compares it.
struct HealWorkbook {
    struct Sheet {
        let title: String
        let part: PartName?
    }

    struct Name {
        let name: String
        let spellings: [String]
        /// nil: of the whole workbook.
        let sheet: String?
        /// Of `sheets`.
        let scope: Int?
        /// Name without case, and the sheet.
        let key: String
        let content: UInt32
        let body: String
        /// The other workbooks it leads to, as `HealLinkNumbers` counts them.
        let links: Set<Int>
        /// Among all names, as `RemovedNameKinds` counts them.
        let position: Int
        /// The way Excel keeps the areas for the printer and the like.
        var isBuiltIn: Bool { L2Fold.of(name).hasPrefix("_xlnm.") }
    }

    private(set) var sheets: [Sheet] = []
    private(set) var names: [Name] = []
    private(set) var sheetList: UInt32 = 0
    private(set) var others: [(name: String, content: UInt32)] = []

    init(_ book: HealBook, _ numbers: HealNumbers, _ links: HealLinkNumbers) throws(HealFailure) {
        let tree = try book.tree(of: book.workbook)
        guard let root = tree.tops.first, HealBook.mainNamespaces.contains(tree.uri(root) ?? ""),
            tree.local(root) == "workbook", read(tree, root, book.workbookLinks, numbers, links)
        else { throw book.failure(book.workbook, .unclear) }
    }

    private static let relationships = [
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships",
        "http://purl.oclc.org/ooxml/officeDocument/relationships",
    ]

    private mutating func read(
        _ tree: ElementTree, _ root: Int, _ relations: [HealLink], _ numbers: HealNumbers,
        _ links: HealLinkNumbers
    ) -> Bool {
        var seen: Set<String> = []
        let children = tree.children(root)
        for node in children where isMain(node, tree) && tree.local(node) == "sheets" {
            for sheet in tree.children(node) {
                guard let attributes = tree.attributes(sheet),
                    let title = attributes.first(where: { $0.local == "name" && $0.uri.isEmpty })?.value
                else { return false }
                let id = attributes.first { $0.local == "id" && Self.relationships.contains($0.uri) }?.value
                let targets = relations.filter { $0.id != nil && $0.id == id }
                sheets.append(Sheet(title: title, part: targets.count == 1 ? targets[0].part : nil))
            }
        }
        for node in children {
            let name = tree.local(node)
            guard isMain(node, tree) else {
                if Self.isPassing(node, tree) { continue }
                guard let bytes = HealCanonical(relations: relations, links: links).bytes(of: node, in: tree) else {
                    return false
                }
                others.append((name, numbers.number(of: bytes)))
                continue
            }
            if ["sheets", "definedNames", "externalReferences"].contains(name), !seen.insert(name).inserted {
                return false
            }
            if name == "definedNames" {
                guard readNames(tree, node, numbers, links) else { return false }
                continue
            }
            // compared by what they lead to (`HealLinkChanges`)
            if name == "externalReferences" { continue }
            // which sheet is shown and where the window stands is up to the person
            let view = HealCanonical(
                skipsAttribute: { element, uri, local in
                    element == "workbookView" && uri.isEmpty && Self.viewAttributes.contains(local)
                }, relations: relations, links: links)
            guard let bytes = view.bytes(of: node, in: tree) else { return false }
            switch name {
            case "sheets": sheetList = numbers.number(of: bytes)
            default: others.append((name, numbers.number(of: bytes)))
            }
        }
        return !sheets.isEmpty
    }

    private static let viewAttributes: Set<String> = [
        "xWindow", "yWindow", "windowWidth", "windowHeight", "activeTab", "firstSheet", "minimized",
    ]

    private func isMain(_ node: Int, _ tree: ElementTree) -> Bool {
        HealBook.mainNamespaces.contains(tree.uri(node) ?? "")
    }

    /// The number of this very export, and the folder the file is in.
    private static func isPassing(_ node: Int, _ tree: ElementTree) -> Bool {
        let uri = tree.uri(node) ?? ""
        if tree.local(node) == "revisionPtr", uri == "http://schemas.microsoft.com/office/spreadsheetml/2014/revision" {
            return true
        }
        guard tree.local(node) == "AlternateContent" else { return false }
        let leaves = (node..<Int(tree.nodes[node].next)).filter { !tree.hasChildren($0) }
        return leaves.allSatisfy { leaf in
            tree.local(leaf) == "absPath"
                && tree.uri(leaf) == "http://schemas.microsoft.com/office/spreadsheetml/2010/11/ac"
        }
    }

    private mutating func readNames(
        _ tree: ElementTree, _ list: Int, _ numbers: HealNumbers, _ links: HealLinkNumbers
    ) -> Bool {
        let canonical = HealCanonical(
            skipsAttribute: { _, uri, local in
                uri.isEmpty && (local == "name" || local == "localSheetId")
            }, links: links, marksLinks: false)
        for (position, node) in tree.children(list).enumerated() {
            guard tree.local(node) == "definedName", let written = tree.attribute(node, "name"),
                let bytes = canonical.bytes(of: node, in: tree), let body = tree.text(node)
            else { return false }
            let leads = links.isShifted ? links.read(Array(body.utf8), marks: false).links : []
            var scope: Int?
            if let number = tree.attribute(node, "localSheetId") {
                guard let index = Int(number), sheets.indices.contains(index) else { return false }
                scope = index
            }
            let spellings = L2StyleText(written).spellings
            let name = spellings.last ?? written
            let sheet = scope.map { sheets[$0].title }
            names.append(
                Name(
                    name: name, spellings: spellings, sheet: sheet, scope: scope,
                    key: Self.key(name, sheet), content: numbers.number(of: bytes + Array(name.utf8)), body: body,
                    links: leads, position: position))
        }
        return true
    }

    /// No title has a `:`.
    static func key(_ name: String, _ sheet: String?) -> String { L2Fold.of(name) + ":" + (sheet.map(L2Fold.of) ?? "") }

    /// Of a part, for the report.
    func title(of part: PartName) -> String? {
        sheets.first { $0.part?.asciiLowercased == part.asciiLowercased }?.title
    }
}

struct HealNameChanges {
    var removed: [HealWorkbook.Name] = []
    var added: [HealWorkbook.Name] = []
    var changed: [HealWorkbook.Name] = []

    init(_ old: HealWorkbook, _ new: HealWorkbook) {
        var waiting: [String: [HealWorkbook.Name]] = Dictionary(grouping: new.names, by: \.key)
        for name in old.names {
            guard var same = waiting[name.key], !same.isEmpty else {
                removed.append(name)
                continue
            }
            let index = same.firstIndex { $0.content == name.content } ?? 0
            if same[index].content != name.content { changed.append(name) }
            same.remove(at: index)
            waiting[name.key] = same
        }
        added = waiting.values.flatMap { $0 }.sorted { $0.position < $1.position }
    }
}
