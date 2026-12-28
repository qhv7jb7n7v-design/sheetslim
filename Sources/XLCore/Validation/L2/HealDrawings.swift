/// Pictures of cells ("the camera"): Excel draws them anew with every export and gives their shapes new numbers. The
/// shape in the drawing says the cells it shows, `cameraTool` ([MS-ODRAWXML] 2.4.2), and so does its twin in the VML
/// of the sheet, `x:Camera` with `x:FmlaPict` (ECMA-376 Part 4, 19.4.2).
enum HealShapes {
    static let drawing: Set<String> = [
        "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing",
        "http://purl.oclc.org/ooxml/drawingml/spreadsheetDrawing",
    ]
    static let numbered = "_x0000_s"

    /// The number Excel gave to each camera of a VML part, by its place among them; nil: two shapes have one number.
    /// No other shape gets a new one, and controls, objects and notes are found by theirs: those stay as written.
    static func numbers(of tree: ElementTree) -> [String: Int]? {
        var found: [String: Int] = [:]
        var all = Set<String>()
        for node in tree.nodes.indices {
            let ids = (tree.attributes(node) ?? []).filter { $0.value.hasPrefix(numbered) }
            guard let id = ids.first(where: { $0.local == "spid" }) ?? ids.first(where: { $0.local == "id" }) else {
                continue
            }
            guard all.insert(id.value).inserted else { return nil }
            if tree.local(node) == "shape", isCamera(node, in: tree) { found[id.value] = found.count }
        }
        return found
    }

    /// Of a shape in VML.
    private static func isCamera(_ shape: Int, in tree: ElementTree) -> Bool {
        let inside = shape..<Int(tree.nodes[shape].next)
        return inside.contains { tree.local($0) == "Camera" }
            && inside.contains { tree.local($0) == "FmlaPict" && tree.text($0)?.isEmpty == false }
    }

    /// Whether the picture with this `Id` is one of cells wherever this part shows it.
    static func isOfCells(_ id: String, in tree: ElementTree, _ numbers: [String: Int]) -> Bool {
        func shows(_ node: Int) -> Bool {
            (tree.attributes(node) ?? []).contains {
                $0.value == id && ($0.uri.hasSuffix("/relationships") || $0.local == "relid")
            }
        }
        func has(_ nodes: Range<Int>, _ local: String, _ isIt: (Int) -> Bool) -> Bool {
            nodes.contains { tree.local($0) == local && isIt($0) }
        }
        let all = tree.nodes.indices.filter(shows).count
        var ofCells = 0
        for node in tree.nodes.indices where ["pic", "shape"].contains(tree.local(node)) {
            let inside = node..<Int(tree.nodes[node].next)
            let isCamera =
                tree.local(node) == "pic"
                ? has(inside, "cameraTool") { camera in
                    tree.attribute(camera, "cellRange")?.isEmpty == false
                        && tree.attribute(camera, "spid").map { numbers[$0] != nil } ?? false
                }
                : self.isCamera(node, in: tree)
            if isCamera { ofCells += inside.filter(shows).count }
        }
        return all > 0 && ofCells == all
    }

    /// Two metafiles of one size on the page and for one device. What is drawn may be more or less: a cell in the
    /// picture may show today's date, and Excel draws all cameras of a workbook anew when a name goes. Whether the cells
    /// are the same is told by the cells, and which of them the picture shows by its shape.
    static func isRedrawn(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        guard isMetafile(old), isMetafile(new) else { return false }
        // all of the header but the edges of what is drawn, the length and the numbers of records and handles
        return [0..<8, 24..<48, 58..<108].allSatisfy { old[$0] == new[$0] }
    }

    /// Whole, record by record ([MS-EMF] 2.3), from the header (2.3.4.2) to the end (2.3.4.1).
    private static func isMetafile(_ bytes: [UInt8]) -> Bool {
        func number(_ place: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(bytes[place + $1]) << (8 * UInt32($1)) }
        }
        guard bytes.count >= 108, number(0) == 1, bytes[40..<44].elementsEqual(" EMF".utf8),
            Int64(number(48)) == Int64(bytes.count)
        else { return false }
        var (index, records, last) = (0, UInt32(0), UInt32(0))
        while bytes.count - index >= 8 {
            last = number(index)
            guard let size = Int(exactly: number(index + 4)), size >= 8, size.isMultiple(of: 4),
                size <= bytes.count - index
            else { return false }
            index += size
            records += 1
        }
        return index == bytes.count && last == 14 && records == number(52)
    }
}

/// The colours of the theme: Excel may write the one or the other name of a colour into a chart.
enum HealTheme {
    static let namespaces: Set<String> = [
        "http://schemas.openxmlformats.org/drawingml/2006/main", "http://purl.oclc.org/ooxml/drawingml/main",
    ]

    /// By the names `schemeClr` has for them (ECMA-376 Part 1, 20.1.10.54), as `RRGGBB`.
    static func colors(of tree: ElementTree) -> [String: String] {
        guard
            let list = tree.nodes.indices.first(where: {
                tree.local($0) == "clrScheme" && namespaces.contains(tree.uri($0) ?? "")
            })
        else { return [:] }
        var colors: [String: String] = [:]
        for color in tree.children(list) {
            guard let own = tree.children(color).first,
                let value = tree.attribute(own, tree.local(own) == "sysClr" ? "lastClr" : "val"),
                ["sysClr", "srgbClr"].contains(tree.local(own)), value.utf8.count == 6
            else { continue }
            colors[tree.local(color)] = value.uppercased()
        }
        // Excel's own names for the same four
        for (name, other) in [("tx1", "dk1"), ("tx2", "dk2"), ("bg1", "lt1"), ("bg2", "lt2")] {
            colors[name] = colors[other]
        }
        return colors
    }

    /// What `schemeClr` or `srgbClr` looks like; nil: another element, or more is done to the colour than to make it
    /// lighter or darker (`lumMod` and `lumOff`, 20.1.2.3.20 and 21).
    static func color(_ node: Int, in tree: ElementTree, _ colors: [String: String]) -> String? {
        let local = tree.local(node)
        guard local == "schemeClr" || local == "srgbClr", namespaces.contains(tree.uri(node) ?? ""),
            tree.attributes(node)?.count == 1, let value = tree.attribute(node, "val"),
            let start = local == "srgbClr" ? value.uppercased() : colors[value], start.utf8.count == 6,
            let number = UInt32(start, radix: 16)
        else { return nil }
        let steps = tree.children(node)
        if steps.isEmpty { return start }
        let parts = [16, 8, 0].map { Double(number >> UInt32($0) & 0xFF) / 255 }
        guard let high = parts.max(), let low = parts.min() else { return nil }
        // hue and saturation stay
        var light = (high + low) / 2
        let room = 1 - abs(2 * light - 1)
        let saturation = room > 0 ? (high - low) / room : 0
        for step in steps {
            guard tree.children(step).isEmpty, tree.attributes(step)?.count == 1,
                let amount = tree.attribute(step, "val").flatMap({ Int32($0) }).map({ Double($0) / 100_000 })
            else { return nil }
            switch tree.local(step) {
            case "lumMod": light *= amount
            case "lumOff": light += amount
            default: return nil
            }
            light = min(max(light, 0), 1)
        }
        let spread = saturation * (1 - abs(2 * light - 1))
        let bytes = parts.map { part -> UInt32 in
            let place = high > low ? (part - low) / (high - low) : 0
            return UInt32(((light - spread / 2 + spread * place) * 255).rounded().clamped(to: 0...255))
        }
        let hex = String(bytes.reduce(0) { $0 << 8 | $1 }, radix: 16, uppercase: true)
        return String(repeating: "0", count: 6 - hex.utf8.count) + hex
    }
}

extension Double {
    fileprivate func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
