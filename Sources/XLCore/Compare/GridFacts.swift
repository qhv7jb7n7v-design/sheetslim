import XLPackage

/// What a sheet says beside its cells and rules and a person could have changed: kept as small texts without numbers of
/// rows, which an inserted row moves, and without what Excel writes out by itself.
struct GridSheetFacts {
    struct Hyperlink {
        /// Of its relationship; nil: a place in the book.
        var id: String?
        var location: String
    }

    var hiddenLines = 0
    var arrayFormulas = 0
    var hyperlinks: [Hyperlink] = []
    private(set) var filter: [UInt8]?
    private(set) var protection: [UInt8]?
    private(set) var headers: [UInt8]?

    /// Each stands once in a sheet; views of other users have some of them too, deeper.
    static let sectionNames = ["autoFilter", "sheetProtection", "headerFooter"]
    static let elementNames =
        sectionNames + [
            "filterColumn", "filters", "filter", "dateGroupItem", "customFilters", "customFilter", "dynamicFilter",
            "top10", "iconFilter", "colorFilter", "sortState", "oddHeader", "oddFooter", "evenHeader", "evenFooter",
            "firstHeader", "firstFooter",
        ]

    mutating func add(_ node: GridNode) {
        switch node.name {
        case "autoFilter": filter = Self.filter(node)
        case "sheetProtection": protection = Self.protection(node)
        case "headerFooter": headers = Self.headers(node)
        default: break
        }
    }

    /// The limits of "today" and "above average" and of the first ten are worked out anew with every filtering.
    private static let worked: Set<String> = ["filterVal", "maxVal", "valIso", "maxValIso", "dxfId"]
    private static let usual = [
        "hiddenButton": "0", "showButton": "1", "blank": "0", "calendarType": "none", "and": "0", "operator": "equal",
        "top": "1", "percent": "0", "cellColor": "1",
    ]

    private static func filter(_ node: GridNode) -> [UInt8] {
        func text(_ node: GridNode, isTop: Bool = false) -> String {
            let said = node.attributes.sorted { $0.key < $1.key }.compactMap { name, value -> String? in
                let value = value == "true" ? "1" : value == "false" ? "0" : value
                if isTop || worked.contains(name) || usual[name] == value { return nil }
                if name == "val", node.name == "dynamicFilter" { return nil }
                return "\u{1}\(name)=\(value)"
            }
            // the values of a filter are a set
            let children = node.children.filter { $0.name != "sortState" && $0.name != "?" }.map { text($0) }.sorted()
            // a column that only lost its conditions
            if node.name == "filterColumn", children.isEmpty, said.count <= 1 { return "" }
            return "<\(node.name)\(said.joined())\u{2}\(children.joined())>"
        }
        return Array(text(node, isTop: true).utf8)
    }

    private static let secrets: Set<String> = ["password", "algorithmName", "hashValue", "saltValue", "spinCount"]
    /// Off where nothing is said; all the other locks of a protected sheet are on.
    private static let allowed: Set<String> = ["objects", "scenarios", "selectLockedCells", "selectUnlockedCells"]

    /// nil: options without protection.
    private static func protection(_ node: GridNode) -> [UInt8]? {
        guard node.flag("sheet") == true else { return nil }
        let said = node.attributes.keys.sorted().compactMap { name -> String? in
            guard name != "sheet", !secrets.contains(name), let isSet = node.flag(name) else { return nil }
            return isSet == !allowed.contains(name) ? nil : "\(name)=\(isSet)"
        }
        // whether there is a password, not which
        let isSecret = !(node.attributes["password"] ?? node.attributes["hashValue"] ?? "").isEmpty
        return Array((said + [isSecret ? "secret" : ""]).joined(separator: "\u{1}").utf8)
    }

    private static func headers(_ node: GridNode) -> [UInt8]? {
        var said: [String] = []
        for (kind, isUsed) in [
            ("odd", true), ("even", node.flag("differentOddEven") == true),
            ("first", node.flag("differentFirst") == true),
        ] {
            let texts = ["Header", "Footer"].map { part in
                isUsed ? node.child(kind + part)?.text ?? "" : ""
            }
            guard texts.contains(where: { !$0.isEmpty }) else { continue }
            said.append(([kind] + texts).joined(separator: "\u{1}"))
        }
        return said.isEmpty ? nil : Array(said.joined(separator: "\u{2}").utf8)
    }

    /// A place in the book by its sheet and columns; a name or a place of another kind as it is written.
    static func place(_ location: String) -> String {
        let end = location.lastIndex(of: "!").map(location.index(after:)) ?? location.startIndex
        guard let area = GridArea(String(location[end...])) else { return location }
        let sheet = location[..<end].filter { $0 != "'" }.lowercased()
        return "\(sheet)\(area.firstColumn):\(area.lastColumn)"
    }
}
