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

    /// What the cameras that show the picture with this `Id` say of their cells, as it is written; nil: something else
    /// in this part shows it too, or nothing does.
    static func sources(of id: String, in tree: ElementTree, _ numbers: [String: Int]) -> [String]? {
        func shows(_ node: Int) -> Bool {
            (tree.attributes(node) ?? []).contains {
                $0.value == id && ($0.uri.hasSuffix("/relationships") || $0.local == "relid")
            }
        }
        let all = Set(tree.nodes.indices.filter(shows))
        var ofCells = Set<Int>()
        var sources: [String] = []
        for node in tree.nodes.indices where ["pic", "shape"].contains(tree.local(node)) {
            let inside = node..<Int(tree.nodes[node].next)
            let shown = inside.filter(shows)
            guard !shown.isEmpty else { continue }
            var said: [String?] = []
            if tree.local(node) == "pic" {
                said = inside.filter { tree.local($0) == "cameraTool" }.map { camera in
                    let isKnown = tree.attribute(camera, "spid").map { numbers[$0] != nil } ?? false
                    return isKnown ? tree.attribute(camera, "cellRange") : nil
                }
            } else if isCamera(node, in: tree) {
                said = inside.filter { tree.local($0) == "FmlaPict" }.map { tree.text($0) }
            }
            // one that says two things says nothing
            guard said.count == 1, let source = said[0], !source.isEmpty else { return nil }
            sources.append(source)
            ofCells.formUnion(shown)
        }
        return all.isEmpty || ofCells != all ? nil : sources
    }

    /// Two metafiles of one size on the page and for one device. What is drawn may be more or less: a cell in the
    /// picture may show today's date, and Excel draws all cameras of a workbook anew when a name goes. Whether the cells
    /// are the same is told by the cells, and which of them the picture shows by its shape (`HealCameraSource`).
    ///
    /// One that drew something and draws nothing now is another picture.
    static func isRedrawn(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        guard let was = drawing(in: old), let now = drawing(in: new) else { return false }
        guard now == .something || (was == .nothing && now == .nothing) else { return false }
        // all of the header but the edges of what is drawn, the length and the numbers of records and handles
        return [0..<8, 24..<48, 58..<108].allSatisfy { old[$0] == new[$0] }
    }

    private enum Drawing { case nothing, something, unknown }

    /// The records that put something on the page ([MS-EMF] 2.1.1): lines and shapes, whole paths, regions, pictures,
    /// texts and colours that run into each other. Inside a path a line draws nothing by itself, but then the path does.
    private static let drawingRecords = Set<UInt32>(
        Array(2...8) + [15] + Array(41...47) + Array(54...56) + Array(62...64) + Array(71...74) + Array(76...81)
            + Array(83...92) + [96, 97, 108, 114, 116, 118])

    /// What a whole metafile draws, read record by record ([MS-EMF] 2.3), from the header (2.3.4.2) to the end
    /// (2.3.4.1); nil: it is none.
    private static func drawing(in bytes: [UInt8]) -> Drawing? {
        func number(_ place: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(bytes[place + $1]) << (8 * UInt32($1)) }
        }
        guard bytes.count >= 108, number(0) == 1, bytes[40..<44].elementsEqual(" EMF".utf8),
            Int64(number(48)) == Int64(bytes.count)
        else { return nil }
        var (index, records, last) = (0, UInt32(0), UInt32(0))
        var found = Drawing.nothing
        while bytes.count - index >= 8 {
            last = number(index)
            guard let size = Int(exactly: number(index + 4)), size >= 8, size.isMultiple(of: 4),
                size <= bytes.count - index
            else { return nil }
            if drawingRecords.contains(last) {
                found = .something
            } else if last == 70, size >= 16, bytes[(index + 12)..<(index + 16)].elementsEqual("EMF+".utf8),
                found == .nothing
            {
                // records of another kind inside a comment ([MS-EMFPLUS]): nobody reads here what they draw
                found = .unknown
            }
            index += size
            records += 1
        }
        return index == bytes.count && last == 14 && records == number(52) ? found : nil
    }
}

/// The cells a camera shows: a range on a worksheet of this very workbook, said directly or by a name for one.
/// Everything else has no cells here that could be compared: a sheet that is gone, another workbook, a calculation, a
/// name that is not there or stands for more than a range.
enum HealCameraSource {
    /// The sheet and the range, one way to say it; nil: not understood.
    ///
    /// - Parameter sheet: the title of the one the camera is on; nil: not known.
    static func cells(_ text: String, on sheet: String?, _ workbook: HealWorkbook, in book: HealBook) -> String? {
        guard let source = parse(text) else { return nil }
        switch source.what {
        case .range(let range):
            guard !source.isOfWorkbook || source.sheet != nil, let title = source.sheet ?? sheet else { return nil }
            return place(range, title, workbook, book)
        case .name(let name):
            // [0]!Name: one of the whole workbook
            let own = source.isOfWorkbook ? source.sheet : source.sheet ?? sheet
            for scope in own.map({ [$0, nil] }) ?? [nil] {
                let key = HealWorkbook.key(name, scope)
                let found = workbook.names.filter { $0.key == key }
                guard !found.isEmpty else { continue }
                guard found.count == 1, let body = parse(found[0].body), case .range(let range) = body.what,
                    let title = body.sheet
                else { return nil }
                return place(range, title, workbook, book)
            }
            return nil
        }
    }

    private static func place(
        _ range: String, _ title: String, _ workbook: HealWorkbook, _ book: HealBook
    ) -> String? {
        let own = workbook.sheets.filter { L2Fold.of($0.title) == L2Fold.of(title) }
        guard own.count == 1, let part = own[0].part, book.role(of: part) == .sheet else { return nil }
        return L2Fold.of(title) + "!" + range
    }

    private enum What {
        /// Without `$`.
        case range(String)
        case name(String)
    }

    private static func parse(_ text: String) -> (isOfWorkbook: Bool, sheet: String?, what: What)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // no source is longer, and no formula worth the time
        guard text.utf8.count <= 1_024 else { return nil }
        let bytes = Array(text.utf8)
        func word(_ token: FormulaToken) -> String { String(decoding: bytes[token.range], as: UTF8.self) }
        var tokens = FormulaLexer.tokens(of: text)[...]
        // what stands around the name of a sheet and the number of a workbook; no array, no column of a table
        guard tokens.allSatisfy({ $0.kind != .syntax || ["'", "!", "[", "]"].contains(word($0)) }) else { return nil }
        tokens.removeAll { $0.kind == .syntax }

        var isOfWorkbook = false
        if tokens.first?.kind == .externalIndex {
            guard word(tokens.removeFirst()) == "0" else { return nil }
            isOfWorkbook = true
        }
        var sheet: String?
        if let first = tokens.first, case .sheetName(let isQuoted) = first.kind {
            sheet = isQuoted ? word(first).replacing("''", with: "'") : word(first)
            tokens.removeFirst()
        }
        let words = tokens.map(word)
        switch tokens.map(\.kind) {
        case [.definedName]: return (isOfWorkbook, sheet, .name(words[0]))
        case [.reference]:
            guard FormulaLexer.isCell(Array(words[0].utf8)[...]) else { return nil }
        case [.reference, .op, .reference]:
            let (first, last) = (Array(words[0].utf8)[...], Array(words[2].utf8)[...])
            let isRange =
                FormulaLexer.isCell(first) && FormulaLexer.isCell(last)
                || FormulaLexer.isColumn(first) && FormulaLexer.isColumn(last)
                || FormulaLexer.isRow(first) && FormulaLexer.isRow(last)
            guard isRange, words[1] == ":" else { return nil }
        default: return nil
        }
        return (isOfWorkbook, sheet, .range(words.joined().replacing("$", with: "").uppercased()))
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
