import XLPackage

/// `xl/styles.xml` as `HealCheck` compares it: a format is what it says and not its number, for Excel gives new numbers
/// when styles go (design 9.1, section 5).
struct HealStyles {
    struct Style {
        /// As Excel shows it: `_xHHHH_` read.
        let name: String
        let spellings: [String]
        /// Name without case.
        let key: String
        /// Everything it says and what its sample shows.
        let content: UInt32
        let sample: Int
        let isBuiltIn: Bool
        /// Built in and changed by the person.
        let isCustomized: Bool
    }

    /// By `cellXfs` index: a number of `HealNumbers`, never 0.
    private(set) var formats: [UInt32] = []
    /// By `cellXfs` index: the number of its sample.
    private(set) var samples: [Int] = []
    private(set) var styles: [Style] = []
    /// The other lists by the name of the element: `dxfs`, `tableStyles`, `colors`, `extLst`.
    private(set) var others: [(name: String, content: UInt32)] = []
    /// Codes given to the numbers Excel knows by itself.
    private(set) var ownCodes: [UInt32: String] = [:]
    /// The numbers formats and styles have.
    private(set) var codesInUse: Set<UInt32> = []
    /// By number: `phoneticPr` of a sheet and of a text says one.
    private(set) var fonts: [[UInt8]] = []
    let looks: L2Styles

    /// Excel does without `styles.xml` no more than we do; a book of another program may have none.
    init(none numbers: HealNumbers) {
        formats = [numbers.number(of: Array("none".utf8))]
        samples = [0]
        looks = .none
    }

    init(_ part: PartName, in book: HealBook, _ numbers: HealNumbers) throws(HealFailure) {
        let tree = try book.tree(of: part)
        do throws(PartReadError) {
            looks = try L2Styles.read(try book.package.stream(part), limits: book.limits)
        } catch {
            throw HealFailure(part, book.side, error)
        }
        guard let root = tree.tops.first, HealBook.mainNamespaces.contains(tree.uri(root) ?? ""),
            tree.local(root) == "styleSheet", read(tree, root, numbers)
        else { throw book.failure(part, .unclear) }
    }

    /// A list nobody else has: its number has a meaning for the formats only.
    private static let lists: Set<String> = [
        "numFmts", "fonts", "fills", "borders", "cellStyleXfs", "cellXfs", "cellStyles",
    ]

    /// False: something here can be read two ways.
    private mutating func read(_ tree: ElementTree, _ root: Int, _ numbers: HealNumbers) -> Bool {
        let canonical = HealCanonical()
        var lists: [String: [Int]] = [:]
        for node in tree.children(root) {
            let name = tree.local(node)
            guard HealBook.mainNamespaces.contains(tree.uri(node) ?? ""), Self.lists.contains(name) else {
                guard let bytes = canonical.bytes(of: node, in: tree) else { return false }
                others.append((name, numbers.number(of: bytes)))
                continue
            }
            guard lists[name] == nil else { return false }
            lists[name] = tree.children(node)
        }

        var codes: [UInt32: String] = [:]
        for node in lists["numFmts"] ?? [] {
            guard let id = tree.attribute(node, "numFmtId").flatMap({ UInt32($0) }),
                let code = tree.attribute(node, "formatCode"), codes.updateValue(code, forKey: id) == nil
            else { return false }
            if id < Self.firstOwnCode { ownCodes[id] = code }
        }
        var parts: [[[UInt8]]] = []
        for name in ["fonts", "fills", "borders"] {
            var list: [[UInt8]] = []
            for node in lists[name] ?? [] {
                guard let bytes = canonical.bytes(of: node, in: tree) else { return false }
                list.append(bytes)
            }
            parts.append(list)
        }
        fonts = parts[0]
        var inUse: Set<UInt32> = []

        /// What an `xf` shows, and the sample it is on.
        func describe(_ node: Int) -> (shows: [UInt8], sample: Int)? {
            guard tree.local(node) == "xf", let attributes = tree.attributes(node) else { return nil }
            var shows: [UInt8] = []
            var sample = 0
            var pieces: [[UInt8]] = [Array("n0".utf8), [], [], []]
            for index in 0..<3 {
                guard let first = parts[index].first else { continue }
                pieces[index + 1] = first
            }
            for attribute in HealCanonical.sorted(attributes)
            where !HealCanonical.isNoise(attribute.uri, attribute.local) {
                let place = ["numFmtId", "fontId", "fillId", "borderId", "xfId"].firstIndex(of: attribute.local)
                guard attribute.uri.isEmpty, let place else {
                    HealCanonical.append(attribute.uri, to: &shows)
                    HealCanonical.append(attribute.local, to: &shows)
                    HealCanonical.append(attribute.value, to: &shows)
                    continue
                }
                let number = Int(attribute.value) ?? -1
                guard place == 0 || number >= 0 else { return nil }
                switch place {
                case 0:
                    guard let id = UInt32(attribute.value) else { return nil }
                    inUse.insert(id)
                    let code = id < Self.firstOwnCode ? nil : codes[id]
                    guard id < Self.firstOwnCode || code != nil else { return nil }
                    pieces[0] = Array((code.map { "c" + $0 } ?? "n\(id)").utf8)
                case 4: sample = number
                default:
                    let list = parts[place - 1]
                    guard list.indices.contains(number) || list.isEmpty && number == 0 else { return nil }
                    if !list.isEmpty { pieces[place] = list[number] }
                }
            }
            for piece in pieces { HealCanonical.append(piece, to: &shows) }
            for child in tree.children(node) {
                guard let bytes = canonical.bytes(of: child, in: tree) else { return nil }
                shows += bytes
            }
            return (shows, sample)
        }

        var shown: [[UInt8]] = []
        for node in lists["cellStyleXfs"] ?? [] {
            guard let (shows, _) = describe(node) else { return false }
            shown.append(shows)
        }
        var names = [[String]](repeating: [], count: shown.count)
        for node in lists["cellStyles"] ?? [] {
            guard tree.local(node) == "cellStyle", let written = tree.attribute(node, "name"),
                let sample = tree.attribute(node, "xfId").flatMap({ Int($0) }), shown.indices.contains(sample),
                let element = HealCanonical(skipsAttribute: { _, uri, local in uri.isEmpty && local == "xfId" }).bytes(
                    of: node, in: tree)
            else { return false }
            let spellings = L2StyleText(written).spellings
            let name = spellings.last ?? written
            names[sample].append(name)
            styles.append(
                Style(
                    name: name, spellings: spellings, key: L2Fold.of(name),
                    content: numbers.number(of: element + shown[sample]), sample: sample,
                    isBuiltIn: tree.attribute(node, "builtinId") != nil,
                    isCustomized: ["1", "true"].contains(tree.attribute(node, "customBuiltin"))))
        }

        // a style is a part of the format of a cell: when it goes, the cell falls back to another one
        let ofStyle = shown.indices.map { index in
            names[index].isEmpty
                ? shown[index] : names[index].sorted().reduce(into: [5]) { HealCanonical.append($1, to: &$0) }
        }
        for node in lists["cellXfs"] ?? [] {
            guard let (shows, sample) = describe(node), ofStyle.indices.contains(sample) || ofStyle.isEmpty else {
                return false
            }
            samples.append(sample)
            var bytes = shows
            HealCanonical.append(ofStyle.isEmpty ? [] : ofStyle[sample], to: &bytes)
            formats.append(numbers.number(of: bytes))
        }
        codesInUse = inUse
        // a cell without a number is of format 0
        return !formats.isEmpty
    }

    /// Below it a number has a meaning without a code (ECMA-376 Part 1, 18.8.30).
    private static let firstOwnCode: UInt32 = 164

    func format(_ index: Int) -> UInt32? { formats.indices.contains(index) ? formats[index] : nil }

    /// Samples some format is on, whether a cell has it or not.
    var samplesOfFormats: Set<Int> { Set(samples) }
}

extension HealStyleChanges {
    /// Codes below 164. Excel may write one it left out before, for a number whose code depends on the language; a code
    /// that is gone while its number is in use leaves another format, and so does another code.
    private static func agree(_ old: HealStyles, _ new: HealStyles) -> Bool {
        for (id, code) in old.ownCodes where new.ownCodes[id] != code {
            if new.ownCodes[id] != nil || new.codesInUse.contains(id) { return false }
        }
        return new.ownCodes.allSatisfy { id, _ in
            old.ownCodes[id] != nil || !fixed.contains(id) || !new.codesInUse.contains(id)
        }
    }

    /// Numbers with one code in every language (ECMA-376 Part 1, 18.8.30): Excel has no reason to write it.
    private static let fixed: Set<UInt32> = Set(0...4).union(9...13).union([48, 49])
}

/// What the two lists of styles say about each other.
struct HealStyleChanges {
    var removed: [HealStyles.Style] = []
    var added: [HealStyles.Style] = []
    var changed: [HealStyles.Style] = []
    var others: [String] = []

    init(_ old: HealStyles, _ new: HealStyles) {
        var waiting: [String: [HealStyles.Style]] = Dictionary(grouping: new.styles, by: \.key)
        for style in old.styles {
            guard var same = waiting[style.key], !same.isEmpty else {
                removed.append(style)
                continue
            }
            let index = same.firstIndex { $0.content == style.content } ?? 0
            if same[index].content != style.content { changed.append(style) }
            same.remove(at: index)
            waiting[style.key] = same
        }
        let left = waiting.values.flatMap { $0 }
        added = left.sorted { ($0.key, $0.sample) < ($1.key, $1.sample) }

        for name in Set(old.others.map(\.name)).union(new.others.map(\.name)).sorted()
        where old.others.filter({ $0.name == name }).map(\.content)
            != new.others.filter({ $0.name == name }).map(\.content)
        {
            others.append(name)
        }
        if !Self.agree(old, new) { others.append("numFmts") }
    }
}
