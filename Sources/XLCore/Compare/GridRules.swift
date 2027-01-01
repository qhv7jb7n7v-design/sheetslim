import Crypto
import XLPackage

/// Conditional formats and data validations of one sheet, each rule once. Excel itself joins equal rules, splits their
/// areas and numbers them anew, so a rule is what it says and the columns it covers: an inserted row is not a change of
/// every rule on the sheet.
struct GridRules {
    /// By digest: the columns, in no order.
    private(set) var found: [CompareObject: [[UInt8]: [ClosedRange<Int32>]]] = [:]
    let styles: GridStyles
    let links: GridLinks

    init(styles: GridStyles, links: GridLinks) {
        self.styles = styles
        self.links = links
    }

    static let elementNames =
        GridStyles.elementNames + [
            "conditionalFormatting", "cfRule", "formula", "colorScale", "dataBar", "iconSet", "cfvo", "cfIcon",
            "fillColor", "borderColor", "negativeFillColor", "negativeBorderColor", "axisColor", "f", "sqref",
            "dataValidation", "formula1", "formula2", "extLst",
        ]
    private static let formulas: Set<String> = ["formula", "formula1", "formula2", "f"]
    /// Numbers and marks of the file, and areas, which are read apart.
    private static let unsaid: Set<String> = ["priority", "dxfId", "id", "sqref", "uid"]
    /// What an absent attribute means.
    private static let usual = [
        "aboveAverage": "1", "errorStyle": "stop", "operator": "between", "type": "none", "imeMode": "noControl",
        "stopIfTrue": "0", "percent": "0", "bottom": "0", "equalAverage": "0", "allowBlank": "0", "showDropDown": "0",
        "showInputMessage": "0", "showErrorMessage": "0", "rank": "0", "pivot": "0",
    ]

    mutating func add(_ node: GridNode) {
        let text = node.attributes["sqref"] ?? node.child("sqref")?.text ?? ""
        let areas = text.split(separator: " ").compactMap { GridArea(String($0)) }
        switch node.name {
        case "dataValidation": add(node, .dataValidation, areas)
        case "conditionalFormatting":
            for rule in node.children where rule.name == "cfRule" {
                // the twin of a data bar of the sheet, with the details only newer versions draw
                if rule.attributes["type"] == "dataBar", rule.attributes["priority"] == nil { continue }
                add(rule, .conditionalFormats, areas)
            }
        default: break
        }
    }

    private mutating func add(_ node: GridNode, _ object: CompareObject, _ areas: [GridArea]) {
        // a relative reference counts from the corner of all areas together
        let row = areas.map(\.firstRow).min() ?? 1
        let column = areas.map(\.firstColumn).min() ?? 1
        var bytes: [UInt8] = []
        write(node, row: row, column: column, to: &bytes)
        if let style = node.attributes["dxfId"].flatMap(Int.init), styles.differential.indices.contains(style) {
            bytes.append(contentsOf: styles.differential[style].utf8)
        }
        let key = Array(SHA256.hash(data: bytes))
        found[object, default: [:]][key, default: []].append(
            contentsOf: areas.map { $0.firstColumn...max($0.firstColumn, $0.lastColumn) })
    }

    private func write(_ node: GridNode, row: Int32, column: Int32, to bytes: inout [UInt8]) {
        // `x14:dxf` and the `dxf` of the style sheet are one thing
        if node.name == "dxf" {
            // colours of a theme stay places here: the theme is that of the style sheet
            bytes.append(contentsOf: GridStyles.differential(node, GridTheme()).utf8)
            return
        }
        bytes.append(UInt8(ascii: "<"))
        bytes.append(contentsOf: node.name.utf8)
        for (name, value) in node.attributes.sorted(by: { $0.key < $1.key }) where !Self.unsaid.contains(name) {
            let value = value == "true" ? "1" : value == "false" ? "0" : value
            if value == Self.usual[name] { continue }
            bytes.append(contentsOf: "\u{1}\(name)=\(value)".utf8)
        }
        bytes.append(2)
        if Self.formulas.contains(node.name) {
            GridFormula(links.named(node.text)).writeRelative(row: row, column: column, to: &bytes)
        } else {
            bytes.append(contentsOf: node.text.utf8)
        }
        for child in node.children where child.name != "extLst" && child.name != "sqref" {
            write(child, row: row, column: column, to: &bytes)
        }
        bytes.append(UInt8(ascii: ">"))
    }

    /// One text per rule, in no order.
    func items(_ object: CompareObject) -> [[UInt8]] {
        (found[object] ?? [:]).map { key, columns in
            var merged: [ClosedRange<Int32>] = []
            for range in columns.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let last = merged.last, range.lowerBound <= last.upperBound + 1 {
                    merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
                } else {
                    merged.append(range)
                }
            }
            return key + merged.flatMap { Array("\($0.lowerBound):\($0.upperBound);".utf8) }
        }
    }
}

extension GridArea {
    /// `B2`, `B2:C5`, `$B$2:$C$5`; nil: anything else.
    init?(_ text: String) {
        let ends = text.split(separator: ":", omittingEmptySubsequences: false).map { end in
            Array(end.utf8).withUnsafeBufferPointer { XMLCellAddress($0) }
        }
        guard ends.count <= 2, let first = ends.first ?? nil, let last = ends.last ?? nil else { return nil }
        self.init(
            firstRow: Int32(min(first.row, last.row)), firstColumn: Int32(min(first.column, last.column)),
            lastRow: Int32(max(first.row, last.row)), lastColumn: Int32(max(first.column, last.column)))
    }
}
