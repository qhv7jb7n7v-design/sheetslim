import XLPackage

/// The looks of the sheet of changes and of the marks. New records at the end of the lists of the book, so that no
/// number of it changes; without a part of styles, a whole new one.
struct MarkStyles {
    enum Font: Hashable, CaseIterable { case plain, bold, title, header, link, boldLink }
    enum Fill: Hashable {
        case none, header
        case tone(CompareTone)
    }

    struct Look: Hashable {
        var font = Font.plain
        var fill = Fill.none
        var wraps = true
    }

    /// Light enough for black text, and told apart with every kind of colour blindness: the nearest two are 17 units of
    /// CIELAB apart in simulations of all three.
    static func color(_ tone: CompareTone) -> String {
        switch tone {
        case .edited: "FFFFDF80"  // yellow
        case .added: "FF9DC3E6"  // blue
        case .moved: "FFBFBFBF"  // gray
        case .removed: "FFF4B084"  // orange
        case .recalculated: "FFF0F0F0"  // nearly white
        }
    }
    private static let headerColor = "FF44546A"

    private static func name(_ local: String) -> XMLName { XMLName(.spreadsheetML, local) }
    /// Children of the root in the order of CT_Stylesheet (ECMA-376 Part 1, 18.8.39), with the names of their own.
    private static let lists: [(list: String, item: String)] = [
        ("numFmts", "numFmt"), ("fonts", "font"), ("fills", "fill"), ("borders", "border"), ("cellStyleXfs", "xf"),
        ("cellXfs", "xf"), ("cellStyles", "cellStyle"), ("dxfs", "dxf"), ("tableStyles", "tableStyle"), ("colors", ""),
        ("extLst", ""),
    ]
    private static let fontParts = ["sz", "name", "family", "charset", "scheme"]
    private static let attributes = [XMLName(nil, "count"), XMLName(nil, "val")]
    private static let vocabulary = XMLVocabulary(
        [name("styleSheet")]
            + Array(Set(lists.flatMap { [$0.list, $0.item] } + fontParts)).filter { !$0.isEmpty }.sorted().map(name)
            + attributes)

    private static func id(_ local: String) -> XMLNameID? { vocabulary.id(of: name(local)) }

    /// Nil: the book has none.
    let part: PartName?
    private let outline: MarkOutline
    private let fontSize: Double
    /// What the font of the book says besides its size, as attributes of `name`, `family`, `charset`, `scheme`.
    private let fontFacts: [(element: String, value: String)]
    private var fonts: [Font] = []
    private var fills: [Fill] = []
    private var looks: [Look] = []
    private(set) var formats: [CompareTone: Int] = [:]
    private var formatOrder: [CompareTone] = []

    init(_ part: PartName?, _ package: ZipPackage, _ limits: ReadLimits) throws(ExecutionError) {
        self.part = part
        guard let part else {
            outline = MarkOutline()
            (fontSize, fontFacts) = (11, [("name", "Calibri"), ("family", "2"), ("scheme", "minor")])
            return
        }
        let facts = Set(Self.fontParts.compactMap(Self.id))
        let elements = Self.lists.map { Self.name($0.list) } + Self.fontParts.map(Self.name)
        let outline = try MarkOutline.read(
            part, from: package, limits: limits, vocabulary: Self.vocabulary, elements: elements,
            attributes: Self.attributes,
            // of the first item of each list; only a font has such children
            keeps: { name, depth, number in depth == 3 && number == 0 && name.map(facts.contains) ?? false })
        self.outline = outline
        guard outline.rootName == Self.id("styleSheet"), !outline.isRootEmpty else {
            throw .sourcePartUnreadable(part)
        }
        // of two equal lists nobody knows which one a number means
        for (list, _) in Self.lists where list != "extLst" {
            let id = Self.id(list)
            if id != nil, outline.nodes.count(where: { $0.depth == 1 && $0.name == id }) > 1 {
                throw .sourcePartUnreadable(part)
            }
        }
        let value = Self.vocabulary.id(of: XMLName(nil, "val"))
        func fact(_ name: String) -> String? {
            outline.nodes.first { $0.depth == 3 && $0.name == Self.id(name) }.flatMap { node in
                value.flatMap { node.values[$0]?.text }
            }
        }
        let size = fact("sz").flatMap { Double($0.trimmed) } ?? 11
        fontSize = 1...200 ~= size ? size : 11
        fontFacts = ["name", "family", "charset", "scheme"].compactMap { name in fact(name).map { (name, $0) } }
    }

    // MARK: asking for a style

    /// Its number in `cellXfs`.
    mutating func index(of look: Look) -> Int {
        let base = baseCount("cellXfs")
        if let known = looks.firstIndex(of: look) { return base + known }
        if look.font != .plain, !fonts.contains(look.font) { fonts.append(look.font) }
        if look.fill != .none, !fills.contains(look.fill) { fills.append(look.fill) }
        looks.append(look)
        return base + looks.count - 1
    }

    /// Its number in `dxfs`.
    mutating func addFormat(_ tone: CompareTone) {
        guard formats[tone] == nil else { return }
        formats[tone] = baseCount("dxfs") + formatOrder.count
        formatOrder.append(tone)
    }

    /// What a list must hold before ours: its own items, or those Excel takes for granted.
    private func baseCount(_ list: String) -> Int {
        max(itemCount(list), defaults(list, prefix: "").count)
    }

    private func node(_ list: String) -> MarkNode? {
        let id = Self.id(list)
        return outline.nodes.first { $0.depth == 1 && $0.name == id && id != nil }
    }

    private func itemCount(_ list: String) -> Int {
        guard let item = Self.lists.first(where: { $0.list == list })?.item, let id = Self.id(item) else { return 0 }
        return node(list)?.children[id] ?? 0
    }

    private func defaults(_ list: String, prefix p: String) -> [String] {
        switch list {
        case "fonts": ["<\(p)font><\(p)sz val=\"11\"/><\(p)name val=\"Calibri\"/><\(p)family val=\"2\"/></\(p)font>"]
        // the first two are what Excel says they are, whatever stands there
        case "fills": ["none", "gray125"].map { "<\(p)fill><\(p)patternFill patternType=\"\($0)\"/></\(p)fill>" }
        case "borders":
            [
                "<\(p)border><\(p)left/><\(p)right/><\(p)top/><\(p)bottom/><\(p)diagonal/></\(p)border>"
            ]
        case "cellXfs": ["<\(p)xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/>"]
        default: []
        }
    }

    // MARK: the changes

    /// The markup of all items to add to a list, by its name.
    private func additions(prefix p: String) throws(ExecutionError) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for list in ["fonts", "fills", "borders", "cellXfs"] {
            result[list] = Array(defaults(list, prefix: p).dropFirst(itemCount(list)))
        }
        if looks.isEmpty { result = [:] }
        for font in fonts { result["fonts", default: []].append(try markup(font, p)) }
        for fill in fills { result["fills", default: []].append(markup(fill, p)) }
        let hasBase = itemCount("cellStyleXfs") > 0
        for look in looks {
            let font = look.font == .plain ? 0 : baseCount("fonts") + (fonts.firstIndex(of: look.font) ?? 0)
            let fill = look.fill == .none ? 0 : baseCount("fills") + (fills.firstIndex(of: look.fill) ?? 0)
            // `quotePrefix`: a text that looks like a formula stays one when the cell is edited
            result["cellXfs", default: []].append(
                """
                <\(p)xf numFmtId="0" fontId="\(font)" fillId="\(fill)" borderId="0"\(hasBase ? " xfId=\"0\"" : "") \
                quotePrefix="1"\(font > 0 ? " applyFont=\"1\"" : "")\(fill > 0 ? " applyFill=\"1\"" : "") \
                applyAlignment="1"><\(p)alignment vertical="top"\(look.wraps ? " wrapText=\"1\"" : "")/></\(p)xf>
                """)
        }
        // in a `dxf` a solid fill has the colour of its background; the other one for readers that do not know it
        result["dxfs"] = formatOrder.map {
            """
            <\(p)dxf><\(p)fill><\(p)patternFill patternType="solid"><\(p)fgColor rgb="\(Self.color($0))"/>\
            <\(p)bgColor rgb="\(Self.color($0))"/></\(p)patternFill></\(p)fill></\(p)dxf>
            """
        }
        return result.filter { !$0.value.isEmpty }
    }

    private func markup(_ fill: Fill, _ p: String) -> String {
        let color = if case .tone(let tone) = fill { Self.color(tone) } else { Self.headerColor }
        return """
            <\(p)fill><\(p)patternFill patternType="solid"><\(p)fgColor rgb="\(color)"/>\
            <\(p)bgColor indexed="64"/></\(p)patternFill></\(p)fill>
            """
    }

    private func markup(_ font: Font, _ p: String) throws(ExecutionError) -> String {
        let isBold = font != .link && font != .plain
        let isLink = font == .link || font == .boldLink
        let color = isLink ? "FF0B4FA8" : font == .header ? "FFFFFFFF" : "FF000000"
        let size = fontSize + (font == .title ? 3 : 0)
        var text = "<\(p)font>" + (isBold ? "<\(p)b/>" : "") + (isLink ? "<\(p)u/>" : "")
        text +=
            "<\(p)sz val=\"\(size == size.rounded() ? String(Int(size)) : String(size))\"/><\(p)color rgb=\"\(color)\"/>"
        for fact in fontFacts {
            guard let value = XMLEscape.attribute(fact.value) else { continue }
            text += "<\(p)\(fact.element) val=\"\(String(decoding: value, as: UTF8.self))\"/>"
        }
        return text + "</\(p)font>"
    }

    /// Of the styles the book has.
    func patches() throws(ExecutionError) -> MarkPatches {
        var patches = MarkPatches()
        let p = outline.prefix
        let additions = try additions(prefix: p)
        let count = Self.vocabulary.id(of: XMLName(nil, "count"))
        /// Where the next list goes if there is none: behind the last one that comes before it.
        var place = outline.contentStart
        for (list, _) in Self.lists {
            let items = additions[list] ?? []
            guard let node = node(list) else {
                if !items.isEmpty {
                    patches.insert(
                        "<\(p)\(list) count=\"\(items.count)\">\(items.joined())</\(p)\(list)>", at: place)
                }
                continue
            }
            place = max(place, node.span.upperBound)
            guard !items.isEmpty else { continue }
            let number = count.flatMap { node.values[$0] }
            let total = itemCount(list) + items.count
            guard var tag = node.emptyTag else {
                if let number { patches.set(number, to: total) }
                patches.insert(items.joined(), at: node.lastChildEnd ?? node.contentStart)
                continue
            }
            // `<dxfs count="0"/>`: the same tag, opened
            if let number {
                let start = Int(number.place.lowerBound - node.span.lowerBound)
                tag.replaceSubrange(start..<start + number.place.count, with: Array(String(total).utf8))
            }
            tag.removeLast(2)
            let own = Array(tag.dropFirst().prefix { !SplicePatchBytes.endsName($0) })
            patches.replace(
                node.span, with: tag + Array((">" + items.joined() + "</").utf8) + own + [UInt8(ascii: ">")])
        }
        return patches
    }

    /// A whole part, for a book without one.
    func newPart(isStrict: Bool) throws(ExecutionError) -> [UInt8] {
        let additions = try additions(prefix: "")
        func list(_ name: String) -> String {
            let items = additions[name] ?? defaults(name, prefix: "")
            return items.isEmpty ? "" : "<\(name) count=\"\(items.count)\">\(items.joined())</\(name)>"
        }
        return Array(
            (MarkText.declaration + "<styleSheet xmlns=\"\(MarkText.namespace(isStrict: isStrict))\">"
                + list("fonts") + list("fills") + list("borders")
                + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
                + list("cellXfs")
                + "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>"
                + list("dxfs") + "</styleSheet>").utf8)
    }
}
