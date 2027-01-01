import XLPackage

/// The colours and the two fonts of the theme: a style may name them by their place only, and a book with another theme
/// then looks different with the same styles.
struct GridTheme {
    /// By the number of `color/@theme`, `RRGGBB`.
    var colors: [Int: String] = [:]
    var majorFont: String?
    var minorFont: String?
}

final class GridThemeHandler: XMLEventHandler {
    private static func name(_ local: String) -> XMLName { XMLName(.drawingML, local) }
    /// In the order of `color/@theme`: light comes before dark there.
    private static let places = [
        "lt1", "dk1", "lt2", "dk2", "accent1", "accent2", "accent3", "accent4", "accent5", "accent6", "hlink",
        "folHlink",
    ]
    private static let others = ["clrScheme", "fontScheme", "majorFont", "minorFont", "latin", "srgbClr", "sysClr"]
    private static let value = XMLName(nil, "val")
    private static let last = XMLName(nil, "lastClr")
    private static let typeface = XMLName(nil, "typeface")
    static let vocabulary = XMLVocabulary((places + others).map(name) + [value, last, typeface])

    private let placeIDs = Dictionary(
        uniqueKeysWithValues: places.enumerated().compactMap { index, place in
            vocabulary.id(of: name(place)).map { ($0, index) }
        })
    private let colorScheme = vocabulary.id(of: name("clrScheme"))
    private let major = vocabulary.id(of: name("majorFont"))
    private let minor = vocabulary.id(of: name("minorFont"))
    private let latin = vocabulary.id(of: name("latin"))
    private let plainColor = vocabulary.id(of: name("srgbClr"))
    private let systemColor = vocabulary.id(of: name("sysClr"))
    private let valueID = vocabulary.id(of: value)
    private let lastID = vocabulary.id(of: last)
    private let typefaceID = vocabulary.id(of: typeface)
    private var isInColors = false
    private var place: Int?
    private var isMajor: Bool?
    private(set) var theme = GridTheme()

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        guard let name = element.name else { return .proceed }
        if name == colorScheme {
            isInColors = true
        } else if isInColors, let index = placeIDs[name] {
            place = index
        } else if let place, name == plainColor || name == systemColor {
            if let id = name == plainColor ? valueID : lastID {
                theme.colors[place] = element.attribute(id)?.uppercased()
            }
        } else if name == major || name == minor {
            isMajor = name == major
        } else if name == latin, let isMajor, let typefaceID {
            let font = element.attribute(typefaceID)
            if isMajor { theme.majorFont = font } else { theme.minorFont = font }
        }
        return .proceed
    }

    func end(_ name: XMLNameID?, depth: Int) -> XMLDirective {
        guard let name else { return .proceed }
        if name == colorScheme { isInColors = false }
        if placeIDs[name] != nil { place = nil }
        if name == major || name == minor { isMajor = nil }
        return .proceed
    }
}

@available(*, unavailable)
extension GridThemeHandler: Sendable {}

/// The cell formats of one book as texts that do not depend on its numbers.
struct GridStyles {
    struct Format {
        var numberFormat = 0
        var font = 0
        var fill = 0
        var border = 0
        var alignment = ""
        var protection = ""
    }

    fileprivate(set) var codes: [Int: String] = [:]
    fileprivate(set) var fonts: [String] = []
    fileprivate(set) var fills: [String] = []
    fileprivate(set) var borders: [String] = []
    fileprivate(set) var formats: [Format] = []
    /// By `dxfId`.
    fileprivate(set) var differential: [String] = []
    fileprivate(set) var kinds: [CompareNumberKind] = []

    /// A book without a style sheet.
    init() {}

    func kind(_ style: Int) -> CompareNumberKind { kinds.indices.contains(style) ? kinds[style] : .general }

    /// What a cell of the style looks like.
    func look(_ style: Int) -> String {
        // of a book without styles, 0 is the plain style
        guard formats.indices.contains(style) else {
            return style == 0 ? Self.joined(["", "", "", "", "", ""]) : "?\(style)"
        }
        let format = formats[style]
        func item(_ index: Int, _ list: [String]) -> String { list.indices.contains(index) ? list[index] : "" }
        return Self.joined([
            Self.code(format.numberFormat, codes), item(format.font, fonts), item(format.fill, fills),
            item(format.border, borders), format.alignment, format.protection,
        ])
    }

    /// What can be seen of an empty cell of the style: the fill and the borders; nil: nothing.
    func emptyLook(_ style: Int) -> String? {
        guard formats.indices.contains(style) else { return nil }
        let format = formats[style]
        let fill = fills.indices.contains(format.fill) ? fills[format.fill] : ""
        let border = borders.indices.contains(format.border) ? borders[format.border] : ""
        return fill.isEmpty && border.isEmpty ? nil : "\u{1}empty\u{1}" + fill + "\u{1}" + border
    }

    private static func joined(_ parts: [String]) -> String { "\u{1}look\u{1}" + parts.joined(separator: "\u{1}") }

    fileprivate static func code(_ number: Int, _ codes: [Int: String]) -> String {
        let code = codes[number] ?? GridNumberFormat.builtInCode(number) ?? "#\(number)"
        return code.lowercased() == "general" ? "" : code
    }

    // MARK: pieces of a style as texts

    static func color(_ node: GridNode?, _ theme: GridTheme) -> String {
        guard let node else { return "" }
        var color = ""
        if let rgb = node.attributes["rgb"] {
            color = String(rgb.suffix(6)).uppercased()  // Excel does not look at the alpha channel
        } else if let number = node.attributes["theme"] {
            color = Int(number).flatMap { theme.colors[$0] } ?? "theme \(number)"
        } else if let number = node.attributes["indexed"] {
            color = number == "64" || number == "65" ? "auto" : "indexed \(number)"
        } else if node.flag("auto") == true {
            color = "auto"
        }
        if let tint = node.attributes["tint"].flatMap(Double.init), tint.magnitude >= 0.00005, tint.magnitude <= 1 {
            color += " \(Int((tint * 10_000).rounded()))"
        }
        return color
    }

    /// `usual`: the first font of the book. Excel takes the name and the size from it where a font of a file from Google
    /// Sheets has none, and writes them out when it saves.
    static func font(_ node: GridNode?, _ theme: GridTheme, usual: (name: String, size: String) = ("", "")) -> String {
        guard let node else { return "" }
        func value(_ name: String) -> String { node.child(name)?.attributes["val"] ?? "" }
        func flag(_ name: String) -> String {
            guard let child = node.child(name) else { return "" }
            return child.flag("val") ?? true ? name : ""
        }
        var name = value("name")
        if value("scheme") == "minor", let font = theme.minorFont, !font.isEmpty { name = font }
        if value("scheme") == "major", let font = theme.majorFont, !font.isEmpty { name = font }
        let underline = node.child("u").map { $0.attributes["val"] ?? "single" } ?? ""
        let position = value("vertAlign")
        var size = value("sz")
        if name.isEmpty { name = usual.name }
        if size.isEmpty { size = usual.size }
        // text without a colour is black
        var color = color(node.child("color"), theme)
        if color == "000000" || color == "auto" { color = "" }
        return [
            name, Double(size).map { "\($0)" } ?? size, flag("b"), flag("i"), flag("strike"), flag("outline"),
            flag("shadow"), underline == "none" ? "" : underline, position == "baseline" ? "" : position,
            color,
        ].joined(separator: "|")
    }

    static func fill(_ node: GridNode?, _ theme: GridTheme) -> String {
        if let gradient = node?.child("gradientFill") {
            let stops = gradient.children.map { ($0.attributes["position"] ?? "") + color($0.child("color"), theme) }
            return gradient.attributes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                + " " + stops.joined(separator: ">")
        }
        guard let pattern = node?.child("patternFill") else { return "" }
        let (front, back) = (color(pattern.child("fgColor"), theme), color(pattern.child("bgColor"), theme))
        switch pattern.attributes["patternType"] {
        case "none": return ""
        case nil: return front.isEmpty && back.isEmpty ? "" : "|\(front)|\(back)"
        // in a rule of formatting the back colour of a solid fill is the one that shows
        case "solid": return "solid|\(front)|" + (front.isEmpty ? back : "")
        case .some(let type): return "\(type)|\(front)|\(back)"
        }
    }

    static func border(_ node: GridNode?, _ theme: GridTheme) -> String {
        guard let node else { return "" }
        let sides = [
            ("left", "left"), ("start", "left"), ("right", "right"), ("end", "right"), ("top", "top"),
            ("bottom", "bottom"), ("diagonal", "diagonal"), ("vertical", "vertical"), ("horizontal", "horizontal"),
        ]
        return sides.compactMap { name, side -> String? in
            guard let line = node.child(name), let style = line.attributes["style"], style != "none" else { return nil }
            var text = "\(side) \(style) \(color(line.child("color"), theme))"
            if side == "diagonal" {
                let (up, down) = (node.flag("diagonalUp") == true, node.flag("diagonalDown") == true)
                guard up || down else { return nil }
                text += (up ? " up" : "") + (down ? " down" : "")
            }
            return text
        }.joined(separator: "|")
    }

    static func alignment(_ node: GridNode?) -> String {
        list(node, without: ["horizontal": "general", "vertical": "bottom"])
    }

    static func protection(_ node: GridNode?) -> String { list(node, without: ["locked": "1"]) }

    /// The attributes that are not at their usual value.
    private static func list(_ node: GridNode?, without usual: [String: String]) -> String {
        guard let node else { return "" }
        let said = node.attributes.compactMap { name, value -> String? in
            let value = value == "true" ? "1" : value == "false" ? "0" : value
            return value == usual[name] ?? "0" ? nil : "\(name)=\(value)"
        }
        return said.sorted().joined(separator: " ")
    }

    static func differential(_ node: GridNode, _ theme: GridTheme) -> String {
        let format = node.child("numFmt")?.attributes["formatCode"] ?? ""
        return [
            format, font(node.child("font"), theme), fill(node.child("fill"), theme),
            border(node.child("border"), theme),
            alignment(node.child("alignment")), protection(node.child("protection")),
        ].joined(separator: "\u{1}")
    }

    /// Names of the elements of a format, for a vocabulary.
    static let elementNames = [
        "font", "fill", "border", "numFmt", "alignment", "protection", "dxf", "b", "i", "u", "strike", "outline",
        "shadow",
        "vertAlign", "sz", "color", "name", "scheme", "patternFill", "fgColor", "bgColor", "gradientFill", "stop",
        "left",
        "right", "top", "bottom", "start", "end", "diagonal", "vertical", "horizontal",
    ]
}

final class GridStylesHandler: XMLEventHandler {
    private enum Section { case codes, fonts, fills, borders, formats, differential }

    private static func name(_ local: String) -> XMLName { XMLName(.spreadsheetML, local) }
    private static let sections = ["numFmts", "fonts", "fills", "borders", "cellXfs", "dxfs"]
    private static let attributes = ["numFmtId", "fontId", "fillId", "borderId"].map { XMLName(nil, $0) }
    static let vocabulary = XMLVocabulary(
        (["xf", "styleSheet"] + sections + GridStyles.elementNames).map(name) + attributes)

    private let sectionIDs: [XMLNameID: Section] = {
        let all: [Section] = [.codes, .fonts, .fills, .borders, .formats, .differential]
        return Dictionary(
            uniqueKeysWithValues: zip(sections, all).compactMap { section, value in
                vocabulary.id(of: name(section)).map { ($0, value) }
            })
    }()
    private let root = vocabulary.id(of: name("styleSheet"))
    private let record = vocabulary.id(of: name("xf"))
    private let numberFormatID = vocabulary.id(of: attributes[0])
    private let fontID = vocabulary.id(of: attributes[1])
    private let fillID = vocabulary.id(of: attributes[2])
    private let borderID = vocabulary.id(of: attributes[3])
    private let theme: GridTheme
    private var builder = GridNodeBuilder(GridStyles.elementNames, in: vocabulary)
    private var section: Section?
    private var usualFont = (name: "", size: "")
    private(set) var styles = GridStyles()
    private(set) var isRead = false

    init(theme: GridTheme) {
        self.theme = theme
    }

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        switch element.depth {
        case 0:
            isRead = element.name != nil && element.name == root
            return isRead ? .proceed : .stop
        case 1:
            section = element.name.flatMap { sectionIDs[$0] }
            return section == nil ? .skipChildren : .proceed
        default: break
        }
        if section == .formats, element.depth == 2 {
            guard element.name == record else { return .skipChildren }
            var format = GridStyles.Format()
            func number(_ id: XMLNameID?) -> Int {
                guard let id, let value = element.integer(id).value else { return 0 }
                return Int(index: value)
            }
            format.numberFormat = number(numberFormatID)
            format.font = number(fontID)
            format.fill = number(fillID)
            format.border = number(borderID)
            styles.formats.append(format)
            return .proceed
        }
        guard builder.start(element) else {
            isRead = false
            return .stop
        }
        return .proceed
    }

    func end(_ name: XMLNameID?, depth: Int) -> XMLDirective {
        if depth == 0 {
            styles.kinds = styles.formats.map {
                GridNumberFormat.kind(id: $0.numberFormat, code: styles.codes[$0.numberFormat])
            }
        }
        guard !builder.isEmpty, let node = builder.end() else { return .proceed }
        switch section {
        case .codes:
            if let id = node.attributes["numFmtId"].flatMap(Int.init), let code = node.attributes["formatCode"] {
                styles.codes[id] = code
            }
        case .fonts:
            if styles.fonts.isEmpty {
                func value(_ name: String) -> String { node.child(name)?.attributes["val"] ?? "" }
                usualFont = (value("name"), value("sz"))
            }
            styles.fonts.append(GridStyles.font(node, theme, usual: usualFont))
        case .fills: styles.fills.append(GridStyles.fill(node, theme))
        case .borders: styles.borders.append(GridStyles.border(node, theme))
        case .differential: styles.differential.append(GridStyles.differential(node, theme))
        case .formats:
            guard let last = styles.formats.indices.last else { break }
            if node.name == "alignment" { styles.formats[last].alignment = GridStyles.alignment(node) }
            if node.name == "protection" { styles.formats[last].protection = GridStyles.protection(node) }
        case nil: break
        }
        return .proceed
    }
}

@available(*, unavailable)
extension GridStylesHandler: Sendable {}
