/// The panes of add-ins the workbook remembers (MS-OWEXML 2.1 and 2.2): the root list leads to `taskpanes`, and that
/// to a `webextension` for each. Excel writes ours into the file by itself; what another add-in keeps there is the
/// person's.
extension HealBook {
    /// Of every pane but ours: what it says, in one order. The names of the parts are Excel's: ours may come before.
    func readPanes(besides own: Set<String>) throws(HealFailure) -> [[UInt8]] {
        var said: [[UInt8]] = []
        for part in package.index.parts where role(of: part) == .pane {
            guard let root = try root(of: part), root.local == "taskpanes" else { continue }
            let links = try links(of: part)
            let tree = try tree(of: part)
            var left = links
            for entry in tree.tops.flatMap(tree.children) {
                var bytes: [UInt8] = []
                for reference in tree.children(entry) where tree.local(reference) == "webextensionref" {
                    let id = tree.attributes(reference)?.first { $0.local == "id" && !$0.uri.isEmpty }?.value
                    let targets = links.filter { $0.id != nil && $0.id == id }
                    guard targets.count == 1 else { throw failure(part, .unclear) }
                    left.removeAll { $0 == targets[0] }
                    guard let addIn = try readAddIn(targets[0], besides: own) else { continue }
                    bytes += addIn
                }
                if bytes.isEmpty, tree.children(entry).contains(where: { tree.local($0) == "webextensionref" }) {
                    continue
                }
                let shape = HealCanonical(skipsElement: { _, local in local == "webextensionref" })
                guard let shown = shape.bytes(of: entry, in: tree) else { throw failure(part, .unclear) }
                said.append(bytes + shown)
            }
            // one the list of panes does not show
            for link in left {
                if let addIn = try readAddIn(link, besides: own) { said.append(addIn) }
            }
        }
        return said.sorted { $0.lexicographicallyPrecedes($1) }
    }

    /// nil: ours.
    private func readAddIn(_ link: HealLink, besides own: Set<String>) throws(HealFailure) -> [UInt8]? {
        guard let part = link.part, role(of: part) == .pane else { return HealCanonical.said(link) }
        let tree = try tree(of: part)
        let links = try links(of: part)
        let references = tree.children(0).filter { tree.local($0) == "reference" }
        if references.count == 1, links.isEmpty, let id = tree.attribute(references[0], "id"),
            own.contains(id.filter { $0 != "{" && $0 != "}" }.lowercased())
        {
            return nil
        }
        guard let bytes = HealCanonical(relations: links).bytes(of: 0, in: tree) else {
            throw failure(part, .unclear)
        }
        return bytes
    }

    /// `appref` of a binding is a name or a range.
    func bindings(of part: PartName) throws(HealFailure) -> [String] {
        guard let root = try root(of: part), root.local == "webextension",
            root.uri.hasPrefix(Self.addInNamespace)
        else { return [] }
        let tree = try tree(of: part)
        return tree.nodes.indices.compactMap { tree.attribute($0, "appref") }
    }

    static let addInNamespace = "http://schemas.microsoft.com/office/webextensions/"
}

/// The two parts with what the workbook is about (ECMA-376 Part 2, 11; Part 1, 22.2): titles and words of the person
/// among what Excel puts there with every export.
enum HealProperties {
    static let core = "http://schemas.openxmlformats.org/package/2006/metadata/core-properties"
    static let application: Set<String> = [
        "http://schemas.openxmlformats.org/officeDocument/2006/extended-properties",
        "http://purl.oclc.org/ooxml/officeDocument/extendedProperties",
    ]
    private static let ofCore: Set<String> = ["lastModifiedBy", "revision"]
    private static let ofApplication: Set<String> = [
        "HeadingPairs", "TitlesOfParts", "TotalTime", "Application", "AppVersion",
    ]

    static var canonical: HealCanonical {
        HealCanonical(skipsElement: { uri, local in
            uri == core && ofCore.contains(local) || application.contains(uri) && ofApplication.contains(local)
                || uri == "http://purl.org/dc/terms/" && local == "modified"
        })
    }
}
